#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds static OpenSSL libraries for macOS 14 and later in build/openssl, for
# release builds: Homebrew's libraries target the macOS they were built on.
# Then build with: OPENSSL_PREFIX=build/openssl make daemon
set -euo pipefail

VERSION=3.5.9
SHA256=603f5602e2eef00d77fbd429d34dcd5822bb301757a1bc9cdb24c670f1eb859a
URL="https://github.com/openssl/openssl/releases/download/openssl-$VERSION/openssl-$VERSION.tar.gz"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PREFIX="$ROOT/build/openssl"
WORK="$ROOT/build/openssl-src"
# Kept: scripts/source-bundle.sh ships it with each release.
TARBALL="$ROOT/build/downloads/openssl-$VERSION.tar.gz"

if [ -f "$PREFIX/lib/libcrypto.a" ] && [ -f "$TARBALL" ] &&
	[ "$(cat "$PREFIX/VERSION" 2>/dev/null)" = "$VERSION" ]; then
	echo "OpenSSL $VERSION already built in $PREFIX"
	exit 0
fi

rm -rf "$WORK" "$PREFIX"
mkdir -p "$WORK" "$(dirname "$TARBALL")"
if ! echo "$SHA256  $TARBALL" | shasum -a 256 -c - >/dev/null 2>&1; then
	curl -fsSL "$URL" -o "$TARBALL.part"
	echo "$SHA256  $TARBALL.part" | shasum -a 256 -c - >/dev/null || {
		rm -f "$TARBALL.part"
		echo "the OpenSSL download does not match its pinned checksum" >&2
		exit 1
	}
	mv "$TARBALL.part" "$TARBALL"
fi
tar -C "$WORK" -xzf "$TARBALL"
cd "$WORK/openssl-$VERSION"
export MACOSX_DEPLOYMENT_TARGET=14.0
./Configure darwin64-arm64-cc no-shared no-tests no-docs no-apps \
	--prefix="$PREFIX" --libdir=lib -mmacosx-version-min=14.0 > "$WORK/configure.log"
make -j"$(sysctl -n hw.ncpu)" build_libs > "$WORK/build.log" 2>&1 || {
	tail -30 "$WORK/build.log" >&2
	exit 1
}
make install_dev > "$WORK/install.log" 2>&1
echo "$VERSION" > "$PREFIX/VERSION"
rm -rf "$WORK"
echo "built OpenSSL $VERSION in $PREFIX"
