# shellcheck shell=bash
# Cấu hình app: profile nằm trong config/apps/<app>.conf,
# alias nằm trong config/aliases.conf.
# File này được source từ patch.sh, không chạy trực tiếp.

TARGET_APP="${TARGET_APP:-youtube}"

# Giữ lại giá trị override từ env để configure_target có thể gọi lại.
APP_NAME="${APP_NAME:-}"
APP_PACKAGE="${APP_PACKAGE:-}"
APKMIRROR_ORG="${APKMIRROR_ORG:-}"
APKMIRROR_APP="${APKMIRROR_APP:-}"
APKMIRROR_FILE_PREFIX="${APKMIRROR_FILE_PREFIX:-}"
ARTIFACT_PREFIX="${ARTIFACT_PREFIX:-}"

APP_NAME_OVERRIDE="$APP_NAME"
APP_PACKAGE_OVERRIDE="$APP_PACKAGE"
APKMIRROR_ORG_OVERRIDE="$APKMIRROR_ORG"
APKMIRROR_APP_OVERRIDE="$APKMIRROR_APP"
APKMIRROR_FILE_PREFIX_OVERRIDE="$APKMIRROR_FILE_PREFIX"
ARTIFACT_PREFIX_OVERRIDE="$ARTIFACT_PREFIX"

APP_CONFIG_DIR="$ROOT_DIR/config/apps"
APP_ALIAS_FILE="$ROOT_DIR/config/aliases.conf"

# Đổi alias (vd. ytmusic) sang tên profile (vd. youtube-music).
resolve_app_alias() { # name
  local name="$1" alias target

  [ -f "$APP_ALIAS_FILE" ] || {
    printf '%s\n' "$name"
    return 0
  }

  while read -r alias target; do
    case "$alias" in
      '' | '#'*) continue ;;
    esac
    if [ "$alias" = "$name" ]; then
      printf '%s\n' "${target:-$name}"
      return 0
    fi
  done <"$APP_ALIAS_FILE"

  printf '%s\n' "$name"
}

# Cấu hình app cần tải/patch. Có thể override từng biến bằng env.
configure_target() {
  local profile
  profile="$(resolve_app_alias "$TARGET_APP")"

  # Reset về override (nếu có), sau đó nạp profile mặc định.
  APP_NAME="$APP_NAME_OVERRIDE"
  APP_PACKAGE="$APP_PACKAGE_OVERRIDE"
  APKMIRROR_ORG="$APKMIRROR_ORG_OVERRIDE"
  APKMIRROR_APP="$APKMIRROR_APP_OVERRIDE"
  APKMIRROR_FILE_PREFIX="$APKMIRROR_FILE_PREFIX_OVERRIDE"
  ARTIFACT_PREFIX="$ARTIFACT_PREFIX_OVERRIDE"

  if [ -f "$APP_CONFIG_DIR/$profile.conf" ]; then
    # shellcheck source=/dev/null
    source "$APP_CONFIG_DIR/$profile.conf"
  fi

  # Env override luôn thắng profile.
  APP_NAME="${APP_NAME_OVERRIDE:-$APP_NAME}"
  APP_PACKAGE="${APP_PACKAGE_OVERRIDE:-$APP_PACKAGE}"
  APKMIRROR_ORG="${APKMIRROR_ORG_OVERRIDE:-$APKMIRROR_ORG}"
  APKMIRROR_APP="${APKMIRROR_APP_OVERRIDE:-$APKMIRROR_APP}"
  APKMIRROR_FILE_PREFIX="${APKMIRROR_FILE_PREFIX_OVERRIDE:-$APKMIRROR_FILE_PREFIX}"
  ARTIFACT_PREFIX="${ARTIFACT_PREFIX_OVERRIDE:-$ARTIFACT_PREFIX}"

  APP_NAME="${APP_NAME:-$TARGET_APP}"
  ARTIFACT_PREFIX="${ARTIFACT_PREFIX:-$TARGET_APP}"

  if [ -z "$APP_PACKAGE" ] || [ -z "$APKMIRROR_ORG" ] ||
    [ -z "$APKMIRROR_APP" ] || [ -z "$APKMIRROR_FILE_PREFIX" ]; then
    die "App chưa được cấu hình: $TARGET_APP. Tạo config/apps/$profile.conf hoặc set APP_PACKAGE/APKMIRROR_ORG/APKMIRROR_APP/APKMIRROR_FILE_PREFIX."
  fi
}
