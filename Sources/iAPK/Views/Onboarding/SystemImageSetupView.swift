import SwiftUI
import UniformTypeIdentifiers

struct SystemImageSetupView: View {
    let allowDismiss: Bool

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var imageManager: SystemImageManager
    @Environment(\.dismiss) private var dismiss

    @State private var showFileImporter = false
    @State private var showCustomURLAlert = false
    @State private var customURLDraft = ""

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 24) {
                        headerSection
                        imageInfoCard
                        statusSection
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 28)
                    .padding(.bottom, 20)
                }

                ctaFooter
                    .padding(.horizontal, 22)
                    .padding(.top, 12)
                    .padding(.bottom, 20)
            }
            .background(Color(UIColor.systemGroupedBackground).ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if allowDismiss {
                        Button("Xong") { dismiss() }
                            .font(.body.weight(.semibold))
                    }
                }
            }
            .background {
                DocumentPickerPresenter(
                    isPresented: $showFileImporter,
                    allowedContentTypes: [.zip],
                    allowsMultipleSelection: false,
                    onPick: { urls in
                        if let url = urls.first {
                            imageManager.importLocalArchive(url: url)
                        }
                    }
                )
            }
        }
        .navigationViewStyle(.stack)
    }

    private var headerSection: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.16, green: 0.78, blue: 0.50), Color(red: 0.04, green: 0.52, blue: 0.96)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 82, height: 82)
                    .shadow(color: Color.accentColor.opacity(0.28), radius: 16, y: 8)

                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundColor(.white)
            }

            VStack(spacing: 6) {
                Text("iAPK")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                Text("Chạy ứng dụng Android (.apk) trực tiếp trên iPhone trong một tiến trình gọn nhẹ, không cần JIT.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
        }
    }

    private var imageInfoCard: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.green)
                        .frame(width: 38, height: 38)
                    Image(systemName: "cpu")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Android 11 System Image")
                        .font(.subheadline.weight(.semibold))
                    Text("API 30 · ~41 MB · Xác thực SHA-256")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                badgeView
            }

            Divider()

            HStack(spacing: 10) {
                metricTile(title: "RAM hoạt động", value: "25 – 50 MB")
                metricTile(title: "Môi trường", value: "Không cần JIT")
            }
        }
        .padding(16)
        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private var badgeView: some View {
        switch imageManager.phase {
        case .ready(let size):
            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                .font(.caption.weight(.semibold))
                .foregroundColor(.green)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.green.opacity(0.14), in: Capsule())
        default:
            Text("Tải 1 lần")
                .font(.caption.weight(.semibold))
                .foregroundColor(.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
        }
    }

    private func metricTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(UIColor.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private var statusSection: some View {
        switch imageManager.phase {
        case .downloading(let progress, let received, let total):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Đang tải từ Hugging Face…")
                        .font(.footnote.weight(.medium))
                    Spacer()
                    Text("\(Int(progress * 100))%")
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundColor(.accentColor)
                }
                ProgressView(value: progress)
                    .tint(.accentColor)
                Text("\(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            .padding(16)
            .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

        case .verifying:
            HStack(spacing: 12) {
                ProgressView()
                Text("Đang kiểm tra toàn vẹn SHA-256…")
                    .font(.footnote.weight(.medium))
                Spacer()
            }
            .padding(16)
            .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

        case .extracting(let progress):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Đang giải nén Android 11…")
                        .font(.footnote.weight(.medium))
                    Spacer()
                    Text("\(Int(progress * 100))%")
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundColor(.accentColor)
                }
                ProgressView(value: progress)
                    .tint(.accentColor)
            }
            .padding(16)
            .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label("Tải / cài đặt thất bại", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.red)
                Text(message)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

        default:
            EmptyView()
        }
    }

    private var ctaFooter: some View {
        VStack(spacing: 10) {
            if case .downloading = imageManager.phase {
                Button(role: .destructive) {
                    imageManager.cancelDownload()
                } label: {
                    Label("Hủy tải xuống", systemImage: "xmark.circle.fill")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                Button {
                    if let entry = AppDataManifest.shared?.systemImage {
                        imageManager.startDownload(from: entry)
                    }
                } label: {
                    Label(
                        imageManager.isReady ? "Tải lại Android 11" : "Tải Android 11 (~41 MB)",
                        systemImage: "arrow.down.circle.fill"
                    )
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .foregroundColor(.white)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .disabled(isBusy)
            }

            Button {
                showFileImporter = true
            } label: {
                Label("Nhập file .zip từ ứng dụng Tệp", systemImage: "folder")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
            }
            .disabled(isBusy)
        }
    }

    private var isBusy: Bool {
        switch imageManager.phase {
        case .downloading, .verifying, .extracting:
            return true
        default:
            return false
        }
    }
}
