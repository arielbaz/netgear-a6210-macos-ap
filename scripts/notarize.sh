#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Signs and notarizes dist/A6210-AP-<version>.pkg so that a download installs
# with one double-click, without the "unidentified developer" warning.
#
# Needs, on this Mac:
#   - a "Developer ID Application" and a "Developer ID Installer" certificate
#     (Xcode > Settings > Accounts > Manage Certificates, paid membership);
#   - a notarytool keychain profile:  xcrun notarytool store-credentials a6210-notary
#
# Usage:
#   MACOS_APP_ID="Developer ID Application: Name (TEAM)" \
#   MACOS_INSTALLER_ID="Developer ID Installer: Name (TEAM)" \
#   scripts/notarize.sh
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$(tr -d ' \n' < VERSION)"
APP="build/pkg/root/Applications/USB Wi-Fi Network Manager.app"
PKG="dist/A6210-AP-$VERSION.pkg"
PROFILE="${NOTARY_PROFILE:-a6210-notary}"
: "${MACOS_APP_ID:?set MACOS_APP_ID to the Developer ID Application identity}"
: "${MACOS_INSTALLER_ID:?set MACOS_INSTALLER_ID to the Developer ID Installer identity}"

scripts/make-pkg.sh >/dev/null
codesign --force --timestamp --options runtime --deep --sign "$MACOS_APP_ID" "$APP"
productsign --sign "$MACOS_INSTALLER_ID" "$PKG" "$PKG.signed"
mv "$PKG.signed" "$PKG"
xcrun notarytool submit "$PKG" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$PKG"
spctl --assess --type install -vv "$PKG"
echo "notarized and stapled: $PKG"
