//! Random bytes from the operating system.

use crate::Error;

/// Fill `buf` from the operating system's generator (`getrandom`). Every
/// key, IV, nonce and salt libtacky makes starts here; a failure is
/// [`Error::Random`] and the buffer's contents are then unspecified, never
/// to be used.
pub fn fill(buf: &mut [u8]) -> Result<(), Error> {
    os(buf).or(Err(Error::Random))
}

/// The generator itself: `getrandom` in every build but this crate's own
/// tests, where [`fault::failing`] can make it fail part way (the seam the
/// tests below and ffi.rs's take; nothing of it is compiled otherwise).
#[cfg(not(test))]
use getrandom::getrandom as os;

#[cfg(test)]
fn os(buf: &mut [u8]) -> Result<(), getrandom::Error> {
    match fault::FAULT.get() {
        // The way getrandom's own backends fail: getentropy fills 256-byte
        // chunks one by one, so a failure can come after bytes were written.
        Some(written) => {
            buf.iter_mut().take(written).for_each(|b| *b = 0xa5);
            Err(getrandom::Error::UNSUPPORTED)
        }
        None => getrandom::getrandom(buf),
    }
}

#[cfg(test)]
pub(crate) mod fault {
    use std::cell::Cell;

    thread_local! {
        /// While set, the generator writes this many bytes and then fails.
        /// Per thread, so the tests running beside one never see it.
        pub(super) static FAULT: Cell<Option<usize>> = const { Cell::new(None) };
    }

    /// Run `f` with the generator failing after `written` bytes.
    pub(crate) fn failing<R>(written: usize, f: impl FnOnce() -> R) -> R {
        FAULT.set(Some(written));
        let r = f();
        FAULT.set(None);
        r
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    /// Guards against a generator that fails being taken for one that
    /// worked: the error is Error::Random, before or after a partial write.
    #[test]
    fn a_failing_generator_is_error_random() {
        for written in [0, 1, 16, 32] {
            let mut buf = [0; 32];
            assert_eq!(fault::failing(written, || fill(&mut buf)), Err(Error::Random), "after {written} bytes");
        }
        // The seam is gone again: the same thread fills normally.
        assert_eq!(fill(&mut [0; 32]), Ok(()));
    }

    /// Guards against a caller going on with the bytes of a failed fill: the
    /// `?` every caller puts after fill stops it before it reads them.
    #[test]
    fn a_failed_fill_stops_its_caller() {
        fn make_key() -> Result<[u8; 32], Error> {
            let mut key = [0; 32];
            fill(&mut key)?;
            Ok(key)
        }
        assert_eq!(fault::failing(16, make_key), Err(Error::Random));
        assert!(make_key().is_ok());
    }

    /// Guards against a backend stubbed to zeros or a constant, or one that
    /// restarts the same stream on every call: two fills of 32 bytes are
    /// equal with probability 2^-256.
    #[test]
    fn fills_differ() {
        let (mut a, mut b) = ([0; 32], [0; 32]);
        fill(&mut a).unwrap();
        fill(&mut b).unwrap();
        assert_ne!(a, [0; 32]);
        assert_ne!(a, b);
    }

    /// Guards against a backend that fills only the start of a long request
    /// (getentropy takes at most 256 bytes a call, so getrandom loops) or
    /// repeats one block through it: every 256-byte chunk of 64 KiB and a
    /// tail is written and no two are equal, and all 256 byte values occur
    /// (one missing has probability about 2^-360).
    #[test]
    fn a_long_fill_is_written_throughout() {
        let mut buf = vec![0u8; 65536 + 17];
        fill(&mut buf).unwrap();
        let chunks: Vec<&[u8]> = buf.chunks(256).collect();
        assert!(chunks.iter().all(|c| c.iter().any(|&b| b != 0)), "a chunk left zero");
        assert_eq!(chunks.iter().collect::<HashSet<_>>().len(), chunks.len(), "a chunk repeated");
        assert_eq!(buf.iter().collect::<HashSet<_>>().len(), 256, "a byte value never drawn");
    }

    /// Guards the empty request (an empty salt or nonce slot) against being
    /// reported as Error::Random by a backend that refuses a zero length.
    #[test]
    fn empty_fill_succeeds() {
        assert_eq!(fill(&mut []), Ok(()));
    }
}
