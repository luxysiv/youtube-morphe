# shellcheck shell=bash
# Gọi Morphe CLI để patch APK.
# File này được source từ patch.sh, không chạy trực tiếp.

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
