//! Sandboxed POSIX filesystem backend for Darwin/iOS (and Linux).
//! Handles 16 KiB host pages on iOS and translates Linux errno/open/mmap constants.
use std::collections::{BTreeMap, HashMap};
use std::ffi::CString;
use std::os::unix::fs::{DirBuilderExt, MetadataExt, PermissionsExt};
use std::path::Path;
use tinydroid_core::vfs::*;

#[allow(dead_code)]
#[derive(Clone, Copy)]
struct Mapping {
    end: usize,
    anon: bool,
    prot: i32,
}

pub fn page_size() -> usize {
    static PS: std::sync::OnceLock<usize> = std::sync::OnceLock::new();
    *PS.get_or_init(|| {
        let s = unsafe { libc::sysconf(libc::_SC_PAGESIZE) };
        if s > 0 { s as usize } else { 4096 }
    })
}

fn align_up(n: usize, align: usize) -> usize {
    if n == 0 {
        return 0;
    }
    (n + align - 1) & !(align - 1)
}

fn align_down(n: usize, align: usize) -> usize {
    n & !(align - 1)
}

/// Convert host OS errno (Darwin or Linux) to Linux errno expected by tinydroid-core.
pub fn errno_to_linux(err: i32) -> i32 {
    #[cfg(target_os = "linux")]
    {
        err
    }
    #[cfg(not(target_os = "linux"))]
    {
        match err {
            libc::EPERM => 1,
            libc::ENOENT => 2,
            libc::ESRCH => 3,
            libc::EINTR => 4,
            libc::EIO => 5,
            libc::ENXIO => 6,
            libc::E2BIG => 7,
            libc::ENOEXEC => 8,
            libc::EBADF => 9,
            libc::ECHILD => 10,
            libc::EAGAIN => 11,
            libc::ENOMEM => 12,
            libc::EACCES => 13,
            libc::EFAULT => 14,
            libc::EBUSY => 16,
            libc::EEXIST => 17,
            libc::EXDEV => 18,
            libc::ENODEV => 19,
            libc::ENOTDIR => 20,
            libc::EISDIR => 21,
            libc::EINVAL => 22,
            libc::ENFILE => 23,
            libc::EMFILE => 24,
            libc::ENOTTY => 25,
            libc::EFBIG => 27,
            libc::ENOSPC => 28,
            libc::ESPIPE => 29,
            libc::EROFS => 30,
            libc::EMLINK => 31,
            libc::EPIPE => 32,
            libc::EDOM => 33,
            libc::ERANGE => 34,
            libc::EDEADLK => 35,
            libc::ENAMETOOLONG => 36,
            libc::ENOLCK => 37,
            libc::ENOSYS => 38,
            libc::ENOTEMPTY => 39,
            libc::ELOOP => 40,
            libc::EOPNOTSUPP => 95,
            libc::EADDRINUSE => 98,
            libc::EADDRNOTAVAIL => 99,
            libc::ENETDOWN => 100,
            libc::ENETUNREACH => 101,
            libc::ECONNABORTED => 103,
            libc::ECONNRESET => 104,
            libc::ENOBUFS => 105,
            libc::EISCONN => 106,
            libc::ENOTCONN => 107,
            libc::ETIMEDOUT => 110,
            libc::ECONNREFUSED => 111,
            libc::EHOSTUNREACH => 113,
            libc::EALREADY => 114,
            libc::EINPROGRESS => 115,
            other => other,
        }
    }
}

fn io_err(e: std::io::Error) -> i32 {
    errno_to_linux(e.raw_os_error().unwrap_or(libc::EIO))
}

fn last_errno() -> i32 {
    io_err(std::io::Error::last_os_error())
}

fn linux_open_flags_to_host(flags: i32) -> i32 {
    let mut out = match flags & 3 {
        0 => libc::O_RDONLY,
        1 => libc::O_WRONLY,
        _ => libc::O_RDWR,
    };
    if flags & O_CREAT != 0 {
        out |= libc::O_CREAT;
    }
    if flags & O_EXCL != 0 {
        out |= libc::O_EXCL;
    }
    if flags & O_TRUNC != 0 {
        out |= libc::O_TRUNC;
    }
    if flags & O_APPEND != 0 {
        out |= libc::O_APPEND;
    }
    out | libc::O_CLOEXEC
}

fn linux_prot_to_host(_prot: i32) -> i32 {
    // Guest memory is ALWAYS host RW, whatever protection the guest asked for.
    // Guest ARM64 code is interpreted (never executed, so no PROT_EXEC / W^X
    // issue), and on arm64 the core has no fault guard (trap::catch is a
    // no-op off x86_64): enforcing guest RO/NONE pages host-side means the
    // interpreter's next write to a RELRO/code page — or to a neighbouring
    // guest page sharing the same 16 KiB iOS host page — is a real SIGBUS
    // that kills the app (vbook.apk, 30/12: KERN_PROTECTION_FAILURE in
    // a64::proc::go during native linker start). Guest protection stays
    // recorded in the map metadata only.
    libc::PROT_READ | libc::PROT_WRITE
}

struct OpenFile {
    fd: i32,
}

pub struct IosFs {
    sys: String,
    data: String,
    extra: HashMap<String, String>,
    fds: Vec<Option<OpenFile>>,
    maps: BTreeMap<usize, Mapping>,
}

impl IosFs {
    pub fn new(sys: &str, data: &str) -> Self {
        let sys = sys.trim_end_matches('/').to_string();
        let data = data.trim_end_matches('/').to_string();
        for d in [
            "data/data",
            "data/app",
            "data/local/tmp",
            "data/misc",
            "data/user/0",
            "data/user_de/0",
            "data/system",
            "data/cache",
            "sdcard",
            "storage/emulated/0/Android/obb",
            "storage/emulated/0/Android/data",
            "storage/emulated/0/Download",
            "storage/emulated/0/Pictures",
            "storage/emulated/0/DCIM",
            "storage/emulated/0/Movies",
            "storage/emulated/0/Music",
            "storage/emulated/0/Documents",
            "mnt",
        ] {
            let _ = std::fs::create_dir_all(format!("{data}/{d}"));
        }
        Self {
            sys,
            data,
            extra: HashMap::new(),
            fds: Vec::new(),
            maps: BTreeMap::new(),
        }
    }

    #[allow(dead_code)]
    pub fn bind(&mut self, guest: &str, host: &str) {
        self.extra.insert(norm(guest), host.to_string());
    }

    fn fd(&self, h: u32) -> Result<i32, i32> {
        self.fds
            .get(h as usize)
            .and_then(|f| f.as_ref())
            .map(|f| f.fd)
            .ok_or(EBADF)
    }

    fn real(&self, p: &str) -> (String, bool) {
        let p = norm(p);
        if let Some(h) = self.bound(&p) {
            return (h, false);
        }
        if p == "/system"
            || p.starts_with("/system/")
            || p == "/apex"
            || p.starts_with("/apex/")
            || p == "/vendor"
            || p.starts_with("/vendor/")
            || p == "/product"
            || p.starts_with("/product/")
        {
            let mut cur = p;
            for _ in 0..4 {
                match std::fs::read_link(format!("{}{}", self.sys, cur)) {
                    Ok(t) if t.is_absolute() => cur = t.to_string_lossy().into_owned(),
                    Ok(t) => {
                        let d = cur.rsplit_once('/').map_or("", |x| x.0).to_string();
                        cur = norm(&format!("{d}/{}", t.to_string_lossy()));
                    }
                    Err(_) => break,
                }
            }
            return (format!("{}{}", self.sys, cur), false);
        }
        let p = if let Some(r) = p.strip_prefix("/sdcard") {
            format!("/storage/emulated/0{r}")
        } else {
            p
        };
        (format!("{}{}", self.data, p), true)
    }

    fn bound(&self, p: &str) -> Option<String> {
        if self.extra.is_empty() {
            return None;
        }
        let q = p
            .strip_prefix("/sdcard")
            .map(|r| format!("/storage/emulated/0{r}"));
        let p = q.as_deref().unwrap_or(p);
        self.extra.get(p).cloned().or_else(|| {
            self.extra.iter().find_map(|(k, h)| {
                p.strip_prefix(k.as_str())
                    .filter(|r| r.starts_with('/'))
                    .map(|r| format!("{h}{r}"))
            })
        })
    }

    fn mode_mask(p: &str) -> u32 {
        if p.starts_with("/data/user") {
            0o700
        } else {
            0o777
        }
    }

    fn to_stat(m: &std::fs::Metadata) -> Stat {
        Stat {
            mode: m.permissions().mode(),
            size: m.len(),
            mtime: m.mtime() * 1000 + m.mtime_nsec() / 1_000_000,
            ino: m.ino(),
            nlink: m.nlink() as u32,
        }
    }

    fn carve_maps(&mut self, a: usize, e: usize) -> Vec<(usize, Mapping)> {
        let mut out = Vec::new();
        let ks: Vec<usize> = self
            .maps
            .range(..a)
            .next_back()
            .map(|x| *x.0)
            .into_iter()
            .chain(self.maps.range(a..e).map(|x| *x.0))
            .collect();
        for k in ks {
            let m = self.maps[&k];
            if m.end <= a {
                continue;
            }
            self.maps.remove(&k);
            if k < a {
                self.maps.insert(k, Mapping { end: a, ..m });
            }
            if m.end > e {
                self.maps.insert(e, m);
            }
            out.push((k.max(a), Mapping { end: m.end.min(e), ..m }));
        }
        out
    }

    fn record_map(&mut self, a: usize, n: usize, m: Option<Mapping>) {
        let ps = page_size();
        let e = a + align_up(n, ps);
        self.carve_maps(a, e);
        if let Some(m) = m {
            self.maps.insert(a, Mapping { end: e, ..m });
        }
    }

    fn owns_range(&self, a: usize, e: usize) -> bool {
        let mut at = a;
        for (k, m) in self
            .maps
            .range(..=a)
            .next_back()
            .into_iter()
            .chain(self.maps.range(a + 1..e.max(a + 1)))
        {
            if *k > at || m.end <= at {
                break;
            }
            at = m.end;
            if at >= e {
                break;
            }
        }
        at >= e
    }
}

impl Drop for IosFs {
    fn drop(&mut self) {
        for f in self.fds.drain(..).flatten() {
            unsafe {
                libc::close(f.fd);
            }
        }
        let entries: Vec<(usize, Mapping)> = self.maps.iter().map(|(&k, &v)| (k, v)).collect();
        self.maps.clear();
        for (start, m) in entries {
            let len = m.end.saturating_sub(start);
            if len > 0 {
                unsafe {
                    libc::munmap(start as *mut libc::c_void, len);
                }
            }
        }
    }
}

impl Fs for IosFs {
    fn open(&mut self, path: &str, flags: i32, mode: u32) -> Result<u32, i32> {
        let (p, writable) = self.real(path);
        if !writable && (flags & 3) != 0 {
            return Err(EROFS);
        }
        let existing = std::fs::metadata(&p);
        if existing.as_ref().is_ok_and(|m| m.is_dir()) {
            return Err(EISDIR);
        }
        if (flags & 3) != 0 && existing.as_ref().is_ok_and(|m| m.permissions().readonly()) {
            return Err(EACCES);
        }
        let cpath = CString::new(p).map_err(|_| EINVAL)?;
        let hflags = linux_open_flags_to_host(flags);
        let hmode = ((mode | 0o600) & Self::mode_mask(path)) as libc::c_uint;
        let fd = unsafe { libc::open(cpath.as_ptr(), hflags, hmode) };
        if fd < 0 {
            return Err(last_errno());
        }
        let idx = self
            .fds
            .iter()
            .position(|x| x.is_none())
            .unwrap_or_else(|| {
                self.fds.push(None);
                self.fds.len() - 1
            });
        self.fds[idx] = Some(OpenFile { fd });
        Ok(idx as u32)
    }

    fn close(&mut self, h: u32) {
        if let Some(Some(f)) = self.fds.get_mut(h as usize) {
            unsafe {
                libc::close(f.fd);
            }
            self.fds[h as usize] = None;
        }
    }

    fn read(&mut self, h: u32, off: u64, b: &mut [u8]) -> Result<usize, i32> {
        let fd = self.fd(h)?;
        let n = unsafe { libc::pread(fd, b.as_mut_ptr() as *mut libc::c_void, b.len(), off as libc::off_t) };
        if n < 0 {
            Err(last_errno())
        } else {
            Ok(n as usize)
        }
    }

    fn write(&mut self, h: u32, off: u64, b: &[u8]) -> Result<usize, i32> {
        let fd = self.fd(h)?;
        let n = unsafe { libc::pwrite(fd, b.as_ptr() as *const libc::c_void, b.len(), off as libc::off_t) };
        if n < 0 {
            Err(last_errno())
        } else {
            Ok(n as usize)
        }
    }

    fn fstat(&mut self, h: u32) -> Result<Stat, i32> {
        let fd = self.fd(h)?;
        let mut s: libc::stat = unsafe { std::mem::zeroed() };
        if unsafe { libc::fstat(fd, &mut s) } < 0 {
            return Err(last_errno());
        }
        Ok(Stat {
            mode: s.st_mode as u32,
            size: s.st_size as u64,
            mtime: (s.st_mtime as i64) * 1000 + (s.st_mtime_nsec as i64) / 1_000_000,
            ino: s.st_ino as u64,
            nlink: s.st_nlink as u32,
        })
    }

    fn stat(&mut self, path: &str, follow: bool) -> Result<Stat, i32> {
        let p = self.real(path).0;
        let meta = if follow {
            std::fs::metadata(&p)
        } else {
            std::fs::symlink_metadata(&p)
        };
        meta.map(|m| Self::to_stat(&m)).map_err(io_err)
    }

    fn truncate(&mut self, h: u32, len: u64) -> Result<(), i32> {
        let fd = self.fd(h)?;
        if unsafe { libc::ftruncate(fd, len as libc::off_t) } < 0 {
            Err(last_errno())
        } else {
            Ok(())
        }
    }

    fn list(&mut self, path: &str) -> Result<Vec<String>, i32> {
        let real = self.real(path).0;
        let rd = std::fs::read_dir(&real).map_err(io_err)?;
        let mut v = Vec::new();
        for entry in rd.flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            if name != "." && name != ".." {
                v.push(name);
            }
        }
        let pre = format!("{}/", norm(path));
        v.extend(
            self.extra
                .keys()
                .filter_map(|k| k.strip_prefix(&pre))
                .filter(|k| !k.contains('/'))
                .map(|k| k.to_string()),
        );
        v.sort();
        v.dedup();
        Ok(v)
    }

    fn mkdir(&mut self, path: &str) -> Result<(), i32> {
        let (p, writable) = self.real(path);
        if !writable {
            return Err(EROFS);
        }
        std::fs::DirBuilder::new()
            .mode(Self::mode_mask(path))
            .create(&p)
            .map_err(io_err)
    }

    fn remove(&mut self, path: &str, dir: Option<bool>) -> Result<(), i32> {
        let (p, writable) = self.real(path);
        if !writable {
            return Err(EROFS);
        }
        let m = std::fs::symlink_metadata(&p).map_err(io_err)?;
        if m.is_dir() {
            if dir == Some(false) {
                return Err(EISDIR);
            }
            std::fs::remove_dir(&p).map_err(io_err)
        } else {
            if dir == Some(true) {
                return Err(ENOTDIR);
            }
            std::fs::remove_file(&p).map_err(io_err)
        }
    }

    fn rename(&mut self, a: &str, b: &str) -> Result<(), i32> {
        let (ra, wa) = self.real(a);
        let (rb, wb) = self.real(b);
        if !wa || !wb {
            return Err(EROFS);
        }
        std::fs::rename(&ra, &rb).map_err(io_err)
    }

    fn set_mtime(&mut self, p: &str, ms: i64) -> Result<(), i32> {
        let f = std::fs::File::open(self.real(p).0).map_err(io_err)?;
        let t = std::time::UNIX_EPOCH + std::time::Duration::from_millis(ms.max(0) as u64);
        f.set_modified(t).map_err(io_err)
    }

    fn set_mode(&mut self, p: &str, mode: u32) -> Result<(), i32> {
        let (real, writable) = self.real(p);
        if !writable {
            return Err(EROFS);
        }
        let m = std::fs::metadata(&real).map_err(io_err)?;
        let new_mode = (mode & 0o755) | if m.is_dir() { 0o700 } else { 0 };
        if (m.mode() & 0o777) == new_mode {
            Ok(())
        } else {
            std::fs::set_permissions(&real, std::fs::Permissions::from_mode(new_mode))
                .map_err(io_err)
        }
    }

    fn readlink(&mut self, p: &str) -> Result<String, i32> {
        let real = self.real(p).0;
        std::fs::read_link(&real)
            .map(|x| x.to_string_lossy().into_owned())
            .map_err(io_err)
    }

    fn symlink(&mut self, to: &str, p: &str) -> Result<(), i32> {
        let (real, writable) = self.real(p);
        if !writable {
            return Err(EROFS);
        }
        std::os::unix::fs::symlink(to, &real).map_err(io_err)
    }

    fn fsync(&mut self, h: u32) {
        if let Ok(fd) = self.fd(h) {
            unsafe {
                libc::fsync(fd);
            }
        }
    }

    fn map(&mut self, h: u32, off: u64, len: usize, write: bool, shared: bool) -> Result<*mut u8, i32> {
        let fd = self.fd(h)?;
        let ps = page_size() as u64;
        let pg = off & (ps - 1);
        let prot = libc::PROT_READ | if write { libc::PROT_WRITE } else { 0 };
        let flags = if shared && write {
            libc::MAP_SHARED
        } else {
            libc::MAP_PRIVATE
        };
        let total = len + pg as usize;
        let p = unsafe {
            libc::mmap(
                std::ptr::null_mut(),
                total.max(1),
                prot,
                flags,
                fd,
                (off - pg) as libc::off_t,
            )
        };
        if p == libc::MAP_FAILED {
            return Err(last_errno());
        }
        if !write {
            unsafe {
                libc::madvise(p, total, libc::MADV_RANDOM);
            }
        }
        unsafe { Ok((p as *mut u8).add(pg as usize)) }
    }

    fn unmap(&mut self, p: *mut u8, len: usize) {
        let ps = page_size();
        let a = align_down(p as usize, ps);
        let total = len + (p as usize - a);
        unsafe {
            libc::munmap(a as *mut libc::c_void, total.max(1));
        }
    }

    fn mmap(
        &mut self,
        a: u64,
        n: usize,
        prot: i32,
        flags: i32,
        h: Option<u32>,
        off: u64,
    ) -> Result<u64, i32> {
        let ps = page_size();
        let hprot = linux_prot_to_host(prot);
        let is_shared = (flags & 3) == 1;
        let is_fixed = (flags & 0x10_0010) != 0;
        let fd = match h {
            Some(h) => self.fd(h)?,
            None => -1,
        };

        // MAP_FIXED at a guest address that is only 4 KiB-aligned: the host
        // cannot map there (16 KiB pages), and mapping elsewhere returns an
        // address the guest linker does not use — it relocates against the
        // requested address, which stays zero-filled (SIGILL, pc in a zero
        // page, native linker start). The reservation already owns RW host
        // pages covering the range, so populate it in place instead.
        if is_fixed && a != 0 && !is_shared {
            let start = align_down(a as usize, ps);
            let end = align_up(a as usize + n.max(1), ps);
            if self.owns_range(start, end) {
                let dst = a as *mut u8;
                unsafe { std::ptr::write_bytes(dst, 0, n) };
                if fd >= 0 {
                    let mut done = 0usize;
                    while done < n {
                        let r = unsafe {
                            libc::pread(fd, dst.add(done) as *mut libc::c_void, n - done, (off + done as u64) as libc::off_t)
                        };
                        if r <= 0 { break; }
                        done += r as usize;
                    }
                }
                return Ok(a);
            }
        }

        // On 16 KiB iOS pages, legacy 4 KiB-aligned Android ELF segments may pass an unaligned file offset.
        // Fall back to private anonymous memory populated via pread() so 4 KiB APKs work cleanly.
        let unaligned_file = h.is_some() && (off & ((ps - 1) as u64)) != 0;
        if unaligned_file && !is_shared {
            let map_len = align_up(n.max(1), ps);
            let mut hflags = libc::MAP_PRIVATE | libc::MAP_ANON;
            let addr_hint = if is_fixed && (a as usize & (ps - 1)) == 0 {
                hflags |= libc::MAP_FIXED;
                a as *mut libc::c_void
            } else {
                std::ptr::null_mut()
            };
            let p = unsafe {
                libc::mmap(
                    addr_hint,
                    map_len,
                    libc::PROT_READ | libc::PROT_WRITE,
                    hflags,
                    -1,
                    0,
                )
            };
            if p == libc::MAP_FAILED {
                return Err(last_errno());
            }
            let buf = unsafe { std::slice::from_raw_parts_mut(p as *mut u8, n) };
            let mut done = 0usize;
            while done < n {
                let r = unsafe {
                    libc::pread(
                        fd,
                        buf.as_mut_ptr().add(done) as *mut libc::c_void,
                        n - done,
                        (off + done as u64) as libc::off_t,
                    )
                };
                if r <= 0 {
                    break;
                }
                done += r as usize;
            }
            if hprot != (libc::PROT_READ | libc::PROT_WRITE) {
                unsafe {
                    libc::mprotect(p, map_len, hprot);
                }
            }
            self.record_map(
                p as usize,
                map_len,
                Some(Mapping {
                    end: 0,
                    anon: true,
                    prot: hprot,
                }),
            );
            return Ok(p as u64);
        }

        let mut hflags = if is_shared {
            libc::MAP_SHARED
        } else {
            libc::MAP_PRIVATE
        };
        if h.is_none() {
            hflags |= libc::MAP_ANON;
        }
        let hint = if is_fixed && (a as usize & (ps - 1)) == 0 {
            hflags |= libc::MAP_FIXED;
            a as *mut libc::c_void
        } else if a != 0 && (a as usize & (ps - 1)) == 0 {
            a as *mut libc::c_void
        } else {
            std::ptr::null_mut()
        };

        let map_len = align_up(n.max(1), ps);
        let mut p = unsafe { libc::mmap(hint, map_len, hprot, hflags, fd, off as libc::off_t) };
        if p == libc::MAP_FAILED && fd >= 0 {
            // MAP_SHARED|PROT_WRITE on a read-only fd is EACCES; guest memory
            // must stay writable (see linux_prot_to_host), so fall back to a
            // private copy-on-write mapping of the same file range.
            let private = (hflags & !libc::MAP_SHARED) | libc::MAP_PRIVATE;
            p = unsafe { libc::mmap(hint, map_len, hprot, private, fd, off as libc::off_t) };
        }
        if p == libc::MAP_FAILED {
            return Err(last_errno());
        }
        self.record_map(
            p as usize,
            map_len,
            Some(Mapping {
                end: 0,
                anon: h.is_none(),
                prot: hprot,
            }),
        );
        Ok(p as u64)
    }

    fn munmap(&mut self, a: u64, n: usize) {
        let ps = page_size();
        // Only host pages fully inside the guest range may go: rounding out
        // to 16 KiB would unmap neighbouring guest pages sharing the page.
        let start = align_up(a as usize, ps);
        let end = align_down(a as usize + n, ps);
        if end <= start {
            return;
        }
        let removed = self.carve_maps(start, end);
        for (k, m) in removed {
            let len = m.end.saturating_sub(k);
            if len > 0 {
                unsafe {
                    libc::munmap(k as *mut libc::c_void, len);
                }
            }
        }
    }

    fn mprotect(&mut self, a: u64, n: usize, prot: i32) {
        let ps = page_size();
        let start = align_down(a as usize, ps);
        let end = align_up(a as usize + n, ps);
        if !self.owns_range(start, end) {
            return;
        }
        // Record the guest protection, but never apply it host-side (see
        // linux_prot_to_host): rounding to 16 KiB host pages would also
        // strip write access from adjacent guest pages that need it.
        let pieces = self.carve_maps(start, end);
        for (k, m) in pieces {
            self.maps.insert(k, Mapping { prot, ..m });
        }
    }

    fn madvise(&mut self, a: u64, n: usize, k: i32) {
        let ps = page_size();
        let start = align_down(a as usize, ps);
        let end = align_up(a as usize + n, ps);
        if !self.owns_range(start, end) {
            return;
        }
        let advice = match k {
            0 => libc::MADV_NORMAL,
            1 => libc::MADV_RANDOM,
            2 => libc::MADV_SEQUENTIAL,
            3 => libc::MADV_WILLNEED,
            // DONTNEED (4/8) is deliberately not forwarded: discarding host
            // pages under the interpreter loses guest state; RSS is bounded
            // by the RAM budget instead.
            4 | 8 => return,
            _ => return,
        };
        unsafe {
            libc::madvise(start as *mut libc::c_void, end - start, advice);
        }
    }

    fn msync(&mut self, a: u64, n: usize) {
        let ps = page_size();
        let start = align_down(a as usize, ps);
        let end = align_up(a as usize + n, ps);
        if self.owns_range(start, end) {
            unsafe {
                libc::msync(start as *mut libc::c_void, end - start, libc::MS_ASYNC);
            }
        }
    }

    fn space(&self) -> (u64, u64) {
        let mut s: libc::statvfs = unsafe { std::mem::zeroed() };
        let Ok(cpath) = CString::new(self.data.as_str()) else {
            return (6 << 30, 16 << 30);
        };
        if unsafe { libc::statvfs(cpath.as_ptr(), &mut s) } != 0 {
            return (6 << 30, 16 << 30);
        }
        let avail = (s.f_bavail as u64).saturating_mul(s.f_frsize as u64).min(64 << 30);
        let total = (s.f_blocks as u64).saturating_mul(s.f_frsize as u64).min(128 << 30);
        (avail, total)
    }
}

/// Read-only mmap of a host file into a leaked `'static` slice for boot DEX loading.
pub fn map_file_ro(path: &Path) -> Result<&'static [u8], String> {
    let cpath = CString::new(path.to_string_lossy().as_bytes())
        .map_err(|_| format!("Invalid path: {}", path.display()))?;
    let fd = unsafe { libc::open(cpath.as_ptr(), libc::O_RDONLY | libc::O_CLOEXEC) };
    if fd < 0 {
        return Err(format!(
            "Failed to open {}: {}",
            path.display(),
            std::io::Error::last_os_error()
        ));
    }
    let mut st: libc::stat = unsafe { std::mem::zeroed() };
    if unsafe { libc::fstat(fd, &mut st) } != 0 {
        let err = std::io::Error::last_os_error();
        unsafe { libc::close(fd) };
        return Err(format!("Failed to stat {}: {err}", path.display()));
    }
    let len = st.st_size as usize;
    if len == 0 {
        unsafe { libc::close(fd) };
        return Ok(&[]);
    }
    let p = unsafe {
        libc::mmap(
            std::ptr::null_mut(),
            len,
            libc::PROT_READ,
            libc::MAP_PRIVATE,
            fd,
            0,
        )
    };
    unsafe { libc::close(fd) };
    if p == libc::MAP_FAILED {
        return Err(format!(
            "Failed to mmap {}: {}",
            path.display(),
            std::io::Error::last_os_error()
        ));
    }
    unsafe {
        libc::madvise(p, len, libc::MADV_RANDOM);
        Ok(std::slice::from_raw_parts(p as *const u8, len))
    }
}
