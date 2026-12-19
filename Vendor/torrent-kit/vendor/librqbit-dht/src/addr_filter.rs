//! Pier: strangers on the internet (trackers, DHT nodes, other peers) tell us
//! which addresses to connect to. None of them has a reason to send us to a
//! device in the user's home, and on iOS such a connection also brings up the
//! "find devices on your local network" question. So local addresses are skipped.

use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::atomic::{AtomicBool, Ordering};

static ALLOW_LOCAL: AtomicBool = AtomicBool::new(false);

/// Off by default. Tests turn it on to download from this computer.
pub fn set_allow_local_addrs(allow: bool) {
    ALLOW_LOCAL.store(allow, Ordering::Relaxed);
}

pub fn addr_allowed(addr: &SocketAddr) -> bool {
    ALLOW_LOCAL.load(Ordering::Relaxed) || (addr.port() != 0 && is_public(addr.ip()))
}

fn is_public(ip: IpAddr) -> bool {
    fn v4(ip: Ipv4Addr) -> bool {
        !(ip.is_private()
            || ip.is_loopback()
            || ip.is_link_local()
            || ip.is_unspecified()
            || ip.is_broadcast()
            || ip.is_multicast()
            || ip.octets()[0] == 0)
    }
    match ip {
        IpAddr::V4(ip) => v4(ip),
        IpAddr::V6(ip) => {
            if let Some(ip) = ip.to_ipv4_mapped() {
                return v4(ip);
            }
            let first = ip.segments()[0];
            !(ip.is_loopback()
                || ip.is_unspecified()
                || ip.is_multicast()
                || first & 0xffc0 == 0xfe80
                || first & 0xfe00 == 0xfc00)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_internet_addresses_pass() {
        let public = |s: &str| is_public(s.parse().unwrap());
        for ip in ["8.8.8.8", "100.64.1.1", "172.32.0.1", "2001:4860:4860::8888"] {
            assert!(public(ip), "{ip}");
        }
        for ip in [
            "127.0.0.1", "10.0.0.5", "192.168.1.1", "172.16.0.1", "169.254.1.1", "0.0.0.0",
            "224.0.0.251", "255.255.255.255", "::1", "fe80::1", "fd00::1", "::ffff:192.168.1.1",
            "ff02::fb",
        ] {
            assert!(!public(ip), "{ip}");
        }
    }
}
