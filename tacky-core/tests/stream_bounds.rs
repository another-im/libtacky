//! The reader's bounds through the ABI (1 MiB, 100 levels, 65,536
//! elements, 256 attributes): a stanza over one of them is skipped and
//! arrives as a stub naming the cap, the stream going on behind it; a
//! stanza past the 16 MiB skip ceiling is CLOSED oversize, input that is not
//! XML CLOSED io, and neither a crash; under them an element arrives whole;
//! input past the queue's cap waits in TCP, in order.

mod stream_support;

use std::time::Duration;

use stream_support::*;
use tacky_core::stream::INPUT_CAP;
use tacky_core::view::OwnedNode;

fn breach(c: &Client, want: std::ffi::c_int) -> String {
    let (code, reason) = c.expect_closed();
    assert_eq!(code, want, "{reason}");
    // Nothing behind it, ever.
    assert!(c.poll().is_none());
    assert_eq!(c.send(&message("late", "x")).0, E_CLOSED);
    reason
}

/// The next element is the stub of a skipped stanza: its own name and the
/// attributes read before the cap, and only a `<refused/>` naming `cap`.
/// The stream goes on: an element sent behind it arrives.
fn skipped(c: &Client, id: &str, cap: &str) {
    let stub = c.expect_element();
    assert_eq!((stub.tag.as_str(), attr(&stub, "id")), ("message", Some(id)), "{stub:?}");
    assert_eq!(stub.children.len(), 1, "{stub:?}");
    let refused = &stub.children[0];
    assert_eq!((refused.tag.as_str(), refused.ns.as_str()), ("refused", "https://ns.another.im/refused/0"));
    assert_eq!(attr(refused, "cap"), Some(cap));
    c.send_ok(&cmd("big").attr("n", "10"));
    let next = c.expect_element();
    assert_eq!(attr(&next, "id"), Some("big"));
    assert_eq!(next.children[0].body.len(), 10);
}

#[test]
fn a_stanza_past_100_levels_is_skipped_and_the_stream_goes_on() {
    let (_r, c, _) = echo(Mode::Direct, TLS_REQUIRED);
    c.open_and_read();
    c.send_ok(&cmd("deep").attr("n", "150"));
    skipped(&c, "deep", "depth");
}

/// A stanza that never ends is counted, not built: nothing arrives and the
/// process holds nothing of it but its count.
#[test]
fn a_bottomless_inbound_element_is_counted_and_never_delivered() {
    let (_r, c, _) = echo(Mode::Direct, TLS_REQUIRED);
    c.open_and_read();
    c.send_ok(&cmd("bottomless"));
    std::thread::sleep(Duration::from_millis(300));
    assert!(c.poll().is_none());
}

#[test]
fn an_inbound_element_past_a_mebibyte_is_skipped() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    c.open_and_read();
    c.send_ok(&cmd("big").attr("n", &(1usize << 20).to_string()));
    skipped(&c, "big", "bytes");
}

/// Past the skip ceiling a stanza is not counted on: the end of the
/// connection, CLOSED oversize (the host does not resume it).
#[test]
fn an_inbound_element_past_the_skip_ceiling_is_closed_oversize() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    c.open_and_read();
    c.send_ok(&cmd("big").attr("n", &(17usize << 20).to_string()));
    let reason = breach(&c, CLOSED_OVERSIZE);
    assert!(reason.contains("ceiling"), "{reason}");
}

#[test]
fn a_large_element_under_the_bounds_arrives_whole() {
    let (_r, c, _) = echo(Mode::Wss, TLS_REQUIRED);
    c.open_and_read();
    c.send_ok(&cmd("big").attr("n", "700000"));
    let m = c.expect_element();
    assert_eq!(m.children[0].body.len(), 700_000);
}

#[test]
fn input_that_is_not_xml_is_closed_io() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    c.open_and_read();
    c.send_ok(&cmd("garbage"));
    breach(&c, CLOSED_IO);
}

/// Far more than the queue holds while nobody polls: the I/O thread stops
/// reading at the cap and goes on once polls take some; every element
/// arrives, in order.
#[test]
fn input_past_the_queue_cap_waits_and_arrives_in_order() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    c.open_and_read();
    const N: usize = 60_000;
    c.send_ok(&cmd("burst").attr("n", &N.to_string()));
    std::thread::sleep(Duration::from_millis(500));
    // Nobody polled: the thread read up to the cap (and one read past
    // it), then stopped.
    let held = c.stats().bytes_in;
    assert!(held >= INPUT_CAP as u64 && held < (INPUT_CAP + 64 * 1024) as u64, "{held}");
    for i in 0..N {
        let m = c.expect_element();
        assert_eq!(attr(&m, "id"), Some(format!("b{i}").as_str()));
    }
    assert!(c.stats().bytes_in > (1 << 20) as u64);
}

/// After the server's footer nothing it sends is kept: past a stanza's
/// worth of it the connection ends, CLOSED io, once.
#[test]
fn bytes_after_the_footer_are_not_buffered() {
    for mode in [Mode::Plain, Mode::Ws] {
        let (_r, c, _) = echo(mode, TLS_NONE);
        c.open_and_read();
        c.send_ok(&cmd("footer"));
        assert!(matches!(c.next(), Ev::Footer(_)), "{mode:?}");
        // Two frames' worth over a WebSocket, whose frames are capped.
        c.send_ok(&cmd("big").attr("n", "900000"));
        c.send_ok(&cmd("big").attr("n", "900000"));
        let (code, reason) = c.expect_closed();
        assert_eq!(code, CLOSED_IO, "{mode:?}: {reason}");
        assert!(reason.contains("after"), "{reason}");
        assert!(c.poll().is_none());
    }
}

#[test]
fn an_outbound_tree_past_the_bounds_is_refused_before_a_byte() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    c.open_and_read();
    let mut deep = OwnedNode::new("a", "urn:x");
    for _ in 0..100 {
        deep = OwnedNode::new("a", "urn:x").child(deep);
    }
    let before = c.stats().bytes_out;
    assert_eq!(c.send(&deep).0, E_ARG);
    assert!(last_error().contains("100"), "{}", last_error());
    let wide = (0..65_536).fold(OwnedNode::new("a", "urn:x"), |n, _| n.child(OwnedNode::new("b", "")));
    assert_eq!(c.send(&wide).0, E_ARG);
    std::thread::sleep(Duration::from_millis(50));
    assert_eq!(c.stats().bytes_out, before);
}

/// The same over a WebSocket, whose reads sweep the frames tungstenite
/// holds: the sweep stops at the cap too.
#[test]
fn websocket_input_past_the_queue_cap_waits_and_arrives_in_order() {
    let (_r, c, _) = echo(Mode::Ws, TLS_NONE);
    c.open_and_read();
    const N: usize = 40_000;
    c.send_ok(&cmd("burst").attr("n", &N.to_string()));
    let deadline = std::time::Instant::now() + T;
    while c.stats().bytes_in < INPUT_CAP as u64 {
        assert!(std::time::Instant::now() < deadline, "{:?}", c.stats());
        std::thread::sleep(Duration::from_millis(20));
    }
    std::thread::sleep(Duration::from_millis(300));
    let held = c.stats().bytes_in;
    assert!(held < (INPUT_CAP + 64 * 1024) as u64, "{held}");
    for i in 0..N {
        let m = c.expect_element();
        assert_eq!(attr(&m, "id"), Some(format!("b{i}").as_str()));
    }
}

/// 65,536 elements in one stanza arrive (the root counts); one more is
/// skipped.
#[test]
fn an_inbound_element_of_65536_elements_arrives_and_one_more_is_skipped() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    c.open_and_read();
    c.send_ok(&cmd("wide").attr("n", "65535"));
    assert_eq!(c.expect_element().children.len(), 65_535);
    c.send_ok(&cmd("wide").attr("n", "65536"));
    skipped(&c, "wide", "elements");
}

/// 256 attributes on a start tag arrive (the namespace declaration counts
/// as one: xmlns, id and 254 more); 257 are skipped.
#[test]
fn an_inbound_tag_of_256_attributes_arrives_and_one_more_is_skipped() {
    let (_r, c, _) = echo(Mode::Direct, TLS_REQUIRED);
    c.open_and_read();
    c.send_ok(&cmd("attrs").attr("n", "254"));
    assert_eq!(c.expect_element().attrs.len(), 255);
    c.send_ok(&cmd("attrs").attr("n", "255"));
    skipped(&c, "attrs", "attributes");
}
