//! Incremental XML for an XMPP stream.
//!
//! An XMPP stream over TCP is one XML document whose root element never closes,
//! chunked at arbitrary byte boundaries. Most parsers cannot express that; rxml
//! can, and `minidom::TreeBuilder` turns its events into elements. Completed
//! stanzas are pulled off with `unshift_child`, so memory does not grow with
//! the stream's length.
//!
//! Over WebSocket (RFC 7395) there is no `<stream:stream>`: each frame is one
//! complete element and the header is `<open/>`. [`Framing`] selects which.

use std::collections::{HashMap, HashSet};

use minidom::Element;
use minidom::tree_builder::TreeBuilder;
use rxml::{Parse, RawEvent, RawParser, RawQName};

use super::error::Error;

/// The stream namespace for TCP framing (RFC 6120).
pub const NS_STREAM: &str = "http://etherx.jabber.org/streams";
/// The framing namespace for WebSocket (RFC 7395).
pub const NS_FRAMING: &str = "urn:ietf:params:xml:ns:xmpp-framing";
/// The client stanza namespace.
pub const NS_CLIENT: &str = "jabber:client";
/// The XEP-0114 component stanza namespace.
pub const NS_COMPONENT: &str = "jabber:component:accept";
/// The namespace the `xml` prefix is bound to.
const NS_XML: &str = "http://www.w3.org/XML/1998/namespace";

/// Which wire framing is in use.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Framing {
    /// RFC 6120: one unterminated `<stream:stream>` root.
    Open,
    /// RFC 7395: one complete element per frame, `<open/>` in place of a header.
    Framed,
}

/// Something that arrived on the stream.
#[derive(Debug, Clone)]
pub enum Incoming {
    /// The stream header, with its attributes.
    Header(Element),
    /// A complete top-level element.
    Stanza(Element),
    /// The peer closed the stream.
    Closed,
    /// The peer closed an RFC 7395 stream with `<close see-other-uri/>`
    /// (§3.6.1): the stream is over, and this is where to go instead.
    Redirect(String),
}

/// Per-stanza resource caps, tripping one tears the stream down (RFC 6120
/// §13.12 policy-violation territory -- nothing here is a valid document, it
/// is a peer trying to make this side hold unbounded memory for it). Values
/// are exactly the defaults of the previous reader, Tcl's `xmpprw`: they
/// sit well above any real stanza, so nothing legitimate trips them.
///
/// The same three guard [`parse_element`], and through it the fragments of
/// `ffi::xml` (`tacky_xml_parse`), and the element view's conversions both
/// ways (`crate::view`).
///
/// Bytes one top-level entity may span on the wire. The writer holds
/// itself to the same bound ([`check_written`]): nothing this crate writes
/// is longer than what it reads.
pub const MAX_STANZA_BYTES: usize = 1_048_576;
/// The longest token (an element or attribute name, an attribute value, a
/// run of text) the parser buffers: [`MAX_STANZA_BYTES`], so that any
/// attribute a stanza inside the stanza bound can carry is read, and a
/// stanza with a longer one is refused by the stanza bound, never by the
/// token's. rxml's default is 8 KiB, which ended the stream on any stanza
/// with a longer attribute value (an `id`, a XEP-0231 `cid`, a payload's
/// base64 in an attribute), and since a stanza that was not acked comes
/// back (XEP-0198 resumption, offline storage, MAM and MUC history), one
/// such message from anyone was a reconnect loop.
///
/// The cost, from rxml 0.14's lexer: the scratchpad is reserved at this
/// size up front (`reserve_exact(max_token_length)` at the first token a
/// parser reads), and once more for each entity or character reference,
/// which swaps in a second buffer and frees it after. A reservation is
/// address space, not memory: the pages a token never reaches are never
/// touched, and the bytes that are touched are the token's own, which
/// the stanza bound already charges (the bytes rxml takes in while it
/// waits for more are counted as the stanza's). So the resident cost of a
/// parser is what it reads, as with 8 KiB, and what the larger bound
/// adds is one allocation of a mebibyte per parser and per reference,
/// which the allocator serves from mapped address space (glibc's mmap
/// threshold, dlmalloc in the browser) at a cost that does not depend on
/// the size. `Framed` makes a parser per frame (RFC 7395: each frame is a
/// document), so each WebSocket frame pays that one allocation; the
/// parser cannot be reused across documents (rxml has no reset), and a
/// smaller bound for frames would refuse over WebSocket what TCP reads.
/// Measured on 2026-10-07 (release, glibc): a small stanza as a frame of
/// its own parses in the same time at 8 KiB, 64 KiB and 1 MiB (under a
/// microsecond each, 100,000 of them), and so does text or an attribute
/// value full of entity references.
pub const MAX_TOKEN_BYTES: usize = MAX_STANZA_BYTES;
/// Nesting depth, the root counting as 1. An `Element` is dropped and
/// serialised recursively, so this is also what keeps a hostile document off
/// the stack: an overflow there is an abort, not a panic.
pub const MAX_DEPTH: usize = 100;
/// Elements one top-level entity may hold, nested or not.
pub const MAX_ELEMENTS: usize = 65_536;
/// Attributes one start tag may carry, namespace declarations included. No
/// XEP comes near it; without it the byte cap alone admits some 80,000
/// attributes in one tag, which minidom then stores and every consumer walks.
pub const MAX_ATTRIBUTES: usize = 256;

/// A parser with the token bound of [`MAX_TOKEN_BYTES`], for every
/// document this module reads: the stream's, each WebSocket frame, and
/// [`parse_element`]'s (`tacky_xml_parse`, the browser build's frames).
fn new_parser() -> RawParser {
    <RawParser as rxml::WithOptions>::with_options(rxml::Options {
        max_token_length: MAX_TOKEN_BYTES,
        ..rxml::Options::default()
    })
}

/// Whether `len` bytes of serialised XML are something the reader takes:
/// the writer's side of [`MAX_STANZA_BYTES`]. The stream's `send` (native
/// and browser) and `tacky_xml_write` refuse an element over it, so this
/// crate never writes a stanza it would refuse to read. The other bounds
/// are checked on the way in from the view (`crate::view`): the depth, the
/// element count, and the attributes of one start tag counting the
/// declarations the writer adds; a token cannot be longer than the
/// stanza it is in.
pub fn check_written(len: usize) -> Result<(), String> {
    if len > MAX_STANZA_BYTES {
        return Err(format!("the element is {len} bytes written, over the {MAX_STANZA_BYTES} a stanza may be"));
    }
    Ok(())
}

/// Whether `len` bytes of serialised XML may go out on a stream whose
/// server takes at most `limit` bytes of one element (XEP-0478's
/// `max-bytes`, as the host set it with `Stream::set_max_bytes`; `None`
/// when it set none): [`check_written`] first, then the server's limit, so
/// an element over it is refused here, with nothing written, rather than
/// sent and answered with the stream's end (`policy-violation`).
pub fn check_sent(len: usize, limit: Option<usize>) -> Result<(), String> {
    check_written(len)?;
    match limit {
        Some(max) if len > max => {
            Err(format!("the element is {len} bytes written, over the {max} this stream's server accepts in one element"))
        }
        _ => Ok(()),
    }
}

/// `el` serialised, every namespace declaration made by the writer.
///
/// Every path that writes an element goes through here: the stream's
/// `send` (native and browser), `tacky_xml_write` and [`Writer::stanza`].
/// An element the reader parsed keeps the prefixes its source declared,
/// and minidom hands them to rxml's writer as fixed declarations, which
/// panics on some valid XML (a child redeclaring a prefix an ancestor
/// declared: "prefix declaration conflicts with global prefix"; a prefix
/// bound to a reserved namespace). The declarations are dropped first, as
/// an element built from the view has none, and the writer declares what
/// the names need; and the write runs under `catch_unwind`, so whatever
/// else rxml refuses by panicking is an error here, never a panic out of
/// the crate.
pub fn write_element(el: &Element) -> Result<Vec<u8>, String> {
    let stripped;
    let el = if declares_prefixes(el, 1) {
        let mut copy = el.clone();
        drop_prefixes(&mut copy, 1);
        stripped = copy;
        &stripped
    } else {
        el
    };
    let mut out = Vec::new();
    let written = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| el.write_to(&mut out)));
    let refused = match written {
        Ok(Ok(())) => return Ok(out),
        Ok(Err(e)) => e.to_string(),
        Err(_) => format!("the writer refused <{}/> in {:?}", el.name(), el.ns()),
    };
    // What was written of an element that may carry a token.
    crate::view::wipe(&mut out);
    Err(refused)
}

/// Whether `el` or a descendant carries declarations of its source;
/// [`MAX_DEPTH`] levels at most, past which the writer refuses anyway.
fn declares_prefixes(el: &Element, depth: usize) -> bool {
    !el.prefixes.declared_prefixes().is_empty()
        || (depth <= MAX_DEPTH && el.children().any(|c| declares_prefixes(c, depth + 1)))
}

/// `el`'s declarations of its source dropped, to [`MAX_DEPTH`].
fn drop_prefixes(el: &mut Element, depth: usize) {
    el.prefixes = Default::default();
    if depth <= MAX_DEPTH {
        for child in el.children_mut() {
            drop_prefixes(child, depth + 1);
        }
    }
}

/// Parses a stream incrementally.
pub struct Reader {
    parser: RawParser,
    builder: TreeBuilder,
    pending: Vec<u8>,
    /// How much of `pending` the parser has consumed. Cut off at the next
    /// [`Reader::feed`] rather than after every event: draining the front
    /// per event moved the rest of the buffer each time, a token's worth of
    /// parse paying for up to a whole read's worth of copying.
    pos: usize,
    framing: Framing,
    /// Whether the header has been reported yet (`Open` framing only).
    header_seen: bool,
    closed: bool,
    /// Bytes consumed, and elements opened, since the top-level entity now
    /// in progress began -- reset at `content_depth()`, so a completed
    /// stanza's cost never carries into the next one. Unlike the previous
    /// reader's tag-name-plus-attributes approximation, this counts every
    /// byte the wire actually spent (tags, attributes, text, whitespace):
    /// broader than the original, never narrower.
    stanza_bytes: usize,
    stanza_elements: usize,
    /// The attribute names of the start tag being read, as written (prefix
    /// and local name). XML 1.0 §3.1 makes a name given twice in one tag not
    /// well-formed, and neither rxml's `RawParser` nor minidom's
    /// `TreeBuilder` checks: the builder keeps the last value, so
    /// `<message to='a' to='b'>` was delivered to `b` where a parser that
    /// keeps the first reads `a`. RFC 6120 §11.4 answers such input with a
    /// not-well-formed stream error, which is what an `Error::Xml` becomes.
    /// A set, not a list: a scan per attribute made one tag cost the square
    /// of its attribute count (80,000 of them in a 1 MiB stanza took seconds
    /// on the host's thread), and [`MAX_ATTRIBUTES`] bounds its size.
    head_attrs: HashSet<RawQName>,
    /// The start tag's prefixed attributes, `(prefix, local)`, and its
    /// prefix declarations, `(prefix, namespace)`: two prefixes bound to one
    /// namespace naming the same local attribute (Namespaces in XML §6.3)
    /// are one attribute given twice, which the literal check above cannot
    /// see and minidom, keying by the resolved name, would collapse. Checked
    /// when the head closes, against `bindings`.
    head_prefixed: Vec<(String, String)>,
    head_decls: Vec<(String, String)>,
    /// Each prefix's namespaces, innermost last, as the elements open in the
    /// builder declare them: one lookup resolves a prefix, where a walk of
    /// every open element's declarations per prefixed attribute let a
    /// crafted stanza (98 levels of 255 declarations, 255 prefixed
    /// attributes per tag) cost the host's thread 16 times its parse.
    bindings: HashMap<String, Vec<String>>,
    /// The prefixes each element open in the builder declared, one entry per
    /// element (most of them empty), in the builder's order: what its foot
    /// takes off `bindings`.
    scopes: Vec<Vec<String>>,
    /// Prefix lookups made by the resolved-attribute check (tests: its cost
    /// is one lookup per prefixed attribute, whatever is open around it).
    #[cfg(test)]
    lookups: usize,
    /// Bytes fed since the stream ended (see [`Reader::feed`]), and whether
    /// their excess has been reported.
    after_close: usize,
    overrun_said: bool,
}

impl core::fmt::Debug for Reader {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("Reader")
            .field("framing", &self.framing)
            .field("buffered", &(self.pending.len() - self.pos))
            .finish_non_exhaustive()
    }
}

impl Reader {
    /// A reader for the given framing.
    pub fn new(framing: Framing) -> Self {
        Self {
            parser: new_parser(),
            builder: TreeBuilder::new(),
            pending: Vec::new(),
            pos: 0,
            framing,
            header_seen: false,
            closed: false,
            stanza_bytes: 0,
            stanza_elements: 0,
            head_attrs: HashSet::new(),
            head_prefixed: Vec::new(),
            head_decls: Vec::new(),
            bindings: HashMap::new(),
            scopes: Vec::new(),
            #[cfg(test)]
            lookups: 0,
            after_close: 0,
            overrun_said: false,
        }
    }

    /// The depth at which the top-level entity these caps guard begins.
    ///
    /// `Open`: 1, the stream root's own depth -- it is never a stanza, so
    /// nothing is charged against it (the previous reader's guard was the
    /// same: its checks only ran once its node stack was non-empty). `Framed`:
    /// 0 -- `next_document` gives every frame a fresh builder, so the frame's
    /// own root *is* the stanza (see the module doc), and depth 0 is "no
    /// document yet".
    fn content_depth(&self) -> usize {
        match self.framing {
            Framing::Open => 1,
            Framing::Framed => 0,
        }
    }

    /// Discard all state, as after STARTTLS or SASL.
    ///
    /// A stream restart is a genuinely new document: the old parser state, the
    /// namespace bindings and the half-read root all go.
    pub fn reset(&mut self) {
        *self = Self::new(self.framing);
    }

    /// Restart at an element boundary, keeping the bytes not yet parsed:
    /// RFC 6120 §4.3.3's restart, where the server's new header may already
    /// sit behind the element that asked for it (`<success/>`). [`reset`]
    /// drops them, which is right after STARTTLS (nothing read in the clear
    /// may be read as the secured stream) and wrong here.
    ///
    /// [`reset`]: Reader::reset
    pub fn restart(&mut self) {
        self.pending.drain(..self.pos);
        let pending = core::mem::take(&mut self.pending);
        *self = Self::new(self.framing);
        self.pending = pending;
    }

    /// Start a new document but keep unread bytes.
    ///
    /// RFC 7395 delivers one *complete* element per frame, so each frame is its
    /// own document and the parser reaches end-of-document after every one.
    /// Without this it would refuse everything after the first frame.
    fn next_document(&mut self) {
        self.parser = new_parser();
        self.builder = TreeBuilder::new();
        self.head_attrs.clear();
        self.head_prefixed.clear();
        self.head_decls.clear();
        self.bindings.clear();
        self.scopes.clear();
    }

    /// The framing this reader parses.
    pub fn framing(&self) -> Framing {
        self.framing
    }

    /// Add bytes from the transport. Once the stream has ended (the
    /// server's `</stream:stream>`, or a WebSocket's `<close/>`) nothing
    /// fed is kept, only counted: a server that goes on sending after its
    /// footer grows nothing here, and past [`MAX_STANZA_BYTES`] of it
    /// [`Reader::next`] says so, once.
    pub fn feed(&mut self, bytes: &[u8]) {
        if self.closed {
            self.after_close = self.after_close.saturating_add(bytes.len());
            return;
        }
        if self.pos > 0 {
            self.pending.drain(..self.pos);
            self.pos = 0;
        }
        self.pending.extend_from_slice(bytes);
    }

    /// Whether the stream has ended: the server's footer was read.
    pub fn is_closed(&self) -> bool {
        self.closed
    }

    /// The stream is over: what is still unparsed goes, counted as fed
    /// after it.
    fn close(&mut self) {
        self.closed = true;
        self.after_close = self.after_close.saturating_add(self.pending.len() - self.pos);
        self.pending = Vec::new();
        self.pos = 0;
    }

    /// Take the next complete item, if one is available.
    pub fn next(&mut self) -> Result<Option<Incoming>, Error> {
        loop {
            if self.closed {
                if self.after_close > MAX_STANZA_BYTES && !self.overrun_said {
                    self.overrun_said = true;
                    return Err(Error::Xml(format!(
                        "more than {MAX_STANZA_BYTES} bytes after the end of the stream"
                    )));
                }
                return Ok(None);
            }

            // A stanza finished during an earlier call.
            //
            // `Open` framing only. Depth 1 means "a direct child of the root",
            // and the root there is `<stream:stream>`, so a completed child is
            // a stanza. In `Framed` the root *is* the stanza, so depth 1 is
            // inside it and this would hand back its first child -- the
            // `<mechanisms/>` out of a `<stream:features/>`, the `<body/>` out
            // of a `<message/>` -- and leave the frame itself empty. RFC 7395
            // frames are whole documents; they are taken below, at `root`.
            if self.framing == Framing::Open && self.builder.depth() == 1 {
                if let Some(el) = self.builder.unshift_child() {
                    return Ok(Some(Incoming::Stanza(el)));
                }
            }

            let mut slice: &[u8] = &self.pending[self.pos..];
            let before = slice.len();
            let result = self.parser.parse(&mut slice, false);
            // rxml advances the slice even when it wants more data, so the
            // consumed prefix must be passed on every path or those bytes are
            // fed twice.
            let consumed = before - slice.len();
            self.pos += consumed;

            let depth_before = self.builder.depth();

            let event = match result {
                Ok(Some(ev)) => ev,
                Ok(None) => {
                    self.close();
                    return Ok(Some(Incoming::Closed));
                }
                // rxml reports "not enough input yet" as a variant rather
                // than Ok(None), so it must be separated from a real failure.
                //
                // No event fired, so no element started or ended -- but a
                // single start tag (or attribute, or text run) too long to
                // finish tokenizing in one `feed` still spent real bytes, and
                // the old reader counted those too (`OnCdata` has no event
                // boundary either). Charge them against whatever entity is
                // already in progress and check the size cap before waiting
                // for more.
                Err(rxml::error::EndOrError::NeedMoreData) => {
                    self.stanza_bytes += consumed;
                    if self.stanza_bytes > MAX_STANZA_BYTES {
                        return Err(Error::Xml(format!(
                            "stanza exceeds the {MAX_STANZA_BYTES}-byte parser limit"
                        )));
                    }
                    return Ok(None);
                }
                // A token past MAX_TOKEN_BYTES has spent at least that many
                // bytes of the stanza it is in, start tag and all: it is the
                // stanza bound that refuses it, and says so, so that a long
                // attribute is never a different failure from a long
                // stanza.
                Err(rxml::error::EndOrError::Error(rxml::Error::RestrictedXml(_)))
                    if self.stanza_bytes.saturating_add(consumed) > MAX_STANZA_BYTES =>
                {
                    return Err(Error::Xml(format!(
                        "stanza exceeds the {MAX_STANZA_BYTES}-byte parser limit"
                    )));
                }
                Err(rxml::error::EndOrError::Error(e)) => return Err(Error::Xml(e.to_string())),
            };

            // A new top-level entity begins with its start tag's name: its
            // cost is counted from here, so the bytes its attributes spend
            // before the head closes are the stanza's too (they were
            // zeroed when the depth changed, which let one stanza spend a
            // mebibyte in its start tag and another in its content).
            let starts_entity = matches!(event, RawEvent::ElementHeadOpen(..)) && depth_before == self.content_depth();
            match &event {
                RawEvent::ElementHeadOpen(..) => {
                    self.head_attrs.clear();
                    self.head_prefixed.clear();
                    self.head_decls.clear();
                }
                RawEvent::ElementHeadClose(..) => {
                    self.head_attrs.clear();
                    // The tag's own declarations are in scope for its
                    // attributes: bound first, then checked.
                    let mut declared = Vec::with_capacity(self.head_decls.len());
                    for (prefix, ns) in self.head_decls.drain(..) {
                        self.bindings.entry(prefix.clone()).or_default().push(ns);
                        declared.push(prefix);
                    }
                    self.scopes.push(declared);
                    self.check_resolved_attributes()?;
                }
                RawEvent::ElementFoot(..) => {
                    for prefix in self.scopes.pop().unwrap_or_default() {
                        if let Some(stack) = self.bindings.get_mut(&prefix) {
                            stack.pop();
                            if stack.is_empty() {
                                self.bindings.remove(&prefix);
                            }
                        }
                    }
                }
                RawEvent::Attribute(_, name, value) => {
                    if self.head_attrs.len() >= MAX_ATTRIBUTES {
                        return Err(Error::Xml(format!(
                            "a start tag with more than {MAX_ATTRIBUTES} attributes"
                        )));
                    }
                    if self.head_attrs.contains(name) {
                        let (prefix, local) = name;
                        let shown = match prefix {
                            Some(p) => format!("{p}:{local}"),
                            None => local.to_string(),
                        };
                        return Err(Error::Xml(format!("attribute {shown} given twice in one tag")));
                    }
                    self.head_attrs.insert(name.clone());
                    match name {
                        (Some(p), local) if p.as_str() == "xmlns" => {
                            self.head_decls.push((local.to_string(), value.to_string()));
                        }
                        (Some(p), local) => self.head_prefixed.push((p.to_string(), local.to_string())),
                        (None, _) => {}
                    }
                }
                _ => {}
            }

            self.builder
                .process_event(event)
                .map_err(|e| Error::Xml(e.to_string()))?;

            let depth_after = self.builder.depth();
            let content_depth = self.content_depth();

            // A new top-level entity's own start tag: its predecessor (if
            // any) was already handed to the caller by `unshift_child`/`root`
            // above in an earlier iteration, so nothing of its cost belongs
            // here.
            if starts_entity {
                self.stanza_bytes = 0;
                self.stanza_elements = 0;
            }

            self.stanza_bytes += consumed;

            if depth_after > depth_before && depth_before >= content_depth {
                self.stanza_elements += 1;
            }

            // The byte cap is checked at the content depth too: character
            // data between stanzas lands in the stream root's own text node
            // (minidom appends text to whatever is open, and `unshift_child`
            // only drops what precedes the next child), so a peer sending
            // text and never a tag would grow that node for as long as it
            // liked. The count still resets at the next stanza's start tag,
            // so a whitespace keepalive costs nothing that lasts.
            let over_size = depth_after >= content_depth && self.stanza_bytes > MAX_STANZA_BYTES;
            let over_shape = depth_after > content_depth
                && (self.stanza_elements > MAX_ELEMENTS || depth_after - content_depth > MAX_DEPTH);
            if over_size || over_shape {
                return Err(Error::Xml(format!(
                    "stanza exceeds parser limits (size {} depth {} elements {})",
                    self.stanza_bytes,
                    depth_after - content_depth,
                    self.stanza_elements
                )));
            }

            // In Open framing the root is <stream:stream>; reaching depth 1
            // means the header is complete but the document is not.
            if self.framing == Framing::Open && !self.header_seen && self.builder.depth() == 1 {
                self.header_seen = true;
                if let Some(top) = self.builder.top() {
                    // The root of an RFC 6120 stream is its header and
                    // nothing else; a `<message/>` there is not a stream.
                    if !top.is("stream", NS_STREAM) {
                        return Err(Error::Xml(format!(
                            "<{}/> in {} is not a stream header",
                            top.name(),
                            top.ns()
                        )));
                    }
                    return Ok(Some(Incoming::Header(top.clone())));
                }
            }

            // In Framed mode each frame is a whole element, so it lands as root.
            if let Some(root) = self.builder.root.take() {
                if self.framing == Framing::Open {
                    self.close();
                    return Ok(Some(Incoming::Closed));
                }
                self.next_document();
                return Ok(Some(if root.is("open", NS_FRAMING) {
                    Incoming::Header(root)
                } else if root.is("close", NS_FRAMING) {
                    // Either way the stream is over, as after
                    // `</stream:stream>`: frames behind it are nothing.
                    self.close();
                    match root.attr("see-other-uri") {
                        Some(uri) => Incoming::Redirect(uri.to_owned()),
                        None => Incoming::Closed,
                    }
                } else {
                    Incoming::Stanza(root)
                }));
            }
        }
    }

    /// The closing start tag's prefixed attributes by their resolved names:
    /// two prefixes bound to one namespace naming one local attribute are
    /// that attribute given twice. A prefix nothing declares is left to the
    /// builder, which refuses it.
    fn check_resolved_attributes(&mut self) -> Result<(), Error> {
        if self.head_prefixed.len() < 2 {
            return Ok(());
        }
        #[cfg(test)]
        {
            self.lookups += self.head_prefixed.len();
        }
        let resolve = |prefix: &str| -> Option<&str> {
            if prefix == "xml" {
                return Some(NS_XML);
            }
            self.bindings.get(prefix).and_then(|stack| stack.last()).map(String::as_str)
        };
        let mut seen = HashSet::new();
        for (prefix, local) in &self.head_prefixed {
            let Some(ns) = resolve(prefix) else { continue };
            if !seen.insert((ns, local.as_str())) {
                return Err(Error::Xml(format!("attribute {prefix}:{local} given twice in one tag (as {{{ns}}}{local})")));
            }
        }
        Ok(())
    }
}

/// Parse one complete XML document into its root element, under the caps
/// the stream itself is read with.
///
/// `text.parse::<Element>()` builds from an unbounded stack: minidom's
/// `TreeBuilder` will nest as deep as the bytes say, and the `Element` that
/// comes out is dropped, walked and written recursively, so a document nested
/// a few hundred thousand deep -- a few hundred KB, small enough to have
/// arrived inside one stanza -- overflows the stack of whoever touches it.
/// This is the parser for XML that reached us *inside* a stanza (an OMEMO SCE
/// envelope once decrypted, a bookmark's `<extensions/>` blob) and so never
/// met the stream reader: it is the `Framed` reader on one buffer, refusing
/// at [`MAX_DEPTH`], [`MAX_ELEMENTS`] and [`MAX_STANZA_BYTES`] while building
/// rather than after.
///
/// Errors are [`Error::Xml`]: malformed, incomplete (`<a>` with no close),
/// anything but whitespace after the root, an RFC 7395 framing element in
/// place of content, or over a cap -- the message names the cap.
pub fn parse_element(text: &str) -> Result<Element, Error> {
    let mut r = Reader::new(Framing::Framed);
    r.feed(text.as_bytes());
    let el = match r.next()? {
        Some(Incoming::Stanza(el)) => el,
        Some(Incoming::Header(_) | Incoming::Closed | Incoming::Redirect(_)) => {
            return Err(Error::Xml("a framing element, not content".into()));
        }
        None => return Err(Error::Xml("incomplete document".into())),
    };
    // Whatever follows the root must be whitespace: a second root or stray
    // text is not "one element", and a `Framed` reader would happily start
    // another document on it. Checked on the unread bytes rather than by
    // parsing on: `next` drains what rxml consumed even when it then asks
    // for more, so a second call would have eaten the evidence.
    if r.pending[r.pos..].iter().all(|b| b.is_ascii_whitespace()) {
        Ok(el)
    } else {
        Err(Error::Xml("content after the root element".into()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const HEADER: &str = "<?xml version='1.0'?><stream:stream to='test' \
        version='1.0' xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'>";

    /// Feeds the stream header and drains the resulting `Header` item, so a
    /// test can start from "the next thing is a stanza" without repeating the
    /// preamble every time.
    fn opened() -> Reader {
        let mut r = Reader::new(Framing::Open);
        r.feed(HEADER.as_bytes());
        assert!(matches!(r.next(), Ok(Some(Incoming::Header(_)))));
        r
    }

    fn feed_str(r: &mut Reader, s: &str) {
        r.feed(s.as_bytes());
    }

    #[test]
    fn a_stanza_under_every_limit_still_parses() {
        let mut r = opened();
        feed_str(
            &mut r,
            "<message type='chat'><body>hello</body></message>",
        );
        let next = r.next();
        assert!(matches!(&next, Ok(Some(Incoming::Stanza(el))) if el.is("message", "jabber:client")), "{next:?}");
    }

    #[test]
    fn oversized_stanza_is_refused() {
        let mut r = opened();
        // One attribute value well past MAX_STANZA_BYTES; a real peer would
        // never send this, which is exactly why it must not be free to.
        let filler = "x".repeat(MAX_STANZA_BYTES + 1);
        feed_str(&mut r, &format!("<message><body>{filler}</body>"));
        // Feeding it as one chunk may or may not close the tag before the
        // limit trips; either a mid-parse `NeedMoreData` check or the
        // eventual event's own check must catch it, on this first call:
        // neither waiting for more nor a stanza will do.
        let err = r.next().expect_err("filler exceeding the byte cap should have been refused");
        let err = err.to_string();
        assert!(err.contains("limit") || err.contains("MAX_STANZA_BYTES"), "the error should name the size limit, got {err}");
    }

    #[test]
    fn deep_nesting_is_refused() {
        let mut r = opened();
        let open: String = (0..MAX_DEPTH + 10).map(|_| "<a>").collect();
        feed_str(&mut r, &open);
        let err = r.next().expect_err("nesting past MAX_DEPTH should have been refused");
        assert!(format!("{err}").contains("depth"), "got {err}");
    }

    #[test]
    fn element_bomb_is_refused() {
        let mut r = opened();
        // `<a/>` siblings, not nested: MAX_ELEMENTS trips well before
        // MAX_STANZA_BYTES would on a payload this repetitive.
        let bomb: String = std::iter::once("<root>".to_string())
            .chain((0..MAX_ELEMENTS + 10).map(|_| "<a/>".to_string()))
            .collect();
        feed_str(&mut r, &bomb);
        let err = r.next().expect_err("more than MAX_ELEMENTS siblings should have been refused");
        assert!(format!("{err}").contains("elements"), "got {err}");
    }

    /// `levels` of `<a>`, the root carrying the namespace the rest inherit
    /// (an element without one is refused for that, before its depth).
    fn nested(levels: usize, close: bool) -> String {
        let mut s = String::from("<a xmlns='x'>");
        s.extend((1..levels).map(|_| "<a>"));
        if close {
            s.extend((0..levels).map(|_| "</a>"));
        }
        s
    }

    #[test]
    fn a_carried_document_parses_under_the_caps() {
        let el = parse_element("<envelope xmlns='urn:xmpp:sce:1'><content><body xmlns='jabber:client'>x</body></content></envelope>  ")
            .unwrap();
        assert!(el.is("envelope", "urn:xmpp:sce:1"));
        assert_eq!(el.get_child("content", "urn:xmpp:sce:1").unwrap().children().count(), 1);
        // Sixty deep is far past any XEP and well inside the cap.
        let el = parse_element(&nested(60, true)).unwrap();
        let mut depth = 1;
        let mut cur = &el;
        while let Some(c) = cur.children().next() {
            depth += 1;
            cur = c;
        }
        assert_eq!(depth, 60);
    }

    #[test]
    fn a_bottomless_carried_document_is_refused_while_building() {
        // Ten thousand open tags and no close: the old `str::parse::<Element>`
        // would either build it (then overflow on drop) or wait for more;
        // this refuses at MAX_DEPTH with the cap named.
        let err = parse_element(&nested(10_000, false)).expect_err("nesting past MAX_DEPTH");
        assert!(format!("{err}").contains("depth"), "got {err}");
        // Exactly at the cap is fine, one past is not.
        assert!(parse_element(&nested(MAX_DEPTH, true)).is_ok());
        let err = parse_element(&nested(MAX_DEPTH + 1, true)).unwrap_err();
        assert!(format!("{err}").contains("depth"), "got {err}");
    }

    #[test]
    fn a_carried_document_that_is_not_one_element_is_refused() {
        for (text, what) in [
            ("<a xmlns='x'>", "incomplete"),
            ("<a xmlns='x'/><b xmlns='x'/>", "after the root"),
            ("<a xmlns='x'/>tail", "after the root"),
            ("", "incomplete"),
            ("<open xmlns='urn:ietf:params:xml:ns:xmpp-framing'/>", "framing"),
            ("<a>", ""),
        ] {
            let err = parse_element(text).expect_err(text);
            assert!(format!("{err}").contains(what), "{text:?}: got {err}");
        }
        let bomb: String = std::iter::once("<root xmlns='x'>".to_string())
            .chain((0..MAX_ELEMENTS + 10).map(|_| "<a/>".to_string()))
            .chain(std::iter::once("</root>".to_string()))
            .collect();
        assert!(format!("{}", parse_element(&bomb).unwrap_err()).contains("elements"));
    }

    #[test]
    fn limits_reset_between_stanzas() {
        // A stanza right under the element cap, followed by another: the
        // first must not leave the second starting already over budget.
        let mut r = opened();
        let big: String = std::iter::once("<root>".to_string())
            .chain((0..MAX_ELEMENTS - 1).map(|_| "<a/>".to_string()))
            .chain(std::iter::once("</root>".to_string()))
            .collect();
        feed_str(&mut r, &big);
        assert!(matches!(r.next(), Ok(Some(Incoming::Stanza(_)))));

        feed_str(&mut r, "<message><body>hi</body></message>");
        let next = r.next();
        let parsed = matches!(&next, Ok(Some(Incoming::Stanza(el))) if el.is("message", "jabber:client"));
        assert!(parsed, "a small stanza after a large one should still parse, got {next:?}");
    }

    #[test]
    fn text_between_stanzas_is_bounded() {
        // A server that sends character data and never a tag. minidom parks
        // it in the stream root's own text node, where no stanza check ever
        // ran, so the reader held it for as long as the server cared to send.
        let mut r = opened();
        feed_str(&mut r, "<message><body>hi</body></message>");
        assert!(matches!(r.next(), Ok(Some(Incoming::Stanza(_)))));

        feed_str(&mut r, &" ".repeat(MAX_STANZA_BYTES + 1024));
        // A few polls may wait for more; the first that does not is the refusal.
        let next = std::iter::repeat_with(|| r.next()).take(8).find(|n| !matches!(n, Ok(None)));
        let refused = matches!(&next, Some(Err(Error::Xml(msg))) if msg.contains("exceeds"));
        assert!(refused, "text between stanzas was held without bound, or read as a stanza: {next:?}");
    }

    /// A duplicate attribute is refused by name, its prefix included when
    /// it has one, before the tree builder sees the tag.
    #[test]
    fn an_attribute_given_twice_is_refused_by_its_prefixed_name() {
        let mut r = opened();
        feed_str(&mut r, "<message xmlns:x='urn:example:x' x:a='1' x:a='2'/>");
        let err = r.next().expect_err("a doubled attribute").to_string();
        assert_eq!(err, "xml error: attribute x:a given twice in one tag");
        let mut r = opened();
        feed_str(&mut r, "<message id='1' id='2'/>");
        let err = r.next().expect_err("a doubled attribute").to_string();
        assert_eq!(err, "xml error: attribute id given twice in one tag");
    }

    /// A prefix resolves to its innermost declaration, the tag's own
    /// included, and an inner declaration goes with its element: after
    /// `<x xmlns:b='urn:u'/>` closes, `b` is its outer `urn:v` again, not
    /// `a`'s namespace. Nothing of a stanza's stays bound after it.
    #[test]
    fn a_prefix_resolves_to_its_innermost_declaration_while_that_is_open() {
        let mut r = opened();
        feed_str(&mut r, "<message xmlns:a='urn:u' xmlns:b='urn:v'><x xmlns:b='urn:u'/><z a:y='1' b:y='2'/></message>");
        let next = r.next();
        assert!(matches!(&next, Ok(Some(Incoming::Stanza(_)))), "{next:?}");
        assert_eq!(r.bindings.keys().collect::<Vec<_>>(), ["stream"], "only the header's declaration is left");
        feed_str(&mut r, "<message xmlns:a='urn:u' xmlns:b='urn:v'><x xmlns:b='urn:u' a:y='1' b:y='2'/></message>");
        let next = r.next();
        assert!(matches!(&next, Err(Error::Xml(m)) if m.contains("given twice")), "{next:?}");
        // An inner declaration binding the same prefix elsewhere shadows,
        // so the two are different attributes there.
        let mut r = opened();
        feed_str(&mut r, "<message xmlns:a='urn:u' xmlns:b='urn:u'><x xmlns:b='urn:v' a:y='1' b:y='2'/></message>");
        let next = r.next();
        assert!(matches!(&next, Ok(Some(Incoming::Stanza(_)))), "{next:?}");
    }

    /// The audit's crafted stanza (opus-core L1): 98 levels of 255
    /// declarations each, and as many tags as fit in a mebibyte carrying
    /// 255 attributes under a prefix bound at the stanza's root. The old
    /// check walked every open declaration per prefixed attribute, about
    /// 25,000 of them each; one lookup per attribute is the bound now.
    #[test]
    fn prefixed_attributes_under_deep_declarations_cost_one_lookup_each() {
        let mut s = String::from("<message xmlns='jabber:client' xmlns:p='urn:p'>");
        let levels = 98;
        for _ in 0..levels {
            s.push_str("<e xmlns='urn:e'");
            for i in 0..255 {
                s.push_str(&format!(" xmlns:q{i}='u'"));
            }
            s.push('>');
        }
        let mut x = String::from("<x");
        for i in 0..255 {
            x.push_str(&format!(" p:a{i}=''"));
        }
        x.push_str("/>");
        let tail = "</e>".repeat(levels) + "</message>";
        let mut targets = 0;
        while s.len() + x.len() + tail.len() < MAX_STANZA_BYTES {
            s.push_str(&x);
            targets += 1;
        }
        s.push_str(&tail);
        assert!(targets > 100, "{targets}");
        let mut r = opened();
        feed_str(&mut r, &s);
        let next = r.next();
        assert!(matches!(&next, Ok(Some(Incoming::Stanza(_)))), "{next:?}");
        assert_eq!(r.lookups, targets * 255);
    }

    /// A parsed element whose child redeclares a prefix an ancestor
    /// declared is valid XML that rxml's writer panicked on (fuzz F2,
    /// regressions/core_xml_element/prefix-redeclared-*): it is written,
    /// and reads back as the same element.
    #[test]
    fn a_parsed_element_redeclaring_a_prefix_is_written_not_a_panic() {
        for xml in [
            "<message xmlns='jabber:client' xmlns:p='urn:p'><body xmlns:p='urn:p'>hi</body></message>",
            "<a xmlns='urn:x' xmlns:p='u'><b xmlns:p='u'/></a>",
            "<a xmlns='urn:x' xmlns:p='u'><b xmlns:p='v' p:c='1'/></a>",
        ] {
            let el = parse_element(xml).unwrap();
            let out = write_element(&el).unwrap_or_else(|e| panic!("{xml}: {e}"));
            let back = parse_element(std::str::from_utf8(&out).unwrap()).unwrap();
            assert_eq!(back, el, "{xml} written as {}", String::from_utf8_lossy(&out));
            assert_eq!(Writer::new(Framing::Open).stanza(&el).unwrap().into_bytes(), out);
        }
    }

    /// One read holding several stanzas and the start of the next (a
    /// WebSocket transport hands over every frame it holds at once): each
    /// comes out whole and in order, the part read so far waits for the
    /// rest, and a restart keeps exactly the bytes not yet parsed.
    #[test]
    fn a_read_of_many_stanzas_parses_each_once_and_keeps_the_rest() {
        let mut r = opened();
        let one = |i: usize| format!("<message id='m{i}'><body>{}</body></message>", "x".repeat(i * 50));
        let mut read: String = (0..40).map(one).collect();
        read.push_str("<message id='m40'><bo");
        feed_str(&mut r, &read);
        for i in 0..40 {
            match r.next() {
                Ok(Some(Incoming::Stanza(el))) => {
                    assert_eq!(el.attr("id"), Some(format!("m{i}").as_str()));
                    assert_eq!(el.get_child("body", "jabber:client").unwrap().text(), "x".repeat(i * 50));
                }
                other => panic!("stanza {i}: {other:?}"),
            }
        }
        assert!(matches!(r.next(), Ok(None)));
        feed_str(&mut r, "dy>last</body></message><iq id='q'/>");
        match r.next() {
            Ok(Some(Incoming::Stanza(el))) => assert_eq!(el.attr("id"), Some("m40")),
            other => panic!("{other:?}"),
        }
        // The <iq/> is unread: a restart keeps it (and nothing before it)
        // for the new document.
        r.restart();
        assert!(format!("{r:?}").contains("buffered: 12"), "{r:?}");
        feed_str(&mut r, "");
        r.reset();
        assert!(format!("{r:?}").contains("buffered: 0"), "{r:?}");
    }

    #[test]
    fn whitespace_between_stanzas_still_passes() {
        // The keepalive shape: a stanza, some whitespace, another stanza. The
        // whitespace is charged until the next start tag resets the count,
        // and the stanza after it is whole.
        let mut r = opened();
        feed_str(&mut r, "<message id='1'/>\n \n\t<message id='2'><body>hi</body></message>\n");
        let next = r.next();
        assert!(matches!(&next, Ok(Some(Incoming::Stanza(el))) if el.attr("id") == Some("1")), "{next:?}");
        let next = r.next();
        let Ok(Some(Incoming::Stanza(el))) = &next else { panic!("{next:?}") };
        assert_eq!(el.attr("id"), Some("2"));
        assert_eq!(el.get_child("body", "jabber:client").map(|b| b.text()), Some("hi".into()));
        assert!(matches!(r.next(), Ok(None)), "trailing whitespace is not a stanza");
    }

    /// What rxml's writer refuses, by an error or by a panic, is an error
    /// here; nothing of what was written is handed back.
    #[test]
    fn an_element_the_writer_refuses_is_an_error_and_never_a_panic() {
        let not_a_name = Element::bare("a b", "urn:x");
        let e = write_element(&not_a_name).unwrap_err();
        assert!(!e.is_empty());
        let control = Element::builder("a", "urn:x").append("\u{1}").build();
        let e = write_element(&control).unwrap_err();
        assert_eq!(e, "the writer refused <a/> in \"urn:x\"");
        assert!(Writer::new(Framing::Open).stanza(&not_a_name).is_err());
    }

    /// Declarations deeper than the writer goes are left where they are:
    /// the walk stops at [`MAX_DEPTH`].
    #[test]
    fn declarations_past_the_depth_bound_are_not_walked() {
        let mut el = Element::bare("a", "urn:x");
        el.prefixes = parse_element("<a xmlns='urn:x' xmlns:p='urn:p'/>").unwrap().prefixes;
        for _ in 0..MAX_DEPTH + 2 {
            el = Element::builder("a", "urn:x").append(el).build();
        }
        assert!(!declares_prefixes(&el, 1));
        drop_prefixes(&mut el, 1);
        let mut cur = &el;
        while let Some(c) = cur.children().next() {
            cur = c;
        }
        assert!(!cur.prefixes.declared_prefixes().is_empty());
    }

    /// A prefix an inner element redeclares stays bound to the outer
    /// namespace when that element ends.
    #[test]
    fn a_prefix_redeclared_inside_is_the_outer_one_again_after() {
        let mut r = opened();
        feed_str(&mut r, "<message xmlns:p='urn:p'><x xmlns:p='urn:q'/><y p:a='1'/></message>");
        let next = r.next();
        let Ok(Some(Incoming::Stanza(el))) = &next else { panic!("{next:?}") };
        assert_eq!(el.get_child("y", "jabber:client").and_then(|y| y.attr_ns("urn:p", "a")), Some("1"));
    }

    /// `xml:` is bound without a declaration, and an attribute in it is
    /// told apart from one of the same local name under another prefix.
    #[test]
    fn the_xml_prefix_resolves_undeclared_beside_declared_ones() {
        let mut r = opened();
        feed_str(&mut r, "<message xmlns:p='urn:p' xml:lang='en' p:lang='de'/>");
        let next = r.next();
        let Ok(Some(Incoming::Stanza(el))) = &next else { panic!("{next:?}") };
        assert_eq!((el.attr_ns(NS_XML, "lang"), el.attr_ns("urn:p", "lang")), (Some("en"), Some("de")));
    }

    #[test]
    fn a_framed_close_naming_another_uri_is_a_redirect_and_ends_the_stream() {
        let mut r = Reader::new(Framing::Framed);
        let close = format!("<close xmlns='{NS_FRAMING}' see-other-uri='wss://b.example/ws'/>");
        r.feed(format!("{close}<message xmlns='jabber:client'/>").as_bytes());
        assert!(matches!(r.next(), Ok(Some(Incoming::Redirect(u))) if u == "wss://b.example/ws"));
        assert!(matches!(r.next(), Ok(None)), "nothing after the close");
    }
}

/// Serialises the outbound side of a stream.
#[derive(Debug, Clone)]
pub struct Writer {
    framing: Framing,
}

impl Writer {
    /// A writer for the given framing.
    pub fn new(framing: Framing) -> Self {
        Self { framing }
    }

    /// The opening header.
    ///
    /// Deliberately hand-written rather than serialised from an `Element`: in
    /// `Open` framing this tag is never closed, so it is not a well-formed
    /// element and no element serialiser will emit it.
    pub fn header(&self, domain: &str, from: Option<&str>) -> String {
        self.header_in(domain, from, NS_CLIENT)
    }

    /// The opening header with `ns` as the stream's default namespace:
    /// `jabber:client` for a client, `jabber:component:accept` for an
    /// XEP-0114 component. Only `Open` framing has components.
    ///
    /// `from` is the account's bare JID, already escaped for an attribute.
    /// RFC 6120 §4.7.1 makes it optional and most servers ignore it, but
    /// XEP-0388 servers key their offer on it: ejabberd advertises SASL2,
    /// Bind 2 and FAST only to a header that names the account, and a header
    /// without one gets RFC 6120 SASL alone. RFC 7395 §3.4 gives `<open/>`
    /// the same attributes, so it goes there too.
    pub fn header_in(&self, domain: &str, from: Option<&str>, ns: &str) -> String {
        let from = from.map(|f| format!(" from='{f}'")).unwrap_or_default();
        match self.framing {
            Framing::Open => {
                format!(
                    "<?xml version='1.0'?><stream:stream to='{domain}'{from} \
                     version='1.0' xmlns='{ns}' xmlns:stream='{NS_STREAM}'>"
                )
            }
            Framing::Framed => format!(
                "<open xmlns='{NS_FRAMING}' to='{domain}'{from} version='1.0'/>"
            ),
        }
    }

    /// The closing tag.
    pub fn footer(&self) -> String {
        match self.framing {
            Framing::Open => "</stream:stream>".into(),
            Framing::Framed => format!("<close xmlns='{NS_FRAMING}'/>"),
        }
    }

    /// One stanza, serialised ([`write_element`]).
    ///
    /// # Errors
    ///
    /// What the writer refuses, in words.
    pub fn stanza(&self, el: &Element) -> Result<String, String> {
        String::from_utf8(write_element(el)?).map_err(|e| e.to_string())
    }
}
