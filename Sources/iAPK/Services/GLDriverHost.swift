import Foundation
import OpenGLES

/// Host GPU driver for guest GLES: EAGLContext (OpenGL ES 3) contexts
/// with sharegroups, gl* symbols resolved from the process. This is the
/// seam ANGLE-on-Metal would replace; the guest protocol is identical.
final class GLDriverHost {
    static let shared = GLDriverHost()
    private var contexts: [UInt64: EAGLContext] = [:]
    private var next: UInt64 = 1
    private let lock = NSLock()

    /// op: 0 create(share) -> id, 1 destroy(id), 2 current(id) -> bool
    func call(op: Int32, arg: UInt64) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        switch op {
        case 0:
            let sharegroup = contexts[arg]?.sharegroup
            let ctx = sharegroup.flatMap { EAGLContext(api: .openGLES3, sharegroup: $0) }
                ?? EAGLContext(api: .openGLES3)
                ?? EAGLContext(api: .openGLES2)
            guard let ctx else { return 0 }
            let id = next
            next += 1
            contexts[id] = ctx
            return id
        case 1:
            if EAGLContext.current() === contexts[arg] {
                EAGLContext.setCurrent(nil)
            }
            contexts[arg] = nil
            return 0
        case 2:
            if arg == 0 {
                EAGLContext.setCurrent(nil)
                return 1
            }
            guard let ctx = contexts[arg] else { return 0 }
            return EAGLContext.setCurrent(ctx) ? 1 : 0
        default:
            return 0
        }
    }

    func address(_ name: String) -> UInt {
        let handle = dlopen(nil, RTLD_NOW)
        guard let sym = dlsym(handle, name) else { return 0 }
        return UInt(bitPattern: sym)
    }
}
