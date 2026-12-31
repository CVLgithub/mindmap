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

APP_VERSION="${APP_VERSION:-1.0.0}"
APP_BUILD_NUMBER="${APP_BUILD_NUMBER:-1}"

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
</dict>
</plist>
EOF
plutil -lint "${APP_BUNDLE}/Contents/Info.plist"

echo "=== Ad-hoc codesign ==="
codesign --force --sign - "${APP_BUNDLE}"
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
if echo "${OTOOL_OUT}" | grep -E "libswift_Concurrency|@rpath|/opt/homebrew|/usr/local"; then
  echo "ERROR: Binary links against a non-Catalina or non-system library!" >&2
  exit 1
fi

echo "=== Create ZIP archive ==="
ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${ZIP_PATH}"
ls -lh "${ZIP_PATH}"
