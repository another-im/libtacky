//! The element view: an XML element as plain C structs, both ways.
//!
//! What `include/tacky_core.h` declares as `tacky_str_t`,
//! `tacky_xml_attr_t` and `tacky_xml_node_t`, laid out here with
//! `#[repr(C)]` under the same names, and the two conversions:
//!
//! - **Inbound**, [`View::from_element`](crate::view::View::from_element): a [`minidom::Element`] read off the
//!   wire (or parsed from a fragment) into one arena per view holding the
//!   nodes, the attributes and every string's bytes. The host reads it
//!   through [`View::root`](crate::view::View::root) until the view is dropped, which zeroes it first
//!   (an element may carry a token).
//! - **Outbound**, [`element_from_view`](crate::view::element_from_view): a view the host built, read during
//!   the call only, into an element the writer can serialise, refusing
//!   before a byte is written whatever the writer could not.
//!
//! A node is the host's own tree node field for field: `body` is the text
//! before the first child, each child's `tail` the text after it, so mixed
//! content crosses exactly. An attribute's `ns` is "" for an unqualified one
//! and the namespace URI otherwise (`xml:lang` is in [`NS_XML`](crate::view::NS_XML)). A
//! namespace is declared by a node's `ns`, never by an attribute.
//!
//! The bounds are the stream reader's, both ways: [`MAX_DEPTH`](crate::view::MAX_DEPTH) levels and
//! [`MAX_ELEMENTS`](crate::view::MAX_ELEMENTS) elements in one tree. Building, writing and dropping an
//! element is recursive, and a stack overflow is not a panic the boundary can
//! catch, so nothing past them is built in either direction.
//!
//! The component mapping ([`NsMap`](crate::view::NsMap)) is a parameter of both conversions: an
//! XEP-0114 stream's `jabber:component:accept` is the host's
//! `jabber:client`, mapped on the way in and on the way out, so the host
//! speaks one namespace whatever the stream. It is the stream's *default*
//! namespace that is renamed, so the mapping covers the run of elements in
//! it from the root down (the stanza and every descendant that inherits its
//! namespace) and stops at the first element in another namespace: a
//! `jabber:client` message forwarded inside `urn:xmpp:forward:0` (XEP-0297,
//! carbons, MAM, MUC history) is that payload's own and crosses as it is,
//! either way.
//!
//! The certificate report and the trust overrides that tacky_core.h shares
//! with `tacky_net_tls_*` are here too, as [`CertReportView`](crate::view::CertReportView) and
//! [`trust_overrides`](crate::view::trust_overrides), for the TLS ABI and the stream's alike.

#![allow(non_camel_case_types)]

use std::borrow::Cow;
use std::collections::VecDeque;
use std::ffi::c_char;
use std::ptr;

use minidom::{Element, Node};

/// How deep an element may nest, the root counting as 1: the stream
/// reader's cap.
pub const MAX_DEPTH: usize = crate::stream::xml::MAX_DEPTH;

/// How many elements one tree may hold: the stream reader's cap.
pub const MAX_ELEMENTS: usize = crate::stream::xml::MAX_ELEMENTS;

/// The XML namespace (`xml:lang`).
pub const NS_XML: &str = "http://www.w3.org/XML/1998/namespace";

/// The namespace of namespace declarations. Nothing in a view is in it.
pub const NS_XMLNS: &str = "http://www.w3.org/2000/xmlns/";

/// The client stream's content namespace.
pub const NS_CLIENT: &str = "jabber:client";

/// The XEP-0114 component stream's content namespace.
pub const NS_COMPONENT: &str = "jabber:component:accept";

const DECLARED_BY_NS: &str = "a namespace is declared by a node's ns, not by an attribute";

// ---------------------------------------------------------------------------
// The C layout

/// UTF-8 text, not NUL-terminated; `len` 0 is "" whatever `p` is.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct tacky_str_t {
    /// The first byte.
    pub p: *const c_char,
    /// The length in bytes.
    pub len: usize,
}

impl tacky_str_t {
    /// The empty string, its pointer a static "" rather than NULL.
    pub const EMPTY: tacky_str_t = tacky_str_t { p: c"".as_ptr(), len: 0 };

    /// A view of `s`, valid while `s` is.
    pub fn of(s: &str) -> tacky_str_t {
        if s.is_empty() {
            return Self::EMPTY;
        }
        tacky_str_t { p: s.as_ptr().cast(), len: s.len() }
    }

    /// The string, checked: a NULL with a length, or bytes that are not
    /// UTF-8, is refused with `what` named.
    ///
    /// # Safety
    ///
    /// `p` readable for `len` bytes for the life `'a`, when `len` is not 0.
    pub unsafe fn as_str<'a>(&self, what: &str) -> Result<&'a str, String> {
        if self.len == 0 {
            return Ok("");
        }
        if self.p.is_null() {
            return Err(format!("{what}: NULL with a length"));
        }
        // SAFETY: per contract.
        let bytes = unsafe { std::slice::from_raw_parts(self.p.cast::<u8>(), self.len) };
        std::str::from_utf8(bytes).map_err(|e| format!("{what}: not UTF-8: {e}"))
    }
}

/// One attribute of a node.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct tacky_xml_attr_t {
    /// "" when unqualified, else the namespace URI.
    pub ns: tacky_str_t,
    /// The local name.
    pub name: tacky_str_t,
    /// The value, unescaped.
    pub value: tacky_str_t,
}

/// One element: its name, namespace, attributes, text and children.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct tacky_xml_node_t {
    /// The local name.
    pub tag: tacky_str_t,
    /// The namespace; outbound "" inherits the parent's.
    pub ns: tacky_str_t,
    /// The text before the first child.
    pub body: tacky_str_t,
    /// The text after this node; "" at the root.
    pub tail: tacky_str_t,
    /// `n_attrs` attributes; NULL when there are none.
    pub attrs: *const tacky_xml_attr_t,
    /// How many attributes.
    pub n_attrs: usize,
    /// `n_children` children, contiguous, in document order.
    pub children: *const tacky_xml_node_t,
    /// How many children.
    pub n_children: usize,
}

// ---------------------------------------------------------------------------
// The component mapping

/// A namespace renamed in a conversion: the hook of an XEP-0114 stream,
/// whose `jabber:component:accept` the host sees as `jabber:client`. It
/// applies to the root and, below it, to each element whose parent it
/// applied to; an element in any other namespace ends it for its subtree
/// (see the module documentation).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NsMap {
    /// The namespace renamed.
    pub from: &'static str,
    /// What it becomes.
    pub to: &'static str,
}

impl NsMap {
    /// Inbound on a component stream: what the server wrote in
    /// `jabber:component:accept` reaches the host in `jabber:client`.
    pub const COMPONENT_IN: NsMap = NsMap { from: NS_COMPONENT, to: NS_CLIENT };
    /// Outbound on a component stream: the host's `jabber:client` is
    /// written in `jabber:component:accept`.
    pub const COMPONENT_OUT: NsMap = NsMap { from: NS_CLIENT, to: NS_COMPONENT };

    /// The mapping for a stream whose header declared `content_ns`, in the
    /// direction `inbound`: `Some` for a component stream, `None` otherwise.
    pub fn for_stream(content_ns: &str, inbound: bool) -> Option<NsMap> {
        (content_ns == NS_COMPONENT).then_some(if inbound { Self::COMPONENT_IN } else { Self::COMPONENT_OUT })
    }

    /// `ns` renamed when `map` applies at this element (`within`: its
    /// parent was renamed, or it is the root), and whether it did, which is
    /// `within` for its children.
    fn apply<'a>(map: Option<NsMap>, ns: Cow<'a, str>, within: bool) -> (Cow<'a, str>, bool) {
        match map {
            Some(m) if within && ns == m.from => (Cow::Borrowed(m.to), true),
            _ => (ns, false),
        }
    }
}

// ---------------------------------------------------------------------------
// Inbound: an element into an arena

/// A string's place in the arena's bytes.
#[derive(Clone, Copy, Default)]
struct Span {
    off: usize,
    len: usize,
}

#[derive(Default)]
struct Pending {
    tag: Span,
    ns: Span,
    body: Span,
    tail: Span,
    attrs: (usize, usize),
    children: (usize, usize),
}

/// One element as the C view, owning everything the view points at.
///
/// The nodes, the attributes and the bytes of every string are three
/// buffers, allocated once and never grown after the pointers into them are
/// made, so moving the `View` moves nothing the host holds. Dropping it zeroes
/// all three before freeing them.
pub struct View {
    bytes: Vec<u8>,
    attrs: Vec<tacky_xml_attr_t>,
    nodes: Vec<tacky_xml_node_t>,
}

// SAFETY: the raw pointers point into the view's own heap buffers, which
// move with it and are never shared; nothing in it is tied to a thread.
unsafe impl Send for View {}

impl std::fmt::Debug for View {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("View")
            .field("nodes", &self.nodes.len())
            .field("attrs", &self.attrs.len())
            .field("bytes", &self.bytes.len())
            .finish()
    }
}

impl View {
    /// `el` as the C view, with `map` applied to the run of elements in its
    /// namespace from the root down.
    ///
    /// Refuses an element nested past [`MAX_DEPTH`] or holding more than
    /// [`MAX_ELEMENTS`] elements, naming which: the reader stops at both
    /// while building, but an element from anywhere else meets the same
    /// rule. Iterative, so the walk is not a stack itself.
    pub fn from_element(el: &Element, map: Option<NsMap>) -> Result<View, String> {
        let mut bytes: Vec<u8> = Vec::new();
        let mut put = |s: &str| -> Span {
            let span = Span { off: bytes.len(), len: s.len() };
            bytes.extend_from_slice(s.as_bytes());
            span
        };
        let mut pend: Vec<Pending> = vec![Pending::default()];
        let mut attrs: Vec<(Span, Span, Span)> = Vec::new();
        let mut queue: VecDeque<(&Element, usize, usize, bool)> = VecDeque::from([(el, 0, 1, true)]);
        while let Some((e, at, depth, within)) = queue.pop_front() {
            if depth > MAX_DEPTH {
                return Err(format!("element nested deeper than {MAX_DEPTH} levels"));
            }
            let tag = put(e.name());
            let (ns, mapped) = NsMap::apply(map, Cow::Owned(e.ns()), within);
            let ns = put(&ns);
            let first_attr = attrs.len();
            for ((ans, name), value) in e.attrs().iter() {
                attrs.push((put(ans.as_str()), put(name.as_str()), put(value)));
            }
            let mut body = String::new();
            let mut kids: Vec<(&Element, String)> = Vec::new();
            for node in e.nodes() {
                match node {
                    Node::Text(t) => match kids.last_mut() {
                        None => body.push_str(t),
                        Some((_, tail)) => tail.push_str(t),
                    },
                    Node::Element(c) => kids.push((c, String::new())),
                }
            }
            let body = put(&body);
            let first_child = pend.len();
            if first_child + kids.len() > MAX_ELEMENTS {
                return Err(format!("element holds more than {MAX_ELEMENTS} elements"));
            }
            for (i, (c, tail)) in kids.iter().enumerate() {
                pend.push(Pending { tail: put(tail), ..Pending::default() });
                queue.push_back((c, first_child + i, depth + 1, mapped));
            }
            let p = pend.get_mut(at).ok_or("view: a node out of place")?;
            p.tag = tag;
            p.ns = ns;
            p.body = body;
            p.attrs = (first_attr, attrs.len() - first_attr);
            p.children = (first_child, kids.len());
        }
        Ok(Self::assemble(bytes, &attrs, &pend))
    }

    /// The pending layout made pointers, once every buffer has its final
    /// size.
    fn assemble(bytes: Vec<u8>, attrs: &[(Span, Span, Span)], pend: &[Pending]) -> View {
        let base = bytes.as_ptr();
        let s = |sp: Span| -> tacky_str_t {
            if sp.len == 0 {
                tacky_str_t::EMPTY
            } else {
                // SAFETY: every span was cut from `bytes`, so in bounds.
                tacky_str_t { p: unsafe { base.add(sp.off) }.cast(), len: sp.len }
            }
        };
        let attrs: Vec<tacky_xml_attr_t> =
            attrs.iter().map(|&(ns, name, value)| tacky_xml_attr_t { ns: s(ns), name: s(name), value: s(value) }).collect();
        let mut nodes: Vec<tacky_xml_node_t> = Vec::with_capacity(pend.len());
        let node_base = nodes.as_ptr();
        let attr_base = attrs.as_ptr();
        for p in pend {
            nodes.push(tacky_xml_node_t {
                tag: s(p.tag),
                ns: s(p.ns),
                body: s(p.body),
                tail: s(p.tail),
                // SAFETY (both): the ranges were cut from the buffers, and
                // `nodes` has its full capacity already, so its base stays.
                attrs: if p.attrs.1 == 0 { ptr::null() } else { unsafe { attr_base.add(p.attrs.0) } },
                n_attrs: p.attrs.1,
                children: if p.children.1 == 0 { ptr::null() } else { unsafe { node_base.add(p.children.0) } },
                n_children: p.children.1,
            });
        }
        View { bytes, attrs, nodes }
    }

    /// A childless node with these attributes as they stand, an `xmlns` one
    /// included: a stream header (HEADER), the one view that declares a
    /// namespace by attribute. `attrs` are `(ns, name, value)`.
    pub fn header(tag: &str, ns: &str, attrs: &[(&str, &str, &str)]) -> View {
        let mut bytes = Vec::new();
        let mut put = |s: &str| -> Span {
            let span = Span { off: bytes.len(), len: s.len() };
            bytes.extend_from_slice(s.as_bytes());
            span
        };
        let tag = put(tag);
        let ns = put(ns);
        let attrs: Vec<(Span, Span, Span)> = attrs.iter().map(|(a, n, v)| (put(a), put(n), put(v))).collect();
        let pend = [Pending { tag, ns, attrs: (0, attrs.len()), ..Pending::default() }];
        Self::assemble(bytes, &attrs, &pend)
    }

    /// The root node, valid while the view is.
    pub fn root(&self) -> *const tacky_xml_node_t {
        self.nodes.as_ptr()
    }

    /// How many elements the view holds.
    pub fn len(&self) -> usize {
        self.nodes.len()
    }

    /// Never: a view holds its root at least.
    pub fn is_empty(&self) -> bool {
        self.nodes.is_empty()
    }
}

/// Zero a buffer about to be freed, so the store cannot be elided as dead.
pub(crate) fn wipe<T: Copy>(v: &mut [T]) {
    // SAFETY: `v` is a valid, writable slice of plain-old-data `T`s (every
    // `T` here is bytes, or structs of pointers and integers, for which
    // all-zero is a valid value).
    unsafe { ptr::write_bytes(v.as_mut_ptr(), 0, v.len()) };
    std::hint::black_box(v);
}

impl Drop for View {
    fn drop(&mut self) {
        wipe(&mut self.nodes);
        wipe(&mut self.attrs);
        wipe(&mut self.bytes);
    }
}

// ---------------------------------------------------------------------------
// Outbound: a view into an element

fn xml_char(c: char) -> bool {
    matches!(c, '\u{9}' | '\u{A}' | '\u{D}' | '\u{20}'..='\u{D7FF}' | '\u{E000}'..='\u{FFFD}' | '\u{10000}'..='\u{10FFFF}')
}

/// Refuses text holding a character outside XML's `Char` production (U+0001,
/// a lone U+FFFE): it has no escape and no place on the wire, and minidom's
/// encoder would panic on it.
pub fn check_text(what: &str, s: &str) -> Result<(), String> {
    match s.chars().find(|c| !xml_char(*c)) {
        None => Ok(()),
        Some(c) => Err(format!("{what} contains U+{:04X}, which XML cannot carry", c as u32)),
    }
}

fn ncname(what: &str, s: &str) -> Result<rxml::NcName, String> {
    rxml::NcName::try_from(s.to_owned()).map_err(|_| format!("bad {what} name {s:?}"))
}

/// A slice of `n` items at `p`, refusing NULL with a count.
///
/// # Safety
///
/// `p` readable for `n` items while the result is used.
unsafe fn items<'a, T>(p: *const T, n: usize, what: &str) -> Result<&'a [T], String> {
    if n == 0 {
        return Ok(&[]);
    }
    if p.is_null() {
        return Err(format!("{what}: NULL with a count of {n}"));
    }
    // SAFETY: per contract.
    Ok(unsafe { std::slice::from_raw_parts(p, n) })
}

/// The view at `node` as an element the writer can serialise. A node's `ns`
/// "" inherits its parent's, the root's inheriting `parent_ns`; `map` then
/// renames the run of elements in its namespace from the root down (the
/// component stream's), and leaves alone whatever sits under an element in
/// another namespace.
///
/// Refused, before anything is built: a NULL node, NULL arrays with a
/// count, strings that are not UTF-8; a tree nested past [`MAX_DEPTH`] or
/// holding more than [`MAX_ELEMENTS`] elements; a tag or attribute name that
/// is not an `NcName`; text (body, tail, attribute value, namespace) with a
/// character outside XML's `Char`; an attribute given twice (one namespace,
/// one name), of which the writer would keep one; an attribute named
/// `xmlns` or in [`NS_XMLNS`], or an element in that namespace, which the
/// writer would serialise as XML no parser reads; an element with more
/// attributes than one start tag may carry once the writer has added its
/// namespace declarations (at most one default and one prefix per
/// attribute namespace beside them, within `MAX_ATTRIBUTES`, the reader's
/// cap). The written length is the caller's to check, against the reader's
/// stanza bound (`crate::stream::xml::check_written`).
///
/// # Safety
///
/// `node` NULL or a view readable for the whole call, as tacky_core.h
/// says.
pub unsafe fn element_from_view(node: *const tacky_xml_node_t, parent_ns: &str, map: Option<NsMap>) -> Result<Element, String> {
    if node.is_null() {
        return Err("null node".into());
    }
    let mut elements = 0usize;
    // SAFETY: per contract.
    unsafe { build(&*node, parent_ns, map, true, 1, &mut elements) }
}

/// # Safety
///
/// As [`element_from_view`].
unsafe fn build(
    n: &tacky_xml_node_t,
    parent_ns: &str,
    map: Option<NsMap>,
    within: bool,
    depth: usize,
    elements: &mut usize,
) -> Result<Element, String> {
    if depth > MAX_DEPTH {
        return Err(format!("tree nested deeper than {MAX_DEPTH} levels"));
    }
    *elements += 1;
    if *elements > MAX_ELEMENTS {
        return Err(format!("tree holds more than {MAX_ELEMENTS} elements"));
    }
    // SAFETY (every read below): per contract, the view is readable.
    let tag = unsafe { n.tag.as_str("tag") }?;
    if tag.is_empty() {
        return Err("node has no tag".into());
    }
    let name = ncname("element", tag)?;
    let own = unsafe { n.ns.as_str("ns") }?;
    let ns = if own.is_empty() { parent_ns } else { own };
    check_text("namespace", ns)?;
    if ns == NS_XMLNS {
        return Err(format!("element {tag} is in the xmlns namespace: {DECLARED_BY_NS}"));
    }
    let (wire_ns, mapped) = NsMap::apply(map, Cow::Borrowed(ns), within);
    let wire_ns = wire_ns.into_owned();
    let mut b = Element::builder(name.as_str(), wire_ns);
    // The counts are the host's: capped before any slice is formed from
    // them, so a garbage count is an argument error, not a wild slice.
    if n.n_attrs > crate::stream::xml::MAX_ATTRIBUTES {
        return Err(format!("element {tag} has {} attributes, over the {} the reader takes", n.n_attrs, crate::stream::xml::MAX_ATTRIBUTES));
    }
    if n.n_children > MAX_ELEMENTS {
        return Err(format!("element {tag} has {} children, over the {MAX_ELEMENTS} elements a tree holds", n.n_children));
    }
    let attrs = unsafe { items(n.attrs, n.n_attrs, "attrs") }?;
    // The reader counts a start tag's namespace declarations among its
    // MAX_ATTRIBUTES, and the writer adds them: a default `xmlns` where
    // the namespace changes, and a prefix for each namespace an attribute
    // is in (the xml one is bound already). Counted at their most, so a
    // tag the writer could emit past the reader's cap is refused here.
    let mut attr_nss = std::collections::HashSet::new();
    for a in attrs {
        let ans = unsafe { a.ns.as_str("attribute ns") }?;
        if !ans.is_empty() && ans != NS_XML {
            attr_nss.insert(ans);
        }
    }
    let declared = attrs.len() + 1 + attr_nss.len();
    if declared > crate::stream::xml::MAX_ATTRIBUTES {
        return Err(format!(
            "element {tag} has {} attributes, which with the declarations the writer adds may be {declared} in its start tag, over the {} the reader takes",
            attrs.len(),
            crate::stream::xml::MAX_ATTRIBUTES
        ));
    }
    let mut names = std::collections::HashSet::with_capacity(attrs.len());
    for a in attrs {
        let aname = unsafe { a.name.as_str("attribute name") }?;
        let ans = unsafe { a.ns.as_str("attribute ns") }?;
        let value = unsafe { a.value.as_str("attribute value") }?;
        let nc = ncname("attribute", aname)?;
        check_text(&format!("attribute {aname}"), value)?;
        // minidom keeps one of two attributes of one name, and the wire
        // would carry the other: refused, as the reader refuses it inbound.
        if !names.insert((ans, aname)) {
            return Err(format!("attribute {aname} given twice on {tag}"));
        }
        if ans.is_empty() {
            if aname == "xmlns" {
                return Err(format!("attribute xmlns: {DECLARED_BY_NS}"));
            }
            b = b.attr(nc, value);
        } else {
            if ans == NS_XMLNS {
                return Err(format!("attribute xmlns:{aname}: {DECLARED_BY_NS}"));
            }
            check_text("attribute namespace", ans)?;
            let ans: rxml::Namespace = if ans == NS_XML { rxml::Namespace::XML } else { rxml::Namespace::from(ans.to_owned()) };
            b = b.attr_ns(ans, nc, value);
        }
    }
    let body = unsafe { n.body.as_str("body") }?;
    check_text("text", body)?;
    if !body.is_empty() {
        b = b.append(Node::Text(body.to_owned()));
    }
    for c in unsafe { items(n.children, n.n_children, "children") }? {
        let child = unsafe { build(c, ns, map, mapped, depth + 1, elements) }?;
        let tail = unsafe { c.tail.as_str("tail") }?;
        check_text("text", tail)?;
        b = b.append(Node::Element(child));
        if !tail.is_empty() {
            b = b.append(Node::Text(tail.to_owned()));
        }
    }
    Ok(b.build())
}

/// A stream header read from a view: its tag and its attributes as
/// `(ns, name, value)`, an unqualified `xmlns` among them allowed (it names
/// the stream's content namespace). Refused: a NULL node, a node with
/// children or text, names that are not `NcName`s, values XML cannot carry.
///
/// # Safety
///
/// As [`element_from_view`].
pub unsafe fn header_from_view(node: *const tacky_xml_node_t) -> Result<(String, Vec<(String, String, String)>), String> {
    if node.is_null() {
        return Err("null node".into());
    }
    // SAFETY (every read below): per contract.
    let n = unsafe { &*node };
    let tag = unsafe { n.tag.as_str("tag") }?;
    ncname("element", tag)?;
    if n.n_children != 0 || n.n_attrs > crate::stream::xml::MAX_ATTRIBUTES {
        return Err("a stream header has no children and at most 256 attributes".into());
    }
    let body = unsafe { n.body.as_str("body") }?;
    if !body.trim().is_empty() {
        return Err("a stream header has no text".into());
    }
    let mut out = Vec::new();
    for a in unsafe { items(n.attrs, n.n_attrs, "attrs") }? {
        let aname = unsafe { a.name.as_str("attribute name") }?;
        let ans = unsafe { a.ns.as_str("attribute ns") }?;
        let value = unsafe { a.value.as_str("attribute value") }?;
        ncname("attribute", aname)?;
        check_text(&format!("attribute {aname}"), value)?;
        check_text("attribute namespace", ans)?;
        if ans == NS_XMLNS {
            return Err(format!("attribute xmlns:{aname}: {DECLARED_BY_NS}"));
        }
        out.push((ans.to_owned(), aname.to_owned(), value.to_owned()));
    }
    Ok((tag.to_owned(), out))
}

// ---------------------------------------------------------------------------
// An owned tree that lends a view: what a Rust caller of the ABI (a test,
// an example) hands in where a host hands its own strings.

/// A node owned in Rust, for building views to hand to the ABI: any shape,
/// the refused ones included, since that is what tests need to send.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct OwnedNode {
    /// The local name.
    pub tag: String,
    /// The namespace, "" to inherit.
    pub ns: String,
    /// The text before the first child.
    pub body: String,
    /// The text after this node.
    pub tail: String,
    /// `(ns, name, value)`.
    pub attrs: Vec<(String, String, String)>,
    /// The children, in order.
    pub children: Vec<OwnedNode>,
}

impl OwnedNode {
    /// A node named `tag` in `ns`, nothing else.
    pub fn new(tag: &str, ns: &str) -> OwnedNode {
        OwnedNode { tag: tag.into(), ns: ns.into(), ..OwnedNode::default() }
    }

    /// With an unqualified attribute.
    pub fn attr(mut self, name: &str, value: &str) -> OwnedNode {
        self.attrs.push((String::new(), name.into(), value.into()));
        self
    }

    /// With an attribute in `ns`.
    pub fn attr_ns(mut self, ns: &str, name: &str, value: &str) -> OwnedNode {
        self.attrs.push((ns.into(), name.into(), value.into()));
        self
    }

    /// With a body.
    pub fn text(mut self, body: &str) -> OwnedNode {
        self.body = body.into();
        self
    }

    /// With a tail.
    pub fn tail(mut self, tail: &str) -> OwnedNode {
        self.tail = tail.into();
        self
    }

    /// With a child appended.
    pub fn child(mut self, c: OwnedNode) -> OwnedNode {
        self.children.push(c);
        self
    }

    /// The node read back from a view.
    ///
    /// # Safety
    ///
    /// `node` a live view (an event's, a parsed fragment's).
    pub unsafe fn from_view(node: *const tacky_xml_node_t) -> OwnedNode {
        // SAFETY (every read): per contract; the core's views are UTF-8.
        let n = unsafe { &*node };
        let s = |t: &tacky_str_t| unsafe { t.as_str("view") }.unwrap_or_default().to_owned();
        let attrs = unsafe { items(n.attrs, n.n_attrs, "attrs") }.unwrap_or_default();
        let kids = unsafe { items(n.children, n.n_children, "children") }.unwrap_or_default();
        OwnedNode {
            tag: s(&n.tag),
            ns: s(&n.ns),
            body: s(&n.body),
            tail: s(&n.tail),
            attrs: attrs.iter().map(|a| (s(&a.ns), s(&a.name), s(&a.value))).collect(),
            children: kids.iter().map(|c| unsafe { OwnedNode::from_view(c) }).collect(),
        }
    }

    /// A view of this tree, borrowing its strings, valid while both live.
    pub fn view(&self) -> LentView<'_> {
        let mut nodes: Vec<tacky_xml_node_t> = Vec::new();
        let mut attrs: Vec<tacky_xml_attr_t> = Vec::new();
        let mut pend: Vec<(&OwnedNode, (usize, usize), (usize, usize))> = vec![(self, (0, 0), (0, 0))];
        // Breadth first, so every node's children are contiguous.
        let mut i = 0;
        while let Some(&(n, _, _)) = pend.get(i) {
            let a0 = attrs.len();
            attrs.extend(n.attrs.iter().map(|(ns, name, value)| tacky_xml_attr_t {
                ns: tacky_str_t::of(ns),
                name: tacky_str_t::of(name),
                value: tacky_str_t::of(value),
            }));
            let c0 = pend.len();
            pend.extend(n.children.iter().map(|c| (c, (0, 0), (0, 0))));
            if let Some(p) = pend.get_mut(i) {
                p.1 = (a0, n.attrs.len());
                p.2 = (c0, n.children.len());
            }
            i += 1;
        }
        nodes.reserve_exact(pend.len());
        let nb = nodes.as_ptr();
        let ab = attrs.as_ptr();
        for (n, a, c) in &pend {
            nodes.push(tacky_xml_node_t {
                tag: tacky_str_t::of(&n.tag),
                ns: tacky_str_t::of(&n.ns),
                body: tacky_str_t::of(&n.body),
                tail: tacky_str_t::of(&n.tail),
                // SAFETY (both): in bounds of buffers at their final size.
                attrs: if a.1 == 0 { ptr::null() } else { unsafe { ab.add(a.0) } },
                n_attrs: a.1,
                children: if c.1 == 0 { ptr::null() } else { unsafe { nb.add(c.0) } },
                n_children: c.1,
            });
        }
        LentView { nodes, _attrs: attrs, _of: std::marker::PhantomData }
    }
}

/// A view lent by an [`OwnedNode`].
#[derive(Debug)]
pub struct LentView<'a> {
    nodes: Vec<tacky_xml_node_t>,
    _attrs: Vec<tacky_xml_attr_t>,
    _of: std::marker::PhantomData<&'a OwnedNode>,
}

impl LentView<'_> {
    /// The root node.
    pub fn root(&self) -> *const tacky_xml_node_t {
        self.nodes.as_ptr()
    }
}

// ---------------------------------------------------------------------------
// Certificates and trust (the `net` feature: the verifier is rustls's)

/// A refused certificate's report, `tacky_cert_report_t` in tacky_core.h.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct tacky_cert_report_t {
    /// The server name verified against.
    pub host: tacky_str_t,
    /// One word: `self_signed`, `unknown_issuer`, `expired`, ...
    pub reason: tacky_str_t,
    /// The TLS library's own words.
    pub detail: tacky_str_t,
    /// The leaf's subject.
    pub subject: tacky_str_t,
    /// The leaf's issuer.
    pub issuer: tacky_str_t,
    /// SHA-256 of the leaf's DER.
    pub sha256: [u8; 32],
    /// notBefore, seconds since the epoch; `i64::MIN` unknown.
    pub not_before: i64,
    /// notAfter, seconds since the epoch; `i64::MIN` unknown.
    pub not_after: i64,
}

impl tacky_cert_report_t {
    /// Every string empty, the hash zero, the dates unknown.
    pub const EMPTY: tacky_cert_report_t = tacky_cert_report_t {
        host: tacky_str_t::EMPTY,
        reason: tacky_str_t::EMPTY,
        detail: tacky_str_t::EMPTY,
        subject: tacky_str_t::EMPTY,
        issuer: tacky_str_t::EMPTY,
        sha256: [0; 32],
        not_before: i64::MIN,
        not_after: i64::MIN,
    };
}

/// A certificate the user accepted, `tacky_trust_override_t` in
/// tacky_core.h.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct tacky_trust_override_t {
    /// The server name the override is for.
    pub host: tacky_str_t,
    /// The pinned leaf's SHA-256 as hex, "" for none.
    pub sha256_hex: tacky_str_t,
    /// Seconds since the epoch until which the exception's leaf passes; 0
    /// or less for none.
    pub ignore_until: i64,
    /// The SHA-256 as hex of the one leaf the exception accepts, "" for
    /// none (an exception bound to no leaf accepts nothing).
    pub ignore_sha256_hex: tacky_str_t,
}

/// What a `tacky_net_tls_*` connection negotiated, `tacky_net_tls_info_t` in
/// tacky_core.h, filled by `tacky_net_tls_info`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct tacky_net_tls_info_t {
    /// "TLSv1_3", ...; "" before the handshake.
    pub protocol: tacky_str_t,
    /// The cipher suite as rustls names it, or "".
    pub cipher: tacky_str_t,
    /// "http/1.1" or "".
    pub alpn: tacky_str_t,
    /// The name verified and sent as SNI.
    pub server_name: tacky_str_t,
    /// The failure that ended the connection, "" when none.
    pub error: tacky_str_t,
    /// 1 until the handshake completes.
    pub handshaking: u8,
    /// 1 once close_notify arrived.
    pub peer_closed: u8,
    /// 1: the certificate passed only by a user's time-limited exception,
    /// which accepts the one leaf the user was shown for the host, unverified
    /// (the stream link's `exception`); 0 before the handshake.
    pub exception: u8,
    /// 1: it passed by a user's pin after the normal verification refused
    /// it (the link's `pinned`; 0 for a pinned certificate that verified).
    pub pinned: u8,
    /// NULL, or the report of the certificate the verifier refused.
    pub certificate: *const tacky_cert_report_t,
}

/// A report and the strings it points at, owned together and zeroed when
/// dropped; the report's address stays put (it is boxed), so a pointer to it
/// may be handed out while this lives.
#[cfg(feature = "net")]
#[derive(Debug)]
pub struct CertReportView {
    text: Vec<u8>,
    report: Box<tacky_cert_report_t>,
}

// SAFETY: the pointers in the report point into `text`, owned alongside.
#[cfg(feature = "net")]
unsafe impl Send for CertReportView {}

#[cfg(feature = "net")]
impl CertReportView {
    /// The C view of `r`.
    pub fn new(r: &crate::stream::certtrust::CertReport) -> CertReportView {
        let parts = [r.host.as_str(), r.reason, r.detail.as_str(), r.subject.as_str(), r.issuer.as_str()];
        let text: Vec<u8> = parts.concat().into_bytes();
        let mut spans = [tacky_str_t::EMPTY; 5];
        let mut off = 0;
        for (slot, p) in spans.iter_mut().zip(parts) {
            if !p.is_empty() {
                // SAFETY: `off + p.len()` is within `text`, which holds
                // the parts in this order.
                *slot = tacky_str_t { p: unsafe { text.as_ptr().add(off) }.cast(), len: p.len() };
            }
            off += p.len();
        }
        let [host, reason, detail, subject, issuer] = spans;
        let report = Box::new(tacky_cert_report_t {
            host,
            reason,
            detail,
            subject,
            issuer,
            sha256: r.sha256,
            not_before: r.not_before.unwrap_or(i64::MIN),
            not_after: r.not_after.unwrap_or(i64::MIN),
        });
        CertReportView { text, report }
    }

    /// The report, valid while this lives.
    pub fn as_ptr(&self) -> *const tacky_cert_report_t {
        &*self.report
    }

    /// The report by value (its strings still this one's).
    pub fn get(&self) -> tacky_cert_report_t {
        *self.report
    }
}

#[cfg(feature = "net")]
impl Drop for CertReportView {
    fn drop(&mut self) {
        wipe(&mut self.text);
        *self.report = tacky_cert_report_t::EMPTY;
        std::hint::black_box(&self.report);
    }
}

/// A SHA-256 fingerprint in hex, with or without colons or spaces, either
/// case; `None` when it is not 32 bytes of hex.
pub fn parse_sha256_hex(s: &str) -> Option<[u8; 32]> {
    let hex: Vec<u8> = s.bytes().filter(|c| !matches!(c, b':' | b' ')).collect();
    // Hex digits only: from_str_radix also takes a sign, so "+f" would
    // pass as 0x0f.
    if hex.len() != 64 || !hex.iter().all(u8::is_ascii_hexdigit) {
        return None;
    }
    let mut out = [0u8; 32];
    for (o, pair) in out.iter_mut().zip(hex.chunks(2)) {
        let text = std::str::from_utf8(pair).ok()?;
        *o = u8::from_str_radix(text, 16).ok()?;
    }
    Some(out)
}

/// One `tacky_trust_override_t`, read and checked: the host, the pin, the
/// end of the exception. What [`trust_overrides`] hands the verifier, and
/// what the browser build checks and drops (it has no verifier of its own).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OverrideEntry {
    /// The server name.
    pub host: String,
    /// The pinned leaf's SHA-256.
    pub sha256: Option<[u8; 32]>,
    /// Seconds since the epoch until which the exception's leaf passes.
    pub ignore_until: Option<u64>,
    /// The leaf the exception accepts.
    pub ignore_sha256: Option<[u8; 32]>,
}

/// The entries of a `tacky_trust_override_t` array. An entry with no host,
/// or a `sha256_hex` or `ignore_sha256_hex` that is not 32 bytes of hex, is
/// refused, not dropped:
/// a pin that pinned nothing would fail the connection for a reason
/// nothing names. An `ignore_until` of 0 or less is no exception.
///
/// # Safety
///
/// `p` readable for `n` entries, and each entry's strings, during the call.
pub unsafe fn override_entries(p: *const tacky_trust_override_t, n: usize) -> Result<Vec<OverrideEntry>, String> {
    // SAFETY: per contract.
    let entries = unsafe { items(p, n, "overrides") }?;
    entries
        .iter()
        .map(|o| {
            // SAFETY: per contract.
            let host = unsafe { o.host.as_str("override host") }?;
            if host.is_empty() {
                return Err("tls_overrides: an entry names no host".to_owned());
            }
            let fingerprint = |hex: &str| -> Result<Option<[u8; 32]>, String> {
                if hex.is_empty() {
                    return Ok(None);
                }
                parse_sha256_hex(hex).map(Some).ok_or_else(|| format!("tls_overrides: {hex:?} is not a SHA-256 fingerprint"))
            };
            // SAFETY: per contract.
            let sha256 = fingerprint(unsafe { o.sha256_hex.as_str("override sha256_hex") }?)?;
            // SAFETY: per contract.
            let ignore_sha256 = fingerprint(unsafe { o.ignore_sha256_hex.as_str("override ignore_sha256_hex") }?)?;
            let ignore_until = (o.ignore_until > 0).then_some(o.ignore_until as u64);
            Ok(OverrideEntry { host: host.to_owned(), sha256, ignore_until, ignore_sha256 })
        })
        .collect()
}

/// The overrides of a `tacky_trust_override_t` array as the verifier takes
/// them ([`override_entries`], refusing what it refuses).
///
/// # Safety
///
/// `p` readable for `n` entries, and each entry's strings, during the call.
#[cfg(feature = "net")]
pub unsafe fn trust_overrides(p: *const tacky_trust_override_t, n: usize) -> Result<Vec<crate::stream::certtrust::CertOverride>, String> {
    // SAFETY: per contract.
    let entries = unsafe { override_entries(p, n) }?;
    Ok(entries
        .into_iter()
        .map(|e| crate::stream::certtrust::CertOverride { host: e.host, sha256: e.sha256, ignore_until: e.ignore_until, ignore_sha256: e.ignore_sha256 })
        .collect())
}
