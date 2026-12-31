//! Guest arm64 translated to host arm64, stage 1: correctness over speed.
//!
//! The guest is arm64 and so is this machine, so a block is mostly the same instructions with the
//! registers renamed. Guest registers live in `Cpu` (`x28` points at it); every instruction loads
//! what it reads into scratch registers `x9`-`x15`, does the operation, and stores the result
//! back. That is slow and simple: the state in `Cpu` is true after every instruction, so leaving
//! a block in the middle (a fault, a branch) needs no repair. Flags ride in the host NZCV inside
//! a block, restored from `Cpu` on entry and written back on every way out.
//!
//! A block ends at a branch, at an instruction that is not translated yet, or after 64
//! instructions. What is not translated is interpreted, one instruction at a time, so anything
//! this file does not know keeps working exactly as before. Without memory that may be executed
//! (no JIT entitlement, as in LiveContainer) `on` is false and everything is interpreted.
//!
//! One thread runs guest code at a time here (onehand.rs), so translated code is never rewritten
//! under a thread that is inside it: the cache is emptied and the arena reused only between
//! blocks, on that same thread.
use super::cpu::Cpu;
#[cfg(target_arch = "aarch64")]
use super::cpu::Stop;
use std::mem::offset_of;

// where the guest registers are in `Cpu`
const SP: usize = offset_of!(Cpu, sp);
const X: usize = offset_of!(Cpu, x);
const NF: usize = offset_of!(Cpu, n);
const ZF: usize = offset_of!(Cpu, z);
const CF: usize = offset_of!(Cpu, c);
const VF: usize = offset_of!(Cpu, vf);
const _: () = assert!(X + 8 * 31 < 32768 && VF < 4096);

// ---- host instructions, as words ----
// `x28` is `Cpu`, `x9`-`x15` are scratch, `x0`-`x2` carry the way out (see `run`).
fn ldr_cpu(rt: u32, off: usize) -> u32 { 0xf940_0000 | (off as u32 / 8) << 10 | 28 << 5 | rt }
fn str_cpu(rt: u32, off: usize) -> u32 { 0xf900_0000 | (off as u32 / 8) << 10 | 28 << 5 | rt }
fn ldrb_cpu(rt: u32, off: usize) -> u32 { 0x3940_0000 | (off as u32) << 10 | 28 << 5 | rt }
fn strb_cpu(rt: u32, off: usize) -> u32 { 0x3900_0000 | (off as u32) << 10 | 28 << 5 | rt }
fn movz(sf: u32, rd: u32, imm: u32, hw: u32) -> u32 { sf << 31 | 0x5280_0000 | hw << 21 | imm << 5 | rd }
fn movk(sf: u32, rd: u32, imm: u32, hw: u32) -> u32 { sf << 31 | 0x7280_0000 | hw << 21 | imm << 5 | rd }
fn mov_reg(rd: u32, rn: u32) -> u32 { 0xaa00_03e0 | rn << 16 | rd }
fn add_imm(sf: u32, sub: u32, s: u32, rd: u32, rn: u32, imm: u32, sh: u32) -> u32 { sf << 31 | sub << 30 | s << 29 | 0x1100_0000 | sh << 22 | imm << 10 | rn << 5 | rd }
fn orr_shift(rd: u32, rn: u32, rm: u32, sh: u32) -> u32 { 0xaa00_0000 | rm << 16 | sh << 10 | rn << 5 | rd }
fn lsl(rd: u32, rn: u32, sh: u32) -> u32 { if sh == 0 { mov_reg(rd, rn) } else { 0xd340_0000 | (64 - sh) << 16 | (63 - sh) << 10 | rn << 5 | rd } }
fn ubfx(rd: u32, rn: u32, at: u32) -> u32 { 0xd340_0000 | at << 16 | at << 10 | rn << 5 | rd }
/// Zero- or sign-extend the low `bits` of `rn` (uxtb/uxth/uxtw, sxtb/sxth/sxtw)
fn extend(sign: bool, rd: u32, rn: u32, bits: u32) -> u32 { (if sign { 0x9340_0000 } else { 0xd340_0000 }) | (bits - 1) << 10 | rn << 5 | rd }
fn b_cond(cond: u32, words: i32) -> u32 { 0x5400_0000 | ((words as u32) & 0x7_ffff) << 5 | cond }
fn cbz(sf: u32, nz: u32, rt: u32, words: i32) -> u32 { sf << 31 | 0x3400_0000 | nz << 24 | ((words as u32) & 0x7_ffff) << 5 | rt }
const RET: u32 = 0xd65f_03c0;

struct E { code: Vec<u32> }
impl E {
    fn p(&mut self, w: u32) { self.code.push(w); }
    fn at(&self) -> usize { self.code.len() }
    /// A whole number into a register, in as few pieces as it needs
    fn imm(&mut self, rd: u32, v: u64) {
        let mut first = true;
        for hw in 0..4 {
            let part = (v >> (hw * 16)) as u32 & 0xffff;
            if part != 0 || (first && v == 0) {
                self.p(if first { movz(1, rd, part, hw) } else { movk(1, rd, part, hw) });
                first = false;
            }
        }
    }
    /// Guest register `g` into host `h`; register 31 is the stack pointer where `sp` says so, zero elsewhere
    fn get(&mut self, h: u32, g: u32, sp: bool) {
        if g == 31 { if sp { self.p(ldr_cpu(h, SP)); } else { self.p(movz(1, h, 0, 0)); } } else { self.p(ldr_cpu(h, X + 8 * g as usize)); }
    }
    /// Host `h` into guest register `g`; writes to register 31 go nowhere unless it is the stack pointer
    fn put(&mut self, h: u32, g: u32, sp: bool) {
        if g == 31 { if sp { self.p(str_cpu(h, SP)); } } else { self.p(str_cpu(h, X + 8 * g as usize)); }
    }
    /// Flags from `Cpu` into NZCV. Nothing before the first guest instruction may set them.
    fn flags_in(&mut self) {
        self.p(ldrb_cpu(9, NF));
        self.p(lsl(9, 9, 3));
        for (off, sh) in [(ZF, 2), (CF, 1), (VF, 0)] { self.p(ldrb_cpu(10, off)); self.p(orr_shift(9, 9, 10, sh)); }
        self.p(lsl(9, 9, 28));
        self.p(0xd51b_4200 | 9); // msr nzcv, x9
    }
    /// NZCV back into `Cpu`, then leave: `x0` is where the guest goes next (or the instruction
    /// that faulted), `x1` how many instructions ran with the top bit set on a fault, `x2` the
    /// address that faulted. Nothing here may set flags before they are read.
    fn out(&mut self, count: u32, fault: bool) {
        self.p(movz(1, 1, count, 0));
        if fault { self.p(movk(1, 1, 0x8000, 3)); }
        self.p(0xd53b_4200 | 9); // mrs x9, nzcv
        for (off, at) in [(NF, 31), (ZF, 30), (CF, 29), (VF, 28)] { self.p(ubfx(10, 9, at)); self.p(strb_cpu(10, off)); }
        self.p(0xa8c1_7bfc); // ldp x28, x30, [sp], #16
        self.p(RET);
    }
    fn out_to(&mut self, pc: u64, count: u32) { self.imm(0, pc); self.out(count, false); }
}

fn sext(v: u64, bits: u32) -> u64 { ((v << (64 - bits)) as i64 >> (64 - bits)) as u64 }

/// Translate the block at guest `pc`. Returns the host code and how many guest instructions it
/// covers, or None if the first instruction is not translated (the caller interprets it).
/// The block stops before the first instruction it does not know, and at every branch.
pub fn translate_block(pc: u64, insns: &[u32]) -> Option<(Vec<u32>, u32)> {
    let mut e = E { code: Vec::with_capacity(256) };
    e.p(0xa9bf_7bfc); // stp x28, x30, [sp, #-16]!
    e.p(mov_reg(28, 0));
    e.flags_in();
    let mut done = 0u32;
    for (k, &i) in insns.iter().enumerate() {
        let here = pc + 4 * k as u64;
        let (rd, rn, rm) = (i & 31, i >> 5 & 31, i >> 16 & 31);
        let sf = i >> 31;
        if i == 0xd503_201f {
            // nop
        } else if i >> 26 == 0b000101 || i >> 26 == 0b100101 {
            // b, bl
            if i >> 31 != 0 { e.imm(9, here + 4); e.put(9, 30, false); }
            e.out_to(here.wrapping_add(sext((i & 0x3ff_ffff) as u64, 26) << 2), k as u32 + 1);
            return Some((e.code, k as u32 + 1));
        } else if i & 0xff00_0010 == 0x5400_0000 {
            // b.cond: the host flags are the guest flags, so the same condition decides
            let at = e.at();
            e.p(0);
            e.out_to(here + 4, k as u32 + 1);
            let words = e.at() as i32 - at as i32;
            e.code[at] = b_cond(i & 15, words);
            e.out_to(here.wrapping_add(sext((i >> 5 & 0x7_ffff) as u64, 19) << 2), k as u32 + 1);
            return Some((e.code, k as u32 + 1));
        } else if i & 0x7f00_0000 == 0x3400_0000 {
            // cbz, cbnz
            e.get(9, rd, false);
            let at = e.at();
            e.p(0);
            e.out_to(here + 4, k as u32 + 1);
            let words = e.at() as i32 - at as i32;
            e.code[at] = cbz(sf, i >> 24 & 1, 9, words);
            e.out_to(here.wrapping_add(sext((i >> 5 & 0x7_ffff) as u64, 19) << 2), k as u32 + 1);
            return Some((e.code, k as u32 + 1));
        } else if matches!(i & 0xffff_fc1f, 0xd61f_0000 | 0xd63f_0000 | 0xd65f_0000) {
            // br, blr, ret: where to go is in a register
            e.get(9, rn, false);
            if i & 0xffff_fc1f == 0xd63f_0000 { e.imm(10, here + 4); e.put(10, 30, false); }
            e.p(mov_reg(0, 9));
            e.out(k as u32 + 1, false);
            return Some((e.code, k as u32 + 1));
        } else if i & 0x1f00_0000 == 0x1000_0000 {
            // adr, adrp: a number that only the address decides
            let imm = sext(((i >> 5 & 0x7_ffff) << 2 | i >> 29 & 3) as u64, 21);
            let v = if sf != 0 { (here & !0xfff).wrapping_add(imm << 12) } else { here.wrapping_add(imm) };
            e.imm(11, v);
            e.put(11, rd, false);
        } else if i & 0x1f80_0000 == 0x1100_0000 {
            // add/sub immediate; register 31 is the stack pointer, unless flags are set
            let s = i >> 29 & 1;
            e.get(9, rn, true);
            e.p(add_imm(sf, i >> 30 & 1, s, 11, 9, i >> 10 & 0xfff, i >> 22 & 1));
            e.put(11, rd, s == 0);
        } else if i >> 23 & 0x3f == 0b100101 && i >> 29 & 3 != 1 {
            // movz, movk, movn
            let hw = i >> 21 & 3;
            if sf == 0 && hw > 1 { break; }
            let base = match i >> 29 & 3 { 0 => 0x1280_0000, 2 => 0x5280_0000, _ => 0x7280_0000 };
            if i >> 29 & 3 == 3 { e.get(11, rd, false); }
            e.p(sf << 31 | base | hw << 21 | (i >> 5 & 0xffff) << 5 | 11);
            e.put(11, rd, false);
        } else if i & 0x1f00_0000 == 0x0a00_0000 || i & 0x1f20_0000 == 0x0b00_0000 {
            // and/orr/eor/ands and add/sub, shifted register: the same instruction, registers renamed.
            // A shift of 32 or more in a 32-bit instruction, and ror in add/sub, are not real instructions.
            if sf == 0 && i >> 10 & 63 >= 32 { break; }
            if i & 0x1f00_0000 == 0x0b00_0000 && i >> 22 & 3 == 3 { break; }
            e.get(9, rn, false);
            e.get(10, rm, false);
            e.p(i & 0xffe0_fc00 | 10 << 16 | 9 << 5 | 11);
            e.put(11, rd, false);
        } else if i & 0x3f00_0000 == 0x3900_0000 || i & 0x3f20_0c00 == 0x3820_0800 {
            // ldr/str, unsigned offset or register offset. Guest addresses are host addresses,
            // but the top byte may say something of its own (the interpreter drops it) and an
            // address below 0x1000 or past 2^47 is a fault, not a crash.
            let (size, opc) = (i >> 30, i >> 22 & 3);
            let known = opc == 0 || opc == 1 || (opc == 2 && size < 3) || (opc == 3 && size < 2);
            if !known { break; }
            e.get(10, rn, true);
            if i & 0x3f00_0000 == 0x3900_0000 {
                let off = (i >> 10 & 0xfff) << size;
                if off != 0 {
                    if off < 4096 { e.p(add_imm(1, 0, 0, 10, 10, off, 0)); } else { e.imm(12, off as u64); e.p(0x8b0c_014a); } // add x10, x10, x12
                }
            } else {
                e.get(12, rm, false);
                match i >> 13 & 7 {
                    0 => e.p(extend(false, 12, 12, 8)),
                    1 => e.p(extend(false, 12, 12, 16)),
                    2 => e.p(extend(false, 12, 12, 32)),
                    4 => e.p(extend(true, 12, 12, 8)),
                    5 => e.p(extend(true, 12, 12, 16)),
                    6 => e.p(extend(true, 12, 12, 32)),
                    _ => {} // lsl/sxtx: already whole
                }
                if i >> 12 & 1 != 0 { e.p(lsl(12, 12, size)); }
                e.p(0x8b0c_014a); // add x10, x10, x12
            }
            // x11 = address without its top byte; fault unless 0x1000 <= x11 < 2^47.
            // None of this may touch the flags, so the test is shifts and cbz, not cmp.
            e.p(0x9240_dc00 | 10 << 5 | 11); // and x11, x10, #0x00ff_ffff_ffff_ffff
            e.p(add_imm(1, 1, 0, 12, 11, 1, 1)); // sub x12, x11, #0x1000
            e.p(0xd340_0000 | 47 << 16 | 63 << 10 | 12 << 5 | 12); // lsr x12, x12, #47
            let at = e.at();
            e.p(0); // cbz x12, past the fault
            if opc != 0 && rd != 31 { e.p(movz(1, 9, 0, 0)); e.put(9, rd, false); } // a load that faults leaves zero, as in the interpreter
            e.imm(0, here); // where it stopped: this instruction, as the interpreter leaves it
            e.p(mov_reg(2, 10)); // the address as the guest gave it
            e.out(k as u32 + 1, true);
            let words = e.at() as i32 - at as i32;
            e.code[at] = cbz(1, 0, 12, words);
            if opc == 0 { e.get(9, rd, false); }
            e.p(size << 30 | 0x3900_0000 | opc << 22 | 11 << 5 | 9); // ldr/str [x11], as wide as the guest asked
            if opc != 0 { e.put(9, rd, false); }
        } else {
            break;
        }
        done = k as u32 + 1;
    }
    if done == 0 { return None; }
    e.out_to(pc + 4 * done as u64, done);
    Some((e.code, done))
}

// ---- memory for code, and the cache of blocks ----
#[cfg(target_arch = "aarch64")]
mod exec {
    use super::*;
    use std::collections::HashMap;
    use std::ffi::c_void;
    use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
    use std::sync::Mutex;

    extern "C" {
        fn mmap(at: *mut c_void, n: usize, prot: i32, flags: i32, fd: i32, off: i64) -> *mut c_void;
        #[cfg(target_os = "macos")]
        fn sys_icache_invalidate(at: *mut c_void, n: usize);
        #[cfg(target_os = "ios")]
        fn sys_icache_invalidate(at: *mut c_void, n: usize);
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        fn dlsym(handle: *mut c_void, name: *const u8) -> *mut c_void;
    }
    const ARENA: usize = 2 << 20;
    const MOST: usize = 4096; // blocks kept; then all go and the arena starts over

    struct Cache {
        map: HashMap<u64, (usize, u32)>, // guest pc -> (host code, guest instructions)
        arena: usize,
        used: usize,
        /// The arena came from MAP_JIT: writable and executable in turns, never both
        jit: bool,
    }
    static CACHE: Mutex<Option<Cache>> = Mutex::new(None);
    static TRIED: AtomicBool = AtomicBool::new(false);
    static TOLD: AtomicBool = AtomicBool::new(false);

    fn flush(at: usize, n: usize) {
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        unsafe { sys_icache_invalidate(at as *mut c_void, n) }
        #[cfg(not(any(target_os = "macos", target_os = "ios")))]
        unsafe {
            // dc cvau / ic ivau over the range, then barriers; 64-byte lines are the widest there are
            let (mut p, end) = (at & !63, at + n);
            while p < end {
                core::arch::asm!("dc cvau, {p}", p = in(reg) p, options(nostack));
                p += 64;
            }
            core::arch::asm!("dsb ish", options(nostack));
            let mut p = at & !63;
            while p < end {
                core::arch::asm!("ic ivau, {p}", p = in(reg) p, options(nostack));
                p += 64;
            }
            core::arch::asm!("dsb ish", "isb", options(nostack));
        }
    }
    /// Put code in the arena at `at` and make it runnable
    /// pthread_jit_write_protect_np exists on macOS, not in the iOS SDK: look it up, and where
    /// it is absent (StikJIT iOS) the MAP_JIT pages are simply written as they are.
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    fn write_protect(on: i32) {
        use std::sync::OnceLock;
        static F: OnceLock<usize> = OnceLock::new();
        let f = *F.get_or_init(|| unsafe { dlsym(-2isize as *mut c_void, b"pthread_jit_write_protect_np\0".as_ptr()) as usize });
        if f != 0 { unsafe { std::mem::transmute::<usize, unsafe extern "C" fn(i32)>(f)(on) } }
    }
    fn place(c: &Cache, at: usize, code: &[u32]) {
        let _ = c.jit; // read on Apple below; elsewhere the arena is simply RWX
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        if c.jit { write_protect(0) }
        unsafe { std::ptr::copy_nonoverlapping(code.as_ptr(), at as *mut u32, code.len()) }
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        if c.jit { write_protect(1) }
        flush(at, code.len() * 4);
    }
    /// Memory that may be executed, tried once: MAP_JIT first where there is such a thing (iOS
    /// wants it, and then the write-protect turn-taking), plain RWX after that. The probe runs
    /// a `ret` with a number in x0, so memory that only pretends to be executable is found out
    /// here rather than in guest code. (If running it faults, there was no way to know.)
    fn make() -> Option<Cache> {
        if std::env::var_os("TINYDROID_NO_JIT64").is_some() { return None; }
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        let tries = [(0x02 | 0x1000 | 0x800, true), (0x02 | 0x1000, false)]; // MAP_PRIVATE|MAP_ANON, and MAP_JIT
        #[cfg(not(any(target_os = "macos", target_os = "ios")))]
        let tries = [(0x02 | 0x20, false)];
        for (flags, jit) in tries {
            let at = unsafe { mmap(std::ptr::null_mut(), ARENA, 1 | 2 | 4, flags, -1, 0) }; // PROT_READ|WRITE|EXEC
            if at.is_null() || at as isize == -1 { continue; }
            let c = Cache { map: HashMap::new(), arena: at as usize, used: 0, jit };
            place(&c, c.arena, &[movz(1, 0, 42, 0), RET]);
            let probe: extern "C" fn() -> u64 = unsafe { std::mem::transmute(c.arena) };
            if probe() == 42 { return Some(c); }
        }
        None
    }
    fn cache() -> std::sync::MutexGuard<'static, Option<Cache>> {
        let mut g = CACHE.lock().unwrap_or_else(|e| e.into_inner());
        // Asked once: where no code may be executed, asking again every slice would only
        // repeat two failing mmaps. (JIT arriving later means starting the app again.)
        if g.is_none() && !TRIED.swap(true, Relaxed) { *g = make(); }
        g
    }
    pub fn on() -> bool { cache().is_some() }
    pub fn why() -> Option<&'static str> {
        if on() || TOLD.swap(true, Relaxed) { None } else { Some("no memory may be executed here (JIT is not enabled)") }
    }
    pub fn held() -> usize { CACHE.lock().unwrap_or_else(|e| e.into_inner()).as_ref().map_or(0, |c| c.used) }
    pub fn report() -> String {
        match CACHE.lock().unwrap_or_else(|e| e.into_inner()).as_ref() {
            Some(c) => format!("jit64: {} blocks, {} KiB of code", c.map.len(), c.used >> 10),
            None => "jit64: off".into(),
        }
    }
    /// The guest changed the memory in [a, a+n), or gave it back: blocks from there are not true any more.
    /// This must not bring the translator to life by itself, so it only looks at what is there.
    pub fn invalidate(a: u64, n: u64) {
        if n == 0 { return; }
        let mut g = CACHE.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(c) = g.as_mut() {
            let end = a.saturating_add(n);
            c.map.retain(|&pc, &mut (_, count)| pc >= end || a >= pc + 4 * count as u64);
        }
    }
    fn block(pc: u64, insns: &[u32]) -> Option<(usize, u32)> {
        {
            let g = cache();
            if let Some(c) = g.as_ref() {
                if let Some(&b) = c.map.get(&pc) { return Some(b); }
            } else {
                return None;
            }
        }
        let (code, count) = translate_block(pc, insns)?;
        let mut g = cache();
        let c = g.as_mut()?;
        if let Some(&b) = c.map.get(&pc) { return Some(b); }
        let bytes = (code.len() * 4 + 15) & !15;
        if c.used + bytes > ARENA || c.map.len() >= MOST {
            // Between blocks, on the one thread that runs guest code: nothing is inside what goes.
            c.map.clear();
            c.used = 0;
        }
        let at = c.arena + c.used;
        place(c, at, &code);
        c.used += bytes;
        c.map.insert(pc, (at, count));
        Some((at, count))
    }
    /// Like `Cpu::interpret`, but what is translated runs as host code. Instructions that are
    /// not translated yet are interpreted one at a time, so stops (svc, brk, undef, fault) and
    /// the state they leave behind are the interpreter's own.
    pub fn run(c: &mut Cpu, n: u32) -> (Stop, u32) {
        c.stop = None;
        let (mut used, mut left) = (0u32, n);
        while left != 0 {
            let pc = c.pc;
            if pc & 3 != 0 || !c.plain(pc) { return (Stop::Fault(pc), used + 1); }
            // Only as far as the page the pc is on may be read ahead: past it may be nothing.
            // (Reading the pc itself can still fault on an unmapped page, as it does in the interpreter.)
            let words = (((pc | 0xfff) + 1 - pc) / 4).min(64) as usize;
            let insns = unsafe { std::slice::from_raw_parts(pc as usize as *const u32, words) };
            match block(pc, insns) {
                None => {
                    let (s, k) = c.interpret(1);
                    used += k;
                    left -= k;
                    if s != Stop::Budget { return (s, used); }
                }
                Some((_, count)) if count > left => {
                    // A slice that ends inside a block is interpreted, so run(1) is one instruction.
                    let (s, k) = c.interpret(left);
                    return (s, used + k);
                }
                Some((at, _)) => {
                    let (next, ran, faulted): (u64, u64, u64);
                    unsafe {
                        core::arch::asm!(
                            "blr {f}",
                            f = in(reg) at,
                            inout("x0") c as *mut Cpu => next,
                            out("x1") ran,
                            out("x2") faulted,
                            lateout("x9") _, lateout("x10") _, lateout("x11") _, lateout("x12") _,
                            lateout("x13") _, lateout("x14") _, lateout("x15") _, lateout("x16") _,
                            lateout("x17") _, lateout("x30") _,
                        );
                    }
                    used += (ran & !(1 << 63)) as u32;
                    left -= (ran & !(1 << 63)) as u32;
                    c.pc = next;
                    if ran >> 63 != 0 { return (Stop::Fault(faulted), used); }
                }
            }
        }
        (Stop::Budget, used)
    }
}
#[cfg(target_arch = "aarch64")]
pub use exec::{held, invalidate, on, report, run, why};

#[cfg(test)]
mod tests {
    use super::*;

    // Words assembled with clang --target=aarch64; the assembly is beside them.
    const SUM: &[u32] = &[
        0xd280_0000, // mov x0, #0
        0xd280_0021, // mov x1, #1
        0x8b01_0000, // add x0, x0, x1
        0x9100_0421, // add x1, x1, #1
        0xf101_943f, // cmp x1, #101
        0x54ff_ffa1, // b.ne .-12
        0xd400_0001, // svc #0
    ];
    const MEM: &[u32] = &[
        0xd28e_f102, // movz x2, #0x7788
        0xf2aa_acc2, // movk x2, #0x5566, lsl #16
        0xf2c6_6882, // movk x2, #0x3344, lsl #32
        0xf2e2_2442, // movk x2, #0x1122, lsl #48
        0xf900_0822, // str x2, [x1, #16]
        0xf940_0823, // ldr x3, [x1, #16]
        0xb900_1822, // str w2, [x1, #24]
        0xb940_1824, // ldr w4, [x1, #24]
        0x3900_7022, // strb w2, [x1, #28]
        0x3940_7025, // ldrb w5, [x1, #28]
        0xd280_0106, // mov x6, #8
        0xf866_6827, // ldr x7, [x1, x6]
        0x1280_0008, // movn w8, #0
        0xb826_d828, // str w8, [x1, w6, sxtw #2]
        0xb8a6_d829, // ldrsw x9, [x1, w6, sxtw #2]
        0xd400_0001, // svc #0
    ];
    const FLAGS: &[u32] = &[
        0xd280_00a0, // mov x0, #5
        0xf100_141f, // cmp x0, #5
        0xd29f_ffe1, // movz x1, #0xffff
        0xf2bf_ffe1, // movk x1, #0xffff, lsl #16
        0xf2df_ffe1, // movk x1, #0xffff, lsl #32
        0xf2ef_ffe1, // movk x1, #0x7fff, lsl #48
        0xb100_0422, // adds x2, x1, #1
        0xd280_0003, // mov x3, #0
        0xf100_0464, // subs x4, x3, #1
        0xd400_0001, // svc #0
    ];
    const MISC: &[u32] = &[
        0xd100_83ff, // sub sp, sp, #32
        0xd280_09a0, // mov x0, #77
        0xf900_07e0, // str x0, [sp, #8]
        0xf940_07e1, // ldr x1, [sp, #8]
        0x9100_83ff, // add sp, sp, #32
        0xb400_0061, // cbz x1, .+12
        0xd280_0022, // mov x2, #1
        0x1400_0002, // b .+8
        0xd280_0042, // mov x2, #2
        0x9400_0003, // bl .+12
        0xd280_0123, // mov x3, #9
        0xd400_0001, // svc #0
        0xd280_0544, // mov x4, #42
        0xd65f_03c0, // ret
    ];
    const W32: &[u32] = &[
        0xd2df_ffe0, // movz x0, #0xffff, lsl #32
        0xf29f_ffe0, // movk x0, #0xffff
        0x1100_0401, // add w1, w0, #1
        0xd280_0062, // mov x2, #3
        0x8b02_0c43, // add x3, x2, x2, lsl #3
        0xcac2_0444, // eor x4, x2, x2, ror #1
        0x6a00_0005, // ands w5, w0, w0
        0xd400_0001, // svc #0
    ];

    #[test]
    fn jit64_translate_stops() {
        // svc first: nothing to translate
        assert!(translate_block(0x1_0000, &[0xd400_0001]).is_none());
        assert!(translate_block(0x1_0000, &[]).is_none());
        // a block stops before svc, and at a branch (counted in)
        assert_eq!(translate_block(0x1_0000, SUM).unwrap().1, 6);
        assert_eq!(translate_block(0x1_0008, &SUM[2..]).unwrap().1, 4);
        assert_eq!(translate_block(0x1_0000, MEM).unwrap().1, 15);
        assert_eq!(translate_block(0x1_0000, MISC).unwrap().1, 6);
        // brk and an unknown instruction are left to the interpreter
        assert!(translate_block(0x1_0000, &[0xd420_0000]).is_none());
        assert!(translate_block(0x1_0000, &[0xffff_ffff]).is_none());
    }

    #[cfg(target_arch = "aarch64")]
    mod run_tests {
        use super::*;
        use std::sync::Mutex;

        // The cache is shared and the arena is reused between blocks; tests take turns.
        static TURN: Mutex<()> = Mutex::new(());

        /// Run a program (in a buffer of its own, so its address is its pc) both ways and
        /// compare everything. None where no code may be executed: the test is skipped.
        fn both(prog: &[u32], set: impl Fn(&mut Cpu, u64)) -> Option<(Cpu, Cpu)> {
            if !on() { return None; }
            let buf: Vec<u32> = prog.to_vec();
            let pc = buf.as_ptr() as u64;
            let mut a = Cpu::default();
            let mut b = Cpu::default();
            set(&mut a, pc);
            set(&mut b, pc);
            a.pc = pc;
            b.pc = pc;
            invalidate(pc, prog.len() as u64 * 4);
            let (sa, ka) = run(&mut a, 100_000);
            let (sb, kb) = b.interpret(100_000);
            assert_eq!(sa, sb);
            assert_eq!(ka, kb, "instructions counted");
            assert_eq!(a.x, b.x, "jit x={:x?} interp x={:x?}", a.x, b.x);
            assert_eq!(a.sp, b.sp);
            assert_eq!(a.pc, b.pc);
            assert_eq!((a.n, a.z, a.c, a.vf), (b.n, b.z, b.c, b.vf));
            invalidate(pc, prog.len() as u64 * 4);
            Some((a, b))
        }

        #[test]
        fn jit64_sum_loop() {
            let _t = TURN.lock().unwrap_or_else(|e| e.into_inner());
            if let Some((a, _)) = both(SUM, |_, _| {}) {
                assert_eq!(a.x[0], 5050);
                assert!(a.z && a.c && !a.n && !a.vf); // cmp x1, #101 at the end
            }
        }

        #[test]
        fn jit64_memory() {
            let _t = TURN.lock().unwrap_or_else(|e| e.into_inner());
            let mut buf = vec![0u64; 16];
            buf[1] = 0xdead_beef;
            let at = buf.as_mut_ptr() as u64;
            // the same buffer both ways: what the first run stored, the second reads back
            if let Some((a, _)) = both(MEM, |c, _| c.x[1] = at) {
                assert_eq!(a.x[2], 0x1122_3344_5566_7788);
                assert_eq!(a.x[3], a.x[2]);
                assert_eq!(a.x[4], 0x5566_7788);
                assert_eq!(a.x[5], 0x88);
                assert_eq!(a.x[7], 0xdead_beef);
                assert_eq!(a.x[9], u64::MAX); // ldrsw of -1
                assert_eq!(buf[2], 0x1122_3344_5566_7788);
            }
            // an address with something in its top byte still finds the buffer
            if let Some((a, _)) = both(MEM, |c, _| c.x[1] = at | 0xb4 << 56) {
                assert_eq!(a.x[3], 0x1122_3344_5566_7788);
            }
        }

        #[test]
        fn jit64_flags_and_width() {
            let _t = TURN.lock().unwrap_or_else(|e| e.into_inner());
            if let Some((a, _)) = both(FLAGS, |_, _| {}) {
                assert_eq!(a.x[2], 0x8000_0000_0000_0000);
                assert_eq!(a.x[4], u64::MAX);
                assert!(a.n && !a.z && !a.c && !a.vf); // subs x4, xzr, #1
            }
            if let Some((a, _)) = both(W32, |_, _| {}) {
                assert_eq!(a.x[1], 0x1_0000); // add w1: 0xffff + 1, zero-extended
                assert_eq!(a.x[3], 27);
                assert_eq!(a.x[4], 3 ^ (3u64.rotate_right(1)), "x4={:x}", a.x[4]);
                assert_eq!(a.x[5], 0xffff);
                assert!(!a.n && !a.z && !a.c && !a.vf); // ands w5
            }
            // flags that come in with the block decide its first branch
            let prog: &[u32] = &[
                0x5400_0060, // b.eq .+12
                0xd280_0020, // mov x0, #1
                0xd400_0001, // svc #0
                0xd280_0040, // mov x0, #2
                0xd400_0001, // svc #0
            ];
            if let Some((a, _)) = both(prog, |c, _| c.z = true) { assert_eq!(a.x[0], 2); }
            if let Some((a, _)) = both(prog, |c, _| c.z = false) { assert_eq!(a.x[0], 1); }
        }

        #[test]
        fn jit64_stack_and_calls() {
            let _t = TURN.lock().unwrap_or_else(|e| e.into_inner());
            let mut stack = vec![0u64; 64];
            let sp = stack.as_mut_ptr() as u64 + 256;
            if let Some((a, _)) = both(MISC, |c, _| c.sp = sp) {
                assert_eq!((a.x[1], a.x[2], a.x[3], a.x[4]), (77, 1, 9, 42));
                assert_eq!(a.sp, sp);
            }
        }

        #[test]
        fn jit64_fault_and_budget() {
            let _t = TURN.lock().unwrap_or_else(|e| e.into_inner());
            if !on() { return; }
            // ldr x0, [x1] with x1 = 0: a fault stop at that instruction, x0 left zero
            let prog: &[u32] = &[0xd280_0020, 0xf940_0020, 0xd400_0001]; // mov x0,#1; ldr x0,[x1]; svc
            if let Some((a, _)) = both(prog, |c, _| { c.x[0] = 9; c.x[1] = 0; }) {
                assert_eq!(a.x[0], 0);
            }
            // one instruction at a time is one instruction
            let buf: Vec<u32> = SUM.to_vec();
            let pc = buf.as_ptr() as u64;
            invalidate(pc, SUM.len() as u64 * 4);
            let mut c = Cpu::default();
            c.pc = pc;
            assert_eq!(run(&mut c, 1), (Stop::Budget, 1));
            assert_eq!(c.pc, pc + 4);
            invalidate(pc, SUM.len() as u64 * 4);
        }
    }
}
