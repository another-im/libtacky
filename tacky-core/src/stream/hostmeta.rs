//! XEP-0156 host-meta: where a domain says its WebSocket endpoint is.
//!
//! `https://<domain>/.well-known/host-meta` is an XRD document (RFC 6415)
//! whose `<Link rel='urn:xmpp:alt-connections:websocket' href='wss://...'/>`
//! names the RFC 7395 endpoint. This module reads the document and the
//! HTTP/1.1 response it comes in; fetching it is the connection's business,
//! over whatever network it has -- rustls from the I/O thread
//! (`transport::discover_websocket`), the page's XMLHttpRequest in the
//! browser. No I/O here.
//!
//! XEP-0156 §3 publishes the same links as JSON (a JRD, RFC 6415 §A) at
//! `/.well-known/host-meta.json`, which a domain serving web clients often
//! has and which the shells ask for when the XML one names nothing (since
//! 1.2.0): [`websocket_from_jrd`], [`websocket_from_document`].
//!
//! Only `wss://` is taken: the document is fetched over HTTPS so that the
//! answer is the domain's own, and a `ws://` endpoint would hand the whole
//! stream, the password included, to whoever is on the path.

use minidom::Element;

/// The path of the XML host-meta document (RFC 6415 §2).
pub const PATH: &str = "/.well-known/host-meta";

/// The path of the JSON host-meta document (XEP-0156 §3, RFC 6415 §A),
/// asked when the XML one names no endpoint (since 1.2.0).
pub const JSON_PATH: &str = "/.well-known/host-meta.json";

/// The `rel` of the WebSocket link (XEP-0156 §3).
pub const REL_WEBSOCKET: &str = "urn:xmpp:alt-connections:websocket";

/// The XRD namespace.
pub const NS_XRD: &str = "http://docs.oasis-open.org/ns/xri/xrd-1.0";

/// The most of a host-meta document read: a few hundred bytes in practice.
pub const MAX_BYTES: usize = 64 * 1024;

/// The first `wss://` WebSocket endpoint an XRD document names, in the
/// document's order; `None` when it names none, or is not an XRD.
pub fn websocket_from_xrd(xml: &str) -> Option<String> {
    let root = super::xml::parse_element(xml).ok()?;
    if !root.is("XRD", NS_XRD) {
        return None;
    }
    root.children()
        .filter(|l: &&Element| l.is("Link", NS_XRD) && l.attr("rel") == Some(REL_WEBSOCKET))
        .filter_map(|l| l.attr("href"))
        .map(str::trim)
        .find(|h| is_wss(h))
        .map(str::to_owned)
}

/// The first `wss://` WebSocket endpoint a JRD document (the JSON
/// host-meta) names in its `links`, in the document's order; `None` when it
/// names none, or is no JSON object.
pub fn websocket_from_jrd(json: &str) -> Option<String> {
    let v: serde_json::Value = serde_json::from_str(json).ok()?;
    v.get("links")?
        .as_array()?
        .iter()
        .filter(|l| l.get("rel").and_then(serde_json::Value::as_str) == Some(REL_WEBSOCKET))
        .filter_map(|l| l.get("href").and_then(serde_json::Value::as_str))
        .map(str::trim)
        .find(|h| is_wss(h))
        .map(str::to_owned)
}

/// The endpoint a host-meta document names, read as JSON when it opens with
/// `{` and as an XRD otherwise.
pub fn websocket_from_document(body: &str) -> Option<String> {
    if body.trim_start().starts_with('{') { websocket_from_jrd(body) } else { websocket_from_xrd(body) }
}

/// Whether `url` is a `wss://` URL with a host and nothing a request line
/// could be broken by.
fn is_wss(url: &str) -> bool {
    let Some(rest) = url.get(..6).filter(|s| s.eq_ignore_ascii_case("wss://")).and(url.get(6..)) else {
        return false;
    };
    !rest.is_empty()
        && !rest.starts_with('/')
        && !url.chars().any(|c| c.is_whitespace() || c.is_control())
}

/// How long the browser shell waits for the host-meta document before it
/// dials the conventional URL instead: an XMLHttpRequest has no deadline of
/// its own, and a dial waits on the answer.
pub const FETCH_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(5);

/// What a shell learned of a domain's WebSocket endpoint, and which URL its
/// next dial opens: the one host-meta named, and the conventional one
/// whenever the last socket to the named one failed before it opened (a
/// stale document), then the named one again if the conventional one fails
/// as well -- so neither is given up on for good.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WebSocketChoice {
    named: Option<String>,
    conventional: String,
    avoid_named: bool,
}

impl WebSocketChoice {
    /// What host-meta named (`None`: nothing, or no document in time), and
    /// the conventional URL on the domain.
    pub fn new(named: Option<String>, conventional: String) -> Self {
        Self { named, conventional, avoid_named: false }
    }

    /// The URL host-meta named, if it named one.
    pub fn named(&self) -> Option<&str> {
        self.named.as_deref()
    }

    /// The URL the next dial opens.
    pub fn url(&self) -> &str {
        match &self.named {
            Some(n) if !self.avoid_named => n,
            _ => &self.conventional,
        }
    }

    /// A socket to `url` closed before it ever opened: the next dial tries
    /// the other URL, when there is one.
    pub fn failed(&mut self, url: &str) {
        if self.named.as_deref() == Some(url) && url != self.conventional {
            self.avoid_named = true;
        } else if url == self.conventional {
            self.avoid_named = false;
        }
    }
}

/// The request a shell writes for the document on `domain`.
pub fn request(domain: &str) -> String {
    request_for(domain, PATH)
}

/// The request for the document at `path` ([`PATH`] or [`JSON_PATH`]).
pub fn request_for(domain: &str, path: &str) -> String {
    let accept = if path == JSON_PATH { "application/json" } else { "application/xrd+xml" };
    format!(
        "GET {path} HTTP/1.1\r\nHost: {domain}\r\nAccept: {accept}\r\n\
         User-Agent: tacky\r\nConnection: close\r\n\r\n"
    )
}

/// An HTTP/1.1 response's status line, how its body is delimited, and the
/// bytes after its headers.
struct Framing<'a> {
    status: &'a str,
    chunked: bool,
    length: Option<usize>,
    body: &'a [u8],
}

/// The framing of `raw`, once its headers are all in; `Ok(None)` while
/// they are not.
fn framing(raw: &[u8]) -> Result<Option<Framing<'_>>, String> {
    let Some(end) = raw.windows(4).position(|w| w == b"\r\n\r\n") else {
        return Ok(None);
    };
    let head = std::str::from_utf8(raw.get(..end).unwrap_or_default()).map_err(|_| "headers that are not text")?;
    let body = raw.get(end + 4..).unwrap_or_default();
    let mut lines = head.split("\r\n");
    let status = lines.next().unwrap_or_default();
    let mut chunked = false;
    let mut length: Option<usize> = None;
    for line in lines {
        let Some((name, value)) = line.split_once(':') else { continue };
        let value = value.trim();
        if name.eq_ignore_ascii_case("transfer-encoding") {
            chunked = value.to_ascii_lowercase().split(',').any(|v| v.trim() == "chunked");
        } else if name.eq_ignore_ascii_case("content-length") {
            length = Some(value.parse().map_err(|_| format!("a Content-Length of {value:?}"))?);
        }
    }
    Ok(Some(Framing { status, chunked, length, body }))
}

/// Whether `raw` holds a whole response by its own framing: the headers
/// and, after them, `Content-Length` bytes or the terminal chunk. A reader
/// stops here rather than at the server's close: a keep-alive front end
/// that ignores `Connection: close` holds the socket open after a complete
/// answer, and reading on to EOF turned a working host-meta into a read
/// timeout. A response with neither (delimited by the close) is never
/// complete by this measure, and one whose headers cannot be read is not
/// either -- `response_body` says why.
pub fn response_complete(raw: &[u8]) -> bool {
    let Ok(Some(f)) = framing(raw) else { return false };
    if f.chunked {
        dechunk(f.body).is_ok()
    } else {
        f.length.is_some_and(|n| f.body.len() >= n)
    }
}

/// The body of a complete HTTP/1.1 response (read until the server closed
/// the connection, or [`response_complete`]), when its status is 200:
/// `Content-Length`, chunked and close-delimited bodies alike, capped at
/// [`MAX_BYTES`]. `Err` says why there is no document -- a redirect or an
/// error status included, which are not followed: the endpoint has to come
/// from the domain asked.
pub fn response_body(raw: &[u8]) -> Result<String, String> {
    let Framing { status, chunked, length, body } = framing(raw)?.ok_or("the response has no end of headers")?;
    let code = status.split(' ').nth(1).unwrap_or_default();
    if !status.starts_with("HTTP/1.") || code != "200" {
        return Err(format!("the server answered {status:?}"));
    }
    let body = if chunked {
        dechunk(body)?
    } else if let Some(n) = length {
        if n > MAX_BYTES {
            return Err(format!("a document of {n} bytes"));
        }
        body.get(..n).ok_or("the response ended before its Content-Length")?.to_vec()
    } else {
        body.to_vec()
    };
    if body.len() > MAX_BYTES {
        return Err(format!("a document of more than {MAX_BYTES} bytes"));
    }
    String::from_utf8(body).map_err(|_| "a document that is not UTF-8".to_owned())
}

/// A chunked body (RFC 9112 §7.1), its extensions and trailers ignored.
fn dechunk(mut b: &[u8]) -> Result<Vec<u8>, String> {
    let mut out = Vec::new();
    loop {
        let eol = b.windows(2).position(|w| w == b"\r\n").ok_or("a chunk without its size line")?;
        let line = std::str::from_utf8(b.get(..eol).unwrap_or_default()).map_err(|_| "a chunk size that is not text")?;
        let size = line.split(';').next().unwrap_or_default().trim();
        let n = usize::from_str_radix(size, 16).map_err(|_| format!("a chunk size of {size:?}"))?;
        b = b.get(eol + 2..).unwrap_or_default();
        if n == 0 {
            return Ok(out);
        }
        if out.len().saturating_add(n) > MAX_BYTES {
            return Err(format!("a document of more than {MAX_BYTES} bytes"));
        }
        out.extend_from_slice(b.get(..n).ok_or("the response ended inside a chunk")?);
        b = b.get(n..).and_then(|r| r.strip_prefix(b"\r\n")).ok_or("a chunk not followed by its line end")?;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const XRD: &str = "<?xml version='1.0' encoding='utf-8'?>\
        <XRD xmlns='http://docs.oasis-open.org/ns/xri/xrd-1.0'>\
        <Link rel='urn:xmpp:alt-connections:xbosh' href='https://example.test/http-bind'/>\
        <Link rel='urn:xmpp:alt-connections:websocket' href='ws://example.test/insecure'/>\
        <Link rel='urn:xmpp:alt-connections:websocket' href='wss://ws.example.test:5281/xmpp-websocket'/>\
        </XRD>";

    /// XEP-0156 §3's JSON example's shape: the first wss:// link of the
    /// WebSocket rel, a ws:// one and a BOSH one passed over.
    #[test]
    fn the_json_host_meta_names_its_first_wss_link() {
        let jrd = r#"{"links": [
            {"rel": "urn:xmpp:alt-connections:xbosh", "href": "https://example.test/http-bind"},
            {"rel": "urn:xmpp:alt-connections:websocket", "href": "ws://example.test/insecure"},
            {"rel": "urn:xmpp:alt-connections:websocket", "href": "wss://ws.example.test:5281/xmpp-websocket"}
        ]}"#;
        assert_eq!(websocket_from_jrd(jrd).as_deref(), Some("wss://ws.example.test:5281/xmpp-websocket"));
        assert_eq!(websocket_from_document(&format!("\n  {jrd}")).as_deref(), Some("wss://ws.example.test:5281/xmpp-websocket"));
        assert_eq!(websocket_from_document(XRD).as_deref(), Some("wss://ws.example.test:5281/xmpp-websocket"));
        for doc in ["{}", "[]", "{\"links\": 3}", "{\"links\": [{\"rel\": 1}]}", "not json", "{\"links\": [{\"rel\": \"urn:xmpp:alt-connections:websocket\", \"href\": \"wss:///x\"}]}"] {
            assert_eq!(websocket_from_jrd(doc), None, "{doc}");
        }
        assert!(request_for("example.test", JSON_PATH).starts_with("GET /.well-known/host-meta.json HTTP/1.1\r\nHost: example.test\r\nAccept: application/json\r\n"));
        assert_eq!(request("example.test"), request_for("example.test", PATH));
    }

    #[test]
    fn the_first_wss_websocket_link_is_the_endpoint() {
        assert_eq!(websocket_from_xrd(XRD).as_deref(), Some("wss://ws.example.test:5281/xmpp-websocket"));
    }

    #[test]
    fn a_document_without_a_wss_link_or_that_is_not_an_xrd_names_nothing() {
        for doc in [
            "<XRD xmlns='http://docs.oasis-open.org/ns/xri/xrd-1.0'/>",
            "<XRD xmlns='http://docs.oasis-open.org/ns/xri/xrd-1.0'><Link rel='urn:xmpp:alt-connections:websocket' href='ws://x/y'/></XRD>",
            "<XRD xmlns='http://docs.oasis-open.org/ns/xri/xrd-1.0'><Link rel='urn:xmpp:alt-connections:websocket' href='wss:///nohost'/></XRD>",
            "<XRD xmlns='http://docs.oasis-open.org/ns/xri/xrd-1.0'><Link rel='urn:xmpp:alt-connections:websocket' href='wss://a b/c'/></XRD>",
            "<XRD xmlns='urn:other'><Link rel='urn:xmpp:alt-connections:websocket' href='wss://x/y'/></XRD>",
            "<html><body>not found</body></html>",
            "not xml",
        ] {
            assert_eq!(websocket_from_xrd(doc), None, "{doc}");
        }
    }

    #[test]
    fn a_response_body_is_read_however_it_is_framed() {
        let doc = "<XRD/>";
        let sized = format!("HTTP/1.1 200 OK\r\nContent-Type: application/xrd+xml\r\nContent-Length: 6\r\n\r\n{doc}junk");
        assert_eq!(response_body(sized.as_bytes()).unwrap(), doc);
        let chunked = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3;ext=1\r\n<XR\r\n3\r\nD/>\r\n0\r\nX-Trailer: y\r\n\r\n";
        assert_eq!(response_body(chunked.as_bytes()).unwrap(), doc);
        let closed = format!("HTTP/1.0 200 OK\r\n\r\n{doc}");
        assert_eq!(response_body(closed.as_bytes()).unwrap(), doc);
    }

    /// A server that never closes: the response is whole once its own
    /// framing says so, and a reader need not wait for EOF.
    #[test]
    fn a_response_is_complete_by_its_content_length_or_terminal_chunk_before_the_server_closes() {
        let doc = "<XRD/>";
        let sized = format!("HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\n{doc}");
        assert!(response_complete(sized.as_bytes()));
        assert!(!response_complete(&sized.as_bytes()[..sized.len() - 1]), "one byte short");
        assert!(!response_complete(b"HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r"), "headers not in");
        assert!(response_complete(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n"), "any status");
        let chunked = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\n<XR\r\n3\r\nD/>\r\n0\r\n\r\n";
        assert!(response_complete(chunked.as_bytes()));
        assert!(!response_complete(chunked.trim_end_matches("0\r\n\r\n").as_bytes()), "no terminal chunk yet");
        assert!(!response_complete(format!("HTTP/1.0 200 OK\r\n\r\n{doc}").as_bytes()), "only the close ends it");
        assert_eq!(response_body(sized.as_bytes()).unwrap(), doc, "and what is complete is read as before");
    }

    #[test]
    fn a_redirect_an_error_or_a_broken_response_is_no_document() {
        for (raw, why) in [
            ("HTTP/1.1 301 Moved\r\nLocation: https://evil.example/\r\n\r\n", "301"),
            ("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n", "404"),
            ("HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nshort", "Content-Length"),
            ("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n", "chunk size"),
            ("HTTP/1.1 200 OK\r\nContent-Length: 99999999\r\n\r\n", "bytes"),
            ("HTTP/1.1 200 OK", "end of headers"),
        ] {
            let e = response_body(raw.as_bytes()).unwrap_err();
            assert!(e.contains(why), "{raw:?}: {e}");
        }
    }

    #[test]
    fn a_named_endpoint_that_fails_before_opening_gives_way_to_the_convention_and_back() {
        let conv = "wss://example.test/xmpp-websocket".to_owned();
        let named = "wss://ws.example.test/stale".to_owned();
        let mut c = WebSocketChoice::new(Some(named.clone()), conv.clone());
        assert_eq!(c.url(), named);
        c.failed(&named);
        assert_eq!(c.url(), conv, "a stale document does not keep every dial off the conventional URL");
        c.failed(&conv);
        assert_eq!(c.url(), named, "and the named one is tried again");
        // Nothing named: the convention, failures or not.
        let mut none = WebSocketChoice::new(None, conv.clone());
        none.failed(&conv);
        assert_eq!(none.url(), conv);
    }

    #[test]
    fn the_request_asks_for_the_document_on_the_domain() {
        let r = request("example.test");
        assert!(r.starts_with("GET /.well-known/host-meta HTTP/1.1\r\nHost: example.test\r\n"), "{r}");
        assert!(r.ends_with("\r\n\r\n"));
    }
    /// A body over the cap is refused however it is delimited: by the
    /// server's close, or chunk by chunk before the chunks add up past it.
    #[test]
    fn a_document_over_the_cap_is_refused_whether_close_delimited_or_chunked() {
        let big = "x".repeat(MAX_BYTES + 1);
        let closed = format!("HTTP/1.0 200 OK\r\n\r\n{big}");
        let e = response_body(closed.as_bytes()).unwrap_err();
        assert_eq!(e, format!("a document of more than {MAX_BYTES} bytes"));
        let half = MAX_BYTES / 2 + 1;
        let chunk = "y".repeat(half);
        let chunked =
            format!("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n{half:x}\r\n{chunk}\r\n{half:x}\r\n{chunk}\r\n0\r\n\r\n");
        let e = response_body(chunked.as_bytes()).unwrap_err();
        assert_eq!(e, format!("a document of more than {MAX_BYTES} bytes"));
        assert!(!response_complete(chunked.as_bytes()), "an oversized chunked body is never whole");
    }

    #[test]
    fn the_choice_remembers_what_host_meta_named() {
        let conv = "wss://example.test/xmpp-websocket".to_owned();
        let named = WebSocketChoice::new(Some("wss://ws.example.test/x".into()), conv.clone());
        assert_eq!(named.named(), Some("wss://ws.example.test/x"));
        assert_eq!(WebSocketChoice::new(None, conv).named(), None);
    }
}
