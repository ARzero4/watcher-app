// Plays legal torrents for the app, and serves the film to the player as it downloads. It takes
// .torrent files from the sites the admin approved, and magnet links only by info hash, which the
// app sends only for torrents the admin approved on the service.
//
// On a computer it runs as its own program (src/main.rs):
//   watcher-torrent <folder> <token|-> [approved,sites]
// With "-", the token is the first line of input. It prints "port <n>" once listening on this
// device alone, and leaves when the app closes its input. On Android the app loads it as a
// library instead and calls watcher_torrent_start (below). Downloads go in <folder>, which is
// emptied each start: nothing is kept or left seeding.
//
// Asked over http on that port, each with ?token=:
//   /open?src=<.torrent or magnet>[&file=<n>][&keep=1][&minutes=<n>][&at=<n>]  the address to
//                                                       read the film from
//   /film/<torrent>/<file>[?background=1]               the film, as it downloads
//   /stop?id=<torrent>&file=<n>[&open=<n>]              the player is done with the film
//   /pause?id=<torrent>&file=<n>                        a kept film's download is paused
//   /close?id=<torrent>&file=<n>                        a kept film is no longer wanted
//   /health?id=<torrent>&file=<n>[&minutes=<n>]         its peers and speed, and whether it can
//                                                       start, as JSON
//   /peek?src=<.torrent or magnet>[&wait=<seconds>][&warm=1][&file=<n>][&minutes=<n>][&at=<n>]
//                                                       its peers before opening, as JSON
//   /unpeek?src=<.torrent or magnet>                    a torrent peeked at is no longer wanted
//   /sites?list=<a.org,b.org>                           the sites .torrent files may come from
// One film plays at a time; films opened with keep=1 (downloads) stay until closed, and fetch
// nothing while paused (opening one again resumes it). [minutes] is the film's length, from which
// the helper knows its bitrate: how far ahead to fetch, and how fast it must arrive to start.
// [at] is where the film resumes, a fraction of it (under 1) or seconds into it: that stretch is
// fetched with the film's first and last bytes, before the player asks for it, and must be here
// to start. A download reads its film in the background (the address /open gives with keep=1
// says so): it never takes the pieces a player waits on. A warm peek also fetches the film's ends
// and where it starts, and keeps its peers, for a Play soon after.
//
// /open answers 403 for a source not approved (or a torrent with a file name that could reach
// outside its folder), 404 for a torrent with no film in it and 410 for a .torrent its site says
// is gone, which won't change; 504 when it took too long and 502 for anything else, which may
// pass. The address it gives a player carries the open's own number (open=), which /stop is
// given back: a /stop sent late for an open before (a player closing, as the same film opens
// again) leaves the film playing.
//
// It ends by itself after IDLE_TIME with nothing asked of it, no film open, no torrent peeked at
// and no download kept (as a program it exits; in the app its threads end), and the app starts it
// again when it next needs it (lib/player/torrents.dart).
use std::collections::{HashMap, HashSet, VecDeque};
use std::io::SeekFrom;
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex, OnceLock, RwLock};
use std::time::{Duration, Instant};

use librqbit::{
    AddTorrent, AddTorrentOptions, AddTorrentResponse, DhtSessionConfig, ListenerOptions,
    ManagedTorrent, PeerConnectionOptions, Session, SessionOptions,
};
use tokio::io::{AsyncBufRead, AsyncBufReadExt, AsyncReadExt, AsyncSeekExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{OwnedSemaphorePermit, Semaphore};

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

// Peers from the DHT, the network of peers that tell each other who has a torrent: on (the owner
// said yes on 11 Nov). It only asks: with no listening port the helper never announces itself,
// and it says it's a read-only node (vendor/librqbit-dht), so other nodes don't send it questions
// of their own; any that come anyway are dropped unanswered, and an announce is never stored.
// Only answers to what it asked arrive, which the system firewall doesn't ask about, as with UDP
// trackers. Private torrents never use it. Nothing of it is kept between runs.
const USE_DHT: bool = true;
// A listening port for peers to connect in, opened on the router (UPnP), and discovery on the
// local network: off. Off, nothing waits for connections from peers, and no port is opened on
// the router.
const OPEN_TO_NETWORK: bool = false;
// Public trackers added to every torrent that isn't private, built in (src/trackers.txt).
const TRACKERS: &str = include_str!("trackers.txt");
const MORE_TRACKERS: &str = include_str!("more_trackers.txt");

// How long a torrent's description (a magnet's metadata from its peers, or a .torrent) may take,
// and a torrent to get going once added.
const METADATA_TIME: Duration = Duration::from_secs(40);
const START_TIME: Duration = Duration::from_secs(15);
// Descriptions already fetched, by info hash (or .torrent address), so a peek and the open after
// it don't fetch one twice: this many, at most this many bytes of them together (each may be up
// to MOST), for this long.
const KNOWN_MOST: usize = 32;
const KNOWN_BYTES: usize = 64 * 1024 * 1024;
const KNOWN_TIME: Duration = Duration::from_secs(30 * 60);

// The film's first and last bytes (its header and index), fetched before the rest, and which must
// be here before it starts.
const EDGE_BYTES: u64 = 2 * 1024 * 1024;
// How far ahead of the playhead to fetch: this many seconds of the film, within these bounds, or
// UNKNOWN_AHEAD when its length isn't known.
const AHEAD_SECONDS: u64 = 45;
const AHEAD_LEAST: u64 = 32 * 1024 * 1024;
const AHEAD_MOST: u64 = 256 * 1024 * 1024;
const UNKNOWN_AHEAD: u64 = 64 * 1024 * 1024;
// Where a film resumes: this much before and after that point is fetched with its first and last
// bytes, as where that time lies in the file is only roughly known.
const RESUME_BEFORE: u64 = 2 * 1024 * 1024;
const RESUME_AFTER: u64 = 4 * 1024 * 1024;
// A film starts once this many seconds of it are here from where it starts playing...
const START_SECONDS: u64 = 12;
// ...or once it arrives at this many times its bitrate (13 / 10)...
const START_MARGIN: (u64, u64) = (13, 10);
// ...measured over the last few seconds, not librqbit's half a second, which a single burst from
// a peer can fill: over SPEED_WINDOW, and only once SPEED_LEAST of it has been seen.
const SPEED_WINDOW: Duration = Duration::from_secs(5);
const SPEED_LEAST: Duration = Duration::from_secs(1);
// How many reads of the disk librqbit lets run at once (it says 8). Each open /film connection
// holds one for as long as it's open, and writing a piece needs one too: with 8 connections open
// (a download at Boost 8) nothing could be written, and every read waited for ever. So the
// connections are capped well below it: at most FILM_READS_MOST at once, of them at most
// BACKGROUND_READS_MOST for downloads, so the player always has some. One over the cap waits up to
// READ_WAIT for a place, then is turned away.
// Mobile devices need fewer concurrent blocking operations, leaving reserved write slots.
const DISK_READS_MOST: usize = if cfg!(target_os = "android") { 24 } else { 64 };
const FILM_READS_MOST: usize = if cfg!(target_os = "android") { 14 } else { 40 };
const BACKGROUND_READS_MOST: usize = if cfg!(target_os = "android") { 8 } else { 24 };
const READ_WAIT: Duration = Duration::from_secs(10);
// A peer that doesn't answer in this long is given up on (librqbit waits 10 s), so addresses that
// are gone, which the DHT hands out plenty of, don't hold the places of peers that would answer.
const CONNECT_TIME: Duration = Duration::from_secs(4);
// A torrent peeked at (/peek) and not opened stays this long, still in touch with its peers, so
// Play soon after starts with them rather than looking for peers again; at most this many.
const PEEKED_TIME: Duration = Duration::from_secs(120);
const PEEKED_MOST: usize = 2;
// The helper ends once nothing has asked it anything for this long, with no film open, no torrent
// peeked at and no download kept: looked at every IDLE_CHECK.
const IDLE_TIME: Duration = Duration::from_secs(10 * 60);
const IDLE_CHECK: Duration = Duration::from_secs(30);
// A film playing with no player reading it and no /health asked for it this long is stopped, as
// if the player had sent /stop: an app that ended without one (Android closed it) otherwise
// leaves it fetching the whole film. The player asks /health at least every 10 s while open.
const ORPHAN_TIME: Duration = Duration::from_secs(3 * 60);

// The trackers in TRACKERS, as addresses; lines that aren't one are skipped.
fn default_trackers() -> HashSet<reqwest::Url> {
    TRACKERS
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
        .filter(|l| ["udp://", "http://", "https://"].iter().any(|s| l.starts_with(s)))
        .filter_map(|l| reqwest::Url::parse(l).ok())
        .collect()
}

fn additional_trackers() -> Vec<String> {
    MORE_TRACKERS
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty() && !line.starts_with('#'))
        .filter_map(|line| reqwest::Url::parse(line).ok().map(|_| line.to_string()))
        .collect()
}

fn extra_trackers(enabled: bool, private: bool) -> Option<Vec<String>> {
    if !enabled || private {
        return None;
    }
    Some(additional_trackers())
}

// A film's bitrate in bytes a second, from its size and length.
// A length too long to be one (its seconds past a u64) gives none.
fn bitrate(len: u64, minutes: Option<usize>) -> Option<u64> {
    let seconds = u64::try_from(minutes.filter(|m| *m > 0)?).ok()?.checked_mul(60)?;
    Some(len / seconds).filter(|b| *b > 0)
}

// How far ahead of the playhead to fetch a film of this bitrate.
fn read_ahead(bitrate: Option<u64>) -> u64 {
    match bitrate {
        Some(b) => b.saturating_mul(AHEAD_SECONDS).clamp(AHEAD_LEAST, AHEAD_MOST),
        None => UNKNOWN_AHEAD,
    }
}

// Whether a film can start: its first and last bytes here (and where it resumes), and either
// START_SECONDS of it here from where it starts playing ([ahead]), or arriving fast enough for its
// bitrate (when known) over the last second or more (None until that's been seen), or already all
// here.
fn can_start(
    head: bool,
    tail: bool,
    ahead: bool,
    speed: Option<u64>,
    bitrate: Option<u64>,
    have: u64,
    total: u64,
) -> bool {
    if !(head && tail) {
        return false;
    }
    if ahead || (total > 0 && have >= total) {
        return true;
    }
    match (bitrate, speed) {
        (None, _) => true,
        (Some(_), None) => false,
        (Some(b), Some(s)) => s.saturating_mul(START_MARGIN.1) >= b.saturating_mul(START_MARGIN.0),
    }
}

// The bytes a film has fetched, as read at a few moments: its speed over the last few seconds.
#[derive(Default)]
struct Speeds {
    samples: VecDeque<(Instant, u64)>,
    // Counted by the film's own pieces here, not by every byte of its torrent (see film_bytes).
    by_file: bool,
}

impl Speeds {
    // [fetched] is every byte fetched so far, counted as [by_file] says; a count that went back
    // (the torrent restarted), or is now counted another way, starts again.
    fn add(&mut self, now: Instant, by_file: bool, fetched: u64) {
        if by_file != self.by_file || self.samples.back().is_some_and(|(_, b)| *b > fetched) {
            self.samples.clear();
            self.by_file = by_file;
        }
        self.samples.push_back((now, fetched));
        // The oldest kept is the last one from before the window, so the speed covers all of it.
        while self.samples.len() > 2
            && now.saturating_duration_since(self.samples[1].0) >= SPEED_WINDOW
        {
            self.samples.pop_front();
        }
    }

    // Bytes a second over what's kept, and whether that's long enough to judge a start by.
    fn speed(&self) -> Option<(u64, bool)> {
        let (first, last) = (self.samples.front()?, self.samples.back()?);
        let span = last.0.saturating_duration_since(first.0);
        if span.is_zero() {
            return None;
        }
        let bytes = last.1.saturating_sub(first.1);
        Some(((bytes as f64 / span.as_secs_f64()) as u64, span >= SPEED_LEAST))
    }
}

// Where in the file a film resumes: [at] is a fraction of the film (under 1) or seconds into it,
// which needs its length. None in its first or last bytes (the edges have those), or when it
// can't be told.
fn resume_point(at: Option<f64>, len: u64, minutes: Option<usize>) -> Option<u64> {
    let at = at.filter(|a| a.is_finite() && *a > 0.0)?;
    let fraction = if at < 1.0 { at } else { at / (minutes.filter(|m| *m > 0)? as f64 * 60.0) };
    if fraction >= 1.0 {
        return None;
    }
    let point = (len as f64 * fraction) as u64;
    if point < EDGE_BYTES || point >= len.saturating_sub(EDGE_BYTES) {
        return None;
    }
    Some(point)
}

// Where a film resumes, as the span of it that must be here to start (start, length): a little
// before and after that point, as where that time lies in the file is only roughly known.
fn resume_span(at: Option<f64>, len: u64, minutes: Option<usize>) -> Option<(u64, u64)> {
    let point = resume_point(at, len, minutes)?;
    let start = point.saturating_sub(RESUME_BEFORE);
    let end = point.saturating_add(RESUME_AFTER).min(len);
    Some((start, end - start))
}

// The span fetched with a film's first and last bytes, before the player asks (start, length):
// where it resumes, if it does ([point]), and START_SECONDS of the film from where it starts
// playing, when its bitrate is known. None when there's nothing beyond the edges to fetch.
fn first_span(point: Option<u64>, len: u64, bitrate: Option<u64>) -> Option<(u64, u64)> {
    let from = point.unwrap_or(0);
    let start = point.map_or(0, |p| p.saturating_sub(RESUME_BEFORE));
    let resume_end = point.map_or(0, |p| p.saturating_add(RESUME_AFTER));
    let ahead_end = bitrate.map_or(0, |b| from.saturating_add(b.saturating_mul(START_SECONDS)));
    let end = resume_end.max(ahead_end).min(len);
    (end > start).then(|| (start, end - start))
}

// The type a film is served as, by its name.
fn content_type(name: &str) -> &'static str {
    let lower = name.to_ascii_lowercase();
    let ext = lower.rsplit_once('.').map(|(_, e)| e).unwrap_or("");
    match ext {
        "mp4" | "m4v" => "video/mp4",
        "mkv" => "video/x-matroska",
        "webm" => "video/webm",
        "mov" => "video/quicktime",
        "avi" => "video/x-msvideo",
        "ogv" => "video/ogg",
        _ => "application/octet-stream",
    }
}

// What a torrent's description is kept by: a magnet's info hash, else the .torrent's address.
fn known_key(src: &str) -> String {
    match src.strip_prefix("magnet:?xt=urn:btih:") {
        Some(rest) => format!("btih:{}", rest.split('&').next().unwrap_or("").to_ascii_lowercase()),
        None => src.to_string(),
    }
}

// Descriptions fetched lately, the oldest let go first.
#[derive(Default)]
struct Known {
    entries: HashMap<String, (Instant, bytes::Bytes)>,
}

impl Known {
    fn bytes(&self) -> usize {
        self.entries.values().map(|(_, b)| b.len()).sum()
    }
}

impl Known {
    fn recall(&self, key: &str, now: Instant) -> Option<bytes::Bytes> {
        let (at, bytes) = self.entries.get(key)?;
        (now.saturating_duration_since(*at) < KNOWN_TIME).then(|| bytes.clone())
    }

    fn remember(&mut self, key: String, bytes: bytes::Bytes, now: Instant) {
        self.entries.retain(|_, (at, _)| now.saturating_duration_since(*at) < KNOWN_TIME);
        self.entries.insert(key, (now, bytes));
        while self.entries.len() > KNOWN_MOST || self.bytes() > KNOWN_BYTES {
            let oldest = self.entries.iter().min_by_key(|(_, (at, _))| *at).map(|(k, _)| k.clone());
            match oldest {
                Some(k) => self.entries.remove(&k),
                None => break,
            };
        }
    }
}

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

// An info hash, then only trackers and a name to show (dn=).
fn magnet_ok(rest: &str) -> bool {
    let mut parts = rest.split('&');
    let hash = parts.next().unwrap_or("");
    hash.len() == 40
        && hash.bytes().all(|b| b.is_ascii_hexdigit())
        && parts.all(|p| (p.starts_with("tr=") || p.starts_with("dn=")) && p.len() < 400)
}

// A magnet with only the trackers out on the internet: one on this device or the local network
// (by its address, or a name only a local network gives) is dropped, so a link can't have the
// helper knock on the router or a service here. Anything else is left as it is.
fn magnet_trackers_out(src: &str) -> String {
    let Some(rest) = src.strip_prefix("magnet:?xt=urn:btih:") else {
        return src.to_string();
    };
    let kept: Vec<&str> =
        rest.split('&').filter(|p| p.strip_prefix("tr=").is_none_or(|t| tracker_out(&decode(t)))).collect();
    format!("magnet:?xt=urn:btih:{}", kept.join("&"))
}

// Whether a tracker is out on the internet: udp, http or https, to a name or address that isn't
// this device's, the local network's, or one kept for no one.
fn tracker_out(url: &str) -> bool {
    let Ok(url) = reqwest::Url::parse(url) else {
        return false;
    };
    if !matches!(url.scheme(), "udp" | "http" | "https") {
        return false;
    }
    let Some(host) = url.host_str() else {
        return false;
    };
    let host = host.trim_start_matches('[').trim_end_matches(']').trim_end_matches('.').to_ascii_lowercase();
    if let Ok(ip) = host.parse::<std::net::IpAddr>() {
        return address_out(ip);
    }
    const LOCAL: [&str; 6] = ["localhost", "local", "lan", "home", "internal", "home.arpa"];
    !host.is_empty()
        && host.contains('.')
        && !LOCAL.iter().any(|l| host == *l || host.ends_with(&format!(".{l}")))
}

fn address_out(ip: std::net::IpAddr) -> bool {
    match ip {
        std::net::IpAddr::V4(v4) => {
            let [a, b, ..] = v4.octets();
            !(v4.is_private()
                || v4.is_loopback()
                || v4.is_link_local()
                || v4.is_unspecified()
                || v4.is_broadcast()
                || v4.is_multicast()
                || v4.is_documentation()
                || a == 0
                || a >= 240
                // Shared by a provider's customers (carrier-grade NAT).
                || (a == 100 && (64..128).contains(&b)))
        }
        std::net::IpAddr::V6(v6) => {
            if let Some(v4) = v6.to_ipv4_mapped() {
                return address_out(v4.into());
            }
            let first = v6.segments()[0];
            !(v6.is_loopback()
                || v6.is_unspecified()
                || v6.is_multicast()
                // Unique local (fc00::/7) and link-local (fe80::/10).
                || (first & 0xfe00) == 0xfc00
                || (first & 0xffc0) == 0xfe80)
        }
    }
}

// Every file of a torrent has a name that stays inside its folder wherever the helper runs: on
// Windows a drive (C:) or a stream (name:x) reaches past it, a name the system keeps for a device
// (CON, NUL, COM1...) opens that device, and trailing dots and spaces are dropped, so ".. " is
// "..". librqbit itself refuses only "..", "/" and "\" (Watcher's librqbit checks again before
// it writes, with the same check).
fn names_ok(list: &librqbit::ListOnlyResponse) -> bool {
    list.info.iter_file_details().all(|d| name_ok(&d.filename.to_vec()))
}

// A file name, as its parts, that stays inside the torrent's folder (see names_ok).
fn name_ok(parts: &[String]) -> bool {
    let mut path = PathBuf::new();
    for part in parts {
        // A part that's a path of its own (a drive, a root) would replace what came before.
        if part.is_empty() || std::path::Path::new(part).components().count() != 1 {
            return false;
        }
        path.push(part);
    }
    librqbit::storage::filesystem::name_stays_inside(&path)
}

// Why a torrent wouldn't open, when trying again won't help: it has no film in it, or the site
// says its .torrent is gone.
#[derive(Debug)]
enum Lasting {
    NoFilm,
    Gone,
    // A file name that could reach outside the torrent's folder (see names_ok).
    BadName,
}

impl std::fmt::Display for Lasting {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Lasting::NoFilm => "This torrent has no film in it",
            Lasting::Gone => "The site says this torrent is gone",
            Lasting::BadName => "This torrent names a file outside its folder",
        })
    }
}

impl std::error::Error for Lasting {}

// A wait that ran out (a magnet's description, a torrent getting going), which may not next time.
#[derive(Debug)]
struct TooSlow(&'static str);

impl std::fmt::Display for TooSlow {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.0)
    }
}

impl std::error::Error for TooSlow {}

// The answer to an /open that failed: for good (403, 404, 410), or perhaps not next time (504 for
// a wait that ran out, 502 for anything else).
fn open_failure(e: &anyhow::Error) -> (&'static str, &'static str) {
    if let Some(lasting) = e.downcast_ref::<Lasting>() {
        return match lasting {
            Lasting::NoFilm => ("404 Not Found", "This torrent has no film in it"),
            Lasting::Gone => ("410 Gone", "This torrent is gone"),
            Lasting::BadName => ("403 Forbidden", "This torrent names a file outside its folder"),
        };
    }
    if e.downcast_ref::<TooSlow>().is_some() {
        return ("504 Gateway Timeout", "It took too long");
    }
    ("502 Bad Gateway", "It wouldn't open")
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

// HTTPS goes through rustls with ring (Cargo.toml), the provider for the whole program; one
// already there is kept.
fn use_ring() {
    let _ = rustls::crypto::ring::default_provider().install_default();
}

// The client that fetches .torrent files, checking each redirect as it comes against the sites
// approved at that moment.
fn torrent_client(sites: Arc<RwLock<Vec<String>>>) -> anyhow::Result<reqwest::Client> {
    use_ring();
    let policy = reqwest::redirect::Policy::custom(move |attempt| {
        let ok = {
            let sites = sites.read().unwrap_or_else(|e| e.into_inner());
            hop_ok(attempt.url().as_str(), attempt.previous().len(), &sites)
        };
        if ok {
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
    let response = client.get(url).send().await?;
    // Not there (404) or gone for good (410): asking again won't bring it back.
    if matches!(response.status().as_u16(), 404 | 410) {
        return Err(Lasting::Gone.into());
    }
    let mut response = response.error_for_status()?;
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

// One file of a torrent the helper serves, wanted by the player, by a download, or by both: its
// name (for its type), its size, and its bitrate when the film's length is known.
struct Film {
    handle: Arc<ManagedTorrent>,
    playing: bool,
    kept: bool,
    // A kept film whose download is paused: nothing is fetched for it meanwhile.
    paused: bool,
    name: String,
    len: u64,
    bitrate: Option<u64>,
    // Where it resumes (start, length): fetched first, and needed to start.
    resume: Option<(u64, u64)>,
    // Where in the file it starts playing: 0, or where it resumes.
    from: u64,
    // Its speed, read at each /health.
    speeds: Speeds,
    // The number of the /open that last had it play: a /stop for an earlier one leaves it be.
    opened: u64,
    // Players' /film connections to it open now, and when one last opened or closed, or its
    // /health was last asked (see ORPHAN_TIME).
    readers: usize,
    seen: Instant,
}

impl Film {
    // Whether its torrent should fetch it: it plays, or a download wants it and isn't paused.
    fn wanted(&self) -> bool {
        self.playing || (self.kept && !self.paused)
    }
}

// A torrent peeked at and not opened, kept a while (PEEKED_TIME): what it was peeked at by (its
// known_key), and when last.
struct Peeked {
    id: usize,
    at: Instant,
    key: String,
}

// What a warm peek fetches ahead of Play: the film named (else the biggest video), with its
// length, and where it resumes.
#[derive(Clone, Copy, Default)]
struct Warm {
    file: Option<usize>,
    minutes: Option<usize>,
    at: Option<f64>,
}

struct Open {
    session: Arc<Session>,
    // The sites .torrent files may come from, as the app last said (/sites).
    sites: Arc<RwLock<Vec<String>>>,
    token: String,
    port: u16,
    client: OnceLock<reqwest::Client>,
    films: Mutex<HashMap<(usize, usize), Film>>,
    known: Mutex<Known>,
    // Torrents peeked at and not opened, kept a while, oldest first.
    peeked: Mutex<VecDeque<Peeked>>,
    // Torrents a peek is waiting on now, with when its wait ends: a second peek meanwhile waits
    // as long, rather than counting peers that haven't come yet.
    peeking: Mutex<HashMap<usize, Instant>>,
    // Places for /film connections open at once, and those of them downloads may take (see
    // FILM_READS_MOST).
    reads: Arc<Semaphore>,
    background_reads: Arc<Semaphore>,
    // Held while films are added, closed or deleted, so two changes at once can't delete a
    // torrent the other has just taken on. Shared, so a change carries on (settle) when the
    // request that made it is given up on.
    changing: Arc<tokio::sync::Mutex<()>>,
    // The number of the last /open (see Film::opened).
    opens: std::sync::atomic::AtomicU64,
    // Requests being answered now (a film being read is one), and when the last one came or
    // ended: what tells whether the helper is idle.
    asking: AtomicUsize,
    last_asked: Mutex<Instant>,
}

// A request being answered, from when it's taken until it's done (or its task is dropped).
struct Asking(Arc<Open>);

impl Asking {
    fn new(open: Arc<Open>) -> Self {
        open.asking.fetch_add(1, Ordering::SeqCst);
        *open.last_asked.lock().unwrap_or_else(|e| e.into_inner()) = Instant::now();
        Asking(open)
    }
}

impl Drop for Asking {
    fn drop(&mut self) {
        *self.0.last_asked.lock().unwrap_or_else(|e| e.into_inner()) = Instant::now();
        self.0.asking.fetch_sub(1, Ordering::SeqCst);
    }
}

// A player's /film connection to a film, from when it's served until it ends: counted on the film,
// which is seen as it opens and closes (see ORPHAN_TIME).
struct Reader<'a> {
    open: &'a Open,
    film: (usize, usize),
}

impl<'a> Reader<'a> {
    fn new(open: &'a Open, film: (usize, usize)) -> Self {
        if let Some(f) = open.films.lock().unwrap_or_else(|e| e.into_inner()).get_mut(&film) {
            f.readers += 1;
            f.seen = Instant::now();
        }
        Reader { open, film }
    }
}

impl Drop for Reader<'_> {
    fn drop(&mut self) {
        if let Some(f) = self.open.films.lock().unwrap_or_else(|e| e.into_inner()).get_mut(&self.film) {
            f.readers = f.readers.saturating_sub(1);
            f.seen = Instant::now();
        }
    }
}

// A torrent added for a request that may yet be given up on (the app stopped waiting, or a time
// limit passed): unless it's claimed by a film, it's deleted, rather than left fetching.
struct Unclaimed {
    open: Arc<Open>,
    id: usize,
    armed: bool,
}

impl Unclaimed {
    fn claim(mut self) {
        self.armed = false;
    }

    // Deleted now, unless a film uses it.
    async fn release(mut self) {
        self.armed = false;
        self.open.forget_unused(self.id).await;
    }
}

impl Drop for Unclaimed {
    fn drop(&mut self) {
        if !self.armed {
            return;
        }
        let (open, id) = (self.open.clone(), self.id);
        if let Ok(runtime) = tokio::runtime::Handle::try_current() {
            runtime.spawn(async move { open.forget_unused(id).await });
        }
    }
}

// A torrent's files, by name and size.
fn file_names(list: &librqbit::ListOnlyResponse) -> Vec<(String, u64)> {
    list.info.iter_file_details().map(|d| (d.filename.to_string(), d.len)).collect()
}

// The file the add-on named, if there is one, else the biggest video.
fn pick(names: &[(String, u64)], wanted: Option<usize>) -> Option<usize> {
    wanted
        .filter(|i| *i < names.len())
        .or_else(|| film_in(names.iter().map(|(n, l)| (n.as_str(), *l))))
}

impl Open {
    fn new(session: Arc<Session>, sites: Vec<String>, token: String, port: u16) -> Arc<Self> {
        Arc::new(Open {
            session,
            sites: Arc::new(RwLock::new(sites)),
            token,
            port,
            client: OnceLock::new(),
            films: Mutex::new(HashMap::new()),
            known: Mutex::new(Known::default()),
            peeked: Mutex::new(VecDeque::new()),
            peeking: Mutex::new(HashMap::new()),
            reads: Arc::new(Semaphore::new(FILM_READS_MOST)),
            background_reads: Arc::new(Semaphore::new(BACKGROUND_READS_MOST)),
            changing: Arc::new(tokio::sync::Mutex::new(())),
            opens: std::sync::atomic::AtomicU64::new(0),
            asking: AtomicUsize::new(0),
            last_asked: Mutex::new(Instant::now()),
        })
    }

    // Nothing asked for IDLE_TIME, nothing being answered, no film open (playing or kept, paused
    // or not), no torrent peeked at or being peeked at, and no torrent left in the session.
    fn idle(&self, now: Instant) -> bool {
        let last = *self.last_asked.lock().unwrap_or_else(|e| e.into_inner());
        self.asking.load(Ordering::SeqCst) == 0
            && now.saturating_duration_since(last) >= IDLE_TIME
            && self.films.lock().unwrap_or_else(|e| e.into_inner()).is_empty()
            && self.peeked.lock().unwrap_or_else(|e| e.into_inner()).is_empty()
            && self.peeking.lock().unwrap_or_else(|e| e.into_inner()).values().all(|end| *end <= now)
            && self.session.with_torrents(|all| all.count()) == 0
    }

    fn sites(&self) -> Vec<String> {
        self.sites.read().unwrap_or_else(|e| e.into_inner()).clone()
    }

    // The sites approved from now on, for .torrent files and the redirects to them alike.
    fn set_sites(&self, sites: Vec<String>) {
        *self.sites.write().unwrap_or_else(|e| e.into_inner()) = sites;
    }

    fn client(&self) -> anyhow::Result<&reqwest::Client> {
        if let Some(client) = self.client.get() {
            return Ok(client);
        }
        let built = torrent_client(self.sites.clone())?;
        Ok(self.client.get_or_init(|| built))
    }

    // The torrent's own description: its files, and the bytes to add it by. One fetched lately
    // (a peek before the open) is read from memory; a magnet's that doesn't come in time is given
    // up on.
    async fn list(&self, src: &str) -> anyhow::Result<librqbit::ListOnlyResponse> {
        match tokio::time::timeout(METADATA_TIME, self.describe(src)).await {
            Ok(listed) => listed,
            Err(_) => Err(TooSlow("No description of the torrent in time").into()),
        }
    }

    async fn describe(&self, src: &str) -> anyhow::Result<librqbit::ListOnlyResponse> {
        let key = known_key(src);
        let remembered = self.known.lock().unwrap_or_else(|e| e.into_inner()).recall(&key, Instant::now());
        let source = match remembered {
            Some(bytes) => AddTorrent::from_bytes(bytes),
            None if src.starts_with("https://") => AddTorrent::from_bytes(fetch(self.client()?, src).await?),
            None => AddTorrent::from_url(src.to_string()),
        };
        let listed = self
            .session
            .add_torrent(
                source,
                Some(AddTorrentOptions {
                    list_only: true,
                    peer_opts: Some(peer_options()),
                    ..Default::default()
                }),
            )
            .await?;
        let AddTorrentResponse::ListOnly(list) = listed else {
            anyhow::bail!("Unexpected answer");
        };
        self.known.lock().unwrap_or_else(|e| e.into_inner()).remember(key, list.torrent_bytes.clone(), Instant::now());
        Ok(list)
    }

    // A torrent nothing plays or keeps is deleted, with what it downloaded.
    async fn forget_unused(&self, id: usize) {
        let _changing = self.changing.lock().await;
        let used = self.films.lock().unwrap_or_else(|e| e.into_inner()).keys().any(|(torrent, _)| *torrent == id);
        if !used {
            let _ = self.session.delete(id.into(), true).await;
        }
    }

    // How many people share a torrent, before it's opened: it joins for `wait` with none of its
    // files wanted, so nothing of the film is fetched, and counts who answered. It then stays a
    // couple of minutes (PEEKED_TIME), so that Play finds its peers already there. A torrent
    // already here (playing, a download, or peeked at lately) is only read, never touched; one a
    // film opened meanwhile is left to it. A peek while another of the same torrent still waits
    // for its peers waits as long.
    //
    // [warm]: the film's first and last bytes, and where it starts playing, are fetched too, and
    // its peers kept rather than let go once counted, for a Play soon after.
    async fn peek(
        self: &Arc<Self>,
        src: &str,
        wait: Duration,
        more_peers: bool,
        warm: Option<Warm>,
    ) -> anyhow::Result<String> {
        let list = self.list(src).await?;
        if !names_ok(&list) {
            return Err(Lasting::BadName.into());
        }
        let names = file_names(&list);
        let added = self
            .session
            .add_torrent(
                AddTorrent::from_bytes(list.torrent_bytes),
                Some(AddTorrentOptions {
                    only_files: Some(Vec::new()),
                    sub_folder: Some(list.info_hash.as_string()),
                    peer_opts: Some(peer_options()),
                    trackers: extra_trackers(more_peers, list.info.info().private),
                    ..Default::default()
                }),
            )
            .await?;
        let new = matches!(added, AddTorrentResponse::Added(..));
        let handle = added.into_handle().ok_or_else(|| anyhow::anyhow!("Not added"))?;
        let id = handle.id();
        let unclaimed = new.then(|| Unclaimed { open: self.clone(), id, armed: true });
        let warm_up = async {
            let Some(warm) = warm else {
                return;
            };
            // Checked first (a moment, with nothing of it here yet); one a film opened meanwhile
            // is left to it.
            let started = tokio::time::timeout(wait, handle.wait_until_initialized()).await;
            let in_use = self.films.lock().unwrap_or_else(|e| e.into_inner()).keys().any(|(torrent, _)| *torrent == id);
            if matches!(started, Ok(Ok(()))) && !in_use {
                warm_film(&handle, &names, warm);
            }
        };
        if new {
            let until = Instant::now() + wait;
            {
                let mut peeking = self.peeking.lock().unwrap_or_else(|e| e.into_inner());
                peeking.retain(|_, end| *end > Instant::now());
                peeking.insert(id, until);
            }
            tokio::join!(tokio::time::sleep(wait), warm_up);
        } else {
            let until = self.peeking.lock().unwrap_or_else(|e| e.into_inner()).get(&id).copied();
            if let Some(until) = until {
                tokio::time::sleep_until(until.into()).await;
            }
            warm_up.await;
        }
        let json = reading(&handle, true).json(None);
        let again = !new && self.peeked.lock().unwrap_or_else(|e| e.into_inner()).iter().any(|p| p.id == id);
        if let Some(unclaimed) = unclaimed {
            unclaimed.claim();
        }
        if new || again {
            self.keep_peeked(id, known_key(src)).await;
        }
        Ok(json)
    }

    // A torrent peeked at is kept PEEKED_TIME from now, unless a film opens it meanwhile; the
    // oldest beyond PEEKED_MOST goes now.
    async fn keep_peeked(self: &Arc<Self>, id: usize, key: String) {
        let now = Instant::now();
        let over: Vec<usize> = {
            let mut peeked = self.peeked.lock().unwrap_or_else(|e| e.into_inner());
            peeked.retain(|p| p.id != id);
            peeked.push_back(Peeked { id, at: now, key });
            let extra = peeked.len().saturating_sub(PEEKED_MOST);
            peeked.drain(..extra).map(|p| p.id).collect()
        };
        for old in over {
            self.forget_unused(old).await;
        }
        let open = self.clone();
        tokio::spawn(async move {
            tokio::time::sleep(PEEKED_TIME).await;
            open.expire_peeked(id, now).await;
        });
    }

    // The torrent peeked at [when] goes, unless it was peeked at again since (a later wait looks
    // after it) or a film opened it.
    async fn expire_peeked(&self, id: usize, when: Instant) {
        let due = {
            let mut peeked = self.peeked.lock().unwrap_or_else(|e| e.into_inner());
            let at = peeked.iter().position(|p| p.id == id && p.at == when);
            at.and_then(|at| peeked.remove(at)).is_some()
        };
        if due {
            self.forget_unused(id).await;
        }
    }

    // A torrent kept after a peek is taken by a film being opened: true if it was one.
    fn take_peeked(&self, id: usize) -> bool {
        let mut peeked = self.peeked.lock().unwrap_or_else(|e| e.into_inner());
        let before = peeked.len();
        peeked.retain(|p| p.id != id);
        peeked.len() != before
    }

    // A torrent peeked at is no longer wanted (the page that peeked closed): it goes now, unless
    // a film opened it.
    async fn unpeek(&self, src: &str) {
        let key = known_key(src);
        let gone: Vec<usize> = {
            let mut peeked = self.peeked.lock().unwrap_or_else(|e| e.into_inner());
            let gone = peeked.iter().filter(|p| p.key == key).map(|p| p.id).collect();
            peeked.retain(|p| p.key != key);
            gone
        };
        for id in gone {
            self.forget_unused(id).await;
        }
    }

    async fn add(
        self: &Arc<Self>,
        src: &str,
        wanted: Option<usize>,
        keep: bool,
        more_peers: bool,
        minutes: Option<usize>,
        at: Option<f64>,
    ) -> anyhow::Result<String> {
        let list = self.list(src).await?;
        if !names_ok(&list) {
            return Err(Lasting::BadName.into());
        }
        let mut names = file_names(&list);
        let file = pick(&names, wanted).ok_or(Lasting::NoFilm)?;
        let (name, len) = names.swap_remove(file);
        let rate = bitrate(len, minutes);
        let trackers = extra_trackers(more_peers, list.info.info().private);
        // A torrent already here (another episode of the same pack, or the film a download is
        // fetching) comes back as it is; its files are brought in line below. Each torrent has a
        // folder of its own, so two films of the same name never share a file.
        let added = self
            .session
            .add_torrent(
                AddTorrent::from_bytes(list.torrent_bytes),
                Some(AddTorrentOptions {
                    only_files: Some(vec![file]),
                    overwrite: true,
                    sub_folder: Some(list.info_hash.as_string()),
                    peer_opts: Some(peer_options()),
                    trackers,
                    ..Default::default()
                }),
            )
            .await?;
        let new = matches!(added, AddTorrentResponse::Added(..));
        let handle = added.into_handle().ok_or_else(|| anyhow::anyhow!("Not added"))?;
        let id = handle.id();
        // One kept after a peek is this film's now, its peers already there.
        let peeked = self.take_peeked(id);
        // One that never gets going, or that the app stops waiting for, isn't left fetching; one
        // already in use is left alone.
        let unclaimed = (new || peeked).then(|| Unclaimed { open: self.clone(), id, armed: true });
        let started = tokio::time::timeout(START_TIME, handle.wait_until_initialized()).await;
        if !matches!(started, Ok(Ok(_))) {
            if let Some(unclaimed) = unclaimed {
                unclaimed.release().await;
            }
            return Err(match started {
                Ok(Err(e)) => e,
                _ => TooSlow("The torrent didn't start in time").into(),
            });
        }
        let point = resume_point(at, len, minutes);
        let resume = resume_span(at, len, minutes);
        if !keep {
            // The film's header and index first, with where it starts playing (where it resumes,
            // and START_SECONDS of it from there), and as much ahead of the playhead as its
            // bitrate needs.
            let _ = handle.stream_edges_first(file, EDGE_BYTES);
            let (from, bytes) = first_span(point, len, rate).unwrap_or((0, 0));
            let _ = handle.stream_span_first(file, from, bytes);
            let _ = handle.set_stream_read_ahead(read_ahead(rate));
        }
        let changing = self.changing.clone().lock_owned().await;
        // Deleted while it was starting, by an open that no longer wanted it.
        if self.session.get(id.into()).is_none() {
            anyhow::bail!("The torrent was closed meanwhile");
        }
        // One film plays at a time: whatever was playing before stops, and is deleted unless a
        // download keeps it, so a long evening doesn't keep every film fetching and filling the
        // disk. A download is kept until it's closed, whatever plays meanwhile.
        let number = self.opens.fetch_add(1, Ordering::SeqCst) + 1;
        let touched: HashSet<usize> = {
            let mut films = self.films.lock().unwrap_or_else(|e| e.into_inner());
            let mut touched: HashSet<usize> = HashSet::from([id]);
            if !keep {
                for ((torrent, _), other) in films.iter_mut() {
                    if other.playing {
                        other.playing = false;
                        touched.insert(*torrent);
                    }
                }
            }
            let film = films.entry((id, file)).or_insert(Film {
                handle: handle.clone(),
                playing: false,
                kept: false,
                paused: false,
                name,
                len,
                bitrate: None,
                resume: None,
                from: 0,
                speeds: Speeds::default(),
                opened: 0,
                readers: 0,
                seen: Instant::now(),
            });
            if rate.is_some() {
                film.bitrate = rate;
            }
            if keep {
                // Opened again, a paused download carries on.
                film.kept = true;
                film.paused = false;
            } else {
                film.playing = true;
                film.opened = number;
                film.seen = Instant::now();
                film.resume = resume;
                film.from = point.unwrap_or(0);
                // The speed it starts by is measured from now.
                film.speeds = Speeds::default();
                let (by_file, bytes) = film_bytes(&handle, file)?;
                film.speeds.add(Instant::now(), by_file, bytes);
            }
            films.retain(|_, f| f.playing || f.kept);
            touched
        };
        if let Some(unclaimed) = unclaimed {
            unclaimed.claim();
        }
        // In a task of its own, still holding `changing`: an app that stops waiting now (which
        // drops this request) must not leave the film before fetching, or its torrent running.
        let open = self.clone();
        let settled = tokio::spawn(async move {
            open.settle(touched).await;
            drop(changing);
        });
        let _ = settled.await;
        // A download reads its film in the background, never taking the pieces a player waits on.
        // A player's address carries this open's number, for its /stop.
        Ok(format!(
            "http://127.0.0.1:{}/film/{id}/{file}?token={}{}",
            self.port,
            self.token,
            if keep { "&background=1".to_string() } else { format!("&open={number}") }
        ))
    }

    // Films playing that no player has read or asked after for ORPHAN_TIME by [now]: each with
    // the /open that had it play, for its stop.
    fn orphaned(&self, now: Instant) -> Vec<(usize, usize, u64)> {
        self.films
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .iter()
            .filter(|(_, f)| f.playing && f.readers == 0)
            .filter(|(_, f)| now.saturating_duration_since(f.seen) >= ORPHAN_TIME)
            .map(|((id, file), f)| (*id, *file, f.opened))
            .collect()
    }

    // The player is done with a film (it closed, or moved to another kind of copy): it stops,
    // and is deleted with what it downloaded unless a download keeps it. One that isn't playing
    // (another has opened since) is left as it is, as is one opened again since the /open
    // numbered [open] (the player that closed sent this late).
    async fn stop(&self, id: usize, file: usize, open: Option<u64>) {
        let _changing = self.changing.lock().await;
        {
            let mut films = self.films.lock().unwrap_or_else(|e| e.into_inner());
            if let Some(film) = films.get_mut(&(id, file)) {
                if open.is_some_and(|n| n != film.opened) {
                    return;
                }
                film.playing = false;
            }
            films.retain(|_, f| f.playing || f.kept);
        }
        self.settle(HashSet::from([id])).await;
    }

    // A download is paused (by hand, or waiting for Wi-Fi): its film is no longer fetched, and a
    // torrent with nothing else wanted stops, keeping what it has, until the film is opened
    // again.
    async fn pause(&self, id: usize, file: usize) {
        let _changing = self.changing.lock().await;
        if let Some(film) = self.films.lock().unwrap_or_else(|e| e.into_inner()).get_mut(&(id, file)) {
            film.paused = film.kept;
        }
        self.settle(HashSet::from([id])).await;
    }

    // A download is done with its film: it goes, unless it's playing.
    async fn close(&self, id: usize, file: usize) {
        let _changing = self.changing.lock().await;
        {
            let mut films = self.films.lock().unwrap_or_else(|e| e.into_inner());
            if let Some(film) = films.get_mut(&(id, file)) {
                film.kept = false;
            }
            films.retain(|_, f| f.playing || f.kept);
        }
        self.settle(HashSet::from([id])).await;
    }

    // Each torrent fetches only the files still wanted from it, and one nothing wants any more is
    // deleted, with what it downloaded. One kept only by paused downloads stops, keeping what it
    // has; wanted again, it carries on. Called holding `changing`.
    async fn settle(&self, torrents: HashSet<usize>) {
        for id in torrents {
            let (handle, wanted) = {
                let films = self.films.lock().unwrap_or_else(|e| e.into_inner());
                let mine = films.iter().filter(|((torrent, _), _)| *torrent == id);
                let wanted: HashSet<usize> =
                    mine.clone().filter(|(_, f)| f.wanted()).map(|((_, file), _)| *file).collect();
                (mine.map(|(_, f)| f.handle.clone()).next(), wanted)
            };
            let Some(handle) = handle else {
                let _ = self.session.delete(id.into(), true).await;
                continue;
            };
            // A film no longer wanted (or one only peeked at) has its first and last bytes, and
            // where it starts, no longer put first.
            let count = handle.with_metadata(|m| m.file_infos.len()).unwrap_or(0);
            for gone in (0..count).filter(|f| !wanted.contains(f)) {
                let _ = handle.stream_edges_first(gone, 0);
                let _ = handle.stream_span_first(gone, 0, 0);
            }
            if wanted.is_empty() {
                if !handle.is_paused() {
                    let _ = self.session.pause(&handle).await;
                }
                continue;
            }
            let chosen: HashSet<usize> = handle.only_files().unwrap_or_default().into_iter().collect();
            if chosen != wanted {
                let _ = self.session.update_only_files(&handle, &wanted).await;
            }
            if handle.is_paused() {
                let _ = self.session.unpause(&handle).await;
            }
        }
    }

    // How a film's torrent is doing, for the app to judge it by (see Reading), and whether it can
    // start. [minutes], the film's length, gives its bitrate if open didn't. None for a film not
    // open.
    fn health(
        &self,
        id: usize,
        file: usize,
        minutes: Option<usize>,
    ) -> anyhow::Result<Option<String>> {
        let (handle, len, rate, resume, from, speed) = {
            let mut films = self.films.lock().unwrap_or_else(|e| e.into_inner());
            let Some(film) = films.get_mut(&(id, file)) else {
                return Ok(None);
            };
            if let Some(rate) = bitrate(film.len, minutes) {
                if film.bitrate != Some(rate) {
                    film.bitrate = Some(rate);
                    if film.playing {
                        let _ = film.handle.set_stream_read_ahead(read_ahead(Some(rate)));
                    }
                }
            }
            film.seen = Instant::now();
            let (by_file, bytes) = film_bytes(&film.handle, file)?;
            film.speeds.add(Instant::now(), by_file, bytes);
            (film.handle.clone(), film.len, film.bitrate, film.resume, film.from, film.speeds.speed())
        };
        let ready = |start: u64, bytes: u64| handle.file_range_ready(file, start, bytes).unwrap_or(false);
        let gate = Gate {
            head: ready(0, EDGE_BYTES) && resume.is_none_or(|(start, bytes)| ready(start, bytes)),
            tail: ready(len.saturating_sub(EDGE_BYTES), EDGE_BYTES),
            ahead: rate.is_some_and(|r| ready(from, r.saturating_mul(START_SECONDS))),
            bitrate: rate,
            steady: speed.and_then(|(s, steady)| steady.then_some(s)),
        };
        let mut now = reading(&handle, false);
        // The speed shown is the one over the last few seconds too, once there is one, and what's
        // here is of this film, not of every file wanted from its torrent.
        if let Some((s, _)) = speed {
            now.speed = s;
        }
        now.have = film_have(&handle, file).min(len);
        now.total = len;
        Ok(Some(now.json(Some(&gate))))
    }

    // A place for a /film connection, among those open at once (see FILM_READS_MOST); a download
    // also takes one of its own. None if none came free in READ_WAIT.
    async fn read_places(&self, background: bool) -> Option<(Option<OwnedSemaphorePermit>, OwnedSemaphorePermit)> {
        let wait = async {
            let own = match background {
                true => Some(self.background_reads.clone().acquire_owned().await.ok()?),
                false => None,
            };
            Some((own, self.reads.clone().acquire_owned().await.ok()?))
        };
        tokio::time::timeout(READ_WAIT, wait).await.ok().flatten()
    }

    async fn serve(
        &self,
        id: usize,
        file: usize,
        range: Option<Range>,
        background: bool,
        socket: &mut TcpStream,
    ) -> anyhow::Result<()> {
        let found = self
            .films
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(&(id, file))
            .map(|f| (f.handle.clone(), content_type(&f.name)));
        let Some((handle, kind)) = found else {
            return reply(socket, "404 Not Found", "text/plain", "Not found").await;
        };
        // A player reading it: it isn't left behind (see ORPHAN_TIME) while this is open.
        let _reader = (!background).then(|| Reader::new(self, (id, file)));
        let Some(_places) = self.read_places(background).await else {
            return reply(socket, "503 Service Unavailable", "text/plain", "Too many at once").await;
        };
        let mut stream = handle.stream(file).await?;
        if background {
            stream.set_background(true);
        }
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
                "HTTP/1.1 206 Partial Content\r\nContent-Type: {kind}\r\nAccept-Ranges: bytes\r\nContent-Length: {length}\r\nContent-Range: bytes {start}-{end}/{total}\r\nConnection: close\r\n\r\n"
            )
        } else {
            format!(
                "HTTP/1.1 200 OK\r\nContent-Type: {kind}\r\nAccept-Ranges: bytes\r\nContent-Length: {total}\r\nConnection: close\r\n\r\n"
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

// A warm peek: the film's first and last bytes, and where it starts playing, fetched ahead of
// Play. librqbit keeps a torrent's peers while a file's ends are wanted, so they're there for
// Play too. Any other file of it warmed before no longer is.
fn warm_film(handle: &ManagedTorrent, names: &[(String, u64)], warm: Warm) {
    let Some(file) = pick(names, warm.file) else {
        return;
    };
    for other in (0..names.len()).filter(|f| *f != file) {
        let _ = handle.stream_edges_first(other, 0);
        let _ = handle.stream_span_first(other, 0, 0);
    }
    let len = names[file].1;
    let point = resume_point(warm.at, len, warm.minutes);
    let _ = handle.stream_edges_first(file, EDGE_BYTES);
    let (from, bytes) = first_span(point, len, bitrate(len, warm.minutes)).unwrap_or((0, 0));
    let _ = handle.stream_span_first(file, from, bytes);
}

// How peers are reached, for films that play, downloads, peeks and a magnet's description alike. Each keeps librqbit's
// 128 requests waiting: fewer capped what one peer far away could send (32 held a peer 150 ms
// away to about 3 MB/s, against 12 or more with 128), and made seeks no quicker.
fn peer_options() -> PeerConnectionOptions {
    PeerConnectionOptions {
        connect_timeout: Some(CONNECT_TIME),
        // Only peers that explicitly advertise a larger reqq and deliver quickly use it.
        max_request_window: Some(if cfg!(target_os = "android") { 256 } else { 512 }),
        ..Default::default()
    }
}

// What a film has fetched so far, to tell its speed by: every byte its torrent fetched from peers,
// when the film is all that's wanted of it, which counts each part of a piece as it comes; else
// the film's own received chunks, so another file wanted from the same torrent (an episode
// downloading) doesn't pass for the film's speed.
fn film_bytes(handle: &ManagedTorrent, file: usize) -> anyhow::Result<(bool, u64)> {
    if handle.only_files().is_some_and(|only| only == [file]) {
        return Ok((
            false,
            handle.stats().live.map(|l| l.snapshot.fetched_bytes).unwrap_or(0),
        ));
    }
    Ok((true, handle.file_received_bytes(file)?))
}

// The bytes of a torrent's file that are here and checked.
fn film_have(handle: &ManagedTorrent, file: usize) -> u64 {
    handle.stats().file_progress.get(file).copied().unwrap_or(0)
}

// A torrent's peers and speed now, as /health and /peek give them: peers sending to us now (and
// how many of them have the whole thing), peers still being reached, every peer heard of, the
// speed in bytes a second, and the bytes here of the bytes wanted (for /health, of the film); and
// whether the torrent is running at all ("live"): a paused download's has no peers or speed to
// read, which says nothing of whether anyone shares it.
struct Reading {
    running: bool,
    live: u32,
    seeders: u32,
    connecting: u32,
    seen: u32,
    speed: u64,
    have: u64,
    total: u64,
}

// Whether a film can start (/health): its first and last bytes here (and where it resumes),
// START_SECONDS of it here from where it starts playing, its bitrate if known, and its speed over
// the last second or more, once that's been seen.
struct Gate {
    head: bool,
    tail: bool,
    ahead: bool,
    bitrate: Option<u64>,
    steady: Option<u64>,
}

// [idle_seeders]: also count the seeders let go once their pieces were known (a torrent with
// nothing wanted, as when peeking, lets them go at once).
fn reading(handle: &ManagedTorrent, idle_seeders: bool) -> Reading {
    let stats = handle.stats();
    let (live, seeders, connecting, seen, speed) = match &stats.live {
        Some(l) => {
            let p = &l.snapshot.peer_stats;
            let speed = (l.download_speed.mbps * 1024.0 * 1024.0).max(0.0) as u64;
            let seeders = p.live_seeders + if idle_seeders { p.not_needed_seeders } else { 0 };
            (p.live, seeders, p.connecting + p.queued, p.seen, speed)
        }
        None => (0, 0, 0, 0, 0),
    };
    Reading {
        running: stats.live.is_some(),
        live,
        seeders,
        connecting,
        seen,
        speed,
        have: stats.progress_bytes,
        total: stats.total_bytes,
    }
}

impl Reading {
    // As JSON; with a gate, also "head" and "tail" (the film's first and last bytes are here),
    // "bitrate" (bytes a second, 0 when not known) and "ready" (it can start: see can_start).
    fn json(&self, gate: Option<&Gate>) -> String {
        let Reading { running, live, seeders, connecting, seen, speed, have, total } = self;
        let mut out = format!(
            "{{\"peers\":{live},\"seeders\":{seeders},\"connecting\":{connecting},\"seen\":{seen},\"speed\":{speed},\"have\":{have},\"total\":{total},\"live\":{running}"
        );
        if let Some(g) = gate {
            let ready = can_start(g.head, g.tail, g.ahead, g.steady, g.bitrate, *have, *total);
            out += &format!(
                ",\"head\":{},\"tail\":{},\"bitrate\":{},\"ready\":{ready}",
                g.head,
                g.tail,
                g.bitrate.unwrap_or(0)
            );
        }
        out.push('}');
        out
    }
}

// How long a peek waits for peers: what was asked, within a few seconds either way.
fn peek_wait(asked: Option<usize>) -> Duration {
    Duration::from_secs(asked.unwrap_or(6).clamp(2, 15) as u64)
}

// The work a request asked for, unless the app hangs up first (it stopped waiting): then the
// work is dropped, and whatever it added is let go (Unclaimed).
async fn unless_gone<T>(socket: &mut TcpStream, work: impl std::future::Future<Output = T>) -> Option<T> {
    let mut probe = [0u8; 1];
    tokio::select! {
        out = work => Some(out),
        _ = socket.read(&mut probe) => None,
    }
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
    let flag = |name: &str| asked.get(name).map(String::as_str) == Some("1");
    let at = asked.get("at").and_then(|a| a.parse::<f64>().ok());
    // The torrent and file a request names, for those that need them.
    let film = (number("id"), number("file"));
    if path.starts_with("/open?") {
        let src = asked.get("src").map(String::as_str).unwrap_or("");
        if !approved(src, &open.sites()) {
            return reply(&mut socket, "403 Forbidden", "text/plain", "Not an approved source").await;
        }
        let src = magnet_trackers_out(src);
        let work = open.add(&src, number("file"), flag("keep"), flag("more"), number("minutes"), at);
        return match unless_gone(&mut socket, work).await {
            Some(Ok(url)) => reply(&mut socket, "200 OK", "text/plain", &url).await,
            Some(Err(e)) => {
                let (status, why) = open_failure(&e);
                reply(&mut socket, status, "text/plain", why).await
            }
            None => Ok(()),
        };
    }
    if path.starts_with("/peek?") {
        let src = asked.get("src").map(String::as_str).unwrap_or("");
        if !approved(src, &open.sites()) {
            return reply(&mut socket, "403 Forbidden", "text/plain", "Not an approved source").await;
        }
        let warm = flag("warm").then(|| Warm { file: number("file"), minutes: number("minutes"), at });
        let src = magnet_trackers_out(src);
        let work = open.peek(&src, peek_wait(number("wait")), flag("more"), warm);
        return match unless_gone(&mut socket, work).await {
            Some(Ok(json)) => reply(&mut socket, "200 OK", "application/json", &json).await,
            Some(Err(_)) => reply(&mut socket, "502 Bad Gateway", "text/plain", "It wouldn't open").await,
            None => Ok(()),
        };
    }
    if path.starts_with("/unpeek?") {
        open.unpeek(asked.get("src").map(String::as_str).unwrap_or("")).await;
        return reply(&mut socket, "200 OK", "text/plain", "Let go").await;
    }
    if path.starts_with("/sites?") {
        open.set_sites(site_list(asked.get("list").map(String::as_str)));
        return reply(&mut socket, "200 OK", "text/plain", "Approved").await;
    }
    for (asks, done) in [("/stop?", "Stopped"), ("/pause?", "Paused"), ("/close?", "Closed")] {
        if !path.starts_with(asks) {
            continue;
        }
        let (Some(id), Some(file)) = film else {
            return reply(&mut socket, "400 Bad Request", "text/plain", "Which film?").await;
        };
        match asks {
            "/stop?" => open.stop(id, file, asked.get("open").and_then(|n| n.parse().ok())).await,
            "/pause?" => open.pause(id, file).await,
            _ => open.close(id, file).await,
        }
        return reply(&mut socket, "200 OK", "text/plain", done).await;
    }
    if path.starts_with("/health?") {
        let (Some(id), Some(file)) = film else {
            return reply(&mut socket, "400 Bad Request", "text/plain", "Which film?").await;
        };
        return match open.health(id, file, number("minutes")) {
            Ok(Some(json)) => reply(&mut socket, "200 OK", "application/json", &json).await,
            Ok(None) => reply(&mut socket, "404 Not Found", "text/plain", "Not open").await,
            Err(_error) => {
                reply(
                    &mut socket,
                    "500 Internal Server Error",
                    "text/plain",
                    "Could not read torrent health",
                )
                .await
            }
        };
    }
    match film_path(&path) {
        Some((id, file)) => open.serve(id, file, range, flag("background"), &mut socket).await,
        None => reply(&mut socket, "404 Not Found", "text/plain", "Not found").await,
    }
}

// The sites to take .torrent files from: the list given ("a.org,b.org"; one given empty, or ",",
// is none at all), else, with no list given, the ones Watcher starts with. Only plain host names
// are kept.
pub fn site_list(list: Option<&str>) -> Vec<String> {
    match list {
        Some(list) => list
            .split(',')
            .map(|s| s.trim().to_lowercase())
            .filter(|s| !s.is_empty() && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-'))
            .collect(),
        None => STARTING_SITES.iter().map(|s| s.to_string()).collect(),
    }
}

// Peers come from trackers (the torrent's own and the built-in ones, TRACKERS) and the DHT.
// Unless OPEN_TO_NETWORK, the helper only ever connects out to peers: with no local discovery or
// listening port, nothing waits for them to connect in. Nothing is kept between runs, and nothing
// is shared: the helper never tells a peer it has a piece, and answers no request for one.
// [ipv4_only]: the DHT, and peers, on IPv4 alone.
fn session_options(ipv4_only: bool) -> SessionOptions {
    SessionOptions {
        dht: USE_DHT.then(|| DhtSessionConfig { persistence: None, ..Default::default() }),
        listen: OPEN_TO_NETWORK.then(|| ListenerOptions {
            enable_upnp_port_forwarding: true,
            ..Default::default()
        }),
        disable_local_service_discovery: !OPEN_TO_NETWORK,
        disable_upload: true,
        ipv4_only,
        trackers: default_trackers(),
        persistence: None,
        fastresume: false,
        client_name_and_version: Some(format!("Watcher {}", env!("CARGO_PKG_VERSION"))),
        // Reads of the disk at once (see DISK_READS_MOST).
        runtime_worker_threads: Some(DISK_READS_MOST),
        // Trackers over HTTPS are checked against the certificates Android trusts: the system's
        // own checker isn't set up for the helper, and would stop it.
        #[cfg(target_os = "android")]
        tls_certs_only: Some(android::trusted()),
        ..Default::default()
    }
}

// The helper itself: empties [folder] and downloads into it, listens on this device alone, gives
// [ready] its port, and serves until [stop] finishes or it has been idle (see IDLE_TIME). Then it
// tells [ending], stops taking requests, and deletes what it downloaded.
pub async fn run(
    folder: PathBuf,
    token: String,
    sites: Vec<String>,
    ready: impl FnOnce(u16),
    stop: impl std::future::Future<Output = ()>,
    ending: impl FnOnce(),
) -> anyhow::Result<()> {
    anyhow::ensure!(token.len() >= 16, "the token is too short");
    use_ring();
    let _ = std::fs::remove_dir_all(&folder);
    std::fs::create_dir_all(&folder)?;
    // Only this account can look inside, on a computer others share.
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&folder, std::fs::Permissions::from_mode(0o700))?;
    }
    let session = match Session::new_with_opts(folder.clone(), session_options(false)).await {
        Ok(session) => session,
        // A device with IPv6 switched off (a kernel started without it): the DHT can't take
        // [::], so it's started on IPv4 alone.
        Err(_) if USE_DHT => Session::new_with_opts(folder.clone(), session_options(true)).await?,
        Err(e) => return Err(e),
    };
    let listener = TcpListener::bind(("127.0.0.1", 0)).await?;
    let port = listener.local_addr()?.port();
    let open = Open::new(session, sites, token, port);
    ready(port);

    let serving = async {
        loop {
            // A connection the player dropped mid-seek, or a moment with too many open files,
            // fails just that one connection; the helper carries on for the rest.
            let socket = match listener.accept().await {
                Ok((socket, _)) => socket,
                Err(_) => {
                    tokio::time::sleep(std::time::Duration::from_millis(50)).await;
                    continue;
                }
            };
            // Counted from here, so the helper isn't idle while it's answered.
            let asking = Asking::new(open.clone());
            tokio::spawn(async move {
                let _ = handle(asking.0.clone(), socket).await;
                drop(asking);
            });
        }
    };
    let idle = async {
        loop {
            tokio::time::sleep(IDLE_CHECK).await;
            // A film whose player went without a /stop stops now.
            for (id, file, opened) in open.orphaned(Instant::now()) {
                open.stop(id, file, Some(opened)).await;
            }
            if open.idle(Instant::now()) {
                return;
            }
        }
    };
    tokio::select! {
        _ = serving => {}
        _ = stop => {}
        _ = idle => {}
    }
    ending();
    drop(listener);
    // Leaves taking the downloads with it, the torrent library's own work stopped.
    open.session.stop().await;
    let _ = std::fs::remove_dir_all(&folder);
    Ok(())
}

// On Android the app loads this as a library and calls this, rather than starting a program:
// the helper runs on threads of its own inside the app, until it has been idle a while (see
// IDLE_TIME). Returns its port, or 0 if it wouldn't start in time, and writes the token it keeps
// to (NUL-terminated, in [token_out], [token_out_len] bytes long) and which run of the helper it
// is (its generation, in [generation_out]; see watcher_torrent_running). Called again while it
// runs (from a new Flutter engine, say, after the app was closed with Back and opened again), it
// gives the port, token and generation it already has, not the token given. Once it has ended, it
// starts a new one with the token given, first waiting for the last one to finish ending or one
// still starting to finish starting. [sites] may be empty (the starting ones), or "," for none.
//
// The torrent library reads no home folder: nothing of it is kept (persistence is off), so no
// environment variable is set for it while the app's other threads run.
///
/// # Safety
/// [folder], [token] and [sites] are each a NUL-terminated UTF-8 string that stays valid for the
/// call; [token_out] has room for [token_out_len] bytes, and [generation_out] for a u64.
#[no_mangle]
pub unsafe extern "C" fn watcher_torrent_start(
    folder: *const std::ffi::c_char,
    token: *const std::ffi::c_char,
    sites: *const std::ffi::c_char,
    token_out: *mut std::ffi::c_char,
    token_out_len: usize,
    generation_out: *mut u64,
) -> u16 {
    let text = |p: *const std::ffi::c_char| -> Option<String> {
        if p.is_null() {
            return None;
        }
        unsafe { std::ffi::CStr::from_ptr(p) }.to_str().ok().map(str::to_string)
    };
    let (Some(folder), Some(token)) = (text(folder), text(token)) else {
        return 0;
    };
    if token_out.is_null() || generation_out.is_null() {
        return 0;
    }
    // Empty is the starting sites; "," none at all.
    let sites = site_list(text(sites).filter(|s| !s.is_empty()).as_deref());
    // Nothing may unwind into the app: a panic here is a helper that didn't start.
    let started = std::panic::catch_unwind(move || IN_APP.start(PathBuf::from(folder), token, sites));
    let Ok(Some(Started { port, token, generation })) = started else {
        return 0;
    };
    if token.len() >= token_out_len || token.contains('\0') {
        return 0;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(token.as_ptr(), token_out.cast::<u8>(), token.len());
        *token_out.add(token.len()) = 0;
        *generation_out = generation;
    }
    port
}

// The generation of the helper running inside the app now, or 0 when none is (starting, ending
// or ended). Quick, and never waits: the app asks before each request, so it never sends a token
// to a port its helper no longer holds (another app may have it by then).
#[no_mangle]
pub extern "C" fn watcher_torrent_running() -> u64 {
    IN_APP.running.load(Ordering::SeqCst)
}

// Each start inside the app is a run of its own, numbered from 1. A run changes the state only
// while the state is its own, so a run that took too long to start, or ends late, can't overwrite
// a newer one's state; and a new run starts (and empties the folder) only once the state is Off,
// which the last run sets itself once it has ended and emptied the folder.
#[derive(Clone, PartialEq, Debug)]
enum InApp {
    Off,
    // Setting up, not yet listening: a start meanwhile waits for it.
    Starting(u64),
    Running { generation: u64, port: u16, token: String },
    // Idle and ending: its port takes no more requests, and its folder is being emptied.
    Ending(u64),
}

impl InApp {
    fn generation(&self) -> Option<u64> {
        match self {
            InApp::Off => None,
            InApp::Starting(g) | InApp::Ending(g) | InApp::Running { generation: g, .. } => Some(*g),
        }
    }
}

// What a start inside the app gives back.
#[derive(Debug, PartialEq)]
struct Started {
    port: u16,
    token: String,
    generation: u64,
}

struct InAppState {
    state: Mutex<InApp>,
    changed: Condvar,
    // The generation Running now, else 0 (see watcher_torrent_running).
    running: std::sync::atomic::AtomicU64,
    next: std::sync::atomic::AtomicU64,
}

static IN_APP: InAppState = InAppState::new();

// How long a start waits for one ending or starting, and for its own to listen.
const IN_APP_WAIT: Duration = Duration::from_secs(15);

impl InAppState {
    const fn new() -> Self {
        InAppState {
            state: Mutex::new(InApp::Off),
            changed: Condvar::new(),
            running: std::sync::atomic::AtomicU64::new(0),
            next: std::sync::atomic::AtomicU64::new(1),
        }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, InApp> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    // Run [generation] is listening on [port], unless the state is no longer its own.
    fn ready(&self, generation: u64, port: u16, token: String) {
        let mut state = self.lock();
        if *state == InApp::Starting(generation) {
            *state = InApp::Running { generation, port, token };
            self.running.store(generation, Ordering::SeqCst);
        }
        self.changed.notify_all();
    }

    // Run [generation] is ending: its port takes nothing more.
    fn ending(&self, generation: u64) {
        let mut state = self.lock();
        if state.generation() == Some(generation) {
            *state = InApp::Ending(generation);
            let _ = self.running.compare_exchange(generation, 0, Ordering::SeqCst, Ordering::SeqCst);
        }
        self.changed.notify_all();
    }

    // Run [generation] has ended (or never started, or panicked), its folder emptied: the next
    // start may begin.
    fn ended(&self, generation: u64) {
        let mut state = self.lock();
        if state.generation() == Some(generation) {
            *state = InApp::Off;
            let _ = self.running.compare_exchange(generation, 0, Ordering::SeqCst, Ordering::SeqCst);
        }
        self.changed.notify_all();
    }

    fn running_now(state: &InApp) -> Option<Started> {
        match state {
            InApp::Running { generation, port, token } => {
                Some(Started { port: *port, token: token.clone(), generation: *generation })
            }
            _ => None,
        }
    }

    fn start(&'static self, folder: PathBuf, token: String, sites: Vec<String>) -> Option<Started> {
        let state = self.lock();
        // One ending empties the folder the next would use, and one starting would use it too:
        // either finishes first (a second or so).
        let (mut state, waited) = self
            .changed
            .wait_timeout_while(state, IN_APP_WAIT, |s| matches!(s, InApp::Starting(_) | InApp::Ending(_)))
            .unwrap_or_else(|e| e.into_inner());
        if waited.timed_out() {
            return None;
        }
        if let Some(running) = Self::running_now(&state) {
            return Some(running);
        }
        let generation = self.next.fetch_add(1, Ordering::SeqCst);
        *state = InApp::Starting(generation);
        let kept = token.clone();
        let spawned = std::thread::Builder::new().name("watcher-torrent".into()).spawn(move || {
            // Last of all, even after a panic: the state, if still this run's, goes back to Off.
            struct Ended(&'static InAppState, u64);
            impl Drop for Ended {
                fn drop(&mut self) {
                    self.0.ended(self.1);
                }
            }
            let _ended = Ended(self, generation);
            let Ok(runtime) = tokio::runtime::Builder::new_multi_thread().enable_all().build() else {
                return;
            };
            let _ = runtime.block_on(run(
                folder,
                token,
                sites,
                move |port| self.ready(generation, port, kept),
                std::future::pending(),
                move || self.ending(generation),
            ));
            // Whatever of it still runs stops here, and the next start may begin.
            runtime.shutdown_timeout(Duration::from_secs(5));
        });
        if spawned.is_err() {
            *state = InApp::Off;
            self.changed.notify_all();
            return None;
        }
        // Waits for it to listen. One that takes longer stays Starting, and becomes Running when
        // it does: the next start then gives it, rather than starting another beside it.
        let (state, _) = self
            .changed
            .wait_timeout_while(state, IN_APP_WAIT, |s| *s == InApp::Starting(generation))
            .unwrap_or_else(|e| e.into_inner());
        Self::running_now(&state).filter(|r| r.generation == generation)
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
        assert!(approved("magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&dn=Big+Buck+Bunny&tr=udp%3A%2F%2Ft.example%3A80"));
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
    fn started_in_app_it_listens_and_keeps_to_its_token() {
        use std::ffi::CString;
        use std::io::{Read, Write};
        let folder = std::env::temp_dir().join(format!("watcher-torrent-test-{}", std::process::id()));
        let arg = |s: &str| CString::new(s).unwrap();
        let (f, s) = (arg(folder.to_str().unwrap()), arg(""));
        let start = |token: &str| {
            let t = arg(token);
            let mut out = [0 as std::ffi::c_char; 64];
            let mut generation = 0u64;
            let port = unsafe {
                watcher_torrent_start(f.as_ptr(), t.as_ptr(), s.as_ptr(), out.as_mut_ptr(), out.len(), &mut generation)
            };
            let kept = unsafe { std::ffi::CStr::from_ptr(out.as_ptr()) }.to_str().unwrap().to_string();
            (port, kept, generation)
        };
        let (port, token, generation) = start("0123456789abcdef0123");
        assert_ne!(port, 0);
        assert_eq!(token, "0123456789abcdef0123");
        assert_ne!(generation, 0);
        assert_eq!(watcher_torrent_running(), generation);
        // Asked again (a new Flutter engine, with a token of its own), the same helper, which
        // keeps its token and says which it is.
        assert_eq!(start("fedcba9876543210fedc"), (port, token.clone(), generation));
        let ask = |path: &str| {
            let mut socket = std::net::TcpStream::connect(("127.0.0.1", port)).unwrap();
            write!(socket, "GET {path} HTTP/1.1\r\nHost: x\r\n\r\n").unwrap();
            let mut answer = String::new();
            socket.read_to_string(&mut answer).unwrap();
            answer
        };
        assert!(ask("/health?id=0&file=0&token=wrong").starts_with("HTTP/1.1 403"));
        assert!(ask("/health?id=0&file=0&token=fedcba9876543210fedc").starts_with("HTTP/1.1 403"));
        assert!(ask("/health?id=0&file=0&token=0123456789abcdef0123").starts_with("HTTP/1.1 404"));
        assert!(folder.is_dir());
    }

    // A run changes the state only while it's its own: one that ends late can't overwrite a newer
    // one's, and a start waits for one still starting rather than starting another beside it.
    #[test]
    fn in_app_runs_change_only_their_own_state() {
        let app = InAppState::new();
        let running = |g: u64| InApp::Running { generation: g, port: 9, token: "t".into() };
        *app.state.lock().unwrap_or_else(|e| e.into_inner()) = InApp::Starting(2);
        app.ready(1, 8, "old".into());
        assert_eq!(*app.lock(), InApp::Starting(2), "an older run listening late");
        app.ready(2, 9, "t".into());
        assert_eq!(*app.lock(), running(2));
        assert_eq!(app.running.load(Ordering::SeqCst), 2);
        app.ending(1);
        app.ended(1);
        assert_eq!(*app.lock(), running(2), "an older run ending late");
        assert_eq!(app.running.load(Ordering::SeqCst), 2);
        app.ending(2);
        assert_eq!(*app.lock(), InApp::Ending(2));
        assert_eq!(app.running.load(Ordering::SeqCst), 0, "not asked once ending");
        app.ended(2);
        assert_eq!(*app.lock(), InApp::Off);

        // A start while one is starting waits for it, and gives it once it listens.
        let app: &'static InAppState = Box::leak(Box::new(InAppState::new()));
        *app.state.lock().unwrap_or_else(|e| e.into_inner()) = InApp::Starting(7);
        let later = std::thread::spawn(|| {
            std::thread::sleep(Duration::from_millis(200));
            app.ready(7, 9, "t".into());
        });
        let folder = std::env::temp_dir().join("watcher-torrent-never-used");
        let started = app.start(folder.clone(), "0123456789abcdef0123".into(), Vec::new());
        later.join().unwrap();
        assert_eq!(started, Some(Started { port: 9, token: "t".into(), generation: 7 }));
        assert!(!folder.exists(), "no second helper started");
    }

    // Idle only after IDLE_TIME with nothing being answered and nothing open or peeked at.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn idle_only_when_nothing_is_wanted() -> anyhow::Result<()> {
        let base = std::env::temp_dir().join(format!("watcher-torrent-idle-{}", std::process::id()));
        let session = Session::new_with_opts(base.clone(), quiet_options(false)).await?;
        let open = Open::new(session.clone(), Vec::new(), "0123456789abcdef".into(), 1);
        let later = || Instant::now() + IDLE_TIME;
        assert!(!open.idle(Instant::now()), "just started");
        assert!(open.idle(later()));
        let asking = Asking::new(open.clone());
        assert!(!open.idle(later()), "a request being answered");
        drop(asking);
        assert!(open.idle(later()));
        assert!(!open.idle(Instant::now()), "asked just now");
        open.peeked.lock().unwrap_or_else(|e| e.into_inner()).push_back(Peeked { id: 0, at: Instant::now(), key: String::new() });
        assert!(!open.idle(later()), "a torrent peeked at");
        session.stop().await;
        let _ = std::fs::remove_dir_all(&base);
        Ok(())
    }

    #[test]
    fn extra_trackers_are_opt_in_and_never_used_for_private_torrents() {
        assert!(extra_trackers(false, false).is_none(), "off by default");
        assert!(extra_trackers(true, true).is_none(), "private torrents are excluded");
        let extra = extra_trackers(true, false).expect("enabled for public torrents");
        assert!(!extra.is_empty());
        assert!(extra.iter().all(|url| reqwest::Url::parse(url).is_ok()));
    }

    // A magnet's trackers on this device or the local network are dropped; the rest are kept.
    #[test]
    fn magnets_keep_only_trackers_out_on_the_internet() {
        let hash = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        let out = "tr=udp%3A%2F%2Ftracker.example.org%3A1337%2Fannounce";
        let dn = "dn=Big+Buck+Bunny";
        for local in [
            "tr=http%3A%2F%2F192.168.1.1%2Fannounce",
            "tr=udp%3A%2F%2F127.0.0.1%3A6969",
            "tr=http%3A%2F%2Flocalhost%3A8080%2Fannounce",
            "tr=http%3A%2F%2F10.0.0.5%2Fa",
            "tr=http%3A%2F%2F172.16.3.4%2Fa",
            "tr=http%3A%2F%2F169.254.169.254%2Flatest",
            "tr=http%3A%2F%2F100.64.0.1%2Fa",
            "tr=http%3A%2F%2F%5B%3A%3A1%5D%3A80%2Fa",
            "tr=http%3A%2F%2F%5Bfe80%3A%3A1%5D%2Fa",
            "tr=http%3A%2F%2F%5Bfd00%3A%3A1%5D%2Fa",
            "tr=http%3A%2F%2F%5B%3A%3Affff%3A192.168.0.1%5D%2Fa",
            "tr=http%3A%2F%2F0.0.0.0%2Fa",
            "tr=http%3A%2F%2Frouter.lan%2Fa",
            "tr=http%3A%2F%2Fnas.local%2Fa",
            "tr=http%3A%2F%2Fintranet%2Fa",
            "tr=ws%3A%2F%2Ftracker.example.org%2Fa",
            "tr=not+a+url",
        ] {
            let magnet = format!("magnet:?xt=urn:btih:{hash}&{local}&{out}&{dn}");
            assert!(approved(&magnet, &[]), "{magnet}");
            assert_eq!(magnet_trackers_out(&magnet), format!("magnet:?xt=urn:btih:{hash}&{out}&{dn}"), "{local}");
        }
        let fine = format!("magnet:?xt=urn:btih:{hash}&{out}&tr=https%3A%2F%2F8.8.8.8%2Fannounce");
        assert_eq!(magnet_trackers_out(&fine), fine);
        let site = "https://archive.org/download/film/film_archive.torrent";
        assert_eq!(magnet_trackers_out(site), site);
    }

    // File names that would reach outside the torrent's folder on Windows are refused.
    #[test]
    fn file_names_stay_inside_the_folder() {
        let name = |parts: &[&str]| name_ok(&parts.iter().map(|p| p.to_string()).collect::<Vec<_>>());
        for ok in [&["film.mkv"][..], &["Season 1", "e01.mkv"], &["a.b.c"], &["CONSOLE.txt"], &["COM10"], &["nul_x"], &["LPT"]] {
            assert!(name(ok), "{ok:?}");
        }
        for bad in [
            &["C:"][..],
            &["C:x"],
            &["film", "C:"],
            &["film.mkv:hidden"],
            &["CON"],
            &["film", "con.txt"],
            &["NUL "],
            &["Aux."],
            &["LPT1.mkv"],
            &["com9"],
            &["COM\u{b9}"],
            &[".. "],
            &["..."],
            &[".."],
            &[""],
            &[],
            &["a\u{7}b"],
            &["/etc"],
        ] {
            assert!(!name(bad), "{bad:?}");
        }
    }

    // A length too long to be one gives no bitrate, rather than dividing by nothing.
    #[test]
    fn huge_lengths_give_no_bitrate() {
        assert_eq!(bitrate(3_600_000_000, Some(usize::MAX)), None);
        assert_eq!(bitrate(3_600_000_000, Some(usize::MAX / 60 + 1)), None);
        assert_eq!(read_ahead(bitrate(1, Some(usize::MAX))), UNKNOWN_AHEAD);
    }

    // No list given: the sites Watcher starts with; a list given empty: none at all.
    #[test]
    fn an_empty_site_list_is_none() {
        assert_eq!(site_list(None).len(), STARTING_SITES.len());
        assert!(site_list(Some("")).is_empty());
        assert!(site_list(Some(",")).is_empty());
        assert_eq!(site_list(Some(" Example.org ,x y")), vec!["example.org".to_string()]);
        assert!(!approved("https://archive.org/download/a/a.torrent", &site_list(Some(""))));
    }

    // The session shares nothing and opens nothing to the network, on IPv4 alone when asked.
    #[test]
    fn the_session_shares_nothing() {
        for ipv4_only in [false, true] {
            let options = session_options(ipv4_only);
            assert!(options.disable_upload);
            assert!(options.listen.is_none());
            assert!(options.disable_local_service_discovery);
            assert!(options.persistence.is_none());
            assert_eq!(options.ipv4_only, ipv4_only);
            assert!(options.dht.as_ref().is_some_and(|d| d.persistence.is_none()));
        }
    }

    #[test]
    fn peeks_wait_a_few_seconds() {
        assert_eq!(peek_wait(None), Duration::from_secs(6));
        assert_eq!(peek_wait(Some(0)), Duration::from_secs(2));
        assert_eq!(peek_wait(Some(9)), Duration::from_secs(9));
        assert_eq!(peek_wait(Some(600)), Duration::from_secs(15));
    }

    #[test]
    fn health_is_plain_json() {
        let r = Reading { running: true, live: 3, seeders: 1, connecting: 7, seen: 40, speed: 2_500_000, have: 10, total: 900 };
        assert_eq!(
            r.json(None),
            r#"{"peers":3,"seeders":1,"connecting":7,"seen":40,"speed":2500000,"have":10,"total":900,"live":true}"#
        );
        let paused = Reading { running: false, live: 0, seeders: 0, connecting: 0, seen: 0, speed: 0, have: 10, total: 900 };
        assert!(paused.json(None).ends_with(r#""total":900,"live":false}"#));
        let gate = Gate { head: true, tail: false, ahead: true, bitrate: Some(1_000_000), steady: Some(2_000_000) };
        assert_eq!(
            r.json(Some(&gate)),
            r#"{"peers":3,"seeders":1,"connecting":7,"seen":40,"speed":2500000,"have":10,"total":900,"live":true,"head":true,"tail":false,"bitrate":1000000,"ready":false}"#
        );
    }

    #[test]
    fn peers_come_from_trackers_and_the_dht_with_nothing_listening() {
        // The DHT asks for peers; no listening port, router port or local discovery.
        const { assert!(USE_DHT) };
        const { assert!(!OPEN_TO_NETWORK) };
        let trackers = default_trackers();
        assert!(trackers.len() >= 10, "{}", trackers.len());
        assert!(trackers.iter().all(|t| matches!(t.scheme(), "udp" | "http" | "https")));
        assert!(trackers.iter().any(|t| t.as_str() == "udp://tracker.opentrackr.org:1337/announce"));
    }

    #[test]
    fn read_ahead_follows_the_bitrate() {
        // 3.6 GB over two hours: 500 kB a second.
        assert_eq!(bitrate(3_600_000_000, Some(120)), Some(500_000));
        assert_eq!(bitrate(3_600_000_000, None), None);
        assert_eq!(bitrate(3_600_000_000, Some(0)), None);
        // 45 seconds of it, but never under 32 MiB...
        assert_eq!(read_ahead(Some(500_000)), AHEAD_LEAST);
        // ...45 s of a 20 Mbit/s film...
        assert_eq!(read_ahead(Some(2_500_000)), 112_500_000);
        // ...and of a 4K remux (80 Mbit/s), at most 256 MiB.
        assert_eq!(read_ahead(Some(10_000_000)), AHEAD_MOST);
        assert_eq!(read_ahead(None), UNKNOWN_AHEAD);
    }

    #[test]
    fn a_film_starts_with_its_ends_here_and_enough_speed() {
        let b = Some(1_000_000);
        assert!(!can_start(false, true, false, Some(9_000_000), b, 0, 100));
        assert!(!can_start(true, false, true, Some(9_000_000), b, 0, 100));
        assert!(!can_start(true, true, false, Some(1_200_000), b, 0, 100), "1.2 times is not enough");
        assert!(can_start(true, true, false, Some(1_300_000), b, 0, 100));
        assert!(!can_start(true, true, false, None, b, 0, 100), "a second's speed not seen yet");
        assert!(can_start(true, true, true, None, b, 0, 100), "12 s of it here: no speed needed");
        assert!(can_start(true, true, false, None, b, 100, 100), "all here");
        assert!(can_start(true, true, false, None, None, 0, 100), "bitrate not known: the ends are enough");
    }

    // The speed a film starts by is over a second or more (up to the last 5), so a burst from a
    // peer in a quarter of a second doesn't pass for a torrent that keeps up.
    #[test]
    fn the_speed_to_start_by_is_over_a_second_or_more() {
        let t0 = Instant::now();
        let at = |ms: u64| t0 + Duration::from_millis(ms);
        let mut speeds = Speeds::default();
        assert_eq!(speeds.speed(), None);
        speeds.add(at(0), false, 0);
        assert_eq!(speeds.speed(), None);
        // 4 MB in a quarter of a second (a burst): 16 MB/s, but not long enough to judge.
        speeds.add(at(250), false, 4_000_000);
        assert_eq!(speeds.speed(), Some((16_000_000, false)));
        // Then nothing: a second on, 4 MB/s, long enough.
        speeds.add(at(1000), false, 4_000_000);
        assert_eq!(speeds.speed(), Some((4_000_000, true)));
        speeds.add(at(2000), false, 4_000_000);
        assert_eq!(speeds.speed(), Some((2_000_000, true)));
        // Read every second for a while: only the last 5 s count.
        for s in 3..=10 {
            speeds.add(at(s * 1000), false, 4_000_000 + (s - 2) * 500_000);
        }
        assert_eq!(speeds.speed(), Some((500_000, true)));
        assert!(speeds.samples.len() <= 7, "{}", speeds.samples.len());
        // Read seldom: the oldest kept is the last before the window, so the span is never short.
        speeds.add(at(30_000), false, 20_000_000);
        let (s, steady) = speeds.speed().unwrap();
        assert!(steady && s < 1_000_000, "{s}");
        // A count that went back (the torrent restarted) starts again...
        speeds.add(at(31_000), false, 100);
        assert_eq!(speeds.speed(), None);
        // ...as does one now counted by the film's own pieces.
        speeds.add(at(32_000), false, 3_000_000);
        speeds.add(at(33_000), true, 3_000_001);
        assert_eq!(speeds.speed(), None);
    }

    #[test]
    fn where_a_film_resumes_comes_with_its_ends() {
        const MIB: u64 = 1024 * 1024;
        let len = 1200 * MIB;
        // Half way, by fraction or by seconds of a 100-minute film.
        assert_eq!(resume_span(Some(0.5), len, None), Some((598 * MIB, 6 * MIB)));
        assert_eq!(resume_span(Some(3000.0), len, Some(100)), Some((598 * MIB, 6 * MIB)));
        // Seconds need the length.
        assert_eq!(resume_span(Some(3000.0), len, None), None);
        // At the start or the end the edges have it; nothing, or nonsense, is nothing.
        assert_eq!(resume_span(Some(0.000_1), len, None), None);
        assert_eq!(resume_span(Some(0.999_9), len, None), None);
        assert_eq!(resume_span(Some(7000.0), len, Some(100)), None, "past the end");
        assert_eq!(resume_span(None, len, Some(100)), None);
        assert_eq!(resume_span(Some(0.0), len, Some(100)), None);
        assert_eq!(resume_span(Some(-5.0), len, Some(100)), None);
        assert_eq!(resume_span(Some(f64::NAN), len, Some(100)), None);
        // Close to the end: up to the end.
        let near = resume_span(Some(0.998), len, None).unwrap();
        assert_eq!(near.0 + near.1, len);
    }

    #[test]
    fn where_a_film_starts_is_fetched_with_its_ends() {
        const MIB: u64 = 1024 * 1024;
        let len = 1200 * MIB;
        // From the start: 12 s of a 1 MB/s film; nothing beyond the edges when the bitrate isn't
        // known.
        assert_eq!(first_span(None, len, Some(1_000_000)), Some((0, 12_000_000)));
        assert_eq!(first_span(None, len, None), None);
        // Resuming half way: from 2 MiB before it to 12 s after it, or 4 MiB after it when that's
        // more.
        let point = resume_point(Some(0.5), len, None);
        assert_eq!(point, Some(600 * MIB));
        assert_eq!(first_span(point, len, Some(1_000_000)), Some((598 * MIB, 2 * MIB + 12_000_000)));
        assert_eq!(first_span(point, len, Some(100_000)), Some((598 * MIB, 6 * MIB)));
        assert_eq!(first_span(point, len, None), Some((598 * MIB, 6 * MIB)));
        // Never past the end.
        let near = first_span(resume_point(Some(0.998), len, None), len, Some(10_000_000)).unwrap();
        assert_eq!(near.0 + near.1, len);
    }

    #[test]
    fn an_open_that_failed_says_whether_to_try_again() {
        assert_eq!(open_failure(&Lasting::NoFilm.into()).0, "404 Not Found");
        assert_eq!(open_failure(&Lasting::Gone.into()).0, "410 Gone");
        assert_eq!(open_failure(&TooSlow("slow").into()).0, "504 Gateway Timeout");
        assert_eq!(open_failure(&anyhow::anyhow!("other")).0, "502 Bad Gateway");
        // Wrapped in context, still told apart.
        let wrapped = anyhow::Error::from(TooSlow("slow")).context("while opening");
        assert_eq!(open_failure(&wrapped).0, "504 Gateway Timeout");
    }

    #[test]
    fn peers_keep_librqbits_request_window_and_give_up_on_silence_sooner() {
        let o = peer_options();
        assert_eq!(o.max_request_window, Some(if cfg!(target_os = "android") { 256 } else { 512 }));
        assert_eq!(o.connect_timeout, Some(Duration::from_secs(4)));
    }

    #[test]
    fn films_are_served_as_their_type() {
        assert_eq!(content_type("Film.2026.MKV"), "video/x-matroska");
        assert_eq!(content_type("a/b/film.mp4"), "video/mp4");
        assert_eq!(content_type("film.m4v"), "video/mp4");
        assert_eq!(content_type("film.webm"), "video/webm");
        assert_eq!(content_type("film.mov"), "video/quicktime");
        assert_eq!(content_type("film.avi"), "video/x-msvideo");
        assert_eq!(content_type("film.ogv"), "video/ogg");
        assert_eq!(content_type("film"), "application/octet-stream");
    }

    #[test]
    fn descriptions_are_kept_by_info_hash_for_a_while() {
        let hash = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";
        let a = known_key(&format!("magnet:?xt=urn:btih:{hash}"));
        // The same torrent with other trackers is the same description.
        assert_eq!(a, known_key(&format!("magnet:?xt=urn:btih:{}&tr=udp%3A%2F%2Fx%3A1", hash.to_lowercase())));
        assert_eq!(known_key("https://archive.org/a.torrent"), "https://archive.org/a.torrent");

        let now = Instant::now();
        let mut known = Known::default();
        known.remember(a.clone(), bytes::Bytes::from_static(b"d4:infoe"), now);
        assert_eq!(known.recall(&a, now + Duration::from_secs(60)).as_deref(), Some(&b"d4:infoe"[..]));
        assert!(known.recall(&a, now + KNOWN_TIME).is_none(), "too old");
        assert!(known.recall("btih:other", now).is_none());
        // No more than KNOWN_MOST, the oldest let go.
        for i in 0..KNOWN_MOST {
            known.remember(format!("k{i}"), bytes::Bytes::new(), now + Duration::from_secs(1 + i as u64));
        }
        assert_eq!(known.entries.len(), KNOWN_MOST);
        assert!(known.recall(&a, now + Duration::from_secs(100)).is_none());
        assert!(known.recall("k0", now + Duration::from_secs(100)).is_some());

        // And no more than KNOWN_BYTES of them together, the oldest let go.
        let mut known = Known::default();
        let big = || bytes::Bytes::from(vec![0u8; MOST]);
        for i in 0..KNOWN_BYTES / MOST + 2 {
            known.remember(format!("b{i}"), big(), now + Duration::from_secs(i as u64));
        }
        assert!(known.bytes() <= KNOWN_BYTES);
        assert_eq!(known.entries.len(), KNOWN_BYTES / MOST);
        assert!(known.recall("b0", now).is_none() && known.recall("b1", now).is_none());
        assert!(known.recall(&format!("b{}", KNOWN_BYTES / MOST + 1), now).is_some());
    }

    // The changed librqbit (vendor/librqbit), with a real peer on this computer: nothing leaves
    // it. A film is seeded by one session and streamed by another, whose first and last bytes
    // are put first, with a read-ahead set; both ends arrive and the film reads back whole.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn a_film_streams_from_a_local_peer_with_its_ends_first() -> anyhow::Result<()> {
        use librqbit::{create_torrent, spawn_utils::BlockingSpawner, CreateTorrentOptions};
        let base = std::env::temp_dir().join(format!("watcher-torrent-e2e-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let (seed_dir, get_dir) = (base.join("seed"), base.join("get"));
        std::fs::create_dir_all(seed_dir.join("film"))?;
        std::fs::create_dir_all(&get_dir)?;
        // 3 MiB that isn't all the same byte, in 64 KiB pieces.
        let film: Vec<u8> = (0..3 * 1024 * 1024u32).map(|i| (i.wrapping_mul(2_654_435_761) >> 13) as u8).collect();
        std::fs::write(seed_dir.join("film").join("film.mkv"), &film)?;
        std::fs::write(seed_dir.join("film").join("notes.txt"), b"notes")?;
        let torrent = create_torrent(
            &seed_dir.join("film"),
            CreateTorrentOptions { name: Some("film"), piece_length: Some(64 * 1024), ..Default::default() },
            &BlockingSpawner::new(1),
        )
        .await?;
        let bytes = torrent.as_bytes()?;
        let quiet = |listen: bool| SessionOptions {
            dht: None,
            persistence: None,
            fastresume: false,
            disable_local_service_discovery: true,
            disable_trackers: true,
            listen: listen.then(|| ListenerOptions {
                listen_addr: (std::net::Ipv4Addr::LOCALHOST, 0).into(),
                ..Default::default()
            }),
            ..Default::default()
        };
        let seeder = Session::new_with_opts(seed_dir.clone(), quiet(true)).await?;
        let seeded = seeder
            .add_torrent(
                AddTorrent::from_bytes(bytes.clone()),
                Some(AddTorrentOptions {
                    output_folder: Some(seed_dir.join("film").to_string_lossy().into_owned()),
                    overwrite: true,
                    ..Default::default()
                }),
            )
            .await?
            .into_handle()
            .unwrap();
        tokio::time::timeout(Duration::from_secs(20), seeded.wait_until_completed()).await??;
        let peer = seeder.listen_addr().expect("the seeder listens");
        let peer = std::net::SocketAddr::new(std::net::Ipv4Addr::LOCALHOST.into(), peer.port());

        let getter = Session::new_with_opts(get_dir.clone(), quiet(false)).await?;
        let list = getter
            .add_torrent(AddTorrent::from_bytes(bytes.clone()), Some(AddTorrentOptions { list_only: true, ..Default::default() }))
            .await?;
        let AddTorrentResponse::ListOnly(list) = list else { panic!("listed") };
        let names: Vec<(String, u64)> =
            list.info.iter_file_details().map(|d| (d.filename.to_string(), d.len)).collect();
        let file = film_in(names.iter().map(|(n, l)| (n.as_str(), *l))).unwrap();
        let handle = getter
            .add_torrent(
                AddTorrent::from_bytes(bytes),
                Some(AddTorrentOptions {
                    only_files: Some(vec![file]),
                    overwrite: true,
                    initial_peers: Some(vec![peer]),
                    peer_opts: Some(peer_options()),
                    ..Default::default()
                }),
            )
            .await?
            .into_handle()
            .unwrap();
        tokio::time::timeout(Duration::from_secs(20), handle.wait_until_initialized()).await??;
        handle.stream_edges_first(file, 256 * 1024)?;
        handle.set_stream_read_ahead(read_ahead(Some(1_000_000)))?;
        let len = film.len() as u64;
        let ends = async {
            loop {
                let head = handle.file_range_ready(file, 0, 256 * 1024)?;
                let tail = handle.file_range_ready(file, len - 256 * 1024, 256 * 1024)?;
                if head && tail {
                    return anyhow::Ok(());
                }
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        };
        tokio::time::timeout(Duration::from_secs(30), ends).await??;
        let mut stream = handle.clone().stream(file).await?;
        stream.seek(SeekFrom::Start(len - 1000)).await?;
        let mut end = vec![0; 1000];
        stream.read_exact(&mut end).await?;
        assert_eq!(end, film[film.len() - 1000..]);
        stream.seek(SeekFrom::Start(0)).await?;
        let mut all = Vec::new();
        tokio::time::timeout(Duration::from_secs(30), stream.read_to_end(&mut all)).await??;
        assert!(all == film, "the film read back whole");
        assert!(handle.file_range_ready(file, 0, len)?);
        drop(stream);
        seeder.stop().await;
        getter.stop().await;
        let _ = std::fs::remove_dir_all(&base);
        Ok(())
    }

    // A peek lets seeders go as soon as their pieces are known, and still counts them. The
    // torrent is then kept a while (no more than PEEKED_MOST of them), and a film opened from it
    // takes it over: its seeders come back, and the film arrives, with where it resumes. All with
    // peers on this computer: nothing leaves it.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn a_peeked_torrent_counts_its_seeders_and_is_kept_for_play() -> anyhow::Result<()> {
        use librqbit::{create_torrent, spawn_utils::BlockingSpawner, CreateTorrentOptions};
        const MIB: u64 = 1024 * 1024;
        let base = std::env::temp_dir().join(format!("watcher-torrent-peek-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let quiet = |listen: bool| SessionOptions {
            dht: None,
            persistence: None,
            fastresume: false,
            disable_local_service_discovery: true,
            disable_trackers: true,
            listen: listen.then(|| ListenerOptions {
                listen_addr: (std::net::Ipv4Addr::LOCALHOST, 0).into(),
                ..Default::default()
            }),
            ..Default::default()
        };
        // A torrent of one file with these bytes, made in [dir].
        let make = |dir: PathBuf, bytes: Vec<u8>| async move {
            std::fs::create_dir_all(dir.join("film"))?;
            std::fs::write(dir.join("film").join("film.mkv"), &bytes)?;
            let made = create_torrent(
                &dir.join("film"),
                CreateTorrentOptions { name: Some("film"), piece_length: Some(256 * 1024), ..Default::default() },
                &BlockingSpawner::new(1),
            )
            .await?;
            anyhow::Ok((made.as_bytes()?, made.info_hash().as_string()))
        };
        let film: Vec<u8> = (0..16 * MIB as u32).map(|i| (i.wrapping_mul(2_654_435_761) >> 13) as u8).collect();
        let (bytes, hash) = make(base.join("made"), film.clone()).await?;

        // Two seeders.
        let mut seeders = Vec::new();
        let mut peers = Vec::new();
        for name in ["a", "b"] {
            let dir = base.join(name);
            std::fs::create_dir_all(dir.join("film"))?;
            std::fs::write(dir.join("film").join("film.mkv"), &film)?;
            let seeder = Session::new_with_opts(dir.clone(), quiet(true)).await?;
            let seeded = seeder
                .add_torrent(
                    AddTorrent::from_bytes(bytes.clone()),
                    Some(AddTorrentOptions {
                        output_folder: Some(dir.join("film").to_string_lossy().into_owned()),
                        overwrite: true,
                        ..Default::default()
                    }),
                )
                .await?
                .into_handle()
                .unwrap();
            tokio::time::timeout(Duration::from_secs(20), seeded.wait_until_completed()).await??;
            let port = seeder.listen_addr().expect("the seeder listens").port();
            peers.push(std::net::SocketAddr::new(std::net::Ipv4Addr::LOCALHOST.into(), port));
            seeders.push(seeder);
        }

        let session = Session::new_with_opts(base.join("get"), quiet(false)).await?;
        let open = Open::new(session.clone(), Vec::new(), "0123456789abcdef".into(), 1);
        // Added as a peek adds it: nothing of it wanted.
        let nothing_wanted = |bytes: bytes::Bytes, peers: Vec<std::net::SocketAddr>| {
            let options = AddTorrentOptions {
                only_files: Some(Vec::new()),
                overwrite: true,
                initial_peers: Some(peers),
                peer_opts: Some(peer_options()),
                ..Default::default()
            };
            (AddTorrent::from_bytes(bytes), Some(options))
        };
        let (source, options) = nothing_wanted(bytes.clone(), peers.clone());
        let handle = session.add_torrent(source, options).await?.into_handle().unwrap();
        let id = handle.id();
        let let_go = async {
            loop {
                let idle = handle.stats().live.map(|l| l.snapshot.peer_stats.not_needed_seeders);
                if idle == Some(2) {
                    return;
                }
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
        };
        tokio::time::timeout(Duration::from_secs(20), let_go).await?;
        // Neither is sending, but both have the whole film.
        let peeked = reading(&handle, true);
        assert_eq!((peeked.live, peeked.seeders), (0, 2));
        assert_eq!(reading(&handle, false).seeders, 0, "health counts only seeders sending");

        // Two others, peeked at before and after it: the oldest of the three goes at once.
        let mut others = Vec::new();
        for n in 1..=2u8 {
            let (b, _) = make(base.join(format!("other{n}")), vec![n; 300_000]).await?;
            let (source, options) = nothing_wanted(b, Vec::new());
            others.push(session.add_torrent(source, options).await?.into_handle().unwrap().id());
        }
        open.keep_peeked(others[0], "a".into()).await;
        open.keep_peeked(id, "b".into()).await;
        open.keep_peeked(others[1], "c".into()).await;
        assert!(session.get(others[0].into()).is_none(), "the oldest went");
        let kept: Vec<usize> = open.peeked.lock().unwrap_or_else(|e| e.into_inner()).iter().map(|p| p.id).collect();
        assert_eq!(kept, vec![id, others[1]]);
        // Peeked at again: the wait from the first peek no longer ends it; the latest does.
        let first = open.peeked.lock().unwrap_or_else(|e| e.into_inner())[1].at;
        tokio::time::sleep(Duration::from_millis(5)).await;
        open.keep_peeked(others[1], "c".into()).await;
        open.expire_peeked(others[1], first).await;
        assert!(session.get(others[1].into()).is_some());
        let latest = open.peeked.lock().unwrap_or_else(|e| e.into_inner()).iter().find(|p| p.id == others[1]).unwrap().at;
        open.expire_peeked(others[1], latest).await;
        assert!(session.get(others[1].into()).is_none());
        // Let go of by its address (the page that peeked closed): it goes at once.
        let (b, _) = make(base.join("other3"), vec![3; 300_000]).await?;
        let (source, options) = nothing_wanted(b, Vec::new());
        let third = session.add_torrent(source, options).await?.into_handle().unwrap().id();
        open.keep_peeked(third, known_key("https://archive.org/c.torrent")).await;
        open.unpeek("https://archive.org/c.torrent").await;
        assert!(session.get(third.into()).is_none());
        assert_eq!(open.peeked.lock().unwrap_or_else(|e| e.into_inner()).len(), 1);

        // Play: the film opens from the torrent kept, resuming half way.
        let src = format!("magnet:?xt=urn:btih:{hash}");
        open.known.lock().unwrap_or_else(|e| e.into_inner()).remember(known_key(&src), bytes.clone(), Instant::now());
        let url = open.add(&src, None, false, false, Some(1), Some(0.5)).await?;
        assert!(url.contains(&format!("/film/{id}/0?")), "{url}");
        assert!(open.peeked.lock().unwrap_or_else(|e| e.into_inner()).is_empty(), "no longer waiting to go");
        let resume = open.films.lock().unwrap_or_else(|e| e.into_inner())[&(id, 0)].resume;
        assert_eq!(resume, Some((6 * MIB, 6 * MIB)));
        // Its seeders come back and the film arrives; it can start.
        let arrives = async {
            loop {
                let json = open.health(id, 0, Some(1)).unwrap().unwrap();
                if json.contains("\"ready\":true") {
                    return json;
                }
                tokio::time::sleep(Duration::from_millis(100)).await;
            }
        };
        let json = tokio::time::timeout(Duration::from_secs(30), arrives).await?;
        assert!(json.contains("\"head\":true") && json.contains("\"tail\":true"), "{json}");
        // It may start before the rest is here (12 s of it from where it resumes is enough); the
        // rest follows.
        let whole = async {
            while !handle.file_range_ready(0, 0, 16 * MIB)? {
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
            anyhow::Ok(())
        };
        tokio::time::timeout(Duration::from_secs(30), whole).await??;

        session.stop().await;
        for seeder in seeders {
            seeder.stop().await;
        }
        let _ = std::fs::remove_dir_all(&base);
        Ok(())
    }

    // A session that reaches no one but the peers it's handed: no DHT, trackers or discovery, and
    // nothing kept. [listen]: on this computer alone, for a seeder.
    fn quiet_options(listen: bool) -> SessionOptions {
        SessionOptions {
            dht: None,
            persistence: None,
            fastresume: false,
            disable_local_service_discovery: true,
            disable_trackers: true,
            listen: listen.then(|| ListenerOptions {
                listen_addr: (std::net::Ipv4Addr::LOCALHOST, 0).into(),
                ..Default::default()
            }),
            ..Default::default()
        }
    }

    // One film (film.mkv, in 256 KiB pieces) seeded by [count] sessions on this computer: its
    // torrent, its info hash, the seeders, and where they listen.
    async fn seeded(
        base: &std::path::Path,
        film: &[u8],
        count: usize,
    ) -> anyhow::Result<(bytes::Bytes, String, Vec<Arc<Session>>, Vec<std::net::SocketAddr>)> {
        use librqbit::{create_torrent, spawn_utils::BlockingSpawner, CreateTorrentOptions};
        let made = base.join("made").join("film");
        std::fs::create_dir_all(&made)?;
        std::fs::write(made.join("film.mkv"), film)?;
        let torrent = create_torrent(
            &made,
            CreateTorrentOptions { name: Some("film"), piece_length: Some(256 * 1024), ..Default::default() },
            &BlockingSpawner::new(1),
        )
        .await?;
        let (bytes, hash) = (torrent.as_bytes()?, torrent.info_hash().as_string());
        let (mut seeders, mut peers) = (Vec::new(), Vec::new());
        for n in 0..count {
            let dir = base.join(format!("seed{n}"));
            std::fs::create_dir_all(dir.join("film"))?;
            std::fs::write(dir.join("film").join("film.mkv"), film)?;
            let seeder = Session::new_with_opts(dir.clone(), quiet_options(true)).await?;
            let seeding = seeder
                .add_torrent(
                    AddTorrent::from_bytes(bytes.clone()),
                    Some(AddTorrentOptions {
                        output_folder: Some(dir.join("film").to_string_lossy().into_owned()),
                        overwrite: true,
                        ..Default::default()
                    }),
                )
                .await?
                .into_handle()
                .unwrap();
            tokio::time::timeout(Duration::from_secs(20), seeding.wait_until_completed()).await??;
            let port = seeder.listen_addr().expect("the seeder listens").port();
            peers.push(std::net::SocketAddr::new(std::net::Ipv4Addr::LOCALHOST.into(), port));
            seeders.push(seeder);
        }
        Ok((bytes, hash, seeders, peers))
    }

    // The torrent added as a peek adds it, with nothing of it wanted, but with these peers (a
    // peek would find its own), and its description known, so /open and /peek find both.
    async fn added_as_peeked(
        open: &Open,
        bytes: &bytes::Bytes,
        hash: &str,
        peers: &[std::net::SocketAddr],
    ) -> anyhow::Result<(String, Arc<ManagedTorrent>)> {
        let options = AddTorrentOptions {
            only_files: Some(Vec::new()),
            overwrite: true,
            sub_folder: Some(hash.to_string()),
            initial_peers: Some(peers.to_vec()),
            peer_opts: Some(peer_options()),
            ..Default::default()
        };
        let added = open.session.add_torrent(AddTorrent::from_bytes(bytes.clone()), Some(options)).await?;
        let src = format!("magnet:?xt=urn:btih:{hash}");
        open.known.lock().unwrap_or_else(|e| e.into_inner()).remember(known_key(&src), bytes.clone(), Instant::now());
        Ok((src, added.into_handle().unwrap()))
    }

    // More /film connections at once than librqbit's 8 reads of the disk, a download's and the
    // player's (Boost 8 alone used to stall every one of them, as writing a piece needs a read
    // too): all read the film whole. A download's address reads in the background, and its torrent
    // has a folder of its own. The player done, the download keeps the torrent; paused, it
    // stops, keeping what it has; opened again it carries on, and closed, it goes. All with peers
    // on this computer: nothing leaves it.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn many_film_connections_at_once_all_finish() -> anyhow::Result<()> {
        let base = std::env::temp_dir().join(format!("watcher-torrent-many-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let film: Vec<u8> = (0..8 * 1024 * 1024u32).map(|i| (i.wrapping_mul(2_654_435_761) >> 13) as u8).collect();
        let (bytes, hash, seeders, peers) = seeded(&base, &film, 2).await?;
        let mut options = quiet_options(false);
        options.runtime_worker_threads = Some(DISK_READS_MOST);
        let session = Session::new_with_opts(base.join("get"), options).await?;
        let listener = TcpListener::bind(("127.0.0.1", 0)).await?;
        let port = listener.local_addr()?.port();
        let token = "0123456789abcdef";
        let open = Open::new(session.clone(), Vec::new(), token.into(), port);
        let serving = {
            let open = open.clone();
            tokio::spawn(async move {
                while let Ok((socket, _)) = listener.accept().await {
                    let open = open.clone();
                    tokio::spawn(async move {
                        let _ = handle(open, socket).await;
                    });
                }
            })
        };
        let (src, torrent) = added_as_peeked(&open, &bytes, &hash, &peers).await?;
        let kept = open.add(&src, None, true, false, None, None).await?;
        assert!(kept.ends_with("&background=1"), "{kept}");
        let played = open.add(&src, None, false, false, None, None).await?;
        assert!(!played.contains("background"), "{played}");
        let (id, file) = film_path(played.strip_prefix(&format!("http://127.0.0.1:{port}")).unwrap()).unwrap();
        assert_eq!(id, torrent.id());

        let mut reads = tokio::task::JoinSet::new();
        for n in 0..12 {
            let address = if n % 2 == 0 { kept.clone() } else { played.clone() };
            reads.spawn(async move {
                let path = address.strip_prefix(&format!("http://127.0.0.1:{port}")).unwrap().to_string();
                let mut socket = TcpStream::connect(("127.0.0.1", port)).await?;
                socket.write_all(format!("GET {path} HTTP/1.1\r\nHost: x\r\n\r\n").as_bytes()).await?;
                let mut answer = Vec::new();
                socket.read_to_end(&mut answer).await?;
                anyhow::Ok(answer)
            });
        }
        let all = tokio::time::timeout(Duration::from_secs(60), reads.join_all()).await?;
        for answer in all {
            let answer = answer?;
            let at = answer.windows(4).position(|w| w == b"\r\n\r\n").unwrap() + 4;
            assert!(answer.starts_with(b"HTTP/1.1 200"));
            assert!(answer[at..] == film[..], "the film read back whole");
        }
        assert!(base.join("get").join(&hash).is_dir(), "a folder of its own");

        // A player closing sends its /stop late, after the same film opened again: the film plays
        // on. The new open's own /stop stops it.
        let number = |address: &str| query(address)["open"].parse::<u64>().unwrap();
        let first = number(&played);
        let again = open.add(&src, None, false, false, None, None).await?;
        assert_ne!(number(&again), first);
        let ask = |path: String| async move {
            let mut socket = TcpStream::connect(("127.0.0.1", port)).await?;
            socket.write_all(format!("GET {path} HTTP/1.1\r\nHost: x\r\n\r\n").as_bytes()).await?;
            let mut answer = String::new();
            socket.read_to_string(&mut answer).await?;
            anyhow::Ok(answer)
        };
        let late = ask(format!("/stop?id={id}&file={file}&open={first}&token={token}")).await?;
        assert!(late.starts_with("HTTP/1.1 200"), "{late}");
        assert!(open.films.lock().unwrap_or_else(|e| e.into_inner())[&(id, file)].playing, "a late stop");
        // A player gone without its /stop: once nothing has read it or asked after it for
        // ORPHAN_TIME, it's the one to stop, by the open that has it play.
        assert!(open.orphaned(Instant::now()).is_empty(), "asked after just now");
        assert_eq!(open.orphaned(Instant::now() + ORPHAN_TIME), vec![(id, file, number(&again))]);
        {
            let _reading = Reader::new(&open, (id, file));
            assert!(open.orphaned(Instant::now() + ORPHAN_TIME).is_empty(), "a player reading it");
        }
        // The player done: the download keeps it.
        open.stop(id, file, Some(number(&again))).await;
        assert!(session.get(id.into()).is_some());
        assert!(!open.films.lock().unwrap_or_else(|e| e.into_inner())[&(id, file)].playing);
        assert!(
            open.health(id, file, None)
                .unwrap()
                .unwrap()
                .contains("\"live\":true")
        );
        // Paused: it stops, keeping what it has, and says it isn't running (rather than that no
        // one shares it); opened again, it carries on.
        open.pause(id, file).await;
        assert!(torrent.is_paused());
        assert!(torrent.file_range_ready(file, 0, film.len() as u64)?);
        let paused = open.health(id, file, None).unwrap().unwrap();
        assert!(paused.contains("\"live\":false"), "{paused}");
        open.add(&src, None, true, false, None, None).await?;
        assert!(!torrent.is_paused());
        // Closed: it goes.
        open.close(id, file).await;
        assert!(session.get(id.into()).is_none());

        serving.abort();
        session.stop().await;
        for seeder in seeders {
            seeder.stop().await;
        }
        let _ = std::fs::remove_dir_all(&base);
        Ok(())
    }

    // A warm peek fetches the film's first and last bytes and where it starts, nothing else of
    // it, and keeps its seeders rather than letting them go. With peers on this computer alone.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn a_warm_peek_fetches_the_ends_and_keeps_its_peers() -> anyhow::Result<()> {
        const MIB: u64 = 1024 * 1024;
        let base = std::env::temp_dir().join(format!("watcher-torrent-warm-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let film: Vec<u8> = (0..32 * MIB as u32).map(|i| (i.wrapping_mul(2_654_435_761) >> 13) as u8).collect();
        let len = film.len() as u64;
        let (bytes, hash, seeders, peers) = seeded(&base, &film, 2).await?;
        let session = Session::new_with_opts(base.join("get"), quiet_options(false)).await?;
        let open = Open::new(session.clone(), Vec::new(), "0123456789abcdef".into(), 1);
        let (src, torrent) = added_as_peeked(&open, &bytes, &hash, &peers).await?;
        // A 32 MiB film of 10 minutes: about 56 kB a second, so 12 s of it is under a piece.
        let warm = Warm { file: None, minutes: Some(10), at: None };
        let json = open.peek(&src, Duration::from_secs(2), false, Some(warm)).await?;
        assert!(json.starts_with("{\"peers\":"), "{json}");
        let ends = async {
            loop {
                let head = torrent.file_range_ready(0, 0, EDGE_BYTES)?;
                let tail = torrent.file_range_ready(0, len - EDGE_BYTES, EDGE_BYTES)?;
                if head && tail {
                    return anyhow::Ok(());
                }
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
        };
        tokio::time::timeout(Duration::from_secs(30), ends).await??;
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert!(!torrent.file_range_ready(0, 16 * MIB, MIB)?, "nothing of the middle");
        let now = reading(&torrent, false);
        assert_eq!(now.seeders, 2, "its seeders kept");

        session.stop().await;
        for seeder in seeders {
            seeder.stop().await;
        }
        let _ = std::fs::remove_dir_all(&base);
        Ok(())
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
