//! H.264 and H.265 for the frame format: which bytes of an Annex B access
//! unit stay in clear, and the emulation-prevention escaping that keeps the
//! encrypted rest from looking like a start code. Ported from client-sdk-js
//! `src/e2ee/worker/naluUtils.ts` and `src/e2ee/utils.ts` (livekit-client
//! 2.23.0) function by function, edge cases included, so both ends cut a
//! frame at the same byte.

use crate::Error;

/// The codec the NAL units are.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NaluCodec {
    /// H.264 (RFC 6184 NAL unit types).
    H264,
    /// H.265 (ITU-T H.265 NAL unit types).
    H265,
}

fn h264_type(b: u8) -> u8 {
    b & 0x1f
}

fn h265_type(b: u8) -> u8 {
    (b >> 1) & 0x3f
}

fn h264_slice(t: u8) -> bool {
    t == 5 || t == 1
}

fn h265_slice(t: u8) -> bool {
    // TRAIL_N .. RASL_R, BLA_W_LP .. CRA_NUT.
    matches!(t, 0..=9 | 16..=21)
}

/// The indices where NAL units start (after their 3- or 4-byte start
/// code). A stream that does not begin with a start code is
/// [`Error::Encoding`] ("byte stream contains leading data").
pub fn nalu_indices(s: &[u8]) -> Result<Vec<usize>, Error> {
    let len = s.len();
    let at = |i: usize| s.get(i).copied().unwrap_or(0xff);
    let mut out = Vec::new();
    if len < 4 {
        return Ok(out);
    }
    let search = len - 3;
    let (mut start, mut pos) = (0usize, 0usize);
    while pos < search {
        while pos < search {
            if pos + 1 < search && at(pos) == 0 && at(pos + 1) == 0 && at(pos + 2) == 0 && at(pos + 3) == 1 {
                break;
            }
            if at(pos) == 0 && at(pos + 1) == 0 && at(pos + 2) == 1 {
                break;
            }
            pos += 1;
        }
        if pos >= search {
            pos = len;
        }
        let mut end = pos;
        while end > start && at(end - 1) == 0 {
            end -= 1;
        }
        if start == 0 {
            if end != start {
                return Err(Error::Encoding);
            }
        } else {
            out.push(start);
        }
        let mut code = 3;
        if pos + 3 < len && at(pos) == 0 && at(pos + 1) == 0 && at(pos + 2) == 0 && at(pos + 3) == 1 {
            code = 4;
        }
        pos += code;
        start = pos;
    }
    Ok(out)
}

/// How many bytes of `data` stay in clear: up to and including the first two
/// bytes of the first slice NAL unit. `Ok(None)` when neither the bytes nor
/// `known` name a codec (the caller then treats the frame as VP8 does);
/// an access unit with no slice, or with leading data, is
/// [`Error::Encoding`]. The bytes outrank `known`, H.264 first (as
/// naluUtils.ts's `detectCodecFromNALUs` says why).
pub fn unencrypted_bytes(data: &[u8], known: Option<NaluCodec>) -> Result<Option<usize>, Error> {
    let indices = nalu_indices(data)?;
    let first = |i: &usize| data.get(*i).copied();
    let detected = if indices.iter().filter_map(first).any(|b| h264_slice(h264_type(b))) {
        Some(NaluCodec::H264)
    } else if indices.iter().filter_map(first).any(|b| h265_slice(h265_type(b))) {
        Some(NaluCodec::H265)
    } else {
        known
    };
    let Some(codec) = detected else { return Ok(None) };
    for i in &indices {
        let Some(b) = data.get(*i).copied() else { continue };
        let slice = match codec {
            NaluCodec::H264 => h264_slice(h264_type(b)),
            NaluCodec::H265 => h265_slice(h265_type(b)),
        };
        if slice {
            return Ok(Some(i + 2));
        }
    }
    Err(Error::Encoding)
}

/// Every 3-byte start code (00 00 01) rewritten as 4 (00 00 00 01), as a
/// receiver's depacketiser rebuilds them, so the header a sender
/// authenticates is the header the receiver sees.
pub fn normalize_start_codes(data: &[u8]) -> Vec<u8> {
    let at = |i: usize| data.get(i).copied().unwrap_or(0xff);
    let mut short = Vec::new();
    let mut i = 0;
    while i + 2 < data.len() {
        if at(i + 2) == 0 {
            i += 1;
            continue;
        }
        if at(i + 2) == 1 && at(i) == 0 && at(i + 1) == 0 && (i == 0 || at(i - 1) != 0) {
            short.push(i);
        }
        i += 3;
    }
    let mut out = Vec::with_capacity(data.len() + short.len());
    let mut from = 0;
    for to in short {
        out.extend_from_slice(data.get(from..to).unwrap_or_default());
        out.push(0);
        from = to;
    }
    out.extend_from_slice(data.get(from..).unwrap_or_default());
    out
}

/// Whether `data` holds an emulation-prevention sequence (00 00 03) that
/// begins before its last three bytes, as utils.ts's `needsRbspUnescaping`
/// looks.
pub fn needs_unescaping(data: &[u8]) -> bool {
    data.windows(3)
        .take(data.len().saturating_sub(3))
        .any(|w| w == [0, 0, 3])
}

/// The emulation-prevention bytes taken out (utils.ts's `parseRbsp`).
pub fn unescape(s: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(s.len());
    let mut i = 0;
    while let Some(&b) = s.get(i) {
        if s.len() - i >= 3 && b == 0 && s.get(i + 1) == Some(&0) && s.get(i + 2) == Some(&3) {
            out.extend_from_slice(&[0, 0]);
            i += 3;
        } else {
            out.push(b);
            i += 1;
        }
    }
    out
}

/// An emulation-prevention byte (03) put before every byte of 3 or less
/// that follows two zeros (utils.ts's `writeRbsp`).
pub fn escape(data: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(data.len() + data.len() / 64 + 1);
    let mut zeros = 0;
    for &b in data {
        if b <= 3 && zeros >= 2 {
            out.push(3);
            zeros = 0;
        }
        zeros = if b == 0 { zeros + 1 } else { 0 };
        out.push(b);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    const SPS: [u8; 6] = [0x67, 0x64, 0x00, 0x1f, 0xac, 0xd9];
    const PPS: [u8; 4] = [0x68, 0xee, 0x3c, 0xb0];
    const IDR: [u8; 8] = [0x65, 0x88, 0x84, 0x21, 0x43, 0x55, 0x66, 0x77];

    fn cat(parts: &[&[u8]]) -> Vec<u8> {
        parts.concat()
    }

    // The cases of client-sdk-js src/e2ee/worker/naluUtils.test.ts and
    // FrameCryptor.test.ts ("H.264 start codes (#2140)").
    #[test]
    fn indices_and_slice_offsets() {
        let au = cat(&[&[0, 0, 0, 1], &SPS, &[0, 0, 0, 1], &PPS, &[0, 0, 0, 1], &IDR]);
        assert_eq!(nalu_indices(&au), Ok(vec![4, 14, 22]));
        assert_eq!(unencrypted_bytes(&au, None), Ok(Some(24)));
        let three = cat(&[&[0, 0, 1], &SPS, &[0, 0, 1], &PPS, &[0, 0, 1], &IDR]);
        assert_eq!(nalu_indices(&three), Ok(vec![3, 12, 19]));
        assert_eq!(unencrypted_bytes(&three, Some(NaluCodec::H264)), Ok(Some(21)));
        // A P slice behind a 3-byte start code.
        assert_eq!(unencrypted_bytes(&[0, 0, 1, 0x41, 0x9a, 0x21, 0x43], None), Ok(Some(5)));
        // H.265: VPS (32), SPS (33), PPS (34), then an IDR_W_RADL (19) slice.
        let hevc = [0, 0, 0, 1, 0x40, 0x01, 0, 0, 0, 1, 0x42, 0x01, 0, 0, 0, 1, 0x44, 0x01, 0, 0, 0, 1, 0x26, 0x01, 0xaf, 0x00];
        assert_eq!(unencrypted_bytes(&hevc, None), Ok(Some(24)));
        // Inconclusive bytes: the known codec decides; none known, no NALU processing.
        let aud_only = [0, 0, 0, 1, 0x09, 0xf0, 0, 0, 0, 1, 0x09, 0xf0];
        assert_eq!(unencrypted_bytes(&aud_only, None), Ok(Some(6))); // AUD (9) reads as H.265's STSA_N (4)
        let sei_only = [0, 0, 0, 1, 0x0c, 0xff, 0xff];
        assert_eq!(unencrypted_bytes(&sei_only, None), Ok(None));
        assert_eq!(unencrypted_bytes(&sei_only, Some(NaluCodec::H264)), Err(Error::Encoding));
        // Leading data is refused; a short stream has no units.
        assert_eq!(nalu_indices(&[9, 9, 9, 9, 1, 2, 3, 4]), Err(Error::Encoding));
        assert_eq!(nalu_indices(&[0, 0, 1]), Ok(vec![]));
        // A start code at the very end names an empty unit, which is no slice.
        assert_eq!(unencrypted_bytes(&[0, 0, 0, 1, 0x41, 0x9a, 0, 0, 1], None), Ok(Some(6)));
    }

    #[test]
    fn start_codes_are_normalised() {
        let three = cat(&[&[0, 0, 1], &SPS, &[0, 0, 1], &PPS, &[0, 0, 1], &IDR[..2]]);
        let four = cat(&[&[0, 0, 0, 1], &SPS, &[0, 0, 0, 1], &PPS, &[0, 0, 0, 1], &IDR[..2]]);
        assert_eq!(normalize_start_codes(&three), four);
        assert_eq!(normalize_start_codes(&four), four);
        assert_eq!(normalize_start_codes(&[0, 0, 1, 0x41, 0x9a]), [0, 0, 0, 1, 0x41, 0x9a]);
        assert_eq!(normalize_start_codes(&[]), Vec::<u8>::new());
    }

    #[test]
    fn rbsp_escaping() {
        assert_eq!(escape(&[0, 0, 0, 0, 1, 2, 0, 0, 3, 5]), [0, 0, 3, 0, 0, 3, 1, 2, 0, 0, 3, 3, 5]);
        assert_eq!(escape(&[1, 2, 3]), [1, 2, 3]);
        for data in [&[0u8, 0, 0, 0, 1, 2, 0, 0, 3, 5][..], &[0, 0, 1, 0, 0, 2, 0, 0], &[7; 9]] {
            let e = escape(data);
            assert!(!e.windows(3).any(|w| w == [0, 0, 1] || w == [0, 0, 0]), "{e:?}");
            assert_eq!(unescape(&e), data);
        }
        assert!(needs_unescaping(&[0, 0, 3, 1]));
        assert!(!needs_unescaping(&[1, 0, 0, 3])); // the last three bytes are not looked at
        assert!(!needs_unescaping(&[0, 0, 3]));
        assert!(!needs_unescaping(&[]));
        assert_eq!(unescape(&[0, 0, 3]), [0, 0]);
        assert_eq!(unescape(&[0, 0]), [0, 0]);
    }
}
