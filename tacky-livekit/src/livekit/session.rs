//! The client's side of LiveKit's signalling as a state machine without
//! I/O: the caller opens the WebSocket at [`Session::connect_url`], feeds
//! every binary frame it receives to [`Session::feed`], sends every frame
//! [`Session::next_frame`] gives, and acts on every [`Event`]
//! [`Session::next_event`] gives. The SDP is the media engine's; the session
//! carries it and keeps the order LiveKit wants:
//!
//! 1. `JoinResponse` ([`Event::Joined`]), then the server offers the
//!    subscriber connection ([`Event::Offer`]); the caller answers
//!    ([`Session::answer`]) and trickles ([`Session::trickle`]).
//! 2. To publish, [`Session::add_track`] for each track, then the publisher
//!    offer ([`Session::offer`]). The offer is held until the server has
//!    answered every pending `add_track` with `TrackPublished`, then sent;
//!    the server's answer is [`Event::Answer`]. A track the server does not
//!    let us publish (our `ParticipantPermission`, in the `JoinResponse` and
//!    in every update of ours) is parked instead of refused for good: it is
//!    announced the moment the permission comes, and the offer waits for it
//!    only while nothing at all is published. One the server took down
//!    ([`Event::TrackUnpublished`]) is added again by the caller, parked
//!    the same way.
//! 3. [`Session::tick`] sends a `Ping` every ping interval and says
//!    [`Event::Timeout`] once when no `Pong` came for the ping timeout.
//! 4. A resume (`LeaveRequest` with action RESUME, or a dropped socket):
//!    connect again with `connect_url(.., resume: true)`, feed the
//!    `ReconnectResponse` ([`Event::Reconnect`]), and once the connections
//!    are up again [`Session::sync_state`] tells the server what this side
//!    holds. RECONNECT is a full join from the start.

use std::collections::{BTreeMap, VecDeque};

use super::proto::{
    AddTrackRequest, IceServer, LeaveRequest, MuteTrackRequest, ParticipantInfo, ParticipantPermission, Ping,
    SessionDescription, SignalRequest, SignalResponse, SyncState, TrackInfo, TrackPublishedResponse, TrickleRequest,
    UpdateSubscription, UpdateTrackSettings, VideoLayer, disconnect_reason, encryption, leave_action, request_reason,
    target, track_source, track_type, video_quality,
};
use crate::Error;
use crate::record::{Value, record};

/// The signalling protocol version this client speaks.
pub const PROTOCOL: u32 = 17;

/// The ping interval when the server names none, ms.
const DEFAULT_PING_INTERVAL_MS: i64 = 30_000;

/// What the session says of itself in the URL.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Options {
    /// The `sdk` parameter (LiveKit's own SDKs say `js`, `rust`, ...).
    pub sdk: String,
    /// The `version` parameter.
    pub version: String,
    /// Subscribe to every track as it is published (`auto_subscribe=1`).
    pub auto_subscribe: bool,
}

impl Default for Options {
    fn default() -> Self {
        Options { sdk: "tacky".into(), version: env!("CARGO_PKG_VERSION").into(), auto_subscribe: true }
    }
}

/// Where the session is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionState {
    /// No connection asked for yet.
    Idle,
    /// A join URL was made; no `JoinResponse` yet.
    Connecting,
    /// Joined (or resumed).
    Joined,
    /// A resume URL was made; no `ReconnectResponse` yet.
    Resuming,
    /// Left, or told to disconnect: nothing more is taken but a new join.
    Closed,
}

/// The kind of a track to publish.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TrackKind {
    /// Audio.
    Audio,
    /// Video.
    Video,
}

/// What the session tells its caller, in the order it learnt it.
#[derive(Debug, Clone, PartialEq)]
pub enum Event {
    /// We are in the room.
    Joined {
        /// Our participant sid (`PA_...`), the `sid` of a resume.
        sid: String,
        /// Our identity as the JWT gave it.
        identity: String,
        /// The room's name.
        room: String,
        /// The room's sid.
        room_sid: String,
        /// The server's version.
        server_version: String,
        /// Everyone already there.
        participants: Vec<ParticipantInfo>,
        /// STUN and TURN for both connections.
        ice_servers: Vec<IceServer>,
        /// ICE on the subscriber connection first.
        subscriber_primary: bool,
        /// The trailer of server-injected frames ([`crate::e2ee::Cryptor::set_sif_trailer`]).
        sif_trailer: Vec<u8>,
        /// The codecs we may publish (MIME types).
        codecs: Vec<String>,
        /// The ping interval in force, ms.
        ping_interval_ms: i64,
        /// The ping timeout in force, ms.
        ping_timeout_ms: i64,
    },
    /// The server offers the subscriber connection: answer it.
    Offer(SessionDescription),
    /// The server answers our publisher offer.
    Answer(SessionDescription),
    /// A candidate for one of the connections.
    Trickle {
        /// `publisher` or `subscriber`.
        subscriber: bool,
        /// RTCIceCandidateInit as JSON.
        candidate: String,
        /// The last one.
        last: bool,
    },
    /// One of our tracks is published.
    TrackPublished {
        /// Our id from [`Session::add_track`].
        cid: String,
        /// The track as the SFU knows it (its sid, mid, ...).
        track: TrackInfo,
    },
    /// One of our tracks is gone: the server took it down (the permission
    /// to publish it withdrawn).
    TrackUnpublished {
        /// Our id for it, empty for a track that is none of ours.
        cid: String,
        /// Its sid.
        sid: String,
    },
    /// The server refused to publish one of our tracks, for another reason
    /// than our permission (that one is parked): it is not sent again.
    TrackRefused {
        /// Our id for it.
        cid: String,
        /// `RequestResponse.Reason`.
        reason: i32,
    },
    /// A track we subscribed to is flowing.
    TrackSubscribed {
        /// Its sid.
        sid: String,
    },
    /// Participants joined, changed or left (state DISCONNECTED 3).
    Participants(Vec<ParticipantInfo>),
    /// The server mutes one of our tracks.
    Mute {
        /// The track's sid.
        sid: String,
        /// Muted.
        muted: bool,
    },
    /// The server ends the session.
    Leave {
        /// `DisconnectReason`.
        reason: i32,
        /// [`super::proto::leave_action`]: disconnect, resume or reconnect.
        action: i32,
        /// The server allows a reconnect.
        can_reconnect: bool,
    },
    /// A resume worked.
    Reconnect {
        /// STUN and TURN, possibly new.
        ice_servers: Vec<IceServer>,
    },
    /// A fresh token for the next reconnect.
    RefreshToken(String),
    /// A ping was answered.
    Pong {
        /// Round trip, ms.
        rtt_ms: i64,
    },
    /// Who is speaking: (participant sid, level, active).
    Speakers(Vec<(String, f32, bool)>),
    /// Connection qualities: (participant sid, quality, score).
    Quality(Vec<(String, i32, f32)>),
    /// No pong for the ping timeout: the socket is as good as gone.
    Timeout,
}

fn ice_value(servers: &[IceServer]) -> Value {
    Value::List(
        servers
            .iter()
            .map(|s| {
                Value::Dict(vec![
                    ("urls".into(), Value::List(s.urls.iter().map(|u| Value::str(u.clone())).collect())),
                    ("username".into(), Value::str(s.username.clone())),
                    ("credential".into(), Value::str(s.credential.clone())),
                ])
            })
            .collect(),
    )
}

fn track_value(t: &TrackInfo) -> Value {
    Value::Dict(vec![
        ("sid".into(), Value::str(t.sid.clone())),
        ("kind".into(), Value::str(if t.kind == track_type::VIDEO { "video" } else { "audio" })),
        ("name".into(), Value::str(t.name.clone())),
        ("muted".into(), Value::bool(t.muted)),
        ("source".into(), Value::Int(i64::from(t.source))),
        ("mime".into(), Value::str(t.mime_type.clone())),
        ("mid".into(), Value::str(t.mid.clone())),
        ("width".into(), Value::Int(i64::from(t.width))),
        ("height".into(), Value::Int(i64::from(t.height))),
        ("encrypted".into(), Value::bool(t.encryption == encryption::GCM)),
    ])
}

/// `ParticipantInfo.State` by name.
fn state_name(state: i32) -> &'static str {
    match state {
        0 => "JOINING",
        1 => "JOINED",
        2 => "ACTIVE",
        3 => "DISCONNECTED",
        _ => "UNKNOWN",
    }
}

fn participants_value(ps: &[ParticipantInfo]) -> Value {
    Value::List(
        ps.iter()
            .map(|p| {
                Value::Dict(vec![
                    ("sid".into(), Value::str(p.sid.clone())),
                    ("identity".into(), Value::str(p.identity.clone())),
                    ("name".into(), Value::str(p.name.clone())),
                    ("state".into(), Value::str(state_name(p.state))),
                    ("kind".into(), Value::Int(i64::from(p.kind))),
                    ("metadata".into(), Value::str(p.metadata.clone())),
                    ("publisher".into(), Value::bool(p.is_publisher)),
                    ("tracks".into(), Value::List(p.tracks.iter().map(track_value).collect())),
                ])
            })
            .collect(),
    )
}

fn sdp_fields(sd: &SessionDescription) -> Vec<(&'static str, Value)> {
    vec![
        ("sdp", Value::str(sd.sdp.clone())),
        ("id", Value::Int(i64::from(sd.id))),
        (
            "mids",
            Value::Dict(sd.mid_to_track_id.iter().map(|(m, t)| (m.clone(), Value::str(t.clone()))).collect()),
        ),
    ]
}

impl Event {
    /// The event as a record ([`crate::record`]): a dictionary whose `type`
    /// is `Joined`, `SubscriberOffer`, `PublisherAnswer`, `Trickle`,
    /// `TrackPublished`, `TrackUnpublished`, `TrackRefused`, `TrackSubscribed`,
    /// `ParticipantUpdate`, `Mute`, `Leave`, `Reconnected`, `RefreshToken`,
    /// `Pong`, `Speakers`, `Quality` or `Timeout` (the design's names);
    /// include/tacky_livekit.h lists each one's keys.
    pub fn to_record(&self) -> Value {
        match self {
            Event::Joined {
                sid,
                identity,
                room,
                room_sid,
                server_version,
                participants,
                ice_servers,
                subscriber_primary,
                sif_trailer,
                codecs,
                ping_interval_ms,
                ping_timeout_ms,
            } => record(
                "Joined",
                vec![
                    ("sid", Value::str(sid.clone())),
                    ("identity", Value::str(identity.clone())),
                    ("room", Value::str(room.clone())),
                    ("room_sid", Value::str(room_sid.clone())),
                    ("server_version", Value::str(server_version.clone())),
                    ("participants", participants_value(participants)),
                    ("ice_servers", ice_value(ice_servers)),
                    ("subscriber_primary", Value::bool(*subscriber_primary)),
                    ("sif_trailer", Value::Bytes(sif_trailer.clone())),
                    ("codecs", Value::List(codecs.iter().map(|c| Value::str(c.clone())).collect())),
                    ("ping_interval_ms", Value::Int(*ping_interval_ms)),
                    ("ping_timeout_ms", Value::Int(*ping_timeout_ms)),
                ],
            ),
            Event::Offer(sd) => record("SubscriberOffer", sdp_fields(sd)),
            Event::Answer(sd) => record("PublisherAnswer", sdp_fields(sd)),
            Event::Trickle { subscriber, candidate, last } => record(
                "Trickle",
                vec![
                    ("target", Value::Int(i64::from(*subscriber))),
                    ("candidate", Value::str(candidate.clone())),
                    ("final", Value::bool(*last)),
                ],
            ),
            Event::TrackPublished { cid, track } => {
                record("TrackPublished", vec![("cid", Value::str(cid.clone())), ("track", track_value(track))])
            }
            Event::TrackUnpublished { cid, sid } => {
                record("TrackUnpublished", vec![("cid", Value::str(cid.clone())), ("sid", Value::str(sid.clone()))])
            }
            Event::TrackRefused { cid, reason } => record(
                "TrackRefused",
                vec![
                    ("cid", Value::str(cid.clone())),
                    (
                        "reason",
                        Value::str(match *reason {
                            request_reason::LIMIT_EXCEEDED => "LIMIT_EXCEEDED".to_string(),
                            request_reason::UNSUPPORTED_TYPE => "UNSUPPORTED_TYPE".to_string(),
                            n => n.to_string(),
                        }),
                    ),
                ],
            ),
            Event::TrackSubscribed { sid } => record("TrackSubscribed", vec![("sid", Value::str(sid.clone()))]),
            Event::Participants(ps) => record("ParticipantUpdate", vec![("participants", participants_value(ps))]),
            Event::Mute { sid, muted } => {
                record("Mute", vec![("sid", Value::str(sid.clone())), ("muted", Value::bool(*muted))])
            }
            Event::Leave { reason, action, can_reconnect } => record(
                "Leave",
                vec![
                    ("reason", Value::Int(i64::from(*reason))),
                    (
                        "action",
                        Value::str(match *action {
                            leave_action::RESUME => "RESUME",
                            leave_action::RECONNECT => "RECONNECT",
                            _ => "DISCONNECT",
                        }),
                    ),
                    ("can_reconnect", Value::bool(*can_reconnect)),
                ],
            ),
            Event::Reconnect { ice_servers } => record("Reconnected", vec![("ice_servers", ice_value(ice_servers))]),
            Event::RefreshToken(t) => record("RefreshToken", vec![("jwt", Value::str(t.clone()))]),
            Event::Pong { rtt_ms } => record("Pong", vec![("rtt_ms", Value::Int(*rtt_ms))]),
            Event::Speakers(list) => record(
                "Speakers",
                vec![(
                    "speakers",
                    Value::List(
                        list.iter()
                            .map(|(sid, level, active)| {
                                // Levels and scores as integers: per mille.
                                Value::Dict(vec![
                                    ("sid".into(), Value::str(sid.clone())),
                                    ("level".into(), Value::Int((level * 1000.0).round() as i64)),
                                    ("active".into(), Value::bool(*active)),
                                ])
                            })
                            .collect(),
                    ),
                )],
            ),
            Event::Quality(list) => record(
                "Quality",
                vec![(
                    "quality",
                    Value::List(
                        list.iter()
                            .map(|(sid, quality, score)| {
                                Value::Dict(vec![
                                    ("sid".into(), Value::str(sid.clone())),
                                    ("quality".into(), Value::Int(i64::from(*quality))),
                                    ("score".into(), Value::Int((score * 1000.0).round() as i64)),
                                ])
                            })
                            .collect(),
                    ),
                )],
            ),
            Event::Timeout => record("Timeout", vec![]),
        }
    }
}

/// The WebSocket URL of a join (or, with `resume`, of a resume of the
/// session `resume` names): `<base>/rtc?access_token=..&reconnect=1&sid=..
/// &auto_subscribe=1&sdk=..&version=..&protocol=17`, the parameters in the
/// order and form-encoding livekit-client writes them (its
/// `createConnectionParams`, the `/rtc` path of two PeerConnections).
///
/// `base` is the SFU's URL as a focus or a token service gives it: `wss://`
/// or `ws://`, or `https://` or `http://`, which become `wss://` and `ws://`
/// as livekit-client makes them. A base with a query or a fragment, another
/// scheme or no host is [`Error::Encoding`]; so is an empty token. Whether a
/// `ws://` or a private host is acceptable is the caller's policy, not this.
pub fn connect_url(base: &str, jwt: &str, options: &Options, resume: Option<&str>) -> Result<String, Error> {
    let (scheme, rest) = base.split_once("://").ok_or(Error::Encoding)?;
    let scheme = match scheme.to_ascii_lowercase().as_str() {
        "wss" | "https" => "wss",
        "ws" | "http" => "ws",
        _ => return Err(Error::Encoding),
    };
    if rest.is_empty()
        || rest.starts_with('/')
        || rest.contains(['?', '#'])
        || rest.chars().any(|c| c.is_whitespace() || c.is_control())
        || jwt.is_empty()
    {
        return Err(Error::Encoding);
    }
    let mut url = format!("{scheme}://{rest}");
    if !url.ends_with('/') {
        url.push('/');
    }
    url.push_str("rtc?access_token=");
    form(&mut url, jwt);
    if let Some(sid) = resume {
        url.push_str("&reconnect=1");
        if !sid.is_empty() {
            url.push_str("&sid=");
            form(&mut url, sid);
        }
    }
    url.push_str(if options.auto_subscribe { "&auto_subscribe=1" } else { "&auto_subscribe=0" });
    url.push_str("&sdk=");
    form(&mut url, &options.sdk);
    url.push_str("&version=");
    form(&mut url, &options.version);
    url.push_str(&format!("&protocol={PROTOCOL}"));
    Ok(url)
}

/// application/x-www-form-urlencoded, as URLSearchParams writes it.
fn form(out: &mut String, v: &str) {
    for b in v.bytes() {
        match b {
            b'a'..=b'z' | b'A'..=b'Z' | b'0'..=b'9' | b'*' | b'-' | b'.' | b'_' => out.push(char::from(b)),
            b' ' => out.push('+'),
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
}

/// The client's signalling state.
#[derive(Debug)]
pub struct Session {
    options: Options,
    state: SessionState,
    sid: String,
    identity: String,
    events: VecDeque<Event>,
    out: VecDeque<Vec<u8>>,
    /// The `add_track`s sent that the server has not published yet.
    pending: Vec<AddTrackRequest>,
    /// The `add_track`s our permission does not allow, sent once it does.
    parked: Vec<AddTrackRequest>,
    /// What the server lets us do, as it last said; unsaid is everything.
    permission: Option<ParticipantPermission>,
    /// A publisher offer waiting for `pending` to empty.
    held_offer: Option<SessionDescription>,
    /// A publisher offer went out.
    offered: bool,
    next_offer_id: u32,
    /// The server's last subscriber offer and our answer to it.
    last_offer: Option<SessionDescription>,
    last_answer: Option<SessionDescription>,
    /// Our published tracks, by sid.
    published: BTreeMap<String, TrackPublishedResponse>,
    /// Subscriptions asked for explicitly: sid -> subscribed.
    subscriptions: BTreeMap<String, bool>,
    /// Tracks paused through track settings.
    disabled: BTreeMap<String, bool>,
    ping_interval_ms: i64,
    ping_timeout_ms: i64,
    next_ping_ms: i64,
    last_pong_ms: i64,
    rtt_ms: i64,
    timed_out: bool,
}

impl Session {
    /// A session that has not connected.
    pub fn new(options: Options) -> Self {
        Session {
            options,
            state: SessionState::Idle,
            sid: String::new(),
            identity: String::new(),
            events: VecDeque::new(),
            out: VecDeque::new(),
            pending: Vec::new(),
            parked: Vec::new(),
            permission: None,
            held_offer: None,
            offered: false,
            next_offer_id: 1,
            last_offer: None,
            last_answer: None,
            published: BTreeMap::new(),
            subscriptions: BTreeMap::new(),
            disabled: BTreeMap::new(),
            ping_interval_ms: DEFAULT_PING_INTERVAL_MS,
            ping_timeout_ms: 2 * DEFAULT_PING_INTERVAL_MS,
            next_ping_ms: 0,
            last_pong_ms: 0,
            rtt_ms: 0,
            timed_out: false,
        }
    }

    /// The options it was made with.
    pub fn options(&self) -> &Options {
        &self.options
    }

    /// Where the session is.
    pub fn state(&self) -> SessionState {
        self.state
    }

    /// Our participant sid once joined, empty before.
    pub fn sid(&self) -> &str {
        &self.sid
    }

    /// Our identity once joined, empty before.
    pub fn identity(&self) -> &str {
        &self.identity
    }

    /// The URL to open the WebSocket at ([`connect_url`]). A join
    /// (`resume` false) starts the session afresh, whatever it held; a
    /// resume needs a session that joined once (its sid) and keeps what it
    /// holds, the frames queued and not sent among it: the requests made
    /// while the socket was gone (a mute, a subscription) go out on the
    /// resumed one, as LiveKit's own client queues them. A join drops them:
    /// they were for the session that is gone.
    pub fn connect_url(&mut self, base: &str, jwt: &str, resume: bool) -> Result<String, Error> {
        if resume && self.sid.is_empty() {
            return Err(Error::State);
        }
        let url = connect_url(base, jwt, &self.options, resume.then_some(self.sid.as_str()))?;
        if resume {
            self.state = SessionState::Resuming;
        } else {
            *self = Session::new(self.options.clone());
            self.state = SessionState::Connecting;
        }
        Ok(url)
    }

    /// Takes one binary WebSocket frame from the server, received at
    /// `now_ms`. A frame that does not parse is [`Error::Encoding`] and
    /// changes nothing; a frame before a connection or after the end is
    /// [`Error::State`].
    pub fn feed(&mut self, frame: &[u8], now_ms: i64) -> Result<(), Error> {
        if matches!(self.state, SessionState::Idle | SessionState::Closed) {
            return Err(Error::State);
        }
        match SignalResponse::decode(frame)? {
            SignalResponse::Join(j) => {
                let me = j.participant.unwrap_or_default();
                let room = j.room.unwrap_or_default();
                self.sid = me.sid;
                self.identity = me.identity;
                self.permission = me.permission;
                self.state = SessionState::Joined;
                self.ping_interval_ms = if j.ping_interval > 0 {
                    i64::from(j.ping_interval) * 1000
                } else {
                    DEFAULT_PING_INTERVAL_MS
                };
                self.ping_timeout_ms =
                    if j.ping_timeout > 0 { i64::from(j.ping_timeout) * 1000 } else { 2 * self.ping_interval_ms };
                self.alive(now_ms);
                self.events.push_back(Event::Joined {
                    sid: self.sid.clone(),
                    identity: self.identity.clone(),
                    room: room.name,
                    room_sid: room.sid,
                    server_version: j.server_version,
                    participants: j.other_participants,
                    ice_servers: j.ice_servers,
                    subscriber_primary: j.subscriber_primary,
                    sif_trailer: j.sif_trailer,
                    codecs: j.enabled_publish_codecs.into_iter().map(|c| c.mime).collect(),
                    ping_interval_ms: self.ping_interval_ms,
                    ping_timeout_ms: self.ping_timeout_ms,
                });
            }
            SignalResponse::Offer(sd) => {
                self.last_offer = Some(sd.clone());
                self.events.push_back(Event::Offer(sd));
            }
            SignalResponse::Answer(sd) => self.events.push_back(Event::Answer(sd)),
            SignalResponse::Trickle(t) => self.events.push_back(Event::Trickle {
                subscriber: t.target == target::SUBSCRIBER,
                candidate: t.candidate_init,
                last: t.final_,
            }),
            SignalResponse::Update(u) => {
                let mine = u.participants.iter().rev().find(|p| !self.sid.is_empty() && p.sid == self.sid);
                if let Some(permission) = mine.and_then(|p| p.permission.clone()) {
                    self.permitted(permission);
                }
                self.events.push_back(Event::Participants(u.participants));
            }
            SignalResponse::TrackPublished(p) => {
                self.pending.retain(|t| t.cid != p.cid);
                self.parked.retain(|t| t.cid != p.cid);
                let track = p.track.clone().unwrap_or_default();
                if !track.sid.is_empty() {
                    self.published.insert(track.sid.clone(), p.clone());
                }
                self.events.push_back(Event::TrackPublished { cid: p.cid, track });
                self.release_offer();
            }
            SignalResponse::TrackUnpublished(u) => self.unpublished(&u.track_sid),
            SignalResponse::RequestResponse(r) => {
                if r.reason != request_reason::OK
                    && let Some(cid) = r.add_track.map(|t| t.cid)
                    && let Some(at) = self.pending.iter().position(|t| t.cid == cid)
                {
                    // Refused for want of the permission: parked for it.
                    // Refused otherwise: it holds no offer back.
                    let track = self.pending.remove(at);
                    match r.reason {
                        request_reason::NOT_ALLOWED => self.parked.push(track),
                        request_reason::QUEUED => {}
                        reason => self.events.push_back(Event::TrackRefused { cid, reason }),
                    }
                    self.release_offer();
                }
            }
            SignalResponse::TrackSubscribed(t) => self.events.push_back(Event::TrackSubscribed { sid: t.track_sid }),
            SignalResponse::Leave(l) => {
                if l.action == leave_action::DISCONNECT {
                    self.state = SessionState::Closed;
                }
                self.events.push_back(Event::Leave { reason: l.reason, action: l.action, can_reconnect: l.can_reconnect });
            }
            SignalResponse::Mute(m) => self.events.push_back(Event::Mute { sid: m.sid, muted: m.muted }),
            SignalResponse::Reconnect(r) => {
                self.state = SessionState::Joined;
                self.alive(now_ms);
                self.events.push_back(Event::Reconnect { ice_servers: r.ice_servers });
            }
            SignalResponse::RefreshToken(t) => self.events.push_back(Event::RefreshToken(t)),
            SignalResponse::Pong(p) => self.pong(now_ms, Some(p.last_ping_timestamp)),
            SignalResponse::PongLegacy(_) => self.pong(now_ms, None),
            SignalResponse::SpeakersChanged(s) => self
                .events
                .push_back(Event::Speakers(s.speakers.into_iter().map(|s| (s.sid, s.level, s.active)).collect())),
            SignalResponse::ConnectionQuality(q) => self.events.push_back(Event::Quality(
                q.updates.into_iter().map(|u| (u.participant_sid, u.quality, u.score)).collect(),
            )),
            SignalResponse::RoomUpdate(_) | SignalResponse::Other(_) => {}
        }
        Ok(())
    }

    /// Whether our permission lets us publish `source`, as LiveKit's server
    /// reads it: no source named is every source.
    fn may_publish(&self, source: i32) -> bool {
        self.permission.as_ref().is_none_or(|p| {
            p.can_publish && (p.can_publish_sources.is_empty() || p.can_publish_sources.contains(&source))
        })
    }

    /// Our permission as the server says it now: the tracks it takes away
    /// are gone (the server's own `TrackUnpublished` may have been lost with
    /// a socket) or parked, the parked ones it allows are announced.
    fn permitted(&mut self, permission: ParticipantPermission) {
        self.permission = Some(permission);
        let gone: Vec<String> = self
            .published
            .iter()
            .filter(|(_, p)| {
                let source = p.track.as_ref().map_or(track_source::UNKNOWN, |t| t.source);
                source != track_source::UNKNOWN && !self.may_publish(source)
            })
            .map(|(sid, _)| sid.clone())
            .collect();
        for sid in gone {
            self.unpublished(&sid);
        }
        let asked = std::mem::take(&mut self.pending);
        let parked = std::mem::take(&mut self.parked);
        for track in asked {
            if self.may_publish(track.source) { self.pending.push(track) } else { self.parked.push(track) }
        }
        for track in parked {
            self.announce(track);
        }
        self.release_offer();
    }

    fn unpublished(&mut self, sid: &str) {
        let cid = self.published.remove(sid).map(|p| p.cid).unwrap_or_default();
        self.events.push_back(Event::TrackUnpublished { cid, sid: sid.into() });
    }

    /// Sends the `AddTrackRequest`, or parks it for the permission.
    fn announce(&mut self, track: AddTrackRequest) {
        if self.may_publish(track.source) {
            self.send(SignalRequest::AddTrack(track.clone()));
            self.pending.push(track);
        } else {
            self.parked.push(track);
        }
    }

    /// Sends the held offer once no announced track is unanswered. While
    /// nothing was ever published or offered and what there is waits for
    /// the permission, it stays: there is nothing to send yet.
    fn release_offer(&mut self) {
        let idle = !self.offered && self.published.is_empty() && !self.parked.is_empty();
        if self.pending.is_empty()
            && !idle
            && let Some(offer) = self.held_offer.take()
        {
            self.offered = true;
            self.send(SignalRequest::Offer(offer));
        }
    }

    fn alive(&mut self, now_ms: i64) {
        self.last_pong_ms = now_ms;
        self.next_ping_ms = now_ms.saturating_add(self.ping_interval_ms);
        self.timed_out = false;
    }

    fn pong(&mut self, now_ms: i64, ping: Option<i64>) {
        if let Some(sent) = ping.filter(|t| *t > 0 && *t <= now_ms) {
            self.rtt_ms = now_ms - sent;
        }
        self.last_pong_ms = now_ms;
        self.timed_out = false;
        self.events.push_back(Event::Pong { rtt_ms: self.rtt_ms });
    }

    /// The next event, oldest first.
    pub fn next_event(&mut self) -> Option<Event> {
        self.events.pop_front()
    }

    /// The next frame to send on the WebSocket (binary), oldest first.
    pub fn next_frame(&mut self) -> Option<Vec<u8>> {
        self.out.pop_front()
    }

    fn send(&mut self, r: SignalRequest) {
        self.out.push_back(r.encode());
    }

    fn live(&self) -> Result<(), Error> {
        match self.state {
            SessionState::Connecting | SessionState::Joined | SessionState::Resuming => Ok(()),
            SessionState::Idle | SessionState::Closed => Err(Error::State),
        }
    }

    /// Announces a track we will publish, `cid` our own id for it until the
    /// server names it in [`Event::TrackPublished`]. Video goes with one
    /// layer of its size (no simulcast, see [`Session::add_track_layers`]);
    /// `encrypted` asks for GCM, LiveKit's
    /// frame encryption ([`crate::e2ee`]). A track our permission does not
    /// allow goes out once it does. An empty or repeated pending cid is
    /// [`Error::Argument`].
    #[allow(clippy::too_many_arguments)]
    pub fn add_track(
        &mut self,
        cid: &str,
        name: &str,
        kind: TrackKind,
        source: i32,
        width: u32,
        height: u32,
        muted: bool,
        stereo: bool,
        disable_dtx: bool,
        encrypted: bool,
    ) -> Result<(), Error> {
        self.add_track_layers(cid, name, kind, source, width, height, muted, stereo, disable_dtx, encrypted, 1)
    }

    /// [`Session::add_track`] for a video track sent as `layers` simulcast
    /// layers (1 to 3; audio takes 1 alone): the request names them lowest
    /// first, as the publisher's encodings go (rids `q`, `h`, `f`): quality
    /// LOW, MEDIUM, HIGH by their place, each half the width and height of
    /// the next, the last `width` x `height`. Anything else is
    /// [`Error::Argument`].
    #[allow(clippy::too_many_arguments)]
    pub fn add_track_layers(
        &mut self,
        cid: &str,
        name: &str,
        kind: TrackKind,
        source: i32,
        width: u32,
        height: u32,
        muted: bool,
        stereo: bool,
        disable_dtx: bool,
        encrypted: bool,
        layers: u32,
    ) -> Result<(), Error> {
        self.live()?;
        if cid.is_empty() || self.pending.iter().chain(&self.parked).any(|t| t.cid == cid) {
            return Err(Error::Argument);
        }
        if layers == 0 || layers > 3 || (kind != TrackKind::Video && layers != 1) {
            return Err(Error::Argument);
        }
        let video = kind == TrackKind::Video;
        self.announce(AddTrackRequest {
            cid: cid.into(),
            name: name.into(),
            kind: if video { track_type::VIDEO } else { track_type::AUDIO },
            width: if video { width } else { 0 },
            height: if video { height } else { 0 },
            muted,
            disable_dtx: !video && disable_dtx,
            source,
            layers: if video && layers > 1 {
                const QUALITIES: [i32; 3] = [video_quality::LOW, video_quality::MEDIUM, video_quality::HIGH];
                (0..layers)
                    .map(|i| {
                        let shift = layers - 1 - i;
                        VideoLayer {
                            quality: QUALITIES[i as usize],
                            width: width >> shift,
                            height: height >> shift,
                            ..Default::default()
                        }
                    })
                    .collect()
            } else if video {
                vec![VideoLayer { quality: video_quality::HIGH, width, height, ..Default::default() }]
            } else {
                Vec::new()
            },
            stereo: !video && stereo,
            // An encrypted track's audio goes without RED: the SFU reads a
            // RED payload, which a frame cipher hides (lane CE, 2026-11-27:
            // a native sender's encrypted RED never decoded at a browser).
            disable_red: !video && encrypted,
            encryption: if encrypted { encryption::GCM } else { encryption::NONE },
        });
        Ok(())
    }

    /// Our offer on the publisher connection; held until every pending
    /// `add_track` is published, then sent; held too while our permission
    /// allows none of our tracks and none was ever published. A later offer
    /// replaces a held one. Returns the offer's id, which the server's answer repeats.
    pub fn offer(&mut self, sdp: &str) -> Result<u32, Error> {
        self.live()?;
        let id = self.next_offer_id;
        self.next_offer_id = self.next_offer_id.wrapping_add(1).max(1);
        let sd = SessionDescription { kind: "offer".into(), sdp: sdp.into(), id, ..Default::default() };
        self.held_offer = Some(sd);
        self.release_offer();
        Ok(id)
    }

    /// Our answer to the server's last subscriber offer (its id repeated).
    pub fn answer(&mut self, sdp: &str) -> Result<(), Error> {
        self.live()?;
        let id = self.last_offer.as_ref().map_or(0, |o| o.id);
        let sd = SessionDescription { kind: "answer".into(), sdp: sdp.into(), id, ..Default::default() };
        self.last_answer = Some(sd.clone());
        self.send(SignalRequest::Answer(sd));
        Ok(())
    }

    /// A local candidate (RTCIceCandidateInit as JSON) for the subscriber
    /// connection or the publisher's; `last` for the end of candidates.
    pub fn trickle(&mut self, subscriber: bool, candidate: &str, last: bool) -> Result<(), Error> {
        self.live()?;
        self.send(SignalRequest::Trickle(TrickleRequest {
            candidate_init: candidate.into(),
            target: if subscriber { target::SUBSCRIBER } else { target::PUBLISHER },
            final_: last,
        }));
        Ok(())
    }

    /// We publish `cid` no more: one parked for our permission is not
    /// announced when that comes. Nothing for a track announced already.
    pub fn drop_track(&mut self, cid: &str) -> Result<(), Error> {
        self.live()?;
        self.parked.retain(|t| t.cid != cid);
        self.release_offer();
        Ok(())
    }

    /// Mutes or unmutes one of our published tracks.
    pub fn mute(&mut self, sid: &str, muted: bool) -> Result<(), Error> {
        self.live()?;
        self.send(SignalRequest::Mute(MuteTrackRequest { sid: sid.into(), muted }));
        Ok(())
    }

    /// Subscribes to tracks, or unsubscribes from them (remembered for a
    /// resume's sync state).
    pub fn subscribe(&mut self, sids: &[&str], subscribe: bool) -> Result<(), Error> {
        self.live()?;
        for s in sids {
            self.subscriptions.insert((*s).to_string(), subscribe);
        }
        self.send(SignalRequest::Subscription(UpdateSubscription {
            track_sids: sids.iter().map(|s| (*s).to_string()).collect(),
            subscribe,
        }));
        Ok(())
    }

    /// What we want of a subscribed track: paused, and the quality or size.
    pub fn track_settings(&mut self, sid: &str, disabled: bool, quality: i32, width: u32, height: u32) -> Result<(), Error> {
        self.live()?;
        self.disabled.insert(sid.to_string(), disabled);
        self.send(SignalRequest::TrackSetting(UpdateTrackSettings {
            track_sids: vec![sid.into()],
            disabled,
            quality,
            width,
            height,
        }));
        Ok(())
    }

    /// We leave: the `LeaveRequest` is queued, and the session closes.
    pub fn leave(&mut self) -> Result<(), Error> {
        self.live()?;
        self.send(SignalRequest::Leave(LeaveRequest {
            can_reconnect: false,
            reason: disconnect_reason::CLIENT_INITIATED,
            action: leave_action::DISCONNECT,
        }));
        self.state = SessionState::Closed;
        Ok(())
    }

    /// After a resume, what this side holds: the subscriber connection's
    /// last offer and answer, the subscriptions asked for against the
    /// automatic default, the tracks we publish and those we paused.
    pub fn sync_state(&mut self) -> Result<(), Error> {
        self.live()?;
        let wanted = !self.options.auto_subscribe;
        let sync = SyncState {
            answer: self.last_answer.clone(),
            subscription: Some(UpdateSubscription {
                track_sids: self.subscriptions.iter().filter(|(_, s)| **s == wanted).map(|(t, _)| t.clone()).collect(),
                subscribe: wanted,
            }),
            publish_tracks: self.published.values().cloned().collect(),
            offer: self.last_offer.clone(),
            track_sids_disabled: self.disabled.iter().filter(|(_, d)| **d).map(|(t, _)| t.clone()).collect(),
        };
        self.send(SignalRequest::SyncState(sync));
        Ok(())
    }

    /// The clock: a `Ping` when the interval is up, and [`Event::Timeout`]
    /// once when the last pong is older than the timeout. Only while joined.
    pub fn tick(&mut self, now_ms: i64) {
        if self.state != SessionState::Joined {
            return;
        }
        if now_ms >= self.next_ping_ms {
            self.send(SignalRequest::Ping(Ping { timestamp: now_ms, rtt: self.rtt_ms }));
            self.next_ping_ms = now_ms.saturating_add(self.ping_interval_ms);
        }
        if !self.timed_out && now_ms.saturating_sub(self.last_pong_ms) > self.ping_timeout_ms {
            self.timed_out = true;
            self.events.push_back(Event::Timeout);
        }
    }
}
