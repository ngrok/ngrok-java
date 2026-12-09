#!/usr/bin/env bash
# Check, before mvn deploy, that the Windows classifier jars in a directory
# are the ones release-perform.yml's sign-windows job signed and verified.
# The deploy jobs download those jars as artifacts the sign job overwrote;
# this refuses a jar that is not byte for byte what it verified, so an
# unsigned jar cannot reach Maven Central through a stale or replaced
# artifact.
#
# Usage: SIGNED_JAR_SHA256SUMS=<sha256sum lines> scripts/check-signed-jars.sh <dir>
#
# SIGNED_JAR_SHA256SUMS is the sign job's sha256sums output: sha256sum lines
# naming each signed jar by its file name in <dir>. Every
# ngrok-java-native-*-windows-*.jar in <dir> must be listed, and every listed
# jar must be there with that hash.
set -euo pipefail

if [ "$#" -ne 1 ]; then
	echo "usage: SIGNED_JAR_SHA256SUMS=<sha256sum lines> check-signed-jars.sh <dir>" >&2
	exit 2
fi
dir=$1

if [ -z "${SIGNED_JAR_SHA256SUMS:-}" ]; then
	echo "Error: no signed jar hashes; the sign-windows job did not hand any over." >&2
	exit 1
fi

cd "$dir"
failed=0

# --strict fails on a line that is not a hash and a name, and a listed jar
# that is absent fails to open.
if ! sha256sum --check --strict <<<"$SIGNED_JAR_SHA256SUMS"; then
	failed=1
fi

listed=$(sed -E 's/^[0-9a-f]+ [ *]//' <<<"$SIGNED_JAR_SHA256SUMS")
shopt -s nullglob
for jar in ngrok-java-native-*-windows-*.jar; do
	if ! grep -qxF -- "$jar" <<<"$listed"; then
		echo "Error: $jar was not signed by the sign-windows job." >&2
		failed=1
	fi
done
exit "$failed"
