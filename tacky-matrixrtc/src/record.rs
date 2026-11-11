//! The records the C ABI hands out: the session's events and the key
//! policy's actions, each a small tree of dictionaries, lists, text, bytes
//! and integers in one self-describing byte string, so a binding turns any
//! of them into its own values without knowing what each event holds.
//!
//! A value is one tag byte and what it says:
//!
//! | tag | value |
//! |---|---|
//! | `s` | text: a u32 length (little-endian), then that many bytes of UTF-8 |
//! | `b` | bytes: a u32 length, then the bytes |
//! | `i` | an integer: 8 bytes, a little-endian i64 |
//! | `l` | a list: a u32 count, then that many values |
//! | `d` | a dictionary: a u32 count, then that many pairs of a key (a u32 length and UTF-8, no tag) and a value |
//!
//! A record is one value, always a dictionary whose `type` key names it.

/// One value of a record.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Value {
    /// Text.
    Str(String),
    /// Bytes.
    Bytes(Vec<u8>),
    /// An integer.
    Int(i64),
    /// A list.
    List(Vec<Value>),
    /// A dictionary, its keys in the order they were written.
    Dict(Vec<(String, Value)>),
}

impl Value {
    /// Text from anything that is text.
    pub fn str(s: impl Into<String>) -> Value {
        Value::Str(s.into())
    }

    /// A boolean, as the integer 0 or 1.
    pub fn bool(b: bool) -> Value {
        Value::Int(i64::from(b))
    }

    /// The value at `key` of a dictionary.
    pub fn get(&self, key: &str) -> Option<&Value> {
        match self {
            Value::Dict(pairs) => pairs.iter().find(|(k, _)| k == key).map(|(_, v)| v),
            _ => None,
        }
    }

    /// The text of a [`Value::Str`].
    pub fn as_str(&self) -> Option<&str> {
        match self {
            Value::Str(s) => Some(s),
            _ => None,
        }
    }

    /// The integer of a [`Value::Int`].
    pub fn as_int(&self) -> Option<i64> {
        match self {
            Value::Int(i) => Some(*i),
            _ => None,
        }
    }

    /// The items of a [`Value::List`].
    pub fn as_list(&self) -> Option<&[Value]> {
        match self {
            Value::List(l) => Some(l),
            _ => None,
        }
    }

    /// The bytes of a [`Value::Bytes`].
    pub fn as_bytes(&self) -> Option<&[u8]> {
        match self {
            Value::Bytes(b) => Some(b),
            _ => None,
        }
    }

    /// The value in the record format.
    pub fn encode(&self) -> Vec<u8> {
        let mut out = Vec::new();
        self.write(&mut out);
        out
    }

    fn write(&self, out: &mut Vec<u8>) {
        match self {
            Value::Str(s) => {
                out.push(b's');
                put_bytes(out, s.as_bytes());
            }
            Value::Bytes(b) => {
                out.push(b'b');
                put_bytes(out, b);
            }
            Value::Int(i) => {
                out.push(b'i');
                out.extend_from_slice(&i.to_le_bytes());
            }
            Value::List(items) => {
                out.push(b'l');
                put_len(out, items.len());
                for v in items {
                    v.write(out);
                }
            }
            Value::Dict(pairs) => {
                out.push(b'd');
                put_len(out, pairs.len());
                for (k, v) in pairs {
                    put_bytes(out, k.as_bytes());
                    v.write(out);
                }
            }
        }
    }

    /// A value read back from the record format; `None` for bytes that are
    /// not exactly one value. Nesting is bounded (64 levels).
    pub fn decode(bytes: &[u8]) -> Option<Value> {
        let mut r = bytes;
        let v = read(&mut r, 0)?;
        r.is_empty().then_some(v)
    }
}

fn put_len(out: &mut Vec<u8>, n: usize) {
    // Every length here is of a frame, an SDP or a list from one WebSocket
    // message, far below 4 GiB; saturating keeps the writer total.
    out.extend_from_slice(&u32::try_from(n).unwrap_or(u32::MAX).to_le_bytes());
}

fn put_bytes(out: &mut Vec<u8>, b: &[u8]) {
    put_len(out, b.len());
    out.extend_from_slice(b);
}

fn take<'a>(r: &mut &'a [u8], n: usize) -> Option<&'a [u8]> {
    if r.len() < n {
        return None;
    }
    let (head, tail) = r.split_at(n);
    *r = tail;
    Some(head)
}

fn len(r: &mut &[u8]) -> Option<usize> {
    let b: [u8; 4] = take(r, 4)?.try_into().ok()?;
    usize::try_from(u32::from_le_bytes(b)).ok()
}

fn read(r: &mut &[u8], depth: usize) -> Option<Value> {
    if depth > 64 {
        return None;
    }
    let tag = *take(r, 1)?.first()?;
    Some(match tag {
        b's' => {
            let n = len(r)?;
            Value::Str(String::from_utf8(take(r, n)?.to_vec()).ok()?)
        }
        b'b' => {
            let n = len(r)?;
            Value::Bytes(take(r, n)?.to_vec())
        }
        b'i' => Value::Int(i64::from_le_bytes(take(r, 8)?.try_into().ok()?)),
        b'l' => {
            let n = len(r)?;
            let mut items = Vec::new();
            for _ in 0..n {
                items.push(read(r, depth + 1)?);
            }
            Value::List(items)
        }
        b'd' => {
            let n = len(r)?;
            let mut pairs = Vec::new();
            for _ in 0..n {
                let k = len(r)?;
                let key = String::from_utf8(take(r, k)?.to_vec()).ok()?;
                pairs.push((key, read(r, depth + 1)?));
            }
            Value::Dict(pairs)
        }
        _ => return None,
    })
}

/// A dictionary record: `type` first, then `fields`.
pub fn record(kind: &str, fields: Vec<(&str, Value)>) -> Value {
    let mut pairs = vec![("type".to_string(), Value::str(kind))];
    pairs.extend(fields.into_iter().map(|(k, v)| (k.to_string(), v)));
    Value::Dict(pairs)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn values_round_trip() {
        let v = record(
            "joined",
            vec![
                ("sid", Value::str("PA_1")),
                ("trailer", Value::Bytes(vec![0, 1, 255])),
                ("n", Value::Int(-5)),
                ("ok", Value::bool(true)),
                ("list", Value::List(vec![Value::Int(1), Value::Dict(vec![])])),
            ],
        );
        let bytes = v.encode();
        assert_eq!(Value::decode(&bytes), Some(v.clone()));
        assert_eq!(v.get("sid").and_then(Value::as_str), Some("PA_1"));
        assert_eq!(v.get("n").and_then(Value::as_int), Some(-5));
        assert_eq!(v.get("trailer").and_then(Value::as_bytes), Some(&[0u8, 1, 255][..]));
        assert_eq!(v.get("list").and_then(Value::as_list).map(<[Value]>::len), Some(2));
        assert_eq!(v.get("missing"), None);
        assert_eq!(Value::Int(1).get("x"), None);
        assert_eq!(Value::Int(1).as_str(), None);
        assert_eq!(Value::str("x").as_int(), None);
        assert_eq!(Value::str("x").as_list(), None);
        assert_eq!(Value::str("x").as_bytes(), None);
        // The exact bytes of a small one, as the header documents them.
        assert_eq!(Value::str("ab").encode(), b"s\x02\x00\x00\x00ab");
        assert_eq!(Value::Int(1).encode(), b"i\x01\x00\x00\x00\x00\x00\x00\x00");
    }

    #[test]
    fn bad_records_do_not_decode() {
        for bad in [
            &b""[..],
            b"x",
            b"s\x05\x00\x00\x00ab",
            b"s\x01\x00\x00\x00\xff",
            b"i\x01",
            b"l\x01\x00\x00\x00",
            b"d\x01\x00\x00\x00\x01\x00\x00\x00k",
            b"d\x01\x00\x00\x00\x01\x00\x00\x00\xffi\x00\x00\x00\x00\x00\x00\x00\x00",
            b"i\x00\x00\x00\x00\x00\x00\x00\x00extra",
            b"s\x01\x00",
        ] {
            assert_eq!(Value::decode(bad), None, "{bad:?}");
        }
        let mut deep = Vec::new();
        for _ in 0..70 {
            deep.extend_from_slice(b"l\x01\x00\x00\x00");
        }
        deep.extend_from_slice(b"i\x00\x00\x00\x00\x00\x00\x00\x00");
        assert_eq!(Value::decode(&deep), None);
    }
}
