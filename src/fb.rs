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
    prev: Vec<u8>,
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
        Some(Fb { map, off, w, h, stride: bpl, prev: Vec::new() })
    }

    /// Make the Android surface the same size as the guest screen; the system compositor scales it in hardware.
    pub unsafe fn bind(&self, win: *mut ANativeWindow) {
        ANativeWindow_setBuffersGeometry(win, self.w as i32, self.h as i32, WINDOW_FORMAT_RGBA_8888);
    }

    /// Returns true if a frame was posted. Does nothing when the guest screen did not change and `force` is false.
    /// `overlay` draws on top of the frame (on-screen keyboard).
    pub unsafe fn present(&mut self, win: *mut ANativeWindow, force: bool, overlay: &mut dyn FnMut(&mut Canvas)) -> bool {
        let data = &self.map[self.off..self.off + self.stride * self.h];
        let same = self.prev.len() == data.len() && self.prev.as_slice() == data;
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
            let dst = std::slice::from_raw_parts_mut((buf.bits as *mut u32).add(y * dst_stride), cols);
            // Xvfb is B,G,R,X in memory; the surface wants R,G,B,A.
            for (d, s) in dst.iter_mut().zip(src.chunks_exact(4)) {
                let p = u32::from_le_bytes([s[0], s[1], s[2], s[3]]);
                *d = ((p >> 16) & 0xFF) | (p & 0xFF00) | ((p & 0xFF) << 16) | 0xFF00_0000;
            }
        }
        let mut canvas = Canvas { px: buf.bits as *mut u32, stride: dst_stride, w: cols as i32, h: rows as i32 };
        overlay(&mut canvas);
        ANativeWindow_unlockAndPost(win);
        if !same {
            self.prev.clear();
            self.prev.extend_from_slice(data);
        }
        true
    }
}
