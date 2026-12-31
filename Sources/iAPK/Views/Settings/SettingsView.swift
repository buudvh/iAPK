import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var imageManager: SystemImageManager

    @State private var showImageSheet = false
    @State private var showSharedPicker = false
    @State private var showShareSheet = false
    @State private var shareURL: URL?

    var body: some View {
        NavigationView {
            List {
                // Performance & Controls
                Section("Hiệu năng & Điều khiển") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            squircleIcon("speedometer", color: .blue)
                            Text("Tốc độ khung hình (FPS)")
                                .font(.subheadline.weight(.medium))
                        }
                        Picker("FPS", selection: $appState.settings.fpsMode) {
                            ForEach(FPSMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 4)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            squircleIcon("memorychip", color: .purple)
                            Text("Ngân sách RAM")
                                .font(.subheadline.weight(.medium))
                        }
                        Picker("RAM", selection: $appState.settings.ramBudget) {
                            ForEach(RAMBudgetOption.allCases) { opt in
                                Text(opt.label).tag(opt)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 4)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            squircleIcon("circle.grid.2x2.fill", color: .indigo)
                            Text("Kiểu nút nổi khi chạy APK")
                                .font(.subheadline.weight(.medium))
                        }
                        Picker("Nút nổi", selection: $appState.settings.floatingControlStyle) {
                            ForEach(FloatingControlStyle.allCases) { style in
                                Text(style.title).tag(style)
                            }
                        }
                        .pickerStyle(.segmented)

                        Text(appState.settings.floatingControlStyle.subtitle)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                // Connectivity & Integration
                Section("Kết nối & Tiện ích") {
                    Toggle(isOn: $appState.settings.networkEnabled) {
                        HStack(spacing: 12) {
                            squircleIcon("wifi", color: .green)
                            Text("Cho phép APK kết nối mạng")
                        }
                    }

                    Toggle(isOn: $appState.settings.audioEnabled) {
                        HStack(spacing: 12) {
                            squircleIcon("speaker.wave.2.fill", color: .pink)
                            Text("Âm thanh ứng dụng Android")
                        }
                    }

                    Toggle(isOn: $appState.settings.clipboardSyncEnabled) {
                        HStack(spacing: 12) {
                            squircleIcon("doc.on.clipboard", color: .orange)
                            Text("Đồng bộ Clipboard iOS ↔ Android")
                        }
                    }
                }

                // Android 11 Image & Diagnostics
                Section("Hệ thống Android 11") {
                    Button {
                        showImageSheet = true
                    } label: {
                        HStack(spacing: 12) {
                            squircleIcon("shippingbox.fill", color: .teal)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Android 11 System Image")
                                    .foregroundColor(.primary)
                                Text(imageStatusSummary)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.secondary)
                        }
                    }

                    Button {
                        if let url = appState.exportLogFileURL() {
                            shareURL = url
                            showShareSheet = true
                        } else {
                            appState.showToast("Chưa có dữ liệu nhật ký để xuất.")
                        }
                    } label: {
                        HStack(spacing: 12) {
                            squircleIcon("terminal.fill", color: .gray)
                            Text("Xuất nhật ký chẩn đoán (Logcat)")
                                .foregroundColor(.primary)
                            Spacer()
                            Image(systemName: "square.and.arrow.up")
                                .font(.footnote)
                                .foregroundColor(.accentColor)
                        }
                    }
                }

                // Shared storage: APKs only see the guest /sdcard, never iOS
                // folders outside the sandbox — copy picks into Download.
                Section("Thư mục dùng chung") {
                    Button {
                        showSharedPicker = true
                    } label: {
                        HStack(spacing: 12) {
                            squircleIcon("folder.badge.plus", color: .blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Chép file/thư mục vào Android")
                                    .foregroundColor(.primary)
                                Text("Hiện trong APK ở Download (/sdcard/Download)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.secondary)
                        }
                    }
                    Button {
                        let url = appState.libraryStore.sharedDownloadURL
                        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                        shareURL = url
                        showShareSheet = true
                    } label: {
                        HStack(spacing: 12) {
                            squircleIcon("square.and.arrow.up.on.square", color: .green)
                            Text("Xuất thư mục Download ra ngoài")
                                .foregroundColor(.primary)
                            Spacer()
                            Image(systemName: "square.and.arrow.up")
                                .font(.footnote)
                                .foregroundColor(.accentColor)
                        }
                    }
                }

                // Advanced: real status, not roadmap promises.
                Section("Nâng cao") {
                    advancedRow("WKWebView Bridge", icon: "safari.fill", color: .blue,
                                status: "Link ngoài + WebView trong APK qua WKWebView")
                    advancedRow("GPU Metal (ANGLE GLES 3)", icon: "cube.transparent.fill", color: .cyan,
                                status: "\(AdvancedCapabilities.metalDeviceName) · GLES guest qua GPU (OpenGL ES 3)")
                    advancedRow("Tăng tốc StikJIT (ARM64)", icon: "bolt.fill", color: .yellow,
                                status: AdvancedCapabilities.jitAvailable ? "JIT khả dụng (lõi chưa có codegen ARM64)" : "Chưa có JIT (LiveContainer thường)")
                }

                Section {
                    HStack {
                        Text("Phiên bản iAPK")
                        Spacer()
                        Text("\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?")) · Non-JIT Core")
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("Giấy phép lõi TinyDroid")
                        Spacer()
                        Text("PolyForm Noncommercial 1.0")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Cài đặt")
            .sheet(isPresented: $showImageSheet) {
                SystemImageSetupView(allowDismiss: true)
                    .environmentObject(appState)
                    .environmentObject(imageManager)
            }
            .background {
                DocumentPickerPresenter(
                    isPresented: $showSharedPicker,
                    allowedContentTypes: [.item, .folder],
                    allowsMultipleSelection: true
                ) { urls in
                    let n = appState.libraryStore.importSharedFiles(from: urls)
                    appState.showToast(n > 0 ? "Đã chép \(n) mục vào Download của Android" : "Không chép được file nào")
                }
            }
            .background {
                ShareSheetPresenter(
                    isPresented: $showShareSheet,
                    items: shareURL.map { [$0] } ?? []
                )
            }
        }
        .navigationViewStyle(.stack)
    }

    private var imageStatusSummary: String {
        switch imageManager.phase {
        case .ready(let bytes):
            return "Sẵn sàng · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
        case .downloading(let progress, _, _):
            return "Đang tải \(Int(progress * 100))%"
        case .verifying:
            return "Đang kiểm tra SHA-256…"
        case .extracting(let progress):
            return "Đang giải nén \(Int(progress * 100))%"
        case .failed:
            return "Lỗi — nhấn để thử lại"
        case .notInstalled:
            return "Chưa cài đặt"
        }
    }

    private func squircleIcon(_ name: String, color: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(color)
                .frame(width: 28, height: 28)
            Image(systemName: name)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white)
        }
    }

    private func advancedRow(_ title: String, icon: String, color: Color, status: String) -> some View {
        HStack(spacing: 12) {
            squircleIcon(icon, color: color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(status)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }
}
