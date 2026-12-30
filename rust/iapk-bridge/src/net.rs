//! Non-blocking BSD socket networking for iOS (Darwin) and Linux.
//! Translates OS errno values into Linux errnos expected by tinydroid-core.
use crate::fs::errno_to_linux;
use std::collections::{HashMap, VecDeque};
use std::net::ToSocketAddrs;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use tinydroid_core::vfs::{here, seen, v4, At, SELF, SIX, WLAN};

const LINUX_EAGAIN: i32 = 11;
const LINUX_ENETUNREACH: i32 = 101;
const LINUX_ENOTCONN: i32 = 107;
const LINUX_ECONNREFUSED: i32 = 111;
const LINUX_EINPROGRESS: i32 = 115;

type Addr = ([u8; 4], u16);

fn last_linux_err() -> i32 {
    errno_to_linux(std::io::Error::last_os_error().raw_os_error().unwrap_or(libc::EIO))
}

fn make_sockaddr(a: Addr) -> libc::sockaddr_in {
    let mut s: libc::sockaddr_in = unsafe { std::mem::zeroed() };
    s.sin_family = libc::AF_INET as _;
    s.sin_port = a.1.to_be();
    s.sin_addr.s_addr = u32::from_ne_bytes(a.0);
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        s.sin_len = std::mem::size_of::<libc::sockaddr_in>() as u8;
    }
    s
}

fn from_sockaddr(a: &libc::sockaddr_in) -> Addr {
    (a.sin_addr.s_addr.to_ne_bytes(), u16::from_be(a.sin_port))
}

fn open_socket(udp: bool) -> Result<i32, i32> {
    let kind = if udp { libc::SOCK_DGRAM } else { libc::SOCK_STREAM };
    let fd = unsafe { libc::socket(libc::AF_INET, kind, 0) };
    if fd < 0 {
        return Err(last_linux_err());
    }
    unsafe {
        let fl = libc::fcntl(fd, libc::F_GETFL);
        if fl >= 0 {
            libc::fcntl(fd, libc::F_SETFL, fl | libc::O_NONBLOCK);
        }
        libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC);
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        {
            let on = 1i32;
            libc::setsockopt(
                fd,
                libc::SOL_SOCKET,
                libc::SO_NOSIGPIPE,
                &on as *const _ as *const libc::c_void,
                4,
            );
        }
        if !udp {
            let on = 1i32;
            libc::setsockopt(
                fd,
                libc::IPPROTO_TCP,
                libc::TCP_NODELAY,
                &on as *const _ as *const libc::c_void,
                4,
            );
        } else {
            let on = 1i32;
            libc::setsockopt(
                fd,
                libc::SOL_SOCKET,
                libc::SO_BROADCAST,
                &on as *const _ as *const libc::c_void,
                4,
            );
        }
    }
    Ok(fd)
}

fn send_flags() -> i32 {
    #[cfg(target_os = "linux")]
    {
        libc::MSG_NOSIGNAL
    }
    #[cfg(not(target_os = "linux"))]
    {
        0
    }
}

#[derive(PartialEq, Clone, Copy, Debug)]
enum State {
    New,
    Connecting,
    Open,
    Dead(i32),
}

struct SockEntry {
    fd: i32,
    udp: bool,
    st: State,
    to: At,
    at: Option<At>,
    share: bool,
    mail: VecDeque<(At, Vec<u8>)>,
}

impl SockEntry {
    fn poll_connect(&mut self) {
        if self.st != State::Connecting {
            return;
        }
        let mut p = libc::pollfd {
            fd: self.fd,
            events: libc::POLLOUT,
            revents: 0,
        };
        if unsafe { libc::poll(&mut p, 1, 0) } <= 0 {
            return;
        }
        let mut err = 0i32;
        let mut len = std::mem::size_of::<i32>() as libc::socklen_t;
        unsafe {
            libc::getsockopt(
                self.fd,
                libc::SOL_SOCKET,
                libc::SO_ERROR,
                &mut err as *mut _ as *mut libc::c_void,
                &mut len,
            );
        }
        if err == 0 {
            self.st = State::Open;
        } else {
            self.st = State::Dead(errno_to_linux(err));
        }
    }
}

type DnsCache = Arc<Mutex<HashMap<String, Option<Vec<Vec<u8>>>>>>;

pub struct DarwinNet {
    enabled: Arc<AtomicBool>,
    sockets: Vec<Option<SockEntry>>,
    dns: DnsCache,
    last_activity: Option<std::time::Instant>,
    pub count: [u64; 4],
}

impl DarwinNet {
    pub fn new(enabled: Arc<AtomicBool>) -> Self {
        Self {
            enabled,
            sockets: Vec::new(),
            dns: Arc::new(Mutex::new(HashMap::new())),
            last_activity: None,
            count: [0; 4],
        }
    }

    fn is_on(&self) -> bool {
        self.enabled.load(Ordering::Relaxed)
    }

    fn mark_busy(&mut self) {
        self.last_activity = Some(std::time::Instant::now());
    }

    pub fn quiet(&self) -> u64 {
        self.last_activity
            .map_or(u64::MAX, |t| t.elapsed().as_nanos() as u64)
    }

    fn get(&mut self, h: i32) -> Result<&mut SockEntry, i32> {
        self.sockets
            .get_mut(h as usize)
            .and_then(|s| s.as_mut())
            .ok_or(9)
    }

    pub fn resolve(&mut self, host: &str) -> Result<Vec<Vec<u8>>, i32> {
        if host == "localhost" {
            return Ok(vec![SELF.into()]);
        }
        if !self.is_on() {
            return Err(2);
        }
        self.mark_busy();
        let mut cache = self.dns.lock().unwrap();
        match cache.get(host) {
            Some(Some(addrs)) => {
                let res = addrs.clone();
                cache.remove(host);
                if res.is_empty() {
                    Err(2)
                } else {
                    Ok(res)
                }
            }
            Some(None) => Err(LINUX_EAGAIN),
            None => {
                cache.insert(host.to_string(), None);
                drop(cache);
                let name = host.to_string();
                let dns_ref = self.dns.clone();
                std::thread::spawn(move || {
                    let addrs: Vec<Vec<u8>> = (name.as_str(), 0)
                        .to_socket_addrs()
                        .map_or_else(
                            |_| Vec::new(),
                            |iter| {
                                iter.filter_map(|sa| match sa.ip() {
                                    std::net::IpAddr::V4(v4) => Some(v4.octets().to_vec()),
                                    _ => None,
                                })
                                .collect()
                            },
                        );
                    dns_ref.lock().unwrap().insert(name, Some(addrs));
                });
                Err(LINUX_EAGAIN)
            }
        }
    }

    pub fn servers(&self) -> String {
        if self.is_on() {
            "1.1.1.1,8.8.8.8".to_string()
        } else {
            String::new()
        }
    }

    pub fn socket(&mut self, ty: i32) -> Result<i32, i32> {
        let udp = (ty & 15) == 2;
        let fd = open_socket(udp)?;
        let entry = SockEntry {
            fd,
            udp,
            st: State::New,
            to: ([0; 4], 0),
            at: None,
            share: false,
            mail: VecDeque::new(),
        };
        let idx = self
            .sockets
            .iter()
            .position(|x| x.is_none())
            .unwrap_or_else(|| {
                self.sockets.push(None);
                self.sockets.len() - 1
            });
        self.sockets[idx] = Some(entry);
        Ok(idx as i32)
    }

    pub fn connect(&mut self, h: i32, ip: &[u8], port: u16) -> Result<(), i32> {
        if ip.is_empty() {
            let s = self.get(h)?;
            if s.udp {
                s.st = State::New;
            }
            return Ok(());
        }
        let ip = v4(ip).ok_or(LINUX_ENETUNREACH)?;
        if here(ip) {
            if !self.get(h)?.udp {
                return Err(LINUX_ECONNREFUSED);
            }
            let s = self.get(h)?;
            s.to = (ip, port);
            s.st = State::Open;
            return Ok(());
        }
        if !self.is_on() {
            return Err(LINUX_ENETUNREACH);
        }
        self.mark_busy();
        let s = self.get(h)?;
        if s.udp {
            s.st = State::New;
        }
        if s.st == State::New {
            s.to = (ip, port);
            let sa = make_sockaddr((ip, port));
            let r = unsafe {
                libc::connect(
                    s.fd,
                    &sa as *const _ as *const libc::sockaddr,
                    std::mem::size_of_val(&sa) as libc::socklen_t,
                )
            };
            if r == 0 {
                s.st = State::Open;
            } else {
                let err = last_linux_err();
                if err == LINUX_EINPROGRESS {
                    s.st = State::Connecting;
                } else {
                    s.st = State::Dead(err);
                    return Err(err);
                }
            }
        }
        s.poll_connect();
        match s.st {
            State::Open => Ok(()),
            State::Dead(e) => Err(e),
            _ => Err(LINUX_EINPROGRESS),
        }
    }

    pub fn send(&mut self, h: i32, b: &[u8], to: Option<(&[u8], u16)>) -> Result<usize, i32> {
        if !self.is_on() {
            return Err(LINUX_ENETUNREACH);
        }
        self.mark_busy();
        let s = self.get(h)?;
        if let Some((ip_bytes, port)) = to {
            if s.udp {
                let ip = v4(ip_bytes).ok_or(LINUX_ENETUNREACH)?;
                if here(ip) {
                    return Ok(b.len());
                }
                let sa = make_sockaddr((ip, port));
                let r = unsafe {
                    libc::sendto(
                        s.fd,
                        b.as_ptr() as *const libc::c_void,
                        b.len(),
                        send_flags(),
                        &sa as *const _ as *const libc::sockaddr,
                        std::mem::size_of_val(&sa) as libc::socklen_t,
                    )
                };
                if r < 0 {
                    return Err(last_linux_err());
                }
                let n = r as usize;
                self.count[2] += n as u64;
                self.count[3] += n.div_ceil(1400) as u64;
                return Ok(n);
            }
        }
        s.poll_connect();
        match s.st {
            State::Open => {
                let r = unsafe {
                    libc::send(
                        s.fd,
                        b.as_ptr() as *const libc::c_void,
                        b.len(),
                        send_flags(),
                    )
                };
                if r < 0 {
                    return Err(last_linux_err());
                }
                let n = r as usize;
                self.count[2] += n as u64;
                self.count[3] += n.div_ceil(1400) as u64;
                Ok(n)
            }
            State::Dead(e) => Err(e),
            State::New => Err(LINUX_ENOTCONN),
            State::Connecting => Err(LINUX_EAGAIN),
        }
    }

    pub fn recv(
        &mut self,
        h: i32,
        b: &mut [u8],
        peek: bool,
    ) -> Result<(usize, Option<(Vec<u8>, u16)>), i32> {
        let s = self.get(h)?;
        if let Some((from, data)) = if peek {
            s.mail.front().cloned()
        } else {
            s.mail.pop_front()
        } {
            let n = data.len().min(b.len());
            b[..n].copy_from_slice(&data[..n]);
            return Ok((n, Some((seen(from.0), from.1))));
        }
        s.poll_connect();
        if !s.udp {
            match s.st {
                State::Open => {}
                State::Dead(e) => return Err(e),
                State::New => return Err(LINUX_ENOTCONN),
                State::Connecting => return Err(LINUX_EAGAIN),
            }
        }
        let mut sa = make_sockaddr(([0; 4], 0));
        let mut slen = std::mem::size_of_val(&sa) as libc::socklen_t;
        let flags = if peek { libc::MSG_PEEK } else { 0 };
        let r = unsafe {
            libc::recvfrom(
                s.fd,
                b.as_mut_ptr() as *mut libc::c_void,
                b.len(),
                flags,
                &mut sa as *mut _ as *mut libc::sockaddr,
                &mut slen,
            )
        };
        if r < 0 {
            return Err(last_linux_err());
        }
        let n = r as usize;
        let udp = s.udp;
        let from = if udp {
            let (ip, port) = from_sockaddr(&sa);
            Some((ip.to_vec(), port))
        } else {
            None
        };
        self.mark_busy();
        if !peek {
            self.count[0] += n as u64;
            self.count[1] += n.div_ceil(1400) as u64;
        }
        Ok((n, from))
    }

    pub fn poll(&mut self, h: i32) -> u16 {
        let s = match self.get(h) {
            Ok(s) => s,
            Err(_) => return 0x20,
        };
        s.poll_connect();
        match s.st {
            State::Dead(_) => return 0x1d,
            State::New if !s.udp => return 0x14,
            State::Connecting => return 0,
            _ => {}
        }
        let mut p = libc::pollfd {
            fd: s.fd,
            events: libc::POLLIN | libc::POLLOUT,
            revents: 0,
        };
        unsafe {
            libc::poll(&mut p, 1, 0);
        }
        (p.revents as u16) | (!s.mail.is_empty() as u16)
    }

    pub fn avail(&mut self, h: i32) -> usize {
        let Ok(s) = self.get(h) else { return 0 };
        if let Some(m) = s.mail.front() {
            return m.1.len();
        }
        s.poll_connect();
        if !s.udp && s.st != State::Open {
            return 0;
        }
        let mut n = 0i32;
        unsafe {
            libc::ioctl(s.fd, libc::FIONREAD, &mut n);
        }
        n.max(0) as usize
    }

    pub fn udp(&mut self, h: i32) -> bool {
        self.get(h).map_or(false, |s| s.udp)
    }

    pub fn bind(&mut self, h: i32, ip: &[u8], port: u16) -> Result<(), i32> {
        let ip = v4(ip).ok_or(99)?;
        let s = self.get(h)?;
        s.at = Some((ip, port));
        Ok(())
    }

    pub fn share(&mut self, h: i32) {
        if let Ok(s) = self.get(h) {
            s.share = true;
        }
    }

    pub fn name(&mut self, h: i32, peer: bool) -> Option<(Vec<u8>, u16)> {
        let s = self.get(h).ok()?;
        if peer {
            return if s.st == State::Open {
                Some((seen(s.to.0), s.to.1))
            } else {
                None
            };
        }
        if let Some(a) = s.at {
            let ip = if s.st == State::Open && a.0 == [0; 4] {
                match s.to.0 {
                    SIX => SIX,
                    [127, ..] => SELF,
                    _ => WLAN,
                }
            } else {
                a.0
            };
            return Some((seen(ip), a.1));
        }
        let mut sa = make_sockaddr(([0; 4], 0));
        let mut slen = std::mem::size_of_val(&sa) as libc::socklen_t;
        unsafe {
            libc::getsockname(s.fd, &mut sa as *mut _ as *mut libc::sockaddr, &mut slen);
        }
        let (ip, port) = from_sockaddr(&sa);
        Some((if ip[0] == 127 { WLAN } else { ip }.to_vec(), port))
    }

    pub fn shut(&mut self, h: i32, how: i32) {
        if let Ok(s) = self.get(h) {
            unsafe {
                libc::shutdown(s.fd, how);
            }
        }
    }

    pub fn error(&mut self, h: i32) -> i32 {
        match self.get(h) {
            Ok(SockEntry {
                st: State::Dead(e), ..
            }) => *e,
            Ok(_) => 0,
            Err(e) => e,
        }
    }

    pub fn close(&mut self, h: i32) {
        if let Some(Some(s)) = self.sockets.get_mut(h as usize) {
            unsafe {
                libc::close(s.fd);
            }
            self.sockets[h as usize] = None;
        }
    }
}

impl Drop for DarwinNet {
    fn drop(&mut self) {
        for s in self.sockets.drain(..).flatten() {
            unsafe {
                libc::close(s.fd);
            }
        }
    }
}
