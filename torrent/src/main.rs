// Plays legal torrents for the app, and serves the film to the player as it downloads. It takes
// .torrent files from the sites the admin approved, and magnet links only by info hash, which the
// app sends only for torrents the admin approved on the service.
//
//   watcher-torrent <folder> <token|-> [approved,sites]
//
// With "-", the token is the first line of input.
//
// Prints "port <n>" once listening on this device alone, and leaves when the app closes its
// input. Downloads go in <folder>, which is emptied each start: nothing is kept or left seeding.
//
// Asked over http on that port, each with ?token=:
//   /open?src=<.torrent or magnet>[&file=<n>][&keep=1]  the address to read the film from
//   /film/<torrent>/<file>                              the film, as it downloads
//   /close?id=<torrent>&file=<n>                        a kept film is no longer wanted
//   /health?id=<torrent>&file=<n>                       its peers and speed, as JSON
// One film plays at a time; films opened with keep=1 (downloads) stay until closed.
use std::collections::{HashMap, HashSet};
use std::io::SeekFrom;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use librqbit::{
    AddTorrent, AddTorrentOptions, AddTorrentResponse, ManagedTorrent, Session, SessionOptions,
};
use tokio::io::{AsyncBufRead, AsyncBufReadExt, AsyncReadExt, AsyncSeekExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};

#[cfg(target_os = "android")]
mod android;

const VIDEO: [&str; 7] = ["mp4", "mkv", "webm", "mov", "avi", "m4v", "ogv"];
const CHUNK: usize = 256 * 1024;
// The most a .torrent may be, and how many redirects reach it.
const MOST: usize = 16 * 1024 * 1024;
const REDIRECTS: usize = 5;
// A request's line and headers: at most this long, and in this long. The player's are a few
// hundred bytes, sent at once.
const HEAD_BYTES: u64 = 16 * 1024;
const HEAD_TIME: Duration = Duration::from_secs(10);

const STARTING_SITES: [&str; 2] = ["archive.org", "download.blender.org"];

// A .torrent is taken only from an approved site or its own subdomains, over https.
fn approved(url: &str, sites: &[String]) -> bool {
    if let Some(rest) = url.strip_prefix("magnet:?xt=urn:btih:") {
        return magnet_ok(rest);
    }
    let Some(rest) = url.strip_prefix("https://") else {
        return false;
    };
    // The host runs to the first of / ? # or \ (which browsers and reqwest read as /), and must
    // be a plain name: no user before an @, no port, nothing escaped. Anything else could look
    // like an approved site here and reach another one.
    let end = rest.find(['/', '?', '#', '\\']).unwrap_or(rest.len());
    let (host, after) = rest.split_at(end);
    let host = host.to_ascii_lowercase();
    if host.is_empty()
        || !host.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-')
        || !after.starts_with('/')
    {
        return false;
    }
    let path = &after[..after.find(['?', '#']).unwrap_or(after.len())];
    if !path.ends_with(".torrent") || after.contains("..") || after.contains('\\') {
        return false;
    }
    sites.iter().any(|site| {
        host == *site || (host.ends_with(&format!(".{site}")) && host.len() > site.len() + 1)
    })
}

// Whether a redirect may be followed: to a .torrent on an approved site, over https, and not too
// many times. A redirect could otherwise lead anywhere, plain http included.
fn hop_ok(next: &str, earlier: usize, sites: &[String]) -> bool {
    earlier <= REDIRECTS && next.starts_with("https://") && approved(next, sites)
}

// An info hash, then only trackers.
fn magnet_ok(rest: &str) -> bool {
    let mut parts = rest.split('&');
    let hash = parts.next().unwrap_or("");
    hash.len() == 40
        && hash.bytes().all(|b| b.is_ascii_hexdigit())
        && parts.all(|p| p.starts_with("tr=") && p.len() < 400)
}

// The same bytes, compared in the same time however many match, so the token can't be found a
// character at a time by timing.
fn same(given: &[u8], expected: &[u8]) -> bool {
    if given.len() != expected.len() {
        return false;
    }
    let differ = given.iter().zip(expected).fold(0u8, |acc, (a, b)| acc | (a ^ b));
    std::hint::black_box(differ) == 0
}

fn hex(c: u8) -> Option<u8> {
    (c as char).to_digit(16).map(|d| d as u8)
}

fn decode(text: &str) -> String {
    let b = text.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' && i + 2 < b.len() {
            if let (Some(a), Some(c)) = (hex(b[i + 1]), hex(b[i + 2])) {
                out.push(a * 16 + c);
                i += 3;
                continue;
            }
        }
        out.push(if b[i] == b'+' { b' ' } else { b[i] });
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn query(path: &str) -> HashMap<String, String> {
    path.split_once('?')
        .map(|(_, q)| q)
        .unwrap_or("")
        .split('&')
        .filter_map(|pair| pair.split_once('='))
        .map(|(k, v)| (k.to_string(), decode(v)))
        .collect()
}

// The torrent and file in "/film/<torrent>/<file>".
fn film_path(path: &str) -> Option<(usize, usize)> {
    let rest = path.strip_prefix("/film/")?.split('?').next()?;
    let (id, file) = rest.split_once('/')?;
    Some((id.parse().ok()?, file.parse().ok()?))
}

// The biggest video in a torrent is the film.
fn film_in<'a>(files: impl Iterator<Item = (&'a str, u64)>) -> Option<usize> {
    files
        .enumerate()
        .filter(|(_, (name, _))| {
            let lower = name.to_lowercase();
            VIDEO.iter().any(|e| lower.ends_with(&format!(".{e}")))
        })
        .max_by_key(|(_, (_, len))| *len)
        .map(|(i, _)| i)
}

// The client that fetches .torrent files, checking each redirect as it comes.
fn torrent_client(sites: Vec<String>) -> anyhow::Result<reqwest::Client> {
    let policy = reqwest::redirect::Policy::custom(move |attempt| {
        if hop_ok(attempt.url().as_str(), attempt.previous().len(), &sites) {
            attempt.follow()
        } else {
            attempt.error("Redirected away from the approved sites")
        }
    });
    let builder = reqwest::Client::builder()
        .redirect(policy)
        .user_agent(format!("Watcher {}", env!("CARGO_PKG_VERSION")))
        .connect_timeout(Duration::from_secs(20))
        .timeout(Duration::from_secs(60));
    #[cfg(target_os = "android")]
    let builder = android::with_trusted(builder)?;
    Ok(builder.build()?)
}

// A .torrent, read a piece at a time and given up on as soon as it passes MOST, whatever length
// the site said it was, or didn't.
async fn fetch(client: &reqwest::Client, url: &str) -> anyhow::Result<Vec<u8>> {
    let mut response = client.get(url).send().await?.error_for_status()?;
    if response.content_length().unwrap_or(0) > MOST as u64 {
        anyhow::bail!("Too big for a .torrent");
    }
    let mut bytes = Vec::new();
    while let Some(piece) = response.chunk().await? {
        anyhow::ensure!(bytes.len() + piece.len() <= MOST, "Too big for a .torrent");
        bytes.extend_from_slice(&piece);
    }
    Ok(bytes)
}

// One file of a torrent the helper serves, wanted by the player, by a download, or by both.
struct Film {
    handle: Arc<ManagedTorrent>,
    playing: bool,
    kept: bool,
}

struct Open {
    session: Arc<Session>,
    sites: Vec<String>,
    token: String,
    port: u16,
    client: OnceLock<reqwest::Client>,
    films: Mutex<HashMap<(usize, usize), Film>>,
    // Held while films are added, closed or deleted, so two changes at once can't delete a
    // torrent the other has just taken on.
    changing: tokio::sync::Mutex<()>,
}

impl Open {
    fn client(&self) -> anyhow::Result<&reqwest::Client> {
        if let Some(client) = self.client.get() {
            return Ok(client);
        }
        let built = torrent_client(self.sites.clone())?;
        Ok(self.client.get_or_init(|| built))
    }

    async fn add(&self, src: &str, wanted: Option<usize>, keep: bool) -> anyhow::Result<String> {
        let source = if src.starts_with("https://") {
            AddTorrent::from_bytes(fetch(self.client()?, src).await?)
        } else {
            AddTorrent::from_url(src.to_string())
        };
        let listed = self
            .session
            .add_torrent(
                source,
                Some(AddTorrentOptions { list_only: true, ..Default::default() }),
            )
            .await?;
        let AddTorrentResponse::ListOnly(list) = listed else {
            anyhow::bail!("Unexpected answer");
        };
        let mut names = Vec::new();
        for details in list.info.iter_file_details() {
            names.push((details.filename.to_string(), details.len));
        }
        // The file the add-on named, if there is one, else the biggest video.
        let file = wanted
            .filter(|i| *i < names.len())
            .or_else(|| film_in(names.iter().map(|(n, l)| (n.as_str(), *l))))
            .ok_or_else(|| anyhow::anyhow!("This torrent has no film in it"))?;
        // A torrent already here (another episode of the same pack, or the film a download is
        // fetching) comes back as it is; its files are brought in line below.
        let added = self
            .session
            .add_torrent(
                AddTorrent::from_bytes(list.torrent_bytes),
                Some(AddTorrentOptions {
                    only_files: Some(vec![file]),
                    overwrite: true,
                    ..Default::default()
                }),
            )
            .await?;
        let new = matches!(added, AddTorrentResponse::Added(..));
        let handle = added.into_handle().ok_or_else(|| anyhow::anyhow!("Not added"))?;
        let id = handle.id();
        if let Err(e) = handle.wait_until_initialized().await {
            // One that never got going isn't left fetching; one already in use is left alone.
            if new {
                let _ = self.session.delete(id.into(), true).await;
            }
            return Err(e);
        }
        let _changing = self.changing.lock().await;
        // Deleted while it was starting, by an open that no longer wanted it.
        if self.session.get(id.into()).is_none() {
            anyhow::bail!("The torrent was closed meanwhile");
        }
        // One film plays at a time: whatever was playing before stops, and is deleted unless a
        // download keeps it, so a long evening doesn't keep every film fetching and filling the
        // disk. A download is kept until it's closed, whatever plays meanwhile.
        let touched: HashSet<usize> = {
            let mut films = self.films.lock().unwrap();
            let mut touched: HashSet<usize> = HashSet::from([id]);
            if !keep {
                for ((torrent, _), other) in films.iter_mut() {
                    if other.playing {
                        other.playing = false;
                        touched.insert(*torrent);
                    }
                }
            }
            let film = films
                .entry((id, file))
                .or_insert(Film { handle: handle.clone(), playing: false, kept: false });
            if keep {
                film.kept = true;
            } else {
                film.playing = true;
            }
            films.retain(|_, f| f.playing || f.kept);
            touched
        };
        self.settle(touched).await;
        Ok(format!(
            "http://127.0.0.1:{}/film/{id}/{file}?token={}",
            self.port, self.token
        ))
    }

    // A download is done with its film: it goes, unless it's playing.
    async fn close(&self, id: usize, file: usize) {
        let _changing = self.changing.lock().await;
        {
            let mut films = self.films.lock().unwrap();
            if let Some(film) = films.get_mut(&(id, file)) {
                film.kept = false;
            }
            films.retain(|_, f| f.playing || f.kept);
        }
        self.settle(HashSet::from([id])).await;
    }

    // Each torrent fetches only the files still wanted from it, and one nothing wants any more is
    // deleted, with what it downloaded. Called holding `changing`.
    async fn settle(&self, torrents: HashSet<usize>) {
        for id in torrents {
            let (handle, files) = {
                let films = self.films.lock().unwrap();
                let mine = films.iter().filter(|((torrent, _), _)| *torrent == id);
                let files: HashSet<usize> = mine.clone().map(|((_, file), _)| *file).collect();
                (mine.map(|(_, f)| f.handle.clone()).next(), files)
            };
            match handle {
                None => {
                    let _ = self.session.delete(id.into(), true).await;
                }
                Some(handle) => {
                    let chosen: HashSet<usize> =
                        handle.only_files().unwrap_or_default().into_iter().collect();
                    if chosen != files {
                        let _ = self.session.update_only_files(&handle, &files).await;
                    }
                }
            }
        }
    }

    // How a film's torrent is doing, for the app to judge it by: peers sending to us now (and how
    // many of them have the whole thing), peers still being reached, every peer heard of, the
    // speed in bytes a second, and the bytes here of the bytes wanted. None for a film not open.
    fn health(&self, id: usize, file: usize) -> Option<String> {
        let handle = self.films.lock().unwrap().get(&(id, file)).map(|f| f.handle.clone())?;
        let stats = handle.stats();
        let (live, seeders, connecting, seen, speed) = match &stats.live {
            Some(l) => {
                let p = &l.snapshot.peer_stats;
                let speed = (l.download_speed.mbps * 1024.0 * 1024.0).max(0.0) as u64;
                (p.live, p.live_seeders, p.connecting + p.queued, p.seen, speed)
            }
            None => (0, 0, 0, 0, 0),
        };
        Some(health_json(live, seeders, connecting, seen, speed, stats.progress_bytes, stats.total_bytes))
    }

    async fn serve(&self, id: usize, file: usize, range: Option<Range>, socket: &mut TcpStream) -> anyhow::Result<()> {
        let found = self.films.lock().unwrap().get(&(id, file)).map(|f| f.handle.clone());
        let Some(handle) = found else {
            return reply(socket, "404 Not Found", "text/plain", "Not found").await;
        };
        let mut stream = handle.stream(file).await?;
        let total = stream.len();
        let Some((start, end)) = span(range, total) else {
            let head = format!(
                "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */{total}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            );
            socket.write_all(head.as_bytes()).await?;
            return Ok(());
        };
        stream.seek(SeekFrom::Start(start)).await?;
        let length = (end + 1).saturating_sub(start);
        let head = if range.is_some() {
            format!(
                "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp4\r\nAccept-Ranges: bytes\r\nContent-Length: {length}\r\nContent-Range: bytes {start}-{end}/{total}\r\nConnection: close\r\n\r\n"
            )
        } else {
            format!(
                "HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nAccept-Ranges: bytes\r\nContent-Length: {total}\r\nConnection: close\r\n\r\n"
            )
        };
        let (mut rd, mut out) = socket.split();
        out.write_all(head.as_bytes()).await?;
        let mut chunk = vec![0; CHUNK];
        let mut probe = [0u8; 1];
        let mut left = length;
        while left > 0 {
            let want = CHUNK.min(left as usize);
            // The request has been read, so anything arriving now means the player hung up: stop
            // waiting for pieces nobody will read, which would hold up the rest of the torrent.
            let n = tokio::select! {
                n = stream.read(&mut chunk[..want]) => n?,
                _ = rd.read(&mut probe) => return Ok(()),
            };
            if n == 0 {
                return Ok(());
            }
            out.write_all(&chunk[..n]).await?;
            left -= n as u64;
        }
        Ok(())
    }
}

fn health_json(live: u32, seeders: u32, connecting: u32, seen: u32, speed: u64, have: u64, total: u64) -> String {
    format!(
        "{{\"peers\":{live},\"seeders\":{seeders},\"connecting\":{connecting},\"seen\":{seen},\"speed\":{speed},\"have\":{have},\"total\":{total}}}"
    )
}

// "bytes=a-b", "bytes=a-" or "bytes=-n", as asked.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Range {
    From(u64, Option<u64>),
    Last(u64),
}

fn parse_range(value: &str) -> Option<Range> {
    let (a, b) = value.trim().split(',').next()?.trim().split_once('-')?;
    let (a, b) = (a.trim(), b.trim());
    if a.is_empty() {
        return b.parse().ok().map(Range::Last);
    }
    let from = a.parse().ok()?;
    let to = if b.is_empty() { None } else { Some(b.parse().ok()?) };
    Some(Range::From(from, to))
}

// The first and last byte to send of a file this long; None when the range lies outside it.
fn span(range: Option<Range>, total: u64) -> Option<(u64, u64)> {
    if total == 0 {
        return if range.is_none() { Some((0, 0)) } else { None };
    }
    let last = total - 1;
    match range {
        None => Some((0, last)),
        Some(Range::Last(0)) => None,
        Some(Range::Last(n)) => Some((total.saturating_sub(n), last)),
        Some(Range::From(from, _)) if from > last => None,
        Some(Range::From(from, to)) => {
            let end = to.unwrap_or(last).min(last);
            if end < from { None } else { Some((from, end)) }
        }
    }
}

async fn reply(out: &mut TcpStream, status: &str, kind: &str, body: &str) -> anyhow::Result<()> {
    let head = format!(
        "HTTP/1.1 {status}\r\nContent-Type: {kind}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        body.len()
    );
    out.write_all(head.as_bytes()).await?;
    out.write_all(body.as_bytes()).await?;
    Ok(())
}


// The request line and headers: the path asked for, and the range. None when they end before the
// blank line after them, or run past the limit the reader was given.
async fn read_head<R: AsyncBufRead + Unpin>(reader: &mut R) -> Option<(String, Option<Range>)> {
    let mut line = String::new();
    if reader.read_line(&mut line).await.ok()? == 0 || !line.ends_with('\n') {
        return None;
    }
    let path = line.split_whitespace().nth(1).unwrap_or("/").to_string();
    let mut range = None;
    loop {
        let mut header = String::new();
        if reader.read_line(&mut header).await.ok()? == 0 || !header.ends_with('\n') {
            return None;
        }
        if header.trim().is_empty() {
            return Some((path, range));
        }
        let lower = header.to_lowercase();
        if let Some(value) = lower.strip_prefix("range: bytes=") {
            range = parse_range(value);
        }
    }
}

async fn handle(open: Arc<Open>, mut socket: TcpStream) -> anyhow::Result<()> {
    let (reader, _) = socket.split();
    let mut reader = BufReader::new(reader).take(HEAD_BYTES);
    // A request too long, or too slow to arrive, is dropped: only the player asks here.
    let Ok(Some((path, range))) = tokio::time::timeout(HEAD_TIME, read_head(&mut reader)).await else {
        return Ok(());
    };
    drop(reader);
    let asked = query(&path);
    let given = asked.get("token").map(String::as_bytes).unwrap_or_default();
    if !same(given, open.token.as_bytes()) {
        return reply(&mut socket, "403 Forbidden", "text/plain", "Forbidden").await;
    }
    let number = |name: &str| asked.get(name).and_then(|n| n.parse::<usize>().ok());
    if path.starts_with("/open?") {
        let src = asked.get("src").map(String::as_str).unwrap_or("");
        if !approved(src, &open.sites) {
            return reply(&mut socket, "403 Forbidden", "text/plain", "Not an approved source").await;
        }
        let keep = asked.get("keep").map(String::as_str) == Some("1");
        return match open.add(src, number("file"), keep).await {
            Ok(url) => reply(&mut socket, "200 OK", "text/plain", &url).await,
            Err(_) => reply(&mut socket, "502 Bad Gateway", "text/plain", "It wouldn't open").await,
        };
    }
    if path.starts_with("/close?") {
        let (Some(id), Some(file)) = (number("id"), number("file")) else {
            return reply(&mut socket, "400 Bad Request", "text/plain", "Which film?").await;
        };
        open.close(id, file).await;
        return reply(&mut socket, "200 OK", "text/plain", "Closed").await;
    }
    if path.starts_with("/health?") {
        let (Some(id), Some(file)) = (number("id"), number("file")) else {
            return reply(&mut socket, "400 Bad Request", "text/plain", "Which film?").await;
        };
        return match open.health(id, file) {
            Some(json) => reply(&mut socket, "200 OK", "application/json", &json).await,
            None => reply(&mut socket, "404 Not Found", "text/plain", "Not open").await,
        };
    }
    match film_path(&path) {
        Some((id, file)) => open.serve(id, file, range, &mut socket).await,
        None => reply(&mut socket, "404 Not Found", "text/plain", "Not found").await,
    }
}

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
    if token.len() < 16 {
        anyhow::bail!("the token is too short");
    }
    let sites: Vec<String> = match args.next() {
        Some(list) => list
            .split(',')
            .map(|s| s.trim().to_lowercase())
            .filter(|s| !s.is_empty() && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-'))
            .collect(),
        None => STARTING_SITES.iter().map(|s| s.to_string()).collect(),
    };
    let folder = PathBuf::from(folder);
    let _ = std::fs::remove_dir_all(&folder);
    std::fs::create_dir_all(&folder)?;
    // Only this account can look inside, on a computer others share.
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&folder, std::fs::Permissions::from_mode(0o700))?;
    }
    // Peers come from the torrent's own trackers, and the helper only ever connects out. With no
    // DHT, local discovery or listening port, nothing waits for connections from the network, so
    // the system firewall never asks about it, and nothing is kept between runs.
    let options = SessionOptions {
        dht: None,
        listen: None,
        disable_local_service_discovery: true,
        persistence: None,
        fastresume: false,
        client_name_and_version: Some(format!("Watcher {}", env!("CARGO_PKG_VERSION"))),
        ..Default::default()
    };
    let session = Session::new_with_opts(folder.clone(), options).await?;
    let listener = TcpListener::bind(("127.0.0.1", 0)).await?;
    let port = listener.local_addr()?.port();
    let open = Arc::new(Open {
        session,
        sites,
        token,
        port,
        client: OnceLock::new(),
        films: Mutex::new(HashMap::new()),
        changing: tokio::sync::Mutex::new(()),
    });
    println!("port {port}");

    // Leaves with the app, taking the downloads with it.
    let gone = folder.clone();
    tokio::spawn(async move {
        let mut input = BufReader::new(tokio::io::stdin());
        let mut line = String::new();
        while matches!(input.read_line(&mut line).await, Ok(n) if n > 0) {
            line.clear();
        }
        let _ = std::fs::remove_dir_all(gone);
        std::process::exit(0);
    });

    loop {
        // A connection the player dropped mid-seek, or a moment with too many open files, fails
        // just that one connection; the helper carries on for the rest.
        let socket = match listener.accept().await {
            Ok((socket, _)) => socket,
            Err(_) => {
                tokio::time::sleep(std::time::Duration::from_millis(50)).await;
                continue;
            }
        };
        let open = open.clone();
        tokio::spawn(async move {
            let _ = handle(open, socket).await;
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_approved_torrents_are_taken() {
        let sites: Vec<String> = STARTING_SITES.iter().map(|s| s.to_string()).collect();
        let approved = |url: &str| approved(url, &sites);
        assert!(approved("https://archive.org/download/film/film_archive.torrent"));
        assert!(approved("https://ia800.us.archive.org/1/items/film/film_archive.torrent"));
        assert!(approved("https://download.blender.org/demo/movies/Sintel.torrent"));
        assert!(approved("https://Archive.ORG/download/film/film_archive.torrent?cache=1"));
        assert!(approved("magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&tr=udp%3A%2F%2Ft.example%3A80"));
        for refused in [
            "magnet:?xt=urn:btih:0000",
            "magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&xs=https://evil.example/x.torrent",
            "http://archive.org/download/film/film_archive.torrent",
            "https://evil.example/film.torrent",
            "https://archive.org.evil.example/film.torrent",
            "https://notarchive.org/film.torrent",
            "https://archive.org/download/film/film.mp4",
            "https://archive.org/../film.torrent",
            "https://.archive.org/film.torrent",
            "https://evil.example?.archive.org/film.torrent",
            "https://evil.example#.archive.org/film.torrent",
            "https://evil.example\\.archive.org/film.torrent",
            "https://archive.org@evil.example/film.torrent",
            "https://evil.example@archive.org/film.torrent",
            "https://archive.org:8443/film.torrent",
            "https://evil.example%2earchive.org/film.torrent",
            "https://archive.org",
            "https://archive.org?film.torrent",
            "https://archive.org/film.torrent#/../x",
        ] {
            assert!(!approved(refused), "{refused}");
        }
        let own = vec!["example.org".to_string()];
        assert!(super::approved("https://example.org/films/a.torrent", &own));
        assert!(!super::approved("https://archive.org/download/a/a.torrent", &own));
    }

    #[test]
    fn redirects_stay_on_approved_sites_over_https() {
        let sites: Vec<String> = STARTING_SITES.iter().map(|s| s.to_string()).collect();
        let next = "https://ia800.us.archive.org/1/items/film/film_archive.torrent";
        assert!(hop_ok(next, 1, &sites));
        assert!(hop_ok(next, REDIRECTS, &sites));
        assert!(!hop_ok(next, REDIRECTS + 1, &sites), "too many");
        for refused in [
            "http://ia800.us.archive.org/1/items/film/film_archive.torrent",
            "https://evil.example/film.torrent",
            "https://127.0.0.1/film.torrent",
            "https://archive.org/download/film/film.mp4",
            "magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        ] {
            assert!(!hop_ok(refused, 1, &sites), "{refused}");
        }
    }

    #[test]
    fn tokens_compare_whole() {
        assert!(same(b"abcdef0123456789", b"abcdef0123456789"));
        assert!(!same(b"abcdef0123456788", b"abcdef0123456789"));
        assert!(!same(b"abcdef", b"abcdef0123456789"));
        assert!(!same(b"", b"abcdef0123456789"));
    }

    #[tokio::test]
    async fn requests_are_read_whole_and_no_longer_than_the_limit() {
        let mut ok: &[u8] = b"GET /film/3/7?token=t HTTP/1.1\r\nHost: x\r\nRange: bytes=10-\r\n\r\n";
        let (path, range) = read_head(&mut ok).await.unwrap();
        assert_eq!(film_path(&path), Some((3, 7)));
        assert_eq!(range, Some(Range::From(10, None)));
        // Headers that never end, or go past the limit, are refused.
        let mut unfinished: &[u8] = b"GET / HTTP/1.1\r\nHost: x\r\n";
        assert!(read_head(&mut unfinished).await.is_none());
        let long = format!("GET / HTTP/1.1\r\nX: {}\r\n\r\n", "a".repeat(HEAD_BYTES as usize));
        let mut limited = long.as_bytes().take(HEAD_BYTES);
        assert!(read_head(&mut limited).await.is_none());
        let mut endless = tokio::io::repeat(b'a').take(HEAD_BYTES);
        assert!(read_head(&mut BufReader::new(&mut endless)).await.is_none());
    }

    #[test]
    fn films_are_named_by_torrent_and_file() {
        assert_eq!(film_path("/film/0/12?token=t"), Some((0, 12)));
        assert_eq!(film_path("/film/4"), None);
        assert_eq!(film_path("/film/4/x"), None);
        assert_eq!(film_path("/films/4/1"), None);
    }

    #[test]
    fn health_is_plain_json() {
        assert_eq!(
            health_json(3, 1, 7, 40, 2_500_000, 10, 900),
            r#"{"peers":3,"seeders":1,"connecting":7,"seen":40,"speed":2500000,"have":10,"total":900}"#
        );
    }

    #[test]
    fn the_biggest_video_is_the_film() {
        let files = [("poster.jpg", 900), ("short.mp4", 10), ("film.MKV", 500), ("notes.txt", 999)];
        assert_eq!(film_in(files.into_iter()), Some(2));
        assert_eq!(film_in([("notes.txt", 5)].into_iter()), None);
    }

    #[test]
    fn ranges_send_what_was_asked() {
        assert_eq!(parse_range("0-0"), Some(Range::From(0, Some(0))));
        assert_eq!(parse_range("100-"), Some(Range::From(100, None)));
        assert_eq!(parse_range("-500"), Some(Range::Last(500)));
        assert_eq!(parse_range("x-1"), None);
        assert_eq!(span(None, 1000), Some((0, 999)));
        assert_eq!(span(parse_range("0-0"), 1000), Some((0, 0)));
        assert_eq!(span(parse_range("200-299"), 1000), Some((200, 299)));
        assert_eq!(span(parse_range("900-5000"), 1000), Some((900, 999)));
        assert_eq!(span(parse_range("-100"), 1000), Some((900, 999)));
        assert_eq!(span(parse_range("1000-"), 1000), None);
        assert_eq!(span(parse_range("5-4"), 1000), None);
    }

    #[test]
    fn addresses_decode() {
        let asked = query("/open?src=https%3A%2F%2Farchive.org%2Fa.torrent&token=t");
        assert_eq!(asked["src"], "https://archive.org/a.torrent");
        assert_eq!(asked["token"], "t");
    }
}
