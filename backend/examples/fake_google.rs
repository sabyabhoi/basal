//! Runs the fake Google server from `tests/support/fake_google.rs` for manual and app e2e runs:
//! `cargo run --example fake_google -- --addr 127.0.0.1:3399`. Test/dev only.

#[path = "../tests/support/fake_google.rs"]
mod fake_google;

use std::net::SocketAddr;

#[tokio::main]
async fn main() {
    let mut args = std::env::args().skip(1);
    let mut addr: SocketAddr = "127.0.0.1:3399".parse().unwrap();
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--addr" => {
                addr = args
                    .next()
                    .and_then(|a| a.parse().ok())
                    .expect("--addr takes host:port");
            }
            other => panic!("unknown argument {other}; usage: fake_google [--addr host:port]"),
        }
    }
    let bound = fake_google::spawn(addr).await;
    println!("fake google listening on http://{bound}");
    tokio::signal::ctrl_c().await.expect("waiting for ctrl-c");
}
