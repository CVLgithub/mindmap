#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="${ROOT_DIR}/dist"
APP_NAME="MindmapMac"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
ZIP_PATH="${DIST_DIR}/${APP_NAME}-macos10.15-x86_64.zip"
BINARY_PATH="${1:-${ROOT_DIR}/.build/x86_64-apple-macosx/release/${APP_NAME}}"

if [[ ! -f "${BINARY_PATH}" ]]; then
  echo "ERROR: Built binary not found at ${BINARY_PATH}" >&2
  exit 1
fi

rm -rf "${DIST_DIR}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

cp "${BINARY_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
# Local symbols only help to read crash reports. The complete program stays at BINARY_PATH, see the workflow.
strip -x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

printf 'APPL????' > "${APP_BUNDLE}/Contents/PkgInfo"

# Generate AppIcon.icns
ICONSET_DIR="${DIST_DIR}/AppIcon.iconset"
swift "${ROOT_DIR}/scripts/generate_icon.swift" "${ICONSET_DIR}"
iconutil -c icns "${ICONSET_DIR}" -o "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
rm -rf "${ICONSET_DIR}"

# Version und Build-Nummer einer Veröffentlichung: beide hier erhöhen (Sparkle vergleicht nur die Build-Nummer) und den
# Tag "macos-v<Version>" pushen. Der Release-Workflow prüft, dass Tag und Version zusammenpassen.
APP_VERSION="${APP_VERSION:-1.2.0}"
APP_BUILD_NUMBER="${APP_BUILD_NUMBER:-2}"

# Sparkle bringt die Updates. Seine XPC-Dienste sind nur für Apps in einer Sandbox, die Header nur zum Bauen.
FRAMEWORK="${APP_BUNDLE}/Contents/Frameworks/Sparkle.framework"
BUILT_FRAMEWORK="$(dirname "${BINARY_PATH}")/Sparkle.framework"
if [[ ! -d "${BUILT_FRAMEWORK}" ]]; then
  echo "ERROR: Sparkle.framework not found next to the binary" >&2
  exit 1
fi
mkdir -p "${APP_BUNDLE}/Contents/Frameworks"
ditto --arch x86_64 "${BUILT_FRAMEWORK}" "${FRAMEWORK}"
for part in XPCServices Headers PrivateHeaders Modules; do
  rm -rf "${FRAMEWORK:?}/${part}" "${FRAMEWORK:?}/Versions/B/${part}"
done
SPARKLE_LICENSE="$(find "${ROOT_DIR}/.build/artifacts" -path "*/Sparkle/LICENSE" | head -1)"
cp "${SPARKLE_LICENSE}" "${APP_BUNDLE}/Contents/Resources/Sparkle-LICENSE.txt"

# Die öffentliche Hälfte des Schlüssels, der Updates signiert. Die App nimmt nur an, was die private Hälfte
# signiert hat; ein neuer Schlüssel schneidet daher alle installierten Apps ab (sie bräuchten ein Update von Hand).
# Erzeugen: `swift scripts/update_key.swift new` auf einem Mac (siehe README, Abschnitt "Updates").
# Solange hier der Platzhalter steht, bleiben Updates in der App aus, und der Release-Workflow bricht ab.
UPDATE_PUBLIC_KEY="PLATZHALTER-OEFFENTLICHER-SCHLUESSEL-NOCH-NICHT-ERZEUGT"
# Eigene, feste Veröffentlichung "macos-updates" nur mit der Liste appcast.xml: Das Repo enthält auch die Web-App,
# "releases/latest" könnte also irgendwann auf etwas anderes als die Mac-App zeigen.
UPDATE_FEED="https://github.com/CVLgithub/mindmap/releases/download/macos-updates/appcast.xml"
if [[ "${UPDATE_PUBLIC_KEY}" == PLATZHALTER* ]]; then
  echo "WARNING: UPDATE_PUBLIC_KEY is still the placeholder; this app can not update itself." >&2
fi

cat > "${APP_BUNDLE}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>de</string>
    <key>CFBundleDisplayName</key>
    <string>Mindmap</string>
    <key>CFBundleExecutable</key>
    <string>MindmapMac</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>de.cvl.mindmap-mac</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>de</string>
    </array>
    <key>CFBundleName</key>
    <string>Mindmap</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD_NUMBER}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.productivity</string>
    <key>LSMinimumSystemVersion</key>
    <string>10.15</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>SUEnableAutomaticChecks</key>
    <true/>
    <key>SUFeedURL</key>
    <string>${UPDATE_FEED}</string>
    <key>SUPublicEDKey</key>
    <string>${UPDATE_PUBLIC_KEY}</string>
    <key>SURequireSignedFeed</key>
    <true/>
    <key>SUVerifyUpdateBeforeExtraction</key>
    <true/>
</dict>
</plist>
EOF
plutil -lint "${APP_BUNDLE}/Contents/Info.plist"

echo "=== Ad-hoc codesign ==="
# Von innen nach außen, denn jede Signatur deckt die darin liegenden ab.
for part in "${FRAMEWORK}/Versions/B/Autoupdate" "${FRAMEWORK}/Versions/B/Updater.app" "${FRAMEWORK}" "${APP_BUNDLE}"; do
  codesign --force --sign - "${part}"
done
codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"

echo "=== Verify architecture (lipo -info) ==="
LIPO_OUT="$(lipo -info "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}")"
echo "${LIPO_OUT}"
if [[ "${LIPO_OUT}" != *"x86_64"* ]]; then
  echo "ERROR: Binary does not contain x86_64 architecture!" >&2
  exit 1
fi

echo "=== Verify minimum macOS version (vtool -show-build) ==="
VTOOL_OUT="$(vtool -show-build "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}")"
echo "${VTOOL_OUT}"
if ! echo "${VTOOL_OUT}" | grep -q "minos 10.15"; then
  echo "ERROR: Binary minos is not 10.15!" >&2
  exit 1
fi

echo "=== Verify linked libraries (otool -L) ==="
OTOOL_OUT="$(otool -L "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}")"
echo "${OTOOL_OUT}"
if echo "${OTOOL_OUT}" | grep -v "@rpath/Sparkle.framework/" | grep -E "libswift_Concurrency|@rpath|/opt/homebrew|/usr/local"; then
  echo "ERROR: Binary links against a non-Catalina or non-system library!" >&2
  exit 1
fi

if [[ "$(otool -l "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}")" != *"path @executable_path/../Frameworks "* ]]; then
  echo "ERROR: Binary does not look for frameworks inside the app!" >&2
  exit 1
fi

# Verify embedded dylibs/frameworks also target <= 10.15 & x86_64
while IFS= read -r -d '' lib; do
  echo "Checking embedded library: ${lib}"
  lipo -info "${lib}" | grep -q "x86_64"
  # Up to 10.13 the line is called "version".
  vtool -show-build "${lib}" | grep -E "(minos|version) 10\.(1[0-5]|[0-9])(\.|$)"
done < <(find "${APP_BUNDLE}/Contents/Frameworks" -type f \( -name "*.dylib" -o -perm -111 \) -print0)

echo "=== Create ZIP archive ==="
ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${ZIP_PATH}"
ls -lh "${ZIP_PATH}"
