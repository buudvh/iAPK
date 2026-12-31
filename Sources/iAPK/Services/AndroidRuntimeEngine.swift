import CoreGraphics
import Foundation
import UIKit

/// Runs a single tinydroid-core Machine on a dedicated OS thread with an 8 MB stack
/// (required because iOS DispatchQueue worker threads have a small 512 KB stack and rotate OS threads).
final class AndroidRuntimeEngine: ObservableObject {
    enum RuntimeState: Equatable {
        case idle
        case booting
        case running
        case crashed(String)
        case exited
    }

    @Published private(set) var state: RuntimeState = .idle
    @Published private(set) var currentFrame: CGImage?
    @Published private(set) var screenSize: CGSize = CGSize(width: 720, height: 1280)
    @Published private(set) var rssMB: Double = 0
    @Published private(set) var fpsEstimate: Int = 0
    @Published private(set) var keyboardRequested: Bool = false
    @Published var webURL: URL?

    var onLog: ((LogEntry) -> Void)?
    /// Called on the VM thread when the engine loop ends (clean or guest crash).
    var onSessionEnded: (() -> Void)?

    private func breadcrumb(_ message: String, priority: Int32 = 4) {
        onLog?(LogEntry(timestamp: Date(), priority: priority, tag: "iAPK", message: message))
    }

    private enum Command {
        case touch(action: Int32, x: Float, y: Float)
        case key(action: Int32, code: Int32, meta: Int32)
        case text(String)
        case compose(String)
        case rotate(String)
        case setFPS(UInt32)
        case setNetwork(Bool)
        case setAudio(Bool)
        case syncStorage
        case stop
    }

    private let condition = NSCondition()
    private var commands: [Command] = []
    private var vmThread: Thread?
    private var stopRequested = false
    private let audioEngine = AudioOutputEngine()
    private var frameCounter = 0
    private var lastFPSCheck = CFAbsoluteTimeGetCurrent()

    func start(
        systemDir: URL,
        dataDir: URL,
        apkGuestPath: String,
        width: Int32,
        height: Int32,
        dpi: Int32,
        settings: AppSettings
    ) {
        stop()
        condition.lock()
        commands.removeAll()
        stopRequested = false
        condition.unlock()

        DispatchQueue.main.async {
            self.state = .booting
            self.currentFrame = nil
            self.keyboardRequested = false
            self.screenSize = CGSize(width: Int(width), height: Int(height))
        }

        if settings.audioEnabled {
            audioEngine.start()
        }

        let thread = Thread { [weak self] in
            self?.runLoop(
                systemDir: systemDir.path,
                dataDir: dataDir.path,
                apkGuestPath: apkGuestPath,
                width: width,
                height: height,
                dpi: dpi,
                settings: settings
            )
        }
        thread.name = "com.buudvh.iapk.vm"
        thread.stackSize = 8 * 1024 * 1024
        thread.qualityOfService = .userInteractive
        self.vmThread = thread
        thread.start()
    }

    func stop() {
        enqueue(.stop)
        audioEngine.stop()
    }

    func sendTouch(action: Int32, x: Float, y: Float) {
        enqueue(.touch(action: action, x: x, y: y))
    }

    func sendBackKey() {
        // Android KEYCODE_BACK = 4
        enqueue(.key(action: 0, code: 4, meta: 0))
        enqueue(.key(action: 1, code: 4, meta: 0))
    }

    func sendKey(action: Int32, code: Int32, meta: Int32 = 0) {
        enqueue(.key(action: action, code: code, meta: meta))
    }

    func sendText(_ text: String) {
        enqueue(.text(text))
    }

    func sendCompose(_ text: String) {
        enqueue(.compose(text))
    }

    func toggleRotation() {
        enqueue(.rotate(""))
    }

    func updateFPS(_ fps: UInt32) {
        enqueue(.setFPS(fps))
    }

    func updateNetwork(_ enabled: Bool) {
        enqueue(.setNetwork(enabled))
    }

    func updateAudio(_ enabled: Bool) {
        if enabled { audioEngine.start() } else { audioEngine.stop() }
        enqueue(.setAudio(enabled))
    }

    func syncStorage() {
        enqueue(.syncStorage)
    }

    private func enqueue(_ cmd: Command) {
        condition.lock()
        if case .stop = cmd {
            stopRequested = true
        }
        commands.append(cmd)
        condition.signal()
        condition.unlock()
    }

    private func runLoop(
        systemDir: String,
        dataDir: String,
        apkGuestPath: String,
        width: Int32,
        height: Int32,
        dpi: Int32,
        settings: AppSettings
    ) {
        let locale = Locale.preferredLanguages.prefix(2).joined(separator: ",")
        let timezone = TimeZone.current.identifier

        let ctxPtr = Unmanaged.passUnretained(self).toOpaque()
        var callbacks = IapkCallbacks(
            ctx: ctxPtr,
            on_frame: { ctx, rgba, w, h, _, _, _, _ in
                guard let ctx, let rgba else { return }
                let engine = Unmanaged<AndroidRuntimeEngine>.fromOpaque(ctx).takeUnretainedValue()
                engine.handleFrame(rgba: rgba, width: Int(w), height: Int(h))
            },
            on_audio: { ctx, pcm, count in
                guard let ctx, let pcm else { return }
                let engine = Unmanaged<AndroidRuntimeEngine>.fromOpaque(ctx).takeUnretainedValue()
                engine.audioEngine.enqueueInterleavedInt16(pcm, sampleCount: count)
            },
            on_log: { ctx, prio, tagPtr, msgPtr in
                guard let ctx else { return }
                let engine = Unmanaged<AndroidRuntimeEngine>.fromOpaque(ctx).takeUnretainedValue()
                let tag = tagPtr.map { String(cString: $0) } ?? "Android"
                let msg = msgPtr.map { String(cString: $0) } ?? ""
                // Direct call: AppState persists synchronously, then hops to main for UI.
                engine.onLog?(LogEntry(timestamp: Date(), priority: prio, tag: tag, message: msg))
            },
            on_event: { ctx, kind, payloadPtr in
                guard let ctx else { return }
                let engine = Unmanaged<AndroidRuntimeEngine>.fromOpaque(ctx).takeUnretainedValue()
                let payload = payloadPtr.map { String(cString: $0) } ?? ""
                engine.handleEvent(kind: kind, payload: payload)
            },
            on_resize: { ctx, w, h in
                guard let ctx else { return }
                let engine = Unmanaged<AndroidRuntimeEngine>.fromOpaque(ctx).takeUnretainedValue()
                DispatchQueue.main.async {
                    engine.screenSize = CGSize(width: Int(w), height: Int(h))
                }
            },
            on_web: { _, cmdPtr in
                let cmd = cmdPtr.map { String(cString: $0) } ?? ""
                return WebEngineHost.shared.tell(cmd)
            },
            on_gl: { _, op, arg in
                GLDriverHost.shared.call(op: op, arg: arg)
            },
            on_gl_address: { _, namePtr in
                let name = namePtr.map { String(cString: $0) } ?? ""
                return GLDriverHost.shared.address(name)
            }
        )

        breadcrumb("engine_create: system=\(systemDir) data=\(dataDir) apk=\(apkGuestPath) \(width)x\(height)@\(dpi)dpi ram=\(settings.ramBudget.rawValue)MB net=\(settings.networkEnabled)")
        var errorPtr: UnsafeMutablePointer<CChar>?
        let handle: OpaquePointer? = systemDir.withCString { cSys in
            dataDir.withCString { cData in
                apkGuestPath.withCString { cApk in
                    locale.withCString { cLocale in
                        timezone.withCString { cTZ in
                            var cfg = IapkConfig(
                                system_dir: cSys,
                                data_dir: cData,
                                apk_guest_path: cApk,
                                locale: cLocale,
                                timezone: cTZ,
                                width: width,
                                height: height,
                                dpi: dpi,
                                ram_budget_mb: settings.ramBudget.rawValue,
                                target_fps: settings.fpsMode.numericFPS,
                                network_enabled: settings.networkEnabled,
                                audio_enabled: settings.audioEnabled
                            )
                            return iapk_engine_create(&cfg, &callbacks, &errorPtr)
                        }
                    }
                }
            }
        }

        guard let engine = handle else {
            let errMsg = errorPtr.map { String(cString: $0) } ?? "Không khởi động được Android 11 runtime."
            if let errorPtr { iapk_free_string(errorPtr) }
            breadcrumb("engine_create FAILED: \(errMsg)", priority: 6)
            onSessionEnded?()
            DispatchQueue.main.async {
                self.state = .crashed(errMsg)
            }
            return
        }
        breadcrumb("engine_create OK — vào vòng step")

        DispatchQueue.main.async {
            self.state = .running
        }

        var lastStatsTime = CFAbsoluteTimeGetCurrent()

        while true {
            condition.lock()
            let pending = commands
            commands.removeAll(keepingCapacity: true)
            let shouldStop = stopRequested
            condition.unlock()

            for cmd in pending {
                switch cmd {
                case .touch(let a, let x, let y):
                    iapk_engine_touch(engine, a, x, y)
                case .key(let a, let code, let meta):
                    iapk_engine_key(engine, a, code, meta)
                case .text(let s):
                    s.withCString { iapk_engine_text(engine, $0) }
                case .compose(let s):
                    s.withCString { iapk_engine_compose(engine, $0) }
                case .rotate(let o):
                    o.withCString { iapk_engine_rotate(engine, $0) }
                case .setFPS(let fps):
                    iapk_engine_set_fps(engine, fps)
                case .setNetwork(let on):
                    iapk_engine_set_network(engine, on)
                case .setAudio(let on):
                    iapk_engine_set_audio(engine, on)
                case .syncStorage:
                    iapk_engine_sync_storage(engine)
                case .stop:
                    break
                }
            }

            if shouldStop {
                break
            }

            let waitMs = iapk_engine_step(engine, 12.0)
            if waitMs < 0 {
                breadcrumb("engine_step kết thúc (exit/crash phía guest)", priority: 5)
                break
            }

            let now = CFAbsoluteTimeGetCurrent()
            if now - lastStatsTime >= 1.0 {
                lastStatsTime = now
                var st = IapkStats()
                iapk_engine_get_stats(engine, &st)
                let mb = Double(st.rss_kb) / 1024.0
                DispatchQueue.main.async {
                    self.rssMB = mb
                }
            }

            if waitMs > 0.5 {
                condition.lock()
                if commands.isEmpty && !stopRequested {
                    condition.wait(until: Date(timeIntervalSinceNow: min(waitMs, 16.0) / 1000.0))
                }
                condition.unlock()
            }
        }

        iapk_engine_destroy(engine)
        breadcrumb("engine_destroy xong")
        onSessionEnded?()
        audioEngine.stop()

        DispatchQueue.main.async {
            if case .crashed = self.state {
                // Keep crash message visible
            } else {
                self.state = .exited
            }
        }
    }

    private func handleFrame(rgba: UnsafePointer<UInt8>, width: Int, height: Int) {
        let byteCount = width * height * 4
        guard byteCount > 0 else { return }
        let data = Data(bytes: rgba, count: byteCount)
        guard let provider = CGDataProvider(data: data as CFData) else { return }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let cgImage = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) else { return }

        frameCounter += 1
        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - lastFPSCheck
        var newFPS: Int?
        if elapsed >= 0.75 {
            newFPS = Int(round(Double(frameCounter) / elapsed))
            frameCounter = 0
            lastFPSCheck = now
        }

        DispatchQueue.main.async {
            self.currentFrame = cgImage
            if let newFPS {
                self.fpsEstimate = newFPS
            }
        }
    }

    private func handleEvent(kind: Int32, payload: String) {
        DispatchQueue.main.async {
            switch kind {
            case Int32(IAPK_EVENT_KEYBOARD_SHOW):
                self.keyboardRequested = true
            case Int32(IAPK_EVENT_KEYBOARD_HIDE):
                self.keyboardRequested = false
            case Int32(IAPK_EVENT_CRASH):
                self.state = .crashed(payload.isEmpty ? "Ứng dụng Android bị dừng đột ngột." : payload)
            case Int32(IAPK_EVENT_EXIT):
                self.state = .exited
            case Int32(IAPK_EVENT_OTHER):
                // Guest host commands: "url <link>" is ACTION_VIEW http(s).
                if payload.hasPrefix("url "),
                   let url = URL(string: String(payload.dropFirst(4))),
                   url.scheme == "http" || url.scheme == "https" {
                    self.webURL = url
                }
            default:
                break
            }
        }
    }
}
