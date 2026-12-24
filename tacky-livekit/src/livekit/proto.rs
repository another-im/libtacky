//! The protobuf of LiveKit's signalling (livekit/protocol,
//! `protobufs/livekit_rtc.proto` and `livekit_models.proto`, protocol 17),
//! the subset a client that publishes audio and video and subscribes to
//! others needs, written and read without a schema compiler.
//!
//! Field numbers are the .proto's. Every message skips the fields it does
//! not name, by their wire type, as any protobuf reader does: a newer server
//! adding fields is not an error. A known field with another wire type than
//! the .proto gives it is [`Error::Encoding`]; so is a varint past ten
//! bytes, a length past the end, a group (wire types 3 and 4, which proto3
//! never writes) and text that is not UTF-8. proto3's defaults (zero, empty,
//! false) are not written, as protoc's code does not write them.
//!
//! What a decode builds is bounded, not just what it reads: an empty
//! element of a repeated field is two bytes on the wire and a whole struct
//! in memory, so one 1 MiB frame of empty `TrackInfo`s would be half a
//! million of them. A repeated or map field takes at most [`MAX_REPEATED`]
//! elements, and one decode (a frame, or a message decoded on its own) at
//! most [`MAX_ELEMENTS`] nested messages, repeated elements and map
//! entries together; past either it is [`Error::Encoding`].

use crate::Error;
use std::cell::Cell;
use std::collections::BTreeMap;

/// The most elements a repeated or map field takes in one decode: a room's
/// participants, a participant's tracks, the speakers, the ICE servers.
pub const MAX_REPEATED: usize = 1024;

/// The most nested messages, repeated elements and map entries one decode
/// builds together.
pub const MAX_ELEMENTS: usize = 65_536;

thread_local! {
    /// What the decode under way may still build; `None` outside one.
    static BUDGET: Cell<Option<usize>> = const { Cell::new(None) };
}

/// The outermost decode's hold on [`BUDGET`]: set full on entry, cleared on
/// the way out (an error or a panic too); a nested decode holds nothing.
struct Budget(bool);

impl Budget {
    fn enter() -> Self {
        Budget(BUDGET.with(|b| {
            if b.get().is_some() {
                return false;
            }
            b.set(Some(MAX_ELEMENTS));
            true
        }))
    }
}

impl Drop for Budget {
    fn drop(&mut self) {
        if self.0 {
            BUDGET.with(|b| b.set(None));
        }
    }
}

/// One more element built, `len` already in its field (`None` for a single
/// message field).
fn charge(len: Option<usize>) -> Result<(), Error> {
    if len.is_some_and(|n| n >= MAX_REPEATED) {
        return Err(Error::Encoding);
    }
    BUDGET.with(|b| match b.get() {
        Some(0) => Err(Error::Encoding),
        Some(n) => {
            b.set(Some(n - 1));
            Ok(())
        }
        None => Ok(()),
    })
}

/// One field's value as the wire carries it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Field<'a> {
    /// Wire type 0.
    Varint(u64),
    /// Wire type 1: eight bytes, little-endian.
    I64(u64),
    /// Wire type 2: a length and that many bytes.
    Len(&'a [u8]),
    /// Wire type 5: four bytes, little-endian.
    I32(u32),
}

fn take<'a>(r: &mut &'a [u8], n: usize) -> Result<&'a [u8], Error> {
    if r.len() < n {
        return Err(Error::Encoding);
    }
    let (head, tail) = r.split_at(n);
    *r = tail;
    Ok(head)
}

fn varint(r: &mut &[u8]) -> Result<u64, Error> {
    let mut v = 0u64;
    for i in 0..10 {
        let b = *take(r, 1)?.first().ok_or(Error::Encoding)?;
        v |= u64::from(b & 0x7f) << (7 * i);
        if b & 0x80 == 0 {
            return Ok(v);
        }
    }
    Err(Error::Encoding)
}

/// The fields of one message, in order: `(number, value)`.
pub fn fields(mut buf: &[u8]) -> impl Iterator<Item = Result<(u32, Field<'_>), Error>> {
    let mut failed = false;
    std::iter::from_fn(move || {
        if buf.is_empty() || failed {
            return None;
        }
        let item = (|| {
            let key = varint(&mut buf)?;
            let number = u32::try_from(key >> 3).map_err(|_| Error::Encoding)?;
            if number == 0 {
                return Err(Error::Encoding);
            }
            let field = match key & 7 {
                0 => Field::Varint(varint(&mut buf)?),
                1 => Field::I64(u64::from_le_bytes(take(&mut buf, 8)?.try_into().map_err(|_| Error::Encoding)?)),
                2 => {
                    let n = usize::try_from(varint(&mut buf)?).map_err(|_| Error::Encoding)?;
                    Field::Len(take(&mut buf, n)?)
                }
                5 => Field::I32(u32::from_le_bytes(take(&mut buf, 4)?.try_into().map_err(|_| Error::Encoding)?)),
                _ => return Err(Error::Encoding),
            };
            Ok((number, field))
        })();
        failed = item.is_err();
        Some(item)
    })
}

fn put_varint(out: &mut Vec<u8>, mut v: u64) {
    while v >= 0x80 {
        out.push((v as u8) | 0x80);
        v >>= 7;
    }
    out.push(v as u8);
}

fn put_key(out: &mut Vec<u8>, number: u32, wire: u8) {
    put_varint(out, (u64::from(number) << 3) | u64::from(wire));
}

fn put_len(out: &mut Vec<u8>, number: u32, bytes: &[u8]) {
    put_key(out, number, 2);
    put_varint(out, bytes.len() as u64);
    out.extend_from_slice(bytes);
}

/// A protobuf message: read field by field, written whole.
pub trait Message: Default {
    /// Takes one field into the message; a field it does not know is
    /// skipped.
    fn merge(&mut self, number: u32, field: Field<'_>) -> Result<(), Error>;

    /// Appends the message's fields to `out`.
    fn write(&self, out: &mut Vec<u8>);

    /// The message in `bytes`, under the bounds of the module header.
    fn decode(bytes: &[u8]) -> Result<Self, Error> {
        let _budget = Budget::enter();
        let mut m = Self::default();
        for f in fields(bytes) {
            let (number, field) = f?;
            m.merge(number, field)?;
        }
        Ok(m)
    }

    /// The message's bytes.
    fn encode(&self) -> Vec<u8> {
        let mut out = Vec::new();
        self.write(&mut out);
        out
    }
}

// ---- one function per field kind, reading and writing ---------------------

fn len_of(f: Field<'_>) -> Result<&[u8], Error> {
    match f {
        Field::Len(b) => Ok(b),
        _ => Err(Error::Encoding),
    }
}

fn varint_of(f: Field<'_>) -> Result<u64, Error> {
    match f {
        Field::Varint(v) => Ok(v),
        _ => Err(Error::Encoding),
    }
}

fn text(b: &[u8]) -> Result<String, Error> {
    String::from_utf8(b.to_vec()).map_err(|_| Error::Encoding)
}

fn m_string(dst: &mut String, f: Field<'_>) -> Result<(), Error> {
    *dst = text(len_of(f)?)?;
    Ok(())
}
fn m_bytes(dst: &mut Vec<u8>, f: Field<'_>) -> Result<(), Error> {
    *dst = len_of(f)?.to_vec();
    Ok(())
}
fn m_uint32(dst: &mut u32, f: Field<'_>) -> Result<(), Error> {
    *dst = varint_of(f)? as u32;
    Ok(())
}
fn m_int32(dst: &mut i32, f: Field<'_>) -> Result<(), Error> {
    *dst = varint_of(f)? as i32;
    Ok(())
}
fn m_int64(dst: &mut i64, f: Field<'_>) -> Result<(), Error> {
    *dst = varint_of(f)? as i64;
    Ok(())
}
fn m_bool(dst: &mut bool, f: Field<'_>) -> Result<(), Error> {
    *dst = varint_of(f)? != 0;
    Ok(())
}
fn m_float(dst: &mut f32, f: Field<'_>) -> Result<(), Error> {
    match f {
        Field::I32(v) => {
            *dst = f32::from_bits(v);
            Ok(())
        }
        _ => Err(Error::Encoding),
    }
}
fn m_msg<T: Message>(dst: &mut Option<T>, f: Field<'_>) -> Result<(), Error> {
    // A message field seen twice merges, as protobuf says.
    let b = len_of(f)?;
    charge(None)?;
    let m = dst.get_or_insert_with(T::default);
    for f in fields(b) {
        let (number, field) = f?;
        m.merge(number, field)?;
    }
    Ok(())
}
fn m_rep<T: Message>(dst: &mut Vec<T>, f: Field<'_>) -> Result<(), Error> {
    charge(Some(dst.len()))?;
    dst.push(T::decode(len_of(f)?)?);
    Ok(())
}
fn m_rep_string(dst: &mut Vec<String>, f: Field<'_>) -> Result<(), Error> {
    charge(Some(dst.len()))?;
    dst.push(text(len_of(f)?)?);
    Ok(())
}
/// A repeated enum: packed, as proto3 writes it, or one varint a field.
fn m_rep_int32(dst: &mut Vec<i32>, f: Field<'_>) -> Result<(), Error> {
    match f {
        Field::Varint(v) => {
            charge(Some(dst.len()))?;
            dst.push(v as i32);
            Ok(())
        }
        Field::Len(mut b) => {
            while !b.is_empty() {
                charge(Some(dst.len()))?;
                dst.push(varint(&mut b)? as i32);
            }
            Ok(())
        }
        _ => Err(Error::Encoding),
    }
}
fn m_map_string(dst: &mut BTreeMap<String, String>, f: Field<'_>) -> Result<(), Error> {
    charge(Some(dst.len()))?;
    let mut entry = (String::new(), String::new());
    for f in fields(len_of(f)?) {
        match f? {
            (1, v) => m_string(&mut entry.0, v)?,
            (2, v) => m_string(&mut entry.1, v)?,
            _ => {}
        }
    }
    // A key written twice keeps the last value, as protobuf's maps do; a
    // map keyed as it decodes (a list searched per entry was quadratic in
    // the entries a frame may carry).
    dst.insert(entry.0, entry.1);
    Ok(())
}

fn w_string(out: &mut Vec<u8>, n: u32, v: &str) {
    if !v.is_empty() {
        put_len(out, n, v.as_bytes());
    }
}
fn w_bytes(out: &mut Vec<u8>, n: u32, v: &[u8]) {
    if !v.is_empty() {
        put_len(out, n, v);
    }
}
fn w_uint32(out: &mut Vec<u8>, n: u32, v: &u32) {
    if *v != 0 {
        put_key(out, n, 0);
        put_varint(out, u64::from(*v));
    }
}
fn w_int32(out: &mut Vec<u8>, n: u32, v: &i32) {
    if *v != 0 {
        put_key(out, n, 0);
        put_varint(out, i64::from(*v) as u64);
    }
}
fn w_int64(out: &mut Vec<u8>, n: u32, v: &i64) {
    if *v != 0 {
        put_key(out, n, 0);
        put_varint(out, *v as u64);
    }
}
fn w_bool(out: &mut Vec<u8>, n: u32, v: &bool) {
    if *v {
        put_key(out, n, 0);
        put_varint(out, 1);
    }
}
fn w_float(out: &mut Vec<u8>, n: u32, v: &f32) {
    if *v != 0.0 {
        put_key(out, n, 5);
        out.extend_from_slice(&v.to_bits().to_le_bytes());
    }
}
fn w_msg<T: Message>(out: &mut Vec<u8>, n: u32, v: &Option<T>) {
    if let Some(m) = v {
        put_len(out, n, &m.encode());
    }
}
fn w_rep<T: Message>(out: &mut Vec<u8>, n: u32, v: &[T]) {
    for m in v {
        put_len(out, n, &m.encode());
    }
}
fn w_rep_string(out: &mut Vec<u8>, n: u32, v: &[String]) {
    for s in v {
        put_len(out, n, s.as_bytes());
    }
}
fn w_rep_int32(out: &mut Vec<u8>, n: u32, v: &[i32]) {
    if !v.is_empty() {
        let mut packed = Vec::new();
        for i in v {
            put_varint(&mut packed, i64::from(*i) as u64);
        }
        put_len(out, n, &packed);
    }
}
fn w_map_string<'a>(out: &mut Vec<u8>, n: u32, v: impl IntoIterator<Item = (&'a String, &'a String)>) {
    for (k, val) in v {
        let mut entry = Vec::new();
        w_string(&mut entry, 1, k);
        w_string(&mut entry, 2, val);
        put_len(out, n, &entry);
    }
}

macro_rules! kind_type {
    (string) => { String };
    (bytes) => { Vec<u8> };
    (uint32) => { u32 };
    (int32) => { i32 };
    (int64) => { i64 };
    (bool) => { bool };
    (float) => { f32 };
    (msg $t:ty) => { Option<$t> };
    (rep $t:ty) => { Vec<$t> };
    (rep_string) => { Vec<String> };
    (rep_int32) => { Vec<i32> };
    (map_string) => { BTreeMap<String, String> };
}

macro_rules! kind_merge {
    (string, $d:expr, $f:expr) => { m_string(&mut $d, $f) };
    (bytes, $d:expr, $f:expr) => { m_bytes(&mut $d, $f) };
    (uint32, $d:expr, $f:expr) => { m_uint32(&mut $d, $f) };
    (int32, $d:expr, $f:expr) => { m_int32(&mut $d, $f) };
    (int64, $d:expr, $f:expr) => { m_int64(&mut $d, $f) };
    (bool, $d:expr, $f:expr) => { m_bool(&mut $d, $f) };
    (float, $d:expr, $f:expr) => { m_float(&mut $d, $f) };
    (msg, $d:expr, $f:expr) => { m_msg(&mut $d, $f) };
    (rep, $d:expr, $f:expr) => { m_rep(&mut $d, $f) };
    (rep_string, $d:expr, $f:expr) => { m_rep_string(&mut $d, $f) };
    (rep_int32, $d:expr, $f:expr) => { m_rep_int32(&mut $d, $f) };
    (map_string, $d:expr, $f:expr) => { m_map_string(&mut $d, $f) };
}

macro_rules! kind_write {
    (string, $o:expr, $n:expr, $v:expr) => { w_string($o, $n, &$v) };
    (bytes, $o:expr, $n:expr, $v:expr) => { w_bytes($o, $n, &$v) };
    (uint32, $o:expr, $n:expr, $v:expr) => { w_uint32($o, $n, &$v) };
    (int32, $o:expr, $n:expr, $v:expr) => { w_int32($o, $n, &$v) };
    (int64, $o:expr, $n:expr, $v:expr) => { w_int64($o, $n, &$v) };
    (bool, $o:expr, $n:expr, $v:expr) => { w_bool($o, $n, &$v) };
    (float, $o:expr, $n:expr, $v:expr) => { w_float($o, $n, &$v) };
    (msg, $o:expr, $n:expr, $v:expr) => { w_msg($o, $n, &$v) };
    (rep, $o:expr, $n:expr, $v:expr) => { w_rep($o, $n, &$v) };
    (rep_string, $o:expr, $n:expr, $v:expr) => { w_rep_string($o, $n, &$v) };
    (rep_int32, $o:expr, $n:expr, $v:expr) => { w_rep_int32($o, $n, &$v) };
    (map_string, $o:expr, $n:expr, $v:expr) => { w_map_string($o, $n, &$v) };
}

macro_rules! message {
    ($(#[$m:meta])* $name:ident {
        $( $(#[$fm:meta])* $field:ident : $kind:ident $([$t:ty])? = $num:literal ),* $(,)?
    }) => {
        $(#[$m])*
        #[derive(Debug, Clone, Default, PartialEq)]
        pub struct $name {
            $( $(#[$fm])* pub $field: kind_type!($kind $($t)?), )*
        }

        impl Message for $name {
            fn merge(&mut self, number: u32, field: Field<'_>) -> Result<(), Error> {
                match number {
                    $( $num => kind_merge!($kind, self.$field, field), )*
                    _ => Ok(()),
                }
            }

            fn write(&self, out: &mut Vec<u8>) {
                $( kind_write!($kind, out, $num, self.$field); )*
            }
        }
    };
}

// ---- the enums, as the integers the wire carries --------------------------

/// `SignalTarget`: which PeerConnection a trickled candidate belongs to.
pub mod target {
    /// The connection we publish on.
    pub const PUBLISHER: i32 = 0;
    /// The connection the SFU sends the others' tracks on.
    pub const SUBSCRIBER: i32 = 1;
}

/// `TrackType`.
pub mod track_type {
    /// An audio track.
    pub const AUDIO: i32 = 0;
    /// A video track.
    pub const VIDEO: i32 = 1;
}

/// `TrackSource`.
pub mod track_source {
    /// Not said.
    pub const UNKNOWN: i32 = 0;
    /// A camera.
    pub const CAMERA: i32 = 1;
    /// A microphone.
    pub const MICROPHONE: i32 = 2;
    /// A shared screen.
    pub const SCREEN_SHARE: i32 = 3;
    /// A shared screen's audio.
    pub const SCREEN_SHARE_AUDIO: i32 = 4;
}

/// `Encryption.Type`.
pub mod encryption {
    /// Frames in clear.
    pub const NONE: i32 = 0;
    /// LiveKit's AES-GCM frame encryption ([`crate::e2ee`]).
    pub const GCM: i32 = 1;
}

/// `LeaveRequest.Action`.
pub mod leave_action {
    /// Disconnect for good.
    pub const DISCONNECT: i32 = 0;
    /// Resume: connect again with `reconnect=1` and the session's sid.
    pub const RESUME: i32 = 1;
    /// Reconnect: join again from scratch.
    pub const RECONNECT: i32 = 2;
}

/// `DisconnectReason` (the ones a client writes).
pub mod disconnect_reason {
    /// Not said.
    pub const UNKNOWN_REASON: i32 = 0;
    /// The client left.
    pub const CLIENT_INITIATED: i32 = 1;
}

/// `RequestResponse.Reason` (the ones a client acts on).
pub mod request_reason {
    /// Done.
    pub const OK: i32 = 0;
    /// The participant's permission does not allow it.
    pub const NOT_ALLOWED: i32 = 2;
    /// Too many of them.
    pub const LIMIT_EXCEEDED: i32 = 3;
    /// Put off, not refused.
    pub const QUEUED: i32 = 4;
    /// A track of a type the server takes none of.
    pub const UNSUPPORTED_TYPE: i32 = 5;
}

/// `VideoQuality`.
pub mod video_quality {
    /// The lowest layer.
    pub const LOW: i32 = 0;
    /// The middle layer.
    pub const MEDIUM: i32 = 1;
    /// The highest layer.
    pub const HIGH: i32 = 2;
    /// No video.
    pub const OFF: i32 = 3;
}

// ---- livekit_models.proto -------------------------------------------------

message! {
    /// `Room` (the fields a client shows).
    Room {
        /// The room's server-side id.
        sid: string = 1,
        /// The room's name (MatrixRTC: the hash or alias of the call).
        name: string = 2,
        /// How many are in it.
        num_participants: uint32 = 9,
    }
}

message! {
    /// `Codec`.
    Codec {
        /// `audio/opus`, `video/VP8` and so on.
        mime: string = 1,
        /// The fmtp line.
        fmtp_line: string = 2,
    }
}

message! {
    /// `TrackInfo`.
    TrackInfo {
        /// The track's sid (`TR_...`).
        sid: string = 1,
        /// [`track_type`].
        kind: int32 = 2,
        /// The publisher's name for it.
        name: string = 3,
        /// Muted by its publisher.
        muted: bool = 4,
        /// Video width.
        width: uint32 = 5,
        /// Video height.
        height: uint32 = 6,
        /// [`track_source`].
        source: int32 = 9,
        /// The codec's MIME type.
        mime_type: string = 11,
        /// The m-line's mid on the publisher's connection.
        mid: string = 12,
        /// [`encryption`].
        encryption: int32 = 16,
    }
}

message! {
    /// `ParticipantPermission`: what the server lets a participant do.
    ParticipantPermission {
        /// It may subscribe.
        can_subscribe: bool = 1,
        /// It may publish: the sources below, or any when none is named.
        can_publish: bool = 2,
        /// The [`track_source`]s it may publish.
        can_publish_sources: rep_int32 = 9,
    }
}

message! {
    /// `ParticipantInfo`.
    ParticipantInfo {
        /// The participant's sid (`PA_...`).
        sid: string = 1,
        /// The identity the JWT gave it (MatrixRTC: `@user:hs:DEVICE`, or a hash).
        identity: string = 2,
        /// JOINING 0, JOINED 1, ACTIVE 2, DISCONNECTED 3.
        state: int32 = 3,
        /// Its published tracks.
        tracks: rep[TrackInfo] = 4,
        /// Its metadata.
        metadata: string = 5,
        /// Its display name.
        name: string = 9,
        /// What it may do (its own as the server sends it to it).
        permission: msg[ParticipantPermission] = 11,
        /// Whether it publishes.
        is_publisher: bool = 13,
        /// STANDARD 0, INGRESS 1, EGRESS 2, SIP 3, AGENT 4.
        kind: int32 = 14,
    }
}

message! {
    /// `ICEServer`.
    IceServer {
        /// `stun:` and `turn:` URLs.
        urls: rep_string = 1,
        /// The TURN user name.
        username: string = 2,
        /// The TURN credential.
        credential: string = 3,
    }
}

message! {
    /// `VideoLayer`.
    VideoLayer {
        /// [`video_quality`].
        quality: int32 = 1,
        /// Width.
        width: uint32 = 2,
        /// Height.
        height: uint32 = 3,
        /// Bitrate.
        bitrate: uint32 = 4,
        /// SSRC.
        ssrc: uint32 = 5,
    }
}

message! {
    /// `SpeakerInfo`.
    SpeakerInfo {
        /// The participant's sid.
        sid: string = 1,
        /// Audio level, 0 to 1.
        level: float = 2,
        /// Speaking.
        active: bool = 3,
    }
}

// ---- livekit_rtc.proto ----------------------------------------------------

message! {
    /// `SessionDescription`.
    SessionDescription {
        /// `offer` or `answer`.
        kind: string = 1,
        /// The SDP.
        sdp: string = 2,
        /// The offer's id, which its answer repeats.
        id: uint32 = 3,
        /// mid -> track sid, in the server's offers.
        mid_to_track_id: map_string = 4,
    }
}

message! {
    /// `TrickleRequest`.
    TrickleRequest {
        /// The candidate as RTCIceCandidateInit JSON.
        candidate_init: string = 1,
        /// [`target`].
        target: int32 = 2,
        /// The last one.
        final_: bool = 3,
    }
}

message! {
    /// `AddTrackRequest`.
    AddTrackRequest {
        /// The client's id for the track until the SFU names it.
        cid: string = 1,
        /// A name.
        name: string = 2,
        /// [`track_type`].
        kind: int32 = 3,
        /// Video width.
        width: uint32 = 4,
        /// Video height.
        height: uint32 = 5,
        /// Muted at the start.
        muted: bool = 6,
        /// No DTX (deprecated by audio_features, still read).
        disable_dtx: bool = 7,
        /// [`track_source`].
        source: int32 = 8,
        /// The simulcast layers (one, here).
        layers: rep[VideoLayer] = 9,
        /// Stereo (deprecated by audio_features, still read).
        stereo: bool = 12,
        /// No RED (redundant audio): the SFU would parse a RED payload to
        /// forward its primary to subscribers without RED, which an
        /// encrypted payload does not survive (livekit-client disables it
        /// with E2EE too).
        disable_red: bool = 13,
        /// [`encryption`].
        encryption: int32 = 14,
    }
}

message! {
    /// `MuteTrackRequest`.
    MuteTrackRequest {
        /// The track's sid.
        sid: string = 1,
        /// Muted or not.
        muted: bool = 2,
    }
}

message! {
    /// `UpdateSubscription`.
    UpdateSubscription {
        /// Track sids.
        track_sids: rep_string = 1,
        /// Subscribe (or unsubscribe).
        subscribe: bool = 2,
    }
}

message! {
    /// `UpdateTrackSettings`.
    UpdateTrackSettings {
        /// Track sids.
        track_sids: rep_string = 1,
        /// Paused.
        disabled: bool = 3,
        /// [`video_quality`].
        quality: int32 = 4,
        /// Wanted width.
        width: uint32 = 5,
        /// Wanted height.
        height: uint32 = 6,
    }
}

message! {
    /// `LeaveRequest`.
    LeaveRequest {
        /// The server allows a reconnect.
        can_reconnect: bool = 1,
        /// `DisconnectReason`.
        reason: int32 = 2,
        /// [`leave_action`].
        action: int32 = 3,
    }
}

message! {
    /// `TrackPublishedResponse`.
    TrackPublishedResponse {
        /// The client's id from `AddTrackRequest`.
        cid: string = 1,
        /// The track as the SFU knows it.
        track: msg[TrackInfo] = 2,
    }
}

message! {
    /// `TrackUnpublishedResponse`.
    TrackUnpublishedResponse {
        /// The track's sid.
        track_sid: string = 1,
    }
}

message! {
    /// `ParticipantUpdate`.
    ParticipantUpdate {
        /// The participants that changed.
        participants: rep[ParticipantInfo] = 1,
    }
}

message! {
    /// `SpeakersChanged`.
    SpeakersChanged {
        /// The speakers that changed.
        speakers: rep[SpeakerInfo] = 1,
    }
}

message! {
    /// `RoomUpdate`.
    RoomUpdate {
        /// The room.
        room: msg[Room] = 1,
    }
}

message! {
    /// `ConnectionQualityInfo`.
    ConnectionQualityInfo {
        /// The participant's sid.
        participant_sid: string = 1,
        /// POOR 0, GOOD 1, EXCELLENT 2, LOST 3.
        quality: int32 = 2,
        /// A score.
        score: float = 3,
    }
}

message! {
    /// `ConnectionQualityUpdate`.
    ConnectionQualityUpdate {
        /// One per participant.
        updates: rep[ConnectionQualityInfo] = 1,
    }
}

message! {
    /// `JoinResponse` (the fields a client acts on).
    JoinResponse {
        /// The room.
        room: msg[Room] = 1,
        /// Ourselves.
        participant: msg[ParticipantInfo] = 2,
        /// Everyone else.
        other_participants: rep[ParticipantInfo] = 3,
        /// The server's version.
        server_version: string = 4,
        /// STUN and TURN servers.
        ice_servers: rep[IceServer] = 5,
        /// ICE on the subscriber connection first.
        subscriber_primary: bool = 6,
        /// The ping timeout, seconds.
        ping_timeout: int32 = 10,
        /// The ping interval, seconds.
        ping_interval: int32 = 11,
        /// The trailer that marks frames the server injects.
        sif_trailer: bytes = 13,
        /// The codecs we may publish.
        enabled_publish_codecs: rep[Codec] = 14,
    }
}

message! {
    /// `RequestResponse`: the server's answer to a request it did not just
    /// carry out.
    RequestResponse {
        /// [`request_reason`].
        reason: int32 = 2,
        /// The `AddTrackRequest` it answers.
        add_track: msg[AddTrackRequest] = 5,
    }
}

message! {
    /// `ReconnectResponse`.
    ReconnectResponse {
        /// STUN and TURN servers.
        ice_servers: rep[IceServer] = 1,
        /// The last data message the server saw.
        last_message_seq: uint32 = 4,
    }
}

message! {
    /// `Ping`.
    Ping {
        /// Our clock, ms.
        timestamp: int64 = 1,
        /// The last round trip we measured, ms.
        rtt: int64 = 2,
    }
}

message! {
    /// `Pong`.
    Pong {
        /// The `Ping.timestamp` it answers.
        last_ping_timestamp: int64 = 1,
        /// The server's clock, ms.
        timestamp: int64 = 2,
    }
}

message! {
    /// `TrackSubscribed`.
    TrackSubscribed {
        /// The track's sid.
        track_sid: string = 1,
    }
}

message! {
    /// `SyncState`, sent after a resume.
    SyncState {
        /// Our last answer on the subscriber connection.
        answer: msg[SessionDescription] = 1,
        /// What we asked of subscriptions.
        subscription: msg[UpdateSubscription] = 2,
        /// What we publish.
        publish_tracks: rep[TrackPublishedResponse] = 3,
        /// The server's last offer on the subscriber connection.
        offer: msg[SessionDescription] = 5,
        /// Tracks we paused.
        track_sids_disabled: rep_string = 6,
    }
}

/// `SignalRequest`: what the client sends, one per WebSocket frame.
#[derive(Debug, Clone, PartialEq)]
pub enum SignalRequest {
    /// 1: our offer on the publisher connection.
    Offer(SessionDescription),
    /// 2: our answer on the subscriber connection.
    Answer(SessionDescription),
    /// 3: a candidate.
    Trickle(TrickleRequest),
    /// 4: a track we will publish.
    AddTrack(AddTrackRequest),
    /// 5: mute one of ours.
    Mute(MuteTrackRequest),
    /// 6: subscribe or unsubscribe.
    Subscription(UpdateSubscription),
    /// 7: what we want of a subscribed track.
    TrackSetting(UpdateTrackSettings),
    /// 8: we leave.
    Leave(LeaveRequest),
    /// 12: our state after a resume.
    SyncState(SyncState),
    /// 16: a ping.
    Ping(Ping),
}

impl SignalRequest {
    /// The frame's bytes.
    pub fn encode(&self) -> Vec<u8> {
        let mut out = Vec::new();
        let (n, body) = match self {
            SignalRequest::Offer(m) => (1, m.encode()),
            SignalRequest::Answer(m) => (2, m.encode()),
            SignalRequest::Trickle(m) => (3, m.encode()),
            SignalRequest::AddTrack(m) => (4, m.encode()),
            SignalRequest::Mute(m) => (5, m.encode()),
            SignalRequest::Subscription(m) => (6, m.encode()),
            SignalRequest::TrackSetting(m) => (7, m.encode()),
            SignalRequest::Leave(m) => (8, m.encode()),
            SignalRequest::SyncState(m) => (12, m.encode()),
            SignalRequest::Ping(m) => (16, m.encode()),
        };
        put_len(&mut out, n, &body);
        out
    }

    /// A frame read back (the tests' and a server's side); `None` when it
    /// holds none of the messages above.
    pub fn decode(bytes: &[u8]) -> Result<Option<Self>, Error> {
        let mut last = None;
        for f in fields(bytes) {
            let (n, field) = f?;
            let b = match field {
                Field::Len(b) => b,
                _ if matches!(n, 1..=8 | 12 | 16) => return Err(Error::Encoding),
                _ => continue,
            };
            last = Some(match n {
                1 => SignalRequest::Offer(Message::decode(b)?),
                2 => SignalRequest::Answer(Message::decode(b)?),
                3 => SignalRequest::Trickle(Message::decode(b)?),
                4 => SignalRequest::AddTrack(Message::decode(b)?),
                5 => SignalRequest::Mute(Message::decode(b)?),
                6 => SignalRequest::Subscription(Message::decode(b)?),
                7 => SignalRequest::TrackSetting(Message::decode(b)?),
                8 => SignalRequest::Leave(Message::decode(b)?),
                12 => SignalRequest::SyncState(Message::decode(b)?),
                16 => SignalRequest::Ping(Message::decode(b)?),
                _ => continue,
            });
        }
        Ok(last)
    }
}

/// `SignalResponse`: what the server sends, one per WebSocket frame.
#[derive(Debug, Clone, PartialEq)]
pub enum SignalResponse {
    /// 1: we are in.
    Join(JoinResponse),
    /// 2: the answer to our publisher offer.
    Answer(SessionDescription),
    /// 3: an offer on the subscriber connection.
    Offer(SessionDescription),
    /// 4: a candidate.
    Trickle(TrickleRequest),
    /// 5: participants changed.
    Update(ParticipantUpdate),
    /// 6: one of our `AddTrackRequest`s is published.
    TrackPublished(TrackPublishedResponse),
    /// 8: the server ends the session.
    Leave(LeaveRequest),
    /// 9: the server mutes one of our tracks.
    Mute(MuteTrackRequest),
    /// 10: who is speaking.
    SpeakersChanged(SpeakersChanged),
    /// 11: the room changed.
    RoomUpdate(RoomUpdate),
    /// 12: connection qualities.
    ConnectionQuality(ConnectionQualityUpdate),
    /// 16: a fresh token for the next reconnect.
    RefreshToken(String),
    /// 17: one of our tracks is gone.
    TrackUnpublished(TrackUnpublishedResponse),
    /// 18: the old pong, the server's clock.
    PongLegacy(i64),
    /// 19: a resume worked.
    Reconnect(ReconnectResponse),
    /// 20: the answer to a [`Ping`].
    Pong(Pong),
    /// 22: a request refused or put off.
    RequestResponse(RequestResponse),
    /// 23: a track we subscribed to is flowing.
    TrackSubscribed(TrackSubscribed),
    /// Any other message, by its field number: not decoded.
    Other(u32),
}

impl SignalResponse {
    /// The message in one WebSocket frame. An empty frame or one with no
    /// field at all is [`Error::Encoding`].
    pub fn decode(bytes: &[u8]) -> Result<Self, Error> {
        // One budget for the frame: a frame of many messages, each one
        // replacing the last, builds them all.
        let _budget = Budget::enter();
        let mut last = None;
        for f in fields(bytes) {
            let (n, field) = f?;
            last = Some(match (n, field) {
                (16, Field::Len(b)) => SignalResponse::RefreshToken(text(b)?),
                (18, Field::Varint(v)) => SignalResponse::PongLegacy(v as i64),
                (1..=6 | 8..=12 | 16..=20 | 22 | 23, Field::Len(b)) => match n {
                    1 => SignalResponse::Join(Message::decode(b)?),
                    2 => SignalResponse::Answer(Message::decode(b)?),
                    3 => SignalResponse::Offer(Message::decode(b)?),
                    4 => SignalResponse::Trickle(Message::decode(b)?),
                    5 => SignalResponse::Update(Message::decode(b)?),
                    6 => SignalResponse::TrackPublished(Message::decode(b)?),
                    8 => SignalResponse::Leave(Message::decode(b)?),
                    9 => SignalResponse::Mute(Message::decode(b)?),
                    10 => SignalResponse::SpeakersChanged(Message::decode(b)?),
                    11 => SignalResponse::RoomUpdate(Message::decode(b)?),
                    12 => SignalResponse::ConnectionQuality(Message::decode(b)?),
                    17 => SignalResponse::TrackUnpublished(Message::decode(b)?),
                    19 => SignalResponse::Reconnect(Message::decode(b)?),
                    20 => SignalResponse::Pong(Message::decode(b)?),
                    22 => SignalResponse::RequestResponse(Message::decode(b)?),
                    23 => SignalResponse::TrackSubscribed(Message::decode(b)?),
                    _ => return Err(Error::Encoding),
                },
                (1..=6 | 8..=12 | 16..=20 | 22 | 23, _) => return Err(Error::Encoding),
                (n, _) => SignalResponse::Other(n),
            });
        }
        last.ok_or(Error::Encoding)
    }

    /// The frame's bytes (the tests' and a server's side). [`Self::Other`]
    /// is written as an empty message under its number.
    pub fn encode(&self) -> Vec<u8> {
        let mut out = Vec::new();
        let (n, body) = match self {
            SignalResponse::Join(m) => (1, m.encode()),
            SignalResponse::Answer(m) => (2, m.encode()),
            SignalResponse::Offer(m) => (3, m.encode()),
            SignalResponse::Trickle(m) => (4, m.encode()),
            SignalResponse::Update(m) => (5, m.encode()),
            SignalResponse::TrackPublished(m) => (6, m.encode()),
            SignalResponse::Leave(m) => (8, m.encode()),
            SignalResponse::Mute(m) => (9, m.encode()),
            SignalResponse::SpeakersChanged(m) => (10, m.encode()),
            SignalResponse::RoomUpdate(m) => (11, m.encode()),
            SignalResponse::ConnectionQuality(m) => (12, m.encode()),
            SignalResponse::RefreshToken(t) => (16, t.as_bytes().to_vec()),
            SignalResponse::TrackUnpublished(m) => (17, m.encode()),
            SignalResponse::PongLegacy(v) => {
                put_key(&mut out, 18, 0);
                put_varint(&mut out, *v as u64);
                return out;
            }
            SignalResponse::Reconnect(m) => (19, m.encode()),
            SignalResponse::Pong(m) => (20, m.encode()),
            SignalResponse::RequestResponse(m) => (22, m.encode()),
            SignalResponse::TrackSubscribed(m) => (23, m.encode()),
            SignalResponse::Other(n) => (*n, Vec::new()),
        };
        put_len(&mut out, n, &body);
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn join() -> JoinResponse {
        JoinResponse {
            room: Some(Room { sid: "RM_1".into(), name: "O8437W3".into(), num_participants: 2 }),
            participant: Some(ParticipantInfo {
                sid: "PA_me".into(),
                identity: "@ann:another.test:ABCDEFGHIJ".into(),
                state: 1,
                ..Default::default()
            }),
            other_participants: vec![ParticipantInfo {
                sid: "PA_bob".into(),
                identity: "@bob:example.org:BOB".into(),
                state: 2,
                tracks: vec![TrackInfo {
                    sid: "TR_a".into(),
                    kind: track_type::AUDIO,
                    source: track_source::MICROPHONE,
                    mime_type: "audio/opus".into(),
                    mid: "0".into(),
                    encryption: encryption::GCM,
                    ..Default::default()
                }],
                is_publisher: true,
                ..Default::default()
            }],
            server_version: "1.9.0".into(),
            ice_servers: vec![IceServer {
                urls: vec!["turn:turn.example:3478?transport=udp".into(), "stun:stun.example".into()],
                username: "u".into(),
                credential: "c".into(),
            }],
            subscriber_primary: true,
            ping_timeout: 15,
            ping_interval: 5,
            sif_trailer: vec![0xc0, 0xff, 0xee],
            enabled_publish_codecs: vec![Codec { mime: "video/VP8".into(), fmtp_line: String::new() }],
        }
    }

    #[test]
    fn a_map_of_many_entries_is_refused_at_once() {
        // A hostile SFU's offer with 100 000 mids: refused past
        // MAX_REPEATED, in well under a second (each entry searched the
        // ones before it took minutes once); MAX_REPEATED of them decode.
        let map = |n: usize| {
            let (keys, vals): (Vec<String>, Vec<String>) = (0..n).map(|i| (format!("{i:x}"), "T".to_string())).unzip();
            let mut m = Vec::new();
            w_map_string(&mut m, 4, keys.iter().zip(vals.iter()));
            m
        };
        let t0 = std::time::Instant::now();
        assert_eq!(SessionDescription::decode(&map(100_000)), Err(Error::Encoding));
        assert!(t0.elapsed() < std::time::Duration::from_secs(3), "{:?}", t0.elapsed());
        assert_eq!(SessionDescription::decode(&map(MAX_REPEATED)).unwrap().mid_to_track_id.len(), MAX_REPEATED);
        assert_eq!(SessionDescription::decode(&map(MAX_REPEATED + 1)), Err(Error::Encoding));
    }

    #[test]
    fn empty_repeated_elements_are_bounded() {
        // One 1 MiB frame of empty TrackInfos (two bytes each on the wire)
        // was half a million structs: refused past MAX_REPEATED in one
        // field, and past MAX_ELEMENTS across fields and messages.
        let mut p = Vec::new();
        for _ in 0..(1 << 19) {
            put_len(&mut p, 4, &[]);
        }
        let mut u = Vec::new();
        put_len(&mut u, 1, &p);
        let mut frame = Vec::new();
        put_len(&mut frame, 5, &u);
        assert!(frame.len() <= 1 << 21);
        assert_eq!(SignalResponse::decode(&frame), Err(Error::Encoding));
        // Many participants of few tracks each, under every field's bound
        // and over the whole's.
        let mut one = Vec::new();
        for _ in 0..(MAX_REPEATED - 1) {
            put_len(&mut one, 4, &[]);
        }
        let mut u = Vec::new();
        for _ in 0..(MAX_ELEMENTS / MAX_REPEATED + 1) {
            put_len(&mut u, 1, &one);
        }
        let mut frame = Vec::new();
        put_len(&mut frame, 5, &u);
        assert_eq!(SignalResponse::decode(&frame), Err(Error::Encoding));
        // A large room that is real still decodes: 1024 participants with
        // three tracks of three layers each, and the bound is the
        // decode's: the next frame starts afresh.
        let room = ParticipantUpdate {
            participants: (0..MAX_REPEATED)
                .map(|i| ParticipantInfo {
                    sid: format!("PA_{i}"),
                    tracks: (0..3)
                        .map(|t| TrackInfo { sid: format!("TR_{i}_{t}"), ..Default::default() })
                        .collect(),
                    ..Default::default()
                })
                .collect(),
        };
        let frame = SignalResponse::Update(room.clone()).encode();
        for _ in 0..3 {
            assert_eq!(SignalResponse::decode(&frame), Ok(SignalResponse::Update(room.clone())));
        }
    }

    #[test]
    fn every_response_round_trips() {
        let sd = SessionDescription {
            kind: "offer".into(),
            sdp: "v=0\r\n".into(),
            id: 7,
            mid_to_track_id: [("0".into(), "TR_a".into()), ("1".into(), "TR_v".into())].into_iter().collect(),
        };
        for r in [
            SignalResponse::Join(join()),
            SignalResponse::Answer(sd.clone()),
            SignalResponse::Offer(sd),
            SignalResponse::Trickle(TrickleRequest { candidate_init: "{}".into(), target: 1, final_: true }),
            SignalResponse::Update(ParticipantUpdate { participants: join().other_participants }),
            SignalResponse::TrackPublished(TrackPublishedResponse {
                cid: "c1".into(),
                track: Some(TrackInfo { sid: "TR_x".into(), ..Default::default() }),
            }),
            SignalResponse::Leave(LeaveRequest { can_reconnect: true, reason: 3, action: leave_action::RESUME }),
            SignalResponse::Mute(MuteTrackRequest { sid: "TR_x".into(), muted: true }),
            SignalResponse::SpeakersChanged(SpeakersChanged {
                speakers: vec![SpeakerInfo { sid: "PA_bob".into(), level: 0.5, active: true }],
            }),
            SignalResponse::RoomUpdate(RoomUpdate { room: join().room }),
            SignalResponse::ConnectionQuality(ConnectionQualityUpdate {
                updates: vec![ConnectionQualityInfo { participant_sid: "PA_bob".into(), quality: 2, score: 4.5 }],
            }),
            SignalResponse::RefreshToken("jwt.jwt.jwt".into()),
            SignalResponse::TrackUnpublished(TrackUnpublishedResponse { track_sid: "TR_x".into() }),
            SignalResponse::PongLegacy(-3),
            SignalResponse::Reconnect(ReconnectResponse { ice_servers: join().ice_servers, last_message_seq: 4 }),
            SignalResponse::Pong(Pong { last_ping_timestamp: 1000, timestamp: 2000 }),
            SignalResponse::RequestResponse(RequestResponse {
                reason: request_reason::NOT_ALLOWED,
                add_track: Some(AddTrackRequest { cid: "audio".into(), ..Default::default() }),
            }),
            SignalResponse::TrackSubscribed(TrackSubscribed { track_sid: "TR_a".into() }),
            SignalResponse::Other(25),
        ] {
            assert_eq!(SignalResponse::decode(&r.encode()), Ok(r.clone()), "{r:?}");
        }
    }

    #[test]
    fn a_permission_as_the_server_writes_it() {
        // can_subscribe, can_publish, can_publish_data 0, the sources packed
        // [MICROPHONE, CAMERA], a field unknown here (hidden 7).
        let packed = [0x08, 1, 0x10, 1, 0x4a, 2, 2, 1, 0x38, 0];
        let p = ParticipantPermission { can_subscribe: true, can_publish: true, can_publish_sources: vec![2, 1] };
        assert_eq!(ParticipantPermission::decode(&packed), Ok(p.clone()));
        // One varint a field, as proto3 lets a writer do; and ours is packed.
        assert_eq!(ParticipantPermission::decode(&[0x08, 1, 0x10, 1, 0x48, 2, 0x48, 1]), Ok(p.clone()));
        assert_eq!(p.encode(), [0x08, 1, 0x10, 1, 0x4a, 2, 2, 1]);
        assert_eq!(ParticipantPermission::decode(&[0x4a, 1, 0x80]), Err(Error::Encoding));
        assert_eq!(ParticipantPermission::decode(&[0x4d, 0, 0, 0, 0]), Err(Error::Encoding));
        let mut many = Vec::new();
        put_len(&mut many, 9, &vec![1; MAX_REPEATED + 1]);
        assert_eq!(ParticipantPermission::decode(&many), Err(Error::Encoding));
    }

    #[test]
    fn every_request_round_trips() {
        let sd = SessionDescription { kind: "answer".into(), sdp: "v=0".into(), id: 3, ..Default::default() };
        for r in [
            SignalRequest::Offer(sd.clone()),
            SignalRequest::Answer(sd.clone()),
            SignalRequest::Trickle(TrickleRequest { candidate_init: "{\"a\":1}".into(), target: 0, final_: false }),
            SignalRequest::AddTrack(AddTrackRequest {
                cid: "cam".into(),
                name: "camera".into(),
                kind: track_type::VIDEO,
                width: 640,
                height: 480,
                muted: false,
                disable_dtx: true,
                source: track_source::CAMERA,
                layers: vec![VideoLayer { quality: video_quality::HIGH, width: 640, height: 480, ..Default::default() }],
                stereo: true,
                disable_red: true,
                encryption: encryption::GCM,
            }),
            SignalRequest::Mute(MuteTrackRequest { sid: "TR_x".into(), muted: true }),
            SignalRequest::Subscription(UpdateSubscription { track_sids: vec!["a".into(), "b".into()], subscribe: true }),
            SignalRequest::TrackSetting(UpdateTrackSettings {
                track_sids: vec!["a".into()],
                disabled: true,
                quality: 1,
                width: 320,
                height: 240,
            }),
            SignalRequest::Leave(LeaveRequest { can_reconnect: false, reason: 1, action: 0 }),
            SignalRequest::SyncState(SyncState {
                answer: Some(sd.clone()),
                subscription: Some(UpdateSubscription { track_sids: vec!["x".into()], subscribe: false }),
                publish_tracks: vec![TrackPublishedResponse { cid: "c".into(), track: None }],
                offer: Some(sd),
                track_sids_disabled: vec!["y".into()],
            }),
            SignalRequest::Ping(Ping { timestamp: 1_762_860_000_000, rtt: 40 }),
        ] {
            assert_eq!(SignalRequest::decode(&r.encode()), Ok(Some(r.clone())), "{r:?}");
        }
        assert_eq!(SignalRequest::decode(&[0x98, 0x01, 0x05]), Ok(None)); // ping (14), int64: not ours
        assert_eq!(SignalRequest::decode(&[0x08, 0x01]), Err(Error::Encoding)); // offer as a varint
    }

    #[test]
    fn known_bytes() {
        // Ping{timestamp: 300, rtt: 1} as protoc writes it: field 16 is key
        // 0x82 0x01, length 5, then 08 ac 02 10 01.
        let ping = SignalRequest::Ping(Ping { timestamp: 300, rtt: 1 }).encode();
        assert_eq!(ping, [0x82, 0x01, 0x05, 0x08, 0xac, 0x02, 0x10, 0x01]);
        // A negative int32 is ten bytes on the wire.
        let mut out = Vec::new();
        w_int32(&mut out, 1, &-1);
        assert_eq!(out, [0x08, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01]);
        let mut back = 0;
        m_int32(&mut back, Field::Varint(u64::MAX)).unwrap();
        assert_eq!(back, -1);
    }

    #[test]
    fn unknown_fields_are_skipped() {
        // A JoinResponse with fields this code does not name, of every wire
        // type: a fixed64 (99), a fixed32 (98), a varint (97), bytes (96).
        let mut b = join().encode();
        put_key(&mut b, 99, 1);
        b.extend_from_slice(&[1; 8]);
        put_key(&mut b, 98, 5);
        b.extend_from_slice(&[2; 4]);
        put_key(&mut b, 97, 0);
        put_varint(&mut b, 12345);
        put_len(&mut b, 96, b"future");
        assert_eq!(JoinResponse::decode(&b), Ok(join()));
        // A map key written twice keeps the last value.
        let mut m = Vec::new();
        let (k, a, b2) = ("0".to_string(), "a".to_string(), "b".to_string());
        w_map_string(&mut m, 4, [(&k, &a), (&k, &b2)]);
        let want: BTreeMap<String, String> = [(k.clone(), b2.clone())].into_iter().collect();
        assert_eq!(SessionDescription::decode(&m).unwrap().mid_to_track_id, want);
        // A sub-message seen twice merges.
        let mut j = Vec::new();
        put_len(&mut j, 1, &Room { sid: "a".into(), ..Default::default() }.encode());
        put_len(&mut j, 1, &Room { name: "n".into(), ..Default::default() }.encode());
        assert_eq!(JoinResponse::decode(&j).unwrap().room, Some(Room { sid: "a".into(), name: "n".into(), num_participants: 0 }));
    }

    #[test]
    fn bad_bytes_are_refused() {
        for bad in [
            &[][..],                       // nothing
            &[0x0a],                       // a key and no length
            &[0x0a, 0x05, 0x00],           // a length past the end
            &[0x0b],                       // a group
            &[0x00, 0x00],                 // field 0
            &[0x0d, 1, 2],                 // a fixed32 cut short
            &[0x09, 1, 2, 3],              // a fixed64 cut short
            &[0x08, 0x01],                 // join as a varint
            &[0x80, 0x01, 0x01],           // refresh_token (16) as a varint
            &[0x82, 0x01, 0x01, 0xff],     // refresh_token not UTF-8
            &[0x92, 0x01, 0x00],           // pong (18) as bytes
            &[0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01], // a key past ten bytes
            &[0xf8, 0xff, 0xff, 0xff, 0xff, 0x01, 0x00], // a field number past u32
        ] {
            assert_eq!(SignalResponse::decode(bad), Err(Error::Encoding), "{bad:?}");
        }
        // A known field of the wrong wire type, inside a message.
        assert_eq!(Room::decode(&[0x08, 0x01]), Err(Error::Encoding)); // sid (1) as a varint
        assert_eq!(SpeakerInfo::decode(&[0x10, 0x01]), Err(Error::Encoding)); // level (2) as a varint
        assert_eq!(Room::decode(&[0x48, 0x01, 0x0a, 0x01, 0xff]), Err(Error::Encoding)); // sid not UTF-8
        assert_eq!(Room::decode(&[0x4a, 0x00]), Err(Error::Encoding)); // num_participants as bytes
        // An unknown wire type 6 or 7.
        assert_eq!(Room::decode(&[0x0e]), Err(Error::Encoding));
        assert_eq!(Room::decode(&[0x0f]), Err(Error::Encoding));
        // Errors inside nested messages and map entries come up.
        let mut b = Vec::new();
        put_len(&mut b, 2, &[0x0a, 0x01, 0xff]);
        assert_eq!(JoinResponse::decode(&b), Err(Error::Encoding));
        let mut b = Vec::new();
        put_len(&mut b, 4, &[0x0a, 0x01, 0xff]);
        assert_eq!(SessionDescription::decode(&b), Err(Error::Encoding));
        let mut b = Vec::new();
        put_len(&mut b, 4, &[0x0a]);
        assert_eq!(SessionDescription::decode(&b), Err(Error::Encoding));
        let mut b = Vec::new();
        put_len(&mut b, 1, &[0x0a]);
        assert_eq!(JoinResponse::decode(&b), Err(Error::Encoding));
        assert_eq!(IceServer::decode(&[0x0a, 0x01, 0xff]), Err(Error::Encoding)); // a url not UTF-8
        assert_eq!(ParticipantUpdate::decode(&[0x0a, 0x01, 0x0b]), Err(Error::Encoding)); // a bad repeated message
    }
}
