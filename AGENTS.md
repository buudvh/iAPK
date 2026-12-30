# iAPK — quy ước repo

- Link tải dữ liệu app tự quản (hiện tại: Android 11 system image trên Hugging Face `raikiri1498/iAPKData`) chỉ khai trong `Sources/iAPK/Resources/data-urls.json` (url, sha256URL, sha256 ghim, sizeBytes). Thêm/đổi dữ liệu thì sửa json đó, không hard-code URL trong Swift và không để trong `AppSettings`.
- System image build bằng workflow **Build Android 11 System Image**; workflow đăng lên Hugging Face khi có secret `HF_TOKEN` (quyền ghi dataset) và luôn đăng Release `system-image-v1` làm dự phòng. Sau mỗi lần dựng gói mới, cập nhật `sha256` + `sizeBytes` trong `data-urls.json` khớp file đã đăng.
- `vendor/tinydroid/` là bản vendor của upstream zhinea/tinydroid (PolyForm Noncommercial). `tools/dev/java.sh` cần `tests/apk.sh` để build `home.apk` — đừng xoá thư mục `vendor/tinydroid/tests/` khi tỉa vendor.
- Release tự động: mỗi lượt Build IPA trên `main` đăng Release `build-<run_number>` + cập nhật `apps.json` (5 bản mới nhất) ở nhánh `source` qua `Scripts/ci/publish_altstore_source.py` — nhánh `source` do CI ghi, đừng sửa tay. Nguồn LiveContainer cố định: `https://raw.githubusercontent.com/buudvh/iAPK/source/apps.json`.
