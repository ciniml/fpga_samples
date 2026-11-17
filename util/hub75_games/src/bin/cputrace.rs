// The CPU trace demo explained, for EdgeTech+ (src/cputrace.rs).
fn main() -> hub75_games::Result<()> {
    hub75_games::run("cputrace", "space / Enter next slide, Q quit", hub75_games::cputrace::CpuTrace::new)
}
