# shellcheck shell=bash
# Biến dùng chung + helper cơ bản.
# File này được source từ patch.sh, không chạy trực tiếp.

# Cloudflare trên APKMirror chặn curl trần bằng 403 "Just a moment...".
# Dùng UA/client hints mới + HTTP/2; cookie cf_clearance (nếu có) do apkmirror.sh quản lý.
UA="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
UA_CH_UA='"Chromium";v="131", "Not_A Brand";v="24"'
CURL_HTTP2_OPT=""
if curl --version 2>/dev/null | grep -q 'HTTP2'; then
  CURL_HTTP2_OPT="--http2"
fi

API="https://api.github.com"
TOKEN="${GITHUB_TOKEN:-}"
REPO="${GITHUB_REPOSITORY:-}"

CACHE_DIR="${CACHE_DIR:-$ROOT_DIR/downloads}"
MIN_APK_SIZE=$((1024 * 1024)) # 1 MB
MIN_FILE_SIZE=1024

TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

log() { printf '%s\n' "$*"; }
# Log ra stderr cho các hàm có stdout được gán vào biến (không làm bẩn dữ liệu).
log_err() { printf '%s\n' "$*" >&2; }
die() {
  printf '\n❌ ERROR: %s\n' "$*" >&2
  exit 1
}
