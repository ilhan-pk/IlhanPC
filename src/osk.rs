//! On-screen keyboard drawn on top of the desktop frame (in guest screen coordinates).
//! Full PC layout incl. Esc / Ctrl / Alt / Win / arrows, which Android keyboards lack.
//! Modifiers are one-shot: tap Ctrl, then tap C = Ctrl+C.

use crate::input::XInput;
use crate::ui::Canvas;
use std::time::{Duration, Instant};

const fn rgb(r: u32, g: u32, b: u32) -> u32 {
    0xFF00_0000 | (b << 16) | (g << 8) | r
}
const PANEL: u32 = rgb(0x18, 0x18, 0x25);
const KEY: u32 = rgb(0x45, 0x47, 0x5a);
const KEY_HI: u32 = rgb(0x89, 0xb4, 0xfa);
const MOD_ON: u32 = rgb(0xa6, 0xe3, 0xa1);
const TXT: u32 = rgb(0xcd, 0xd6, 0xf4);
const TXT_DARK: u32 = rgb(0x1e, 0x1e, 0x2e);

#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Key,
    Shift,
    Ctrl,
    Alt,
    Win,
    Hide,
    Copy,
    Paste,
}

#[derive(Clone, Copy, PartialEq)]
pub enum OskAction {
    Copy,
    Paste,
}

struct Key {
    label: &'static str,
    shifted: &'static str,
    code: u8, // X11 keycode = evdev + 8
    w: f32,
    kind: Kind,
    repeat: bool,
}

fn k(label: &'static str, shifted: &'static str, ev: u8, w: f32) -> Key {
    Key { label, shifted, code: ev + 8, w, kind: Kind::Key, repeat: false }
}
fn rep(label: &'static str, ev: u8, w: f32) -> Key {
    Key { label, shifted: label, code: ev + 8, w, kind: Kind::Key, repeat: true }
}
fn md(label: &'static str, ev: u8, w: f32, kind: Kind) -> Key {
    Key { label, shifted: label, code: ev + 8, w, kind, repeat: false }
}

fn rows() -> Vec<Vec<Key>> {
    let nums = [
        ("`", "~", 41u8), ("1", "!", 2), ("2", "@", 3), ("3", "#", 4), ("4", "$", 5), ("5", "%", 6),
        ("6", "^", 7), ("7", "&", 8), ("8", "*", 9), ("9", "(", 10), ("0", ")", 11), ("-", "_", 12), ("=", "+", 13),
    ];
    let r2 = [("q", "Q", 16u8), ("w", "W", 17), ("e", "E", 18), ("r", "R", 19), ("t", "T", 20), ("y", "Y", 21), ("u", "U", 22), ("i", "I", 23), ("o", "O", 24), ("p", "P", 25)];
    let r3 = [("a", "A", 30u8), ("s", "S", 31), ("d", "D", 32), ("f", "F", 33), ("g", "G", 34), ("h", "H", 35), ("j", "J", 36), ("k", "K", 37), ("l", "L", 38)];
    let r4 = [("z", "Z", 44u8), ("x", "X", 45), ("c", "C", 46), ("v", "V", 47), ("b", "B", 48), ("n", "N", 49), ("m", "M", 50)];

    let mut row1: Vec<Key> = nums.iter().map(|&(a, b, e)| k(a, b, e, 1.0)).collect();
    row1.push(rep("Bksp", 14, 2.0));

    let mut row2 = vec![k("Tab", "Tab", 15, 1.5)];
    row2.extend(r2.iter().map(|&(a, b, e)| k(a, b, e, 1.0)));
    row2.push(k("[", "{", 26, 1.0));
    row2.push(k("]", "}", 27, 1.0));
    row2.push(k("\\", "|", 43, 1.5));

    let mut row3 = vec![k("Caps", "Caps", 58, 1.75)];
    row3.extend(r3.iter().map(|&(a, b, e)| k(a, b, e, 1.0)));
    row3.push(k(";", ":", 39, 1.0));
    row3.push(k("'", "\"", 40, 1.0));
    row3.push(k("Enter", "Enter", 28, 2.25));

    let mut row4 = vec![md("Shift", 42, 2.25, Kind::Shift)];
    row4.extend(r4.iter().map(|&(a, b, e)| k(a, b, e, 1.0)));
    row4.push(k(",", "<", 51, 1.0));
    row4.push(k(".", ">", 52, 1.0));
    row4.push(k("/", "?", 53, 1.0));
    row4.push(rep("^", 103, 1.0));
    row4.push(rep("Del", 111, 1.75));

    let row5 = vec![
        md("Hide", 0, 1.25, Kind::Hide),
        md("Ctrl", 29, 1.25, Kind::Ctrl),
        md("Win", 125, 1.25, Kind::Win),
        md("Alt", 56, 1.25, Kind::Alt),
        k("Space", "Space", 57, 3.25),
        md("Copy", 0, 1.25, Kind::Copy),
        md("Paste", 0, 1.25, Kind::Paste),
        k("Esc", "Esc", 1, 1.25),
        rep("<", 105, 1.0),
        rep("v", 108, 1.0),
        rep(">", 106, 1.0),
    ];
    vec![row1, row2, row3, row4, row5]
}

pub struct Osk {
    rows: Vec<Vec<Key>>,
    visible: bool,
    shift: bool,
    ctrl: bool,
    alt: bool,
    win: bool,
    gw: i32,
    gh: i32,
    held: Option<(usize, usize)>,
    held_at: Instant,
    last_rep: Instant,
    captured: bool,
    dirty: bool,
    stats: String,
    action: Option<OskAction>,
    note: String,
    note_until: Instant,
}

impl Osk {
    pub fn new() -> Self {
        Osk {
            rows: rows(),
            visible: false,
            shift: false,
            ctrl: false,
            alt: false,
            win: false,
            gw: 0,
            gh: 0,
            held: None,
            held_at: Instant::now(),
            last_rep: Instant::now(),
            captured: false,
            dirty: true,
            stats: String::new(),
            action: None,
            note: String::new(),
            note_until: Instant::now(),
        }
    }

    pub fn take_action(&mut self) -> Option<OskAction> {
        self.action.take()
    }

    /// Short message next to the fps readout (e.g. "Copied").
    pub fn flash(&mut self, s: &str) {
        self.note = s.to_string();
        self.note_until = Instant::now() + Duration::from_millis(2000);
        self.dirty = true;
    }

    pub fn set_stats(&mut self, s: String) {
        if s != self.stats {
            self.stats = s;
            self.dirty = true;
        }
    }

    pub fn toggle(&mut self) {
        self.visible = !self.visible;
        self.dirty = true;
    }

    pub fn captured(&self) -> bool {
        self.captured
    }

    pub fn take_dirty(&mut self) -> bool {
        std::mem::replace(&mut self.dirty, false)
    }

    pub fn layout(&mut self, gw: i32, gh: i32) {
        if gw != self.gw || gh != self.gh {
            self.gw = gw;
            self.gh = gh;
            self.dirty = true;
        }
    }

    fn kb_h(&self) -> i32 {
        self.gh * 46 / 100
    }
    fn top(&self) -> i32 {
        self.gh - self.kb_h()
    }
    fn row_h(&self) -> i32 {
        self.kb_h() / 5
    }
    /// Buttons shown while the keyboard is hidden: 0 = KEY, 1 = PASTE, 2 = COPY (right to left).
    fn btn_rect(&self, i: i32) -> (i32, i32, i32, i32) {
        let w = if i == 0 { 110 } else { 130 };
        let right = self.gw - self.gw / 25 - 10 - [0, 120, 260][i as usize];
        (right - w, self.gh - 56, w, 46)
    }

    fn key_rect(&self, i: usize, j: usize) -> (i32, i32, i32, i32) {
        let unit = self.gw as f32 / 15.0;
        let before: f32 = self.rows[i][..j].iter().map(|k| k.w).sum();
        let x = (before * unit) as i32;
        let w = (self.rows[i][j].w * unit) as i32;
        let rh = self.row_h();
        (x + 1, self.top() + i as i32 * rh + 1, w - 2, rh - 2)
    }

    fn hit(&self, x: f32, y: f32) -> Option<(usize, usize)> {
        for i in 0..self.rows.len() {
            for j in 0..self.rows[i].len() {
                let (kx, ky, kw, kh) = self.key_rect(i, j);
                if x >= kx as f32 && x < (kx + kw + 2) as f32 && y >= ky as f32 && y < (ky + kh + 2) as f32 {
                    return Some((i, j));
                }
            }
        }
        None
    }

    fn press(&mut self, i: usize, j: usize, xin: &XInput) {
        let (kind, code) = (self.rows[i][j].kind, self.rows[i][j].code);
        match kind {
            Kind::Hide => self.visible = false,
            Kind::Copy => self.action = Some(OskAction::Copy),
            Kind::Paste => self.action = Some(OskAction::Paste),
            Kind::Shift => {
                self.shift = !self.shift;
                xin.key(code, self.shift);
            }
            Kind::Ctrl => {
                self.ctrl = !self.ctrl;
                xin.key(code, self.ctrl);
            }
            Kind::Alt => {
                self.alt = !self.alt;
                xin.key(code, self.alt);
            }
            Kind::Win => {
                self.win = !self.win;
                xin.key(code, self.win);
            }
            Kind::Key => {
                xin.key(code, true);
                self.held = Some((i, j));
                self.held_at = Instant::now();
                self.last_rep = Instant::now();
            }
        }
        self.dirty = true;
    }

    fn release(&mut self, xin: Option<&XInput>) {
        if let Some((i, j)) = self.held.take() {
            let code = self.rows[i][j].code;
            if let Some(x) = xin {
                x.key(code, false);
                // Modifiers are one-shot.
                if self.shift {
                    x.key(42 + 8, false);
                }
                if self.ctrl {
                    x.key(29 + 8, false);
                }
                if self.alt {
                    x.key(56 + 8, false);
                }
                if self.win {
                    x.key(125 + 8, false);
                }
            }
            self.shift = false;
            self.ctrl = false;
            self.alt = false;
            self.win = false;
        }
        self.dirty = true;
    }

    /// act: 0 = down, 1 = move, 2 = up/cancel. Returns true if the touch belongs to the keyboard.
    pub fn touch(&mut self, act: u8, x: f32, y: f32, xin: Option<&XInput>) -> bool {
        match act {
            0 => {
                if self.visible {
                    if y >= self.top() as f32 {
                        if let (Some((i, j)), Some(xi)) = (self.hit(x, y), xin) {
                            self.press(i, j, xi);
                        }
                        self.captured = true;
                        return true;
                    }
                } else {
                    for i in 0..3 {
                        let (bx, by, bw, bh) = self.btn_rect(i);
                        if x >= bx as f32 && x < (bx + bw) as f32 && y >= by as f32 && y < (by + bh) as f32 {
                            match i {
                                0 => self.visible = true,
                                1 => self.action = Some(OskAction::Paste),
                                _ => self.action = Some(OskAction::Copy),
                            }
                            self.dirty = true;
                            self.captured = true;
                            return true;
                        }
                    }
                }
                false
            }
            1 => self.captured,
            _ => {
                if self.captured {
                    self.release(xin);
                    self.captured = false;
                    true
                } else {
                    false
                }
            }
        }
    }

    /// Key repeat for Backspace / arrows / Del.
    pub fn tick(&mut self, xin: Option<&XInput>) {
        if !self.note.is_empty() && Instant::now() >= self.note_until {
            self.note.clear();
            self.dirty = true;
        }
        if let (Some((i, j)), Some(x)) = (self.held, xin) {
            let key = &self.rows[i][j];
            if key.repeat && self.held_at.elapsed() > Duration::from_millis(400) && self.last_rep.elapsed() > Duration::from_millis(45) {
                x.key(key.code, false);
                x.key(key.code, true);
                self.last_rep = Instant::now();
            }
        }
    }

    pub fn draw(&self, c: &mut Canvas) {
        unsafe {
            // Small "fps / draw time" readout, top-right corner.
            let sw = self.stats.chars().count() as i32 * 8 * 2;
            let right = self.gw - self.gw / 25;
            c.fill(right - sw - 8, 44, sw + 8, 20, rgb(0x18, 0x18, 0x25));
            c.text(right - sw - 4, 46, 2, &self.stats, TXT);
            if !self.note.is_empty() && Instant::now() < self.note_until {
                let nw = self.note.chars().count() as i32 * 16;
                c.fill(right - sw - 24 - nw, 44, nw + 12, 20, MOD_ON);
                c.text(right - sw - 18 - nw, 46, 2, &self.note, TXT_DARK);
            }
            if !self.visible {
                for (i, label) in ["KEY", "PASTE", "COPY"].iter().enumerate() {
                    let (bx, by, bw, bh) = self.btn_rect(i as i32);
                    c.fill(bx, by, bw, bh, KEY);
                    let tw = label.chars().count() as i32 * 16;
                    c.text(bx + (bw - tw) / 2, by + (bh - 16) / 2, 2, label, TXT);
                }
                return;
            }
            c.fill(0, self.top(), self.gw, self.kb_h(), PANEL);
            let s = (self.row_h() / 32).max(1);
            for i in 0..self.rows.len() {
                for j in 0..self.rows[i].len() {
                    let key = &self.rows[i][j];
                    let (x, y, w, h) = self.key_rect(i, j);
                    let on = match key.kind {
                        Kind::Shift => self.shift,
                        Kind::Ctrl => self.ctrl,
                        Kind::Alt => self.alt,
                        Kind::Win => self.win,
                        _ => false,
                    };
                    let held = self.held == Some((i, j));
                    let bg = if held { KEY_HI } else if on { MOD_ON } else { KEY };
                    c.fill(x, y, w, h, bg);
                    let label = if self.shift && key.kind == Kind::Key { key.shifted } else { key.label };
                    let tw = label.chars().count() as i32 * 8 * s;
                    c.text(x + (w - tw) / 2, y + (h - 8 * s) / 2, s, label, if on || held { TXT_DARK } else { TXT });
                }
            }
        }
    }
}
