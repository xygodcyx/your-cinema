#!/usr/bin/env bash
set -euo pipefail

# Your Cinema 跨平台 Release 打包脚本（macOS / Linux）
# 支持打包：Android (arm64 APK + universal APK + AAB)、macOS (.dmg + .zip)
# 配合 --publish 推送 tag vX.Y.Z 自动触发 GitHub Actions 同时打包 macOS + Windows + Android 并发布 Release

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

TARGETS="auto"
NEW_VERSION=""
SKIP_TESTS=false
PUBLISH_TAG=false
PUBLISH_PATCH=false
FORCE_RELEASE=false

usage() {
  cat <<'EOF'
用法: ./scripts/release.sh [选项]

选项:
  --targets <auto|all|android|macos|windows>  指定构建目标（默认 auto：自动构建当前系统支持的目标）
  --version <X.Y.Z>                         更新 pubspec.yaml 版本号并打包（例如 1.8.0）
  --skip-tests                              跳过 flutter analyze / test
  --publish                                 提交版本改动并推送 git tag v<version>，触发 GitHub Actions 三端整包发布
  --force-release                           即使仅修改了 Dart/资源代码，也强制发布整包底座（配合 --publish）
  --patch                                   推送热更新 tag（patch-*），触发 GitHub Actions 三端 Shorebird 原子热更新
  -h, --help                                显示帮助
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --targets)
      TARGETS="${2:-auto}"
      shift 2
      ;;
    --version)
      NEW_VERSION="${2:-}"
      shift 2
      ;;
    --skip-tests)
      SKIP_TESTS=true
      shift
      ;;
    --publish)
      PUBLISH_TAG=true
      shift
      ;;
    --patch)
      PUBLISH_PATCH=true
      shift
      ;;
    --force-release)
      FORCE_RELEASE=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "未知参数: $1" >&2
      usage
      exit 1
      ;;
  esac
done

# 自动探测 macOS / Linux 下的 JAVA_HOME 与 ANDROID_HOME
detect_android_env() {
  if [[ -z "${JAVA_HOME:-}" ]]; then
    if [[ -d "/Applications/Android Studio.app/Contents/jbr/Contents/Home" ]]; then
      export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
    elif command -v /usr/libexec/java_home >/dev/null 2>&1; then
      JAVA_FOUND="$(/usr/libexec/java_home 2>/dev/null || true)"
      if [[ -n "$JAVA_FOUND" ]]; then
        export JAVA_HOME="$JAVA_FOUND"
      fi
    fi
  fi

  if [[ -z "${ANDROID_HOME:-}" ]]; then
    if [[ -d "$HOME/Library/Android/sdk" ]]; then
      export ANDROID_HOME="$HOME/Library/Android/sdk"
    elif [[ -d "$HOME/Android/Sdk" ]]; then
      export ANDROID_HOME="$HOME/Android/Sdk"
    fi
  fi

  if [[ -n "${ANDROID_HOME:-}" && -d "$ANDROID_HOME/platform-tools" ]]; then
    export PATH="$ANDROID_HOME/platform-tools:$PATH"
  fi
}

bump_version() {
  local target_ver="$1"
  if [[ ! "$target_ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\+[0-9]+)?$ ]]; then
    echo "版本号格式无效: $target_ver（示例：1.1.0 或 1.1.0+2）" >&2
    exit 1
  fi
  local current_line build_num next_ver
  current_line="$(grep -E '^version:' pubspec.yaml | head -n 1)"
  if [[ "$target_ver" == *"+"* ]]; then
    next_ver="$target_ver"
  else
    build_num="$(echo "$current_line" | sed -E 's/.*\+([0-9]+).*/\1/')"
    if [[ ! "$build_num" =~ ^[0-9]+$ ]]; then
      build_num=0
    fi
    next_ver="${target_ver}+$((build_num + 1))"
  fi

  python3 - "$next_ver" <<'PY'
import os, re, sys
new_ver = sys.argv[1]
ver_name = new_ver.split("+", 1)[0]
with open("pubspec.yaml", "r", encoding="utf-8") as f:
    text = f.read()
updated = re.sub(r"^version:\s*.*$", f"version: {new_ver}", text, count=1, flags=re.M)
with open("pubspec.yaml", "w", encoding="utf-8") as f:
    f.write(updated)
app_ver_path = "lib/core/app_version.dart"
if os.path.exists(app_ver_path):
    with open(app_ver_path, "r", encoding="utf-8") as f:
        av = f.read()
    av = re.sub(
        r"const String kFallbackAppVersion = '[^']+';",
        f"const String kFallbackAppVersion = '{ver_name}';",
        av,
        count=1,
    )
    with open(app_ver_path, "w", encoding="utf-8") as f:
        f.write(av)
PY
  echo "[release] 更新 pubspec.yaml 版本号 -> $next_ver"
}

if [[ "$PUBLISH_TAG" == true && "$FORCE_RELEASE" == false && -f shorebird.yaml ]] && ! grep -q "REPLACE_WITH_SHOREBIRD_APP_ID" shorebird.yaml; then
  PREV_V_TAG="$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null || true)"
  if [[ -n "$PREV_V_TAG" ]]; then
    CHANGED_FILES="$(git diff --name-only "${PREV_V_TAG}..HEAD")"
    if [[ -n "$CHANGED_FILES" ]] && ! printf '%s\n' "$CHANGED_FILES" | grep -Eq '^(android/|macos/|windows/|ios/|linux/|assets/|shorebird\.yaml$|pubspec\.lock$)'; then
      echo "[release] 自 ${PREV_V_TAG} 以来仅改动了 Dart 代码，无需发布 GitHub 整包（发整包会让客户端重新下载安装）。" >&2
      echo "[release] 请直接运行 ./scripts/release.sh --patch 走三端无感热更新；如确需刷新底座包，请追加 --force-release。" >&2
      exit 1
    fi
  fi
fi

if [[ -n "$NEW_VERSION" ]]; then
  bump_version "$NEW_VERSION"
fi

RAW_VERSION="$(grep -E '^version:' pubspec.yaml | head -n 1 | awk '{print $2}')"
VERSION_NAME="${RAW_VERSION%%+*}"
TAG_NAME="v${VERSION_NAME}"
OUT_DIR="$ROOT_DIR/dist/${TAG_NAME}"
mkdir -p "$OUT_DIR"

HOST_OS="$(uname -s)"
detect_android_env

echo "[release] 版本: ${RAW_VERSION} (${TAG_NAME})"
echo "[release] 输出目录: ${OUT_DIR}"

if [[ "$PUBLISH_PATCH" == true && "$PUBLISH_TAG" == true ]]; then
  echo "[release] --publish（整包底座）与 --patch（热更新补丁）二选一，不可同时使用。" >&2
  exit 1
fi

if [[ "$PUBLISH_PATCH" == true ]]; then
  if [[ -n "$NEW_VERSION" ]]; then
    echo "[hotfix] 热更新补丁不要修改版本号（请去掉 --version，直接基于当前底座 ${RAW_VERSION} 推送 --patch）。" >&2
    exit 1
  fi
  if [[ ! -f shorebird.yaml ]] || grep -q "REPLACE_WITH_SHOREBIRD_APP_ID" shorebird.yaml; then
    echo "[hotfix] shorebird.yaml 尚未初始化真实 app_id，请先运行 shorebird login && shorebird init --force" >&2
    exit 1
  fi
  if [[ -n "$(git status --porcelain)" ]]; then
    echo "[hotfix] 检测到未提交改动，请先提交并推送后再发布热更新补丁。" >&2
    exit 1
  fi
  if git tag --points-at HEAD | grep -qx "$TAG_NAME"; then
    echo "[hotfix] 当前提交已是底座版本 ${TAG_NAME}，无需重复推热更新补丁；请等之后有新的 Dart/资源提交时再运行 --patch。" >&2
    exit 1
  fi
  PATCH_TAG="patch-${TAG_NAME}-$(date +%Y%m%d%H%M%S)"
  git push
  git tag -a "$PATCH_TAG" -m "Hotfix patch for ${RAW_VERSION}"
  git push origin "$PATCH_TAG"
  echo "[hotfix] 已推送 ${PATCH_TAG}，GitHub Actions 将为底座 ${RAW_VERSION} 并行下发 Android / macOS / Windows 热更新补丁。"
  exit 0
fi

if [[ "$PUBLISH_TAG" == true ]]; then
  if [[ -n "$(git status --porcelain)" ]]; then
    git add pubspec.yaml
    if [[ -f lib/core/app_version.dart ]]; then
      git add lib/core/app_version.dart
    fi
    if [[ -n "$(git diff --cached --name-only)" ]]; then
      git commit -m "chore(release): 发布 ${TAG_NAME}"
      git push
    fi
  fi
  if git rev-parse "$TAG_NAME" >/dev/null 2>&1; then
    echo "[release] Tag ${TAG_NAME} 已存在，直接推送以触发工作流"
  else
    git tag -a "$TAG_NAME" -m "Release ${TAG_NAME}"
  fi
  git push origin "$TAG_NAME"
  echo "[release] 已推送 ${TAG_NAME}，GitHub Actions 将自动并行打包 macOS / Windows / Android 并发布 GitHub Release。"
  exit 0
fi

flutter --no-version-check pub get

if [[ "$SKIP_TESTS" == false ]]; then
  echo "[release] 运行静态检查与单元测试..."
  flutter --no-version-check analyze
  flutter --no-version-check test
fi

BUILD_ANDROID=false
BUILD_MACOS=false
BUILD_WINDOWS=false

case "$TARGETS" in
  auto|all)
    BUILD_ANDROID=true
    if [[ "$HOST_OS" == "Darwin" ]]; then
      BUILD_MACOS=true
    fi
    if [[ "$TARGETS" == "all" ]]; then
      BUILD_WINDOWS=true
    fi
    ;;
  *)
    IFS=',' read -ra PARTS <<< "$TARGETS"
    for part in "${PARTS[@]}"; do
      case "$part" in
        android) BUILD_ANDROID=true ;;
        macos|mac) BUILD_MACOS=true ;;
        windows|win) BUILD_WINDOWS=true ;;
        *)
          echo "不支持的目标: $part" >&2
          exit 1
          ;;
      esac
    done
    ;;
esac

BUILT_COUNT=0

# ==================== 1. Android ====================
if [[ "$BUILD_ANDROID" == true ]]; then
  echo "[release] 开始打包 Android (Release APK + Split-ABI + AAB)..."
  APK_DIR="$ROOT_DIR/build/app/outputs/flutter-apk"
  AAB_PATH="$ROOT_DIR/build/app/outputs/bundle/release/app-release.aab"

  flutter --no-version-check build apk --release --split-per-abi --dart-define=APP_VERSION="${VERSION_NAME}"
  flutter --no-version-check build apk --release --dart-define=APP_VERSION="${VERSION_NAME}"

  rm -f "$AAB_PATH"
  if ! flutter --no-version-check build appbundle --release --dart-define=APP_VERSION="${VERSION_NAME}"; then
    if [[ -s "$AAB_PATH" && ! -d "${ANDROID_HOME:-}/cmdline-tools" ]]; then
      echo "[release] 提示：Gradle 已成功生成 AAB，但本机缺少 Android cmdline-tools 导致 Flutter 符号校验跳过，继续收集产物。"
    else
      echo "[release] Android AAB 构建失败" >&2
      exit 1
    fi
  fi

  if [[ -f "$APK_DIR/app-arm64-v8a-release.apk" ]]; then
    cp "$APK_DIR/app-arm64-v8a-release.apk" "$OUT_DIR/your-cinema-${TAG_NAME}-android-arm64-v8a.apk"
    BUILT_COUNT=$((BUILT_COUNT + 1))
  fi
  if [[ -f "$APK_DIR/app-armeabi-v7a-release.apk" ]]; then
    cp "$APK_DIR/app-armeabi-v7a-release.apk" "$OUT_DIR/your-cinema-${TAG_NAME}-android-armeabi-v7a.apk"
    BUILT_COUNT=$((BUILT_COUNT + 1))
  fi
  if [[ -f "$APK_DIR/app-release.apk" ]]; then
    cp "$APK_DIR/app-release.apk" "$OUT_DIR/your-cinema-${TAG_NAME}-android-universal.apk"
    BUILT_COUNT=$((BUILT_COUNT + 1))
  fi
  if [[ -f "$AAB_PATH" ]]; then
    cp "$AAB_PATH" "$OUT_DIR/your-cinema-${TAG_NAME}-android.aab"
    BUILT_COUNT=$((BUILT_COUNT + 1))
  fi
fi

# ==================== 2. macOS ====================
if [[ "$BUILD_MACOS" == true ]]; then
  if [[ "$HOST_OS" != "Darwin" ]]; then
    echo "[release] 跳过 macOS：当前系统非 macOS（可用 --publish 通过 GitHub Actions 云端打包）"
  elif ! xcodebuild -version >/dev/null 2>&1; then
    echo "[release] 跳过 macOS：未检测到完整 Xcode（请安装 Xcode 或执行 ./scripts/release.sh --publish 走云端三端打包）"
    if [[ "$TARGETS" == "macos" || "$TARGETS" == "mac" ]]; then
      exit 1
    fi
  else
    echo "[release] 开始打包 macOS (.app / .dmg / .zip)..."
    flutter --no-version-check config --enable-macos-desktop >/dev/null
    flutter --no-version-check build macos --release --dart-define=APP_VERSION="${VERSION_NAME}"

    APP_PATH="$(find "$ROOT_DIR/build/macos/Build/Products/Release" -maxdepth 1 -name '*.app' | head -n 1)"
    if [[ -z "$APP_PATH" || ! -d "$APP_PATH" ]]; then
      echo "[release] 未找到 macOS .app 产物" >&2
      exit 1
    fi

    ZIP_OUT="$OUT_DIR/your-cinema-${TAG_NAME}-macos.zip"
    STAGE_DIR="$(mktemp -d)"
    ditto "$APP_PATH" "$STAGE_DIR/Your Cinema.app"
    ditto -c -k --sequesterRsrc --keepParent "$STAGE_DIR/Your Cinema.app" "$ZIP_OUT"
    BUILT_COUNT=$((BUILT_COUNT + 1))

    if command -v hdiutil >/dev/null 2>&1; then
      ln -s /Applications "$STAGE_DIR/Applications"
      DMG_OUT="$OUT_DIR/your-cinema-${TAG_NAME}-macos.dmg"
      rm -f "$DMG_OUT"
      hdiutil create -volname "Your Cinema ${TAG_NAME}" -srcfolder "$STAGE_DIR" -ov -format UDZO "$DMG_OUT" >/dev/null
      BUILT_COUNT=$((BUILT_COUNT + 1))
    fi
    rm -rf "$STAGE_DIR"
  fi
fi

# ==================== 3. Windows ====================
if [[ "$BUILD_WINDOWS" == true ]]; then
  echo "[release] 提示：Flutter Windows 产物需在 Windows 主机运行 scripts/release.ps1，或执行 ./scripts/release.sh --publish 通过 GitHub Actions 自动打包三端。"
fi

# 生成 SHA256 校验文件与两次 Release 间的提交更新日志
if [[ "$BUILT_COUNT" -gt 0 ]]; then
  bash "$ROOT_DIR/scripts/generate_release_notes.sh" "$TAG_NAME" > "$OUT_DIR/RELEASE_NOTES.md"
  (
    cd "$OUT_DIR"
    rm -f SHA256SUMS.txt
    if command -v shasum >/dev/null 2>&1; then
      shasum -a 256 your-cinema-* > SHA256SUMS.txt
    elif command -v sha256sum >/dev/null 2>&1; then
      sha256sum your-cinema-* > SHA256SUMS.txt
    fi
  )
  echo ""
  echo "[release] 打包完成，产物清单："
  ls -lh "$OUT_DIR"
else
  echo "[release] 未生成任何产物。" >&2
  exit 1
fi
