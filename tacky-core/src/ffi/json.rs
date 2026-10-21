//! JSON text as a view: tacky_core.h's `tacky_json_*`.
//!
//! What a host reads as JSON (an OAuth discovery document, a request on the
//! wire, a backup file) is parsed here by serde_json and handed out as a
//! tree of plain C structs, `tacky_json_node_t`, the way
//! [`crate::ffi::xml`] hands out an element: the host builds its own values
//! from the tree and needs no parser of its own. Writing JSON stays the
//! host's (quoting a string is all it takes; the Tcl binding does it in C).
//!
//! The tree keeps what serde_json's `Value` would not: the members of an
//! object in document order, a repeated key repeated. A number is its text:
//! an integer as it was written (when it fits i64 or u64), any other number
//! as the shortest text that reads back as the same f64. Nesting is serde_json's
//! limit, 128 levels; past it the parse is refused. A `\u` escape of a lone
//! surrogate (what JavaScript's JSON.stringify writes for a string cut inside
//! a pair) reads as U+FFFD, as a browser's JSON.parse would show it, where
//! serde_json alone would refuse the text.
//!
//! The codes are the stream's ([`crate::ffi::err`]): a NULL, bytes that are
//! not UTF-8, or text that is not one JSON value (whitespace may surround
//! it) is `TACKY_STREAM_E_ARG`, the message saying where. A parsed document
//! holds its strings until `tacky_json_free`, which zeroes them. Every
//! function may be called from any thread.

use std::ffi::c_int;
use std::fmt;
use std::ptr;

use serde::de::{DeserializeSeed, Deserializer, MapAccess, SeqAccess, Visitor};

use crate::ffi::err::{TACKY_STREAM_E_ARG, TACKY_STREAM_OK, fail, guard, guard_unit};
use crate::view::tacky_str_t;

/// `null`.
pub const TACKY_JSON_NULL: u32 = 0;
/// `false`.
pub const TACKY_JSON_FALSE: u32 = 1;
/// `true`.
pub const TACKY_JSON_TRUE: u32 = 2;
/// A number; `text` is it.
pub const TACKY_JSON_NUMBER: u32 = 3;
/// A string; `text` is it, unescaped.
pub const TACKY_JSON_STRING: u32 = 4;
/// An array; `children` are its elements.
pub const TACKY_JSON_ARRAY: u32 = 5;
/// An object; `children` are its members' values, each with its `key`.
pub const TACKY_JSON_OBJECT: u32 = 6;

/// One value of the tree.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
#[allow(non_camel_case_types)]
pub struct tacky_json_node_t {
    /// One of the `TACKY_JSON_*` kinds.
    pub kind: u32,
    /// The member's name when the parent is an object; "" otherwise.
    pub key: tacky_str_t,
    /// A number's or a string's text; "" otherwise.
    pub text: tacky_str_t,
    /// An array's elements or an object's members, contiguous, in document
    /// order; NULL when `n_children` is 0.
    pub children: *const tacky_json_node_t,
    /// How many.
    pub n_children: usize,
}

/// A parsed value as serde hands it over, before it is laid out flat.
enum Tree {
    Null,
    Bool(bool),
    Number(String),
    Str(String),
    Array(Vec<Tree>),
    Object(Vec<(String, Tree)>),
}

struct TreeSeed;

impl<'de> DeserializeSeed<'de> for TreeSeed {
    type Value = Tree;
    fn deserialize<D: Deserializer<'de>>(self, d: D) -> Result<Tree, D::Error> {
        d.deserialize_any(TreeVisitor)
    }
}

struct TreeVisitor;

/// The text of a number that is not an integer: plain digits in the range
/// people write that way, an exponent outside it, both reading back as `v`.
fn float_text(v: f64) -> String {
    let a = v.abs();
    if a == 0.0 || (1e-5..1e16).contains(&a) { format!("{v}") } else { format!("{v:e}") }
}

impl<'de> Visitor<'de> for TreeVisitor {
    type Value = Tree;

    fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("a JSON value")
    }
    fn visit_unit<E>(self) -> Result<Tree, E> {
        Ok(Tree::Null)
    }
    fn visit_bool<E>(self, v: bool) -> Result<Tree, E> {
        Ok(Tree::Bool(v))
    }
    fn visit_i64<E>(self, v: i64) -> Result<Tree, E> {
        Ok(Tree::Number(v.to_string()))
    }
    fn visit_u64<E>(self, v: u64) -> Result<Tree, E> {
        Ok(Tree::Number(v.to_string()))
    }
    fn visit_f64<E: serde::de::Error>(self, v: f64) -> Result<Tree, E> {
        if !v.is_finite() {
            return Err(E::custom("number out of range"));
        }
        Ok(Tree::Number(float_text(v)))
    }
    fn visit_str<E>(self, v: &str) -> Result<Tree, E> {
        Ok(Tree::Str(v.to_owned()))
    }
    fn visit_string<E>(self, v: String) -> Result<Tree, E> {
        Ok(Tree::Str(v))
    }
    fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Tree, A::Error> {
        let mut items = Vec::new();
        while let Some(t) = seq.next_element_seed(TreeSeed)? {
            items.push(t);
        }
        Ok(Tree::Array(items))
    }
    fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Tree, A::Error> {
        let mut members = Vec::new();
        while let Some(k) = map.next_key::<String>()? {
            let v = map.next_value_seed(TreeSeed)?;
            members.push((k, v));
        }
        Ok(Tree::Object(members))
    }
}

/// `text` with every `\u` escape of a lone surrogate inside a string made
/// `\ufffd`; borrowed when there is none. A pair (a high surrogate's escape
/// followed at once by a low one's) is left to serde_json.
fn mend_surrogates(text: &str) -> std::borrow::Cow<'_, str> {
    let b = text.as_bytes();
    let hex4 = |i: usize| -> Option<u32> {
        let s = b.get(i..i + 4)?;
        u32::from_str_radix(std::str::from_utf8(s).ok()?, 16).ok()
    };
    // The escape \uXXXX at i, its value.
    let esc = |i: usize| -> Option<u32> { if b.get(i) == Some(&b'\\') && b.get(i + 1) == Some(&b'u') { hex4(i + 2) } else { None } };
    let mut out: Option<String> = None;
    let mut done = 0usize;
    let mut in_string = false;
    let mut i = 0usize;
    while i < b.len() {
        match b[i] {
            b'"' => {
                in_string = !in_string;
                i += 1;
            }
            b'\\' if in_string => {
                let Some(u) = esc(i) else {
                    i += 2;
                    continue;
                };
                let paired = (0xD800..0xDC00).contains(&u) && esc(i + 6).is_some_and(|l| (0xDC00..0xE000).contains(&l));
                if paired {
                    i += 12;
                } else if (0xD800..0xE000).contains(&u) {
                    let o = out.get_or_insert_with(|| String::with_capacity(text.len()));
                    o.push_str(&text[done..i]);
                    o.push_str("\\ufffd");
                    i += 6;
                    done = i;
                } else {
                    i += 6;
                }
            }
            _ => i += 1,
        }
    }
    match out {
        Some(mut o) => {
            o.push_str(&text[done..]);
            std::borrow::Cow::Owned(o)
        }
        None => std::borrow::Cow::Borrowed(text),
    }
}

/// Parse `text` into a [`Tree`]: exactly one value, whitespace around it.
fn parse_tree(text: &str) -> Result<Tree, String> {
    let text = mend_surrogates(text);
    let mut de = serde_json::Deserializer::from_str(&text);
    let tree = TreeSeed.deserialize(&mut de).map_err(|e| e.to_string())?;
    de.end().map_err(|e| e.to_string())?;
    Ok(tree)
}

/// One parsed value: the flat node array (the root first, every node's
/// children contiguous) and the strings the nodes point into.
#[allow(non_camel_case_types)]
#[derive(Debug)]
pub struct tacky_json_doc {
    nodes: Vec<tacky_json_node_t>,
    strings: Vec<String>,
}

// SAFETY: the pointers in `nodes` point into `nodes` and `strings`, owned by
// the document and never mutated after it is built.
unsafe impl Send for tacky_json_doc {}
unsafe impl Sync for tacky_json_doc {}

impl tacky_json_doc {
    /// Lay `root` out flat, breadth first, so that each node's children are
    /// one run of the array.
    fn build(root: Tree) -> tacky_json_doc {
        // First pass: the nodes with their kinds and texts, the children as
        // (first index, count); the pointers are set once the array is final.
        let mut nodes: Vec<tacky_json_node_t> = Vec::new();
        let mut strings: Vec<String> = Vec::new();
        let mut runs: Vec<(usize, usize)> = Vec::new();
        let mut queue: std::collections::VecDeque<(Option<String>, Tree)> = std::collections::VecDeque::new();
        queue.push_back((None, root));
        let blank = tacky_json_node_t {
            kind: TACKY_JSON_NULL,
            key: tacky_str_t::EMPTY,
            text: tacky_str_t::EMPTY,
            children: ptr::null(),
            n_children: 0,
        };
        // Every queued tree gets the next index, so a parent's children,
        // queued together, get consecutive ones.
        let mut next = 1usize;
        while let Some((key, tree)) = queue.pop_front() {
            let mut node = blank;
            if let Some(k) = key {
                node.key = tacky_str_t::of(&k);
                strings.push(k);
            }
            let mut run = (0, 0);
            match tree {
                Tree::Null => {}
                Tree::Bool(b) => node.kind = if b { TACKY_JSON_TRUE } else { TACKY_JSON_FALSE },
                Tree::Number(s) => {
                    node.kind = TACKY_JSON_NUMBER;
                    node.text = tacky_str_t::of(&s);
                    strings.push(s);
                }
                Tree::Str(s) => {
                    node.kind = TACKY_JSON_STRING;
                    node.text = tacky_str_t::of(&s);
                    strings.push(s);
                }
                Tree::Array(items) => {
                    node.kind = TACKY_JSON_ARRAY;
                    run = (next, items.len());
                    next += items.len();
                    queue.extend(items.into_iter().map(|t| (None, t)));
                }
                Tree::Object(members) => {
                    node.kind = TACKY_JSON_OBJECT;
                    run = (next, members.len());
                    next += members.len();
                    queue.extend(members.into_iter().map(|(k, t)| (Some(k), t)));
                }
            }
            nodes.push(node);
            runs.push(run);
        }
        // A String's bytes stay where they are when the String moves, so the
        // views taken above are still good.
        let base = nodes.as_ptr();
        for (node, (first, count)) in nodes.iter_mut().zip(runs) {
            if count > 0 {
                // SAFETY: first + count <= nodes.len(), by construction.
                node.children = unsafe { base.add(first) };
                node.n_children = count;
            }
        }
        tacky_json_doc { nodes, strings }
    }

    fn root(&self) -> *const tacky_json_node_t {
        self.nodes.as_ptr()
    }
}

impl Drop for tacky_json_doc {
    fn drop(&mut self) {
        for s in &mut self.strings {
            // SAFETY: zeros are valid UTF-8, and the String is dropped next.
            crate::view::wipe(unsafe { s.as_mut_vec() });
        }
    }
}

/// Parse exactly one JSON value from `len` bytes of UTF-8 at `text` into
/// `*out`, freed with [`tacky_json_free`]; `*out` is NULL on failure.
///
/// # Safety
///
/// `text` readable for `len` bytes; `out` valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_json_parse(text: *const u8, len: usize, out: *mut *mut tacky_json_doc) -> c_int {
    guard(|| {
        if out.is_null() {
            return fail(TACKY_STREAM_E_ARG, "null pointer");
        }
        // SAFETY: valid per contract.
        unsafe { *out = ptr::null_mut() };
        if text.is_null() {
            return fail(TACKY_STREAM_E_ARG, "null pointer");
        }
        // SAFETY: per contract.
        let bytes = unsafe { std::slice::from_raw_parts(text, len) };
        let s = match std::str::from_utf8(bytes) {
            Ok(s) => s,
            Err(e) => return fail(TACKY_STREAM_E_ARG, format!("not utf-8: {e}")),
        };
        match parse_tree(s) {
            Ok(tree) => {
                let doc = tacky_json_doc::build(tree);
                // SAFETY: valid per contract.
                unsafe { *out = Box::into_raw(Box::new(doc)) };
                TACKY_STREAM_OK
            }
            Err(m) => fail(TACKY_STREAM_E_ARG, format!("json: {m}")),
        }
    })
}

/// The parsed value, valid until [`tacky_json_free`]; NULL for NULL.
///
/// # Safety
///
/// `d` NULL or a live document.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_json_root(d: *const tacky_json_doc) -> *const tacky_json_node_t {
    if d.is_null() {
        return ptr::null();
    }
    // SAFETY: live per contract.
    unsafe { &*d }.root()
}

/// Zero and free a parsed document; NULL is ignored.
///
/// # Safety
///
/// `d` NULL or a live document, freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_json_free(d: *mut tacky_json_doc) {
    guard_unit(|| {
        if !d.is_null() {
            // SAFETY: from `tacky_json_parse`, freed once per contract.
            drop(unsafe { Box::from_raw(d) });
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The tree back as compact text, for comparing.
    fn show(n: &tacky_json_node_t) -> String {
        // SAFETY: the views of a live document.
        let s = |t: tacky_str_t| unsafe { t.as_str("t") }.unwrap().to_owned();
        let kids = || -> Vec<&tacky_json_node_t> {
            if n.n_children == 0 {
                return Vec::new();
            }
            // SAFETY: as laid out by build.
            unsafe { std::slice::from_raw_parts(n.children, n.n_children) }.iter().collect()
        };
        match n.kind {
            TACKY_JSON_NULL => "null".into(),
            TACKY_JSON_FALSE => "false".into(),
            TACKY_JSON_TRUE => "true".into(),
            TACKY_JSON_NUMBER => s(n.text),
            TACKY_JSON_STRING => format!("{:?}", s(n.text)),
            TACKY_JSON_ARRAY => format!("[{}]", kids().iter().map(|c| show(c)).collect::<Vec<_>>().join(",")),
            k => {
                assert_eq!(k, TACKY_JSON_OBJECT);
                format!("{{{}}}", kids().iter().map(|c| format!("{:?}:{}", s(c.key), show(c))).collect::<Vec<_>>().join(","))
            }
        }
    }

    fn parse(text: &str) -> Result<String, String> {
        let mut doc = ptr::null_mut();
        // SAFETY: a live slice and a valid out pointer.
        let rc = unsafe { tacky_json_parse(text.as_ptr(), text.len(), &mut doc) };
        if rc != TACKY_STREAM_OK {
            assert!(doc.is_null());
            // SAFETY: the slot is NUL-terminated.
            return Err(unsafe { std::ffi::CStr::from_ptr(crate::ffi::last_error()) }.to_string_lossy().into_owned());
        }
        // SAFETY: just parsed.
        let out = show(unsafe { &*tacky_json_root(doc) });
        // SAFETY: freed once.
        unsafe { tacky_json_free(doc) };
        Ok(out)
    }

    #[test]
    fn scalars() {
        assert_eq!(parse("null").unwrap(), "null");
        assert_eq!(parse(" true ").unwrap(), "true");
        assert_eq!(parse("false").unwrap(), "false");
        assert_eq!(parse("\"a\\u00e9\\n\"").unwrap(), "\"aé\\n\"");
        assert_eq!(parse("\"\"").unwrap(), "\"\"");
    }

    #[test]
    fn numbers() {
        assert_eq!(parse("-12").unwrap(), "-12");
        assert_eq!(parse("18446744073709551615").unwrap(), "18446744073709551615");
        assert_eq!(parse("-9223372036854775808").unwrap(), "-9223372036854775808");
        assert_eq!(parse("1.50").unwrap(), "1.5");
        assert_eq!(parse("0.1").unwrap(), "0.1");
        assert_eq!(parse("2.0").unwrap(), "2");
        assert_eq!(parse("1e300").unwrap(), "1e300");
        assert_eq!(parse("-2.5e-7").unwrap(), "-2.5e-7");
        assert_eq!(parse("0.0").unwrap(), "0");
        assert!(parse("1e999").is_err());
    }

    #[test]
    fn order_and_repeats_kept() {
        assert_eq!(parse(r#"{"b":1,"a":[2,{"c":null}],"b":3}"#).unwrap(), r#"{"b":1,"a":[2,{"c":null}],"b":3}"#);
        assert_eq!(parse("[[],{},[[1]]]").unwrap(), "[[],{},[[1]]]");
        assert_eq!(parse(r#"{"":""}"#).unwrap(), r#"{"":""}"#);
    }

    #[test]
    fn refused() {
        for bad in ["", " ", "[1,]", "{\"a\"}", "nul", "[1] 2", "'a'", "01", "\"\\u12\""] {
            let e = parse(bad).unwrap_err();
            assert!(e.starts_with("json: "), "{bad:?}: {e}");
        }
        // SAFETY: invalid bytes on purpose.
        let mut doc = ptr::null_mut();
        let rc = unsafe { tacky_json_parse(b"\"\xff\"".as_ptr(), 3, &mut doc) };
        assert_eq!(rc, TACKY_STREAM_E_ARG);
        // SAFETY: NULL text.
        assert_eq!(unsafe { tacky_json_parse(ptr::null(), 0, &mut doc) }, TACKY_STREAM_E_ARG);
        // SAFETY: NULL out.
        assert_eq!(unsafe { tacky_json_parse(b"1".as_ptr(), 1, ptr::null_mut()) }, TACKY_STREAM_E_ARG);
    }

    #[test]
    fn lone_surrogates_read_as_replacement() {
        assert_eq!(parse(r#""a\ud83db""#).unwrap(), "\"a\u{fffd}b\"");
        assert_eq!(parse(r#""\ude00""#).unwrap(), "\"\u{fffd}\"");
        assert_eq!(parse(r#""\ud83d\ude00""#).unwrap(), "\"\u{1f600}\"");
        assert_eq!(parse(r#""\ud83d\ud83d\ude00""#).unwrap(), "\"\u{fffd}\u{1f600}\"");
        assert_eq!(parse(r#"{"\ud800":"\\ud800"}"#).unwrap(), "{\"\u{fffd}\":\"\\\\ud800\"}");
        assert_eq!(parse(r#"["\ud83d"]"#).unwrap(), "[\"\u{fffd}\"]");
        assert!(parse(r#""\ud83d"#).unwrap_err().starts_with("json: "));
    }

    #[test]
    fn depth_limit() {
        let ok = format!("{}{}", "[".repeat(100), "]".repeat(100));
        assert!(parse(&ok).is_ok());
        let deep = format!("{}{}", "[".repeat(200), "]".repeat(200));
        assert!(parse(&deep).unwrap_err().contains("recursion limit"));
    }

    /// What serde_json never hands the visitor, through serde's own
    /// deserializers: an owned string, a number that is not finite, a type
    /// JSON has not.
    #[test]
    fn the_visitor_takes_owned_text_and_refuses_what_json_cannot_say() {
        use serde::de::DeserializeSeed;
        use serde::de::value::{BytesDeserializer, Error, F64Deserializer, StringDeserializer};
        let t = TreeSeed.deserialize(StringDeserializer::<Error>::new("x".to_owned())).unwrap();
        assert!(matches!(t, Tree::Str(ref v) if v == "x"));
        let e = TreeSeed.deserialize(F64Deserializer::<Error>::new(f64::INFINITY)).err().unwrap();
        assert_eq!(e.to_string(), "number out of range");
        let e = TreeSeed.deserialize(BytesDeserializer::<Error>::new(b"x")).err().unwrap();
        assert!(e.to_string().contains("a JSON value"), "{e}");
    }

    #[test]
    fn nulls_are_ignored() {
        // SAFETY: NULL is allowed.
        unsafe { tacky_json_free(ptr::null_mut()) };
        // SAFETY: NULL is allowed.
        assert!(unsafe { tacky_json_root(ptr::null()) }.is_null());
    }
}
