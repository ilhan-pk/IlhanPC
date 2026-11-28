//! Android keycode -> X11 keycode (evdev + 8) for the default Xvfb keymap.
//! Returns (x_keycode, needs_shift).

use android_activity::input::Keycode;

pub fn map(k: Keycode) -> Option<(u8, bool)> {
    use Keycode::*;
    let ev: (u8, bool) = match k {
        Q => (16, false), W => (17, false), E => (18, false), R => (19, false), T => (20, false),
        Y => (21, false), U => (22, false), I => (23, false), O => (24, false), P => (25, false),
        A => (30, false), S => (31, false), D => (32, false), F => (33, false), G => (34, false),
        H => (35, false), J => (36, false), K => (37, false), L => (38, false),
        Z => (44, false), X => (45, false), C => (46, false), V => (47, false), B => (48, false),
        N => (49, false), M => (50, false),
        Keycode1 => (2, false), Keycode2 => (3, false), Keycode3 => (4, false), Keycode4 => (5, false),
        Keycode5 => (6, false), Keycode6 => (7, false), Keycode7 => (8, false), Keycode8 => (9, false),
        Keycode9 => (10, false), Keycode0 => (11, false),
        At => (3, true), Pound => (4, true), Star => (9, true), Plus => (13, true),
        Enter | NumpadEnter => (28, false),
        Del => (14, false),
        ForwardDel => (111, false),
        Tab => (15, false),
        Space => (57, false),
        Escape => (1, false),
        Minus => (12, false),
        Equals => (13, false),
        LeftBracket => (26, false),
        RightBracket => (27, false),
        Semicolon => (39, false),
        Apostrophe => (40, false),
        Grave => (41, false),
        Backslash => (43, false),
        Comma => (51, false),
        Period => (52, false),
        Slash => (53, false),
        DpadUp => (103, false),
        DpadLeft => (105, false),
        DpadRight => (106, false),
        DpadDown => (108, false),
        MoveHome => (102, false),
        MoveEnd => (107, false),
        PageUp => (104, false),
        PageDown => (109, false),
        Insert => (110, false),
        ShiftLeft => (42, false),
        ShiftRight => (54, false),
        CtrlLeft => (29, false),
        CtrlRight => (97, false),
        AltLeft => (56, false),
        AltRight => (100, false),
        MetaLeft => (125, false),
        MetaRight => (126, false),
        CapsLock => (58, false),
        F1 => (59, false), F2 => (60, false), F3 => (61, false), F4 => (62, false), F5 => (63, false),
        F6 => (64, false), F7 => (65, false), F8 => (66, false), F9 => (67, false), F10 => (68, false),
        F11 => (87, false), F12 => (88, false),
        _ => return None,
    };
    Some((ev.0 + 8, ev.1))
}

pub const X_SHIFT: u8 = 42 + 8;
