// Android only. The HTTPS library checks certificates through Android's Java runtime, which a
// helper program started by the app doesn't have, so .torrent files are checked against the
// certificates Android itself trusts, read from disk.
use reqwest::{Certificate, ClientBuilder};

// The newest Androids keep their certificates in the Conscrypt module; older ones in /system.
const STORES: [&str; 2] = ["/apex/com.android.conscrypt/cacerts", "/system/etc/security/cacerts"];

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

// The client that fetches .torrent files, trusting only what Android trusts.
pub fn with_trusted(builder: ClientBuilder) -> anyhow::Result<ClientBuilder> {
    let roots = trusted();
    anyhow::ensure!(!roots.is_empty(), "No trusted certificates on this device");
    Ok(builder.tls_certs_only(roots))
}
