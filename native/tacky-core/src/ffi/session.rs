//! The XML boundary: `axs_parse_element` / `axs_write_element`, and the
//! error codes and the buffer free of `axs_*` (the `axh_*` HTTP client that
//! shared them went on 2026-09-29, HTTP-TCL.md §4: the transfers' client is
//! Tcl, lib/tackyhttp, over [`crate::ffi::tls`]).
//!
//! Until 2026-09-29 this file was also the session: one handle per account
//! over `tacky-xmpp`'s driver (`axs_open`, `axs_configure`,
//! `axs_connect`, `axs_send`, `axs_poll` and the rest). That is the core's
//! now -- an XMPP account on [`crate::Core`], reached through
//! `tacky_core_call` / `tacky_core_poll` ([`crate::ffi::tackycore`]) -- and the
//! entry points went once Tacky's `conn` had moved onto it. The settings
//! object, the node tree and the event vocabulary are the same ones, owned
//! by `tacky-core` (`xmpp::config_from_slice`, `tree`).
//!
//! # The tree
//!
//! A stanza is the node shape Tacky's `xmpprw` already uses, spelled in JSON:
//!
//! ```json
//! {"tag": "message", "ns": "jabber:client",
//!  "attrs": [["id", "1"], ["http://www.w3.org/XML/1998/namespace", "lang", "en"]],
//!  "body": "", "tail": "",
//!  "children": [{"tag": "body", "ns": "jabber:client", "attrs": [],
//!                "body": "hi", "tail": "", "children": []}]}
//! ```
//!
//! `body` is the text before the first child; each child's `tail` is the text
//! after it. An attribute is `[name, value]`, or `[namespace, name, value]` for
//! the rare namespaced one. Outbound, an empty `ns` inherits the parent's
//! (`jabber:client` at the root), which is what an `xmlns`-less element means
//! on the wire. Inbound, `ns` is always the resolved namespace.
//!
//! # Ownership
//!
//! Buffers returned by [`axs_parse_element`] and [`axs_write_element`] are
//! freed with [`axs_free`].

use std::ffi::c_int;
use std::ptr;

#[cfg(test)]
use minidom::{Element, Node};
use serde_json::Value;
#[cfg(test)]
use serde_json::json;

use crate::ffi::set_error;

pub use crate::ffi::AXS_OK;

/// Bad argument: null pointer, non-UTF-8, malformed JSON or XML, an element
/// or tree past [`AXS_MAX_ELEMENT_DEPTH`].
pub const AXS_E_ARG: c_int = 1;
/// Refused in this state. The `axh_*` HTTP client's (a handle already
/// closed); nothing answers it since that client went (2026-09-29), and the
/// value stays reserved.
pub const AXS_E_CLOSED: c_int = 2;
/// A thread could not be started. The `axh_*` HTTP client's, like
/// [`AXS_E_CLOSED`]: reserved since 2026-09-29.
pub const AXS_E_IO: c_int = 3;
/// A Rust panic below the ABI, caught at the boundary; the message is in
/// [`crate::ffi::axs_last_error`]. See the crate docs, "Panics".
pub const AXS_E_PANIC: c_int = 4;
/// How deep an element may nest, the root counting as 1, on every path that
/// turns XML into a tree or a tree into XML: [`axs_parse_element`],
/// [`axs_write_element`], and the core's stanzas both ways
/// (`crate::tree::MAX_DEPTH`, checked equal below). Deeper is
/// [`AXS_E_ARG`] with a message naming the depth.
///
/// Why a cap, and why here: an element is built, walked, written and dropped
/// recursively, and a stack overflow is not a panic the boundary can catch --
/// it aborts the host. The XML `axs_parse_element` takes is bytes a remote
/// contact authored (an OMEMO envelope once decrypted) that never met the
/// stream reader's own caps, so a few hundred KB of `<a>` would have been one
/// message that crashes the client at every launch. Now nothing that deep is
/// ever built: the parse refuses while building, and the tree converters
/// refuse before descending.
///
/// The value is the stream reader's `MAX_DEPTH` (checked equal at compile
/// time), so a stanza off the wire and an element out of one meet one rule.
/// Real XMPP sits under fifteen levels; a hundred is room for anything a XEP
/// might nest, not a budget to spend. The parse side is also under the
/// reader's byte (1 MiB) and element-count (65,536) caps; the JSON side is
/// under the same element count, and serde_json's own recursion limit (128
/// containers, so about 64 levels of `children`) trips before this on a tree
/// that arrives as text.
pub const AXS_MAX_ELEMENT_DEPTH: usize = 100;

const _: () = assert!(
    AXS_MAX_ELEMENT_DEPTH == tacky_xmpp::xmlstream::MAX_DEPTH,
    "the carried-element depth cap must be the stream reader's"
);
const _: () = assert!(
    AXS_MAX_ELEMENT_DEPTH == crate::tree::MAX_DEPTH,
    "the tree converters must refuse at the same depth"
);

fn fail_arg(msg: impl AsRef<str>) -> c_int {
    set_error(msg);
    AXS_E_ARG
}

fn out_json(v: &Value, out: *mut *mut u8, out_len: *mut usize) {
    let bytes = serde_json::to_vec(v).unwrap_or_default().into_boxed_slice();
    let len = bytes.len();
    let p = Box::into_raw(bytes).cast::<u8>();
    // SAFETY: caller-validated pointers.
    unsafe {
        *out = p;
        *out_len = len;
    }
}

fn out_bytes(bytes: Vec<u8>, out: *mut *mut u8, out_len: *mut usize) {
    let bytes = bytes.into_boxed_slice();
    let len = bytes.len();
    let p = Box::into_raw(bytes).cast::<u8>();
    // SAFETY: caller-validated pointers.
    unsafe {
        *out = p;
        *out_len = len;
    }
}

/// Free a buffer returned by [`axs_parse_element`] or [`axs_write_element`].
///
/// # Safety
///
/// `p`/`len` must be exactly what was handed out, freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn axs_free(p: *mut u8, len: usize) {
    crate::ffi::guarded_unit(|| {
        if p.is_null() {
            return;
        }
        // Zeroed before it is freed: a decrypted envelope may be in it, and
        // the cost is one memset.
        // SAFETY: a boxed slice's raw parts; capacity equals length, and
        // the buffer is writable for `len` bytes.
        unsafe {
            ptr::write_bytes(p, 0, len);
            drop(Vec::from_raw_parts(p, len, len));
        }
    })
}

// ---------------------------------------------------------------------------
// The tree

#[cfg(test)]
use crate::tree::NS_XML;

/// Parse one XML element into the tree a host node is made of.
///
/// Not for stanzas: the stream is this crate's, and a stanza reaches the host
/// as a tree already. This is for the XML a stanza *carries* -- an OMEMO SCE
/// envelope recovered from a decrypted payload, a bookmark's `<extensions/>`
/// blob -- which was never an element on the wire and so never met the parser.
/// It exists so that the host, which owns the tree, does not have to own an
/// XML parser as well.
///
/// The bytes are a remote party's, so they are read under the stream
/// reader's caps: [`AXS_MAX_ELEMENT_DEPTH`] levels, 65,536 elements, 1 MiB.
/// Past any of them, or not exactly one complete element, the return is
/// [`AXS_E_ARG`] and the message names what tripped.
///
/// `*out` receives JSON and is freed with [`axs_free`].
///
/// # Safety
///
/// `text` must be readable for `len` bytes; `out` and `out_len` must be valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn axs_parse_element(
    text: *const u8,
    len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> c_int {
    crate::ffi::guarded(AXS_E_PANIC, || {
        if text.is_null() || out.is_null() || out_len.is_null() {
            return fail_arg("null pointer");
        }
        // SAFETY: per contract.
        let bytes = unsafe { std::slice::from_raw_parts(text, len) };
        let s = match std::str::from_utf8(bytes) {
            Ok(s) => s,
            Err(e) => return fail_arg(format!("not utf-8: {e}")),
        };
        // Never `s.parse::<Element>()`: that builds as deep as the bytes say,
        // and the result is dropped recursively. This refuses while building.
        let el = match tacky_xmpp::xmlstream::parse_element(s) {
            Ok(el) => el,
            Err(e) => return fail_arg(format!("xml: {e}")),
        };
        match element_to_json(&el) {
            Ok(v) => out_json(&v, out, out_len),
            Err(m) => return fail_arg(m),
        }
        AXS_OK
    })
}

/// Serialise one tree back to XML text, the other half of
/// [`axs_parse_element`] and for the same callers.
///
/// Under the same caps: a tree nested past [`AXS_MAX_ELEMENT_DEPTH`] or
/// holding more than 65,536 elements is [`AXS_E_ARG`], as is anything the
/// XML writer could not serialise.
///
/// `*out` receives UTF-8 and is freed with [`axs_free`].
///
/// # Safety
///
/// `node` must be readable for `len` bytes; `out` and `out_len` must be valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn axs_write_element(
    node: *const u8,
    len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> c_int {
    crate::ffi::guarded(AXS_E_PANIC, || {
        if node.is_null() || out.is_null() || out_len.is_null() {
            return fail_arg("null pointer");
        }
        // SAFETY: per contract.
        let bytes = unsafe { std::slice::from_raw_parts(node, len) };
        let v: Value = match serde_json::from_slice(bytes) {
            Ok(v) => v,
            Err(e) => return fail_arg(format!("json: {e}")),
        };
        // No inherited namespace: a carried element declares its own, and one that
        // does not is not something we can invent a namespace for.
        let el = match json_to_element(&v, "") {
            Ok(el) => el,
            Err(m) => return fail_arg(m),
        };
        let mut buf: Vec<u8> = Vec::new();
        if let Err(e) = el.write_to(&mut buf) {
            return fail_arg(format!("xml: {e}"));
        }
        out_bytes(buf, out, out_len);
        AXS_OK
    })
}

// The conversions live in tacky-core, which this ABI and the core's share;
// re-exported under their old names so nothing that called them moves.
pub use crate::tree::{element_to_json, json_to_element};

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Duration, Instant};

    // Both helpers as the host calls them: bytes in, bytes out, freed here the
    // way axs_free frees them there.
    fn parsed(xml: &str) -> Value {
        let mut out: *mut u8 = ptr::null_mut();
        let mut len: usize = 0;
        assert_eq!(
            unsafe { axs_parse_element(xml.as_ptr(), xml.len(), &mut out, &mut len) },
            AXS_OK
        );
        let v: Value = serde_json::from_slice(unsafe { std::slice::from_raw_parts(out, len) }).unwrap();
        unsafe { axs_free(out, len) };
        v
    }

    fn written(v: &Value) -> String {
        let json = serde_json::to_vec(v).unwrap();
        let mut out: *mut u8 = ptr::null_mut();
        let mut len: usize = 0;
        assert_eq!(
            unsafe { axs_write_element(json.as_ptr(), json.len(), &mut out, &mut len) },
            AXS_OK
        );
        let s = String::from_utf8(unsafe { std::slice::from_raw_parts(out, len) }.to_vec()).unwrap();
        unsafe { axs_free(out, len) };
        s
    }

    #[test]
    fn an_element_a_stanza_carried_parses_to_a_tree() {
        // An OMEMO SCE envelope, which reaches the host as plaintext bytes and
        // never as an element on the wire.
        let v = parsed(
            "<envelope xmlns='urn:xmpp:sce:1'><content>\
             <body xmlns='jabber:client'>meet me</body></content><rpad>xyz</rpad></envelope>",
        );
        assert_eq!(v["tag"], "envelope");
        assert_eq!(v["ns"], "urn:xmpp:sce:1");
        assert_eq!(v["children"][0]["children"][0]["body"], "meet me");
        assert_eq!(v["children"][0]["children"][0]["ns"], "jabber:client");
        assert_eq!(v["children"][1]["body"], "xyz");
    }

    #[test]
    fn a_carried_element_survives_text_and_back() {
        let once = parsed("<extensions xmlns='urn:xmpp:bookmarks:1'>\
                           <state xmlns='urn:example:1' pinned='true'>a &amp; b</state></extensions>");
        let twice = parsed(&written(&once));
        assert_eq!(once, twice);
        // The escaping came back as text, not as an entity in the value.
        assert_eq!(twice["children"][0]["body"], "a & b");
        assert_eq!(twice["children"][0]["attrs"][0][1], "true");
    }

    // The settings object `account.configure` takes, through the parser the
    // core's XMPP backend uses (it was `axs_configure`'s): what it refuses
    // is refused by name, and not taken as a default.
    fn configure(json: &str) -> bool {
        crate::xmpp::config_from_slice(json.as_bytes(), crate::Role::Client).is_ok()
    }

    #[test]
    fn a_trust_anchor_is_taken_from_pem_and_refused_when_it_is_not_one() {
        let configure = |extra: &str| {
            configure(&format!(
                r#"{{"domain":"example.test","endpoint":{{"kind":"starttls","host":"127.0.0.1","port":5222}},
                    "username":"me","password":"secret"{extra}}}"#
            ))
        };
        let pem = "-----BEGIN CERTIFICATE-----\\nAAECAwQF\\n-----END CERTIFICATE-----\\n";
        assert!(configure(&format!(r#","tls_extra_roots_pem":"{pem}""#)));
        // A key is not a trust anchor, and neither is nothing.
        let key = "-----BEGIN PRIVATE KEY-----\\nAAAA\\n-----END PRIVATE KEY-----\\n";
        assert!(!configure(&format!(r#","tls_extra_roots_pem":"{key}""#)));
        assert!(!configure(r#","tls_extra_roots_pem":"just words""#));
        // Empty means what absent means: the native store alone.
        assert!(configure(r##","tls_extra_roots_pem":"""##));
    }

    /// The liveness knobs (LIVENESS.md §3) come in as milliseconds, each one
    /// on its own, and a value that is not a number is an argument error
    /// rather than a default taken silently.
    #[test]
    fn the_liveness_knobs_are_milliseconds() {
        let configure = |extra: &str| {
            configure(&format!(
                r#"{{"domain":"example.test","endpoint":{{"kind":"starttls","host":"127.0.0.1","port":5222}},
                    "username":"me","password":"secret"{extra}}}"#
            ))
        };
        assert!(configure(r#","ack_timeout_ms":60000,"probe_grace_ms":1000,"resume_timeout_ms":5000,"ping_interval_ms":90000"#));
        for key in ["ack_timeout_ms", "probe_grace_ms", "resume_timeout_ms", "ping_interval_ms"] {
            assert!(configure(&format!(r#","{key}":0"#)), "{key}: zero is a value");
            assert!(!configure(&format!(r#","{key}":"soon""#)), "{key}: words are not");
            assert!(!configure(&format!(r#","{key}":-1"#)), "{key}: neither is a negative");
        }
    }

    /// The endpoint kinds the JSON takes: the three named ones, `srv` with
    /// nothing beside it, and no endpoint at all, which is `srv`. A kind
    /// nobody knows, or a named kind missing its host, is an argument error
    /// and not a silent fallback to the lookup.
    #[test]
    fn an_endpoint_is_named_or_looked_up() {
        let configure =
            |endpoint: &str| configure(&format!(r#"{{"domain":"example.test"{endpoint},"username":"me","password":"secret"}}"#));
        assert!(configure(r#","endpoint":{"kind":"starttls","host":"xmpp.example.test","port":5222}"#));
        assert!(configure(r#","endpoint":{"kind":"directtls","host":"xmpp.example.test","port":5223}"#));
        assert!(configure(r#","endpoint":{"kind":"websocket","url":"wss://example.test/xmpp-websocket"}"#));
        assert!(configure(r#","endpoint":{"kind":"srv"}"#));
        assert!(configure(""), "no endpoint is the lookup");
        assert!(!configure(r#","endpoint":{"kind":"carrier-pigeon"}"#));
        assert!(!configure(r#","endpoint":{"kind":"starttls","port":5222}"#), "a named kind needs its host");
    }

    fn last_error() -> String {
        unsafe { std::ffi::CStr::from_ptr(crate::ffi::axs_last_error()) }
            .to_string_lossy()
            .into_owned()
    }

    fn nested_xml(levels: usize, close: bool) -> String {
        // The root names a namespace (an element without one is refused for
        // that, before its depth); the rest inherit it.
        let mut s = String::from("<a xmlns='x'>");
        s.extend((1..levels).map(|_| "<a>"));
        if close {
            s.extend((0..levels).map(|_| "</a>"));
        }
        s
    }

    fn nested_tree(levels: usize) -> Value {
        let mut v = json!({"tag":"a","ns":"","attrs":[],"body":"","tail":"","children":[]});
        for _ in 1..levels {
            v = json!({"tag":"a","ns":"","attrs":[],"body":"","tail":"","children":[v]});
        }
        v
    }

    fn nested_element(levels: usize) -> Element {
        let mut el = Element::builder("a", "x").build();
        for _ in 1..levels {
            el = Element::builder("a", "x").append(Node::Element(el)).build();
        }
        el
    }

    fn tree_depth(v: &Value) -> usize {
        1 + v["children"].as_array().and_then(|c| c.first()).map_or(0, tree_depth)
    }

    #[test]
    fn a_bottomless_carried_element_is_refused_and_the_handle_keeps_working() {
        // M2 of the 2026-09-23 review: what `str::parse::<Element>` would
        // have built here -- and then dropped, one stack frame per level --
        // is now refused while building, with the depth cap named, and the
        // next parse works as before.
        for xml in [nested_xml(10_000, false), nested_xml(10_000, true), nested_xml(AXS_MAX_ELEMENT_DEPTH + 1, true)] {
            let mut out: *mut u8 = ptr::null_mut();
            let mut len: usize = 0;
            assert_eq!(
                unsafe { axs_parse_element(xml.as_ptr(), xml.len(), &mut out, &mut len) },
                AXS_E_ARG
            );
            assert!(out.is_null());
            assert!(last_error().contains("depth"), "{}", last_error());
        }
        // Then the next parse works as before.
        let v = parsed("<a xmlns='x'><b/></a>");
        assert_eq!(v["children"][0]["tag"], "b");
    }

    #[test]
    fn a_bottomless_tree_is_refused_on_the_way_to_xml() {
        // Through the C surface a 10,000-deep tree is text, and serde_json's
        // own recursion limit (128 containers) refuses it before our check
        // could; either way it is AXS_E_ARG and not a stack.
        let text = format!(
            "{}{}",
            r#"{"tag":"a","children":["#.repeat(10_000),
            r#"{"tag":"a"}"#.to_owned() + &"]}".repeat(10_000)
        );
        let mut out: *mut u8 = ptr::null_mut();
        let mut len: usize = 0;
        assert_eq!(
            unsafe { axs_write_element(text.as_ptr(), text.len(), &mut out, &mut len) },
            AXS_E_ARG
        );
        assert!(out.is_null());
        assert!(last_error().starts_with("json:"), "{}", last_error());

        // A tree already parsed (the host's own, or one assembled in Rust)
        // meets our cap: at it is fine, one past is refused by name, and
        // neither direction builds anything that deep.
        assert!(json_to_element(&nested_tree(AXS_MAX_ELEMENT_DEPTH), "").is_ok());
        let e = json_to_element(&nested_tree(AXS_MAX_ELEMENT_DEPTH + 1), "").unwrap_err();
        assert!(e.contains("deeper than"), "{e}");
        // (No 10,000-deep `Value` here: serde_json's `Value` drops
        // recursively too, which is the whole reason the text form above is
        // refused before one is ever built.)
        // And the element count, for a wide tree rather than a deep one.
        let wide = json!({"tag":"r","children":
            (0..tacky_xmpp::xmlstream::MAX_ELEMENTS).map(|_| json!({"tag":"a"})).collect::<Vec<_>>()});
        let e = json_to_element(&wide, "").unwrap_err();
        assert!(e.contains("elements"), "{e}");

        // The other converter has the same bound.
        assert!(element_to_json(&nested_element(AXS_MAX_ELEMENT_DEPTH)).is_ok());
        let e = element_to_json(&nested_element(AXS_MAX_ELEMENT_DEPTH + 1)).unwrap_err();
        assert!(e.contains("deeper than"), "{e}");
    }

    #[test]
    fn a_stanza_at_both_caps_at_once_converts_in_linear_time() {
        // H1 of the 2026-09-25 review: depth and width were each tested to
        // the cap, their product was not, and the product is what a contact
        // sends. 99 nested <a> around 60,000 <b/> is under every reader cap
        // (100 levels, 65,536 elements, 1 MiB); converting it used to copy
        // each subtree once per level, twice over (the `Element` clone and
        // then the tree through `json!`) -- some six million elements alive
        // at the bottom, seconds on desktop, killed for memory on a phone,
        // and never acked so back at every launch. Borrowed, it is one pass.
        const DEPTH: usize = 99;
        const WIDTH: usize = 60_000;
        let mut row = Element::builder("row", "x");
        for _ in 0..WIDTH {
            row = row.append(Node::Element(Element::builder("b", "x").build()));
        }
        let mut el = row.build();
        for _ in 1..DEPTH {
            el = Element::builder("a", "x").append(Node::Element(el)).build();
        }
        let started = Instant::now();
        let v = element_to_json(&el).unwrap();
        let took = started.elapsed();
        assert!(took < Duration::from_secs(3), "the conversion took {took:?}");
        let mut node = &v;
        for _ in 1..DEPTH {
            assert_eq!(node["tag"], "a");
            node = &node["children"][0];
        }
        assert_eq!(node["tag"], "row");
        assert_eq!(node["children"].as_array().unwrap().len(), WIDTH);
        // The same element through the C surface, which is where a poll
        // result or a decrypted payload meets it: the XML is parsed under
        // the reader's caps and converted here, under the same bound.
        let xml = String::from(&el);
        assert!(xml.len() < 1 << 20, "{} bytes", xml.len());
        let started = Instant::now();
        let mut out: *mut u8 = ptr::null_mut();
        let mut len: usize = 0;
        assert_eq!(
            unsafe { axs_parse_element(xml.as_ptr(), xml.len(), &mut out, &mut len) },
            AXS_OK
        );
        let took = started.elapsed();
        assert!(took < Duration::from_secs(3), "the parse took {took:?}");
        // Byte for byte what the tree above serialises to (not parsed back:
        // serde_json's reader stops at 128 nested containers, and this is
        // 198; the host's own JSON reader is the one that takes it).
        let bytes = unsafe { std::slice::from_raw_parts(out, len) }.to_vec();
        unsafe { axs_free(out, len) };
        assert!(bytes == serde_json::to_vec(&v).unwrap());
    }

    #[test]
    fn the_tree_is_what_it_always_was() {
        // The shape and the bytes of the conversion, spelt out, so the
        // borrow above cannot have moved a tail or reordered a key: the
        // text before the first child is the body, text after a child is
        // that child's tail, and `Value` writes its keys sorted.
        let el: Element = "<m xmlns='j' a='1'>lead<x>in</x>mid<y xmlns='n' q:z='2' xmlns:q='urn:q'/>end</m>"
            .parse()
            .unwrap();
        let v = element_to_json(&el).unwrap();
        assert_eq!(
            v,
            json!({
                "tag": "m", "ns": "j", "attrs": [["a", "1"]], "body": "lead", "tail": "",
                "children": [
                    {"tag": "x", "ns": "j", "attrs": [], "body": "in", "tail": "mid", "children": []},
                    {"tag": "y", "ns": "n", "attrs": [["urn:q", "z", "2"]], "body": "", "tail": "end", "children": []},
                ],
            })
        );
        assert_eq!(
            serde_json::to_string(&v).unwrap(),
            r#"{"attrs":[["a","1"]],"body":"lead","children":[{"attrs":[],"body":"in","children":[],"ns":"j","tag":"x","tail":"mid"},{"attrs":[["urn:q","z","2"]],"body":"","children":[],"ns":"n","tag":"y","tail":"end"}],"ns":"j","tag":"m","tail":""}"#
        );
    }

    #[test]
    fn sixty_levels_still_convert_both_ways() {
        // Far past any XEP, comfortably inside the cap and inside serde_json's
        // limit, which is the point: the cap is room, not a budget.
        let v = parsed(&nested_xml(60, true));
        assert_eq!(tree_depth(&v), 60);
        let xml = written(&v);
        assert_eq!(xml.matches("<a").count(), 60);
        assert_eq!(parsed(&xml), v);
    }

    #[test]
    fn a_parse_that_cannot_work_is_an_argument_error() {
        let bad = "<open";
        let mut out: *mut u8 = ptr::null_mut();
        let mut len: usize = 0;
        assert_eq!(
            unsafe { axs_parse_element(bad.as_ptr(), bad.len(), &mut out, &mut len) },
            AXS_E_ARG
        );
    }

    #[test]
    fn a_stanza_survives_the_tree_round_trip() {
        let xml = "<message xmlns='jabber:client' to='a@b' type='chat' xml:lang='en'>lead\
                   <body>hi &amp; bye</body>tail<x xmlns='urn:x'><y/></x></message>";
        let el: Element = xml.parse().unwrap();
        let v = element_to_json(&el).unwrap();
        assert_eq!(v["tag"], "message");
        assert_eq!(v["ns"], "jabber:client");
        assert_eq!(v["body"], "lead");
        assert_eq!(v["children"][0]["tail"], "tail");
        assert_eq!(v["children"][0]["body"], "hi & bye");
        assert_eq!(v["children"][1]["ns"], "urn:x");
        let attrs = v["attrs"].as_array().unwrap();
        assert!(attrs.iter().any(|a| a[0] == NS_XML && a[1] == "lang" && a[2] == "en"), "{attrs:?}");

        let back = json_to_element(&v, "jabber:client").unwrap();
        assert_eq!(String::from(&back), String::from(&el));
    }

    #[test]
    fn an_empty_ns_inherits_and_a_bad_tree_is_refused() {
        let v = json!({"tag":"iq","ns":"","attrs":[["type","get"]],"body":"","tail":"",
                       "children":[{"tag":"query","ns":"jabber:iq:roster","attrs":[],"body":"","tail":"","children":[]},
                                   {"tag":"x","ns":"","attrs":[],"body":"t","tail":"","children":[]}]});
        let el = json_to_element(&v, "jabber:client").unwrap();
        assert_eq!(el.ns(), "jabber:client");
        assert!(el.get_child("query", "jabber:iq:roster").is_some());
        assert!(el.get_child("x", "jabber:client").is_some(), "{}", String::from(&el));
        assert!(json_to_element(&json!({"ns":"a"}), "b").is_err());
        assert!(json_to_element(&json!({"tag":"a","attrs":[["bad name","v"]]}), "b").is_err());
    }

    #[test]
    fn what_the_xml_writer_would_panic_on_is_refused_up_front() {
        // minidom's builder takes any element name and its encoder then
        // panics on the transport thread; each of these came back as an
        // error instead. Found by the Tcl suite sending a U+0001 in a body.
        let bad = [
            json!({"tag":"a b"}),
            json!({"tag":"a","body":"ctl\u{1}"}),
            json!({"tag":"a","attrs":[["k","v\u{0}"]]}),
            json!({"tag":"a","children":[{"tag":"b","tail":"\u{c}"}]}),
            json!({"tag":"a","attrs":[["urn:x","k","\u{fffe}"]]}),
        ];
        for v in &bad {
            let e = json_to_element(v, "jabber:client").expect_err(&v.to_string());
            assert!(e.contains("XML cannot carry") || e.contains("bad element name"), "{e}");
        }
        // And what XML does allow still passes, including the awkward legal ones.
        let ok = json!({"tag":"a","body":"tab\t nl\n cr\r \u{e000} \u{10ffff}","attrs":[["k","<>&\"'"]]});
        let el = json_to_element(&ok, "jabber:client").unwrap();
        assert!(String::from(&el).contains("&lt;&gt;&amp;"), "{}", String::from(&el));
    }

    #[test]
    fn both_helpers_refuse_nulls_bad_text_and_a_tree_that_is_not_an_element() {
        let text = b"<a xmlns='x'/>";
        let mut out: *mut u8 = ptr::null_mut();
        let mut len = 0usize;
        for f in [axs_parse_element as unsafe extern "C" fn(*const u8, usize, *mut *mut u8, *mut usize) -> c_int, axs_write_element] {
            assert_eq!(unsafe { f(ptr::null(), 0, &mut out, &mut len) }, AXS_E_ARG);
            assert_eq!(last_error(), "null pointer");
            assert_eq!(unsafe { f(text.as_ptr(), text.len(), ptr::null_mut(), &mut len) }, AXS_E_ARG);
            assert_eq!(unsafe { f(text.as_ptr(), text.len(), &mut out, ptr::null_mut()) }, AXS_E_ARG);
        }
        let bad = b"<a xmlns='x'>\xff</a>";
        assert_eq!(unsafe { axs_parse_element(bad.as_ptr(), bad.len(), &mut out, &mut len) }, AXS_E_ARG);
        assert!(last_error().starts_with("not utf-8: "), "{}", last_error());
        let not_json = b"<a/>";
        assert_eq!(unsafe { axs_write_element(not_json.as_ptr(), not_json.len(), &mut out, &mut len) }, AXS_E_ARG);
        assert!(last_error().starts_with("json: "), "{}", last_error());
        let tagless = br#"{"ns":"x"}"#;
        assert_eq!(unsafe { axs_write_element(tagless.as_ptr(), tagless.len(), &mut out, &mut len) }, AXS_E_ARG);
        assert_eq!(last_error(), "node has no tag");
        assert!(out.is_null());
        // A null buffer is nothing to free.
        unsafe { axs_free(ptr::null_mut(), 0) };
    }
}
