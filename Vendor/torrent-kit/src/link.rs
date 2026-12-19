//! Reading what names a torrent: a magnet link or a bare info hash.

use std::net::SocketAddr;

use crate::error::{Error, Result};

/// Public trackers for links that bring none of their own. The list is short on
/// purpose: every extra tracker can return people who do not have this torrent,
/// and they take up connections. Same list as the Pier desktop app.
const FALLBACK_TRACKERS: &[&str] = &[
    "udp://tracker.opentrackr.org:1337/announce",
    "http://tracker.opentrackr.org:1337/announce",
    "udp://open.stealth.si:80/announce",
    "udp://tracker.torrent.eu.org:451/announce",
    "udp://open.demonii.com:1337/announce",
    "udp://explodie.org:6969/announce",
    "udp://tracker.dler.org:6969/announce",
    "udp://exodus.desync.com:6969/announce",
    "udp://tracker-udp.gbitt.info:80/announce",
    "https://tracker.gcrenwp.top:443/announce",
    "https://tr.zukizuki.org:443/announce",
    "https://tracker.qu.ax:6969/announce",
];
const MOST_TRACKERS: usize = 40;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Link {
    /// 40 lowercase hex characters.
    pub hash: String,
    pub trackers: Vec<String>,
    /// Addresses of people who share it (`x.pe`).
    pub peers: Vec<SocketAddr>,
}

impl Link {
    /// `extra` are trackers that came next to the link, also in the form addons
    /// use: `tracker:udp://...` and `dht:...`.
    pub fn parse(text: &str, extra: &[String]) -> Result<Self> {
        let text = text.trim();
        let mut trackers = Vec::new();
        let mut peers = Vec::new();
        let hash = match info_hash(text) {
            Some(hash) => hash,
            None => {
                let url = url::Url::parse(text).map_err(|_| Error::bad_link())?;
                if url.scheme() != "magnet" {
                    return Err(Error::bad_link());
                }
                let mut hash = None;
                for (key, value) in url.query_pairs() {
                    match key.as_ref() {
                        "tr" => trackers.push(value.into_owned()),
                        "x.pe" => peers.extend(value.parse::<SocketAddr>()),
                        key if key == "xt" || key.starts_with("xt.") => {
                            let prefix = value.get(..9).unwrap_or_default();
                            if hash.is_none() && prefix.eq_ignore_ascii_case("urn:btih:") {
                                hash = info_hash(&value[9..]);
                            }
                        }
                        _ => {}
                    }
                }
                hash.ok_or_else(Error::bad_link)?
            }
        };
        trackers.extend(extra.iter().cloned());
        Ok(Self {
            hash,
            trackers: clean_trackers(trackers),
            peers,
        })
    }

    /// The engine only announces to trackers that are in the link itself, so they
    /// all go in there.
    pub fn magnet(&self) -> String {
        let mut magnet = format!("magnet:?xt=urn:btih:{}", self.hash);
        for tracker in &self.trackers {
            magnet.push_str("&tr=");
            magnet.extend(url::form_urlencoded::byte_serialize(tracker.as_bytes()));
        }
        magnet
    }
}

/// 40 hex characters, or the older spelling of 32 base32 ones.
pub fn info_hash(text: &str) -> Option<String> {
    if text.len() == 40 && text.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Some(text.to_ascii_lowercase());
    }
    if text.len() != 32 {
        return None;
    }
    let mut out = String::with_capacity(40);
    let (mut bits, mut count) = (0u32, 0);
    for byte in text.bytes() {
        let value = match byte.to_ascii_uppercase() {
            b @ b'A'..=b'Z' => b - b'A',
            b @ b'2'..=b'7' => b - b'2' + 26,
            _ => return None,
        };
        bits = (bits << 5) | value as u32;
        count += 5;
        while count >= 4 {
            count -= 4;
            out.push(char::from_digit((bits >> count) & 0xf, 16)?);
        }
        bits &= (1 << count) - 1;
    }
    Some(out)
}

fn clean_trackers(trackers: Vec<String>) -> Vec<String> {
    let mut clean: Vec<String> = Vec::new();
    for tracker in &trackers {
        let tracker = tracker.trim();
        let tracker = tracker.strip_prefix("tracker:").unwrap_or(tracker);
        let usable = url::Url::parse(tracker)
            .is_ok_and(|url| matches!(url.scheme(), "udp" | "http" | "https") && url.has_host());
        if usable && clean.len() < MOST_TRACKERS && !clean.iter().any(|known| known == tracker) {
            clean.push(tracker.to_string());
        }
    }
    if clean.is_empty() {
        clean.extend(FALLBACK_TRACKERS.iter().map(|t| t.to_string()));
    }
    clean
}

#[cfg(test)]
mod tests {
    use super::*;

    const HASH: &str = "08ada5a7a6183aae1e09d831df6748d566095a10";

    #[test]
    fn a_bare_hash_gets_the_public_trackers() {
        let link = Link::parse(&format!(" {} ", HASH.to_uppercase()), &[]).unwrap();
        assert_eq!(link.hash, HASH);
        assert_eq!(link.trackers.len(), FALLBACK_TRACKERS.len());
    }

    #[test]
    fn a_magnet_keeps_its_own_trackers_and_peers() {
        let link = Link::parse(
            &format!("magnet:?xt=urn:btih:{HASH}&dn=A%20Film&tr=udp%3A%2F%2Fone.example%3A80%2Fannounce&x.pe=1.2.3.4:5000&x.pe=junk"),
            &[
                "tracker:udp://two.example:80/announce".into(),
                "udp://one.example:80/announce".into(),
                format!("dht:{HASH}"),
                "wss://three.example".into(),
            ],
        )
        .unwrap();
        assert_eq!(link.hash, HASH);
        assert_eq!(
            link.trackers,
            [
                "udp://one.example:80/announce",
                "udp://two.example:80/announce"
            ]
        );
        assert_eq!(link.peers, ["1.2.3.4:5000".parse().unwrap()]);
        assert_eq!(
            link.magnet(),
            format!("magnet:?xt=urn:btih:{HASH}&tr=udp%3A%2F%2Fone.example%3A80%2Fannounce&tr=udp%3A%2F%2Ftwo.example%3A80%2Fannounce")
        );
    }

    #[test]
    fn the_older_spelling_of_a_hash_works() {
        // 20 bytes of 0x00 and of 0xff, and a mixed one.
        assert_eq!(info_hash(&"A".repeat(32)).unwrap(), "0".repeat(40));
        assert_eq!(info_hash(&"7".repeat(32)).unwrap(), "f".repeat(40));
        assert_eq!(
            info_hash("BCW2LJ5GDA5K4HQJ3AY56Z2I2VTASWQQ").as_deref(),
            Some("08ada5a7a6183aae1e09d831df6748d566095a10")
        );
    }

    #[test]
    fn anything_else_is_refused() {
        for text in [
            "",
            "hello",
            "https://example.com/a.torrent",
            "magnet:?dn=nothing",
            "magnet:?xt=urn:btih:1234",
            "magnet:?xt=urn:btmh:1220caf1e1c30e81cb361b9ee167c4aa64228a7fa4fa9f6105232b28ad099f3a302e",
            "magnet:?xt=\u{00e9}\u{00e9}\u{00e9}\u{00e9}\u{00e9}\u{00e9}",
            "../../../../../../../../../../etc/passwd",
        ] {
            assert_eq!(Link::parse(text, &[]).unwrap_err().code, "bad_link", "{text}");
        }
    }
}
