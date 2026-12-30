import SwiftUI

struct APKDetailSheet: View {
    let app: InstalledAPK

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var libraryStore: APKLibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var confirmUninstall = false
    @State private var confirmClearData = false
    @State private var userDataSize: Int64 = 0

    var body: some View {
        NavigationView {
            List {
                Section {
                    HStack(spacing: 14) {
                        if let img = libraryStore.iconImage(for: app) {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        } else {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.accentColor)
                                .frame(width: 56, height: 56)
                                .overlay(
                                    Text(app.badgeLetter)
                                        .font(.title2.bold())
                                        .foregroundColor(.white)
                                )
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.displayName)
                                .font(.headline)
                            Text(app.packageName)
                                .font(.caption.monospaced())
                                .foregroundColor(.secondary)
                            Text("Phiên bản \(app.versionName)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Dung lượng") {
                    HStack {
                        Text("Gói APK")
                        Spacer()
                        Text(app.formattedSize)
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("Dữ liệu ứng dụng")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: userDataSize, countStyle: .file))
                            .foregroundColor(.secondary)
                    }
                }

                Section {
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            appState.launch(app)
                        }
                    } label: {
                        Label("Chạy ứng dụng", systemImage: "play.fill")
                    }

                    Button {
                        confirmClearData = true
                    } label: {
                        Label("Xóa dữ liệu người dùng", systemImage: "arrow.counterclockwise")
                            .foregroundColor(.orange)
                    }

                    Button(role: .destructive) {
                        confirmUninstall = true
                    } label: {
                        Label("Gỡ cài đặt", systemImage: "trash")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Chi tiết APK")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Xong") { dismiss() }
                }
            }
            .onAppear {
                userDataSize = libraryStore.userDataSize(for: app)
            }
            .alert("Xóa dữ liệu ứng dụng?", isPresented: $confirmClearData) {
                Button("Hủy", role: .cancel) {}
                Button("Xóa dữ liệu", role: .destructive) {
                    libraryStore.clearUserData(for: app)
                    userDataSize = 0
                    appState.showToast("Đã xóa dữ liệu của \(app.displayName)")
                }
            } message: {
                Text("Toàn bộ tài khoản, cache và tệp lưu trong /data/user/0/\(app.packageName) sẽ bị xóa.")
            }
            .alert("Gỡ cài đặt \(app.displayName)?", isPresented: $confirmUninstall) {
                Button("Hủy", role: .cancel) {}
                Button("Gỡ cài đặt", role: .destructive) {
                    libraryStore.uninstall(app)
                    dismiss()
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
