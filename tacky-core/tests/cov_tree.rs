//! Tree attributes the stanza tests of tests/xmpp.rs do not use: a
//! namespaced attribute other than `xml:`, and an attribute of the wrong
//! arity.

use serde_json::json;
use tacky_core::tree::{element_to_json, json_to_element};

#[test]
fn a_namespaced_attribute_round_trips_as_a_triple() {
    let tree = json!({"tag": "x", "ns": "urn:a", "attrs": [["urn:b", "k", "v"], ["plain", "p"]]});
    let el = json_to_element(&tree, "jabber:client").unwrap();
    let back = element_to_json(&el).unwrap();
    let attrs = back["attrs"].as_array().unwrap();
    assert!(attrs.contains(&json!(["urn:b", "k", "v"])), "{attrs:?}");
    assert!(attrs.contains(&json!(["plain", "p"])), "{attrs:?}");
}

#[test]
fn an_attribute_of_one_or_four_parts_is_refused() {
    for bad in [json!([["only"]]), json!([["a", "b", "c", "d"]])] {
        let tree = json!({"tag": "x", "attrs": bad});
        assert_eq!(
            json_to_element(&tree, "jabber:client").unwrap_err(),
            "attribute is not [name, value] or [ns, name, value]"
        );
    }
}

/// A namespace declaration is the node's `ns`, never an attribute: an
/// `xmlns` attribute, one in the xmlns namespace or an element in it was
/// built, and minidom then wrote XML no parser accepts -- `<a xmlns='urn:x'
/// xmlns='urn:y'/>`, a second `xmlns:tns0` beside the prefix it generates,
/// `<xmlns:a/>` -- which axs_write_element answered as a success and the
/// stream would have sent for the server to close it over.
#[test]
fn a_namespace_declaration_smuggled_in_as_an_attribute_is_refused() {
    const XMLNS: &str = "http://www.w3.org/2000/xmlns/";
    for (tree, want) in [
        (json!({"tag": "a", "ns": "urn:x", "attrs": [["xmlns", "urn:y"]]}), "attribute xmlns"),
        (json!({"tag": "a", "ns": "urn:x", "attrs": [[XMLNS, "tns0", "urn:y"], ["urn:q", "k", "1"]]}), "attribute xmlns:tns0"),
        (json!({"tag": "a", "ns": "urn:x", "children": [{"tag": "b", "attrs": [[XMLNS, "p", "urn:y"]]}]}), "attribute xmlns:p"),
        (json!({"tag": "a", "ns": XMLNS}), "element a"),
    ] {
        let e = json_to_element(&tree, "jabber:client").expect_err(&tree.to_string());
        assert!(e.starts_with(want) && e.contains("a namespace is declared by a node's ns"), "{tree}: {e}");
    }
    // What stays legal: an attribute merely named like one in another
    // namespace, and xml:lang.
    let tree = json!({"tag": "a", "ns": "urn:x", "attrs": [["urn:q", "xmlns", "1"], ["http://www.w3.org/XML/1998/namespace", "lang", "en"]]});
    let el = json_to_element(&tree, "jabber:client").unwrap();
    let back = element_to_json(&el).unwrap();
    assert!(back["attrs"].as_array().unwrap().contains(&json!(["urn:q", "xmlns", "1"])), "{back}");
}
