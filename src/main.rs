//! The treasury command. Nothing is built yet, so it says so and fails.

use std::process::ExitCode;

fn main() -> ExitCode {
    eprintln!("treasury: not built yet");
    ExitCode::from(2)
}
