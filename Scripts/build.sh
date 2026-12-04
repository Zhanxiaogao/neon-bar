#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD_DIR="${PROJECT_DIR}/build"
APP_NAME="NeonBar"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
INSTALL_PATH="/Applications/${APP_NAME}.app"
BUNDLE_ID="com.yuyu.neonbar"
VERSION="2.0.0"

echo "==> Building ${APP_NAME}.app (project: ${PROJECT_DIR})"

rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources/svgs"

# 1. Generate Element Neon (10 Ne) AppIcon.icns, neonbar_icon_128.png & preview_256.png
echo "==> Generating 10 Ne vector icon assets..."
swift "${SCRIPT_DIR}/generate_icon.swift" "${PROJECT_DIR}"
cp "${BUILD_DIR}/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"

# 2. Copy image & SVG assets
cp "${PROJECT_DIR}/Assets/neonbar_icon_128.png" "${APP_BUNDLE}/Contents/Resources/"
cp "${PROJECT_DIR}/Assets/agy_glyph_128.png" "${APP_BUNDLE}/Contents/Resources/"
cp "${PROJECT_DIR}/Assets/agy_official_128.png" "${APP_BUNDLE}/Contents/Resources/"
cp "${PROJECT_DIR}/Assets/svgs/"*.svg "${APP_BUNDLE}/Contents/Resources/svgs/"

# 3. Write Info.plist (LSUIElement = true)
cat > "${APP_BUNDLE}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

# 4. Compile Swift sources recursively with system swiftc (zero third-party dependencies)
ARCH="$(uname -m)"
SWIFT_FILES=()
while IFS= read -r file; do
    SWIFT_FILES+=("${file}")
done < <(find "${PROJECT_DIR}/Sources" -type f -name '*.swift' | sort)

echo "==> Compiling ${#SWIFT_FILES[@]} Swift files for ${ARCH}..."
swiftc \
    -O \
    -target "${ARCH}-apple-macosx13.0" \
    -framework AppKit \
    -framework Foundation \
    -framework QuartzCore \
    -o "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}" \
    "${SWIFT_FILES[@]}"

# 5. Ad-hoc sign
echo "==> Signing ${APP_BUNDLE} (ad-hoc)..."
codesign --force --deep --sign - "${APP_BUNDLE}"
codesign --verify --verbose=2 "${APP_BUNDLE}"

# 6. Install to /Applications/NeonBar.app
if [[ "${SKIP_INSTALL:-0}" != "1" ]]; then
    echo "==> Installing to ${INSTALL_PATH}..."
    rm -rf "${INSTALL_PATH}"
    cp -R "${APP_BUNDLE}" "${INSTALL_PATH}"
    echo "==> Installed ${INSTALL_PATH}"
fi

echo "==> Done!"
