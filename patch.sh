#!/usr/bin/env bash
#
# Patch YouTube (hoặc app khác) via Morphe CLI — pure bash (curl + sed/awk, no Node/Playwright).
#
# Logic tương đương bản Node cũ:
#   1. Tải morphe-desktop (CLI) + morphe-patches mới nhất từ GitHub.
#   2. Bỏ qua nếu đúng version patches đã từng release (theo từng app).
#   3. Lấy danh sách version tương thích của app, chọn version mới nhất.
#   4. Tải file gốc (chưa patch) từ APKMirror (cache theo app + version).
#      - Nhận biết variant APK hay BUNDLE.
#      - Nếu là bundle (split APK) thì merge bằng APKEditor.
#   5. Patch APK bằng Morphe CLI.
#   6. Upload APK đã patch + MicroG lên GitHub Release (tag theo version patches).
#
# Yêu cầu: bash, curl, java (21+), sed, awk, grep, coreutils, unzip (hoặc jar).

set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

UA="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"
API="https://api.github.com"
TOKEN="${GITHUB_TOKEN:-}"
REPO="${GITHUB_REPOSITORY:-}"

CACHE_DIR="$ROOT_DIR/downloads"
MIN_APK_SIZE=$((1024 * 1024)) # 1 MB
MIN_FILE_SIZE=1024

# App mặc định. Có thể override bằng env hoặc arg:
#   TARGET_APP=youtube-music bash patch.sh
#   bash patch.sh messenger
# Hỗ trợ sẵn: youtube, youtube-music, messenger.
TARGET_APP="${TARGET_APP:-youtube}"
APP_NAME="${APP_NAME:-}"
APP_PACKAGE="${APP_PACKAGE:-}"
APKMIRROR_ORG="${APKMIRROR_ORG:-}"
APKMIRROR_APP="${APKMIRROR_APP:-}"
APKMIRROR_FILE_PREFIX="${APKMIRROR_FILE_PREFIX:-}"
ARTIFACT_PREFIX="${ARTIFACT_PREFIX:-}"

# Giữ lại giá trị override từ env để configure_target có thể gọi lại.
APP_NAME_OVERRIDE="$APP_NAME"
APP_PACKAGE_OVERRIDE="$APP_PACKAGE"
APKMIRROR_ORG_OVERRIDE="$APKMIRROR_ORG"
APKMIRROR_APP_OVERRIDE="$APKMIRROR_APP"
APKMIRROR_FILE_PREFIX_OVERRIDE="$APKMIRROR_FILE_PREFIX"
ARTIFACT_PREFIX_OVERRIDE="$ARTIFACT_PREFIX"

TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

log() { printf '%s\n' "$*"; }
die() {
  printf '\n❌ ERROR: %s\n' "$*" >&2
  exit 1
}

# Cấu hình app cần tải/patch. Có thể override từng biến bằng env.
configure_target() {
  # Reset về profile mặc định, sau đó áp lại override (nếu có).
  APP_NAME="$APP_NAME_OVERRIDE"
  APP_PACKAGE="$APP_PACKAGE_OVERRIDE"
  APKMIRROR_ORG="$APKMIRROR_ORG_OVERRIDE"
  APKMIRROR_APP="$APKMIRROR_APP_OVERRIDE"
  APKMIRROR_FILE_PREFIX="$APKMIRROR_FILE_PREFIX_OVERRIDE"
  ARTIFACT_PREFIX="$ARTIFACT_PREFIX_OVERRIDE"

  case "$TARGET_APP" in
    youtube)
      APP_NAME="${APP_NAME:-YouTube}"
      APP_PACKAGE="${APP_PACKAGE:-com.google.android.youtube}"
      APKMIRROR_ORG="${APKMIRROR_ORG:-google-inc}"
      APKMIRROR_APP="${APKMIRROR_APP:-youtube}"
      APKMIRROR_FILE_PREFIX="${APKMIRROR_FILE_PREFIX:-youtube}"
      ARTIFACT_PREFIX="${ARTIFACT_PREFIX:-youtube}"
      ;;
    youtube-music | ytmusic)
      APP_NAME="${APP_NAME:-YouTube Music}"
      APP_PACKAGE="${APP_PACKAGE:-com.google.android.apps.youtube.music}"
      APKMIRROR_ORG="${APKMIRROR_ORG:-google-inc}"
      APKMIRROR_APP="${APKMIRROR_APP:-youtube-music}"
      APKMIRROR_FILE_PREFIX="${APKMIRROR_FILE_PREFIX:-youtube-music}"
      ARTIFACT_PREFIX="${ARTIFACT_PREFIX:-youtube-music}"
      ;;
    messenger)
      APP_NAME="${APP_NAME:-Messenger}"
      APP_PACKAGE="${APP_PACKAGE:-com.facebook.orca}"
      APKMIRROR_ORG="${APKMIRROR_ORG:-facebook-2}"
      APKMIRROR_APP="${APKMIRROR_APP:-messenger}"
      APKMIRROR_FILE_PREFIX="${APKMIRROR_FILE_PREFIX:-facebook-messenger}"
      ARTIFACT_PREFIX="${ARTIFACT_PREFIX:-messenger}"
      ;;
    *)
      APP_NAME="${APP_NAME:-$TARGET_APP}"
      if [ -z "$APP_PACKAGE" ] || [ -z "$APKMIRROR_ORG" ] ||
        [ -z "$APKMIRROR_APP" ] || [ -z "$APKMIRROR_FILE_PREFIX" ]; then
        die "App chưa được cấu hình: $TARGET_APP. Dùng youtube, youtube-music, messenger hoặc set APP_PACKAGE/APKMIRROR_ORG/APKMIRROR_APP/APKMIRROR_FILE_PREFIX."
      fi
      ARTIFACT_PREFIX="${ARTIFACT_PREFIX:-$TARGET_APP}"
      ;;
  esac
}

# ================= UTIL =================

GH_HEADERS=(-H "User-Agent: node" -H "Accept: application/vnd.github+json")
if [ -n "$TOKEN" ]; then
  GH_HEADERS+=(-H "Authorization: Bearer $TOKEN")
fi

# GET GitHub API -> file, in ra HTTP status code.
gh_get() { # url outfile
  curl -sS --retry 5 --retry-delay 2 --retry-all-errors \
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

# ================= GITHUB RELEASE ASSETS =================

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

# ================= STATE =================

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

# ================= VERSIONS =================

extract_versions() { # file -> "version patches" mỗi dòng
  local file="$1" out

  out="$(sed -n '/Most common compatible versions/,/^[[:space:]]*$/p' "$file" |
    sed -nE 's/^[[:space:]]*([0-9]+(\.[0-9]+)+)[[:space:]]+\(([0-9]+)[[:space:]]+patches\).*/\1 \3/p')"

  if [ -z "$out" ]; then
    out="$(grep -oE '[0-9]+(\.[0-9]+)+' "$file" | awk '{ print $1, 0 }' | sort -u)"
  fi

  printf '%s\n' "$out"
}

pick_latest_version() { # stdin: "version patches"
  awk '
    function vercmp(a, b,    na, nb, i, x, y) {
      na = split(a, A, ".")
      nb = split(b, B, ".")
      for (i = 1; i <= na || i <= nb; i++) {
        x = (i <= na) ? A[i] + 0 : 0
        y = (i <= nb) ? B[i] + 0 : 0
        if (x < y) return -1
        if (x > y) return 1
      }
      return 0
    }
    NF >= 2 {
      p = $2 + 0
      if (p > bestPatches ||
        (p == bestPatches && (best == "" || vercmp($1, best) > 0))) {
        bestPatches = p
        best = $1
      }
    }
    END { if (best != "") print best }'
}

to_apkmirror_version() { printf '%s' "$1" | tr '.' '-'; }

# ================= APKMIRROR =================

# Liệt kê entry trong file ZIP (APK hoặc bundle).
zip_entries() { # path
  local out

  if command -v unzip >/dev/null 2>&1; then
    if out="$(unzip -Z1 "$1" 2>/dev/null)"; then
      printf '%s\n' "$out"
      return 0
    fi
    # Một số bản unzip (vd. toybox trên Android) không hỗ trợ -Z.
    unzip -l "$1" 2>/dev/null | awk '
      NR > 3 && $1 ~ /^[0-9]+$/ {
        name = $4
        for (i = 5; i <= NF; i++) name = name " " $i
        print name
      }'
    return 0
  fi

  if command -v jar >/dev/null 2>&1; then
    jar tf "$1" 2>/dev/null
    return 0
  fi

  return 1
}

# Nhận biết file tải về là APK đơn hay bundle (split APK / .apkm / .apks).
# Dựa vào nội dung file, KHÔNG dựa vào phần mở rộng.
detect_archive_kind() { # path -> apk | bundle | invalid
  local path="$1" sig entries

  [ -f "$path" ] || {
    printf 'invalid\n'
    return 0
  }
  [ "$(wc -c <"$path" 2>/dev/null || printf 0)" -ge "$MIN_APK_SIZE" ] || {
    printf 'invalid\n'
    return 0
  }

  sig="$(od -An -tx1 -N4 "$path" 2>/dev/null | tr -d ' \n')"
  case "$sig" in
    504b*) ;; # "PK" — ZIP/APK/bundle
    *)
      printf 'invalid\n'
      return 0
      ;;
  esac

  entries="$(zip_entries "$path")" || {
    printf 'invalid\n'
    return 0
  }
  [ -n "$entries" ] || {
    printf 'invalid\n'
    return 0
  }

  if grep -qx 'AndroidManifest.xml' <<<"$entries"; then
    printf 'apk\n'
  elif grep -qE '(^|/)base\.apk$' <<<"$entries" || grep -qx 'toc.pb' <<<"$entries"; then
    printf 'bundle\n'
  elif grep -qx 'manifest.json' <<<"$entries" && grep -qE '\.apk$' <<<"$entries"; then
    printf 'bundle\n'
  else
    printf 'invalid\n'
  fi
}

is_valid_apk() { # path
  [ -f "$1" ] && [ "$(detect_archive_kind "$1")" = "apk" ]
}

get_apk_cache_path() {
  local prefix="${ARTIFACT_PREFIX:-youtube}"
  printf '%s/%s-%s-universal.apk' "$CACHE_DIR" "$prefix" "$1"
}

find_cached_apk() { # version
  local version="$1" canonical f n prefix name_key
  prefix="${ARTIFACT_PREFIX:-youtube}"
  name_key="${APP_NAME:-YouTube}"
  name_key="${name_key// /_}"
  canonical="$(get_apk_cache_path "$version")"

  if is_valid_apk "$canonical"; then
    printf '%s\n' "$canonical"
    return 0
  fi

  [ -d "$CACHE_DIR" ] || return 1

  for f in "$CACHE_DIR"/*.apk; do
    [ -e "$f" ] || continue
    n="$(basename "$f")"
    case "$n" in
      "${prefix}-${version}-"* | "${APP_PACKAGE}_${version}"* | "${name_key}_${version}"*)
        if is_valid_apk "$f"; then
          printf '%s\n' "$f"
          return 0
        fi
        ;;
    esac
  done

  return 1
}

prune_apk_cache() { # keepPath
  local keep="$1" f n prefix name_key
  [ -d "$CACHE_DIR" ] || return 0
  prefix="${ARTIFACT_PREFIX:-youtube}"
  name_key="${APP_NAME:-YouTube}"
  name_key="${name_key// /_}"
  keep="$(cd "$(dirname "$keep")" && pwd)/$(basename "$keep")"

  for f in "$CACHE_DIR"/*.apk "$CACHE_DIR"/*.apkm "$CACHE_DIR"/*.apks \
    "$CACHE_DIR"/*.xapk "$CACHE_DIR"/*.part; do
    [ -e "$f" ] || continue
    n="$(basename "$f")"
    # Chỉ dọn cache của app hiện tại, giữ cache của app khác.
    case "$n" in
      "${prefix}-"[0-9]* | "${APP_PACKAGE}_"* | "${name_key}_"[0-9]*) ;;
      *) continue ;;
    esac
    f="$(cd "$(dirname "$f")" && pwd)/$(basename "$f")"
    [ "$f" = "$keep" ] && continue
    rm -f "$f" && log "🧹 Pruned cached file: $n"
  done
}

fetch_html() { # url outfile [referer]
  local url="$1" out="$2" ref="${3:-}"
  if [ -n "$ref" ]; then
    curl -fsSL --retry 3 --retry-delay 2 --retry-all-errors -A "$UA" -e "$ref" -o "$out" "$url" ||
      return 1
  else
    curl -fsSL --retry 3 --retry-delay 2 --retry-all-errors -A "$UA" -o "$out" "$url" ||
      return 1
  fi
}

apkmirror_url() { # href
  case "$1" in
    http://* | https://*) printf '%s\n' "$1" ;;
    /*) printf 'https://www.apkmirror.com%s\n' "$1" ;;
    *) printf 'https://www.apkmirror.com/%s\n' "$1" ;;
  esac
}

# Liệt kê variant trong trang release APKMirror.
# Output mỗi dòng: kind <TAB> arch <TAB> dpi <TAB> href
parse_apkmirror_variants() { # htmlfile
  awk -v RS='<div class="table-row headerFont">' '
    function cell_value(s,    p) {
      # Bỏ phần attribute còn sót lại của thẻ <div class="table-cell ...">
      p = index(s, ">"); if (p) s = substr(s, p + 1)
      # Chỉ lấy nội dung của cell, không lấy các cell/row phía sau.
      p = index(s, "</div>"); if (p) s = substr(s, 1, p - 1)
      gsub(/<[^>]*>/, " ", s)
      gsub(/&nbsp;/, " ", s)
      gsub(/[[:space:]]+/, " ", s)
      sub(/^ /, "", s); sub(/ $/, "", s)
      return s
    }

    BEGIN { ORS = "\n" }
    NR > 1 {
      block = $0
      if (!match(block, /<a class="accent_color" href="[^"]+"/)) next

      href = substr(block, RSTART, RLENGTH)
      sub(/.*href="/, "", href)
      sub(/"$/, "", href)

      n = split(block, cells, /<div class="table-cell/)
      if (n < 5) next

      head = toupper(cells[2])
      kind = ""
      if (head ~ />BUNDLE[[:space:]<]/) kind = "BUNDLE"
      else if (head ~ />APK[[:space:]<]/) kind = "APK"
      if (kind == "") next

      arch = cell_value(cells[3])
      dpi = cell_value(cells[5])

      printf "%s\t%s\t%s\t%s\n", kind, arch, dpi, href
    }' "$1"
}

variant_rank() { # kind arch dpi
  local kind="$1" arch="$2" dpi="$3" universal=0 nodpi=0

  case "$arch" in *[Uu][Nn][Ii][Vv][Ee][Rr][Ss][Aa][Ll]*) universal=1 ;; esac
  case "$dpi" in *[Nn][Oo][Dd][Pp][Ii]*) nodpi=1 ;; esac

  if [ "$kind" = "APK" ]; then
    if [ "$universal" -eq 1 ] && [ "$nodpi" -eq 1 ]; then echo 10
    elif [ "$universal" -eq 1 ]; then echo 20
    elif [ "$nodpi" -eq 1 ]; then echo 50
    else echo 60
    fi
  else
    if [ "$universal" -eq 1 ] && [ "$nodpi" -eq 1 ]; then echo 30
    elif [ "$universal" -eq 1 ]; then echo 40
    elif [ "$nodpi" -eq 1 ]; then echo 70
    else echo 80
    fi
  fi
}

# Chọn variant tốt nhất: ưu tiên APK universal/nodpi, sau đó bundle universal.
# Nếu release chỉ có bundle thì vẫn tải bundle và merge bằng APKEditor.
select_apkmirror_variant() { # htmlfile
  local file="$1" lines kind arch dpi href rank
  local best_rank="" best_kind="" best_arch="" best_dpi="" best_href=""

  lines="$(parse_apkmirror_variants "$file")"
  [ -n "$lines" ] || return 1

  log "📋 VARIANTS:"
  while IFS=$'\t' read -r kind arch dpi href; do
    [ -n "$kind" ] || continue
    log " - $kind | $arch | $dpi"
  done <<<"$lines"

  while IFS=$'\t' read -r kind arch dpi href; do
    [ -n "$href" ] || continue
    rank="$(variant_rank "$kind" "$arch" "$dpi")"
    if [ -z "$best_rank" ] || [ "$rank" -lt "$best_rank" ]; then
      best_rank="$rank"
      best_kind="$kind"
      best_arch="$arch"
      best_dpi="$dpi"
      best_href="$href"
    fi
  done <<<"$lines"

  [ -n "$best_href" ] || return 1

  VARIANT_KIND="$best_kind"
  VARIANT_ARCH="$best_arch"
  VARIANT_DPI="$best_dpi"
  VARIANT_HREF="$best_href"
}

# Lấy href của nút download trên trang variant.
parse_download_button() { # htmlfile
  awk '
    {
      if (index($0, "downloadButton") == 0) next
      if (match($0, /href="[^"]+"/)) {
        h = substr($0, RSTART, RLENGTH)
        sub(/^href="/, "", h)
        sub(/"$/, "", h)
        print h
        exit
      }
    }' "$1"
}

# Lấy href của link tải cuối cùng (#download-link) trên trang download.
parse_download_link() { # htmlfile
  awk '
    {
      if (index($0, "id=\"download-link\"") == 0) next
      if (match($0, /href="[^"]+"/)) {
        h = substr($0, RSTART, RLENGTH)
        sub(/^href="/, "", h)
        sub(/"$/, "", h)
        print h
        exit
      }
    }' "$1"
}

# Merge bundle (split APK) thành 1 APK bằng APKEditor.
merge_bundle_with_apkeditor() { # bundle outApk
  local bundle="$1" out="$2" apkeditor logfile code kind

  log "🌐 FETCH: APKEditor"
  download_latest_asset "REAndroid" "APKEditor" "apkeditor"
  apkeditor="$GH_ASSET_PATH"

  log "🧩 Merging bundle with APKEditor..."
  rm -f "$out"

  logfile="$TMP_DIR/apkeditor.log"
  set +e
  java -jar "$apkeditor" m -i "$bundle" -o "$out" 2>&1 | tee "$logfile"
  code="${PIPESTATUS[0]}"
  set -e

  if [ "$code" -ne 0 ]; then
    log "❌ APKEditor exit code: $code"
    rm -f "$out"
    return 1
  fi

  kind="$(detect_archive_kind "$out")"
  if [ "$kind" != "apk" ]; then
    log "❌ APKEditor output is not a valid APK ($kind)"
    rm -f "$out"
    return 1
  fi

  log "✅ Merged APK: $out"
  return 0
}

download_apk() { # version -> in ra path
  local version="$1" cached slug list_url rel_html variant_url var_html
  local button dl_page dl_html dl_link cache_path temp_path kind prefix
  prefix="${ARTIFACT_PREFIX:-youtube}"

  if cached="$(find_cached_apk "$version")"; then
    log "⚡ Cache hit: reuse ${APP_NAME:-$prefix} APK $version"
    log "📦 CACHED APK: $cached"
    prune_apk_cache "$cached"
    APK_PATH="$cached"
    return 0
  fi

  log "📥 Cache miss: download ${APP_NAME:-$prefix} $version"

  mkdir -p "$CACHE_DIR"

  slug="$(to_apkmirror_version "$version")"
  list_url="https://www.apkmirror.com/apk/${APKMIRROR_ORG}/${APKMIRROR_APP}/${APKMIRROR_FILE_PREFIX}-${slug}-release/"

  log "🌐 LIST: $list_url"

  rel_html="$TMP_DIR/apkmirror-list.html"
  fetch_html "$list_url" "$rel_html" || die "Không tải được trang APKMirror: $list_url"

  select_apkmirror_variant "$rel_html" ||
    die "Không tìm thấy variant APK/BUNDLE cho version $version"

  variant_url="$(apkmirror_url "$VARIANT_HREF")"
  log "➡️ VARIANT: $variant_url"
  log "🎯 SELECTED: $VARIANT_KIND | ${VARIANT_ARCH:-?} | ${VARIANT_DPI:-?}"

  var_html="$TMP_DIR/apkmirror-variant.html"
  fetch_html "$variant_url" "$var_html" || die "Không tải được trang variant: $variant_url"

  button="$(parse_download_button "$var_html")"
  [ -n "$button" ] || die "Không tìm thấy nút download"

  dl_page="$(apkmirror_url "$button")"
  dl_html="$TMP_DIR/apkmirror-download.html"
  fetch_html "$dl_page" "$dl_html" "$variant_url" || die "Không tải được trang download: $dl_page"

  dl_link="$(parse_download_link "$dl_html")"
  [ -n "$dl_link" ] || die "Không tìm thấy link tải APK/BUNDLE"

  cache_path="$(get_apk_cache_path "$version")"
  temp_path="$CACHE_DIR/${prefix}-${version}-download.part"
  rm -f "$temp_path"

  log "⬇️ Downloading ($VARIANT_KIND)..."
  if ! curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors \
    -A "$UA" -e "$dl_page" -o "$temp_path" "$(apkmirror_url "$dl_link")"; then
    rm -f "$temp_path"
    die "Download APK/BUNDLE thất bại"
  fi

  kind="$(detect_archive_kind "$temp_path")"
  case "$kind" in
    apk)
      log "📦 Detected: single APK"
      mv -f "$temp_path" "$cache_path"
      ;;
    bundle)
      log "🧩 Detected: bundle (split APKs) — cần merge"
      if ! merge_bundle_with_apkeditor "$temp_path" "$cache_path"; then
        rm -f "$temp_path" "$cache_path"
        die "Merge bundle bằng APKEditor thất bại"
      fi
      rm -f "$temp_path"
      ;;
    *)
      rm -f "$temp_path"
      die "File tải về không phải APK/BUNDLE hợp lệ (Cloudflare chặn hoặc thiếu unzip/jar để nhận diện)"
      ;;
  esac

  log "💾 Cached APK: $cache_path"

  prune_apk_cache "$cache_path"
  APK_PATH="$cache_path"
}

# ================= PATCH =================

patch_apk() { # desktop patches apk -> PATCHED_APK
  local desktop="$1" patches="$2" apk="$3" logfile="$TMP_DIR/patch.log" code out
  local out_file="$TMP_DIR/patched.apk"

  log ""
  log "🛠️ Patching APK..."
  log ""

  rm -f "$out_file"

  set +e
  java -jar "$desktop" patch --patches="$patches" --out="$out_file" "$apk" 2>&1 | tee "$logfile"
  code="${PIPESTATUS[0]}"
  set -e

  [ "$code" -eq 0 ] || die "Patch failed with exit code $code"

  if [ -f "$out_file" ]; then
    out="$out_file"
  else
    out="$(sed -E 's/\x1B\[[0-9;]*[A-Za-z]//g' "$logfile" | tr -d '\r' |
      sed -n 's/.*INFO:[[:space:]]*Saved to[[:space:]]*\(.*\.apk\).*/\1/p' | tail -n 1)"
  fi

  [ -n "$out" ] || die "Cannot find patched APK path in output"
  [ -f "$out" ] || die "Patched APK does not exist: $out"

  log ""
  log "✅ Patch done"
  log "📦 Output: $out"

  PATCHED_APK="$out"
}

# ================= RELEASE UPLOAD =================

build_release_body() { # patchesTag rawBody [appVersion] -> body (JSON-escaped)
  local tag="${1:-unknown}" notes="${2:-}" app_version="${3:-}" marker
  marker="$(build_patches_marker "$tag")"
  [ -n "$notes" ] || notes="_Không có ghi chú release._"

  printf '## 📦 Morphe Patches — %s\\n**Patches version:** `%s`' "${APP_NAME:-App}" "$tag"
  if [ -n "$app_version" ]; then
    printf '\\n**App version:** `%s`' "$app_version"
  fi
  printf '\\n\\n%s\\n\\n%s' "$notes" "$marker"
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
  download_latest_asset "MorpheApp" "MicroG-RE" "apk"
  microg="$GH_ASSET_PATH"

  upload_with_replace "$microg"

  log "✅ Release done"
}

# ================= MAIN =================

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

  # 7. Upload release
  log "🚀 UPLOAD RELEASE..."
  upload_apk_release "$selected" "$final_path" "$patches_tag" "$patches_body"

  # 8. Done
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

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  TARGET_APP="${1:-${TARGET_APP:-youtube}}"
fi
TARGET_APP="${TARGET_APP:-youtube}"
configure_target

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
