// The torrent helper as a program, for computers (see lib.rs):
//   watcher-torrent <folder> <token|-> [approved,sites]
use std::path::PathBuf;

use tokio::io::{AsyncBufReadExt, BufReader};

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let mut args = std::env::args().skip(1);
    let (Some(folder), Some(token)) = (args.next(), args.next()) else {
        anyhow::bail!("usage: watcher-torrent <folder> <token|-> [approved,sites]");
    };
    // "-" takes the token from the first line of input, where other programs can't read it as
    // they can a command line.
    let token = if token == "-" {
        let mut line = String::new();
        std::io::stdin().read_line(&mut line)?;
        // Some programs start their output with a byte-order mark.
        line.trim().trim_start_matches('\u{feff}').to_string()
    } else {
        token
    };
    let sites = watcher_torrent::site_list(args.next().as_deref());
    // Leaves with the app: when it closes the helper's input.
    let app_gone = async {
        let mut input = BufReader::new(tokio::io::stdin());
        let mut line = String::new();
        while matches!(input.read_line(&mut line).await, Ok(n) if n > 0) {
            line.clear();
        }
    };
    // Leaves with the app, or once idle (the app starts it again when it needs it).
    let ready = |port| println!("port {port}");
    watcher_torrent::run(PathBuf::from(folder), token, sites, ready, app_gone, || {}).await?;
    std::process::exit(0);
}
