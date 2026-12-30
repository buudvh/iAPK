import SwiftUI

struct FloatingControlsOverlay: View {
    let style: FloatingControlStyle
    let appName: String
    let rssMB: Double
    let fpsEstimate: Int
    @Binding var isExpanded: Bool
    @Binding var showKeyboard: Bool
    @Binding var showLogs: Bool
    @Binding var networkEnabled: Bool

    let onBack: () -> Void
    let onRotate: () -> Void
    let onToggleNetwork: () -> Void
    let onExit: () -> Void

    @State private var orbOffsetY: CGFloat = 120
    @State private var orbOnRight: Bool = true
    @GestureState private var dragDelta: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            switch style {
            case .hud2x3:
                hudStyleBody(in: geo)
            case .bottomDock:
                dockStyleBody(in: geo)
            }
        }
    }

    // MARK: - Style A: AssistiveTouch Orb -> Symmetric 2x3 Control Center HUD

    @ViewBuilder
    private func hudStyleBody(in geo: GeometryProxy) -> some View {
        if !isExpanded {
            let clampedY = min(max(orbOffsetY + dragDelta.height, 80), geo.size.height - 110)
            let xPos: CGFloat = orbOnRight ? (geo.size.width - 34) : 34

            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                    isExpanded = true
                }
            } label: {
                ZStack {
                    Circle()
                        .fill(.ultraThinMaterial)
                        .frame(width: 46, height: 46)
                        .overlay(
                            Circle()
                                .stroke(Color.white.opacity(0.24), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)

                    Circle()
                        .stroke(Color.white.opacity(0.45), lineWidth: 2)
                        .frame(width: 22, height: 22)

                    Circle()
                        .fill(Color.white.opacity(0.92))
                        .frame(width: 10, height: 10)
                }
            }
            .position(x: xPos + dragDelta.width, y: clampedY)
            .gesture(
                DragGesture()
                    .updating($dragDelta) { value, state, _ in
                        state = value.translation
                    }
                    .onEnded { value in
                        let finalX = xPos + value.translation.width
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            orbOnRight = finalX >= geo.size.width * 0.5
                            orbOffsetY = min(max(orbOffsetY + value.translation.height, 80), geo.size.height - 110)
                        }
                    }
            )
            .accessibilityLabel("Mở bảng điều khiển Android")
        } else {
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            isExpanded = false
                        }
                    }

                VStack(spacing: 14) {
                    HStack {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 8, height: 8)
                            Text(appName)
                                .font(.footnote.weight(.semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Text("· \(Int(rssMB)) MB · \(fpsEstimate) FPS")
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.white.opacity(0.75))
                        }

                        Spacer()

                        Button {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                isExpanded = false
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.bold))
                                .foregroundColor(.white.opacity(0.85))
                                .frame(width: 28, height: 28)
                                .background(Color.white.opacity(0.14), in: Circle())
                        }
                    }
                    .padding(.horizontal, 4)

                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10)
                        ],
                        spacing: 10
                    ) {
                        hudTile(icon: "chevron.left", title: "Quay lại", tint: nil) {
                            onBack()
                            isExpanded = false
                        }

                        hudTile(icon: "keyboard", title: "Bàn phím", tint: showKeyboard ? Color.accentColor : nil) {
                            showKeyboard.toggle()
                            if showKeyboard { showLogs = false }
                            isExpanded = false
                        }

                        hudTile(icon: "rotate.right", title: "Xoay màn", tint: nil) {
                            onRotate()
                            isExpanded = false
                        }

                        hudTile(icon: "terminal", title: "Logcat", tint: showLogs ? Color.accentColor : nil) {
                            showLogs.toggle()
                            if showLogs { showKeyboard = false }
                            isExpanded = false
                        }

                        hudTile(
                            icon: networkEnabled ? "wifi" : "wifi.slash",
                            title: networkEnabled ? "Mạng bật" : "Mạng tắt",
                            tint: networkEnabled ? Color.green.opacity(0.35) : Color.orange.opacity(0.35)
                        ) {
                            onToggleNetwork()
                        }

                        hudTile(icon: "rectangle.portrait.and.arrow.right", title: "Thoát app", tint: Color.red.opacity(0.45)) {
                            isExpanded = false
                            onExit()
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: 320)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
                .padding(.bottom, 28)
                .transition(.scale(scale: 0.92).combined(with: .opacity))
            }
        }
    }

    private func hudTile(icon: String, title: String, tint: Color?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .semibold))
                Text(title)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .background(tint ?? Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Style B: Compact Bottom Horizontal Glass Dock

    @ViewBuilder
    private func dockStyleBody(in geo: GeometryProxy) -> some View {
        VStack {
            Spacer()
            if !isExpanded {
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        isExpanded = true
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 7, height: 7)
                        Text("Điều khiển")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.white.opacity(0.92))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.20), lineWidth: 1))
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                }
                .padding(.bottom, 10)
            } else {
                HStack(spacing: 8) {
                    dockButton(icon: "chevron.left", bg: Color.white.opacity(0.14), action: onBack)
                    dockButton(icon: "keyboard", bg: showKeyboard ? Color.accentColor : Color.white.opacity(0.14)) {
                        showKeyboard.toggle()
                        if showKeyboard { showLogs = false }
                    }
                    dockButton(icon: "rotate.right", bg: Color.white.opacity(0.14), action: onRotate)
                    dockButton(icon: "terminal", bg: showLogs ? Color.accentColor : Color.white.opacity(0.14)) {
                        showLogs.toggle()
                        if showLogs { showKeyboard = false }
                    }
                    dockButton(icon: "rectangle.portrait.and.arrow.right", bg: Color.red.opacity(0.85)) {
                        isExpanded = false
                        onExit()
                    }
                    Button {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                            isExpanded = false
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white.opacity(0.75))
                            .frame(width: 32, height: 40)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.20), lineWidth: 1))
                .shadow(color: .black.opacity(0.42), radius: 18, y: 8)
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func dockButton(icon: String, bg: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 40, height: 40)
                .background(bg, in: Circle())
        }
        .buttonStyle(.plain)
    }
}
