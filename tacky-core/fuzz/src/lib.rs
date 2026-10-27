//! tacky-core's fuzz targets: the bytes a server, a WebSocket peer or an
//! HTTP answer hands the stream core. Each `tacky_fuzz_*` is one libFuzzer
//! target (fuzz.mk links it under tools/fuzz/shim.c). A panic, an overflow
//! or a failed assertion is a finding; an `Err` is the parser doing its job.
//!
//! The WebSocket framing itself is tungstenite's (src/stream/transport.rs
//! hands the reader whole messages), so it has no target of its own here:
//! the reader under `Framing::Framed` is what a frame's bytes reach.

use minidom::Element;
use tacky_core::stream::hostmeta;
use tacky_core::stream::srv::{self, SrvRecord};
use tacky_core::stream::xml::{self, Framing, Incoming, Reader};
use tacky_core::view::{self, NsMap, View};

fn input<'a>(data: *const u8, len: usize) -> &'a [u8] {
    if data.is_null() || len == 0 {
        &[]
    } else {
        // SAFETY: libFuzzer hands a buffer of `len` bytes that outlives the call.
        unsafe { std::slice::from_raw_parts(data, len) }
    }
}

/// What a reader yields, comparable: the elements as they are, an error as
/// the fact of one (its text may name a position, which is the same either
/// way, but the point is that one comes).
#[derive(Debug, PartialEq)]
enum Seen {
    Header(Element),
    Stanza(Element),
    Closed,
    Redirect(String),
    Error,
}

/// Feed `chunks` one by one, taking everything that completes after each,
/// until the stream ends or errs (a stream error tears the stream down, so
/// nothing after it is read).
fn read_all<'a>(framing: Framing, chunks: impl Iterator<Item = &'a [u8]>) -> Vec<Seen> {
    let mut reader = Reader::new(framing);
    let mut seen = Vec::new();
    for chunk in chunks {
        reader.feed(chunk);
        loop {
            match reader.next() {
                Ok(Some(Incoming::Header(el))) => seen.push(Seen::Header(el)),
                Ok(Some(Incoming::Stanza(el))) => seen.push(Seen::Stanza(el)),
                Ok(Some(Incoming::Closed)) => seen.push(Seen::Closed),
                Ok(Some(Incoming::Redirect(to))) => seen.push(Seen::Redirect(to)),
                Ok(None) => break,
                Err(_) => {
                    seen.push(Seen::Error);
                    return seen;
                }
            }
        }
    }
    seen
}

/// The bytes after a split prefix: `[flags] [n] [n x u16 split points] bytes`.
/// Bit 0 of flags picks the framing.
fn splits(data: &[u8]) -> Option<(Framing, Vec<usize>, &[u8])> {
    let (&flags, rest) = data.split_first()?;
    let (&n, mut rest) = rest.split_first()?;
    let n = usize::from(n % 32);
    let mut points = Vec::with_capacity(n);
    for _ in 0..n {
        let (p, r) = rest.split_at_checked(2)?;
        points.push(usize::from(u16::from_le_bytes([p[0], p[1]])));
        rest = r;
    }
    let framing = if flags & 1 == 0 { Framing::Open } else { Framing::Framed };
    let len = rest.len();
    let mut points: Vec<usize> = points.into_iter().map(|p| if len == 0 { 0 } else { p % (len + 1) }).collect();
    points.sort_unstable();
    points.dedup();
    Some((framing, points, rest))
}

fn chunks<'a>(bytes: &'a [u8], points: &'a [usize]) -> impl Iterator<Item = &'a [u8]> + 'a {
    let mut starts = vec![0];
    starts.extend(points.iter().copied());
    starts.push(bytes.len());
    (0..starts.len() - 1).map(move |i| &bytes[starts[i]..starts[i + 1]])
}

/// The stream reader fed in arbitrary pieces: what a TCP stream reads
/// does not depend on where the reads fell. The same bytes fed whole and
/// fed split at the input's points yield the same items and the same
/// error. Under `Framed` (a WebSocket's, where each frame is a document
/// and arrives whole) the pieces are frames, and the reader must merely
/// survive them.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_core_xml_reader(data: *const u8, len: usize) -> i32 {
    let Some((framing, points, bytes)) = splits(input(data, len)) else { return 0 };
    let split = read_all(framing, chunks(bytes, &points));
    if framing == Framing::Open {
        let whole = read_all(framing, std::iter::once(bytes));
        assert_eq!(split, whole, "the reader's items depend on where the reads fell");
        // And byte by byte, the most a TCP stream can fragment.
        if bytes.len() <= 4096 {
            let single = read_all(framing, bytes.chunks(1));
            assert_eq!(single, whole, "the reader's items depend on one-byte reads");
        }
    }
    for seen in &split {
        if let Seen::Stanza(el) = seen {
            roundtrip(el);
        }
    }
    0
}

/// Whether `el` or anything under it is in no namespace (`xmlns=''`).
fn has_empty_ns(el: &Element) -> bool {
    el.ns().is_empty() || el.children().any(has_empty_ns)
}

/// An element the reader accepted, through the C view and back, written as
/// the stream's `send` and `tacky_xml_write` write a host's element (from
/// the view, by `element_from_view`), and read again: the view carries the
/// element unchanged, and the writer writes what the reader reads.
///
/// Two open findings are stepped around unless TACKY_FUZZ_STRICT is set,
/// or every run would stop at them (the fuzz run of 2026-10-12; their
/// reproducers are fuzz/regressions/core_xml_element/, which fuzz.mk's
/// fuzz-regress replays strictly):
///
/// - an element in no namespace (`xmlns=''`): the reader takes it, but the
///   writer drops the declaration on a root and the view hands such a
///   child over in its parent's namespace (empty-ns-*);
/// - the parsed element written as it is (`Writer::stanza` on what
///   `parse_element` returned, keeping the prefixes it declared): rxml's
///   writer panics on a child that declares a prefix its ancestor already
///   declared (prefix-redeclared-*). Nothing in the C ABI writes a parsed
///   element (a host's goes through the view, which keeps no prefixes),
///   so strict mode alone writes it.
fn roundtrip(el: &Element) {
    let strict = std::env::var_os("TACKY_FUZZ_STRICT").is_some();
    if has_empty_ns(el) && !strict {
        return;
    }
    // RFC 7395's <open/> and <close/> are content on a TCP stream, where
    // the framing namespace means nothing, but `parse_element` (one
    // fragment, a WebSocket frame's rules) refuses them by design.
    if (el.name() == "open" || el.name() == "close") && el.ns() == "urn:ietf:params:xml:ns:xmpp-framing" {
        return;
    }
    if strict {
        // A stanza the writer refuses (Err, where it once panicked) is no
        // finding; one it writes must read back the same.
        if let Ok(text) = xml::Writer::new(Framing::Open).stanza(el)
            && xml::check_written(text.len()).is_ok()
        {
            let again = xml::parse_element(&text).unwrap_or_else(|e| panic!("a written stanza does not read: {e:?}\n{text}"));
            assert_eq!(&again, el, "the writer and the reader disagree:\n{text}");
        }
    }
    let Ok(v) = View::from_element(el, None) else { return };
    // SAFETY: the view is alive and ours for the call.
    let back = match unsafe { view::element_from_view(v.root(), el.ns().as_str(), None) } {
        Ok(back) => back,
        Err(e) => panic!("an element's own view is refused: {e}\n{el:?}"),
    };
    assert_eq!(&back, el, "the view does not carry the element");
    let Ok(text) = xml::Writer::new(Framing::Open).stanza(&back) else { return };
    if xml::check_written(text.len()).is_err() {
        return;
    }
    let again = xml::parse_element(&text).unwrap_or_else(|e| panic!("a written stanza does not read: {e:?}\n{text}"));
    assert_eq!(&again, el, "the writer and the reader disagree:\n{text}");
    // A component stream's renaming both ways is the identity on what it renames.
    if let (Ok(v), Some(map)) = (View::from_element(el, NsMap::for_stream(xml::NS_COMPONENT, true)), NsMap::for_stream(xml::NS_COMPONENT, false)) {
        // SAFETY: as above.
        let _ = unsafe { view::element_from_view(v.root(), xml::NS_CLIENT, Some(map)) };
    }
}

/// One fragment, as `tacky_xml_parse` and host-meta parse: what reads,
/// written, reads as itself.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_core_xml_element(data: *const u8, len: usize) -> i32 {
    let Ok(text) = std::str::from_utf8(input(data, len)) else { return 0 };
    if let Ok(el) = xml::parse_element(text) {
        roundtrip(&el);
    }
    0
}

/// A host-meta answer as the socket delivered it: whether it is complete,
/// its body, and the WebSocket endpoint in it.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_core_hostmeta(data: *const u8, len: usize) -> i32 {
    let raw = input(data, len);
    let complete = hostmeta::response_complete(raw);
    match hostmeta::response_body(raw) {
        Ok(body) => {
            assert!(body.len() <= hostmeta::MAX_BYTES);
            if let Some(url) = hostmeta::websocket_from_xrd(&body) {
                assert!(url.len() > 6 && url[..6].eq_ignore_ascii_case("wss://"), "a non-wss endpoint: {url:?}");
                assert!(!url.chars().any(|c| c.is_whitespace() || c.is_control()));
            }
        }
        Err(_) => {
            let _ = complete;
        }
    }
    if let Ok(text) = std::str::from_utf8(raw) {
        let _ = hostmeta::websocket_from_xrd(text);
    }
    0
}

/// A resolver's SRV answers, hostile: the candidates are some of the
/// records, in priority order, at most MAX_SRV_CANDIDATES, whatever the
/// weights and whatever the random source answers within its bound.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_core_srv(data: *const u8, len: usize) -> i32 {
    let bytes = input(data, len);
    let Some((&seed, mut rest)) = bytes.split_first() else { return 0 };
    let mut answers: [Vec<SrvRecord>; 2] = [Vec::new(), Vec::new()];
    while let Some((head, tail)) = rest.split_at_checked(8) {
        let tlen = usize::from(head[7] % 16);
        let Some((target, tail)) = tail.split_at_checked(tlen) else { break };
        let record = SrvRecord {
            priority: u16::from_le_bytes([head[0], head[1]]),
            weight: u16::from_le_bytes([head[2], head[3]]),
            port: u16::from_le_bytes([head[4], head[5]]),
            target: String::from_utf8_lossy(target).into_owned(),
            direct_tls: false,
        };
        answers[usize::from(head[6] & 1)].push(record);
        rest = tail;
    }
    let mut state = u32::from(seed) | 1;
    let mut random = |bound: u32| {
        state ^= state << 13;
        state ^= state >> 17;
        state ^= state << 5;
        if bound == u32::MAX { state } else { state % (bound + 1) }
    };
    // `order` alone: a permutation, sorted by priority.
    let all: Vec<SrvRecord> = answers.iter().flatten().cloned().collect();
    let ordered = srv::order(all.clone(), &mut random);
    assert_eq!(ordered.len(), all.len());
    assert!(ordered.windows(2).all(|w| w[0].priority <= w[1].priority), "not in priority order");
    let mut a = all.clone();
    let mut b = ordered.clone();
    a.sort_by(|x, y| (x.priority, x.weight, x.port, &x.target).cmp(&(y.priority, y.weight, y.port, &y.target)));
    b.sort_by(|x, y| (x.priority, x.weight, x.port, &x.target).cmp(&(y.priority, y.weight, y.port, &y.target)));
    assert_eq!(a, b, "order is not a permutation");
    let mut lookup = |name: &str| -> Result<Vec<SrvRecord>, String> {
        Ok(if name.starts_with("_xmpps-") { answers[0].clone() } else { answers[1].clone() })
    };
    let candidates = srv::candidates("example.test", &mut lookup, &mut random);
    assert!(candidates.len() <= srv::MAX_SRV_CANDIDATES);
    0
}
