// Games for the HUB75 panels of eda/ethernet_hub75 (DK_LED-RXCARD): each
// runs here at 60 ticks a second, draws 128x192 (2 x 3 panels of 64x64)
// and sends it over UDP into the top-left corner of the display (256x256
// for the 16-panel build, --frame 128x192 for the 6-panel build). Keys come
// from the terminal (input.rs); --auto lets a bot play (attract mode).
pub mod aquarium;
pub mod arcade;
pub mod audio;
pub mod aurora;
pub mod blocks;
pub mod bricks;
pub mod clock;
pub mod fireworks;
pub mod fountain;
pub mod fractal;
pub mod bento;
pub mod cputrace;
pub mod etbooth;
pub mod explain;
pub mod expo;
pub mod fireflies;
pub mod flame;
pub mod fx;
pub mod gamepad;
pub mod gfx;
pub mod hourglass;
pub mod input;
pub mod lavalamp;
pub mod invaders;
pub mod jp;
pub mod jpfont;
pub mod life;
pub mod matrix;
pub mod net;
pub mod showcase;
pub mod stg;
pub mod storm;
pub mod techdeep;
pub mod waterfall;

/// xorshift64 (games need no more)
pub struct Rng(pub u64);
impl Rng {
    pub fn new(seed: u64) -> Rng {
        Rng(seed | 1)
    }
    pub fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }
    /// 0 <= f < 1
    pub fn f(&mut self) -> f32 {
        (self.next() >> 40) as f32 / (1u64 << 24) as f32
    }
    pub fn range(&mut self, a: f32, b: f32) -> f32 {
        a + (b - a) * self.f()
    }
    pub fn chance(&mut self, p: f32) -> bool {
        self.f() < p
    }
}

/// play time of the timed games (blocks, bricks): 3 minutes of ticks; the
/// shooters are paced to about the same length by their stage counts
pub const TIME_LIMIT: i32 = 180 * 60;

/// ticks (60 a second) as "m:ss", rounded up
pub fn mmss(ticks: i32) -> String {
    let s = (ticks.max(0) + 59) / 60;
    format!("{}:{:02}", s / 60, s % 60)
}

use clap::Parser;
use std::io::{IsTerminal, Write};
use std::time::{Duration, Instant};

pub trait Game {
    /// one tick; `inp` is None when the bot plays
    fn step(&mut self, inp: Option<&mut input::Input>);
    fn draw(&self, c: &mut gfx::Canvas);
    /// one line for the terminal
    fn status(&self) -> String;
    fn hi(&self) -> u64;
    /// false for the demos (they run without a terminal, no --auto needed)
    fn needs_keys(&self) -> bool {
        true
    }
    /// true for the demos with sound (the board's audio, UDP port 10002)
    fn sound(&self) -> bool {
        false
    }
    /// games: the game-over screen is showing (the arcade goes back to the
    /// demos a while after)
    fn over(&self) -> bool {
        false
    }
}

#[derive(Parser)]
pub struct Cli {
    /// board address
    #[arg(long, default_value = "192.168.10.2:10004")]
    dest: String,
    /// local address (the PC's port on the panel network)
    #[arg(long, default_value = "192.168.10.1:0")]
    bind: String,
    /// only the emulator on this PC (hub75emu): --dest 127.0.0.1:10004 --bind 127.0.0.1:0
    #[arg(long)]
    emu: bool,
    /// also send everything (video, colour tables, sound) to an emulator
    /// there, HOST[:PORT] (port 10004; may be given more than once). With
    /// the board: the board paces, the copies are not answered
    #[arg(long, value_name = "HOST[:PORT]")]
    mirror: Vec<String>,
    /// take the keys of an emulator's page (UDP 10006) also without --emu /
    /// --mirror (e.g. --dest at an emulator on another PC)
    #[arg(long)]
    keys: bool,
    /// the demo rotation (showcase / arcade): expo (ELEKI EXPO, the
    /// default), edgetech (EdgeTech+ at the CQ booth) or a file of lines
    /// "<demo> <seconds> [start]" (start: from its beginning each time)
    #[arg(long, default_value = "expo")]
    playlist: String,
    /// display size WxH: 256x256 (16-panel build) or 128x192 (6 panels)
    #[arg(long, default_value = "256x256")]
    frame: String,
    /// frames (and game ticks) per second
    #[arg(long, default_value_t = 60)]
    fps: u32,
    /// gamma loaded into the board's colour tables at start; the demos
    /// apply only what is left of theirs (1 = all of it here, identity table)
    #[arg(long, default_value_t = 1.5)]
    board_gamma: f32,
    /// sound volume 0 (mute) .. 12, 3 dB a step, 10 = full; default: the
    /// last one set (~/.hub75_volume, also with L2 / R2 or - / + while
    /// running; L3 / R3 or 0 mutes)
    #[arg(long)]
    volume: Option<i32>,
    /// no sound (leaves the board's audio to another sender)
    #[arg(long)]
    no_sound: bool,
    /// also write the sound sent to the board to a WAV file (16-bit mono 48 kHz)
    #[arg(long, value_name = "FILE")]
    record: Option<std::path::PathBuf>,
    /// the bot plays (attract mode; keys other than Q are ignored)
    #[arg(long)]
    auto: bool,
    /// debug: no panel / terminal, the bot plays TICKS ticks and every
    /// EVERY-th frame goes to DIR/frameNNNNN.ppm
    #[arg(long, value_names = ["DIR"])]
    snapshots: Option<std::path::PathBuf>,
    #[arg(long, default_value_t = 3600)]
    ticks: u64,
    #[arg(long, default_value_t = 300)]
    every: u64,
}

pub type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

/// 0..255 through x^e (games: their colours are as meant on the panel, so
/// they get the inverse of the board's gamma)
fn curve(e: f32) -> [u8; 256] {
    std::array::from_fn(|v| ((v as f32 / 255.0).powf(e) * 255.0).round() as u8)
}

fn apply(c: &mut gfx::Canvas, lut: &[u8; 256]) {
    for p in &mut c.px {
        for v in p.iter_mut() {
            *v = lut[*v as usize];
        }
    }
}

/// the volume on top of the screen for a while after a change
fn volume_bar(c: &mut gfx::Canvas, vol: i32) {
    c.rect(4, 4, 120, 15, [0, 0, 0]);
    if vol == 0 {
        c.text("MUTE", 8, 8, 1, [255, 80, 80]);
    } else {
        c.text("VOL", 8, 8, 1, [200, 200, 200]);
    }
    for k in 0..audio::VOL_MAX {
        let x = 30 + k * 7;
        let on = k < vol;
        let col = if !on { [40, 40, 50] } else if k >= 10 { [255, 140, 40] } else { [60, 220, 255] };
        c.rect(x, 7, 5, 9, col);
    }
}

/// 16-bit mono WAV
fn write_wav(path: &std::path::Path, s: &[f32]) -> std::io::Result<()> {
    let mut f = audio::wav_header(s.len());
    s.iter().for_each(|v| f.extend_from_slice(&((v * 32767.0) as i16).to_le_bytes()));
    std::fs::write(path, f)
}

/// the snapshots show the panel: what is sent, then the board's gamma
/// (and the sound goes to DIR/sound.wav)
fn snapshots<G: Game>(mut game: G, dir: &std::path::Path, ticks: u64, every: u64) -> Result<()> {
    std::fs::create_dir_all(dir)?;
    let mut wav = Vec::new();
    let mut canvas = gfx::Canvas::new();
    let inverse = curve(1.0 / fx::board_gamma());
    let board = curve(fx::board_gamma());
    for t in 0..ticks {
        game.step(None);
        if game.sound() {
            wav.extend(audio::render(800));
        }
        if t % every == every - 1 {
            game.draw(&mut canvas);
            if game.needs_keys() {
                apply(&mut canvas, &inverse);
            }
            apply(&mut canvas, &board);
            let mut f = Vec::from(format!("P6\n{} {}\n255\n", gfx::W, gfx::H).as_bytes());
            canvas.px.iter().for_each(|p| f.extend_from_slice(p));
            std::fs::write(dir.join(format!("frame{:05}.ppm", t + 1)), f)?;
            println!("tick {:5}: {}", t + 1, game.status());
        }
    }
    if !wav.is_empty() {
        write_wav(&dir.join("sound.wav"), &wav)?;
    }
    Ok(())
}

/// runs a game: `name` for the high score file (~/.hub75_<name>_hi),
/// `make(seed, hi)` builds it, `keys` is the help line
pub fn run<G: Game>(name: &str, keys: &str, make: impl FnOnce(u64, u64) -> G) -> Result<()> {
    let cli = Cli::parse();
    fx::set_board_gamma(cli.board_gamma);
    showcase::set_playlist(&cli.playlist)?;
    if let Some(dir) = &cli.snapshots {
        audio::start_offline();
        return snapshots(make(12345, 0), dir, cli.ticks, cli.every);
    }
    let (fw, fh) = cli
        .frame
        .split_once('x')
        .and_then(|(a, b)| Some((a.parse::<usize>().ok()?, b.parse::<usize>().ok()?)))
        .ok_or("--frame: WxH")?;
    let (dest, bind) = if cli.emu { ("127.0.0.1:10004".to_string(), "127.0.0.1:0".to_string()) } else { (cli.dest.clone(), cli.bind.clone()) };
    let mut mirrors = Vec::new();
    for m in &cli.mirror {
        let m = if m.contains(':') { m.clone() } else { format!("{}:10004", m) };
        let a = std::net::ToSocketAddrs::to_socket_addrs(&m)?.find(|a| a.is_ipv4()).ok_or("--mirror: no IPv4 address")?;
        mirrors.push(a);
    }
    let mut panel = net::Panel::new(&bind, &dest, &mirrors, fw, fh)?;
    panel.send_gamma(cli.board_gamma)?;
    let inverse = curve(1.0 / cli.board_gamma);
    let hi_path = std::env::var_os("HOME")
        .map(std::path::PathBuf::from)
        .unwrap_or_default()
        .join(format!(".hub75_{}_hi", name));
    let hi = std::fs::read_to_string(&hi_path).ok().and_then(|s| s.trim().parse().ok()).unwrap_or(0);
    let seed = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_nanos() as u64;
    let mut game = make(seed, hi);
    let vol_path = std::env::var_os("HOME").map(std::path::PathBuf::from).unwrap_or_default().join(".hub75_volume");
    let mut vol = cli
        .volume
        .or_else(|| std::fs::read_to_string(&vol_path).ok().and_then(|s| s.trim().parse().ok()))
        .unwrap_or(10)
        .clamp(0, audio::VOL_MAX);
    let mut unmuted = if vol > 0 { vol } else { 10 };
    let mut vol_shown = 0u32; // ticks the volume bar stays on the screen
    if game.sound() && !cli.no_sound {
        let ip = dest.parse::<std::net::SocketAddr>()?.ip();
        let mips: Vec<_> = mirrors.iter().map(|a| a.ip()).collect();
        audio::start(&bind, ip, &mips, audio::vol_gain(vol), cli.record.as_deref())?;
    }
    let mut canvas = gfx::Canvas::new();

    // without a terminal (e.g. started in the background) a game controller
    // can play; with neither, only --auto works
    let mut inp = if std::io::stdin().is_terminal() { Some(input::Input::new()?) } else { Some(input::Input::pad_only()) };
    // with an emulator, its page's keys too
    if cli.emu || !mirrors.is_empty() || cli.keys {
        if let Some(Err(e)) = inp.as_mut().map(|i| i.listen()) {
            print!("emulator page keys: off (UDP {}: {})\r\n", input::KEY_PORT, e);
        }
    }
    let pad = inp.as_ref().map_or(false, |i| i.pad.connected() || i.listening());
    if !std::io::stdin().is_terminal() && !pad && !cli.auto && game.needs_keys() {
        return Err("no terminal and no game controller for the keys (use --auto for the attract mode)".into());
    }
    let pad_name = inp.as_ref().filter(|i| i.pad.connected()).map(|i| i.pad.name.clone());
    print!(
        "hub75 {} -> {}{} ({}x{} frame)\r\nkeys: {}\r\ncontroller: {}{}\r\n{}\r\n",
        name,
        dest,
        mirrors.iter().map(|m| format!(" + {}", m)).collect::<String>(),
        fw,
        fh,
        keys,
        pad_name.as_deref().unwrap_or("none yet (looked for every 2 s)"),
        if inp.as_ref().is_some_and(|i| i.listening()) { ", and the emulator page's keys" } else { "" },
        if !std::io::stdin().is_terminal() {
            "no terminal: the controller only"
        } else if inp.as_ref().is_some_and(|i| i.releases) {
            "key releases: reported by the terminal"
        } else {
            "key releases: not reported (held = auto-repeat)"
        }
    );
    std::io::stdout().flush()?;

    let period = Duration::from_secs_f64(1.0 / cli.fps as f64);
    let mut next = Instant::now();
    let mut stat_t = Instant::now();
    let (mut frames, mut acks0) = (0u64, 0u64);
    loop {
        if let Some(i) = inp.as_mut() {
            i.poll()?;
            if i.take(input::Key::Quit) {
                break;
            }
            let (down, up, mute) = (i.take(input::Key::VolDown), i.take(input::Key::VolUp), i.take(input::Key::Mute));
            if down || up || mute {
                vol = if mute {
                    if vol > 0 {
                        unmuted = vol;
                        0
                    } else {
                        unmuted
                    }
                } else {
                    (vol + up as i32 - down as i32).clamp(0, audio::VOL_MAX)
                };
                if vol > 0 {
                    unmuted = vol;
                }
                audio::set_gain(audio::vol_gain(vol));
                let _ = std::fs::write(&vol_path, vol.to_string());
                vol_shown = 120;
            }
        }
        match inp.as_mut() {
            Some(i) if !cli.auto => game.step(Some(i)),
            _ => game.step(None),
        }
        game.draw(&mut canvas);
        if game.needs_keys() {
            apply(&mut canvas, &inverse);
        }
        if vol_shown > 0 && game.sound() {
            vol_shown -= 1;
            volume_bar(&mut canvas, vol);
        }
        panel.send(&canvas)?;
        frames += 1;
        if stat_t.elapsed() >= Duration::from_secs(1) {
            let snd = match (game.sound() && !cli.no_sound, audio::level()) {
                (false, _) => String::new(),
                (true, Some(l)) => format!("  audio {}", l),
                (true, None) => "  audio: no replies".into(),
            };
            print!("\r {}  {} fps  {} acks{}   ", game.status(), frames, panel.acks - acks0, snd);
            std::io::stdout().flush()?;
            frames = 0;
            acks0 = panel.acks;
            stat_t = Instant::now();
        }
        next += period;
        let now = Instant::now();
        if next > now {
            std::thread::sleep(next - now);
        } else {
            next = now;
        }
    }
    drop(inp);
    println!();
    if game.hi() > hi && !cli.auto {
        let _ = std::fs::write(&hi_path, game.hi().to_string());
    }
    Ok(())
}
