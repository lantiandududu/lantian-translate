#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DISPLAY_NAME="岚天翻译"
EXEC_NAME="LantianTranslate"
BUNDLE_ID="com.lantian.translate"
VERSION="1.0.0"

DIST_DIR="${PROJECT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_DISPLAY_NAME}.app"
WORK_ICON_DIR="${PROJECT_DIR}/.build/AppIcon.iconset"
ICNS_OUT="${PROJECT_DIR}/.build/AppIcon.icns"

echo "==> 1/4 编译 Release 二进制..."
cd "${PROJECT_DIR}"
swift build -c release --product "${EXEC_NAME}"

BIN_PATH="$(swift build -c release --show-bin-path)/${EXEC_NAME}"
if [[ ! -x "${BIN_PATH}" ]]; then
    echo "错误：未找到编译产物 ${BIN_PATH}" >&2
    exit 1
fi

echo "==> 2/4 生成应用图标..."
rm -rf "${WORK_ICON_DIR}" "${ICNS_OUT}"
swift "${PROJECT_DIR}/scripts/generate_icon.swift" "${WORK_ICON_DIR}"
iconutil -c icns "${WORK_ICON_DIR}" -o "${ICNS_OUT}"

echo "==> 3/4 组装 ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

cp "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/${EXEC_NAME}"
chmod +x "${APP_BUNDLE}/Contents/MacOS/${EXEC_NAME}"
cp "${ICNS_OUT}" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"

cat > "${APP_BUNDLE}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_DISPLAY_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${EXEC_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_DISPLAY_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>岚天翻译需要录屏权限来冻结屏幕并离线识别你框选区域内的文字。</string>
</dict>
</plist>
PLIST

FORCE_ADHOC=0
INSTALL_LOCAL=0
for arg in "$@"; do
    case "$arg" in
        --install) INSTALL_LOCAL=1 ;;
        --adhoc) FORCE_ADHOC=1 ;;
    esac
done

echo "==> 4/4 本地签名校验..."
SIGN_IDENTITY=""
if [[ "${FORCE_ADHOC}" -eq 0 ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development:/ {print $2; exit}')"
fi
if [[ -n "${SIGN_IDENTITY}" ]]; then
    echo "使用本机固定开发证书签名（以后更新版本无需重授系统权限）..."
    codesign --force --deep --sign "${SIGN_IDENTITY}" --identifier "${BUNDLE_ID}" "${APP_BUNDLE}"
else
    echo "使用干净的 ad-hoc 签名（不含任何个人证书信息）..."
    codesign --force --deep --sign - --identifier "${BUNDLE_ID}" "${APP_BUNDLE}"
fi
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "✅ 打包完成：${APP_BUNDLE}"

if [[ "${INSTALL_LOCAL}" -eq 1 ]]; then
    TARGET="/Applications/${APP_DISPLAY_NAME}.app"
    echo "==> 安装到 ${TARGET}..."
    rm -rf "${TARGET}"
    ditto "${APP_BUNDLE}" "${TARGET}"
    echo "✅ 已安装到 ${TARGET}"
fi
