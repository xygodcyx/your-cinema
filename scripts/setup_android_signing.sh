#!/usr/bin/env bash
set -euo pipefail

# 生成/查看 Your Cinema Android 正式发布签名密钥（仅保存在本地 gitignore 目录，绝不提交到仓库）
# 用法：
#   ./scripts/setup_android_signing.sh                 生成密钥库与 android/key.properties（已存在则跳过）
#   ./scripts/setup_android_signing.sh --print-secrets 输出需填入 GitHub Actions Secrets 的 4 项值
#   ./scripts/setup_android_signing.sh --copy-base64   仅复制 ANDROID_KEYSTORE_BASE64 到系统剪贴板
#   ./scripts/setup_android_signing.sh --fingerprint   查看当前正式签名证书 SHA-256 指纹

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

KEYSTORE_PATH="$ROOT_DIR/android/app/upload-keystore.jks"
PROPS_PATH="$ROOT_DIR/android/key.properties"
MODE="init"
FORCE=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --print-secrets) MODE="print"; shift ;;
    --copy-base64) MODE="copy"; shift ;;
    --fingerprint) MODE="fingerprint"; shift ;;
    --force) FORCE=true; shift ;;
    -h|--help)
      sed -n '3,9p' "$0"
      exit 0
      ;;
    *)
      echo "未知参数: $1" >&2
      exit 1
      ;;
  esac
done

detect_java() {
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
  if [[ -n "${JAVA_HOME:-}" && -d "$JAVA_HOME/bin" ]]; then
    export PATH="$JAVA_HOME/bin:$PATH"
  fi
}

detect_java

read_prop() {
  local key="$1"
  grep -E "^${key}=" "$PROPS_PATH" | head -n 1 | cut -d'=' -f2-
}

if [[ "$MODE" == "init" ]]; then
  if [[ -f "$KEYSTORE_PATH" && -f "$PROPS_PATH" && "$FORCE" == false ]]; then
    echo "[signing] 已存在本地正式签名密钥库与 android/key.properties（未覆盖）。"
    echo "[signing] 运行 ./scripts/setup_android_signing.sh --print-secrets 查看 GitHub Secrets 配置值。"
    exit 0
  fi

  if [[ "$FORCE" == true ]]; then
    rm -f "$KEYSTORE_PATH" "$PROPS_PATH"
  fi

  ALIAS="your-cinema"
  PASS="$(openssl rand -hex 16)"

  keytool -genkeypair -v \
    -keystore "$KEYSTORE_PATH" \
    -storetype PKCS12 \
    -keyalg RSA \
    -keysize 2048 \
    -validity 10000 \
    -alias "$ALIAS" \
    -storepass "$PASS" \
    -keypass "$PASS" \
    -dname "CN=Your Cinema, OU=Release, O=Your Cinema, L=Internet, ST=Internet, C=CN" \
    >/dev/null 2>&1

  umask 077
  cat > "$PROPS_PATH" <<EOF
storePassword=$PASS
keyPassword=$PASS
keyAlias=$ALIAS
storeFile=upload-keystore.jks
EOF

  echo "[signing] 已生成本地正式签名密钥："
  echo "  - Keystore: android/app/upload-keystore.jks (gitignored)"
  echo "  - Config:   android/key.properties (gitignored)"
  echo "[signing] 请妥善备份上述两个文件，并运行 ./scripts/setup_android_signing.sh --print-secrets 将 4 项值写入 GitHub Repository Secrets。"
  exit 0
fi

if [[ ! -f "$KEYSTORE_PATH" || ! -f "$PROPS_PATH" ]]; then
  echo "尚未生成本地正式签名密钥，请先运行 ./scripts/setup_android_signing.sh" >&2
  exit 1
fi

STORE_PASS="$(read_prop storePassword)"
KEY_PASS="$(read_prop keyPassword)"
KEY_ALIAS="$(read_prop keyAlias)"

if [[ "$MODE" == "fingerprint" ]]; then
  keytool -list -v -keystore "$KEYSTORE_PATH" -storepass "$STORE_PASS" -alias "$KEY_ALIAS" \
    | grep -E "Owner:|Issuer:|SHA256:"
  exit 0
fi

B64="$(base64 < "$KEYSTORE_PATH" | tr -d '\r\n')"

if [[ "$MODE" == "copy" ]]; then
  if command -v pbcopy >/dev/null 2>&1; then
    printf '%s' "$B64" | pbcopy
    echo "[signing] 已复制 ANDROID_KEYSTORE_BASE64 到剪贴板（长度 ${#B64}）。"
  else
    printf '%s\n' "$B64"
  fi
  exit 0
fi

cat <<EOF
请到 GitHub 仓库 → Settings → Secrets and variables → Actions → New repository secret，添加以下 4 项：

1) ANDROID_KEY_ALIAS
$KEY_ALIAS

2) ANDROID_STORE_PASSWORD
$STORE_PASS

3) ANDROID_KEY_PASSWORD
$KEY_PASS

4) ANDROID_KEYSTORE_BASE64
$B64
EOF
