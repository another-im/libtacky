//! Random bytes from the operating system.

use crate::Error;

/// Fill `buf` from the operating system's generator (`getrandom`). Every
/// key, IV, nonce and salt libtacky makes starts here; a failure is
/// [`Error::Random`] and the buffer's contents are then unspecified, never
/// to be used.
pub fn fill(buf: &mut [u8]) -> Result<(), Error> {
    getrandom::getrandom(buf).or(Err(Error::Random))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Two fills of 32 bytes are equal with probability 2^-256: if they are,
    /// the generator is broken, not unlucky.
    #[test]
    fn fills_differ() {
        let (mut a, mut b) = ([0; 32], [0; 32]);
        fill(&mut a).unwrap();
        fill(&mut b).unwrap();
        assert_ne!(a, b);
    }

    #[test]
    fn empty_fill_succeeds() {
        assert_eq!(fill(&mut []), Ok(()));
    }
}
