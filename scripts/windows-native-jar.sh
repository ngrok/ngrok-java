#!/usr/bin/env bash
# Takes ngrok_java.dll out of an ngrok-java-native Windows classifier jar, and
# puts a signed one back, for release-perform.yml's sign-windows job.
# verify-windows-signing.sh extracts through it too, so the release signs and
# verifies the same entry.
#
# Usage:
#   scripts/windows-native-jar.sh extract <jar> <out.dll>
#   scripts/windows-native-jar.sh replace <jar> <signed.dll>
#
# Both refuse a jar unless its only Windows executable (.dll or .exe, any
# case, any directory) is ngrok_java.dll at its root, the name Runtime.load
# reads it by. They also refuse a jar with two entries of one name, since
# tools disagree on which one they read, and a jar signed by jarsigner,
# whose signature replacing an entry would break.
#
# replace rewrites that one entry in place with Info-ZIP zip, leaving the
# other entries and their order as they were, and then checks that the jar's
# entry is the signed file, byte for byte.
set -euo pipefail

entry=ngrok_java.dll

usage() {
	echo "usage: windows-native-jar.sh extract <jar> <out.dll> | replace <jar> <signed.dll>" >&2
	exit 2
}

# check_jar refuses a jar whose shape is not the one this script expects.
check_jar() {
	local jar=$1 names duplicate natives
	if [ ! -f "$jar" ]; then
		echo "Error: $jar does not exist." >&2
		return 1
	fi
	if ! names=$(unzip -Z1 "$jar" 2>/dev/null); then
		echo "Error: $jar is not a readable zip archive." >&2
		return 1
	fi
	duplicate=$(sort <<<"$names" | uniq -d | head -n 1)
	if [ -n "$duplicate" ]; then
		echo "Error: $jar holds more than one entry named $duplicate." >&2
		return 1
	fi
	if grep -qiE '^META-INF/[^/]+\.(SF|RSA|DSA|EC)$' <<<"$names"; then
		echo "Error: $jar carries jarsigner signature files; replacing an entry would break them." >&2
		return 1
	fi
	natives=$(grep -iE '\.(dll|exe)$' <<<"$names" || true)
	if [ "$natives" != "$entry" ]; then
		echo "Error: $jar must hold exactly one Windows executable, $entry at its root; it holds: $(tr '\n' ' ' <<<"${natives:-none}" | sed 's/ $//')." >&2
		return 1
	fi
}

extract() {
	local jar=$1 out=$2 tmp
	check_jar "$jar"
	tmp=$(mktemp "$(dirname "$out")/.extract.XXXXXX")
	# unzip checks the entry's CRC and exits non-zero on a mismatch.
	if ! unzip -p "$jar" "$entry" >"$tmp"; then
		rm -f "$tmp"
		echo "Error: could not extract $entry from $jar." >&2
		return 1
	fi
	mv "$tmp" "$out"
	echo "==> $jar: $entry extracted to $out"
}

replace() {
	local jar=$1 signed=$2 abs_jar stage status=0
	check_jar "$jar"
	if [ ! -f "$signed" ]; then
		echo "Error: $signed does not exist." >&2
		return 1
	fi
	abs_jar=$(cd "$(dirname "$jar")" && pwd)/$(basename "$jar")
	stage=$(mktemp -d)
	cp "$signed" "$stage/$entry"
	# zip names the entry by its path from the current directory, so it runs
	# where the entry's name is the file's. -X leaves out the extra fields
	# that would record this host's file attributes.
	(cd "$stage" && zip -q -X "$abs_jar" "$entry") || status=$?
	rm -rf "$stage"
	if [ "$status" -ne 0 ]; then
		echo "Error: zip could not replace $entry in $jar." >&2
		return 1
	fi
	check_jar "$jar"
	if ! unzip -p "$jar" "$entry" | cmp -s - "$signed"; then
		echo "Error: $jar's $entry is not $signed after replacing it." >&2
		return 1
	fi
	echo "==> $jar: $entry replaced with $signed"
}

[ "$#" -eq 3 ] || usage
case $1 in
extract) extract "$2" "$3" ;;
replace) replace "$2" "$3" ;;
*) usage ;;
esac
