# shellcheck shell=bash
# APKMirror: chọn variant, tải APK/bundle, cache, merge bundle bằng APKEditor.
# File này được source từ patch.sh, không chạy trực tiếp.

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

# Cloudflare (APKMirror) thường trả 403 "Just a moment..." cho curl. Header giả lập
# trình duyệt chỉ đôi lúc qua được, nên ta mở Chrome thật để giải challenge lấy
# cookie cf_clearance rồi dùng cookie đó cho mọi request curl tiếp theo.
APKMIRROR_COOKIE_FILE="${APKMIRROR_COOKIE_FILE:-$CACHE_DIR/.apkmirror-cookies.txt}"
APKMIRROR_BROWSER_DIR="${APKMIRROR_BROWSER_DIR:-$CACHE_DIR/.apkmirror-browser}"

# Tìm Chrome/Chromium có sẵn (GitHub Actions có sẵn google-chrome).
apkmirror_browser_bin() {
  local b
  for b in google-chrome google-chrome-stable chromium chromium-browser chrome; do
    if command -v "$b" >/dev/null 2>&1; then
      command -v "$b"
      return 0
    fi
  done
  return 1
}

# Cài playwright-core vào cache (chỉ lần đầu) — dùng Chrome có sẵn, không tải browser.
apkmirror_ensure_playwright() {
  local dir="$APKMIRROR_BROWSER_DIR"

  [ -d "$dir/node_modules/playwright-core" ] && return 0
  command -v npm >/dev/null 2>&1 || return 1

  printf '🌐 Cài playwright-core (một lần) để lấy cookie Cloudflare...\n' >&2
  mkdir -p "$dir"
  [ -f "$dir/package.json" ] || printf '{"private":true}\n' >"$dir/package.json"
  (
    cd "$dir" &&
      npm install --no-save --no-audit --no-fund --loglevel=error playwright-core >/dev/null 2>&1
  ) || return 1

  [ -d "$dir/node_modules/playwright-core" ]
}

# Mở Chrome (chạy JS) để vượt challenge Cloudflare và lưu cookie jar kiểu Netscape.
# Trả về 0 nếu trang đã qua challenge và có cookie cf_clearance.
apkmirror_refresh_cookies() { # [url]
  local url="${1:-https://www.apkmirror.com/}" bin script mode=headless
  local -a runner=()

  bin="$(apkmirror_browser_bin)" || return 1
  command -v node >/dev/null 2>&1 || return 1
  apkmirror_ensure_playwright || return 1

  script="$TMP_DIR/apkmirror-cookies.mjs"
  cat >"$script" <<'JS'
import { createRequire } from 'node:module';
import fs from 'node:fs';

const require = createRequire(process.env.PLAYWRIGHT_DIR + '/');
const { chromium } = require('playwright-core');

const [url, outPath, bin, ua, mode] = process.argv.slice(2);

const browser = await chromium.launch({
  executablePath: bin,
  headless: mode !== 'headed',
  args: ['--no-sandbox', '--disable-blink-features=AutomationControlled'],
});
const ctx = await browser.newContext({
  userAgent: ua,
  locale: 'en-US',
  viewport: { width: 1365, height: 900 },
});
await ctx.addInitScript(() => {
  Object.defineProperty(navigator, 'webdriver', { get: () => undefined });
});

const page = await ctx.newPage();
let ok = false;
try {
  await page.goto(url, { waitUntil: 'domcontentloaded', timeout: 60000 });
  for (let i = 0; i < 30; i++) {
    const [title, html] = await Promise.all([
      page.title().catch(() => ''),
      page.content().catch(() => ''),
    ]);
    if (
      !/just a moment/i.test(title) &&
      (html.includes('table-row headerFont') ||
        html.includes('downloadButton') ||
        html.includes('id="download-link"'))
    ) {
      ok = true;
      break;
    }
    await page.waitForTimeout(2000);
  }
} catch (e) {
  console.error('browser error:', e.message);
}

const cookies = await ctx.cookies().catch(() => []);
const cleared = cookies.some((c) => c.name === 'cf_clearance');
let jar = '# Netscape HTTP Cookie File\n';
for (const c of cookies) {
  jar +=
    [
      c.domain,
      c.domain.startsWith('.') ? 'TRUE' : 'FALSE',
      c.path,
      c.secure ? 'TRUE' : 'FALSE',
      c.expires && c.expires > 0 ? Math.floor(c.expires) : 0,
      c.name,
      c.value,
    ].join('\t') + '\n';
}
fs.writeFileSync(outPath, jar);
await browser.close().catch(() => {});

console.error(`cookie: cleared=${cleared} page=${ok} count=${cookies.length}`);
process.exit(ok && cleared ? 0 : 1);
JS

  # Challenge dễ qua hơn ở chế độ có giao diện; CI dùng xvfb.
  if [ -z "${DISPLAY:-}" ] && command -v xvfb-run >/dev/null 2>&1; then
    runner=(xvfb-run -a)
    mode=headed
  fi

  mkdir -p "$(dirname "$APKMIRROR_COOKIE_FILE")"
  printf '🍪 Lấy cookie Cloudflare bằng Chrome (%s)...\n' "$mode" >&2
  if PLAYWRIGHT_DIR="$APKMIRROR_BROWSER_DIR" \
    "${runner[@]}" node "$script" "$url" "$APKMIRROR_COOKIE_FILE.tmp" "$bin" "$UA" "$mode"; then
    mv -f "$APKMIRROR_COOKIE_FILE.tmp" "$APKMIRROR_COOKIE_FILE"
    return 0
  fi

  rm -f "$APKMIRROR_COOKIE_FILE.tmp"
  return 1
}

# Gọi curl với header giống trình duyệt + cookie Cloudflare (nếu có).
apkmirror_curl() {
  local -a opts=(
    --compressed
    -A "$UA"
    -H 'accept: text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8,application/signed-exchange;v=b3;q=0.7'
    -H 'accept-language: en-US,en;q=0.9'
    -H "sec-ch-ua: ${UA_CH_UA}"
    -H 'sec-ch-ua-mobile: ?0'
    -H 'sec-ch-ua-platform: "Windows"'
    -H 'sec-fetch-dest: document'
    -H 'sec-fetch-mode: navigate'
    -H 'sec-fetch-site: none'
    -H 'sec-fetch-user: ?1'
    -H 'upgrade-insecure-requests: 1'
  )
  [ -n "$CURL_HTTP2_OPT" ] && opts=("$CURL_HTTP2_OPT" "${opts[@]}")
  if [ -s "$APKMIRROR_COOKIE_FILE" ]; then
    opts+=(-b "$APKMIRROR_COOKIE_FILE" -c "$APKMIRROR_COOKIE_FILE")
  fi
  curl "${opts[@]}" "$@"
}

# Tải HTML và in ra stdout (không ghi file rác).
fetch_html() { # url [referer]
  local url="$1" ref="${2:-}"
  local -a ref_opts=()
  [ -n "$ref" ] && ref_opts=(-e "$ref")

  if apkmirror_curl -fsSL --retry 2 --retry-delay 2 --retry-all-errors \
    "${ref_opts[@]}" "$url"; then
    return 0
  fi

  # Cookie hết hạn hoặc chưa có: lấy cookie mới bằng Chrome rồi thử lại.
  printf '⚠️ Cloudflare chặn request, thử lấy cookie mới...\n' >&2
  apkmirror_refresh_cookies "$url" || return 1
  apkmirror_curl -fsSL --retry 3 --retry-delay 2 --retry-all-errors \
    "${ref_opts[@]}" "$url"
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
parse_apkmirror_variants() { # [htmlfile|-]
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
    }' "${1:--}"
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
select_apkmirror_variant() { # [htmlfile|-]
  local file="${1:--}" lines kind arch dpi href rank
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
parse_download_button() { # [htmlfile|-]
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
    }' "${1:--}"
}

# Lấy href của link tải cuối cùng (#download-link) trên trang download.
parse_download_link() { # [htmlfile|-]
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
    }' "${1:--}"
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

  # Lấy cookie Cloudflare trước để request đầu tiên không bị 403.
  # Không có Chrome/Node thì bỏ qua và dựa vào header trình duyệt như cũ.
  apkmirror_refresh_cookies "$list_url" || true

  # Giữ HTML trong biến và pipe vào parser, không ghi file tạm.
  rel_html="$(fetch_html "$list_url")" || die "Không tải được trang APKMirror: $list_url"

  select_apkmirror_variant <<<"$rel_html" ||
    die "Không tìm thấy variant APK/BUNDLE cho version $version"

  variant_url="$(apkmirror_url "$VARIANT_HREF")"
  log "➡️ VARIANT: $variant_url"
  log "🎯 SELECTED: $VARIANT_KIND | ${VARIANT_ARCH:-?} | ${VARIANT_DPI:-?}"

  var_html="$(fetch_html "$variant_url")" || die "Không tải được trang variant: $variant_url"

  button="$(parse_download_button <<<"$var_html")"
  [ -n "$button" ] || die "Không tìm thấy nút download"

  dl_page="$(apkmirror_url "$button")"
  dl_html="$(fetch_html "$dl_page" "$variant_url")" ||
    die "Không tải được trang download: $dl_page"

  dl_link="$(parse_download_link <<<"$dl_html")"
  [ -n "$dl_link" ] || die "Không tìm thấy link tải APK/BUNDLE"

  cache_path="$(get_apk_cache_path "$version")"
  temp_path="$CACHE_DIR/${prefix}-${version}-download.part"
  rm -f "$temp_path"

  log "⬇️ Downloading ($VARIANT_KIND)..."
  if ! apkmirror_curl -fsSL --retry 3 --retry-delay 2 --retry-all-errors \
    -e "$dl_page" -o "$temp_path" "$(apkmirror_url "$dl_link")"; then
    printf '⚠️ Tải file bị chặn, thử lại với cookie mới...\n' >&2
    apkmirror_refresh_cookies "$dl_page" || true
    if ! apkmirror_curl -fsSL --retry 3 --retry-delay 2 --retry-all-errors \
      -e "$dl_page" -o "$temp_path" "$(apkmirror_url "$dl_link")"; then
      rm -f "$temp_path"
      die "Download APK/BUNDLE thất bại"
    fi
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
