//! Frames through the generated Rust bindings: lenient reading, arguments as
//! hosts send them, enums, events and the method table.
use serde_json::json;
use tacky_api_rust_test::api::*;

fn schema() -> serde_json::Value {
    let path = std::env::var("TACKY_SCHEMA").expect("TACKY_SCHEMA");
    serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
}

#[test]
fn every_public_method_of_the_schema_is_in_the_table_with_its_kind() {
    let s = schema();
    let mut want = Vec::new();
    for (m, module) in s["modules"].as_object().unwrap() {
        if let Some(methods) = module["methods"].as_object() {
            for (name, meth) in methods {
                if meth["internal"].as_bool() == Some(true) {
                    continue;
                }
                let kind = if meth["kind"] == "request" { MethodKind::Request } else { MethodKind::Notify };
                want.push((m.clone(), name.clone(), kind));
            }
        }
    }
    want.sort_by(|a, b| (&a.0, &a.1).cmp(&(&b.0, &b.1)));
    let got: Vec<_> = METHODS.iter().map(|(m, n, k)| (m.to_string(), n.to_string(), *k)).collect();
    assert_eq!(got, want);
}

#[test]
fn every_event_of_the_schema_decodes_as_its_own_variant() {
    let s = schema();
    let mut n = 0;
    for (m, module) in s["modules"].as_object().unwrap() {
        if let Some(events) = module["events"].as_object() {
            for name in events.keys() {
                let ev = TackyEvent::decode(m, name, &json!({}));
                assert!(!matches!(ev, TackyEvent::Other { .. }), "{m} {name}");
                assert_eq!((ev.module(), ev.name()), (m.as_str(), name.as_str()));
                n += 1;
            }
        }
    }
    assert!(n > 100);
    let other = TackyEvent::decode("nosuch", "Thing", &json!({"a": 1}));
    assert_eq!(other, TackyEvent::Other { module: "nosuch".into(), name: "Thing".into(), args: json!({"a": 1}) });
}

#[test]
fn a_request_carries_its_module_method_and_arguments_with_bools_as_numbers() {
    let a = AccountXmlConsoleArgs { acc: "a@b".into(), enabled: true };
    assert_eq!(<AccountXmlConsoleArgs as TackyMethod>::MODULE, "account");
    assert_eq!(<AccountXmlConsoleArgs as TackyMethod>::METHOD, "xml_console");
    assert_eq!(<AccountXmlConsoleArgs as TackyMethod>::KIND, MethodKind::Request);
    assert_eq!(serde_json::Value::Object(a.args()), json!({"acc": "a@b", "enabled": 1}));
    // An optional argument left out is not sent; the reply type is the schema's.
    let b = MessageRawXmlArgs { acc: "a@b".into(), chat: "c@d".into(), ..Default::default() };
    assert_eq!(serde_json::Value::Object(b.args()), json!({"acc": "a@b", "chat": "c@d"}));
    let c = MessageRawXmlArgs { id: Some("r1".into()), ..b };
    assert_eq!(c.args()["id"], json!("r1"));
    let reply: <MessageRawXmlArgs as TackyMethod>::Reply = Wire::from_wire(&json!("<message/>"));
    assert_eq!(reply, "<message/>");
}

#[test]
fn a_reply_reads_leniently_numbers_as_strings_and_missing_fields_empty() {
    let e = AccountXmlConsoleEvent::from_wire(&json!({"acc": "a@b", "dir": "in", "bytes": "12"}));
    assert_eq!((e.bytes, e.ts, e.xml.as_str()), (12, 0, ""));
    let bytes: i64 = Wire::from_wire(&json!("12"));
    assert_eq!(bytes, 12);
    let f: f64 = Wire::from_wire(&json!("1.5"));
    assert_eq!(f, 1.5);
    let b: bool = Wire::from_wire(&json!("true"));
    assert!(b);
    let b0: bool = Wire::from_wire(&json!(0));
    assert!(!b0);
    let s: String = Wire::from_wire(&json!(42));
    assert_eq!(s, "42");
    let l: Vec<String> = Wire::from_wire(&json!(""));
    assert!(l.is_empty());
}

#[test]
fn an_open_object_keeps_the_fields_it_does_not_name_and_writes_them_back() {
    let m = Message::from_wire(&json!({"id": "r1", "body": "hi", "novel_field": "kept"}));
    assert_eq!(m.id.as_deref(), Some("r1"));
    assert_eq!(m.extra.get("novel_field"), Some(&json!("kept")));
    let back = m.to_wire();
    assert_eq!(back["novel_field"], json!("kept"));
    assert_eq!(back["id"], json!("r1"));
    // serde goes through the same reading.
    let m2: Message = serde_json::from_value(back.clone()).unwrap();
    assert_eq!(m2, m);
    assert_eq!(serde_json::to_value(&m2).unwrap(), back);
}

#[test]
fn a_closed_enum_reads_an_unknown_word_as_its_first_and_an_open_one_keeps_it() {
    assert_eq!(ConnState::from_wire(&json!("connected")), ConnState::Connected);
    assert_eq!(ConnState::from_wire(&json!("nonsense")), ConnState::KNOWN[0]);
    assert_eq!(ConnState::Connected.to_wire(), json!("connected"));
    assert_eq!(StorageStatus::from_wire(&json!("pending-encrypt")), StorageStatus::PendingEncrypt);
    let o = StorageStatus::from_wire(&json!("brand-new"));
    assert_eq!(o, StorageStatus::Other("brand-new".into()));
    assert_eq!(o.to_wire(), json!("brand-new"));
}

#[test]
fn a_frame_event_decodes_into_its_typed_arguments() {
    let ev = TackyEvent::decode("account", "XmlConsole", &json!({"acc": "a@b", "dir": "out", "xml": "<iq/>"}));
    match ev {
        TackyEvent::AccountXmlConsole(e) => {
            assert_eq!(<AccountXmlConsoleEvent as TackyEventArgs>::NAME, "XmlConsole");
            assert_eq!(e.to_wire()["xml"], json!("<iq/>"));
        }
        other => panic!("{other:?}"),
    }
}
