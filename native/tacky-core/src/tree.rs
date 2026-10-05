//! The JSON node tree a stanza crosses every boundary as.
//!
//! Moved here from the C ABI's session module (now `ffi::session`, which re-exports
//! both functions unchanged), so the core and the `axs_*` ABI convert with
//! one implementation. The shape is the one Tacky's `xmpprw` uses, spelled
//! in JSON:
//!
//! ```json
//! {"tag": "message", "ns": "jabber:client",
//!  "attrs": [["id", "1"], ["http://www.w3.org/XML/1998/namespace", "lang", "en"]],
//!  "body": "", "tail": "",
//!  "children": [{"tag": "body", "ns": "jabber:client", "attrs": [],
//!                "body": "hi", "tail": "", "children": []}]}
//! ```
//!
//! `body` is the text before the first child; each child's `tail` is the
//! text after it. An attribute is `[name, value]`, or `[namespace, name,
//! value]` for the rare namespaced one. Outbound, an empty `ns` inherits the
//! parent's; inbound, `ns` is always the resolved namespace.

use minidom::{Element, Node};
use serde_json::{Value, json};

/// How deep an element may nest, the root counting as 1, on both
/// conversions: the stream reader's own cap, so a stanza off the wire and a
/// tree from a host meet one rule. Building, writing and dropping an element
/// is recursive, and a stack overflow is not a panic anything can catch.
pub const MAX_DEPTH: usize = tacky_xmpp::xmlstream::MAX_DEPTH;

/// The XML namespace (`xml:lang`), spelled out in attribute triples.
pub const NS_XML: &str = "http://www.w3.org/XML/1998/namespace";

/// The namespace of namespace declarations (`xmlns`, `xmlns:p`). Nothing in a
/// tree is in it: a node declares its namespace with `ns`, and the writer
/// makes every declaration the element needs.
pub const NS_XMLNS: &str = "http://www.w3.org/2000/xmlns/";

/// Why a declaration in the shape of an attribute or element is refused.
const DECLARED_BY_NS: &str = "a namespace is declared by a node's ns, not by an attribute";

/// Element → tree. `tail` is filled by the parent, so a root has `""`.
///
/// Refuses, before descending, an element nested past
/// [`MAX_DEPTH`]: the conversion is one stack frame per level,
/// and nothing handed to it should be that deep (the stream reader
/// and `axs_parse_element` both stop at the same cap while building), but
/// the bound is checked here too so a tree from anywhere else cannot walk off
/// the stack.
pub fn element_to_json(el: &Element) -> Result<Value, String> {
    fn convert(el: &Element, tail: String, depth: usize) -> Result<Value, String> {
        if depth > MAX_DEPTH {
            return Err(format!(
                "element nested deeper than {MAX_DEPTH} levels"
            ));
        }
        let mut attrs = Vec::new();
        for ((ns, name), value) in el.attrs().iter() {
            let ns = ns.as_str();
            if ns.is_empty() {
                attrs.push(json!([name.as_str(), value]));
            } else {
                attrs.push(json!([ns, name.as_str(), value]));
            }
        }
        let mut body = String::new();
        // Borrowed, never cloned: a clone here is a deep copy of the whole
        // subtree, and with one alive per ancestor while the recursion is
        // below it the cost is depth × width -- for a stanza built to the
        // reader's caps (100 levels, 65,536 elements) millions of elements
        // and seconds of `axs_poll` on the host's thread (H1, 2026-09-25).
        // The map below is assembled by hand for the same reason: `json!`
        // takes an expression through `to_value`, which for a `Value`
        // rebuilds the whole tree, once more per level.
        let mut children: Vec<(&Element, String)> = Vec::new();
        for node in el.nodes() {
            match node {
                Node::Text(t) => match children.last_mut() {
                    None => body.push_str(t),
                    Some((_, tail)) => tail.push_str(t),
                },
                Node::Element(c) => children.push((c, String::new())),
            }
        }
        let children = children
            .into_iter()
            .map(|(c, t)| convert(c, t, depth + 1))
            .collect::<Result<Vec<_>, _>>()?;
        let mut tree = serde_json::Map::new();
        tree.insert("tag".to_owned(), Value::String(el.name().to_owned()));
        tree.insert("ns".to_owned(), Value::String(el.ns()));
        tree.insert("attrs".to_owned(), Value::Array(attrs));
        tree.insert("body".to_owned(), Value::String(body));
        tree.insert("tail".to_owned(), Value::String(tail));
        tree.insert("children".to_owned(), Value::Array(children));
        Ok(Value::Object(tree))
    }
    convert(el, String::new(), 1)
}

/// A character XML 1.0 can carry (production [2], `Char`). Anything else --
/// U+0001 say -- has no escape and no place on the wire; minidom's builder
/// accepts it and its encoder then panics the transport thread, so it is
/// refused here instead.
fn xml_char(c: char) -> bool {
    matches!(c, '\u{9}' | '\u{A}' | '\u{D}' | '\u{20}'..='\u{D7FF}' | '\u{E000}'..='\u{FFFD}' | '\u{10000}'..='\u{10FFFF}')
}

fn check_text(what: &str, s: &str) -> Result<(), String> {
    match s.chars().find(|c| !xml_char(*c)) {
        None => Ok(()),
        Some(c) => Err(format!("{what} contains U+{:04X}, which XML cannot carry", c as u32)),
    }
}

/// Tree → element. An empty `ns` inherits `parent_ns`.
///
/// Refuses, rather than building, anything the XML writer could not
/// serialise: an element or attribute name that is not an `NcName`, or text
/// (body, tail, attribute value) holding a character outside XML's `Char`,
/// or a namespace declaration in the shape of an attribute (`xmlns`, one in
/// [`NS_XMLNS`]) or an element in that namespace, which the writer would
/// serialise as XML no parser reads. And, before descending, a tree nested past [`MAX_DEPTH`] or
/// holding more elements than the stream reader would read (65,536): the
/// element built here is written and dropped recursively, so the depth of
/// what is built is the depth of a stack somewhere later.
pub fn json_to_element(v: &Value, parent_ns: &str) -> Result<Element, String> {
    let mut elements = 0usize;
    json_to_element_at(v, parent_ns, 1, &mut elements)
}

fn json_to_element_at(
    v: &Value,
    parent_ns: &str,
    depth: usize,
    elements: &mut usize,
) -> Result<Element, String> {
    if depth > MAX_DEPTH {
        return Err(format!("tree nested deeper than {MAX_DEPTH} levels"));
    }
    *elements += 1;
    if *elements > tacky_xmpp::xmlstream::MAX_ELEMENTS {
        return Err(format!(
            "tree holds more than {} elements",
            tacky_xmpp::xmlstream::MAX_ELEMENTS
        ));
    }
    let obj = v.as_object().ok_or("node is not an object")?;
    let tag = obj
        .get("tag")
        .and_then(Value::as_str)
        .filter(|t| !t.is_empty())
        .ok_or("node has no tag")?;
    if rxml::NcName::try_from(tag.to_owned()).is_err() {
        return Err(format!("bad element name {tag:?}"));
    }
    let ns = match obj.get("ns").and_then(Value::as_str) {
        Some(ns) if !ns.is_empty() => ns,
        _ => parent_ns,
    };
    check_text("namespace", ns)?;
    // Built, it would be written as `<xmlns:a/>`, which no parser reads.
    if ns == NS_XMLNS {
        return Err(format!("element {tag} is in the xmlns namespace: {DECLARED_BY_NS}"));
    }
    let mut b = Element::builder(tag, ns);
    if let Some(attrs) = obj.get("attrs") {
        let attrs = attrs.as_array().ok_or("attrs is not an array")?;
        for a in attrs {
            let parts = a.as_array().ok_or("attribute is not an array")?;
            let strs: Vec<&str> = parts.iter().map(|p| p.as_str().unwrap_or("")).collect();
            match strs.as_slice() {
                [name, value] => {
                    let n = rxml::NcName::try_from((*name).to_owned())
                        .map_err(|_| format!("bad attribute name {name:?}"))?;
                    // Written beside the element's own declaration: a
                    // repeated attribute, not well-formed.
                    if *name == "xmlns" {
                        return Err(format!("attribute xmlns: {DECLARED_BY_NS}"));
                    }
                    check_text(&format!("attribute {name}"), value)?;
                    b = b.attr(n, *value);
                }
                [ans, name, value] => {
                    let n = rxml::NcName::try_from((*name).to_owned())
                        .map_err(|_| format!("bad attribute name {name:?}"))?;
                    // Written as it stands, beside the prefixes the writer
                    // generates, which it can repeat (`xmlns:tns0` twice).
                    if *ans == NS_XMLNS {
                        return Err(format!("attribute xmlns:{name}: {DECLARED_BY_NS}"));
                    }
                    check_text(&format!("attribute {name}"), value)?;
                    check_text("attribute namespace", ans)?;
                    let ans_owned: rxml::Namespace<'static> = if *ans == NS_XML {
                        rxml::Namespace::XML
                    } else {
                        rxml::Namespace::from((*ans).to_owned())
                    };
                    b = b.attr_ns(ans_owned, n, *value);
                }
                _ => return Err("attribute is not [name, value] or [ns, name, value]".into()),
            }
        }
    }
    if let Some(body) = obj.get("body").and_then(Value::as_str) {
        check_text("text", body)?;
        if !body.is_empty() {
            b = b.append(Node::Text(body.to_owned()));
        }
    }
    if let Some(children) = obj.get("children") {
        let children = children.as_array().ok_or("children is not an array")?;
        for c in children {
            let child = json_to_element_at(c, ns, depth + 1, elements)?;
            let tail = c
                .as_object()
                .and_then(|o| o.get("tail"))
                .and_then(Value::as_str)
                .unwrap_or("");
            check_text("text", tail)?;
            b = b.append(Node::Element(child));
            if !tail.is_empty() {
                b = b.append(Node::Text(tail.to_owned()));
            }
        }
    }
    Ok(b.build())
}
