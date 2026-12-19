// Wrapper for sha1 libraries to be able to swap them easily,
// e.g. to measure performance, or change implementations depending on platform.
//
// Changed for pier-torrent: the original takes SHA-1 from AWS-LC, a whole crypto
// library of its own. This copy only runs on Apple systems, where SHA-1 is part of
// the system and uses the processor's instructions for it.

#[cfg(not(target_vendor = "apple"))]
compile_error!("this copy of librqbit-sha1-wrapper only works on Apple systems");

use std::ffi::{c_int, c_void};

pub trait ISha1 {
    fn new() -> Self;
    fn update(&mut self, buf: &[u8]);
    fn finish(self) -> [u8; 20];
}

/// `CC_SHA1_CTX` from CommonCrypto/CommonDigest.h.
#[repr(C)]
#[derive(Default)]
struct Context {
    h: [u32; 5],
    nl: u32,
    nh: u32,
    data: [u32; 16],
    num: c_int,
}

extern "C" {
    fn CC_SHA1_Init(c: *mut Context) -> c_int;
    fn CC_SHA1_Update(c: *mut Context, data: *const c_void, len: u32) -> c_int;
    fn CC_SHA1_Final(md: *mut u8, c: *mut Context) -> c_int;
}

pub struct Sha1 {
    context: Context,
}

impl ISha1 for Sha1 {
    fn new() -> Self {
        let mut context = Context::default();
        // SAFETY: `context` has the layout the function expects.
        unsafe { CC_SHA1_Init(&mut context) };
        Self { context }
    }

    fn update(&mut self, buf: &[u8]) {
        for part in buf.chunks(1 << 30) {
            // SAFETY: `part` is valid for its length, which fits into 32 bits.
            unsafe { CC_SHA1_Update(&mut self.context, part.as_ptr().cast(), part.len() as u32) };
        }
    }

    fn finish(mut self) -> [u8; 20] {
        let mut result = [0u8; 20];
        // SAFETY: a SHA-1 is 20 bytes long.
        unsafe { CC_SHA1_Final(result.as_mut_ptr(), &mut self.context) };
        result
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn known_sums() {
        assert_eq!(std::mem::size_of::<Context>(), 96);
        let sum = |parts: &[&[u8]]| {
            let mut sha = Sha1::new();
            for part in parts {
                sha.update(part);
            }
            let sum = sha.finish();
            sum.iter().map(|b| format!("{b:02x}")).collect::<String>()
        };
        assert_eq!(sum(&[]), "da39a3ee5e6b4b0d3255bfef95601890afd80709");
        assert_eq!(sum(&[b"ab", b"c"]), "a9993e364706816aba3e25717850c26c9cd0d89d");
        assert_eq!(sum(&[&[b'a'; 1_000_000]]), "34aa973cd4c4daa4f61eeb2bdbad27316534016f");
    }
}
