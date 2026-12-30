import SwiftUI
import UniformTypeIdentifiers

struct APKLibraryView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var libraryStore: APKLibraryStore

    @State private var searchText = ""
    @State private var showFileImporter = false
    @State private var detailApp: InstalledAPK?

    private var filteredApps: [InstalledAPK] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return libraryStore.apps }
        return libraryStore.apps.filter {
            $0.displayName.lowercased().contains(q) || $0.packageName.lowercased().contains(q)
        }
    }

    private let gridColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 14) {
                    statusStrip

                    if filteredApps.isEmpty {
                        emptyStateCard
                    } else if appState.settings.libraryGridMode {
                        LazyVGrid(columns: gridColumns, spacing: 12) {
                            ForEach(filteredApps) { app in
                                gridCard(for: app)
                            }
                        }
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(filteredApps.enumerated()), id: \.element.id) { idx, app in
                                listRow(for: app)
                                if idx < filteredApps.count - 1 {
                                    Divider().padding(.leading, 68)
                                }
                            }
                        }
                        .background(
                            Color(UIColor.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Color(UIColor.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Thư viện")
            .searchable(text: $searchText, prompt: "Tìm ứng dụng hoặc package…")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            appState.settings.libraryGridMode.toggle()
                        }
                    } label: {
                        Image(systemName: appState.settings.libraryGridMode ? "list.bullet" : "square.grid.2x2")
                    }

                    Button {
                        showFileImporter = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.caption.weight(.bold))
                            Text("Nhập APK")
                                .font(.footnote.weight(.semibold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.accentColor, in: Capsule())
                    }
                }
            }
            .background {
                DocumentPickerPresenter(
                    isPresented: $showFileImporter,
                    allowedContentTypes: Self.importableTypes,
                    allowsMultipleSelection: true,
                    onPick: { urls in
                        for url in urls {
                            appState.importIncomingURL(url)
                        }
                    }
                )
            }
            .sheet(item: $detailApp) { app in
                APKDetailSheet(app: app)
                    .environmentObject(appState)
                    .environmentObject(libraryStore)
            }
        }
        .navigationViewStyle(.stack)
    }

    private var statusStrip: some View {
        HStack {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 8, height: 8)
                Text("Android 11 · Không cần JIT")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button {
                appState.settings.networkEnabled.toggle()
            } label: {
                Label(
                    appState.settings.networkEnabled ? "Mạng bật" : "Ngoại tuyến",
                    systemImage: appState.settings.networkEnabled ? "wifi" : "wifi.slash"
                )
                .font(.footnote.weight(.medium))
                .foregroundColor(appState.settings.networkEnabled ? .green : .orange)
            }
        }
        .padding(.horizontal, 4)
    }

    private var emptyStateCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 38))
                .foregroundColor(.secondary)
            Text(searchText.isEmpty ? "Chưa có file APK nào" : "Không tìm thấy ứng dụng")
                .font(.headline)
            Text(searchText.isEmpty
                 ? "Nhấn “+ Nhập APK” hoặc chia sẻ file .apk, .xapk, .apks từ ứng dụng Tệp để cài và chạy ngay."
                 : "Thử tìm bằng tên ứng dụng hoặc package khác.")
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)

            if searchText.isEmpty {
                Button {
                    showFileImporter = true
                } label: {
                    Label("Chọn file APK từ Tệp", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Color.accentColor, in: Capsule())
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 42)
        .padding(.horizontal, 20)
        .background(
            Color(UIColor.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
    }

    private func gridCard(for app: InstalledAPK) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                appIconView(for: app, size: 48)
                Spacer()
                Button {
                    detailApp = app
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(app.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Text("v\(app.versionName) · \(app.formattedSize)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(UIColor.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onTapGesture {
            appState.launch(app)
        }
        .contextMenu {
            contextButtons(for: app)
        }
    }

    private func listRow(for app: InstalledAPK) -> some View {
        HStack(spacing: 12) {
            appIconView(for: app, size: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text(app.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text("\(app.packageName) · \(app.formattedSize)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                appState.launch(app)
            } label: {
                Text("Mở")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .onTapGesture {
            appState.launch(app)
        }
        .contextMenu {
            contextButtons(for: app)
        }
    }

    @ViewBuilder
    private func contextButtons(for app: InstalledAPK) -> some View {
        Button {
            appState.launch(app)
        } label: {
            Label("Mở ứng dụng", systemImage: "play.fill")
        }

        Button {
            detailApp = app
        } label: {
            Label("Chi tiết & Dữ liệu", systemImage: "info.circle")
        }

        Button(role: .destructive) {
            libraryStore.uninstall(app)
        } label: {
            Label("Gỡ cài đặt", systemImage: "trash")
        }
    }

    @ViewBuilder
    private func appIconView(for app: InstalledAPK, size: CGFloat) -> some View {
        if let uiImage = libraryStore.iconImage(for: app) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
        } else {
            let gradients: [[Color]] = [
                [.blue, .indigo],
                [.red, .orange],
                [.purple, .pink],
                [.green, .teal],
                [.orange, .yellow],
                [.cyan, .blue]
            ]
            let pair = gradients[app.accentHueIndex % gradients.count]
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                    .fill(LinearGradient(colors: pair, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: size, height: size)
                Text(app.badgeLetter)
                    .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
            }
        }
    }

    private static var importableTypes: [UTType] {
        var types: [UTType] = [.zip, .data]
        for ext in ["apk", "xapk", "apks", "apkm"] {
            if let t = UTType(filenameExtension: ext) {
                types.insert(t, at: 0)
            }
        }
        return types
    }
}
