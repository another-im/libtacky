//! The reader's bounds through the ABI (1 MiB, 100 levels, 65,536
//! elements): a breach is CLOSED io and never a crash; under them an
//! element arrives whole; input past the queue's cap waits in TCP, in order.

mod stream_support;

use std::time::Duration;

use stream_support::*;
use tacky_core::view::OwnedNode;

fn breach(c: &Client) -> String {
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_IO, "{reason}");
    // Nothing behind it, ever.
    assert!(c.poll().is_none());
    assert_eq!(c.send(&message("late", "x")).0, E_CLOSED);
    reason
}

#[test]
fn a_bottomless_inbound_element_ends_the_connection_instead_of_the_process() {
    let (_r, c, _) = echo(Mode::Direct, TLS_REQUIRED);
    c.open_and_read();
    c.send_ok(&cmd("bottomless"));
    let reason = breach(&c);
    assert!(reason.contains("depth"), "{reason}");
}

#[test]
fn an_inbound_element_past_a_mebibyte_is_closed_io() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    c.open_and_read();
    c.send_ok(&cmd("big").attr("n", &(1usize << 20).to_string()));
    let reason = breach(&c);
    assert!(reason.contains("limit") || reason.contains("exceeds"), "{reason}");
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
    breach(&c);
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
    for i in 0..N {
        let m = c.expect_element();
        assert_eq!(attr(&m, "id"), Some(format!("b{i}").as_str()));
    }
    assert!(c.stats().bytes_in > (1 << 20) as u64);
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
