# shellcheck shell=bash
# Luồng chính: tải tool → chọn version → tải APK → patch → release.
# File này được source từ patch.sh, không chạy trực tiếp.

main() {
  local desktop patches patches_tag patches_body versions selected apk final_name final_path

  log "🚀 START"
  log "📱 APP: $APP_NAME ($APP_PACKAGE)"
  log "🔗 APKMirror: ${APKMIRROR_ORG}/${APKMIRROR_APP}/${APKMIRROR_FILE_PREFIX}"
  log ""

  # 1. Desktop CLI
  log "🌐 FETCH: morphe-desktop"
  download_latest_asset "MorpheApp" "morphe-desktop" "desktop"
  desktop="$GH_ASSET_PATH"
  log "📦 desktop: $desktop"

  # 2. Patches (kèm metadata release)
  log "🌐 FETCH: morphe-patches"
  download_latest_asset "MorpheApp" "morphe-patches" "patches"
  patches="$GH_ASSET_PATH"
  patches_tag="$GH_TAG"
  patches_body="$GH_BODY"

  log "📦 PATCHES: $patches"
  log "🏷️ Patches version: ${patches_tag:-unknown}"
  [ -n "$patches_tag" ] || die "Không lấy được version morphe-patches"
  log "🏷️ Release tag: $patches_tag"

  # 2b. Bỏ qua nếu version patches này đã release
  if is_patches_version_already_released "$patches_tag"; then
    log ""
    log "⏭️ SKIP: patches $patches_tag đã release cho $APP_NAME."
    log "──────────────"
    return 0
  fi

  # 3. Extract versions
  log "⬇️ Extract versions (list-versions)..."

  local versions_file="$TMP_DIR/versions.txt"
  java -jar "$desktop" list-versions -f "$APP_PACKAGE" --patches="$patches" \
    >"$versions_file" 2>&1 || {
    cat "$versions_file" >&2
    die "list-versions thất bại"
  }

  versions="$(extract_versions "$versions_file")"
  [ -n "$versions" ] || die "No versions found from desktop"

  log "📋 ALL VERSIONS:"
  printf '%s\n' "$versions" | awk '{ print " -", $1 }'

  selected="$(printf '%s\n' "$versions" | pick_latest_version)"
  [ -n "$selected" ] || die "Failed to pick latest version"

  log ""
  log "➡️ TARGET: $APP_NAME $selected"

  # 4. Download APK
  log "🌐 SOURCE: APKMirror"
  download_apk "$selected"
  apk="$APK_PATH"
  log "📦 APK: $apk"

  # 5. Patch
  log "⬇️ PATCHING..."
  patch_apk "$desktop" "$patches" "$apk"
  log "📦 PATCHED: $PATCHED_APK"

  # 6. Rename / copy
  final_name="${ARTIFACT_PREFIX:-youtube}-${selected}-morphe.apk"
  final_path="$ROOT_DIR/$final_name"
  cp -f "$PATCHED_APK" "$final_path"
  log "📝 FINAL: $final_path"

  # 7. Ký APK (bỏ qua nếu chưa cấu hình keystore)
  sign_apk "$final_path"

  # 8. Upload release
  log "🚀 UPLOAD RELEASE..."
  upload_apk_release "$selected" "$final_path" "$patches_tag" "$patches_body"

  # 9. Done
  log ""
  log "🎉 DONE"
  log "──────────────"
  log "➡️ VERSION: $selected"
  log "📦 desktop-cli: $desktop"
  log "📦 PATCHES: $patches"
  log "📦 ORIGINAL: $apk"
  log "📦 PATCHED: $PATCHED_APK"
  log "📦 OUTPUT: $final_path"
}
