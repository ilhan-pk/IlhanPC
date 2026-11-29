//! Zero-copy framebuffer: Xvfb (-fbdir) keeps the screen as an mmap'd XWD file; we blit it to the ANativeWindow.

use crate::ui::Canvas;
use memmap2::Mmap;
use ndk_sys::{ANativeWindow, ANativeWindow_Buffer, ANativeWindow_lock, ANativeWindow_setBuffersGeometry, ANativeWindow_unlockAndPost};
use std::fs::File;
use std::path::Path;

const WINDOW_FORMAT_RGBA_8888: i32 = 1;

pub struct Fb {
    map: Mmap,
    off: usize,
    pub w: usize,
    pub h: usize,
    stride: usize,
    prev_hash: Option<u64>,
}

impl Fb {
    pub fn open(path: &Path) -> Option<Fb> {
        let f = File::open(path).ok()?;
        let map = unsafe { Mmap::map(&f) }.ok()?;
        if map.len() < 100 {
            return None;
        }
        let be = |i: usize| u32::from_be_bytes(map[i * 4..i * 4 + 4].try_into().unwrap()) as usize;
        let (hs, w, h, bpp, bpl, ncolors) = (be(0), be(4), be(5), be(11), be(12), be(19));
        let off = hs + ncolors * 12;
        if bpp != 32 || w == 0 || h == 0 || map.len() < off + bpl * h {
            return None;
        }
        Some(Fb { map, off, w, h, stride: bpl, prev_hash: None })
    }

    /// Make the Android surface the same size as the guest screen; the system compositor scales it in hardware.
    pub unsafe fn bind(&self, win: *mut ANativeWindow) {
        ANativeWindow_setBuffersGeometry(win, self.w as i32, self.h as i32, WINDOW_FORMAT_RGBA_8888);
        // Ask for the highest refresh rate (90/120 Hz phones) - API 30+, looked up at runtime.
        type SetRate = unsafe extern "C" fn(*mut ANativeWindow, f32, i8) -> i32;
        let sym = libc::dlsym(libc::RTLD_DEFAULT, b"ANativeWindow_setFrameRate\0".as_ptr() as *const libc::c_char);
        if !sym.is_null() {
            let f: SetRate = std::mem::transmute::<*mut libc::c_void, SetRate>(sym);
            f(win, 120.0, 0);
        }
    }

    /// Returns true if a frame was posted. Does nothing when the guest screen did not change and `force` is false.
    /// `overlay` draws on top of the frame (on-screen keyboard).
    pub unsafe fn present(&mut self, win: *mut ANativeWindow, force: bool, overlay: &mut dyn FnMut(&mut Canvas)) -> bool {
        let data = &self.map[self.off..self.off + self.stride * self.h];
        let hash = frame_hash(data);
        let same = self.prev_hash == Some(hash);
        if same && !force {
            return false;
        }
        let mut buf: ANativeWindow_Buffer = std::mem::zeroed();
        if ANativeWindow_lock(win, &mut buf, std::ptr::null_mut()) != 0 {
            return false;
        }
        let rows = self.h.min(buf.height as usize);
        let cols = self.w.min(buf.width as usize);
        let dst_stride = buf.stride as usize;
        for y in 0..rows {
            let src = &data[y * self.stride..y * self.stride + cols * 4];
            let dst = (buf.bits as *mut u8).add(y * dst_stride * 4) as *mut u64;
            // Xvfb is B,G,R,X in memory; the surface wants R,G,B,A. Two pixels per step.
            for (i, sp) in src.chunks_exact(8).enumerate() {
                let p = u64::from_le_bytes(sp.try_into().unwrap());
                let o = ((p >> 16) & 0x0000_00FF_0000_00FF)
                    | (p & 0x0000_FF00_0000_FF00)
                    | ((p & 0x0000_00FF_0000_00FF) << 16)
                    | 0xFF00_0000_FF00_0000;
                dst.add(i).write_unaligned(o);
            }
        }
        let mut canvas = Canvas { px: buf.bits as *mut u32, stride: dst_stride, w: cols as i32, h: rows as i32 };
        overlay(&mut canvas);
        ANativeWindow_unlockAndPost(win);
        self.prev_hash = Some(hash);
        true
    }
}

/// Cheap whole-frame fingerprint: detects any change, no 4 MB copy needed. Four independent lanes keep the CPU's
/// multipliers busy (the single-chain version was latency-bound, slow on little cores).
fn frame_hash(data: &[u8]) -> u64 {
    const K: u64 = 0x517c_c1b7_2722_0a95;
    let mut h = [0xcbf2_9ce4_8422_2325u64, 0x9e37_79b9_7f4a_7c15, 0xc2b2_ae3d_27d4_eb4f, 0x1656_67b1_9e37_79f9];
    let mut it = data.chunks_exact(32);
    for c in &mut it {
        for l in 0..4 {
            let w = u64::from_le_bytes(c[l * 8..l * 8 + 8].try_into().unwrap());
            h[l] = (h[l].rotate_left(5) ^ w).wrapping_mul(K);
        }
    }
    let mut r = h[0] ^ h[1].rotate_left(13) ^ h[2].rotate_left(27) ^ h[3].rotate_left(41);
    for c in it.remainder().chunks_exact(8) {
        let w = u64::from_le_bytes(c.try_into().unwrap());
        r = (r.rotate_left(5) ^ w).wrapping_mul(K);
    }
    r
}
