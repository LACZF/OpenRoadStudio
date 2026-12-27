//! A small VT100/xterm screen model.
//!
//! It is not a terminal emulator for editors: there is no mouse reporting, no
//! device status reply and only a subset of the control sequences a shell and
//! a build log actually emit.  What it does have is a compact fixed size screen
//! plus a bounded scrollback, so the app can stream a shell at full speed
//! without growing the JavaScript heap or re-splitting ANSI text per frame.

use std::collections::VecDeque;

pub const ATTR_BOLD: u8 = 1;
pub const ATTR_DIM: u8 = 2;
pub const ATTR_ITALIC: u8 = 4;
pub const ATTR_UNDERLINE: u8 = 8;
pub const ATTR_REVERSE: u8 = 16;
/// Second cell of a double width character: painted by the previous one.
pub const ATTR_WIDE: u8 = 32;

#[derive(Clone, Copy)]
pub struct Cell {
    pub cp: u32,
    pub fg: u32,
    pub bg: u32,
    pub attr: u8,
}

const DEFAULT_FG: u32 = 0xD0D0D0;
const DEFAULT_BG: u32 = 0x121212;

#[derive(Clone, Copy, PartialEq)]
enum State {
    Ground,
    Escape,
    Csi,
    Osc,
    OscEsc,
}

pub struct Terminal {
    cols: usize,
    rows: usize,
    max_history: usize,
    history: VecDeque<Vec<Cell>>,
    screen: Vec<Vec<Cell>>,
    row: usize,
    col: usize,
    fg: u32,
    bg: u32,
    attr: u8,
    cursor_visible: bool,
    top: usize,
    bottom: usize,
    state: State,
    params: [i32; 16],
    nparams: usize,
    private: bool,
    utf8: [u8; 4],
    utf8_len: usize,
    utf8_need: usize,
    saved: Option<(Vec<Vec<Cell>>, usize, usize)>,
    version: u64,
}

fn rgb_of_256(n: i32) -> u32 {
    if n < 0 {
        return DEFAULT_FG;
    }
    if n < 16 {
        const BASE: [u32; 16] = [
            0x000000, 0xCD0000, 0x00CD00, 0xCDCD00, 0x0000EE, 0xCD00CD, 0x00CDCD, 0xE5E5E5,
            0x7F7F7F, 0xFF0000, 0x00FF00, 0xFFFF00, 0x5C5CFF, 0xFF00FF, 0x00FFFF, 0xFFFFFF,
        ];
        return BASE[n as usize];
    }
    if n < 232 {
        let i = n - 16;
        let r = i / 36;
        let g = (i % 36) / 6;
        let b = i % 6;
        let level = |v: i32| -> u32 {
            if v == 0 {
                0
            } else {
                (55 + v * 40) as u32
            }
        };
        return (level(r) << 16) | (level(g) << 8) | level(b);
    }
    let v = (8 + (n - 232) * 10) as u32;
    (v << 16) | (v << 8) | v
}

pub fn char_width(c: char) -> usize {
    let u = c as u32;
    if u < 0x20 {
        return 0;
    }
    if (0x0300..=0x036F).contains(&u) || (0x200B..=0x200F).contains(&u) {
        return 0;
    }
    if (0x1100..=0x115F).contains(&u)
        || (0x2E80..=0xA4CF).contains(&u)
        || (0xAC00..=0xD7A3).contains(&u)
        || (0xF900..=0xFAFF).contains(&u)
        || (0xFE30..=0xFE6F).contains(&u)
        || (0xFF00..=0xFF60).contains(&u)
        || (0xFFE0..=0xFFE6).contains(&u)
        || (0x1F300..=0x1F64F).contains(&u)
        || (0x1F900..=0x1F9FF).contains(&u)
        || (0x20000..=0x3FFFD).contains(&u)
    {
        return 2;
    }
    1
}

impl Terminal {
    pub fn new(cols: usize, rows: usize, scrollback: usize) -> Terminal {
        let cols = cols.clamp(8, 400);
        let rows = rows.clamp(2, 200);
        let blank = Terminal::blank(cols, DEFAULT_BG);
        Terminal {
            cols,
            rows,
            max_history: scrollback.clamp(0, 5000),
            history: VecDeque::new(),
            screen: vec![blank.clone(); rows],
            row: 0,
            col: 0,
            fg: DEFAULT_FG,
            bg: DEFAULT_BG,
            attr: 0,
            cursor_visible: true,
            top: 0,
            bottom: rows - 1,
            state: State::Ground,
            params: [0; 16],
            nparams: 0,
            private: false,
            utf8: [0; 4],
            utf8_len: 0,
            utf8_need: 0,
            saved: None,
            version: 0,
        }
    }

    fn blank(cols: usize, bg: u32) -> Vec<Cell> {
        vec![Cell { cp: ' ' as u32, fg: DEFAULT_FG, bg, attr: 0 }; cols]
    }

    fn blank_line(&self) -> Vec<Cell> {
        Terminal::blank(self.cols, self.bg)
    }

    pub fn total_lines(&self) -> usize {
        self.history.len() + self.screen.len()
    }

    pub fn version(&self) -> u64 {
        self.version
    }

    pub fn cursor(&self) -> i32 {
        if !self.cursor_visible {
            return -1;
        }
        ((self.row as i32) << 16) | (self.col as i32)
    }

    fn line_at(&self, i: usize) -> &Vec<Cell> {
        if i < self.history.len() {
            &self.history[i]
        } else {
            let k = (i - self.history.len()).min(self.screen.len() - 1);
            &self.screen[k]
        }
    }

    pub fn resize(&mut self, cols: usize, rows: usize) {
        let cols = cols.clamp(8, 400);
        let rows = rows.clamp(2, 200);
        for line in self.screen.iter_mut() {
            line.resize(cols, Cell { cp: ' ' as u32, fg: self.fg, bg: self.bg, attr: 0 });
            line.truncate(cols);
        }
        while self.screen.len() > rows {
            let line = self.screen.remove(0);
            self.history.push_back(line);
            if self.history.len() > self.max_history {
                self.history.pop_front();
            }
            if self.row > 0 {
                self.row -= 1;
            }
        }
        while self.screen.len() < rows {
            if let Some(line) = self.history.pop_back() {
                self.screen.insert(0, line);
                self.row = (self.row + 1).min(rows - 1);
            } else {
                let b = self.blank_line();
                self.screen.push(b);
            }
        }
        self.cols = cols;
        self.rows = rows;
        self.row = self.row.min(rows - 1);
        self.col = self.col.min(cols.saturating_sub(1));
        self.top = 0;
        self.bottom = rows - 1;
        self.version = self.version.wrapping_add(1);
    }

    fn scroll_up(&mut self, n: usize) {
        let whole = self.top == 0 && self.bottom + 1 == self.rows;
        for _ in 0..n {
            if whole {
                let line = self.screen.remove(0);
                self.history.push_back(line);
                if self.history.len() > self.max_history {
                    self.history.pop_front();
                }
                let b = self.blank_line();
                self.screen.push(b);
            } else {
                if self.top < self.screen.len() {
                    self.screen.remove(self.top);
                    let b = self.blank_line();
                    let at = self.bottom.min(self.screen.len());
                    self.screen.insert(at, b);
                }
            }
        }
    }

    fn scroll_down(&mut self, n: usize) {
        for _ in 0..n {
            let b = self.blank_line();
            let at = self.top.min(self.screen.len());
            self.screen.insert(at, b);
            if self.bottom < self.screen.len() {
                self.screen.remove(self.bottom + 1);
            } else {
                self.screen.pop();
            }
        }
    }

    fn index(&mut self) {
        if self.row == self.bottom {
            self.scroll_up(1);
        } else if self.row + 1 < self.rows {
            self.row += 1;
        }
    }


    fn put(&mut self, ch: char) {
        let w = char_width(ch);
        if w == 0 {
            return;
        }
        if self.col + w > self.cols {
            self.col = 0;
            self.index();
        }
        let (fg, bg, attr) = (self.fg, self.bg, self.attr);
        let line = &mut self.screen[self.row];
        line[self.col] = Cell { cp: ch as u32, fg, bg, attr };
        if w == 2 && self.col + 1 < self.cols {
            line[self.col + 1] = Cell {
                cp: ' ' as u32,
                fg,
                bg,
                attr: attr | ATTR_WIDE,
            };
        }
        self.col = (self.col + w).min(self.cols);
    }

    fn erase_cells(&mut self, row: usize, from: usize, to: usize) {
        let (fg, bg) = (DEFAULT_FG, self.bg);
        if row >= self.screen.len() {
            return;
        }
        let line = &mut self.screen[row];
        let end = to.min(line.len());
        for i in from..end {
            line[i] = Cell { cp: ' ' as u32, fg, bg, attr: 0 };
        }
    }

    fn clear_screen(&mut self) {
        let bg = self.bg;
        for line in self.screen.iter_mut() {
            for c in line.iter_mut() {
                *c = Cell { cp: ' ' as u32, fg: DEFAULT_FG, bg, attr: 0 };
            }
        }
    }

    fn sgr(&mut self) {
        if self.nparams == 0 {
            self.fg = DEFAULT_FG;
            self.bg = DEFAULT_BG;
            self.attr = 0;
            return;
        }
        let params = self.params;
        let n = self.nparams;
        let mut i = 0;
        while i < n {
            let p = params[i];
            match p {
                0 => {
                    self.fg = DEFAULT_FG;
                    self.bg = DEFAULT_BG;
                    self.attr = 0;
                }
                1 => self.attr |= ATTR_BOLD,
                2 => self.attr |= ATTR_DIM,
                3 => self.attr |= ATTR_ITALIC,
                4 => self.attr |= ATTR_UNDERLINE,
                7 => self.attr |= ATTR_REVERSE,
                22 => self.attr &= !(ATTR_BOLD | ATTR_DIM),
                23 => self.attr &= !ATTR_ITALIC,
                24 => self.attr &= !ATTR_UNDERLINE,
                27 => self.attr &= !ATTR_REVERSE,
                30..=37 => self.fg = rgb_of_256(p - 30),
                39 => self.fg = DEFAULT_FG,
                40..=47 => self.bg = rgb_of_256(p - 40),
                49 => self.bg = DEFAULT_BG,
                90..=97 => self.fg = rgb_of_256(p - 90 + 8),
                100..=107 => self.bg = rgb_of_256(p - 100 + 8),
                38 | 48 => {
                    let mut color = -1;
                    if i + 2 < n && params[i + 1] == 5 {
                        color = params[i + 2];
                        i += 2;
                    } else if i + 4 < n && params[i + 1] == 2 {
                        let r = params[i + 2].clamp(0, 255) as u32;
                        let g = params[i + 3].clamp(0, 255) as u32;
                        let b = params[i + 4].clamp(0, 255) as u32;
                        color = -2 - ((r << 16) | (g << 8) | b) as i32;
                        i += 4;
                    }
                    if color <= -2 {
                        let v = (-2 - color) as u32;
                        if p == 38 {
                            self.fg = v;
                        } else {
                            self.bg = v;
                        }
                    } else if color >= 0 {
                        let v = rgb_of_256(color);
                        if p == 38 {
                            self.fg = v;
                        } else {
                            self.bg = v;
                        }
                    }
                }
                _ => {}
            }
            i += 1;
        }
    }

    fn param(&self, i: usize, default: i32) -> i32 {
        if i < self.nparams && self.params[i] != 0 {
            self.params[i]
        } else {
            default
        }
    }

    fn csi(&mut self, final_byte: u8) {
        match final_byte {
            b'm' => self.sgr(),
            b'H' | b'f' => {
                let r = self.param(0, 1).clamp(1, self.rows as i32) as usize - 1;
                let c = self.param(1, 1).clamp(1, self.cols as i32) as usize - 1;
                self.row = r;
                self.col = c;
            }
            b'A' => {
                let n = self.param(0, 1).max(0) as usize;
                self.row = self.row.saturating_sub(n).max(self.top);
            }
            b'B' => {
                let n = self.param(0, 1).max(0) as usize;
                self.row = (self.row + n).min(self.bottom);
            }
            b'C' => {
                let n = self.param(0, 1).max(0) as usize;
                self.col = (self.col + n).min(self.cols - 1);
            }
            b'D' => {
                let n = self.param(0, 1).max(0) as usize;
                self.col = self.col.saturating_sub(n);
            }
            b'E' => {
                let n = self.param(0, 1).max(0) as usize;
                self.row = (self.row + n).min(self.bottom);
                self.col = 0;
            }
            b'F' => {
                let n = self.param(0, 1).max(0) as usize;
                self.row = self.row.saturating_sub(n).max(self.top);
                self.col = 0;
            }
            b'G' => {
                let c = self.param(0, 1).clamp(1, self.cols as i32) as usize - 1;
                self.col = c;
            }
            b'd' => {
                let r = self.param(0, 1).clamp(1, self.rows as i32) as usize - 1;
                self.row = r;
            }
            b'J' => {
                let mode = self.param(0, 0);
                match mode {
                    0 => {
                        self.erase_cells(self.row, self.col, self.cols);
                        for r in self.row + 1..self.rows {
                            self.erase_cells(r, 0, self.cols);
                        }
                    }
                    1 => {
                        for r in 0..self.row {
                            self.erase_cells(r, 0, self.cols);
                        }
                        self.erase_cells(self.row, 0, self.col + 1);
                    }
                    _ => self.clear_screen(),
                }
            }
            b'K' => {
                let mode = self.param(0, 0);
                match mode {
                    0 => self.erase_cells(self.row, self.col, self.cols),
                    1 => self.erase_cells(self.row, 0, self.col + 1),
                    _ => self.erase_cells(self.row, 0, self.cols),
                }
            }
            b'L' => {
                let n = self.param(0, 1).max(1) as usize;
                for _ in 0..n {
                    let b = self.blank_line();
                    if self.row < self.screen.len() {
                        self.screen.insert(self.row, b);
                        if self.screen.len() > self.rows {
                            self.screen.pop();
                        }
                    }
                }
            }
            b'M' => {
                let n = self.param(0, 1).max(1) as usize;
                for _ in 0..n {
                    if self.row < self.screen.len() {
                        self.screen.remove(self.row);
                        let b = self.blank_line();
                        self.screen.push(b);
                    }
                }
            }
            b'P' => {
                let n = self.param(0, 1).max(1) as usize;
                let line = &mut self.screen[self.row];
                for _ in 0..n {
                    if self.col < line.len() {
                        line.remove(self.col);
                        let c = Cell { cp: ' ' as u32, fg: DEFAULT_FG, bg: self.bg, attr: 0 };
                        line.push(c);
                    }
                }
            }
            b'@' => {
                let n = self.param(0, 1).max(1) as usize;
                let line = &mut self.screen[self.row];
                for _ in 0..n {
                    if self.col <= line.len() {
                        let c = Cell { cp: ' ' as u32, fg: DEFAULT_FG, bg: self.bg, attr: 0 };
                        line.insert(self.col, c);
                        line.truncate(self.cols);
                    }
                }
            }
            b'S' => {
                let n = self.param(0, 1).max(1) as usize;
                self.scroll_up(n);
            }
            b'T' => {
                let n = self.param(0, 1).max(1) as usize;
                self.scroll_down(n);
            }
            b'r' => {
                let top = self.param(0, 1).clamp(1, self.rows as i32) as usize - 1;
                let bottom = self.param(1, self.rows as i32).clamp(1, self.rows as i32) as usize - 1;
                if top < bottom {
                    self.top = top;
                    self.bottom = bottom;
                    self.row = top;
                    self.col = 0;
                }
            }
            b'h' | b'l' => {
                let on = final_byte == b'h';
                for i in 0..self.nparams {
                    match self.params[i] {
                        25 => self.cursor_visible = on,
                        1049 | 1047 => {
                            if on {
                                if self.saved.is_none() {
                                    self.saved = Some((self.screen.clone(), self.row, self.col));
                                    self.clear_screen();
                                    self.row = 0;
                                    self.col = 0;
                                }
                            } else if let Some((screen, row, col)) = self.saved.take() {
                                self.screen = screen;
                                self.row = row.min(self.rows - 1);
                                self.col = col.min(self.cols - 1);
                            }
                        }
                        _ => {}
                    }
                }
            }
            _ => {}
        }
        self.version = self.version.wrapping_add(1);
    }

    pub fn feed(&mut self, data: &[u8]) {
        for &b in data {
            self.step(b);
        }
        self.version = self.version.wrapping_add(1);
    }

    fn step(&mut self, b: u8) {
        // UTF-8 continuation first: a byte inside a multi byte character is
        // never a control sequence.
        if self.utf8_need > 0 {
            if b & 0xC0 == 0x80 {
                if self.utf8_len < 4 {
                    self.utf8[self.utf8_len] = b;
                    self.utf8_len += 1;
                }
                if self.utf8_len == self.utf8_need {
                    let cp = std::str::from_utf8(&self.utf8[..self.utf8_len])
                        .ok()
                        .and_then(|s| s.chars().next());
                    self.utf8_need = 0;
                    self.utf8_len = 0;
                    if let Some(c) = cp {
                        self.put(c);
                    }
                }
                return;
            }
            self.utf8_need = 0;
            self.utf8_len = 0;
        }

        match self.state {
            State::Osc => {
                if b == 0x07 {
                    self.state = State::Ground;
                } else if b == 0x1b {
                    self.state = State::OscEsc;
                }
                return;
            }
            State::OscEsc => {
                self.state = if b == b'\\' { State::Ground } else { State::Osc };
                return;
            }
            State::Escape => {
                self.state = State::Ground;
                match b {
                    b'[' => {
                        self.state = State::Csi;
                        self.nparams = 0;
                        self.private = false;
                        self.params = [0; 16];
                    }
                    b']' => self.state = State::Osc,
                    _ => {}
                }
                return;
            }
            State::Csi => {
                match b {
                    b'0'..=b'9' => {
                        if self.nparams == 0 {
                            self.nparams = 1;
                            self.params[0] = 0;
                        }
                        let k = self.nparams - 1;
                        let v = self.params[k].saturating_mul(10) + (b - b'0') as i32;
                        self.params[k] = v.min(100000);
                    }
                    b';' => {
                        if self.nparams < self.params.len() {
                            self.nparams += 1;
                            self.params[self.nparams - 1] = 0;
                        }
                    }
                    b'?' => self.private = true,
                    b' ' | b'>' | b'<' | b'=' => {}
                    0x40..=0x7e => {
                        self.state = State::Ground;
                        let f = b;
                        self.csi(f);
                    }
                    _ => {}
                }
                return;
            }
            State::Ground => {}
        }

        match b {
            0x1b => self.state = State::Escape,
            b'\r' => self.col = 0,
            b'\n' => self.index(),
            b'\x08' => self.col = self.col.saturating_sub(1),
            b'\t' => {
                let next = ((self.col / 8) + 1) * 8;
                self.col = next.min(self.cols - 1);
            }
            0x07 => {}
            0x00..=0x1f => {}
            0x7f => {}
            0x20..=0x7e => self.put(b as char),
            _ => {
                let need = if b & 0xE0 == 0xC0 {
                    2
                } else if b & 0xF0 == 0xE0 {
                    3
                } else if b & 0xF8 == 0xF0 {
                    4
                } else {
                    1
                };
                self.utf8[0] = b;
                self.utf8_len = 1;
                self.utf8_need = need;
                if need == 1 {
                    self.utf8_need = 0;
                    self.utf8_len = 0;
                }
            }
        }
    }

    /// Serialize `count` lines starting at absolute line `first`.
    ///
    /// Layout: per line `u16 runCount, u16 cellCount`, then per run
    /// `u16 cells, u32 fg, u32 bg, u16 attr, u16 byteLen, utf8 bytes`.
    pub fn render(&self, first: usize, count: usize) -> Vec<u8> {
        let total = self.total_lines();
        let start = first.min(total);
        let end = (first + count).min(total);
        let mut out: Vec<u8> = Vec::with_capacity((end - start) * 64);
        for i in start..end {
            let line = self.line_at(i);
            let mut runs: Vec<(usize, u32, u32, u8, String)> = Vec::new();
            for cell in line.iter() {
                if cell.attr & ATTR_WIDE != 0 {
                    continue;
                }
                let (mut fg, mut bg) = (cell.fg, cell.bg);
                if cell.attr & ATTR_REVERSE != 0 {
                    std::mem::swap(&mut fg, &mut bg);
                }
                let ch = char::from_u32(cell.cp).unwrap_or(' ');
                match runs.last_mut() {
                    Some(run) if run.1 == fg && run.2 == bg && run.3 == cell.attr => {
                        run.0 += 1;
                        if !(run.3 & ATTR_WIDE != 0) {
                            run.4.push(ch);
                        }
                    }
                    _ => runs.push((1, fg, bg, cell.attr, ch.to_string())),
                }
            }
            let at = out.len();
            out.extend_from_slice(&[0, 0, 0, 0]);
            for (cells, fg, bg, attr, text) in &runs {
                out.extend_from_slice(&(*cells as u16).to_le_bytes());
                out.extend_from_slice(&fg.to_le_bytes());
                out.extend_from_slice(&bg.to_le_bytes());
                out.extend_from_slice(&(*attr as u16).to_le_bytes());
                out.extend_from_slice(&(text.len() as u16).to_le_bytes());
                out.extend_from_slice(text.as_bytes());
            }
            let runs_n = (runs.len() as u16).to_le_bytes();
            let cells_n = (line.len() as u16).to_le_bytes();
            out[at] = runs_n[0];
            out[at + 1] = runs_n[1];
            out[at + 2] = cells_n[0];
            out[at + 3] = cells_n[1];
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text(t: &Terminal, line: usize) -> String {
        let l = t.line_at(line);
        l.iter()
            .filter(|c| c.attr & ATTR_WIDE == 0)
            .map(|c| char::from_u32(c.cp).unwrap_or(' '))
            .collect::<String>()
            .trim_end()
            .to_string()
    }

    #[test]
    fn plain_text_and_carriage_return() {
        let mut t = Terminal::new(20, 4, 10);
        t.feed(b"hello");
        assert_eq!(text(&t, 0), "hello");
        t.feed(b"\rworld");
        assert_eq!(text(&t, 0), "world");
        assert_eq!(t.col, 5);
    }

    #[test]
    fn newline_scrolls_into_history_at_the_bottom() {
        let mut t = Terminal::new(10, 2, 10);
        t.feed(b"a\r\nb\r\nc");
        // two rows: 'b' and 'c', 'a' is history.
        assert_eq!(t.total_lines(), 3);
        assert_eq!(text(&t, 0), "a");
        assert_eq!(text(&t, 1), "b");
        assert_eq!(text(&t, 2), "c");
    }

    #[test]
    fn history_is_bounded() {
        let mut t = Terminal::new(10, 2, 3);
        for i in 0..20 {
            t.feed(format!("line{i}\r\n").as_bytes());
        }
        assert!(t.history.len() <= 3);
    }

    #[test]
    fn sgr_colors_and_reset() {
        let mut t = Terminal::new(20, 2, 0);
        t.feed(b"\x1b[31mred");
        let red = t.line_at(0)[0];
        assert_eq!(red.fg, 0xCD0000);
        t.feed(b"\x1b[0mplain");
        let plain = t.line_at(0)[8];
        assert_eq!(plain.fg, DEFAULT_FG);
    }

    #[test]
    fn truecolor_and_256_colors() {
        let mut t = Terminal::new(20, 2, 0);
        t.feed(b"\x1b[38;2;1;2;3mx");
        assert_eq!(t.line_at(0)[0].fg, 0x010203);
        t.feed(b"\x1b[48;5;232mx");
        assert_eq!(t.line_at(0)[1].bg, 0x080808);
    }

    #[test]
    fn cursor_positioning_and_erase() {
        let mut t = Terminal::new(10, 4, 0);
        t.feed(b"abcdef\x1b[2;3HX");
        assert_eq!(text(&t, 1), "  X");
        t.feed(b"\x1b[2K");
        assert_eq!(text(&t, 1), "");
    }

    #[test]
    fn erase_display_modes() {
        let mut t = Terminal::new(10, 3, 0);
        t.feed(b"aaa\r\nbbb\r\nccc");
        t.feed(b"\x1b[2;2H\x1b[J");
        assert_eq!(text(&t, 0), "aaa");
        assert_eq!(text(&t, 1), "b");
        assert_eq!(text(&t, 2), "");
        t.feed(b"\x1b[2J");
        assert_eq!(text(&t, 0), "");
    }

    #[test]
    fn wrapping_and_wide_characters() {
        let mut t = Terminal::new(8, 3, 0);
        t.feed("中文中文".as_bytes());
        assert_eq!(t.col, 8);
        assert_eq!(text(&t, 0), "中文中文");
        t.feed(b"x");
        assert_eq!(text(&t, 1), "x");
    }

    #[test]
    fn utf8_split_across_feeds() {
        let mut t = Terminal::new(10, 2, 0);
        let bytes = "é".as_bytes();
        t.feed(&bytes[..1]);
        t.feed(&bytes[1..]);
        assert_eq!(text(&t, 0), "é");
    }

    #[test]
    fn alternate_screen_restores_the_previous_lines() {
        let mut t = Terminal::new(10, 2, 0);
        t.feed(b"main");
        t.feed(b"\x1b[?1049h");
        t.feed(b"alt");
        assert_eq!(text(&t, 0), "alt");
        t.feed(b"\x1b[?1049l");
        assert_eq!(text(&t, 0), "main");
    }

    #[test]
    fn scroll_region_keeps_the_lines_above() {
        let mut t = Terminal::new(10, 4, 0);
        t.feed(b"top\r\n1\r\n2\r\n3");
        t.feed(b"\x1b[2;4r");
        t.feed(b"\x1b[4;1H\n");
        assert_eq!(text(&t, 0), "top");
        assert_eq!(text(&t, 3), "");
    }

    #[test]
    fn resize_keeps_text_and_cursor_inside() {
        let mut t = Terminal::new(10, 3, 10);
        t.feed(b"one\r\ntwo\r\nthree");
        t.resize(20, 5);
        assert_eq!(text(&t, 0), "one");
        assert!(t.row < 5 && t.col <= 20);
        t.resize(5, 2);
        assert!(t.row < 2 && t.col < 8);
    }

    #[test]
    fn render_reports_runs_that_cover_the_line() {
        let mut t = Terminal::new(8, 2, 0);
        t.feed(b"\x1b[31mab\x1b[0mcd");
        let out = t.render(0, 1);
        let runs = u16::from_le_bytes([out[0], out[1]]) as usize;
        let cells = u16::from_le_bytes([out[2], out[3]]) as usize;
        assert_eq!(cells, 8);
        assert_eq!(runs, 2);
        // first run: two cells of red
        let run_cells = u16::from_le_bytes([out[4], out[5]]) as usize;
        assert_eq!(run_cells, 2);
        let fg = u32::from_le_bytes([out[6], out[7], out[8], out[9]]);
        assert_eq!(fg, 0xCD0000);
    }

    #[test]
    fn render_bounds_are_clamped() {
        let mut t = Terminal::new(4, 2, 0);
        t.feed(b"a\r\nb\r\nc");
        assert!(t.render(100, 10).is_empty());
        assert!(!t.render(0, 100).is_empty());
    }

    #[test]
    fn osc_titles_are_swallowed() {
        let mut t = Terminal::new(10, 2, 0);
        t.feed(b"\x1b]0;title\x07ok");
        assert_eq!(text(&t, 0), "ok");
    }

    #[test]
    fn device_status_is_ignored_without_hanging() {
        let mut t = Terminal::new(10, 2, 0);
        t.feed(b"\x1b[6nstream");
        assert_eq!(text(&t, 0), "stream");
    }
}
