//! tinydroid_core::vm::Host implementation for iOS (and Linux verification).
use crate::net::DarwinNet;
use crate::IapkCallbacks;
use std::ffi::CString;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Instant, SystemTime, UNIX_EPOCH};
use tinydroid_core::gfx::geom::IRect;
use tinydroid_core::vm::Host;

pub struct IosHost {
    callbacks: IapkCallbacks,
    t0: Instant,
    data_dir: PathBuf,
    width: i32,
    height: i32,
    framebuffer: Vec<u8>,
    dirty: Option<IRect>,
    net: DarwinNet,
    audio_enabled: Arc<AtomicBool>,
}

impl IosHost {
    pub fn new(
        callbacks: IapkCallbacks,
        data_dir: String,
        width: i32,
        height: i32,
        net_enabled: Arc<AtomicBool>,
        audio_enabled: Arc<AtomicBool>,
    ) -> Self {
        let len = (width.max(1) as usize) * (height.max(1) as usize) * 4;
        Self {
            callbacks,
            t0: Instant::now(),
            data_dir: PathBuf::from(data_dir),
            width,
            height,
            framebuffer: vec![0u8; len],
            dirty: None,
            net: DarwinNet::new(net_enabled),
            audio_enabled,
        }
    }

    fn ensure_fb(&mut self, w: i32, h: i32) {
        if w != self.width || h != self.height {
            self.width = w.max(1);
            self.height = h.max(1);
            self.framebuffer
                .resize((self.width as usize) * (self.height as usize) * 4, 0);
            self.dirty = None;
        }
    }
}

fn fill_random(buf: &mut [u8]) {
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        // arc4random_buf is always available on Darwin/iOS and never blocks or fails.
        extern "C" {
            fn arc4random_buf(buf: *mut libc::c_void, nbytes: libc::size_t);
        }
        unsafe {
            arc4random_buf(buf.as_mut_ptr() as *mut libc::c_void, buf.len());
        }
    }
    #[cfg(not(any(target_os = "macos", target_os = "ios")))]
    {
        use std::io::Read;
        if let Ok(mut f) = std::fs::File::open("/dev/urandom") {
            let _ = f.read_exact(buf);
        } else {
            let mut x = 0x9e37_79b9_7f4a_7c15u64;
            for b in buf.iter_mut() {
                x = x.wrapping_mul(6364136223846793005).wrapping_add(1);
                *b = (x >> 33) as u8;
            }
        }
    }
}

pub fn process_rss_kb() -> u64 {
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        #[repr(C)]
        struct MachTaskBasicInfo {
            virtual_size: u64,
            resident_size: u64,
            resident_size_max: u64,
            user_time: [u32; 2],
            system_time: [u32; 2],
            policy: i32,
            suspend_count: i32,
        }
        extern "C" {
            static mach_task_self_: u32;
            fn task_info(
                target_task: u32,
                flavor: i32,
                task_info_out: *mut libc::c_void,
                task_info_out_cnt: *mut u32,
            ) -> i32;
        }
        const MACH_TASK_BASIC_INFO: i32 = 20;
        let mut info: MachTaskBasicInfo = unsafe { std::mem::zeroed() };
        let mut count = (std::mem::size_of::<MachTaskBasicInfo>() / 4) as u32;
        let kr = unsafe {
            task_info(
                mach_task_self_,
                MACH_TASK_BASIC_INFO,
                &mut info as *mut _ as *mut libc::c_void,
                &mut count,
            )
        };
        if kr == 0 {
            return info.resident_size >> 10;
        }
        0
    }
    #[cfg(target_os = "linux")]
    {
        if let Ok(s) = std::fs::read_to_string("/proc/self/statm") {
            if let Some(rss_pages) = s.split_whitespace().nth(1).and_then(|v| v.parse::<u64>().ok()) {
                return rss_pages * (crate::fs::page_size() as u64 >> 10);
            }
        }
        0
    }
    #[cfg(not(any(target_os = "macos", target_os = "ios", target_os = "linux")))]
    {
        0
    }
}


/// Guest GLES on the host GPU driver (Swift EAGLContext / OpenGL ES 3;
/// the same seam ANGLE-on-Metal would plug into).
struct GlDriver {
    callbacks: IapkCallbacks,
}

impl tinydroid_core::gl::host::Driver for GlDriver {
    fn create(&mut self, share: u64) -> u64 {
        match self.callbacks.on_gl {
            Some(cb) => unsafe { cb(self.callbacks.ctx, 0, share) },
            None => 0,
        }
    }
    fn destroy(&mut self, c: u64) {
        if let Some(cb) = self.callbacks.on_gl {
            unsafe { cb(self.callbacks.ctx, 1, c) };
        }
    }
    fn current(&mut self, c: u64) -> bool {
        match self.callbacks.on_gl {
            Some(cb) => (unsafe { cb(self.callbacks.ctx, 2, c) }) != 0,
            None => false,
        }
    }
    fn address(&mut self, n: &std::ffi::CStr) -> usize {
        match self.callbacks.on_gl_address {
            Some(cb) => unsafe { cb(self.callbacks.ctx, n.as_ptr()) },
            None => 0,
        }
    }
    fn es(&self) -> bool {
        true
    }
}

impl Host for IosHost {
    fn now(&self) -> u64 {
        self.t0.elapsed().as_nanos() as u64 + 1_000_000_000
    }

    fn wall_ms(&self) -> i64 {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.as_millis() as i64)
    }

    fn log(&mut self, prio: i32, tag: &str, msg: &str) {
        if let Some(cb) = self.callbacks.on_log {
            let c_tag = CString::new(tag.replace('\0', " ")).unwrap_or_default();
            let c_msg = CString::new(msg.replace('\0', " ")).unwrap_or_default();
            unsafe {
                cb(self.callbacks.ctx, prio, c_tag.as_ptr(), c_msg.as_ptr());
            }
        }
    }

    fn random(&mut self, b: &mut [u8]) {
        fill_random(b);
    }

    fn resident(&self) -> (u64, u64) {
        let rss = process_rss_kb();
        (rss, 0)
    }

    fn rss_kb(&self) -> (u64, u64) {
        let rss = process_rss_kb();
        (rss, rss)
    }

    fn shown(&self) -> (u64, u64) {
        let rss = process_rss_kb();
        (rss, 0)
    }

    fn turned(&mut self, w: i32, h: i32) {
        self.ensure_fb(w, h);
        if let Some(cb) = self.callbacks.on_resize {
            unsafe {
                cb(self.callbacks.ctx, self.width, self.height);
            }
        }
    }

    fn show(&mut self, all: &IRect, part: &IRect, px: &[u8], stride: usize, more: bool) {
        let fb_w = self.width;
        let fb_h = self.height;
        let dst_stride = (fb_w as usize) * 4;
        let x0 = part.l.clamp(0, fb_w) as usize;
        let x1 = part.r.clamp(0, fb_w) as usize;
        let y0 = part.t.clamp(0, fb_h) as usize;
        let y1 = part.b.clamp(0, fb_h) as usize;
        let copy_bytes = x1.saturating_sub(x0) * 4;

        if copy_bytes > 0 && y1 > y0 {
            for (row_idx, y) in (y0..y1).enumerate() {
                let src_off = row_idx * stride;
                let dst_off = y * dst_stride + x0 * 4;
                if src_off + copy_bytes <= px.len() && dst_off + copy_bytes <= self.framebuffer.len() {
                    self.framebuffer[dst_off..dst_off + copy_bytes]
                        .copy_from_slice(&px[src_off..src_off + copy_bytes]);
                }
            }
        }

        self.dirty = Some(match self.dirty {
            Some(prev) => prev.union(part),
            None => *part,
        });

        let flush = part.b >= all.b && !more;
        if flush {
            if let (Some(cb), Some(d)) = (self.callbacks.on_frame, self.dirty.take()) {
                let dx = d.l.clamp(0, fb_w);
                let dy = d.t.clamp(0, fb_h);
                let dw = d.r.clamp(0, fb_w).saturating_sub(dx);
                let dh = d.b.clamp(0, fb_h).saturating_sub(dy);
                unsafe {
                    cb(
                        self.callbacks.ctx,
                        self.framebuffer.as_ptr(),
                        fb_w,
                        fb_h,
                        dx,
                        dy,
                        dw,
                        dh,
                    );
                }
            }
        }
    }

    fn listening(&self) -> bool {
        self.callbacks.on_audio.is_some() && self.audio_enabled.load(Ordering::Relaxed)
    }

    fn audio(&mut self, pcm: &[i16]) {
        if !self.audio_enabled.load(Ordering::Relaxed) || pcm.is_empty() {
            return;
        }
        if let Some(cb) = self.callbacks.on_audio {
            unsafe {
                cb(self.callbacks.ctx, pcm.as_ptr(), pcm.len());
            }
        }
    }

    fn vault(&mut self, name: &str, put: Option<&[u8]>) -> Option<Vec<u8>> {
        let dir = self.data_dir.join(".vault");
        let safe: String = name
            .chars()
            .map(|c| if c.is_ascii_alphanumeric() || c == '_' || c == '-' { c } else { '_' })
            .collect();
        let file = dir.join(safe);
        if let Some(bytes) = put {
            let _ = std::fs::create_dir_all(&dir);
            let _ = std::fs::write(&file, bytes);
            return Some(bytes.to_vec());
        }
        std::fs::read(&file).ok()
    }

    fn resolve(&mut self, h: &str) -> Result<Vec<Vec<u8>>, i32> {
        self.net.resolve(h)
    }

    fn servers(&mut self) -> String {
        self.net.servers()
    }

    fn net_socket(&mut self, _family: i32, ty: i32) -> Result<i32, i32> {
        self.net.socket(ty)
    }

    fn net_connect(&mut self, h: i32, ip: &[u8], port: u16) -> Result<(), i32> {
        self.net.connect(h, ip, port)
    }

    fn net_send(&mut self, h: i32, b: &[u8], to: Option<(&[u8], u16)>) -> Result<usize, i32> {
        self.net.send(h, b, to)
    }

    fn net_recv(&mut self, h: i32, b: &mut [u8], peek: bool) -> Result<(usize, Option<(Vec<u8>, u16)>), i32> {
        self.net.recv(h, b, peek)
    }

    fn net_avail(&mut self, h: i32) -> usize {
        self.net.avail(h)
    }

    fn net_udp(&mut self, h: i32) -> bool {
        self.net.udp(h)
    }

    fn net_bind(&mut self, h: i32, ip: &[u8], port: u16) -> Result<(), i32> {
        self.net.bind(h, ip, port)
    }

    fn net_share(&mut self, h: i32) {
        self.net.share(h)
    }

    fn net_name(&mut self, h: i32, peer: bool) -> Option<(Vec<u8>, u16)> {
        self.net.name(h, peer)
    }

    fn net_shut(&mut self, h: i32, how: i32) {
        self.net.shut(h, how)
    }

    fn net_poll(&mut self, h: i32) -> u16 {
        self.net.poll(h)
    }

    fn net_error(&mut self, h: i32) -> i32 {
        self.net.error(h)
    }

    fn net_close(&mut self, h: i32) {
        self.net.close(h)
    }

    fn net_quiet(&mut self) -> u64 {
        self.net.quiet()
    }

    fn gl(&mut self) -> Result<Box<dyn tinydroid_core::gl::host::Driver>, String> {
        if self.callbacks.on_gl.is_none() {
            return Err("no GPU driver callback".into());
        }
        Ok(Box::new(GlDriver { callbacks: self.callbacks }))
    }

    fn web(&mut self, cmd: &str) -> bool {
        let Some(cb) = self.callbacks.on_web else { return false };
        let c = CString::new(cmd.replace('\0', " ")).unwrap_or_default();
        unsafe { cb(self.callbacks.ctx, c.as_ptr()) }
    }

    fn web_said(&mut self) -> Option<(u32, String)> {
        crate::web_said_queue().lock().ok()?.pop_front()
    }

    fn net_count(&mut self) -> [u64; 4] {
        self.net.count
    }
}
