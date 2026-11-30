#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds everything and packs a release: dist/mt76-osx-macos-arm64.tar.gz and
# dist/SHA256SUMS. The archive unpacks to mt76-osx-<version>/ with install.sh.
#
#   scripts/package.sh            build, then pack
#   scripts/package.sh --no-build pack what build/ already holds
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(tr -d ' \n' < "$ROOT/VERSION")"
NAME="mt76-osx-$VERSION"
DIST="$ROOT/dist"
STAGE="$DIST/$NAME"

cd "$ROOT"
if [ "${1:-}" != --no-build ]; then
	# OpenSSL built for macOS 14, not the build machine's macOS.
	scripts/build-openssl.sh
	OPENSSL_PREFIX="$ROOT/build/openssl" make daemon app
	scripts/build-app.sh
fi
for f in build/mt76wland build/mt76cli app/.build/release/mt76ctl build/MT76.app; do
	[ -e "$f" ] || { echo "missing $f: build first" >&2; exit 1; }
done

rm -rf "$DIST"
P="$STAGE/payload"
mkdir -p "$P/bin" "$P/libexec" "$P/share/mt76/firmware"
install -m 755 build/mt76wland build/mt76cli "$P/libexec/"
install -m 755 app/.build/release/mt76ctl "$P/bin/mt76ctl"
install -m 755 scripts/mt76-up.sh "$P/bin/mt76-up"
install -m 644 firmware/*.bin "$P/share/mt76/firmware/"
install -m 644 packaging/org.mt76osx.mt76d.plist packaging/org.mt76osx.menubar.plist \
	packaging/mt76.newsyslog.conf \
	"$P/share/mt76/"
install -m 755 scripts/uninstall.sh "$P/share/mt76/uninstall.sh"
cp -R LICENSE LICENSES README.md "$P/share/mt76/"
cp firmware/UPSTREAM_COMMIT "$P/share/mt76/firmware/"

install -m 755 scripts/install.sh scripts/uninstall.sh "$STAGE/"
cp -R LICENSE LICENSES README.md "$STAGE/"
ditto build/MT76.app "$STAGE/MT76.app"

# Archives made on macOS otherwise carry extended attributes as ._ files.
COPYFILE_DISABLE=1 tar -C "$DIST" -czf "$DIST/mt76-osx-macos-arm64.tar.gz" "$NAME"
(cd "$DIST" && shasum -a 256 mt76-osx-macos-arm64.tar.gz > SHA256SUMS)
echo "packed $DIST/mt76-osx-macos-arm64.tar.gz ($VERSION)"
cat "$DIST/SHA256SUMS"
