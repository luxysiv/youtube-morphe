# shellcheck shell=bash
# Ký APK sau khi patch bằng keystore.
# File này được source từ patch.sh, không chạy trực tiếp.

# Tìm apksigner trong PATH hoặc Android SDK build-tools.
find_apksigner() {
  local candidate root

  if [ -n "${APKSIGNER:-}" ]; then
    command -v "$APKSIGNER"
    return 0
  fi

  if command -v apksigner >/dev/null 2>&1; then
    command -v apksigner
    return 0
  fi

  for root in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}"; do
    [ -n "$root" ] && [ -d "$root/build-tools" ] || continue
    candidate="$(find "$root/build-tools" -type f -name apksigner 2>/dev/null |
      sort -V | tail -n 1)"
    [ -n "$candidate" ] && {
      printf '%s\n' "$candidate"
      return 0
    }
  done

  return 1
}

find_jarsigner() {
  local bin="${JARSIGNER:-jarsigner}"
  command -v "$bin" >/dev/null 2>&1 || return 1
  command -v "$bin"
}

# Giải mã keystore base64 (dùng cho GitHub Secrets).
prepare_keystore() {
  local out="$TMP_DIR/signing.keystore"

  if [ -n "${KEYSTORE_BASE64:-}" ]; then
    if ! printf '%s' "$KEYSTORE_BASE64" | tr -d '[:space:]' | base64 -d >"$out" 2>/dev/null; then
      if ! printf '%s' "$KEYSTORE_BASE64" | tr -d '[:space:]' | base64 --decode >"$out" 2>/dev/null; then
        rm -f "$out"
        die "KEYSTORE_BASE64 không hợp lệ hoặc thiếu lệnh base64"
      fi
    fi
    [ -s "$out" ] || {
      rm -f "$out"
      die "KEYSTORE_BASE64 rỗng sau khi giải mã"
    }
    printf '%s\n' "$out"
    return 0
  fi

  printf '%s\n' "$KEYSTORE_PATH"
}

# Ký APK tại chỗ. Không làm gì nếu SIGN_APK=auto và chưa cấu hình keystore.
sign_apk() { # apkPath
  local apk="$1" mode="${SIGN_APK:-auto}" keystore signer signed key_pass

  [ -f "$apk" ] || die "APK cần ký không tồn tại: $apk"

  case "$mode" in
    true | 1 | yes | on) ;;
    false | 0 | no | off)
      log "🔓 SIGN: bỏ qua (SIGN_APK=$mode)"
      return 0
      ;;
    auto) ;;
    *)
      die "SIGN_APK không hợp lệ: $mode (dùng auto/true/false)"
      ;;
  esac

  if [ -z "${KEYSTORE_PATH:-}" ] && [ -z "${KEYSTORE_BASE64:-}" ]; then
    if [ "$mode" = "auto" ]; then
      log "🔓 SIGN: bỏ qua (chưa cấu hình keystore)"
      return 0
    fi
    die "SIGN_APK=$mode nhưng thiếu KEYSTORE_PATH hoặc KEYSTORE_BASE64"
  fi

  [ -n "${KEYSTORE_PASSWORD:-}" ] || die "Thiếu KEYSTORE_PASSWORD"
  [ -n "${KEY_ALIAS:-}" ] || die "Thiếu KEY_ALIAS"

  if [ -n "${APKSIGNER:-}" ] && ! command -v "$APKSIGNER" >/dev/null 2>&1; then
    die "APKSIGNER không tồn tại: $APKSIGNER"
  fi

  key_pass="${KEY_PASSWORD:-$KEYSTORE_PASSWORD}"
  keystore="$(prepare_keystore)"
  [ -f "$keystore" ] || die "Không tìm thấy keystore: $keystore"

  signed="$TMP_DIR/signed.apk"
  rm -f "$signed"

  if signer="$(find_apksigner)"; then
    log "🔏 SIGN: apksigner ($signer)"
    "$signer" sign \
      --ks "$keystore" \
      --ks-pass "pass:$KEYSTORE_PASSWORD" \
      --key-pass "pass:$key_pass" \
      --ks-key-alias "$KEY_ALIAS" \
      --out "$signed" "$apk" ||
      die "apksigner ký APK thất bại"

    "$signer" verify "$signed" >/dev/null || die "apksigner xác minh chữ ký thất bại"
  elif signer="$(find_jarsigner)"; then
    log "🔏 SIGN: jarsigner ($signer) — fallback, nên dùng apksigner nếu có"
    "$signer" -keystore "$keystore" \
      -storepass "$KEYSTORE_PASSWORD" \
      -keypass "$key_pass" \
      -signedjar "$signed" "$apk" "$KEY_ALIAS" ||
      die "jarsigner ký APK thất bại"

    "$signer" -verify "$signed" >/dev/null || die "jarsigner xác minh chữ ký thất bại"
  else
    die "Không tìm thấy apksigner hoặc jarsigner để ký APK"
  fi

  [ -f "$signed" ] || die "Không tạo được APK đã ký"
  mv -f "$signed" "$apk"
  log "✅ SIGN: đã ký $apk"
}
