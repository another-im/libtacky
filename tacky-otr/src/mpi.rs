//! OTR's MPI ("Data types": a four-byte big-endian length, then that many
//! bytes of big-endian magnitude, with no leading zero byte) and the INT
//! and DATA it is built from.

/// `magnitude` (leading zero bytes dropped) as an MPI.
pub(crate) fn encode(magnitude: &[u8]) -> Vec<u8> {
    let skip = magnitude.iter().take_while(|&&b| b == 0).count();
    let body = magnitude.get(skip..).unwrap_or(&[]);
    let mut out = Vec::with_capacity(4 + body.len());
    out.extend_from_slice(&u32_len(body.len()).to_be_bytes());
    out.extend_from_slice(body);
    out
}

/// A length as the four bytes of an INT; the lengths here are bounded far
/// below 2^32 by their callers.
fn u32_len(n: usize) -> u32 {
    u32::try_from(n).expect("an MPI is shorter than 4 GiB")
}

/// An INT off the front of `rest`.
pub(crate) fn read_u32(rest: &mut &[u8]) -> Option<u32> {
    let (head, tail) = rest.split_first_chunk::<4>()?;
    *rest = tail;
    Some(u32::from_be_bytes(*head))
}

/// A DATA (INT length, bytes) off the front of `rest`.
pub(crate) fn read_data<'a>(rest: &mut &'a [u8]) -> Option<&'a [u8]> {
    let n = usize::try_from(read_u32(rest)?).ok()?;
    if rest.len() < n {
        return None;
    }
    let (head, tail) = rest.split_at(n);
    *rest = tail;
    Some(head)
}

/// An MPI's magnitude off the front of `rest`: at most `max` bytes, and in
/// the minimum-length encoding the spec requires ("no leading 0x00 bytes"),
/// so one value has one encoding (a fingerprint and a MAC are over the
/// bytes as sent).
pub(crate) fn read<'a>(rest: &mut &'a [u8], max: usize) -> Option<&'a [u8]> {
    let mut probe = *rest;
    let magnitude = read_data(&mut probe)?;
    if magnitude.len() > max || magnitude.first() == Some(&0) {
        return None;
    }
    *rest = probe;
    Some(magnitude)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encode_drops_leading_zeros() {
        assert_eq!(encode(&[0, 0, 1, 2]), vec![0, 0, 0, 2, 1, 2]);
        assert_eq!(encode(&[]), vec![0, 0, 0, 0]);
        assert_eq!(encode(&[0]), vec![0, 0, 0, 0]);
    }

    #[test]
    fn read_takes_one_and_leaves_the_rest() {
        let bytes = [0, 0, 0, 1, 7, 9, 9];
        let mut rest = &bytes[..];
        assert_eq!(read(&mut rest, 8), Some(&[7u8][..]));
        assert_eq!(rest, &[9, 9]);
    }

    #[test]
    fn read_refuses_what_is_not_an_mpi() {
        for bad in [&[0u8, 0, 0][..], &[0, 0, 0, 2, 1][..], &[0, 0, 0, 1, 0][..], &[0, 0, 0, 3, 1, 2, 3][..]] {
            let mut rest = bad;
            assert_eq!(read(&mut rest, 2), None, "{bad:?}");
            assert_eq!(rest, bad, "nothing consumed on a refusal");
        }
        let mut rest = &[0xffu8, 0xff, 0xff, 0xff, 1][..];
        assert_eq!(read_data(&mut rest), None);
        let mut empty = &[0u8, 0, 0, 0][..];
        assert_eq!(read(&mut empty, 0), Some(&[][..]), "zero is the empty magnitude");
    }
}
