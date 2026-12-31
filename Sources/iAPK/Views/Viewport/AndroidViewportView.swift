import SwiftUI

struct AndroidViewportView: View {
    let app: InstalledAPK

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var imageManager: SystemImageManager
    @EnvironmentObject private var libraryStore: APKLibraryStore
    @EnvironmentObject private var runtime: AndroidRuntimeEngine

    @State private var controlsExpanded = false
    @State private var showKeyboardBar = false
    @State private var showLogDrawer = false
    @State private var keyboardDraft = ""
    @FocusState private var isKeyboardFocused: Bool

    /// Tell the web host where the guest screen is drawn so guest
    /// WebViews (real WKWebViews) can be laid over it.
    private func updateWebViewport(_ geo: GeometryProxy) {
        let guest = runtime.screenSize
        guard guest.width > 0, guest.height > 0, geo.size.width > 0 else { return }
        let scale = min(geo.size.width / guest.width, geo.size.height / guest.height)
        let w = guest.width * scale
        let h = guest.height * scale
        let origin = geo.frame(in: .global).origin
        WebEngineHost.shared.viewportRect = CGRect(
            x: origin.x + (geo.size.width - w) / 2,
            y: origin.y + (geo.size.height - h) / 2,
            width: w, height: h)
        WebEngineHost.shared.guestSize = guest
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                GeometryReader { geo in
                    ZStack {
                        AndroidSurfaceView(
                            image: runtime.currentFrame,
                            androidSize: runtime.screenSize,
                            onTouch: { action, x, y in
                                runtime.sendTouch(action: action, x: x, y: y)
                            }
                        )

                        statusOverlay
                    }
                    .onAppear {
                        bootRuntime(in: geo.size)
                        updateWebViewport(geo)
                    }
                    .onChange(of: geo.size) { _ in updateWebViewport(geo) }
                    .onChange(of: runtime.screenSize) { _ in updateWebViewport(geo) }
                }

                if showKeyboardBar {
                    keyboardInputBar
                }

                if showLogDrawer {
                    liveLogDrawer
                }
            }

            if let webURL = runtime.webURL {
                WebBridgeView(url: webURL) { runtime.webURL = nil }
                    .ignoresSafeArea(edges: .bottom)
                    .zIndex(10)
            }

            FloatingControlsOverlay(
                style: appState.settings.floatingControlStyle,
                appName: app.displayName,
                rssMB: runtime.rssMB,
                fpsEstimate: runtime.fpsEstimate,
                isExpanded: $controlsExpanded,
                showKeyboard: $showKeyboardBar,
                showLogs: $showLogDrawer,
                networkEnabled: $appState.settings.networkEnabled,
                onBack: { runtime.sendBackKey() },
                onRotate: { runtime.toggleRotation() },
                onToggleNetwork: {
                    appState.settings.networkEnabled.toggle()
                    runtime.updateNetwork(appState.settings.networkEnabled)
                },
                onExit: { appState.closeActiveApp() }
            )
        }
        .preferredColorScheme(.dark)
        .onChange(of: runtime.keyboardRequested) { requested in
            withAnimation(.easeInOut(duration: 0.2)) {
                showKeyboardBar = requested
            }
            isKeyboardFocused = requested
        }
        .onChange(of: showKeyboardBar) { open in
            isKeyboardFocused = open
        }
        .onDisappear {
            runtime.stop()
        }
    }

    @ViewBuilder
    private var statusOverlay: some View {
        switch runtime.state {
        case .booting:
            VStack(spacing: 14) {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                    .scaleEffect(1.2)
                Text("Đang khởi động \(app.displayName)…")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                Text("Android 11 · tinydroid-core (Non-JIT)")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.65))
            }
            .padding(24)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))

        case .crashed(let reason):
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 34))
                    .foregroundColor(.orange)
                Text("\(app.displayName) đã dừng")
                    .font(.headline)
                    .foregroundColor(.white)
                Text(reason)
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .lineLimit(5)

                HStack(spacing: 12) {
                    Button("Xem Log") {
                        showLogDrawer = true
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)

                    Button("Về thư viện") {
                        appState.closeActiveApp()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(22)
            .frame(maxWidth: 320)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))

        case .exited:
            VStack(spacing: 14) {
                Text("Ứng dụng đã đóng")
                    .font(.headline)
                    .foregroundColor(.white)
                Button("Về thư viện") {
                    appState.closeActiveApp()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(22)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))

        default:
            EmptyView()
        }
    }

    private var keyboardInputBar: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Nhập văn bản vào Android")
                    .font(.caption.weight(.medium))
                    .foregroundColor(.secondary)
                Spacer()
                Button {
                    // Android KEYCODE_DEL = 67
                    runtime.sendKey(action: 0, code: 67)
                    runtime.sendKey(action: 1, code: 67)
                } label: {
                    Image(systemName: "delete.left")
                        .font(.subheadline)
                }
                .padding(.trailing, 8)

                Button("Xong") {
                    showKeyboardBar = false
                    isKeyboardFocused = false
                }
                .font(.caption.weight(.semibold))
            }

            HStack(spacing: 8) {
                TextField("Gõ văn bản…", text: $keyboardDraft)
                    .textFieldStyle(.roundedBorder)
                    .focused($isKeyboardFocused)
                    .submitLabel(.send)
                    .onSubmit { commitKeyboardText() }

                Button("Gửi") {
                    commitKeyboardText()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(UIColor.secondarySystemBackground))
    }

    private var liveLogDrawer: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Logcat · \(String(format: "%.1f", runtime.rssMB)) MB · \(runtime.fpsEstimate) FPS")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundColor(.white)
                Spacer()
                Button("Đóng") {
                    withAnimation { showLogDrawer = false }
                }
                .font(.caption.weight(.semibold))
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(appState.logs.suffix(80)) { entry in
                        Text(entry.formattedLine)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(entry.levelColor)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(height: 150)
        }
        .padding(12)
        .background(Color.black.opacity(0.92))
        .overlay(Divider(), alignment: .top)
    }

    private func commitKeyboardText() {
        guard !keyboardDraft.isEmpty else {
            // Android KEYCODE_ENTER = 66
            runtime.sendKey(action: 0, code: 66)
            runtime.sendKey(action: 1, code: 66)
            return
        }
        runtime.sendText(keyboardDraft)
        keyboardDraft = ""
    }

    private func bootRuntime(in containerSize: CGSize) {
        // Choose crisp 720p-class Android surface matching iPhone aspect ratio so software rendering stays snappy
        let refSize = containerSize.width > 10 && containerSize.height > 10
            ? containerSize
            : UIScreen.main.bounds.size
        let aspect = max(1.2, min(2.3, refSize.height / max(refSize.width, 1)))
        let width: Int32 = 720
        let height: Int32 = Int32((Double(width) * Double(aspect)).rounded()) & ~1
        let dpi: Int32 = 320

        runtime.start(
            systemDir: imageManager.imageDirectoryURL,
            dataDir: libraryStore.androidDataURL,
            apkGuestPath: app.guestPath,
            width: width,
            height: height,
            dpi: dpi,
            settings: appState.settings
        )
    }
}
