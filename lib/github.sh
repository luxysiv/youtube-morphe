# shellcheck shell=bash
# GitHub API + tải asset từ release.
# File này được source từ patch.sh, không chạy trực tiếp.

GH_HEADERS=(-H "User-Agent: node" -H "Accept: application/vnd.github+json")
if [ -n "$TOKEN" ]; then
  GH_HEADERS+=(-H "Authorization: Bearer $TOKEN")
fi

# GET GitHub API -> file, in ra HTTP status code.
gh_get() { # url outfile
  curl -sS -L --retry 5 --retry-delay 2 --retry-all-errors \
    -o "$2" -w '%{http_code}' "${GH_HEADERS[@]}" "$1"
}

# Lấy giá trị string RAW (giữ nguyên escape JSON) của key ở top-level.
json_raw_string() { # key < json
  awk -v key="\"$1\":" '
    {
      i = index($0, key)
      if (!i) next
      rest = substr($0, i + length(key))
      sub(/^[[:space:]]*/, "", rest)
      if (substr(rest, 1, 1) != "\"") exit
      out = ""; esc = 0
      for (j = 2; j <= length(rest); j++) {
        c = substr(rest, j, 1)
        if (esc) { out = out "\\" c; esc = 0 }
        else if (c == "\\") { esc = 1 }
        else if (c == "\"") { break }
        else { out = out c }
      }
      print out
      exit
    }'
}

# Danh sách tên asset trong release JSON (bỏ phần body để tránh nhiễu).
json_asset_names() {
  sed 's/"body":.*//' | grep -o '"name":"[^"]*"' | sed 's/^"name":"//; s/"$//'
}

# URL tải của asset có tên cho trước.
json_asset_url() { # name < json
  local name="$1" url
  while IFS= read -r url; do
    case "$url" in
      */"$name") printf '%s\n' "$url"; return 0 ;;
    esac
  done < <(sed 's/"body":.*//' | grep -o '"browser_download_url":"[^"]*"' | sed 's/^"browser_download_url":"//; s/"$//')
  return 1
}

# Tìm id của asset theo tên trong JSON array của /releases/{id}/assets.
json_asset_id_by_name() { # name < json
  local target="$1"
  awk -v target="$target" '
    {
      s = $0
      pos = 1
      while (1) {
        p = index(substr(s, pos), "\"name\":\"")
        if (p == 0) break
        start = pos + p - 1
        vstart = start + 8
        q = index(substr(s, vstart), "\"")
        if (q == 0) break
        nm = substr(s, vstart, q - 1)
        if (nm == target) {
          pre = substr(s, 1, start - 1)
          lp = 0; pp = 1
          while (1) {
            x = index(substr(pre, pp), "\"id\":")
            if (x == 0) break
            lp = pp + x - 1
            pp = lp + 1
          }
          if (lp > 0) {
            rest = substr(pre, lp + 5)
            num = ""
            for (k = 1; k <= length(rest); k++) {
              c = substr(rest, k, 1)
              if (c ~ /[0-9]/) num = num c
              else break
            }
            if (num != "") { print num; exit }
          }
        }
        pos = vstart + q
      }
    }'
}

fetch_latest_release() { # owner repo outfile
  local owner="$1" repo="$2" out="$3" code
  log "📦 Fetch release: $owner/$repo"
  code="$(gh_get "$API/repos/$owner/$repo/releases/latest" "$out")"
  [ "$code" = "200" ] || die "GitHub API error: $code ($owner/$repo)"
  grep -q '"assets":\[' "$out" || die "GitHub API trả về dữ liệu không hợp lệ"
}

select_asset_name() { # jsonfile kind
  local file="$1" kind="$2"
  case "$kind" in
    desktop)
      json_asset_names <"$file" | grep -i 'desktop' | grep '\.jar$' | head -n 1 || true
      ;;
    patches)
      json_asset_names <"$file" | grep '\.mpp$' | head -n 1 || true
      ;;
    apk)
      json_asset_names <"$file" | grep '\.apk$' | head -n 1 || true
      ;;
    microg)
      # Morphe microG publishes multiple ABI/icon variants. Prefer the universal
      # APK (microg-<ver>.apk) and avoid arch/noicon-specific builds.
      json_asset_names <"$file" | grep '\.apk$' | grep -iv 'arm64\|armeabi\|x86\|noicon' | head -n 1 || \
        json_asset_names <"$file" | grep '\.apk$' | head -n 1 || true
      ;;
    apkeditor)
      json_asset_names <"$file" | grep -i '^APKEditor.*\.jar$' | grep -iv 'sources' | head -n 1 || true
      ;;
    *)
      return 1
      ;;
  esac
}

download_asset() { # url name
  local url="$1" name="$2"

  case "$url" in
    https://github.com/* | https://objects.githubusercontent.com/* | https://release-assets.githubusercontent.com/*) ;;
    *) die "❌ Asset host không đáng tin: $url" ;;
  esac

  if [ -f "$name" ] && [ "$(wc -c <"$name")" -ge "$MIN_FILE_SIZE" ]; then
    log "⚡ Skip cached: $name"
    GH_ASSET_PATH="$name"
    return 0
  fi
  rm -f "$name" "$name.part"

  curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors \
    -A "node" -H "Accept: */*" -C - -o "$name.part" "$url" ||
    die "Download failed: $url"

  [ "$(wc -c <"$name.part")" -ge "$MIN_FILE_SIZE" ] || {
    rm -f "$name.part"
    die "Downloaded file quá nhỏ: $name"
  }

  mv -f "$name.part" "$name"
  log "✅ Done: $name"
  GH_ASSET_PATH="$name"
}

# Tải asset mới nhất khớp `kind`, set GH_ASSET_PATH / GH_TAG / GH_BODY.
download_latest_asset() { # owner repo kind
  local owner="$1" repo="$2" kind="$3"
  local meta="$TMP_DIR/release-$repo.json" name url tag

  fetch_latest_release "$owner" "$repo" "$meta"

  tag="$(json_raw_string tag_name <"$meta")"
  name="$(select_asset_name "$meta" "$kind")"
  [ -n "$name" ] || die "❌ Không tìm thấy asset ($kind) trong $owner/$repo"

  log "🎯 Selected: $name"

  url="$(json_asset_url "$name" <"$meta" || true)"
  if [ -z "$url" ]; then
    url="https://github.com/$owner/$repo/releases/download/$tag/$name"
  fi

  download_asset "$url" "$name"

  GH_TAG="$tag"
  GH_BODY="$(json_raw_string body <"$meta" || true)"
}
