# shellcheck shell=bash
# Biến dùng chung + helper cơ bản.
# File này được source từ patch.sh, không chạy trực tiếp.

UA="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"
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
die() {
  printf '\n❌ ERROR: %s\n' "$*" >&2
  exit 1
}
