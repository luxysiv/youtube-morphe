# Patch YouTube Morphe

Tự động tải + patch YouTube APK bằng APKMirror và Morphe CLI. Mặc định là YouTube, nhưng script có thể cấu hình để tải/patch app khác như YouTube Music, Messenger...

Viết bằng **bash thuần** (không cần Node.js/Playwright). Chỉ cần `curl`, `java` 21+, `sed`, `awk`, `grep`, `unzip` (hoặc `jar`). Nếu ký APK, cần thêm `apksigner` (khuyến nghị) hoặc `jarsigner`.

## Cấu trúc file

```text
patch.sh                 # entrypoint
config/
  aliases.conf           # alias app (vd. ytmusic -> youtube-music)
  signing.conf           # cấu hình ký APK
  apps/
    youtube.conf         # profile từng app
    youtube-music.conf
    messenger.conf
lib/
  common.sh              # biến dùng chung, log/die
  config.sh              # nạp profile + env override
  github.sh              # GitHub API + tải asset
  state.sh               # marker + kiểm tra patches version
  versions.sh            # parse/chọn version
  apkmirror.sh           # APKMirror + cache + merge bundle
  morphe.sh              # gọi Morphe CLI
  signing.sh             # ký APK bằng keystore
  release.sh             # tạo release + upload
  main.sh                # luồng chính
```

Muốn thêm app mà không sửa code, chỉ cần thêm một file trong `config/apps/`.

## Cách hoạt động

1. Tải `morphe-desktop` (CLI) và `morphe-patches` mới nhất từ GitHub.
2. Bỏ qua nếu đúng version patches đã từng release cho app đang chọn.
3. Lấy danh sách version tương thích của app, chọn version mới nhất.
4. Tải file gốc (**chưa patch**) từ APKMirror bằng `curl`:
   - Ưu tiên variant **APK universal / nodpi**.
   - Nếu release chỉ có **BUNDLE** (split APK) thì tải bundle và merge thành 1 APK bằng **APKEditor**.
   - File tải về được nhận diện bằng **nội dung** (ZIP có `AndroidManifest.xml` = APK, có `base.apk`/`toc.pb` = bundle), không chỉ dựa vào phần mở rộng.
5. Patch APK bằng Morphe CLI.
6. Ký APK bằng keystore (nếu đã cấu hình; mặc định bỏ qua).
7. Upload APK đã patch + MicroG lên GitHub Release với tag đúng bằng version của `morphe-patches`.

## Chạy local

```bash
export GITHUB_TOKEN="<token có quyền repo>"
export GITHUB_REPOSITORY="owner/repo"
bash patch.sh
```

## Chọn app khác

Mặc định `TARGET_APP=youtube`. Có thể chọn app khác bằng env hoặc tham số:

```bash
# YouTube Music
TARGET_APP=youtube-music bash patch.sh
bash patch.sh youtube-music

# Messenger
TARGET_APP=messenger bash patch.sh
```

Các profile có sẵn:

| `TARGET_APP` | Package | APKMirror |
| --- | --- | --- |
| `youtube` (mặc định) | `com.google.android.youtube` | `google-inc/youtube` |
| `youtube-music` / `ytmusic` | `com.google.android.apps.youtube.music` | `google-inc/youtube-music` |
| `messenger` | `com.facebook.orca` | `facebook-2/messenger` |

### Thêm app mới bằng file config

Tạo `config/apps/my-app.conf`:

```bash
APP_NAME="My App"
APP_PACKAGE="com.example.myapp"
APKMIRROR_ORG="example-org"
APKMIRROR_APP="my-app"
APKMIRROR_FILE_PREFIX="my-app"
ARTIFACT_PREFIX="my-app"
```

Sau đó chạy:

```bash
TARGET_APP=my-app bash patch.sh
# hoặc
bash patch.sh my-app
```

Nếu muốn alias ngắn hơn, thêm vào `config/aliases.conf`:

```text
myapp  my-app
```

Rồi dùng `bash patch.sh myapp`.

### Override tạm bằng env

Không muốn tạo file config thì có thể override trực tiếp:

```bash
TARGET_APP=my-app \
APP_NAME="My App" \
APP_PACKAGE=com.example.myapp \
APKMIRROR_ORG=example-org \
APKMIRROR_APP=my-app \
APKMIRROR_FILE_PREFIX=my-app \
ARTIFACT_PREFIX=my-app \
bash patch.sh
```

> Việc patch app khác còn phụ thuộc `morphe-patches` và `morphe-desktop` có hỗ trợ app đó hay không. Script chỉ tự động hóa việc tải APK/bundle từ APKMirror và gọi Morphe CLI.

## APK và bundle

Một số app/version trên APKMirror chỉ có bundle (nhiều file APK split) chứ không có APK universal. Script sẽ:

1. Chọn bundle phù hợp nhất (ưu tiên `universal`).
2. Tải bundle (`.apkm`/`.apks`/`.xapk`).
3. Tải `APKEditor` mới nhất từ [`REAndroid/APKEditor`](https://github.com/REAndroid/APKEditor).
4. Merge bundle thành một APK duy nhất:

```bash
java -jar APKEditor.jar m -i bundle.apkm -o output.apk
```

Nếu file tải về đã là APK đơn thì bỏ qua bước merge.

HTML của APKMirror được đọc trực tiếp vào bộ nhớ và pipe vào parser, không ghi ra file tạm.

## Cache APK gốc

APK chưa patch được lưu cache trong thư mục `downloads/` theo tên:

```
downloads/<app>-<version>-universal.apk
```

Ví dụ:

```
downloads/youtube-21.47.483-universal.apk
downloads/youtube-music-8.12.52-universal.apk
downloads/messenger-589.0.0.118.98-universal.apk
```

- Trước khi tải, script kiểm tra cache theo **app + version**. Nếu đã có APK hợp lệ của đúng app/version đó thì **tái sử dụng**, không gọi APKMirror.
- Khi dọn cache, script chỉ xoá các version cũ của **app hiện tại**; cache của app khác được giữ nguyên.
- Cache được xác thực bằng nội dung file: file phải là APK đơn thật sự, không phải bundle hay HTML lỗi.
- Bundle thô được dùng tạm để merge rồi xoá; cache chỉ giữ APK cuối cùng.
- File tải dở được ghi ra `*.part` rồi mới đổi tên, nên cache không bao giờ chứa APK hỏng/thiếu. APK nhỏ hơn 1 MB bị coi là lỗi và sẽ được tải lại.
- Trên GitHub Actions, thư mục `downloads/` được giữ lại giữa các lần chạy bằng `actions/cache`.

## Ký APK

Mặc định script **không ký** (`SIGN_APK=auto` và chưa có keystore). Khi có keystore, APK cuối được ký trước khi upload.

Cấu hình trong `config/signing.conf` hoặc bằng env:

| Biến | Ý nghĩa |
| --- | --- |
| `SIGN_APK` | `auto` (mặc định), `true` (bắt buộc ký), `false` (không ký) |
| `KEYSTORE_PATH` | Đường dẫn file `.jks` / `.keystore` |
| `KEYSTORE_BASE64` | Nội dung keystore dạng base64 (dùng cho CI) |
| `KEYSTORE_PASSWORD` | Mật khẩu keystore |
| `KEY_ALIAS` | Alias của key |
| `KEY_PASSWORD` | Mật khẩu key; mặc định dùng chung với `KEYSTORE_PASSWORD` |
| `APKSIGNER` | Đường dẫn `apksigner` cụ thể (tùy chọn) |
| `JARSIGNER` | Đường dẫn `jarsigner` cụ thể (tùy chọn) |

Tạo keystore local:

```bash
mkdir -p signing
keytool -genkeypair -v \
  -keystore signing/morphe.jks \
  -alias morphe \
  -keyalg RSA -keysize 2048 -validity 10000
```

Chạy với keystore:

```bash
export KEYSTORE_PATH=signing/morphe.jks
export KEYSTORE_PASSWORD='...'
export KEY_ALIAS=morphe
export KEY_PASSWORD='...'
bash patch.sh
```

Script ưu tiên `apksigner` (trong `PATH` hoặc `$ANDROID_HOME/build-tools`), sau đó fallback sang `jarsigner` của JDK. Nếu không tìm thấy tool ký mà keystore đã cấu hình, script sẽ báo lỗi.

Trên GitHub Actions, thêm các repository secrets:

```text
KEYSTORE_BASE64      # base64 -w0 signing/morphe.jks
KEYSTORE_PASSWORD
KEY_ALIAS
KEY_PASSWORD
```

Nếu các secret này để trống, bước ký sẽ tự bỏ qua.

## Release

Tag release **chính xác là version của `morphe-patches`**, không có prefix app và không phải version YouTube:

```
<patches-version>
```

Ví dụ:

```
v2.4.0
```

Nếu patches version không đổi, lần chạy sau sẽ **bỏ qua**. Khi patches version mới, một release mới sẽ được tạo; APK bên trong vẫn giữ tên theo version app, ví dụ `youtube-21.47.483-morphe.apk`.

Phần mô tả release hiển thị cả patches version và app version để dễ đối chiếu. Nếu nhiều app cùng dùng chung một patches version, mỗi app vẫn được theo dõi riêng qua marker trong phần mô tả release.

## GitHub Actions

Workflow nằm ở `.github/workflows/patch.yml` và chạy `bash patch.sh` (mặc định YouTube).

Để patch app khác trong CI, thêm env `TARGET_APP` vào bước chạy script, ví dụ:

```yaml
env:
  TARGET_APP: youtube-music
```
