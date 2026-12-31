# shellcheck shell=bash
# Tạo release + upload asset lên GitHub.
# File này được source từ patch.sh, không chạy trực tiếp.

build_release_body() { # patchesTag rawBody [appVersion] -> body (JSON-escaped)
  local tag="${1:-unknown}" notes="${2:-}" app_version="${3:-}" marker
  marker="$(build_patches_marker "$tag")"
  [ -n "$notes" ] || notes="_Không có ghi chú release._"

  printf '## 📦 Morphe Patches — %s\\n**Patches version:** `%s`' "${APP_NAME:-App}" "$tag"
  if [ -n "$app_version" ]; then
    printf '\\n**App version:** `%s`' "$app_version"
  fi
  # Giới thiệu/thay đổi của Morphe thường rất dài: thu gọn trong <details>,
  # chỉ mở ra khi người dùng bấm vào.
  printf '\\n\\n<details>\\n<summary>📝 Giới thiệu Morphe Patches (bấm để xem)</summary>\\n\\n%s\\n\\n</details>\\n\\n%s' \
    "$notes" "$marker"
}

get_or_create_release() { # tag body
  local tag="$1" body="$2" resp="$TMP_DIR/release-target.json" code payload

  code="$(gh_get "$API/repos/$REPO/releases/tags/$tag" "$resp")"

  if [ "$code" = "404" ]; then
    log "🆕 Creating release: $tag"
    payload="$TMP_DIR/release-payload.json"
    printf '{"tag_name":"%s","name":"%s","body":"%s","draft":false,"prerelease":false}' \
      "$tag" "$tag" "$body" >"$payload"

    code="$(curl -sS -o "$resp" -w '%{http_code}' --retry 5 --retry-delay 2 --retry-all-errors \
      -X POST "${GH_HEADERS[@]}" -H "Content-Type: application/json" \
      --data-binary @"$payload" "$API/repos/$REPO/releases")"
    [ "$code" = "201" ] || die "Tạo release thất bại (HTTP $code)"
  elif [ "$code" = "200" ]; then
    local id
    id="$(grep -o '"id":[0-9]*' "$resp" | head -n 1 | cut -d: -f2)"
    [ -n "$id" ] || die "Không lấy được release id"

    log "📝 Updating release body: $tag"
    payload="$TMP_DIR/release-payload.json"
    printf '{"body":"%s"}' "$body" >"$payload"

    code="$(curl -sS -o "$resp" -w '%{http_code}' --retry 5 --retry-delay 2 --retry-all-errors \
      -X PATCH "${GH_HEADERS[@]}" -H "Content-Type: application/json" \
      --data-binary @"$payload" "$API/repos/$REPO/releases/$id")"
    [ "$code" = "200" ] || die "Cập nhật release thất bại (HTTP $code)"
  else
    die "GitHub API error: $code (release $tag)"
  fi

  RELEASE_ID="$(grep -o '"id":[0-9]*' "$resp" | head -n 1 | cut -d: -f2)"
  UPLOAD_URL="$(json_raw_string upload_url <"$resp" | sed 's/{?name,label}$//')"
  [ -n "$RELEASE_ID" ] || die "Không lấy được release id"
  [ -n "$UPLOAD_URL" ] || die "Không lấy được upload_url"
}

urlencode_name() {
  printf '%s' "$1" | sed -e 's/%/%25/g' -e 's/ /%20/g'
}

upload_with_replace() { # file
  local file="$1" name assets aid
  name="$(basename "$file")"

  assets="$TMP_DIR/release-assets.json"
  gh_get "$API/repos/$REPO/releases/$RELEASE_ID/assets" "$assets" >/dev/null ||
    die "Không lấy được danh sách asset"

  aid="$(json_asset_id_by_name "$name" <"$assets" || true)"
  if [ -n "$aid" ]; then
    log "♻️ Replace: $name"
    curl -fsS -X DELETE "${GH_HEADERS[@]}" "$API/repos/$REPO/releases/assets/$aid" >/dev/null ||
      die "Xoá asset cũ thất bại: $name"
  fi

  log "📤 Upload: $name"
  curl -fsS -X POST --retry 5 --retry-delay 2 --retry-all-errors \
    "${GH_HEADERS[@]}" \
    -H "Content-Type: application/vnd.android.package-archive" \
    -T "$file" \
    "$UPLOAD_URL?name=$(urlencode_name "$name")" >/dev/null ||
    die "Upload thất bại: $name"
}

upload_apk_release() { # version apkPath patchesTag patchesBody
  local version="$1" apk_path="$2" patches_tag="$3" patches_body="$4"
  local tag body microg

  [ -n "$TOKEN" ] || die "Missing GITHUB_TOKEN"
  [ -n "$REPO" ] || die "Missing GITHUB_REPOSITORY"
  [ -n "$patches_tag" ] || die "Missing morphe-patches version"

  # Tag release chính là version của morphe-patches (vd: v2.4.0), không phải
  # version app và không có prefix app.
  tag="$patches_tag"
  body="$(build_release_body "$patches_tag" "$patches_body" "$version")"

  get_or_create_release "$tag" "$body"

  upload_with_replace "$apk_path"

  log "📦 Fetch MicroG..."
  download_latest_asset "MorpheApp" "morphe-microg" "microg"
  microg="$GH_ASSET_PATH"

  upload_with_replace "$microg"

  log "✅ Release done"
}
