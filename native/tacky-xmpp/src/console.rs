//! The XML console's view of the stream: every top-level element the session
//! writes or reads, as text a user may look at, with the credentials taken
//! out.
//!
//! Off unless the host turns it on ([`crate::session::Command::SetConsole`]);
//! while off nothing here runs. While on, each element becomes one
//! [`crate::api::Event::Console`]: its direction, its text and its size.
//!
//! What is shown is the user's own stream, as it is, except what would let
//! someone who reads over their shoulder (or a screenshot in a bug report)
//! sign in as them or take their session over:
//!
//! - SASL (RFC 6120): the payload of `<auth/>`, `<challenge/>`,
//!   `<response/>` and `<success/>`.
//! - SASL2 (XEP-0388): `<initial-response/>`, `<challenge/>`,
//!   `<response/>` and `<additional-data/>`; the XEP-0480 upgrade's
//!   `<hash/>`.
//! - FAST (XEP-0484): the `token` attribute of `<token/>`.
//! - Stream management (XEP-0198): the resume id (`<enabled id/>`,
//!   `<resume previd/>`, `<resumed previd/>`), a credential (§4.11).
//! - An XEP-0114 component's `<handshake/>`.
//! - Anywhere: `<password/>` and `<secret/>` (XEP-0077 registration and
//!   password change, a room password), a data form's `text-private` field
//!   and one whose var names a password, passphrase or secret (not a
//!   boolean) or is pin or token, and an XEP-0363 slot's `Authorization`
//!   and `Cookie` headers.
//!
//! Each is replaced by [`REDACTED`]. The size reported is the element's
//! before any of that: what went over the wire.
//!
//! Sizes: an outbound element's is exact, the bytes handed to the
//! transport (before TLS or WebSocket framing). An inbound element's is the
//! length of the element as the parser built it, written out again: the
//! reader does not keep the bytes an element came in, so attribute quotes,
//! namespace declarations and character references may differ by a few
//! bytes from what the server wrote.
//!
//! An element longer than [`MAX_XML`] (an archive page, an avatar) is cut
//! there, at a character boundary, and says so; its size is still the
//! whole of it.
//!
//! The backlog ([`Ring`]): a host may also have the session keep the last
//! elements it rendered, in memory, while the console is off
//! ([`crate::session::Command::SetConsoleRing`]), so that a console opened
//! after something went wrong still shows what led to it. The elements kept
//! are the same redacted, bounded lines, stamped with the wall clock; they
//! are handed to the host only when it asks
//! ([`crate::session::Session::console_backlog`]), never logged, never
//! stored. A ring of size 0 (the default) keeps nothing, and while it and
//! the console are both off nothing here runs.

use std::borrow::Cow;

use minidom::{Element, Node};

use crate::stream::{NS_FAST, NS_SASL, NS_SASL2, NS_SCRAM_UPGRADE, NS_SM};
use crate::xmlstream::{NS_FRAMING, NS_STREAM, parse_element};

/// What a secret is replaced with.
pub const REDACTED: &str = "[redacted]";

/// The longest text one console event carries, in bytes; past it the text
/// is cut and [`truncated`] says by how much.
pub const MAX_XML: usize = 64 * 1024;

/// `jabber:x:data`
const NS_DATA: &str = "jabber:x:data";
/// `urn:xmpp:http:upload:0`
const NS_UPLOAD: &str = "urn:xmpp:http:upload:0";

/// One element for the console: its text, redacted and bounded, and its
/// size in bytes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Line {
    /// The element as text, at most [`MAX_XML`] bytes plus the marker.
    pub xml: String,
    /// The whole element's size, before redaction and truncation.
    pub bytes: usize,
}

/// An element the session wrote: `frame` is exactly what went to the
/// transport. The stream's header and footer are not elements and are shown
/// as they are; they carry nothing secret.
pub fn outbound(frame: &[u8]) -> Line {
    let bytes = frame.len();
    let text = String::from_utf8_lossy(frame);
    let shown: Cow<'_, str> = if text.starts_with("<?xml") || text.starts_with("</") {
        text
    } else if !might_carry_secret(&text) {
        text
    } else {
        match parse_element(&text) {
            Ok(mut el) => {
                if redact(&mut el) {
                    Cow::Owned(String::from(&el))
                } else {
                    text
                }
            }
            // Ours, so it parses; one that did not is not shown rather than
            // shown unchecked.
            Err(_) => Cow::Owned(format!("<!-- {bytes} bytes not shown: not checked for secrets -->")),
        }
    };
    Line { xml: truncated(shown.into_owned(), bytes), bytes }
}

/// An element the session read.
pub fn inbound(el: &Element) -> Line {
    let whole = String::from(el);
    let bytes = whole.len();
    let xml = if needs_redaction(el) {
        let mut copy = el.clone();
        redact(&mut copy);
        String::from(&copy)
    } else {
        whole
    };
    Line { xml: truncated(xml, bytes), bytes }
}

/// The server's stream header (`<stream:stream>` or RFC 7395's `<open/>`).
/// The parser hands it over as an element with no children, which writes
/// out self-closed; a stream header is an opening tag, so it is shown as
/// one.
pub fn inbound_header(hdr: &Element) -> Line {
    let mut xml = String::from(hdr);
    if hdr.is("stream", NS_STREAM) && xml.ends_with("/>") {
        xml.truncate(xml.len() - 2);
        xml.push('>');
    }
    let bytes = xml.len();
    Line { xml: truncated(xml, bytes), bytes }
}

/// The server closed the stream.
pub fn inbound_close(framed: bool) -> Line {
    let xml = if framed { format!("<close xmlns='{NS_FRAMING}'/>") } else { "</stream:stream>".to_owned() };
    Line { bytes: xml.len(), xml }
}

/// `xml` cut to [`MAX_XML`] bytes, with a marker naming the whole size.
pub fn truncated(mut xml: String, bytes: usize) -> String {
    if xml.len() <= MAX_XML {
        return xml;
    }
    let mut cut = MAX_XML;
    while !xml.is_char_boundary(cut) {
        cut -= 1;
    }
    xml.truncate(cut);
    xml.push_str(&format!("[truncated: {cut} of {bytes} bytes shown]"));
    xml
}

/// A cheap first look at outbound text: nothing in it could be one of the
/// secrets [`redact`] takes out, so it need not be parsed. False positives
/// cost a parse; a false negative would be a leak, so every rule's
/// namespace or name is here.
fn might_carry_secret(text: &str) -> bool {
    const MARKS: [&str; 12] = [
        "xmpp-sasl",
        "urn:xmpp:sasl:2",
        "urn:xmpp:fast:0",
        "urn:xmpp:sm:3",
        "scram-upgrade",
        "handshake",
        "password",
        "secret",
        "jabber:x:data",
        "http:upload",
        "<pin",
        "token",
    ];
    MARKS.iter().any(|m| text.contains(m))
}

/// Whether [`redact`] would change anything in `el`.
fn needs_redaction(el: &Element) -> bool {
    rule(el) != Rule::Keep || el.children().any(needs_redaction)
}

#[derive(Debug, PartialEq, Eq)]
enum Rule {
    Keep,
    /// The element's text.
    Text,
    /// These attributes' values.
    Attrs(&'static [&'static str]),
    /// The `<value/>` children's text (a data form field).
    Values,
}

fn rule(el: &Element) -> Rule {
    let ns = el.ns();
    let name = el.name();
    match ns.as_str() {
        NS_SASL if matches!(name, "auth" | "challenge" | "response" | "success") => return Rule::Text,
        NS_SASL2 if matches!(name, "initial-response" | "challenge" | "response" | "additional-data") => {
            return Rule::Text;
        }
        NS_SCRAM_UPGRADE if name == "hash" => return Rule::Text,
        NS_FAST if name == "token" && el.attr("token").is_some() => return Rule::Attrs(&["token"]),
        NS_SM if name == "enabled" && el.attr("id").is_some() => return Rule::Attrs(&["id"]),
        NS_SM if matches!(name, "resume" | "resumed") && el.attr("previd").is_some() => {
            return Rule::Attrs(&["previd"]);
        }
        NS_DATA if name == "field" => {
            // Named for a secret anywhere in the var (a room's
            // muc#roomconfig_roomsecret declared text-single, an
            // old_password with no type), but not a boolean so named
            // (muc#roomconfig_passwordprotectedroom), which holds none.
            let private = el.attr("type") == Some("text-private")
                || (el.attr("type") != Some("boolean")
                    && el.attr("var").is_some_and(|v| {
                        let v = v.to_ascii_lowercase();
                        ["password", "passphrase", "secret"].iter().any(|w| v.contains(w))
                            || matches!(v.as_str(), "pin" | "token")
                    }));
            if private && el.children().any(|c| c.name() == "value" && !c.text().is_empty()) {
                return Rule::Values;
            }
            return Rule::Keep;
        }
        NS_UPLOAD if name == "header" => {
            let h = el.attr("name").unwrap_or_default().to_ascii_lowercase();
            if matches!(h.as_str(), "authorization" | "cookie") {
                return Rule::Text;
            }
            return Rule::Keep;
        }
        _ => {}
    }
    if matches!(name, "password" | "secret" | "handshake") {
        return Rule::Text;
    }
    Rule::Keep
}

/// Take the secrets out of `el` and everything in it; whether anything was.
pub fn redact(el: &mut Element) -> bool {
    let mut changed = match rule(el) {
        Rule::Keep => false,
        Rule::Text => {
            if el.text().is_empty() {
                false
            } else {
                // The text goes; child elements (none in any of these) stay.
                let kids: Vec<Node> = el.take_nodes().into_iter().filter(|n| n.as_element().is_some()).collect();
                for k in kids {
                    el.append_node(k);
                }
                el.append_text_node(REDACTED);
                true
            }
        }
        Rule::Attrs(names) => {
            let mut any = false;
            for (( _ns, name), value) in el.attrs_mut().iter_mut() {
                if names.contains(&name.as_str()) {
                    *value = REDACTED.to_owned();
                    any = true;
                }
            }
            any
        }
        Rule::Values => {
            for v in el.children_mut().filter(|c| c.name() == "value") {
                if !v.text().is_empty() {
                    v.take_nodes();
                    v.append_text_node(REDACTED);
                }
            }
            true
        }
    };
    for child in el.children_mut() {
        changed |= redact(child);
    }
    changed
}

/// The bytes of text a [`Ring`] holds at most unless told otherwise: 2 MiB.
pub const BACKLOG_BYTES: usize = 2 * 1024 * 1024;

/// One element the ring kept: a [`Line`] with its direction and when it was
/// written or read.
#[derive(Clone, PartialEq, Eq)]
pub struct Kept {
    /// `in` from the server, `out` to it.
    pub dir: &'static str,
    /// The element as text, as [`Line::xml`].
    pub xml: String,
    /// The whole element's size, as [`Line::bytes`].
    pub bytes: usize,
    /// When it was written or read, milliseconds since the Unix epoch.
    pub ts: u64,
}

impl core::fmt::Debug for Kept {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        // The text stays out of every Debug, as the console event's does.
        f.debug_struct("Kept").field("dir", &self.dir).field("bytes", &self.bytes).field("ts", &self.ts).finish()
    }
}

/// The console's backlog: the last `count` elements rendered, oldest
/// first, holding at most `bytes` bytes of text between them. A push past
/// either bound drops the oldest; an element whose text alone is over the
/// byte bound is not kept at all, and drops nothing.
#[derive(Debug, Default)]
pub struct Ring {
    lines: std::collections::VecDeque<Kept>,
    held: usize,
    count: usize,
    bytes: usize,
}

impl Ring {
    /// Whether the ring keeps anything (a size above 0).
    pub fn on(&self) -> bool {
        self.count > 0 && self.bytes > 0
    }

    /// The bounds, (count, bytes).
    pub fn size(&self) -> (usize, usize) {
        (self.count, self.bytes)
    }

    /// New bounds; what is held past them goes now, oldest first, and a
    /// size of 0 empties the ring.
    pub fn resize(&mut self, count: usize, bytes: usize) {
        self.count = count;
        self.bytes = bytes;
        self.trim();
    }

    /// Keep one element.
    pub fn push(&mut self, kept: Kept) {
        if !self.on() || kept.xml.len() > self.bytes {
            return;
        }
        self.held += kept.xml.len();
        self.lines.push_back(kept);
        self.trim();
    }

    /// What is held, oldest first; the ring keeps it.
    pub fn snapshot(&self) -> Vec<Kept> {
        self.lines.iter().cloned().collect()
    }

    /// How many elements and bytes of text are held.
    pub fn held(&self) -> (usize, usize) {
        (self.lines.len(), self.held)
    }

    fn trim(&mut self) {
        while self.lines.len() > self.count || self.held > self.bytes {
            match self.lines.pop_front() {
                Some(k) => self.held -= k.xml.len(),
                None => break,
            }
        }
    }
}


#[cfg(test)]
mod tests {
    use super::*;

    fn out(xml: &str) -> String {
        outbound(xml.as_bytes()).xml
    }

    #[test]
    fn sasl_auth_and_response_are_redacted_and_the_mechanism_kept() {
        let x = out("<auth xmlns='urn:ietf:params:xml:ns:xmpp-sasl' mechanism='SCRAM-SHA-256'>biwsbj1tZSxyPXh5eg==</auth>");
        assert!(x.contains("SCRAM-SHA-256"), "{x}");
        assert!(x.contains(REDACTED), "{x}");
        assert!(!x.contains("biwsbj1tZSxyPXh5eg"), "{x}");
        let x = out("<response xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>Yz1iaXdzLHI9</response>");
        assert!(!x.contains("Yz1iaXdz"), "{x}");
    }

    #[test]
    fn sasl_success_and_challenge_read_in_are_redacted() {
        let el: Element = "<challenge xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>cj1hYmMscz1zYWx0LGk9NDA5Ng==</challenge>"
            .parse()
            .unwrap();
        let l = inbound(&el);
        assert!(!l.xml.contains("cj1hYmM"), "{}", l.xml);
        assert_eq!(l.bytes, String::from(&el).len());
        let el: Element = "<success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>dj1zaWduYXR1cmU=</success>".parse().unwrap();
        assert!(inbound(&el).xml.contains(REDACTED));
    }

    #[test]
    fn sasl2_authenticate_keeps_the_user_agent_and_hides_the_response() {
        let x = out(
            "<authenticate xmlns='urn:xmpp:sasl:2' mechanism='SCRAM-SHA-256-PLUS'>\
             <initial-response>cD10bHMtZXhwb3J0ZXIsLG49bWU=</initial-response>\
             <user-agent id='u1'><software>libtacky</software></user-agent>\
             <fast xmlns='urn:xmpp:fast:0' count='3'/></authenticate>",
        );
        assert!(!x.contains("cD10bHMt"), "{x}");
        assert!(x.contains("libtacky") && x.contains("count"), "{x}");
    }

    #[test]
    fn sasl2_success_hides_additional_data_the_fast_token_and_the_resume_id() {
        let el: Element = "<success xmlns='urn:xmpp:sasl:2'>\
            <additional-data>dj1zZXJ2ZXI=</additional-data>\
            <authorization-identifier>me@example.test/desk</authorization-identifier>\
            <token xmlns='urn:xmpp:fast:0' token='s3cr3t-t0ken' expiry='2026-12-01T00:00:00Z'/>\
            <bound xmlns='urn:xmpp:bind:0'><enabled xmlns='urn:xmpp:sm:3' id='resume-id-123' resume='true'/></bound>\
            </success>"
            .parse()
            .unwrap();
        let x = inbound(&el).xml;
        for secret in ["dj1zZXJ2ZXI", "s3cr3t-t0ken", "resume-id-123"] {
            assert!(!x.contains(secret), "{secret} in {x}");
        }
        assert!(x.contains("me@example.test/desk") && x.contains("2026-12-01"), "{x}");
    }

    #[test]
    fn a_resume_request_hides_previd() {
        let x = out("<resume xmlns='urn:xmpp:sm:3' h='4' previd='old-session-id'/>");
        assert!(!x.contains("old-session-id") && x.contains("h='4'"), "{x}");
    }

    #[test]
    fn a_password_change_hides_the_password_and_keeps_the_username() {
        let x = out(
            "<iq xmlns='jabber:client' type='set' id='p1' to='example.test'>\
             <query xmlns='jabber:iq:register'><username>me</username><password>hunter2</password></query></iq>",
        );
        assert!(!x.contains("hunter2") && x.contains(">me<"), "{x}");
    }

    #[test]
    fn a_private_form_field_hides_its_values() {
        let x = out(
            "<iq xmlns='jabber:client' type='set' id='r1'><query xmlns='jabber:iq:register'>\
             <x xmlns='jabber:x:data' type='submit'>\
             <field var='username'><value>me</value></field>\
             <field var='old_password' type='text-private'><value>old-pw</value></field>\
             <field var='password'><value>new-pw</value></field></x></query></iq>",
        );
        assert!(!x.contains("old-pw") && !x.contains("new-pw") && x.contains(">me<"), "{x}");
    }

    #[test]
    fn a_form_field_named_for_a_secret_hides_its_values_whatever_its_type() {
        let x = out(
            "<iq xmlns='jabber:client' type='set' id='c1' to='room@muc.example.test'>\
             <query xmlns='http://jabber.org/protocol/muc#owner'><x xmlns='jabber:x:data' type='submit'>\
             <field var='muc#roomconfig_roomsecret' type='text-single'><value>room-pw</value></field>\
             <field var='Old_Password'><value>old-pw</value></field>\
             <field var='muc#roomconfig_passwordprotectedroom' type='boolean'><value>1</value></field>\
             <field var='muc#roomconfig_roomname'><value>Balcony</value></field></x></query></iq>",
        );
        assert!(!x.contains("room-pw") && !x.contains("old-pw"), "{x}");
        assert!(x.contains("<value>1</value>") && x.contains("Balcony"), "{x}");
    }

    #[test]
    fn an_upload_slot_hides_its_authorization_header() {
        let el: Element = "<iq xmlns='jabber:client' type='result' id='s1'><slot xmlns='urn:xmpp:http:upload:0'>\
            <put url='https://up.example.test/a'><header name='Authorization'>Basic Zm9vOmJhcg==</header>\
            <header name='Expires'>Tue</header></put><get url='https://up.example.test/a'/></slot></iq>"
            .parse()
            .unwrap();
        let x = inbound(&el).xml;
        assert!(!x.contains("Zm9vOmJhcg") && x.contains("Tue"), "{x}");
    }

    #[test]
    fn a_plain_message_is_shown_as_it_is() {
        let m = "<message xmlns=\"jabber:client\" to=\"you@example.test\" id=\"m1\"><body>a password is fine in a body? no: hello</body></message>";
        // `password` is a mark, so it is parsed; nothing is a secret, so the
        // frame is shown byte for byte.
        let l = outbound(m.as_bytes());
        assert_eq!(l.xml, m);
        assert_eq!(l.bytes, m.len());
    }

    #[test]
    fn the_stream_header_and_footer_are_shown_as_they_are() {
        let h = "<?xml version='1.0'?><stream:stream to='example.test' version='1.0' xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'>";
        assert_eq!(out(h), h);
        assert_eq!(out("</stream:stream>"), "</stream:stream>");
    }

    #[test]
    fn a_component_handshake_is_redacted() {
        let x = out("<handshake>0123456789abcdef</handshake>");
        assert!(!x.contains("0123456789abcdef"), "{x}");
    }

    #[test]
    fn a_huge_element_is_cut_with_a_marker_and_counted_whole() {
        let body = "é".repeat(MAX_XML);
        let m = format!("<message xmlns='jabber:client'><body>{body}</body></message>");
        let l = outbound(m.as_bytes());
        assert_eq!(l.bytes, m.len());
        assert!(l.xml.len() < MAX_XML + 100, "{}", l.xml.len());
        assert!(l.xml.ends_with(&format!("of {} bytes shown]", m.len())), "{}", &l.xml[l.xml.len() - 60..]);
        let el: Element = m.parse().unwrap();
        let l = inbound(&el);
        assert!(l.bytes > MAX_XML && l.xml.contains("[truncated: "));
    }
    #[test]
    fn the_server_closing_the_stream_reads_as_its_framing_writes_it() {
        let l = inbound_close(false);
        assert_eq!(l.xml, "</stream:stream>");
        assert_eq!(l.bytes, l.xml.len());
        let l = inbound_close(true);
        assert_eq!(l.xml, format!("<close xmlns='{NS_FRAMING}'/>"));
        assert_eq!(l.bytes, l.xml.len());
    }

    #[test]
    fn a_redacted_password_keeps_any_child_element_beside_the_marker() {
        let x = out(
            "<iq xmlns='jabber:client' type='set' id='p2'><query xmlns='jabber:iq:register'>\
             <password>hunter2<hint xmlns='urn:example:hint'/></password></query></iq>",
        );
        assert!(!x.contains("hunter2"), "{x}");
        assert!(x.contains(REDACTED) && x.contains("<hint xmlns='urn:example:hint'/>"), "{x}");
    }

    fn kept(xml: &str) -> Kept {
        Kept { dir: "in", xml: xml.to_owned(), bytes: xml.len(), ts: 1 }
    }

    #[test]
    fn the_ring_bounds_by_count_and_bytes_and_skips_what_cannot_fit() {
        let mut r = Ring::default();
        r.push(kept("<a/>"));
        assert_eq!(r.held(), (0, 0), "size 0 keeps nothing");
        r.resize(2, 10);
        r.push(kept("<a/>"));
        r.push(kept("<bb/>"));
        assert_eq!(r.held(), (2, 9));
        r.push(kept("<c/>"));
        assert_eq!(r.snapshot().iter().map(|k| k.xml.as_str()).collect::<Vec<_>>(), ["<bb/>", "<c/>"]);
        r.push(kept("<too-long-for-it/>"));
        assert_eq!(r.held(), (2, 9), "a line over the byte bound is not kept, and drops nothing");
        r.push(kept("<d/>"));
        r.resize(0, 10);
        assert!(r.snapshot().is_empty() && !r.on());
        assert!(!format!("{:?}", kept("<secret/>")).contains("secret"), "no text in Debug");
    }
}
