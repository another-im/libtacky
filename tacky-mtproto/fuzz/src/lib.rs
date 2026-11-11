//! tacky-mtproto's fuzz target (fuzz.mk, `make fuzz-mtproto`): MTProto
//! 2.0's parsers and checks of what a peer or the server sends, through the
//! C ABI. tools/fuzz/shim.c names `tacky_fuzz_mtproto` as
//! LLVMFuzzerTestOneInput. A panic, an overflow or a failed assertion is a
//! finding; an error code is the function doing its job. The target was
//! tacky-crypto's `crypto_mtproto` until libtacky 1.3.

fn input<'a>(data: *const u8, len: usize) -> &'a [u8] {
    if data.is_null() || len == 0 {
        &[]
    } else {
        // SAFETY: libFuzzer hands a buffer of `len` bytes that outlives the call.
        unsafe { std::slice::from_raw_parts(data, len) }
    }
}

/// Take `n` bytes off the front, or what is left.
fn take<'a>(rest: &mut &'a [u8], n: usize) -> &'a [u8] {
    let n = n.min(rest.len());
    let (head, tail) = rest.split_at(n);
    *rest = tail;
    head
}

fn byte(rest: &mut &[u8]) -> u8 {
    take(rest, 1).first().copied().unwrap_or(0)
}

/// The key tests/mtproto/vectors.txt seals its messages under (gen.py's),
/// so the seeds tools/fuzz/seeds.py takes from there open here.
fn mtproto_key() -> &'static [u8] {
    static KEY: std::sync::OnceLock<Vec<u8>> = std::sync::OnceLock::new();
    KEY.get_or_init(|| {
        let line = include_str!("../../tests/mtproto/vectors.txt").lines().find(|l| l.starts_with("seal ")).expect("a seal vector");
        let hex = line.split(' ').find_map(|w| w.strip_prefix("key=")).expect("its key");
        (0..hex.len()).step_by(2).map(|i| u8::from_str_radix(&hex[i..i + 2], 16).expect("hex")).collect()
    })
}

/// MTProto 2.0's parsers and checks of what a peer or the server sends,
/// through the C ABI: `[op] data`.
///
/// - 0, 1: a message (`msg_key(16) ciphertext`) opened under the vectors' key as
///   the creator's (x 0) or the other side's (x 8); one that opens gives a
///   TL object no longer than its framing allows, and sealing that object
///   again opens to it once more
/// - 2: `[g] p(256) peer` to `tacky_mtproto_dh_check` (p and g, then the
///   peer) and the peer to `tacky_mtproto_dh_agree`, which must agree with
///   the check about it
/// - 3: AES-256-IGE fed in pieces whose lengths the input picks
///   (`[n] [len]*n data`): a piece of other than whole blocks is refused
///   and changes nothing, and decrypting what was encrypted, in the same
///   pieces, gives the data back
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_mtproto(data: *const u8, len: usize) -> i32 {
    use tacky_mtproto::ffi::*;
    let mut rest = input(data, len);
    let op = byte(&mut rest) % 4;
    let key = mtproto_key();
    assert_eq!(key.len(), 256);
    // SAFETY: every pointer is to a live buffer of the length passed with it,
    // and every cipher is made, used and freed here.
    unsafe {
        match op {
            0 | 1 => {
                let x = if op == 0 { 0 } else { 8 };
                let mut mk = [0u8; 16];
                let m = take(&mut rest, 16);
                mk[..m.len()].copy_from_slice(m);
                let ct = rest.to_vec();
                let mut out = vec![0u8; ct.len()];
                let mut out_len = 0usize;
                let rc = tacky_mtproto_open(key.as_ptr(), x, mk.as_ptr(), ct.as_ptr(), ct.len(), out.as_mut_ptr(), out.len(), &mut out_len);
                if rc == 0 {
                    assert!(out_len + 4 + 12 <= ct.len(), "a TL object of {out_len} from {} bytes", ct.len());
                    let tl = out[..out_len].to_vec();
                    let mut sealed = vec![0u8; tl.len() + TACKY_MTPROTO_SEAL_OVERHEAD];
                    let mut sealed_len = 0usize;
                    assert_eq!(tacky_mtproto_seal(key.as_ptr(), x, tl.as_ptr(), tl.len(), sealed.as_mut_ptr(), sealed.len(), &mut sealed_len), 0);
                    let (m2, c2) = sealed[..sealed_len].split_at(16);
                    let mut again = vec![0u8; c2.len()];
                    let mut again_len = 0usize;
                    assert_eq!(tacky_mtproto_open(key.as_ptr(), x, m2.as_ptr(), c2.as_ptr(), c2.len(), again.as_mut_ptr(), again.len(), &mut again_len), 0);
                    assert_eq!(&again[..again_len], &tl[..], "seal then open is not the identity");
                } else {
                    assert!(rc == TACKY_MTPROTO_E_INVALID || rc == TACKY_MTPROTO_E_LENGTH, "open: {rc}");
                }
            }
            2 => {
                let g = i32::from(byte(&mut rest) % 10);
                let mut p = [0u8; 256];
                let pt = take(&mut rest, 256);
                p[..pt.len()].copy_from_slice(pt);
                let peer = rest.to_vec();
                let group = tacky_mtproto_dh_check(p.as_ptr(), g, std::ptr::null(), 0);
                let with_peer = tacky_mtproto_dh_check(p.as_ptr(), g, peer.as_ptr(), peer.len());
                assert!(group == 0 || with_peer == group, "a peer made a bad group good");
                let mut shared = [0u8; 256];
                let agreed = tacky_mtproto_dh_agree(p.as_ptr(), [3u8; 256].as_ptr(), peer.as_ptr(), peer.len(), shared.as_mut_ptr());
                if group == 0 {
                    assert_eq!(agreed, with_peer, "dh_agree and dh_check disagree about the peer");
                }
            }
            _ => {
                let n = usize::from(byte(&mut rest) % 8);
                let cuts: Vec<usize> = (0..n).map(|_| usize::from(byte(&mut rest))).collect();
                let plain = rest.to_vec();
                let (k, iv) = ([0x11u8; 32], [0x22u8; 32]);
                let (enc, dec) = (tacky_mtproto_ige_new(k.as_ptr(), iv.as_ptr(), 1), tacky_mtproto_ige_new(k.as_ptr(), iv.as_ptr(), 0));
                let mut ct = Vec::new();
                let mut at = 0;
                let mut pieces = Vec::new();
                for cut in cuts.into_iter().chain(std::iter::once(usize::MAX)) {
                    let piece = &plain[at..at + cut.min(plain.len() - at)];
                    let mut out = vec![0u8; piece.len()];
                    let rc = tacky_mtproto_ige_update(enc, piece.as_ptr(), piece.len(), out.as_mut_ptr());
                    if piece.len() % 16 == 0 {
                        assert_eq!(rc, 0);
                        ct.extend_from_slice(&out);
                        pieces.push(piece.len());
                        at += piece.len();
                    } else {
                        assert_eq!(rc, TACKY_MTPROTO_E_LENGTH);
                    }
                }
                let mut back = Vec::new();
                let mut from = 0;
                for piece in pieces {
                    let mut out = vec![0u8; piece];
                    assert_eq!(tacky_mtproto_ige_update(dec, ct[from..].as_ptr(), piece, out.as_mut_ptr()), 0);
                    back.extend_from_slice(&out);
                    from += piece;
                }
                assert_eq!(&back[..], &plain[..at], "IGE decrypt of encrypt is not the identity");
                tacky_mtproto_ige_free(enc);
                tacky_mtproto_ige_free(dec);
            }
        }
    }
    0
}
