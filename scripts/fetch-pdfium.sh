#!/usr/bin/env bash
set -euo pipefail

# Restores or builds artifacts/PDFium.xcframework from Config/pdfium-version.env
# verifying SHA-256 checksums for every pinned archive.
if [ -d "artifacts/PDFium.xcframework" ]; then
  echo "PDFium.xcframework already present at artifacts/PDFium.xcframework"
  exit 0
fi

source Config/pdfium-version.env

BASE_URL="https://github.com/${PDFIUM_SOURCE_REPO}/releases/download/${PDFIUM_RELEASE_TAG}"
WORK_DIR="$(pwd)/pdfium-work"
OUT_DIR="$(pwd)/artifacts"
rm -rf "$WORK_DIR" "$OUT_DIR/PDFium.xcframework"
mkdir -p "$WORK_DIR/downloads" "$WORK_DIR/extract" "$WORK_DIR/frameworks" "$OUT_DIR"

download_and_verify() {
  local archive="$1"
  local expected_sha="$2"
  echo "Downloading ${archive}..."
  curl -fSL --retry 3 --retry-delay 2 -o "${WORK_DIR}/downloads/${archive}" "${BASE_URL}/${archive}"
  echo "${expected_sha}  ${WORK_DIR}/downloads/${archive}" | shasum -a 256 -c -
}

download_and_verify "$PDFIUM_IOS_DEVICE_ARM64_ARCHIVE" "$PDFIUM_IOS_DEVICE_ARM64_SHA256"
download_and_verify "$PDFIUM_IOS_SIM_ARM64_ARCHIVE" "$PDFIUM_IOS_SIM_ARM64_SHA256"
download_and_verify "$PDFIUM_IOS_SIM_X64_ARCHIVE" "$PDFIUM_IOS_SIM_X64_SHA256"
download_and_verify "$PDFIUM_MAC_UNIV_ARCHIVE" "$PDFIUM_MAC_UNIV_SHA256"

extract_slice() {
  mkdir -p "$2"
  tar -xzf "${WORK_DIR}/downloads/$1" -C "$2"
}

extract_slice "$PDFIUM_IOS_DEVICE_ARM64_ARCHIVE" "$WORK_DIR/extract/ios-device-arm64"
extract_slice "$PDFIUM_IOS_SIM_ARM64_ARCHIVE" "$WORK_DIR/extract/ios-sim-arm64"
extract_slice "$PDFIUM_IOS_SIM_X64_ARCHIVE" "$WORK_DIR/extract/ios-sim-x64"
extract_slice "$PDFIUM_MAC_UNIV_ARCHIVE" "$WORK_DIR/extract/mac-univ"

build_framework() {
  local fw_dir="$1"
  local lib_path="$2"
  local include_dir="$3"
  local platform="$4"
  local min_os="$5"

  rm -rf "$fw_dir"
  mkdir -p "$fw_dir/Headers" "$fw_dir/Modules"
  cp "$lib_path" "$fw_dir/PDFium"
  cp -R "$include_dir"/* "$fw_dir/Headers/"
  cat > "$fw_dir/Headers/PDFium.h" <<'EOF'
#pragma once
#include "fpdfview.h"
#include "fpdf_edit.h"
#include "fpdf_text.h"
#include "fpdf_save.h"
#include "fpdf_doc.h"
#include "fpdf_annot.h"
#include "fpdf_signature.h"
#include "fpdf_transformpage.h"
EOF
  cat > "$fw_dir/Modules/module.modulemap" <<'EOF'
framework module PDFium {
    umbrella header "PDFium.h"
    export *
    module * { export * }
}
EOF
  if file "$fw_dir/PDFium" | grep -q "dynamically linked shared library"; then
    install_name_tool -id "@rpath/PDFium.framework/PDFium" "$fw_dir/PDFium"
  fi
  local detected_minos
  detected_minos=$(otool -l "$fw_dir/PDFium" | awk '/LC_BUILD_VERSION/{f=1} f && /minos/{print $2; exit}' || true)
  local effective_minos="${detected_minos:-$min_os}"
  local numeric_version="${PDFIUM_RELEASE_TAG##*/}"
  if ! [[ "$numeric_version" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
    numeric_version="1"
  fi
  echo "PDFium ${platform}: MinimumOSVersion=${effective_minos}, CFBundleVersion=${numeric_version}"
  cat > "$fw_dir/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>PDFium</string>
    <key>CFBundleIdentifier</key><string>org.chromium.pdfium</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>PDFium</string>
    <key>CFBundlePackageType</key><string>FMWK</string>
    <key>CFBundleShortVersionString</key><string>1.0.0</string>
    <key>CFBundleVersion</key><string>${numeric_version}</string>
    <key>MinimumOSVersion</key><string>${effective_minos}</string>
    <key>CFBundleSupportedPlatforms</key><array><string>${platform}</string></array>
</dict>
</plist>
EOF
}

find_lib() {
  find "$1/lib" -type f \( -name "libpdfium.dylib" -o -name "libpdfium.a" \) | head -n 1
}

DEV_LIB=$(find_lib "$WORK_DIR/extract/ios-device-arm64")
SIM_ARM64_LIB=$(find_lib "$WORK_DIR/extract/ios-sim-arm64")
SIM_X64_LIB=$(find_lib "$WORK_DIR/extract/ios-sim-x64")
MAC_LIB=$(find_lib "$WORK_DIR/extract/mac-univ")

SIM_FAT_LIB="$WORK_DIR/libpdfium-sim-fat"
lipo -create "$SIM_ARM64_LIB" "$SIM_X64_LIB" -output "$SIM_FAT_LIB"

build_framework "$WORK_DIR/frameworks/ios-device/PDFium.framework" "$DEV_LIB" "$WORK_DIR/extract/ios-device-arm64/include" "iPhoneOS" "15.0"
build_framework "$WORK_DIR/frameworks/ios-simulator/PDFium.framework" "$SIM_FAT_LIB" "$WORK_DIR/extract/ios-sim-arm64/include" "iPhoneSimulator" "15.0"
build_framework "$WORK_DIR/frameworks/macos/PDFium.framework" "$MAC_LIB" "$WORK_DIR/extract/mac-univ/include" "MacOSX" "12.0"

xcodebuild -create-xcframework \
  -framework "$WORK_DIR/frameworks/ios-device/PDFium.framework" \
  -framework "$WORK_DIR/frameworks/ios-simulator/PDFium.framework" \
  -framework "$WORK_DIR/frameworks/macos/PDFium.framework" \
  -output "$OUT_DIR/PDFium.xcframework"

if [ -f "$WORK_DIR/extract/ios-device-arm64/LICENSE" ]; then
  cp "$WORK_DIR/extract/ios-device-arm64/LICENSE" "$OUT_DIR/PDFium.xcframework/LICENSE"
fi
cp Config/PDFIUM_LICENSE_NOTICE.md "$OUT_DIR/PDFium.xcframework/PDFIUM_LICENSE_NOTICE.md"
cp Config/pdfium-version.env "$OUT_DIR/PDFium.xcframework/PDFIUM_REVISION.env"
rm -rf "$WORK_DIR"
echo "PDFium.xcframework packaged successfully."
