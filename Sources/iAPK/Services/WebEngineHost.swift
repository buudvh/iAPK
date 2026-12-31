import Foundation
import UIKit
import WebKit

/// WKWebView engine behind guest android.webkit.
///
/// The guest (tinydroid.WebEngine/WebPage) speaks the DevTools protocol to
/// a host browser. WKWebView has no CDP, so this emulates the subset the
/// guest uses: navigation + lifecycle events, Runtime.evaluate, the
/// __android_say binding, screencast frames (periodic snapshots), touch /
/// key / text input synthesized as DOM events, screenshots and PDF.
/// Fetch interception is not emulated (shouldInterceptRequest is not
/// called); pages load directly in WKWebView.
final class WebEngineHost: NSObject {
    static let shared = WebEngineHost()

    private final class Page: NSObject, WKNavigationDelegate, WKScriptMessageHandler, WKUIDelegate {
        let id: Int
        let web: WKWebView
        var casting = false
        var castTimer: Timer?
        var session = 0
        var acked = true
        var maxW = 720
        var lastTouch: (x: Double, y: Double, moved: Bool)?

        init(id: Int) {
            self.id = id
            let cfg = WKWebViewConfiguration()
            cfg.websiteDataStore = .default()
            self.web = WKWebView(frame: CGRect(x: 0, y: 0, width: 360, height: 640), configuration: cfg)
            super.init()
            web.navigationDelegate = self
            web.uiDelegate = self
            // takeSnapshot of a WKWebView outside the window returns a
            // blank image, so park it in the key window, invisible and
            // behind everything.
            web.alpha = 1
            web.isUserInteractionEnabled = true
            web.isHidden = true
            if let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap({ $0.windows })
                .first(where: { $0.isKeyWindow }) ?? UIApplication.shared.windows.first {
                window.addSubview(web)
            }
            cfg.userContentController.add(self, name: "androidSay")
            let bridge = WKUserScript(
                source: "window.__android_say=function(p){window.webkit.messageHandlers.androidSay.postMessage(String(p))};",
                injectionTime: .atDocumentStart, forMainFrameOnly: false)
            cfg.userContentController.addUserScript(bridge)
        }

        // The core sniffs the JSON prefix ({"method":"... / {"id":N,"result":{"data":")
        // to intercept screencast pictures, so key order is fixed by hand.
        func json(_ obj: [String: Any]) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: obj),
                  let s = String(data: data, encoding: .utf8) else { return "{}" }
            return s
        }
        func event(_ method: String, _ params: [String: Any]) {
            let s = "{\"method\":\"\(method)\",\"params\":\(json(params))}"
            s.withCString { iapk_web_push(Int32(id), $0) }
        }
        func reply(_ id: Int, _ result: [String: Any]) {
            let s = "{\"id\":\(id),\"result\":\(json(result))}"
            s.withCString { iapk_web_push(Int32(id), $0) }
        }

        // MARK: WKScriptMessageHandler (__android_say binding)
        func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
            event("Runtime.bindingCalled", [
                "name": "__android_say",
                "payload": String(describing: message.body),
                "executionContextId": 1,
            ])
        }

        // MARK: WKNavigationDelegate
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            event("Page.frameStartedLoading", ["frameId": "1"])
        }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            event("Page.frameNavigated", ["frame": ["id": "1", "url": webView.url?.absoluteString ?? "about:blank"]])
            event("Page.domContentEventFired", ["frameId": "1"])
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            event("Page.loadEventFired", ["frameId": "1"])
            event("Page.frameStoppedLoading", ["frameId": "1"])
            snapshotSoon()
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            event("Page.frameStoppedLoading", ["frameId": "1"])
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            event("Page.frameNavigated", ["frame": [
                "id": "1",
                "url": webView.url?.absoluteString ?? "about:blank",
                "unreachableUrl": webView.url?.absoluteString ?? "",
            ]])
            event("Page.frameStoppedLoading", ["frameId": "1"])
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                event("Page.windowOpen", ["url": url.absoluteString, "userGesture": true])
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        // MARK: WKUIDelegate (JS dialogs)
        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
            event("Page.javascriptDialogOpening", ["type": "alert", "message": message, "url": webView.url?.absoluteString ?? ""])
            completionHandler()
        }
        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            event("Page.javascriptDialogOpening", ["type": "confirm", "message": message, "url": webView.url?.absoluteString ?? ""])
            completionHandler(true)
        }
        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                     defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping (String?) -> Void) {
            event("Page.javascriptDialogOpening", ["type": "prompt", "message": prompt,
                                                   "defaultPrompt": defaultText ?? "",
                                                   "url": webView.url?.absoluteString ?? ""])
            completionHandler(defaultText)
        }

        // MARK: screencast
        func startCast(maxW: Int) {
            self.maxW = maxW
            casting = true
            acked = true
            castTimer?.invalidate()
            castTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                self?.snapshotSoon()
            }
            snapshotSoon()
        }
        func stopCast() {
            casting = false
            castTimer?.invalidate()
            castTimer = nil
        }
        func snapshotSoon() {
            guard casting, acked else { return }
            acked = false
            session += 1
            let s = session
            let cfg = WKSnapshotConfiguration()
            cfg.snapshotWidth = NSNumber(value: Double(maxW) / Double(UIScreen.main.scale))
            web.takeSnapshot(with: cfg) { [weak self] image, _ in
                guard let self else { return }
                guard let image, let jpeg = image.jpegData(compressionQuality: 0.85) else {
                    self.acked = true
                    return
                }
                self.event("Page.screencastFrame", [
                    "data": jpeg.base64EncodedString(),
                    "sessionId": s,
                    "metadata": ["scrollOffsetY": 0, "pageScaleFactor": 1],
                ])
            }
        }
    }

    private var pages: [Int: Page] = [:]
    private var scale: Double = 2
    /// Where the guest screen is drawn, in window points, and its pixel
    /// size. Pages are real WKWebViews laid over the guest viewport
    /// ("own" windows in the guest protocol), so no screencast is needed.
    var viewportRect: CGRect = .zero
    var guestSize: CGSize = CGSize(width: 720, height: 1416)

    /// Called on the VM thread; hops to main. Returns availability at once.
    func tell(_ cmd: String) -> Bool {
        if cmd == "there" { return true }
        if cmd == "own" { return true }
        DispatchQueue.main.async { [weak self] in self?.handle(cmd) }
        return true
    }

    private func handle(_ cmd: String) {
        let parts = cmd.split(separator: " ", maxSplits: 2).map(String.init)
        guard let head = parts.first else { return }
        switch head {
        case "open":
            if parts.count > 1 { scale = Double(parts[1]) ?? 2 }
        case "page":
            guard parts.count > 1, let n = Int(parts[1]) else { return }
            let page = Page(id: n)
            pages[n] = page
            page.event("Tinydroid.ready", ["version": "WKWebView"])
        case "shut":
            guard parts.count > 1, let n = Int(parts[1]) else { return }
            pages[n]?.stopCast()
            pages[n]?.web.removeFromSuperview()
            pages[n] = nil
        case "quit":
            for p in pages.values { p.stopCast(); p.web.removeFromSuperview() }
            pages.removeAll()
        case "send":
            guard parts.count > 2, let n = Int(parts[1]), let page = pages[n] else { return }
            send(page, parts[2])
        case "place":
            // place N spotL spotT spotR spotB partL partT partR partB seen
            let nums = cmd.split(separator: " ").compactMap { Double($0) }
            guard nums.count >= 10, let page = pages[Int(nums[0])] else { return }
            let seen = nums[9] != 0
            page.web.isHidden = !seen
            guard seen, viewportRect.width > 0, guestSize.width > 0 else { return }
            let sx = viewportRect.width / guestSize.width
            let sy = viewportRect.height / guestSize.height
            page.web.frame = CGRect(
                x: viewportRect.minX + nums[1] * sx,
                y: viewportRect.minY + nums[2] * sy,
                width: max(1, (nums[3] - nums[1]) * sx),
                height: max(1, (nums[4] - nums[2]) * sy))
            page.web.superview?.bringSubviewToFront(page.web)
        default:
            break
        }
    }

    private func send(_ page: Page, _ json: String) {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = obj["method"] as? String else { return }
        let id = obj["id"] as? Int ?? 0
        let params = obj["params"] as? [String: Any] ?? [:]
        let web = page.web

        switch method {
        case "Page.getFrameTree":
            page.reply(id, ["frameTree": ["frame": ["id": "1", "url": web.url?.absoluteString ?? "about:blank"]]])
        case "Page.navigate":
            let url = params["url"] as? String ?? "about:blank"
            if let u = URL(string: url) {
                web.load(URLRequest(url: u))
                page.reply(id, ["frameId": "1"])
            } else {
                page.reply(id, ["errorText": "net::ERR_INVALID_URL"])
            }
        case "Page.setDocumentContent":
            web.loadHTMLString(params["html"] as? String ?? "", baseURL: nil)
            page.reply(id, [:])
        case "Page.stopLoading":
            web.stopLoading()
            page.reply(id, [:])
        case "Page.reload":
            web.reload()
            page.reply(id, [:])
        case "Page.addScriptToEvaluateOnNewDocument":
            if let src = params["source"] as? String {
                web.configuration.userContentController.addUserScript(
                    WKUserScript(source: src, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            }
            page.reply(id, ["identifier": "1"])
        case "Runtime.evaluate":
            let expr = params["expression"] as? String ?? ""
            web.evaluateJavaScript(expr) { value, error in
                if error != nil {
                    page.reply(id, ["result": ["type": "undefined"],
                                    "exceptionDetails": ["text": "error"]])
                } else if let value {
                    let type: String
                    switch value {
                    case is String: type = "string"
                    case is NSNumber: type = "number"
                    case is Bool: type = "boolean"
                    default: type = "object"
                    }
                    page.reply(id, ["result": ["type": type, "value": value]])
                } else {
                    page.reply(id, ["result": ["type": "undefined"]])
                }
            }
        case "Page.createIsolatedWorld":
            page.reply(id, ["executionContextId": 1])
        case "Emulation.setDeviceMetricsOverride":
            let w = (params["width"] as? NSNumber)?.doubleValue ?? 0
            let h = (params["height"] as? NSNumber)?.doubleValue ?? 0
            if w > 0, h > 0 {
                web.frame = CGRect(x: 0, y: 0, width: w, height: h)
            }
            page.reply(id, [:])
        case "Emulation.setUserAgentOverride":
            if let ua = params["userAgent"] as? String { web.customUserAgent = ua }
            page.reply(id, [:])
        case "Page.startScreencast":
            let maxW = (params["maxWidth"] as? NSNumber)?.intValue ?? 720
            page.startCast(maxW: maxW)
            page.reply(id, [:])
        case "Page.stopScreencast":
            page.stopCast()
            page.reply(id, [:])
        case "Page.screencastFrameAck":
            page.acked = true
            page.reply(id, [:])
        case "Page.captureScreenshot":
            let cfg = WKSnapshotConfiguration()
            cfg.snapshotWidth = NSNumber(value: Double(page.maxW) / Double(UIScreen.main.scale))
            web.takeSnapshot(with: cfg) { image, _ in
                let b64 = image?.jpegData(compressionQuality: 0.85)?.base64EncodedString() ?? ""
                page.reply(id, ["data": b64])
            }
        case "Page.printToPDF":
            web.createPDF { result in
                switch result {
                case .success(let data):
                    page.reply(id, ["data": data.base64EncodedString()])
                case .failure:
                    page.reply(id, ["data": ""])
                }
            }
        case "Input.dispatchTouchEvent":
            touch(page, params)
            page.reply(id, [:])
        case "Input.dispatchMouseEvent":
            if (params["type"] as? String) == "mouseWheel" {
                let dy = (params["deltaY"] as? NSNumber)?.doubleValue ?? 0
                web.evaluateJavaScript("window.scrollBy(0,\(dy))")
            }
            page.reply(id, [:])
        case "Input.insertText":
            let text = params["text"] as? String ?? ""
            let quoted = (try? JSONSerialization.data(withJSONObject: [text]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
            web.evaluateJavaScript("document.execCommand('insertText',false,\(quoted)[0])")
            page.reply(id, [:])
        case "Input.dispatchKeyEvent":
            let key = params["key"] as? String ?? ""
            if (params["type"] as? String) == "keyDown" {
                if key == "Enter" {
                    web.evaluateJavaScript(
                        "(()=>{const e=document.activeElement;e&&e.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',bubbles:true}));if(e&&e.form)e.form.requestSubmit()})()")
                } else if key == "Backspace" {
                    web.evaluateJavaScript("document.execCommand('delete')")
                }
            }
            page.reply(id, [:])
        case "Page.getNavigationHistory":
            page.reply(id, ["currentIndex": 0,
                            "entries": [["id": 1, "url": web.url?.absoluteString ?? "about:blank", "title": web.title ?? ""]]])
        default:
            // Page.enable, Runtime.enable, Fetch.*, Emulation.*, Network.*,
            // DOM.*, Input.imeSetComposition, ... : accepted, no-op.
            page.reply(id, [:])
        }
    }

    private func touch(_ page: Page, _ params: [String: Any]) {
        let type = params["type"] as? String ?? ""
        let points = params["touchPoints"] as? [[String: Any]] ?? []
        let x = (points.first?["x"] as? NSNumber)?.doubleValue ?? page.lastTouch?.x ?? 0
        let y = (points.first?["y"] as? NSNumber)?.doubleValue ?? page.lastTouch?.y ?? 0
        switch type {
        case "touchStart":
            page.lastTouch = (x, y, false)
            page.web.evaluateJavaScript(
                "(()=>{const e=document.elementFromPoint(\(x),\(y));if(e){window.__t=e;e.dispatchEvent(new TouchEvent('touchstart',{bubbles:true,touches:[new Touch({identifier:0,target:e,clientX:\(x),clientY:\(y)})]}))}})()")
        case "touchMove":
            if let last = page.lastTouch {
                let dy = last.y - y
                if abs(dy) > 2 || abs(last.x - x) > 2 {
                    page.lastTouch = (x, y, true)
                    page.web.evaluateJavaScript("window.scrollBy(0,\(dy))")
                }
            }
        case "touchEnd", "touchCancel":
            let moved = page.lastTouch?.moved ?? false
            page.lastTouch = nil
            if !moved {
                page.web.evaluateJavaScript(
                    "(()=>{const e=document.elementFromPoint(\(x),\(y));if(e){e.dispatchEvent(new TouchEvent('touchend',{bubbles:true,changedTouches:[new Touch({identifier:0,target:e,clientX:\(x),clientY:\(y)})]}));e.focus&&e.focus();e.click&&e.click()}})()")
            }
        case "place":
            // place N spotL spotT spotR spotB partL partT partR partB seen
            let nums = cmd.split(separator: " ").compactMap { Double($0) }
            guard nums.count >= 10, let page = pages[Int(nums[0])] else { return }
            let seen = nums[9] != 0
            page.web.isHidden = !seen
            guard seen, viewportRect.width > 0, guestSize.width > 0 else { return }
            let sx = viewportRect.width / guestSize.width
            let sy = viewportRect.height / guestSize.height
            page.web.frame = CGRect(
                x: viewportRect.minX + nums[1] * sx,
                y: viewportRect.minY + nums[2] * sy,
                width: max(1, (nums[3] - nums[1]) * sx),
                height: max(1, (nums[4] - nums[2]) * sy))
            page.web.superview?.bringSubviewToFront(page.web)
        default:
            break
        }
    }
}
