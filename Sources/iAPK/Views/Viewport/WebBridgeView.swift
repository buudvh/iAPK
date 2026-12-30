import SwiftUI
import WebKit

/// WKWebView bridge, step 1: links a guest app opens with ACTION_VIEW
/// (Sys.host "url ...") render in a real WKWebView overlay inside iAPK
/// instead of being dropped. Overlay, not a sheet — sheets come up black
/// under LiveContainer.
struct WebBridgeView: View {
    let url: URL
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "safari.fill")
                    .foregroundColor(.blue)
                Text(url.host ?? url.absoluteString)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
                Button {
                    UIApplication.shared.open(url)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(UIColor.secondarySystemBackground))
            WKWebViewRepresentable(url: url)
        }
        .background(Color(UIColor.systemBackground))
    }
}

private struct WKWebViewRepresentable: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if uiView.url != url {
            uiView.load(URLRequest(url: url))
        }
    }
}

/// Capability probes for the advanced rows: what this install can really do.
enum AdvancedCapabilities {
    static var metalDeviceName: String {
        MTLCreateSystemDefaultDevice()?.name ?? "không có Metal"
    }

    /// True only if the process may map executable memory (StikJIT/sideload
    /// JIT). Plain LiveContainer installs return false.
    static var jitAvailable: Bool {
        let size = 16384
        let p = mmap(nil, size, PROT_READ | PROT_WRITE | PROT_EXEC,
                     MAP_PRIVATE | MAP_ANON, -1, 0)
        if p == MAP_FAILED { return false }
        munmap(p, size)
        return true
    }
}
