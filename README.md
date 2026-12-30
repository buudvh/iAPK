# iAPK — Run Android APKs on iPhone (iOS 15+)

**iAPK** là ứng dụng iOS chạy trực tiếp file **`.apk` / `.xapk` / `.apks`** (Android 11 · API 30) trên iPhone trong **một tiến trình duy nhất**, không cần máy ảo Linux kernel, không cần Jailbreak và **không cần JIT** — tối ưu cho **SideStore** và **LiveContainer**.

## Kiến trúc tổng quan

- **Lõi thực thi (`vendor/tinydroid/core` + `rust/iapk-bridge`)**:
  - Dựa trên **TinyDroid** (lớp tương thích Android 11 đơn tiến trình, ~25–50 MB RAM, viết bằng Rust + AOSP 11 framework).
  - Chạy DEX bytecode và thư viện native `arm64-v8a` qua interpreter thuần Rust → hoạt động ổn định trên iOS kể cả khi không bật JIT.
  - Đã vá chuẩn cho **Darwin/iOS**: hỗ trợ trang nhớ **16 KiB** (fallback `pread` cho các thư viện `.so` căn lề 4 KiB cũ), cờ `mmap`/`MAP_ANON`, dọn trang zero-fill cho GC, dọn heap sạch khi chuyển app, và socket BSD non-blocking (`SO_NOSIGPIPE`, DNS bất đồng bộ).
- **Ứng dụng iOS (`Sources/iAPK`, SwiftUI iOS 15.0+)**:
  - File `.ipa` gọn nhẹ (~15–20 MB); lần đầu mở app tự tải gói **Android 11 System Image (~41 MB)** từ Hugging Face (`raikiri1498/iAPKData`, link khai trong `Sources/iAPK/Resources/data-urls.json`) kèm kiểm tra **SHA-256** (hoặc nhập file `.zip` từ ứng dụng Tệp).
  - **Thư viện APK**: Nhập `.apk` / `.xapk` / `.apks` qua Files hoặc Share Sheet, tự đọc tên app / package / icon PNG, quản lý dữ liệu ứng dụng bền vững.
  - **Màn hình chạy APK toàn màn hình**: Hỗ trợ cảm ứng, bàn phím tiếng Việt/IME, âm thanh 48 kHz (`AVAudioEngine`), Logcat trực tiếp và **2 kiểu nút nổi** chọn trong Cài đặt (*Lưới 2×3 AssistiveTouch* hoặc *Thanh Dock ngang sát đáy*).

## Cài đặt & Build qua GitHub Actions

1. **Tạo gói Android 11 System Image** (chạy 1 lần):
   - Vào tab **Actions → Build Android 11 System Image → Run workflow**.
   - Workflow tự dựng gói `tinydroid-android11-image.zip` + `.sha256`, đăng lên Hugging Face `raikiri1498/iAPKData` (cần secret `HF_TOKEN` quyền ghi dataset; app tải từ link trong `data-urls.json`) và Release `system-image-v1` làm bản dự phòng. Đổi link/SHA/dung lượng gói mới thì sửa `data-urls.json`, không sửa code.
2. **Build file `iAPK.ipa`**:
   - Vào tab **Actions → Build iAPK Unsigned IPA** (tự chạy khi push lên `main` hoặc chạy tay).
   - Mỗi lượt build `main` tự đăng Release `build-<số build>` (giữ mọi bản) và cập nhật nguồn LiveContainer ở nhánh `source`. Thêm nguồn vào **LiveContainer** (hoặc SideStore/AltStore): `https://raw.githubusercontent.com/buudvh/iAPK/source/apps.json` — app hiện trong nguồn, bấm cài/cập nhật ngay trong LiveContainer.

## Lộ trình Mốc 2

- Tích hợp **WKWebView Bridge** cho các ứng dụng cần WebView nội bộ.
- Tăng tốc đồ họa **OpenGL ES 3 → Metal (ANGLE)** cho game 2D/3D.
- Tùy chọn tăng tốc **JIT (StikJIT / StikDebug)** cho mã DEX và thư viện ARM64.

## Bản quyền & Ghi nhận

- Phần lõi Android compatibility layer kế thừa từ [TinyDroid](https://github.com/zhinea/tinydroid) theo giấy phép **PolyForm Noncommercial License 1.0.0** (miễn phí cho mục đích cá nhân / nghiên cứu phi thương mại; xem [`vendor/tinydroid/LICENSE`](vendor/tinydroid/LICENSE) và [`vendor/tinydroid/NOTICE`](vendor/tinydroid/NOTICE)).
- Phần ứng dụng iOS host (`Sources/iAPK`, `rust/iapk-bridge`, scripts & CI) phục vụ mục đích nghiên cứu và sử dụng cá nhân.
