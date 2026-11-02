// Android only. The HTTPS library checks certificates through Android's Java runtime, which a
// helper program started by the app doesn't have, so .torrent files are fetched here instead,
// checked against the certificates Android itself trusts, read from disk.
use std::sync::OnceLock;
use std::time::Duration;

use reqwest::{Certificate, Client};

// The newest Androids keep their certificates in the Conscrypt module; older ones in /system.
const STORES: [&str; 2] = ["/apex/com.android.conscrypt/cacerts", "/system/etc/security/cacerts"];
const MOST: u64 = 16 * 1024 * 1024;

fn trusted() -> Vec<Certificate> {
    for store in STORES {
        let Ok(entries) = std::fs::read_dir(store) else { continue };
        let found: Vec<Certificate> = entries
            .filter_map(Result::ok)
            .filter_map(|e| std::fs::read(e.path()).ok())
            .filter_map(|pem| Certificate::from_pem(&pem).ok())
            .collect();
        if !found.is_empty() {
            return found;
        }
    }
    Vec::new()
}

fn client() -> anyhow::Result<&'static Client> {
    static CLIENT: OnceLock<Client> = OnceLock::new();
    if let Some(c) = CLIENT.get() {
        return Ok(c);
    }
    let roots = trusted();
    anyhow::ensure!(!roots.is_empty(), "No trusted certificates on this device");
    let built = Client::builder()
        .tls_certs_only(roots)
        .connect_timeout(Duration::from_secs(20))
        .timeout(Duration::from_secs(60))
        .build()?;
    Ok(CLIENT.get_or_init(|| built))
}

pub async fn fetch(url: &str) -> anyhow::Result<Vec<u8>> {
    let response = client()?.get(url).send().await?.error_for_status()?;
    if response.content_length().unwrap_or(0) > MOST {
        anyhow::bail!("Too big for a .torrent");
    }
    let bytes = response.bytes().await?;
    anyhow::ensure!(bytes.len() as u64 <= MOST, "Too big for a .torrent");
    Ok(bytes.to_vec())
}
