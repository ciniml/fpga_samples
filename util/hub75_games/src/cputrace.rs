// The CPU trace demo shown next to the panels (riscv-veryl, branch
// cpu_trace): Linux on a home-made RISC-V in a Tang Primer 20K sends every
// instruction it retires over one differential pair, and a Tang Primer 25K
// decodes them and shows what the CPU is doing on HDMI. Seven slides of
// 15 s each.
//
// 0. the title and the chapters
// 1. the system: 20K (RISC-V + Linux → RVT → 8b10b) → one pair → 25K
//    (EasyCDR → decode / statistics → display CPU → HDMI)
// 2. RVT: about a byte an instruction, a packet stream
// 3. the link: 742.5 Mbit/s 8b10b, no clock wire, 4-phase oversampling
// 4. decoding on the 25K: the instructions coming in, the rates
// 5. what the screen shows: MIPS, the mix by privilege, traps, hotspots
// 6. the bug it found: a corrupted instruction word (a DDR3 read timing)
//
// Numbers from riscv-veryl doc/cpu_trace.md (hardware results of 2026-11-16
// to 11-18). The instructions on slide 4 are from a kernel trace there.
use crate::audio::{self, Bell};
use crate::explain::{fill, frame, header, line_in, CYAN, DIM, FADE, GOLD, WHITE};
use crate::fx::{new_buf, noise, smooth, to_canvas, Col};
use crate::gfx::Canvas;
use crate::input::{Input, Key};
use crate::jp::{self, Font};

const SLIDE: u64 = 900;
const SLIDES: u64 = 7;
const GREEN: Col = [0.45, 1.0, 0.5];
const PINK: Col = [1.0, 0.45, 0.8];
const LINE: Col = [0.25, 0.3, 0.45];

fn sc(c: Col, k: f32) -> Col {
    [c[0] * k, c[1] * k, c[2] * k]
}

/// a box with a label, fading in at `at`
fn block(buf: &mut [Col], t: u64, at: u64, x: i32, y: i32, w: i32, h: i32, s: &str, c: Col) {
    let k = smooth(at as f32, at as f32 + 20.0, t as f32);
    if k <= 0.0 {
        return;
    }
    fill(buf, x + 1, y + 1, w - 2, h - 2, sc(c, 0.12 * k));
    frame(buf, x, y, w, h, sc(c, k));
    let tw = jp::width(Font::S12, s);
    jp::draw(buf, Font::S12, s, x + (w - tw) / 2, y + (h - 12) / 2, sc(WHITE, k));
}

/// a down arrow between boxes with dots running along it
fn flow(buf: &mut [Col], t: u64, at: u64, tick: u64, x: i32, y0: i32, y1: i32, c: Col) {
    let k = smooth(at as f32, at as f32 + 20.0, t as f32);
    if k <= 0.0 {
        return;
    }
    fill(buf, x, y0, 1, y1 - y0, sc(LINE, k));
    let n = (y1 - y0).max(1);
    let y = y0 + ((tick / 2) as i32 % n);
    fill(buf, x - 1, y, 3, 2, sc(c, k));
}

/// a labelled bar: `v` of `max`, growing from `at`
fn bar(buf: &mut [Col], t: u64, at: u64, y: i32, name: &str, v: f32, max: f32, text: &str, c: Col) {
    let k = smooth(at as f32, at as f32 + 20.0, t as f32);
    if k <= 0.0 {
        return;
    }
    jp::draw(buf, Font::S12, name, 2, y, sc(DIM, k));
    let tw = jp::width(Font::S12, text);
    jp::draw(buf, Font::S12, text, 126 - tw, y, sc(WHITE, k));
    frame(buf, 2, y + 14, 124, 7, sc(LINE, k));
    let g = smooth(at as f32 + 10.0, at as f32 + 60.0, t as f32);
    let w = (v / max * 122.0 * g) as i32;
    fill(buf, 3, y + 15, w.max(1), 5, sc(c, k));
}

/// a small hash (0..1)
fn hash(i: u64) -> f32 {
    let mut h = (i as u32).wrapping_mul(0x9e37_79b9);
    h = (h ^ (h >> 15)).wrapping_mul(0x2c1b_3c6d);
    (h ^ (h >> 12)) as f32 / u32::MAX as f32
}

/// RVT packet `i` of an endless made-up stream: mostly INST, a JUMP now
/// and then, rarely a TRAP, a SYNC every 32
fn packet(i: u64) -> (&'static str, Col) {
    let r = hash(i);
    if i % 32 == 0 {
        ("S", GREEN)
    } else if r < 0.03 {
        ("T", PINK)
    } else if r < 0.2 {
        ("J", GOLD)
    } else {
        ("I", CYAN)
    }
}

/// kernel instructions as the 25K shows them (from a trace: S mode)
const INSNS: [&str; 15] = [
    "c00351d6 c.lw",
    "c00351d8 c.lw",
    "c00351da c.lw",
    "c00351dc add",
    "c00351e0 sltu",
    "c00351e4 c.add",
    "c00351e6 c.add",
    "c00351e8 c.sw",
    "c00351ea c.sw",
    "c00351ec c.sw",
    "c00351ee c.sw",
    "c00351f0 li",
    "c00351f4 c.mv",
    "c00351f6 c.mv",
    "c00351f8 bne",
];

pub struct CpuTrace {
    pub(crate) t: u64,
    tick: u64,
}

impl CpuTrace {
    pub fn new(_seed: u64, _hi: u64) -> CpuTrace {
        CpuTrace { t: 0, tick: 0 }
    }

    fn slide(&self) -> u64 {
        self.t / SLIDE
    }

    fn title(&self, buf: &mut [Col], t: u64) {
        let tk = self.tick as f32;
        let k = smooth(10.0, 40.0, t as f32);
        jp::glow_text(buf, &[(Font::B16, "CPUトレース", 18)], |_, _| sc(GOLD, k), sc([0.4, 0.25, 0.0], k));
        line_in(buf, t, 40, Font::S12, "自作RISC-Vの", 42, CYAN);
        line_in(buf, t, 60, Font::S12, "全命令を見える化", 56, WHITE);
        let ch = ["① 構成", "② トレース形式", "③ 差動1ペア", "④ 25Kで解読", "⑤ 見えるもの", "⑥ バグ発見"];
        for (i, s) in ch.iter().enumerate() {
            let at = 120 + i as u64 * 30;
            line_in(buf, t, at, Font::S12, s, 80 + i as i32 * 15, if i % 2 == 0 { WHITE } else { DIM });
        }
        if t > 330 {
            let i = ((t - 330) / 40) % 6;
            let y = 80 + i as i32 * 15;
            fill(buf, 0, y + 2, 2, 9, sc(GOLD, 0.6 + 0.4 * (tk * 0.2).sin().abs()));
        }
        line_in(buf, t, 360, Font::S12, "となりで動作中", 176, DIM);
    }

    fn system(&self, buf: &mut [Col], t: u64) {
        header(buf, "① 構成");
        let tk = self.tick;
        // the sender
        let k = smooth(20.0, 40.0, t as f32);
        if k > 0.0 {
            frame(buf, 4, 27, 120, 67, sc(GOLD, k * 0.8));
            jp::draw(buf, Font::S12, "20K 送信", 7, 28, sc(GOLD, k));
        }
        block(buf, t, 40, 14, 42, 100, 15, "RISC-V+Linux", CYAN);
        flow(buf, t, 60, tk, 64, 57, 60, CYAN);
        block(buf, t, 70, 14, 60, 100, 15, "RVTエンコーダ", GREEN);
        flow(buf, t, 90, tk, 64, 75, 77, GREEN);
        block(buf, t, 100, 14, 77, 100, 15, "8b10b 送信", GREEN);
        // the cable
        flow(buf, t, 130, tk, 64, 94, 110, PINK);
        let kc = smooth(130.0, 150.0, t as f32);
        if kc > 0.0 {
            jp::draw(buf, Font::S12, "差動1ペア", 70, 96, sc(PINK, kc));
        }
        // the receiver
        let k = smooth(160.0, 180.0, t as f32);
        if k > 0.0 {
            frame(buf, 4, 110, 120, 74, sc(GOLD, k * 0.8));
            jp::draw(buf, Font::S12, "25K 受信", 7, 111, sc(GOLD, k));
        }
        block(buf, t, 180, 14, 124, 100, 15, "EasyCDR", PINK);
        flow(buf, t, 200, tk, 64, 139, 141, CYAN);
        block(buf, t, 210, 14, 141, 100, 15, "解読・統計", CYAN);
        flow(buf, t, 230, tk, 64, 156, 158, GOLD);
        block(buf, t, 240, 14, 158, 100, 15, "表示CPU→HDMI", GOLD);
    }

    fn rvt(&self, buf: &mut [Col], t: u64) {
        header(buf, "② RVT形式");
        line_in(buf, t, 20, Font::S12, "1命令 約1バイト", 28, WHITE);
        bar(buf, t, 60, 44, "PC+命令語", 8.0, 8.0, "8B", DIM);
        bar(buf, t, 100, 68, "命令語のみ", 4.0, 8.0, "4B", DIM);
        bar(buf, t, 140, 92, "RVT", 1.0, 8.0, "約1B", GREEN);
        // the stream scrolling by, a cell a packet
        let k = smooth(240.0, 260.0, t as f32);
        if k > 0.0 {
            let pos = self.tick / 2;
            let sh = (pos % 8) as i32;
            for j in 0..18u64 {
                let i = pos / 8 + j;
                let (s, c) = packet(i);
                let x = 128 - (j as i32 * 8 - sh) - 8;
                fill(buf, x, 120, 7, 13, sc(c, 0.3 * k));
                jp::draw(buf, Font::S12, s, x, 121, sc(c, k));
            }
        }
        line_in(buf, t, 300, Font::S12, "I 命令  J 飛び先", 140, WHITE);
        line_in(buf, t, 320, Font::S12, "T 例外  S 同期", 154, WHITE);
        line_in(buf, t, 420, Font::S12, "PCは飛んだ時だけ", 174, DIM);
    }

    fn link(&self, buf: &mut [Col], t: u64) {
        header(buf, "③ 差動1ペア");
        line_in(buf, t, 20, Font::B16, "742.5Mbps", 28, GOLD);
        line_in(buf, t, 40, Font::S12, "8b10b 1レーン", 48, WHITE);
        // P and N, a bit every 4 pixels; a comma every 40 bits in gold
        let k = smooth(80.0, 100.0, t as f32);
        if k > 0.0 {
            jp::draw(buf, Font::S12, "P", 2, 66, sc(DIM, k));
            jp::draw(buf, Font::S12, "N", 2, 84, sc(DIM, k));
            let pos = self.tick / 2;
            let bit = |b: u64| if b % 40 < 10 { [0, 0, 1, 1, 1, 1, 1, 0, 1, 0][(b % 40) as usize] == 1 } else { hash(b) < 0.5 };
            let mut prev = bit(pos);
            for x in 12..126 {
                let b = pos + (x - 12) as u64 / 4;
                let v = bit(b);
                let c = if b % 40 < 10 { GOLD } else { CYAN };
                let (yp, yn) = if v { (66, 94) } else { (76, 84) };
                fill(buf, x, yp, 1, 1, sc(c, k));
                fill(buf, x, yn, 1, 1, sc(c, k * 0.6));
                if v != prev {
                    fill(buf, x, 66, 1, 11, sc(c, k));
                    fill(buf, x, 84, 1, 11, sc(c, k * 0.6));
                }
                prev = v;
            }
        }
        line_in(buf, t, 200, Font::S12, "クロック線なし", 104, CYAN);
        line_in(buf, t, 220, Font::S12, "受信側で復元 (CDR)", 118, CYAN);
        line_in(buf, t, 320, Font::S12, "371MHz 4相で", 136, WHITE);
        line_in(buf, t, 340, Font::S12, "オーバーサンプル", 150, WHITE);
        line_in(buf, t, 440, Font::S12, "USB-Cケーブルで", 170, DIM);
    }

    fn decode(&self, buf: &mut [Col], t: u64) {
        header(buf, "④ 25Kで解読");
        // the newest instruction at the bottom, a line every 12 ticks
        let k = smooth(20.0, 40.0, t as f32);
        if k > 0.0 {
            let n = self.tick / 12;
            for j in 0..6u64 {
                let i = (n + j) as usize % INSNS.len();
                let y = 28 + j as i32 * 12;
                let kk = if j == 5 { 1.0 } else { 0.5 + j as f32 * 0.08 };
                jp::draw(buf, Font::S12, "S", 2, y, sc(CYAN, k * kk));
                jp::draw(buf, Font::S12, INSNS[i], 14, y, sc(WHITE, k * kk));
            }
        }
        line_in(buf, t, 200, Font::S12, "ハードウェアで", 108, WHITE);
        line_in(buf, t, 220, Font::S12, "毎秒約500万命令", 122, GOLD);
        line_in(buf, t, 260, Font::S12, "復号率 100%", 136, CYAN);
        line_in(buf, t, 380, Font::S12, "描画も自作RISC-V", 158, WHITE);
        line_in(buf, t, 400, Font::S12, "RV32IMC 50MHz", 172, DIM);
    }

    fn screen(&self, buf: &mut [Col], t: u64) {
        header(buf, "⑤ 見えるもの");
        let tk = self.tick as f32;
        // the MIPS graph, scrolling: about 5, with bursts
        let k = smooth(20.0, 40.0, t as f32);
        if k > 0.0 {
            jp::draw(buf, Font::S12, "MIPS 60秒", 2, 26, sc(DIM, k));
            fill(buf, 2, 70, 124, 1, sc(LINE, k));
            for x in 0..124 {
                let s = (x as f32 + tk * 0.25) * 0.15;
                let v = 5.0 + 2.0 * noise(s, 3) + 6.0 * noise(s * 0.3, 7).max(0.0);
                let h = (v * 2.2) as i32;
                fill(buf, 2 + x, 70 - h, 1, h, sc(GREEN, 0.7 * k));
            }
        }
        // the mix by privilege, going between idle (S) and load (U + S)
        let k = smooth(120.0, 140.0, t as f32);
        if k > 0.0 {
            jp::draw(buf, Font::S12, "命令ミックス", 2, 76, sc(DIM, k));
            let load = 0.5 + 0.5 * (tk * 0.01).sin();
            let shares = [(GREEN, "U", 0.34 * load), (CYAN, "S", 0.999 - 0.359 * load), (PINK, "M", 0.01 + 0.01 * load)];
            for (i, (c, s, v)) in shares.iter().enumerate() {
                let y = 90 + i as i32 * 12;
                jp::draw(buf, Font::S12, s, 2, y, sc(*c, k));
                fill(buf, 12, y + 2, ((v * 112.0) as i32).max(1), 8, sc(*c, 0.8 * k));
            }
        }
        // the traps going by
        let k = smooth(240.0, 260.0, t as f32);
        if k > 0.0 {
            jp::draw(buf, Font::S12, "トラップ", 2, 128, sc(DIM, k));
            let names = ["タイマ割込", "ecall", "ページフォルト", "ecall"];
            let s = names[(self.tick / 50) as usize % names.len()];
            jp::draw(buf, Font::S12, s, 14, 142, sc(PINK, k));
        }
        // the hotspots: a heat strip over the addresses
        let k = smooth(360.0, 380.0, t as f32);
        if k > 0.0 {
            jp::draw(buf, Font::S12, "ホットスポット", 2, 160, sc(DIM, k));
            for x in 0..124 {
                let h = (0.5 + 0.5 * noise(x as f32 * 0.2 + tk * 0.002, 11)).powi(2) * 1.5 + 0.08;
                let c = [h.min(1.0), (h - 0.3).clamp(0.0, 1.0), (h - 0.8).clamp(0.0, 1.0) * 2.0];
                fill(buf, 2 + x, 176, 1, 8, sc(c, k));
            }
        }
    }

    fn bug(&self, buf: &mut [Col], t: u64) {
        header(buf, "⑥ バグ発見");
        line_in(buf, t, 20, Font::S12, "Linuxが実機で", 28, WHITE);
        line_in(buf, t, 30, Font::S12, "だけ落ちる", 42, WHITE);
        line_in(buf, t, 100, Font::S12, "落ちる直前の命令を", 60, CYAN);
        line_in(buf, t, 110, Font::S12, "トリガで捕獲", 74, CYAN);
        // the word that should be, and the word that ran
        let k = smooth(200.0, 220.0, t as f32);
        if k > 0.0 {
            jp::draw(buf, Font::S12, "正", 10, 94, sc(GREEN, k));
            jp::draw(buf, Font::S12, "07000793", 34, 94, sc(WHITE, k));
            jp::draw(buf, Font::S12, "li a5,112", 34, 106, sc(DIM, k));
        }
        let k = smooth(260.0, 280.0, t as f32);
        if k > 0.0 {
            jp::draw(buf, Font::S12, "実", 10, 122, sc(PINK, k));
            let blink = (self.tick / 15) % 2 == 0;
            for (i, ch) in "07030793".chars().enumerate() {
                let c = if i == 3 { if blink { PINK } else { sc(PINK, 0.3) } } else { WHITE };
                jp::draw(buf, Font::S12, &ch.to_string(), 34 + i as i32 * 6, 122, sc(c, k));
            }
            jp::draw(buf, Font::S12, "addi a5,t1,112", 34, 134, sc(DIM, k));
        }
        line_in(buf, t, 380, Font::S12, "命令語が化けていた", 150, GOLD);
        line_in(buf, t, 460, Font::S12, "原因はDDR3読出", 164, WHITE);
        line_in(buf, t, 540, Font::S12, "修正後 6/6 起動", 178, GREEN);
    }
}

impl crate::Game for CpuTrace {
    fn step(&mut self, inp: Option<&mut Input>) {
        let next = match inp {
            Some(i) => i.take(Key::Space) | i.take(Key::Start),
            None => false,
        };
        self.tick += 1;
        let st = self.t % SLIDE;
        if next && st < SLIDE - FADE {
            self.t += SLIDE - FADE - st;
        }
        self.t = (self.t + 1) % (SLIDE * SLIDES);
        if self.t % SLIDE == 1 {
            audio::play(Bell::new(880.0, 0.05, 0.6));
            audio::play(Bell::new(1318.5, 0.04, 0.6).after(0.1));
        }
    }
    fn draw(&self, c: &mut Canvas) {
        let mut buf = new_buf();
        let t = self.t % SLIDE;
        match self.slide() {
            0 => self.title(&mut buf, t),
            1 => self.system(&mut buf, t),
            2 => self.rvt(&mut buf, t),
            3 => self.link(&mut buf, t),
            4 => self.decode(&mut buf, t),
            5 => self.screen(&mut buf, t),
            _ => self.bug(&mut buf, t),
        }
        let fade = (t.min(SLIDE - t) as f32 / FADE as f32).min(1.0);
        to_canvas(&buf, c, fade, 1.4);
    }
    fn status(&self) -> String {
        let names = ["title", "system", "rvt", "link", "decode", "screen", "bug"];
        format!("slide {}", names[self.slide() as usize])
    }
    fn hi(&self) -> u64 {
        0
    }
    fn needs_keys(&self) -> bool {
        false
    }
    fn sound(&self) -> bool {
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::gfx::{H, W};
    use crate::Game;

    /// every slide draws (HUB75_SNAP=dir: near the end of each, as PPM files)
    #[test]
    fn slides() {
        let mut d = CpuTrace::new(1, 0);
        for s in 0..SLIDES {
            while d.t != s * SLIDE + SLIDE - FADE - 1 {
                d.step(None);
            }
            let mut c = Canvas::new();
            d.draw(&mut c);
            if let Some(dir) = std::env::var_os("HUB75_SNAP") {
                let mut f = Vec::from(format!("P6\n{} {}\n255\n", W, H).as_bytes());
                c.px.iter().for_each(|p| f.extend_from_slice(p));
                std::fs::write(std::path::Path::new(&dir).join(format!("cputrace{}.ppm", s)), f).unwrap();
            }
        }
    }
}
