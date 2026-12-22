#!/usr/bin/env bash
# Tests for the Windows signing scripts release-perform.yml runs, run by
# ci.yml. Each case signs a minimal PE with throwaway certificates and a local
# timestamp server (signing-test-helper.py), packs it into a jar shaped like
# the ngrok-java-native Windows classifier jars, and checks that the scripts
# accept or refuse it. Needs osslsigncode, openssl, python3, zip, unzip and a
# JDK; touches nothing outside its own temporary directory and reaches no
# network but 127.0.0.1.
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
jar_tool="$script_dir/windows-native-jar.sh"
verify="$script_dir/verify-windows-signing.sh"
sign_script="$script_dir/sign-windows-native.sh"
check_sums="$script_dir/check-signed-jars.sh"
helper="$script_dir/signing-test-helper.py"

work=$(mktemp -d "${TMPDIR:-/tmp}/windows-signing-test.XXXXXX")
tsa_pid=
cleanup() {
	if [ -n "$tsa_pid" ]; then kill "$tsa_pid" 2>/dev/null || true; fi
	rm -rf "$work"
}
trap cleanup EXIT
cd "$work"

# A root, which the verifier is told to trust, issuing the code-signing
# certificates under test and the TSA's.
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=Test Root" \
	-addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign \
	-keyout root.key -out root.crt 2>/dev/null

# issue <name> <subject> <extendedKeyUsage> writes <name>.key and <name>.crt.
issue() {
	printf 'basicConstraints=CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,%s\n' "$3" >"$1.ext"
	openssl req -newkey rsa:2048 -nodes -subj "$2" -keyout "$1.key" -out "$1.csr" 2>/dev/null
	openssl x509 -req -in "$1.csr" -CA root.crt -CAkey root.key -days 2 -extfile "$1.ext" -out "$1.crt" 2>/dev/null
}
issue ngrok '/CN=ngrok, Inc./O=ngrok, Inc./C=US' codeSigning
issue other '/CN=Someone Else/O=Someone Else/C=US' codeSigning
issue tsa '/CN=Test TSA' timeStamping
# A forger's certificate with our subject, self-signed so no trusted root
# vouches for it.
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj '/CN=ngrok, Inc./O=ngrok, Inc./C=US' \
	-addext extendedKeyUsage=critical,codeSigning -keyout forged.key -out forged.crt 2>/dev/null

printf '%s\n' \
	'[tsa]' 'default_tsa = tsa_config' \
	'[tsa_config]' \
	"serial = $work/tsa.serial" \
	"signer_cert = $work/tsa.crt" \
	"signer_key = $work/tsa.key" \
	"certs = $work/tsa.crt" \
	'signer_digest = sha256' \
	'default_policy = 1.2.3.4.1' \
	'digests = sha256' \
	'ess_cert_id_alg = sha256' >tsa.cnf
echo 01 >tsa.serial
mkdir tsa-work

python3 -I "$helper" tsa "$work/tsa.cnf" "$work/tsa-work" >tsa.port &
tsa_pid=$!
# The helper prints its port once it is listening.
until [ -s tsa.port ]; do
	if ! kill -0 "$tsa_pid" 2>/dev/null; then
		echo "the timestamp server exited before listening" >&2
		exit 1
	fi
done
tsa_url="http://127.0.0.1:$(cat tsa.port)"

python3 -I "$helper" pe unsigned.dll

# sign <cert name> <out> [extra osslsigncode args...] signs unsigned.dll.
sign() {
	local cert=$1 out=$2
	shift 2
	osslsigncode sign -certs "$cert.crt" -key "$cert.key" -h sha256 \
		"$@" -in unsigned.dll -out "$out" >/dev/null
}
sign ngrok good.dll -ts "$tsa_url"
sign other wrong-subject.dll -ts "$tsa_url"
sign ngrok untimestamped.dll
sign forged forged.dll -ts "$tsa_url"
osslsigncode sign -certs other.crt -key other.key -h sha256 -ts "$tsa_url" \
	-nest -in good.dll -out nested.dll >/dev/null

# The other entries of a classifier jar, in maven-jar-plugin's order.
mkdir -p entries
printf 'Manifest-Version: 1.0\r\n\r\n' >entries/MANIFEST.MF
printf 'os=windows\n' >entries/native.properties
printf '\312\376\272\276 a class file\n' >entries/Runtime.class
printf 'junk' >entries/junk
# jar <out> [<name>=<file>...] writes a classifier jar holding the usual
# entries plus those given.
jar() {
	local out=$1
	shift
	python3 -I "$helper" jar "$out" META-INF/MANIFEST.MF=entries/MANIFEST.MF \
		com/ngrok/Runtime.class=entries/Runtime.class "$@" \
		native.properties=entries/native.properties
}
for dll in unsigned good wrong-subject untimestamped forged nested; do
	jar "$dll.jar" ngrok_java.dll="$dll.dll"
done
jar no-dll.jar
jar extra-dll.jar ngrok_java.dll=good.dll wintun.dll=good.dll
jar extra-exe.jar ngrok_java.dll=good.dll helper.exe=good.dll
jar nested-dir.jar win/ngrok_java.dll=good.dll
jar upper-case.jar NGROK_JAVA.DLL=good.dll
jar duplicate.jar ngrok_java.dll=good.dll ngrok_java.dll=unsigned.dll
jar jarsigned.jar ngrok_java.dll=good.dll META-INF/NGROK.SF=entries/junk META-INF/NGROK.RSA=entries/junk
printf 'not a zip' >not-a-zip.jar

failures=0
pass() { echo "ok   $1"; }
fail() {
	echo "FAIL $1" >&2
	failures=$((failures + 1))
}

# expect <case> <want status> <want line> <command>... runs the command and
# wants both its exit status and a line of its output, so a case cannot pass
# by failing for some other reason.
expect() {
	local name=$1 want_status=$2 want_line=$3 status=0
	shift 3
	"$@" >"$work/case.log" 2>&1 || status=$?
	if [ "$status" -eq "$want_status" ] && grep -qF -- "$want_line" "$work/case.log"; then
		pass "$name"
	else
		fail "$name: wanted exit $want_status and \"$want_line\", got exit $status"
		sed 's/^/    /' "$work/case.log" >&2
	fi
}

# verify_with <pin> <jar>... runs the verifier as release-perform.yml does,
# with <pin> as WINDOWS_EXPECTED_SUBJECT (empty: unset).
verify_with() {
	local pin=$1
	shift
	local pin_env=(env -u WINDOWS_EXPECTED_SUBJECT)
	if [ -n "$pin" ]; then pin_env=(env WINDOWS_EXPECTED_SUBJECT="$pin"); fi
	"${pin_env[@]}" WINDOWS_TRUST_ANCHORS="$work/root.crt" "$verify" "$@"
}
pin='CN=ngrok, Inc.'

expect "a jar whose DLL is timestamped and signed by ngrok passes" 0 \
	"==> good.jar: ngrok_java.dll signed by " verify_with "$pin" good.jar
expect "a jar with an unsigned DLL fails" 1 \
	"unsigned.jar: ngrok_java.dll failed Authenticode verification" verify_with "$pin" unsigned.jar
expect "a DLL signed by someone else fails" 1 \
	"wrong-subject.jar: ngrok_java.dll was not signed by CN=ngrok, Inc." verify_with "$pin" wrong-subject.jar
expect "our subject on an untrusted certificate fails" 1 \
	"forged.jar: ngrok_java.dll failed Authenticode verification" verify_with "$pin" forged.jar
expect "a DLL without a timestamp fails" 1 \
	"untimestamped.jar: ngrok_java.dll carries no verified RFC 3161 timestamp" verify_with "$pin" untimestamped.jar
expect "a second, nested signature fails" 1 \
	"expected exactly one signature on nested.jar: ngrok_java.dll" verify_with "$pin" nested.jar
expect "one bad jar among good ones fails" 1 \
	"unsigned.jar: ngrok_java.dll failed Authenticode verification" verify_with "$pin" good.jar unsigned.jar good.jar
expect "a jar that does not exist fails" 1 \
	"missing.jar does not exist" verify_with "$pin" good.jar missing.jar
expect "a file that is not a zip fails" 1 \
	"not-a-zip.jar is not a readable zip archive" verify_with "$pin" not-a-zip.jar
expect "a jar without the DLL fails" 1 \
	"no-dll.jar must hold exactly one Windows executable, ngrok_java.dll at its root; it holds: none" \
	verify_with "$pin" no-dll.jar
expect "a jar with a second DLL fails" 1 \
	"extra-dll.jar must hold exactly one Windows executable, ngrok_java.dll at its root; it holds: ngrok_java.dll wintun.dll" \
	verify_with "$pin" extra-dll.jar
expect "a jar with an EXE beside the DLL fails" 1 \
	"it holds: ngrok_java.dll helper.exe" verify_with "$pin" extra-exe.jar
expect "a DLL outside the jar's root fails" 1 \
	"it holds: win/ngrok_java.dll" verify_with "$pin" nested-dir.jar
expect "a DLL named in upper case fails" 1 \
	"it holds: NGROK_JAVA.DLL" verify_with "$pin" upper-case.jar
expect "a jar with two entries of one name fails" 1 \
	"duplicate.jar holds more than one entry named ngrok_java.dll" verify_with "$pin" duplicate.jar
expect "a jar signed by jarsigner fails" 1 \
	"jarsigned.jar carries jarsigner signature files" verify_with "$pin" jarsigned.jar
expect "a pin of two lines does not admit a second signer" 1 \
	"WINDOWS_EXPECTED_SUBJECT must be one line" verify_with "$pin"$'\nCN=Someone Else' wrong-subject.jar
expect "a missing WINDOWS_EXPECTED_SUBJECT fails" 1 \
	"WINDOWS_EXPECTED_SUBJECT is not set" verify_with "" good.jar
# ...before verifying anything, rather than failing later for another reason.
if grep -qF "osslsigncode verify" "$work/case.log"; then
	fail "a missing WINDOWS_EXPECTED_SUBJECT stops before verifying"
else
	pass "a missing WINDOWS_EXPECTED_SUBJECT stops before verifying"
fi

# Extraction, as the release does before signing.
expect "extract writes the jar's DLL" 0 \
	"==> unsigned.jar: ngrok_java.dll extracted to extracted.dll" "$jar_tool" extract unsigned.jar extracted.dll
if cmp -s extracted.dll unsigned.dll; then
	pass "the extracted DLL is the jar's entry, byte for byte"
else
	fail "the extracted DLL differs from the jar's entry"
fi
expect "extract refuses a jar without the DLL" 1 \
	"no-dll.jar must hold exactly one Windows executable" "$jar_tool" extract no-dll.jar refused.dll
if [ -e refused.dll ]; then
	fail "a refused extract left an output file"
else
	pass "a refused extract leaves no output file"
fi

# Replacement, as the release does after signing: the jar it writes passes
# the verifier, and only the DLL entry changes.
cp unsigned.jar replaced.jar
expect "replace puts the signed DLL in the jar" 0 \
	"==> replaced.jar: ngrok_java.dll replaced" "$jar_tool" replace replaced.jar good.dll
expect "a jar whose DLL was replaced with a signed one passes" 0 \
	"==> replaced.jar: ngrok_java.dll signed by " verify_with "$pin" replaced.jar
python3 -I "$helper" digests unsigned.jar >before.digests
python3 -I "$helper" digests replaced.jar >after.digests
good_digest=$(sha256sum good.dll | cut -d' ' -f1)
sed "s/^ngrok_java.dll .*/ngrok_java.dll $good_digest/" before.digests >want.digests
if cmp -s want.digests after.digests; then
	pass "replace changes the DLL entry alone, keeping entry order"
else
	fail "replace changed more than the DLL entry"
	diff want.digests after.digests | sed 's/^/    /' >&2 || true
fi
cp extra-dll.jar replace-refused.jar
expect "replace refuses a jar with a second DLL" 1 \
	"replace-refused.jar must hold exactly one Windows executable" "$jar_tool" replace replace-refused.jar good.dll
if cmp -s replace-refused.jar extra-dll.jar; then
	pass "a refused replace leaves the jar as it was"
else
	fail "a refused replace changed the jar"
fi
# A zip that reports success without writing the entry, a failure the real
# one will not produce on demand.
mkdir -p silent-zip
printf '#!/bin/sh\nexit 0\n' >silent-zip/zip
chmod +x silent-zip/zip
cp unsigned.jar silent.jar
expect "replace refuses a jar whose entry is not the signed file afterwards" 1 \
	"silent.jar's ngrok_java.dll is not good.dll after replacing it" \
	env PATH="$work/silent-zip:$PATH" "$jar_tool" replace silent.jar good.dll

# Runtime.load copies the DLL out of the jar through the class loader before
# System.load, and that copy is what App Control judges; it must keep the
# signature, byte for byte.
printf '%s\n' \
	'import java.nio.file.*;' \
	'public class Extract {' \
	'  public static void main(String[] args) throws Exception {' \
	'    try (var in = Extract.class.getResourceAsStream("/ngrok_java.dll")) {' \
	'      Files.copy(in, Paths.get(args[0]));' \
	'    }' \
	'  }' \
	'}' >Extract.java
if java -cp replaced.jar Extract.java loaded.dll && cmp -s loaded.dll good.dll; then
	pass "the DLL Java's class loader reads from the jar keeps the signature"
else
	fail "the DLL Java's class loader reads from the jar differs from the signed DLL"
fi

# The signing script stops before fetching jsign when it cannot sign. Any
# fetch goes to the local timestamp server, which answers no proxy request.
proxies=(HTTPS_PROXY="$tsa_url" HTTP_PROXY="$tsa_url" https_proxy="$tsa_url" http_proxy="$tsa_url")
expect "signing without credentials fails" 1 \
	"missing signing credentials: WINDOWS_SIGN_API_KEY WINDOWS_SIGN_CLIENT_CERT WINDOWS_SIGN_CLIENT_CERT_PASSWORD WINDOWS_SIGN_KEY_ALIAS" \
	env -u WINDOWS_SIGN_API_KEY -u WINDOWS_SIGN_CLIENT_CERT -u WINDOWS_SIGN_CLIENT_CERT_PASSWORD \
	-u WINDOWS_SIGN_KEY_ALIAS "${proxies[@]}" "$sign_script" extracted.dll
expect "signing a file that does not exist fails" 1 \
	"missing.dll does not exist" \
	env "${proxies[@]}" WINDOWS_SIGN_API_KEY=k WINDOWS_SIGN_CLIENT_CERT=Yw== \
	WINDOWS_SIGN_CLIENT_CERT_PASSWORD=p WINDOWS_SIGN_KEY_ALIAS=a "$sign_script" missing.dll
if grep -qF "jsign" "$work/case.log"; then
	fail "signing a file that does not exist stops before fetching jsign"
else
	pass "signing a file that does not exist stops before fetching jsign"
fi

# The deploy jobs' check that the Windows jars are those the sign job
# verified. The jars arrive flat in one directory, as the deploy jobs' mv
# leaves them.
mkdir -p deploy
cp unsigned.jar deploy/ngrok-java-native-1.0.0-linux-x86_64.jar
cp good.jar deploy/ngrok-java-native-1.0.0-windows-x86_64.jar
cp good.jar deploy/ngrok-java-native-1.0.0-windows-x86_32.jar
sums=$(cd deploy && sha256sum ngrok-java-native-1.0.0-windows-x86_32.jar ngrok-java-native-1.0.0-windows-x86_64.jar)
expect "Windows jars matching the signed hashes pass" 0 \
	"ngrok-java-native-1.0.0-windows-x86_64.jar: OK" \
	env SIGNED_JAR_SHA256SUMS="$sums" "$check_sums" deploy
expect "an empty list of signed hashes fails" 1 \
	"no signed jar hashes" env SIGNED_JAR_SHA256SUMS= "$check_sums" deploy
cp unsigned.jar deploy/ngrok-java-native-1.0.0-windows-x86_64.jar
expect "a Windows jar other than the one signed fails" 1 \
	"ngrok-java-native-1.0.0-windows-x86_64.jar: FAILED" \
	env SIGNED_JAR_SHA256SUMS="$sums" "$check_sums" deploy
cp good.jar deploy/ngrok-java-native-1.0.0-windows-x86_64.jar
cp unsigned.jar deploy/ngrok-java-native-1.0.0-windows-aarch_64.jar
expect "a Windows jar the sign job did not sign fails" 1 \
	"ngrok-java-native-1.0.0-windows-aarch_64.jar was not signed by the sign-windows job" \
	env SIGNED_JAR_SHA256SUMS="$sums" "$check_sums" deploy
rm deploy/ngrok-java-native-1.0.0-windows-aarch_64.jar
expect "a signed jar absent from the directory fails" 1 \
	"ngrok-java-native-1.0.0-windows-x86_99.jar" \
	env SIGNED_JAR_SHA256SUMS="$sums"$'\n'"$(cd deploy && sha256sum ngrok-java-native-1.0.0-windows-x86_32.jar | sed 's/x86_32/x86_99/')" \
	"$check_sums" deploy

# The signature's size is budgeted in the plan at under 16 KiB per DLL and
# per jar. This chain is shorter than DigiCert's, so it bounds only gross
# growth.
for pair in good.dll:unsigned.dll replaced.jar:unsigned.jar; do
	growth=$(($(wc -c <"${pair%%:*}") - $(wc -c <"${pair##*:}")))
	if [ "$growth" -lt 16384 ]; then
		pass "signing adds under 16 KiB to ${pair##*:} ($growth bytes)"
	else
		fail "signing adds $growth bytes to ${pair##*:}, over the 16 KiB budget"
	fi
done

[ "$failures" -eq 0 ]
