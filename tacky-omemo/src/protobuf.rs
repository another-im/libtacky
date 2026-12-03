//! The little of protobuf OMEMO uses: varints and length-delimited fields,
//! written and read without a schema compiler, as picomemo does.
//!
//! Six messages in the whole protocol, every field a `uint32` or `bytes`,
//! so a writer that appends fields and a parser that lists them are the
//! whole encoding. Field numbers belong to the callers ([`crate::wire`],
//! [`crate::store`], [`crate::session`]).

use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

use crate::Error;

/// The wire types in a tag's low three bits that OMEMO writes.
const VARINT: u64 = 0;
const LENGTH_DELIMITED: u64 = 2;

/// A message being written, field by field, in the order of the calls.
///
/// Stores and sessions are written with it, secrets and all, so its buffer
/// is wiped when it is dropped, and so is each smaller one it outgrows: a
/// `Vec` left to grow on its own frees its old buffers as they were.
#[derive(Debug, Default)]
pub struct Writer(Vec<u8>);

impl Writer {
    /// An empty message.
    pub fn new() -> Self {
        Self::default()
    }

    /// A varint field (wire type 0).
    pub fn uint(&mut self, field: u32, value: u64) -> &mut Self {
        self.varint(u64::from(field) << 3 | VARINT);
        self.varint(value);
        self
    }

    /// A length-delimited field (wire type 2).
    pub fn bytes(&mut self, field: u32, data: &[u8]) -> &mut Self {
        self.varint(u64::from(field) << 3 | LENGTH_DELIMITED);
        self.varint(data.len() as u64);
        self.reserve(data.len());
        self.0.extend_from_slice(data);
        self
    }

    /// Bytes as they are, with no tag: the version byte libsignal puts in
    /// front of a message.
    pub fn raw(&mut self, data: &[u8]) -> &mut Self {
        self.reserve(data.len());
        self.0.extend_from_slice(data);
        self
    }

    /// An empty message with room for `capacity` bytes, so that one whose
    /// length is known ([`uint_len`], [`bytes_len`]) is written into one
    /// buffer, none outgrown.
    pub fn with_capacity(capacity: usize) -> Self {
        Writer(Vec::with_capacity(capacity))
    }

    /// The tag and length of a length-delimited field whose `len` bytes the
    /// caller writes next, field by field: a nested message written in
    /// place, the same bytes as [`Writer::bytes`] of it written apart.
    pub fn nested(&mut self, field: u32, len: usize) -> &mut Self {
        self.varint(u64::from(field) << 3 | LENGTH_DELIMITED);
        self.varint(len as u64);
        self
    }

    /// The bytes written so far.
    pub fn len(&self) -> usize {
        self.0.len()
    }

    /// Whether nothing is written yet.
    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }

    /// The encoded message.
    pub fn finish(mut self) -> Vec<u8> {
        std::mem::take(&mut self.0)
    }

    /// The encoded message, for one that holds secrets: wiped when the
    /// caller drops it.
    pub fn finish_secret(self) -> Zeroizing<Vec<u8>> {
        Zeroizing::new(self.finish())
    }

    /// LEB128: seven bits a byte, least significant first, the high bit set
    /// on every byte but the last.
    fn varint(&mut self, mut value: u64) {
        // Its own length, not ten: a writer sized exactly is not outgrown.
        self.reserve(varint_len(value));
        while value >= 0x80 {
            self.0.push(value as u8 | 0x80);
            value >>= 7;
        }
        self.0.push(value as u8);
    }

    /// Room for `additional` bytes more, in a new buffer when the one there
    /// is too small; the old one is wiped before it is freed.
    fn reserve(&mut self, additional: usize) {
        if self.0.capacity() - self.0.len() >= additional {
            return;
        }
        let wanted = (self.0.len() + additional).max(self.0.capacity() * 2).max(64);
        let mut bigger = Vec::with_capacity(wanted);
        bigger.extend_from_slice(&self.0);
        std::mem::replace(&mut self.0, bigger).zeroize();
    }
}

/// The length of `value` as a varint.
pub fn varint_len(value: u64) -> usize {
    // One byte per seven bits, at least one.
    (64 - (value | 1).leading_zeros() as usize).div_ceil(7)
}

/// What [`Writer::uint`] of `value` under `field` writes, in bytes.
pub fn uint_len(field: u32, value: u64) -> usize {
    varint_len(u64::from(field) << 3) + varint_len(value)
}

/// What [`Writer::bytes`] (or [`Writer::nested`] and its body) of `len`
/// bytes under `field` writes, in bytes.
pub fn bytes_len(field: u32, len: usize) -> usize {
    varint_len(u64::from(field) << 3) + varint_len(len as u64) + len
}

impl Drop for Writer {
    fn drop(&mut self) {
        self.0.zeroize();
    }
}

impl ZeroizeOnDrop for Writer {}

/// One field read from a message.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Value<'a> {
    /// Wire type 0.
    Varint(u64),
    /// Wire type 2.
    Bytes(&'a [u8]),
}

/// Every field of `message`, in order, with repeated numbers kept. Fields
/// of the 64-bit and 32-bit wire types are skipped, since a peer may add
/// one and nothing here needs them; a group or an unknown wire type, a
/// varint over ten bytes or a length past the end is [`Error::Encoding`].
pub fn fields(message: &[u8]) -> Result<Vec<(u32, Value<'_>)>, Error> {
    let mut rest = message;
    let mut fields = Vec::new();
    while !rest.is_empty() {
        let tag = varint(&mut rest)?;
        let number = u32::try_from(tag >> 3).map_err(|_| Error::Encoding)?;
        match tag & 7 {
            VARINT => fields.push((number, Value::Varint(varint(&mut rest)?))),
            LENGTH_DELIMITED => {
                let length = varint(&mut rest)?;
                fields.push((number, Value::Bytes(take(&mut rest, length)?)));
            }
            1 => _ = take(&mut rest, 8)?,
            5 => _ = take(&mut rest, 4)?,
            // 3 and 4 open and close a group, deprecated before OMEMO
            // existed; 6 and 7 were never assigned.
            _ => return Err(Error::Encoding),
        }
    }
    Ok(fields)
}

/// The last varint field `number` among `fields`, as protobuf's last-wins
/// rule has it. [`Error::Encoding`] when it is there with the other wire
/// type; `None` when it is absent.
pub fn uint(fields: &[(u32, Value<'_>)], number: u32) -> Result<Option<u64>, Error> {
    match last(fields, number) {
        None => Ok(None),
        Some(Value::Varint(value)) => Ok(Some(value)),
        Some(Value::Bytes(_)) => Err(Error::Encoding),
    }
}

/// The last `bytes` field `number`, as [`uint`].
pub fn bytes<'a>(fields: &[(u32, Value<'a>)], number: u32) -> Result<Option<&'a [u8]>, Error> {
    match last(fields, number) {
        None => Ok(None),
        Some(Value::Bytes(data)) => Ok(Some(data)),
        Some(Value::Varint(_)) => Err(Error::Encoding),
    }
}

fn last<'a>(fields: &[(u32, Value<'a>)], number: u32) -> Option<Value<'a>> {
    fields.iter().rev().find(|(n, _)| *n == number).map(|&(_, value)| value)
}

/// A varint from the front of `input`, which is advanced past it. Ten bytes
/// carry 70 bits, so the tenth may hold the 64th bit and nothing above it.
fn varint(input: &mut &[u8]) -> Result<u64, Error> {
    let mut value = 0;
    for shift in (0..64).step_by(7) {
        let (&byte, rest) = input.split_first().ok_or(Error::Encoding)?;
        *input = rest;
        let bits = u64::from(byte & 0x7f);
        if shift == 63 && bits > 1 {
            return Err(Error::Encoding);
        }
        value |= bits << shift;
        if byte & 0x80 == 0 {
            return Ok(value);
        }
    }
    Err(Error::Encoding)
}

/// The next `length` bytes of `input`, which is advanced past them.
fn take<'a>(input: &mut &'a [u8], length: u64) -> Result<&'a [u8], Error> {
    let length = usize::try_from(length).ok().filter(|&length| length <= input.len()).ok_or(Error::Encoding)?;
    let (taken, rest) = input.split_at(length);
    *input = rest;
    Ok(taken)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(text: &str) -> Vec<u8> {
        let text: String = text.split_whitespace().collect();
        (0..text.len()).step_by(2).map(|i| u8::from_str_radix(&text[i..i + 2], 16).unwrap()).collect()
    }

    /// The lengths computed ahead are what the writer writes, at every
    /// varint width, and a nested message written in place is the same
    /// bytes as one written apart.
    #[test]
    fn computed_lengths_are_what_is_written() {
        for value in [0u64, 1, 127, 128, 16_383, 16_384, u32::MAX.into(), u64::MAX >> 1, u64::MAX] {
            let mut writer = Writer::new();
            writer.varint(value);
            assert_eq!(varint_len(value), writer.len(), "{value}");
            for field in [1u32, 15, 16, 2047, 2048] {
                let mut writer = Writer::new();
                writer.uint(field, value);
                assert_eq!(uint_len(field, value), writer.len(), "{field} {value}");
            }
        }
        for len in [0usize, 1, 127, 128, 300, 70_000] {
            let mut writer = Writer::new();
            writer.bytes(10, &vec![7; len]);
            assert_eq!(bytes_len(10, len), writer.len(), "{len}");
        }
        let mut inner = Writer::new();
        inner.bytes(1, &[1; 32]).uint(2, 300).bytes(3, &[3; 32]);
        let inner_len = inner.len();
        let mut apart = Writer::new();
        apart.uint(5, 1).bytes(10, &inner.finish());
        let mut in_place = Writer::with_capacity(uint_len(5, 1) + bytes_len(10, inner_len));
        in_place.uint(5, 1).nested(10, inner_len).bytes(1, &[1; 32]).uint(2, 300).bytes(3, &[3; 32]);
        assert_eq!(in_place.len(), uint_len(5, 1) + bytes_len(10, inner_len));
        assert_eq!(in_place.finish(), apart.finish());
    }

    /// The two examples of protobuf's encoding guide.
    #[test]
    fn the_documentation_examples() {
        let varint = hex("08 96 01");
        let mut writer = Writer::new();
        writer.uint(1, 150);
        assert_eq!(writer.finish(), varint);
        assert_eq!(fields(&varint), Ok(vec![(1, Value::Varint(150))]));

        let string = hex("12 07 74 65 73 74 69 6e 67");
        let mut writer = Writer::new();
        writer.bytes(2, b"testing");
        assert_eq!(writer.finish(), string);
        assert_eq!(fields(&string), Ok(vec![(2, Value::Bytes(b"testing"))]));
    }

    #[test]
    fn fields_round_trip() {
        let long = [0xab; 300];
        let mut writer = Writer::new();
        writer.uint(5, 0).bytes(3, &long).uint(16, u64::from(u32::MAX)).bytes(4, b"");
        let message = writer.finish();
        let fields = fields(&message).unwrap();
        assert_eq!(
            fields,
            [(5, Value::Varint(0)), (3, Value::Bytes(&long)), (16, Value::Varint(u32::MAX.into())), (4, Value::Bytes(b""))]
        );
        assert_eq!(uint(&fields, 16), Ok(Some(u32::MAX.into())));
        assert_eq!(bytes(&fields, 3), Ok(Some(&long[..])));
        assert_eq!(uint(&fields, 7), Ok(None));
        assert_eq!(bytes(&fields, 7), Ok(None));
    }

    /// What a store or a session is written with is of a type that wipes
    /// what it held, and its secret form hands over one that wipes itself
    /// too; that the buffers it outgrows are wiped is observed in
    /// tests/wipe.rs.
    #[test]
    fn the_writer_and_its_secret_form_are_zeroize_on_drop() {
        fn wiped_on_drop<T: ZeroizeOnDrop>(_: &T) {}
        let mut writer = Writer::new();
        writer.bytes(1, &[0xab; 300]);
        wiped_on_drop(&writer);
        let secret: Zeroizing<Vec<u8>> = writer.finish_secret();
        assert_eq!(fields(&secret), Ok(vec![(1, Value::Bytes(&[0xab; 300]))]));
    }

    #[test]
    fn the_empty_message_has_no_fields() {
        assert_eq!(fields(&[]), Ok(vec![]));
        assert_eq!(Writer::new().finish(), []);
    }

    #[test]
    fn the_last_of_a_repeated_number_wins() {
        let message = hex("08 01 12 01 61 08 02 12 01 62");
        let fields = fields(&message).unwrap();
        assert_eq!(uint(&fields, 1), Ok(Some(2)));
        assert_eq!(bytes(&fields, 2), Ok(Some(&b"b"[..])));
    }

    #[test]
    fn a_field_of_the_other_wire_type_is_refused() {
        let message = hex("08 01 12 01 61");
        let fields = fields(&message).unwrap();
        assert_eq!(bytes(&fields, 1), Err(Error::Encoding));
        assert_eq!(uint(&fields, 2), Err(Error::Encoding));
    }

    /// A fixed64 field 3, a fixed32 field 4, then field 1 = 150.
    #[test]
    fn fixed_size_fields_are_skipped() {
        let message = hex("19 0102030405060708 25 01020304 08 96 01");
        assert_eq!(fields(&message), Ok(vec![(1, Value::Varint(150))]));
    }

    #[test]
    fn a_varint_of_ten_bytes_is_the_most() {
        let max = hex("08 ffffffffffffffffff 01");
        let mut writer = Writer::new();
        writer.uint(1, u64::MAX);
        assert_eq!(writer.finish(), max);
        assert_eq!(fields(&max), Ok(vec![(1, Value::Varint(u64::MAX))]));
        // The same value padded to eleven bytes, and a tenth byte holding
        // a bit past the 64th.
        assert_eq!(fields(&hex("08 ffffffffffffffffff 81 00")), Err(Error::Encoding));
        assert_eq!(fields(&hex("08 ffffffffffffffffff 02")), Err(Error::Encoding));
    }

    #[test]
    fn malformed_messages_are_refused() {
        for message in [
            "0b 0c",                // a group, field 1 start and end
            "0c",                   // a group's end alone
            "0e 00",                // wire type 6
            "0f 00",                // wire type 7
            "08",                   // a tag without its value
            "08 80",                // a varint cut short
            "12 03 61 62",          // a length past the end
            "19 01020304",          // a fixed64 cut short
            "25 0102",              // a fixed32 cut short
            "f8 ff ff ff ff 01 00", // field 2^32, past a u32
        ] {
            assert_eq!(fields(&hex(message)), Err(Error::Encoding), "{message}");
        }
    }
}
