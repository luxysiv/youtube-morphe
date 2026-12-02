# shellcheck shell=bash
# Trạng thái release: marker + kiểm tra patches version đã release chưa.
# File này được source từ patch.sh, không chạy trực tiếp.

build_patches_marker() { # patchesTag
  # Tag release dùng chung theo morphe-patches version, nên marker phải kèm
  # tên app để phân biệt release của các app khác nhau cùng patches version.
  printf '<!-- patches-version: %s app: %s -->' "$1" "${ARTIFACT_PREFIX:-youtube}"
}

is_patches_version_already_released() { # patchesTag
  local tag="$1" marker json count page

  [ -n "$tag" ] || return 1

  if [ -z "$TOKEN" ] || [ -z "$REPO" ]; then
    log "⚠️ Missing GITHUB_TOKEN/GITHUB_REPOSITORY - bỏ qua kiểm tra patch cũ/mới"
    return 1
  fi

  marker="$(build_patches_marker "$tag")"

  for page in 1 2 3 4 5; do
    json="$TMP_DIR/releases-$page.json"
    gh_get "$API/repos/$REPO/releases?per_page=30&page=$page" "$json" >/dev/null || return 1

    grep -qF "$marker" "$json" && return 0

    count="$(grep -o '"tag_name"' "$json" | wc -l | tr -d ' ')"
    [ "$count" -lt 30 ] && break
  done

  return 1
}
