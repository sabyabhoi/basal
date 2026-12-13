//! Runs the fake Google server from `tests/support/fake_google.rs` for manual and app e2e runs:
//! `cargo run --example fake_google -- --addr 127.0.0.1:3399 [--utc-offset-secs N] [--faults]`.
//! Test/dev only. The seed and the meaning of "today" are documented in that file.

#[path = "../tests/support/fake_google.rs"]
mod fake_google;

use std::net::SocketAddr;

#[tokio::main]
async fn main() {
    let mut args = std::env::args().skip(1);
    let mut addr: SocketAddr = "127.0.0.1:3399".parse().unwrap();
    let mut opts = fake_google::Options::default();
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--addr" => {
                addr = args
                    .next()
                    .and_then(|a| a.parse().ok())
                    .expect("--addr takes host:port");
            }
            "--utc-offset-secs" => {
                opts.utc_offset_s = args
                    .next()
                    .and_then(|a| a.parse().ok())
                    .expect("--utc-offset-secs takes an integer");
            }
            "--faults" => opts.faults = true,
            other => panic!(
                "unknown argument {other}; usage: fake_google [--addr host:port] \
                 [--utc-offset-secs N] [--faults]"
            ),
        }
    }
    let (bound, _) = fake_google::spawn(addr, opts).await;
    println!(
        "fake google listening on http://{bound} (utc offset {}s)",
        opts.utc_offset_s
    );
    tokio::signal::ctrl_c().await.expect("waiting for ctrl-c");
}
