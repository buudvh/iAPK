//! C FFI entrypoints for iAPK (Swift <-> tinydroid-core).
mod apk;
mod fs;
mod host;
mod net;

use std::collections::HashMap;
use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_void};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use tinydroid_core::machine::{Config, Event, Machine};

#[repr(C)]
#[derive(Clone, Copy)]
pub struct IapkCallbacks {
    pub ctx: *mut c_void,
    pub on_frame: Option<
        unsafe extern "C" fn(
            ctx: *mut c_void,
            rgba_pixels: *const u8,
            width: i32,
            height: i32,
            dirty_x: i32,
            dirty_y: i32,
            dirty_w: i32,
            dirty_h: i32,
        ),
    >,
    pub on_audio: Option<unsafe extern "C" fn(ctx: *mut c_void, pcm: *const i16, count: usize)>,
    pub on_log: Option<
        unsafe extern "C" fn(
            ctx: *mut c_void,
            priority: i32,
            tag: *const c_char,
            msg: *const c_char,
        ),
    >,
    pub on_event:
        Option<unsafe extern "C" fn(ctx: *mut c_void, kind: i32, payload: *const c_char)>,
    pub on_resize: Option<unsafe extern "C" fn(ctx: *mut c_void, width: i32, height: i32)>,
    pub on_web: Option<unsafe extern "C" fn(ctx: *mut c_void, cmd: *const c_char) -> bool>,
    pub on_gl: Option<unsafe extern "C" fn(ctx: *mut c_void, op: i32, arg: u64) -> u64>,
    pub on_gl_address:
        Option<unsafe extern "C" fn(ctx: *mut c_void, name: *const c_char) -> usize>,
}

unsafe impl Send for IapkCallbacks {}

#[repr(C)]
pub struct IapkConfig {
    pub system_dir: *const c_char,
    pub data_dir: *const c_char,
    pub apk_guest_path: *const c_char,
    pub locale: *const c_char,
    pub timezone: *const c_char,
    pub width: i32,
    pub height: i32,
    pub dpi: i32,
    pub ram_budget_mb: u32,
    pub target_fps: u32,
    pub network_enabled: bool,
    pub audio_enabled: bool,
}

#[repr(C)]
pub struct IapkStats {
    pub rss_kb: u64,
    pub java_heap_bytes: u64,
    pub classes_loaded: u64,
    pub thread_count: u64,
    pub instructions: u64,
    pub screen_width: i32,
    pub screen_height: i32,
    pub running: bool,
}

#[repr(C)]
pub struct IapkApkInfo {
    pub package_name: *mut c_char,
    pub app_label: *mut c_char,
    pub version_name: *mut c_char,
    pub icon_png_data: *mut u8,
    pub icon_png_len: usize,
    pub icon_bg_argb: u32,
    pub valid: bool,
}

const IAPK_EVENT_HOME: i32 = 1;
const IAPK_EVENT_OPEN: i32 = 2;
const IAPK_EVENT_KEYBOARD_SHOW: i32 = 3;
const IAPK_EVENT_KEYBOARD_HIDE: i32 = 4;
const IAPK_EVENT_DRAWN: i32 = 5;
const IAPK_EVENT_IDLE: i32 = 6;
const IAPK_EVENT_CRASH: i32 = 7;
const IAPK_EVENT_EXIT: i32 = 8;
const IAPK_EVENT_OTHER: i32 = 9;

pub struct IapkEngine {
    machine: Machine,
    callbacks: IapkCallbacks,
    net_enabled: Arc<AtomicBool>,
    audio_enabled: Arc<AtomicBool>,
    exited: bool,
}

unsafe fn cstr_to_string(p: *const c_char) -> String {
    if p.is_null() {
        return String::new();
    }
    CStr::from_ptr(p).to_string_lossy().into_owned()
}

/// Last Rust panic message, captured by the panic hook so a crash reports
/// *what* panicked instead of a generic string (the hook output itself goes
/// to stderr, which nobody sees on iOS).
static LAST_PANIC: OnceLock<Mutex<String>> = OnceLock::new();

fn install_panic_hook() {
    static HOOK: OnceLock<()> = OnceLock::new();
    HOOK.get_or_init(|| {
        std::panic::set_hook(Box::new(|info| {
            let payload = if let Some(s) = info.payload().downcast_ref::<&str>() {
                s.to_string()
            } else if let Some(s) = info.payload().downcast_ref::<String>() {
                s.clone()
            } else {
                "unknown panic payload".to_string()
            };
            let location = info
                .location()
                .map(|l| format!(" at {}:{}:{}", l.file(), l.line(), l.column()))
                .unwrap_or_default();
            let slot = LAST_PANIC.get_or_init(|| Mutex::new(String::new()));
            if let Ok(mut guard) = slot.lock() {
                *guard = format!("{payload}{location}");
            }
        }));
    });
}

fn last_panic_message() -> String {
    LAST_PANIC
        .get()
        .and_then(|m| m.lock().ok().map(|g| g.clone()))
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "unknown Rust panic".to_string())
}


// ---- Native fault guard (arm64) ----
// On x86_64 the core catches guest faults itself (trap::guard); on arm64
// trap::catch is a no-op, so a guest native fault (SIGBUS/SIGSEGV from the
// interpreter touching bad guest memory) would kill the whole app — exactly
// the vbook.apk crash of 30/12. This guard wraps every engine entrypoint in
// sigsetjmp: the signal handler longjmps back here and the fault becomes a
// normal crash event with the app still alive. State touched by the aborted
// call is abandoned (leaked), never reused: the engine is marked exited.
#[repr(C)]
struct SigJmpBuf([u64; 64]); // Darwin sigjmp_buf is 49 ints; oversized on purpose.

extern "C" {
    fn sigsetjmp(env: *mut SigJmpBuf, savemask: i32) -> i32;
    fn siglongjmp(env: *mut SigJmpBuf, val: i32) -> !;
}

thread_local! {
    static FAULT_GUARD: std::cell::Cell<*mut SigJmpBuf> = const { std::cell::Cell::new(std::ptr::null_mut()) };
}

/// Handler that was installed before ours (the Swift log handler), chained
/// for faults outside the engine so its FATAL log line still gets written.
static PREV_HANDLER: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

extern "C" fn fault_handler(sig: i32) {
    let buf = FAULT_GUARD.try_with(|g| g.get()).unwrap_or(std::ptr::null_mut());
    if !buf.is_null() {
        unsafe { siglongjmp(buf, sig) }
    }
    // Fault outside the engine: chain to the previous handler, else default.
    let prev = PREV_HANDLER.load(std::sync::atomic::Ordering::Relaxed);
    unsafe {
        if prev != 0 && prev != libc::SIG_DFL as usize && prev != libc::SIG_IGN as usize {
            let handler: extern "C" fn(i32) = std::mem::transmute(prev);
            handler(sig);
        }
        libc::signal(sig, libc::SIG_DFL);
        libc::raise(sig);
    }
}

fn install_fault_handler() {
    static ONCE: OnceLock<()> = OnceLock::new();
    ONCE.get_or_init(|| unsafe {
        for sig in [libc::SIGSEGV, libc::SIGBUS, libc::SIGILL, libc::SIGFPE] {
            let prev = libc::signal(sig, fault_handler as usize);
            if sig == libc::SIGBUS {
                PREV_HANDLER.store(prev as usize, std::sync::atomic::Ordering::Relaxed);
            }
        }
    });
}

/// Run `f`; on a native fault return Err(signal number) instead of dying.
fn guarded<T>(f: impl FnOnce() -> T) -> Result<T, i32> {
    install_fault_handler();
    let buf = Box::into_raw(Box::new(SigJmpBuf([0; 64])));
    FAULT_GUARD.with(|g| g.set(buf));
    let rc = unsafe { sigsetjmp(buf, 1) };
    if rc != 0 {
        FAULT_GUARD.with(|g| g.set(std::ptr::null_mut()));
        drop(unsafe { Box::from_raw(buf) });
        return Err(rc);
    }
    let result = f();
    FAULT_GUARD.with(|g| g.set(std::ptr::null_mut()));
    drop(unsafe { Box::from_raw(buf) });
    Ok(result)
}

fn fault_name(sig: i32) -> &'static str {
    match sig {
        libc::SIGSEGV => "SIGSEGV",
        libc::SIGBUS => "SIGBUS",
        libc::SIGILL => "SIGILL",
        libc::SIGFPE => "SIGFPE",
        _ => "native fault",
    }
}

fn write_error(error_out: *mut *mut c_char, msg: &str) {
    if error_out.is_null() {
        return;
    }
    let clean = msg.replace('\0', " ");
    if let Ok(cs) = CString::new(clean) {
        unsafe {
            *error_out = cs.into_raw();
        }
    }
}

/// Cache read-only mmap'd boot DEX files per system image directory so launching
/// multiple APKs sequentially inside one iOS process never leaks mmap regions.
fn load_boot_dex(system_dir: &str) -> Result<Vec<(String, &'static [u8])>, String> {
    static CACHE: OnceLock<Mutex<HashMap<String, Vec<(String, &'static [u8])>>>> = OnceLock::new();
    let map = CACHE.get_or_init(|| Mutex::new(HashMap::new()));
    let key = system_dir.trim_end_matches('/').to_string();
    if let Some(cached) = map.lock().unwrap().get(&key) {
        return Ok(cached.clone());
    }

    let fw_dir = Path::new(&key).join("system").join("framework");
    let td_dex = fw_dir.join("tinydroid.dex");
    if !td_dex.exists() {
        return Err(format!(
            "System image missing tinydroid.dex at {}",
            td_dex.display()
        ));
    }
    let mut jars = vec![(
        "/system/framework/tinydroid.jar".to_string(),
        fs::map_file_ro(&td_dex)?,
    )];

    for i in 1..=32 {
        let name = if i == 1 {
            "classes.dex".to_string()
        } else {
            format!("classes{i}.dex")
        };
        let p = fw_dir.join(&name);
        if !p.exists() {
            break;
        }
        jars.push((
            "/system/framework/framework.jar".to_string(),
            fs::map_file_ro(&p)?,
        ));
    }

    if jars.len() < 2 {
        return Err(format!(
            "System image missing framework classes.dex in {}",
            fw_dir.display()
        ));
    }

    map.lock().unwrap().insert(key, jars.clone());
    Ok(jars)
}

fn emit_event(callbacks: &IapkCallbacks, kind: i32, payload: &str) {
    if let Some(cb) = callbacks.on_event {
        let c_payload = CString::new(payload.replace('\0', " ")).unwrap_or_default();
        unsafe {
            cb(callbacks.ctx, kind, c_payload.as_ptr());
        }
    }
}

/// DevTools messages from the Swift WKWebView host, waiting for the guest.
/// One engine runs at a time, so a process-global queue is enough.
pub static WEB_SAID: OnceLock<Mutex<std::collections::VecDeque<(u32, String)>>> = OnceLock::new();

pub fn web_said_queue() -> &'static Mutex<std::collections::VecDeque<(u32, String)>> {
    WEB_SAID.get_or_init(|| Mutex::new(std::collections::VecDeque::new()))
}

#[no_mangle]
pub unsafe extern "C" fn iapk_web_push(page: i32, cdp_json: *const c_char) {
    if cdp_json.is_null() || page < 0 {
        return;
    }
    let msg = std::ffi::CStr::from_ptr(cdp_json).to_string_lossy().into_owned();
    if let Ok(mut q) = web_said_queue().lock() {
        if q.len() < 4096 {
            q.push_back((page as u32, msg));
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn iapk_engine_create(
    config: *const IapkConfig,
    callbacks: *const IapkCallbacks,
    error_out: *mut *mut c_char,
) -> *mut IapkEngine {
    if config.is_null() || callbacks.is_null() {
        write_error(error_out, "Null config or callbacks");
        return std::ptr::null_mut();
    }

    install_panic_hook();
    let cfg = &*config;
    let cbs = *callbacks;

    let res = guarded(|| std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<IapkEngine, String> {
        let system_dir = cstr_to_string(cfg.system_dir);
        let data_dir = cstr_to_string(cfg.data_dir);
        let apk_guest_path = cstr_to_string(cfg.apk_guest_path);
        let locale = cstr_to_string(cfg.locale);
        let timezone = cstr_to_string(cfg.timezone);

        let w = cfg.width.clamp(240, 2160);
        let h = cfg.height.clamp(320, 3840);
        let dpi = cfg.dpi.clamp(120, 640);

        let boot_jars = load_boot_dex(&system_dir)?;
        let ios_fs = fs::IosFs::new(&system_dir, &data_dir);

        let net_enabled = Arc::new(AtomicBool::new(cfg.network_enabled));
        let audio_enabled = Arc::new(AtomicBool::new(cfg.audio_enabled));
        let ios_host = host::IosHost::new(
            cbs,
            data_dir.clone(),
            w,
            h,
            net_enabled.clone(),
            audio_enabled.clone(),
        );

        let mut mc = Config {
            w,
            h,
            dpi,
            rgb565: false,
            locale: if locale.is_empty() {
                "en-US".to_string()
            } else {
                locale
            },
            tz: if timezone.is_empty() {
                "UTC".to_string()
            } else {
                timezone
            },
            hours: None,
            sim: String::new(),
            ram_mb: 512,
            cache: "/data/cache".to_string(),
            budget_mb: cfg.ram_budget_mb.clamp(32, 512),
            net: cfg.network_enabled,
            props: vec![("ro.product.model".into(), "iAPK (iOS)".into())],
        };

        let prefs_path = Path::new(&data_dir).join("data/system/prefs");
        let prefs_text = std::fs::read_to_string(prefs_path).unwrap_or_default();
        let loc_copy = mc.locale.clone();
        let tz_copy = mc.tz.clone();
        mc.here(loc_copy, tz_copy, None, &prefs_text);

        let mut machine = Machine::new(Box::new(ios_host), Box::new(ios_fs), &boot_jars, &mc)?;
        if cfg.target_fps > 0 {
            machine.fps(cfg.target_fps);
        }
        machine.open(&apk_guest_path)?;

        Ok(IapkEngine {
            machine,
            callbacks: cbs,
            net_enabled,
            audio_enabled,
            exited: false,
        })
    })));

    match res {
        Ok(Ok(Ok(engine))) => Box::into_raw(Box::new(engine)),
        Ok(Ok(Err(e))) => {
            write_error(error_out, &e);
            std::ptr::null_mut()
        }
        Err(sig) => {
            write_error(
                error_out,
                &format!("Native fault {} while booting Android runtime (guest native code)", fault_name(sig)),
            );
            std::ptr::null_mut()
        }
        Ok(Err(_)) => {
            write_error(error_out, &format!("Rust panic while booting Android runtime: {}", last_panic_message()));
            std::ptr::null_mut()
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn iapk_engine_destroy(engine: *mut IapkEngine) {
    if engine.is_null() {
        return;
    }
    let _ = guarded(|| {
        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            let mut eng = Box::from_raw(engine);
            eng.machine.vm.ext.files.fs.sync();
            drop(eng);
        }));
    });
}

#[no_mangle]
pub unsafe extern "C" fn iapk_engine_step(engine: *mut IapkEngine, max_ms: f64) -> f64 {
    if engine.is_null() {
        return -1.0;
    }
    let eng = &mut *engine;
    if eng.exited {
        return -1.0;
    }
    let res = guarded(|| std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let budget_ns = (max_ms.clamp(0.5, 50.0) * 1e6) as u64;
        let next_ns = eng.machine.step(budget_ns);
        let events = eng.machine.events();
        for ev in events {
            match ev {
                Event::Home => emit_event(&eng.callbacks, IAPK_EVENT_HOME, ""),
                Event::Open(s) => emit_event(&eng.callbacks, IAPK_EVENT_OPEN, &s),
                Event::Keyboard(true) => emit_event(&eng.callbacks, IAPK_EVENT_KEYBOARD_SHOW, ""),
                Event::Keyboard(false) => emit_event(&eng.callbacks, IAPK_EVENT_KEYBOARD_HIDE, ""),
                Event::Drawn(s) => emit_event(&eng.callbacks, IAPK_EVENT_DRAWN, &s),
                Event::Idle(s) => emit_event(&eng.callbacks, IAPK_EVENT_IDLE, &s),
                Event::Crash(s) => emit_event(&eng.callbacks, IAPK_EVENT_CRASH, &s),
                Event::Other(s) => emit_event(&eng.callbacks, IAPK_EVENT_OTHER, &s),
            }
        }
        if let Some(code) = eng.machine.vm.exit_code {
            eng.exited = true;
            emit_event(&eng.callbacks, IAPK_EVENT_EXIT, &code.to_string());
            return -1.0;
        }
        if next_ns == u64::MAX {
            16.0
        } else {
            (next_ns as f64 / 1e6).clamp(0.0, 50.0)
        }
    })));

    match res {
        Ok(Ok(ms)) => ms,
        Err(sig) => {
            eng.exited = true;
            emit_event(
                &eng.callbacks,
                IAPK_EVENT_CRASH,
                &format!("Native fault {} in guest code — app Android đã dừng, iAPK vẫn sống", fault_name(sig)),
            );
            -1.0
        }
        Ok(Err(_)) => {
            eng.exited = true;
            emit_event(&eng.callbacks, IAPK_EVENT_CRASH, &format!("VM runtime panic: {}", last_panic_message()));
            -1.0
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn iapk_engine_touch(engine: *mut IapkEngine, action: i32, x: f32, y: f32) {
    guard_ffi(engine, |eng| eng.machine.touch(action, x, y));
}

/// Run an FFI call catching Rust panics; on panic, mark exited and emit a
/// crash event carrying the panic message instead of aborting the app.
unsafe fn guard_ffi(engine: *mut IapkEngine, f: impl FnOnce(&mut IapkEngine)) {
    if engine.is_null() {
        return;
    }
    install_panic_hook();
    let eng = &mut *engine;
    match guarded(|| std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| f(eng)))) {
        Ok(Ok(())) => {}
        Ok(Err(_)) => {
            eng.exited = true;
            emit_event(
                &eng.callbacks,
                IAPK_EVENT_CRASH,
                &format!("VM runtime panic: {}", last_panic_message()),
            );
        }
        Err(sig) => {
            eng.exited = true;
            emit_event(
                &eng.callbacks,
                IAPK_EVENT_CRASH,
                &format!("Native fault {} in guest code — app Android đã dừng, iAPK vẫn sống", fault_name(sig)),
            );
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn iapk_engine_wheel(
    engine: *mut IapkEngine,
    x: f32,
    y: f32,
    dx: f32,
    dy: f32,
    notch: bool,
) {
    guard_ffi(engine, |eng| eng.machine.wheel(x, y, dx, dy, notch));
}

#[no_mangle]
pub unsafe extern "C" fn iapk_engine_key(
    engine: *mut IapkEngine,
    action: i32,
    keycode: i32,
    meta: i32,
) {
    guard_ffi(engine, |eng| eng.machine.key(action, keycode, meta));
}

#[no_mangle]
pub unsafe extern "C" fn iapk_engine_text(engine: *mut IapkEngine, utf8_text: *const c_char) {
    if !utf8_text.is_null() {
        let s = cstr_to_string(utf8_text);
        guard_ffi(engine, |eng| eng.machine.text(&s));
    }
}

#[no_mangle]
pub unsafe extern "C" fn iapk_engine_compose(engine: *mut IapkEngine, utf8_text: *const c_char) {
    if !utf8_text.is_null() {
        let s = cstr_to_string(utf8_text);
        guard_ffi(engine, |eng| eng.machine.compose(&s));
    }
}

#[no_mangle]
pub unsafe extern "C" fn iapk_engine_rotate(engine: *mut IapkEngine, orientation: *const c_char) {
    let s = cstr_to_string(orientation);
    guard_ffi(engine, |eng| eng.machine.turn(&s));
}

#[no_mangle]
pub unsafe extern "C" fn iapk_engine_set_fps(engine: *mut IapkEngine, fps: u32) {
    guard_ffi(engine, |eng| eng.machine.fps(fps));
}

#[no_mangle]
pub unsafe extern "C" fn iapk_engine_set_network(engine: *mut IapkEngine, enabled: bool) {
    if !engine.is_null() {
        (*engine).net_enabled.store(enabled, Ordering::Relaxed);
    }
}

#[no_mangle]
pub unsafe extern "C" fn iapk_engine_set_audio(engine: *mut IapkEngine, enabled: bool) {
    if !engine.is_null() {
        (*engine).audio_enabled.store(enabled, Ordering::Relaxed);
    }
}

#[no_mangle]
pub unsafe extern "C" fn iapk_engine_sync_storage(engine: *mut IapkEngine) {
    guard_ffi(engine, |eng| eng.machine.vm.ext.files.fs.sync());
}

#[no_mangle]
pub unsafe extern "C" fn iapk_engine_gc(engine: *mut IapkEngine) {
    guard_ffi(engine, |eng| eng.machine.vm.gc(true));
}

#[no_mangle]
pub unsafe extern "C" fn iapk_engine_get_stats(engine: *mut IapkEngine, out_stats: *mut IapkStats) {
    if engine.is_null() || out_stats.is_null() {
        return;
    }
    let eng = &*engine;
    let vm = &eng.machine.vm;
    let (w, h) = eng.machine.size();
    *out_stats = IapkStats {
        rss_kb: host::process_rss_kb(),
        java_heap_bytes: vm.heap.used_bytes() as u64,
        classes_loaded: vm.nloaded as u64,
        thread_count: vm.threads.iter().flatten().count() as u64,
        instructions: vm.insns,
        screen_width: w,
        screen_height: h,
        running: !eng.exited,
    };
}

#[no_mangle]
pub unsafe extern "C" fn iapk_inspect_apk(host_apk_path: *const c_char) -> IapkApkInfo {
    let empty = IapkApkInfo {
        package_name: std::ptr::null_mut(),
        app_label: std::ptr::null_mut(),
        version_name: std::ptr::null_mut(),
        icon_png_data: std::ptr::null_mut(),
        icon_png_len: 0,
        icon_bg_argb: 0,
        valid: false,
    };
    if host_apk_path.is_null() {
        return empty;
    }
    let path_str = cstr_to_string(host_apk_path);
    let parsed = std::panic::catch_unwind(|| apk::inspect_host_apk(Path::new(&path_str)));
    let Ok(Some(info)) = parsed else {
        return empty;
    };

    let mut icon_png = info.icon_png;
    let icon_len = icon_png.len();
    let icon_ptr = if icon_len > 0 {
        let mut boxed = icon_png.into_boxed_slice();
        let ptr = boxed.as_mut_ptr();
        std::mem::forget(boxed);
        ptr
    } else {
        icon_png.clear();
        std::ptr::null_mut()
    };

    IapkApkInfo {
        package_name: CString::new(info.package_name.replace('\0', ""))
            .map(CString::into_raw)
            .unwrap_or(std::ptr::null_mut()),
        app_label: CString::new(info.app_label.replace('\0', ""))
            .map(CString::into_raw)
            .unwrap_or(std::ptr::null_mut()),
        version_name: CString::new(info.version_name.replace('\0', ""))
            .map(CString::into_raw)
            .unwrap_or(std::ptr::null_mut()),
        icon_png_data: icon_ptr,
        icon_png_len: icon_len,
        icon_bg_argb: info.icon_bg_argb,
        valid: true,
    }
}

#[no_mangle]
pub unsafe extern "C" fn iapk_free_apk_info(info: IapkApkInfo) {
    iapk_free_string(info.package_name);
    iapk_free_string(info.app_label);
    iapk_free_string(info.version_name);
    if !info.icon_png_data.is_null() && info.icon_png_len > 0 {
        let slice = std::slice::from_raw_parts_mut(info.icon_png_data, info.icon_png_len);
        drop(Box::from_raw(slice as *mut [u8]));
    }
}

#[no_mangle]
pub unsafe extern "C" fn iapk_free_string(s: *mut c_char) {
    if !s.is_null() {
        drop(CString::from_raw(s));
    }
}
