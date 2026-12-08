#!/usr/bin/env bash
#
# Patch YouTube (hoặc app khác) via Morphe CLI — bash + curl + sed/awk.
# Chrome/Node là tùy chọn: nếu có, script dùng để lấy cookie vượt Cloudflare APKMirror.
#
# Cấu trúc:
#   patch.sh              entrypoint
#   config/apps/*.conf    profile app (thêm app mới = thêm file)
#   config/aliases.conf   alias app (vd. ytmusic -> youtube-music)
#   config/signing.conf   cấu hình ký APK
#   lib/common.sh         biến dùng chung + log/die
#   lib/config.sh         nạp profile + env override
#   lib/github.sh         GitHub API + tải asset
#   lib/state.sh          marker + kiểm tra patches version
#   lib/versions.sh       parse/chọn version
#   lib/apkmirror.sh      APKMirror + cache + merge bundle
#   lib/morphe.sh         gọi Morphe CLI
#   lib/signing.sh        ký APK bằng keystore
#   lib/release.sh        tạo release + upload
#   lib/main.sh           luồng chính
#
# Logic:
#   1. Tải morphe-desktop (CLI) + morphe-patches mới nhất từ GitHub.
#   2. Bỏ qua nếu đúng version patches đã từng release (theo từng app).
#   3. Lấy danh sách version tương thích của app, chọn version mới nhất.
#   4. Tải file gốc (chưa patch) từ APKMirror (cache theo app + version).
#      - Nhận biết variant APK hay BUNDLE.
#      - Nếu là bundle (split APK) thì merge bằng APKEditor.
#   5. Patch APK bằng Morphe CLI.
#   6. Ký APK bằng keystore nếu có cấu hình.
#   7. Upload APK đã patch + MicroG lên GitHub Release (tag theo version patches).
#
# Yêu cầu: bash, curl, java (21+), sed, awk, grep, coreutils, unzip (hoặc jar).
# Tùy chọn: node + npm + Chrome/Chromium (xvfb nếu chạy headless) để lấy cookie
# Cloudflare ổn định; thiếu các thứ này script vẫn chạy với header trình duyệt.

set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

# shellcheck source=lib/common.sh
source "$ROOT_DIR/lib/common.sh"
# shellcheck source=lib/config.sh
source "$ROOT_DIR/lib/config.sh"
# shellcheck source=config/signing.conf
source "$ROOT_DIR/config/signing.conf"
# shellcheck source=lib/github.sh
source "$ROOT_DIR/lib/github.sh"
# shellcheck source=lib/state.sh
source "$ROOT_DIR/lib/state.sh"
# shellcheck source=lib/versions.sh
source "$ROOT_DIR/lib/versions.sh"
# shellcheck source=lib/apkmirror.sh
source "$ROOT_DIR/lib/apkmirror.sh"
# shellcheck source=lib/morphe.sh
source "$ROOT_DIR/lib/morphe.sh"
# shellcheck source=lib/signing.sh
source "$ROOT_DIR/lib/signing.sh"
# shellcheck source=lib/release.sh
source "$ROOT_DIR/lib/release.sh"
# shellcheck source=lib/main.sh
source "$ROOT_DIR/lib/main.sh"

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  TARGET_APP="${1:-${TARGET_APP:-youtube}}"
fi
TARGET_APP="${TARGET_APP:-youtube}"
configure_target

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
