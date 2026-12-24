//! The signalling state machine against a scripted server: the frames it
//! writes are read back with the protobuf code of the server's side, and
//! the server's answers are built the same way. The byte layout itself is
//! held to protoc's in src/livekit/proto.rs's tests.
#![allow(clippy::indexing_slicing)]

use tacky_livekit::Error;
use tacky_livekit::livekit::proto::*;
use tacky_livekit::livekit::{Event, Options, Session, SessionState, TrackKind, connect_url};
use tacky_livekit::record::Value;

fn sent(s: &mut Session) -> Vec<SignalRequest> {
    std::iter::from_fn(|| s.next_frame()).map(|f| SignalRequest::decode(&f).unwrap().unwrap()).collect()
}

fn events(s: &mut Session) -> Vec<Event> {
    std::iter::from_fn(|| s.next_event()).collect()
}

fn join_response() -> SignalResponse {
    SignalResponse::Join(JoinResponse {
        room: Some(Room { sid: "RM_1".into(), name: "!room:example.org".into(), num_participants: 2 }),
        participant: Some(ParticipantInfo { sid: "PA_me".into(), identity: "@ann:a.test:DEV".into(), ..Default::default() }),
        other_participants: vec![ParticipantInfo {
            sid: "PA_bob".into(),
            identity: "@bob:b.test:BOB".into(),
            tracks: vec![TrackInfo { sid: "TR_b".into(), kind: track_type::VIDEO, encryption: encryption::GCM, ..Default::default() }],
            ..Default::default()
        }],
        ice_servers: vec![IceServer { urls: vec!["turn:t".into()], username: "u".into(), credential: "c".into() }],
        subscriber_primary: true,
        ping_interval: 5,
        ping_timeout: 15,
        sif_trailer: vec![1, 2, 3],
        enabled_publish_codecs: vec![Codec { mime: "video/VP8".into(), fmtp_line: String::new() }],
        ..Default::default()
    })
}

fn joined() -> Session {
    let mut s = Session::new(Options::default());
    s.connect_url("wss://sfu.example", "jwt", false).unwrap();
    s.feed(&join_response().encode(), 1000).unwrap();
    s
}

#[test]
fn urls() {
    let o = Options { sdk: "tacky".into(), version: "1.3.0".into(), auto_subscribe: true };
    assert_eq!(
        connect_url("wss://sfu.example", "a.b.c", &o, None).unwrap(),
        "wss://sfu.example/rtc?access_token=a.b.c&auto_subscribe=1&sdk=tacky&version=1.3.0&protocol=17"
    );
    assert_eq!(
        connect_url("https://sfu.example/livekit/sfu/", "t+/=", &Options { auto_subscribe: false, ..o.clone() }, Some("PA_x y")).unwrap(),
        "wss://sfu.example/livekit/sfu/rtc?access_token=t%2B%2F%3D&reconnect=1&sid=PA_x+y&auto_subscribe=0&sdk=tacky&version=1.3.0&protocol=17"
    );
    assert_eq!(connect_url("http://h:7880", "t", &o, Some("")).unwrap(), "ws://h:7880/rtc?access_token=t&reconnect=1&auto_subscribe=1&sdk=tacky&version=1.3.0&protocol=17");
    assert!(connect_url("WS://h", "t", &o, None).unwrap().starts_with("ws://h/rtc?"));
    for bad in ["ftp://h", "wss://", "wss:///path", "wss://h/?q=1", "wss://h#f", "nohost", "wss://h p", "wss://h\n"] {
        assert_eq!(connect_url(bad, "t", &o, None), Err(Error::Encoding), "{bad}");
    }
    assert_eq!(connect_url("wss://h", "", &o, None), Err(Error::Encoding));
}

#[test]
fn join_and_subscriber_offer() {
    let mut s = Session::new(Options::default());
    assert_eq!(s.state(), SessionState::Idle);
    assert_eq!(s.feed(&join_response().encode(), 0), Err(Error::State));
    assert_eq!(s.answer("v=0"), Err(Error::State));
    assert_eq!(s.connect_url("wss://h", "t", true), Err(Error::State)); // nothing to resume
    let url = s.connect_url("wss://sfu.example", "jwt", false).unwrap();
    assert!(url.ends_with("&protocol=17"));
    assert_eq!(s.state(), SessionState::Connecting);
    assert_eq!(s.feed(b"\xff", 0), Err(Error::Encoding));
    s.feed(&join_response().encode(), 1000).unwrap();
    assert_eq!(s.state(), SessionState::Joined);
    assert_eq!((s.sid(), s.identity()), ("PA_me", "@ann:a.test:DEV"));
    let ev = events(&mut s);
    let Event::Joined { participants, sif_trailer, codecs, ping_interval_ms, ping_timeout_ms, subscriber_primary, .. } = &ev[0]
    else {
        panic!("{ev:?}")
    };
    assert_eq!(participants[0].identity, "@bob:b.test:BOB");
    assert_eq!((sif_trailer.as_slice(), codecs.as_slice()), (&[1u8, 2, 3][..], &["video/VP8".to_string()][..]));
    assert_eq!((*ping_interval_ms, *ping_timeout_ms, *subscriber_primary), (5000, 15000, true));
    let r = ev[0].to_record();
    assert_eq!(r.get("type").and_then(Value::as_str), Some("Joined"));
    assert_eq!(r.get("room").and_then(Value::as_str), Some("!room:example.org"));
    let p = &r.get("participants").and_then(Value::as_list).unwrap()[0];
    let t = &p.get("tracks").and_then(Value::as_list).unwrap()[0];
    assert_eq!(t.get("kind").and_then(Value::as_str), Some("video"));
    assert_eq!(t.get("encrypted").and_then(Value::as_int), Some(1));
    assert_eq!(Value::decode(&r.encode()), Some(r));

    let offer = SessionDescription {
        kind: "offer".into(),
        sdp: "v=0 sub".into(),
        id: 4,
        mid_to_track_id: [("0".into(), "TR_b".into())].into_iter().collect(),
    };
    s.feed(&SignalResponse::Offer(offer.clone()).encode(), 1100).unwrap();
    assert_eq!(events(&mut s), [Event::Offer(offer)]);
    s.answer("v=0 answer").unwrap();
    s.trickle(true, "{\"candidate\":\"c\"}", false).unwrap();
    assert_eq!(
        sent(&mut s),
        [
            SignalRequest::Answer(SessionDescription { kind: "answer".into(), sdp: "v=0 answer".into(), id: 4, ..Default::default() }),
            SignalRequest::Trickle(TrickleRequest { candidate_init: "{\"candidate\":\"c\"}".into(), target: target::SUBSCRIBER, final_: false }),
        ]
    );
    s.feed(&SignalResponse::Trickle(TrickleRequest { candidate_init: "x".into(), target: 0, final_: true }).encode(), 0).unwrap();
    assert_eq!(events(&mut s), [Event::Trickle { subscriber: false, candidate: "x".into(), last: true }]);
}

#[test]
fn a_video_track_is_announced_with_its_simulcast_layers() {
    let mut s = joined();
    events(&mut s);
    s.add_track_layers("cam3", "camera", TrackKind::Video, track_source::CAMERA, 1280, 720, false, false, false, true, 3)
        .unwrap();
    s.add_track_layers("cam2", "camera", TrackKind::Video, track_source::CAMERA, 640, 480, false, false, false, true, 2)
        .unwrap();
    s.add_track_layers("cam1", "camera", TrackKind::Video, track_source::CAMERA, 640, 480, false, false, false, true, 1)
        .unwrap();
    // No layers, more than three, or layers of an audio track: refused, nothing pending.
    for (cid, kind, layers) in [("x0", TrackKind::Video, 0), ("x4", TrackKind::Video, 4), ("xa", TrackKind::Audio, 2)] {
        assert_eq!(s.add_track_layers(cid, "n", kind, 1, 640, 480, false, false, false, true, layers), Err(Error::Argument));
    }
    s.add_track_layers("xa", "mic", TrackKind::Audio, track_source::MICROPHONE, 0, 0, false, false, false, true, 1).unwrap();
    let adds = sent(&mut s);
    assert_eq!(adds.len(), 4);
    let layers = |r: &SignalRequest| {
        let SignalRequest::AddTrack(a) = r else { panic!() };
        a.layers.iter().map(|l| (l.quality, l.width, l.height)).collect::<Vec<_>>()
    };
    use tacky_livekit::livekit::proto::video_quality::{HIGH, LOW, MEDIUM};
    assert_eq!(layers(&adds[0]), [(LOW, 320, 180), (MEDIUM, 640, 360), (HIGH, 1280, 720)]);
    assert_eq!(layers(&adds[1]), [(LOW, 320, 240), (MEDIUM, 640, 480)]);
    assert_eq!(layers(&adds[2]), [(HIGH, 640, 480)]);
    assert!(layers(&adds[3]).is_empty());
    let SignalRequest::AddTrack(a) = &adds[0] else { panic!() };
    assert_eq!((a.width, a.height), (1280, 720));
}

#[test]
fn publisher_offer_waits_for_every_track() {
    let mut s = joined();
    events(&mut s);
    s.add_track("mic", "microphone", TrackKind::Audio, track_source::MICROPHONE, 0, 0, false, true, true, true).unwrap();
    s.add_track("cam", "camera", TrackKind::Video, track_source::CAMERA, 640, 360, true, true, true, true).unwrap();
    assert_eq!(s.add_track("cam", "again", TrackKind::Video, 1, 1, 1, false, false, false, false), Err(Error::Argument));
    assert_eq!(s.add_track("", "none", TrackKind::Video, 1, 1, 1, false, false, false, false), Err(Error::Argument));
    let adds = sent(&mut s);
    let SignalRequest::AddTrack(a) = &adds[0] else { panic!() };
    assert_eq!((a.kind, a.stereo, a.disable_dtx, a.width, a.encryption), (track_type::AUDIO, true, true, 0, encryption::GCM));
    let SignalRequest::AddTrack(v) = &adds[1] else { panic!() };
    assert_eq!((v.kind, v.stereo, v.muted, v.layers.len(), v.layers[0].width), (track_type::VIDEO, false, true, 1, 640));
    // The offer is held while tracks are pending; a newer one replaces it.
    assert_eq!(s.offer("v=0 first").unwrap(), 1);
    assert_eq!(s.offer("v=0 pub").unwrap(), 2);
    assert!(sent(&mut s).is_empty());
    let published = |cid: &str, sid: &str| {
        SignalResponse::TrackPublished(TrackPublishedResponse {
            cid: cid.into(),
            track: Some(TrackInfo { sid: sid.into(), ..Default::default() }),
        })
        .encode()
    };
    s.feed(&published("mic", "TR_mic"), 0).unwrap();
    assert!(sent(&mut s).is_empty());
    s.feed(&published("cam", "TR_cam"), 0).unwrap();
    assert_eq!(
        sent(&mut s),
        [SignalRequest::Offer(SessionDescription { kind: "offer".into(), sdp: "v=0 pub".into(), id: 2, ..Default::default() })]
    );
    let ev = events(&mut s);
    assert!(matches!(&ev[0], Event::TrackPublished { cid, track } if cid == "mic" && track.sid == "TR_mic"));
    // With nothing pending, an offer goes at once.
    s.offer("v=0 again").unwrap();
    assert_eq!(sent(&mut s).len(), 1);
    let answer = SessionDescription { kind: "answer".into(), sdp: "v=0 a".into(), id: 3, ..Default::default() };
    s.feed(&SignalResponse::Answer(answer.clone()).encode(), 0).unwrap();
    assert_eq!(events(&mut s), [Event::Answer(answer)]);
    // Our track unpublished, then the other requests.
    s.feed(&SignalResponse::TrackUnpublished(TrackUnpublishedResponse { track_sid: "TR_mic".into() }).encode(), 0).unwrap();
    s.mute("TR_cam", true).unwrap();
    s.subscribe(&["TR_b"], false).unwrap();
    s.track_settings("TR_b", true, video_quality::LOW, 320, 180).unwrap();
    assert_eq!(
        sent(&mut s),
        [
            SignalRequest::Mute(MuteTrackRequest { sid: "TR_cam".into(), muted: true }),
            SignalRequest::Subscription(UpdateSubscription { track_sids: vec!["TR_b".into()], subscribe: false }),
            SignalRequest::TrackSetting(UpdateTrackSettings {
                track_sids: vec!["TR_b".into()],
                disabled: true,
                quality: video_quality::LOW,
                width: 320,
                height: 180
            }),
        ]
    );
    assert_eq!(events(&mut s), [Event::TrackUnpublished { cid: "mic".into(), sid: "TR_mic".into() }]);
}

/// Our own participant with the permission to publish `sources`, or none.
fn me(sources: &[i32]) -> ParticipantInfo {
    ParticipantInfo {
        sid: "PA_me".into(),
        identity: "@ann:a.test:DEV".into(),
        permission: Some(ParticipantPermission {
            can_subscribe: true,
            can_publish: !sources.is_empty(),
            can_publish_sources: sources.to_vec(),
        }),
        ..Default::default()
    }
}

fn joined_with(sources: &[i32]) -> Session {
    let SignalResponse::Join(mut j) = join_response() else { unreachable!() };
    j.participant = Some(me(sources));
    let mut s = Session::new(Options::default());
    s.connect_url("wss://sfu.example", "jwt", false).unwrap();
    s.feed(&SignalResponse::Join(j).encode(), 0).unwrap();
    events(&mut s);
    s
}

fn permit(s: &mut Session, sources: &[i32]) {
    s.feed(&SignalResponse::Update(ParticipantUpdate { participants: vec![me(sources)] }).encode(), 0).unwrap();
}

fn published(s: &mut Session, cid: &str, sid: &str, source: i32) {
    let track = Some(TrackInfo { sid: sid.into(), source, ..Default::default() });
    s.feed(&SignalResponse::TrackPublished(TrackPublishedResponse { cid: cid.into(), track }).encode(), 0).unwrap();
}

fn add(s: &mut Session, cid: &str, kind: TrackKind, source: i32) {
    s.add_track(cid, cid, kind, source, 0, 0, false, false, false, false).unwrap();
}

/// What went out, in short: `add CID`, `offer SDP`.
fn asked(s: &mut Session) -> Vec<String> {
    sent(s)
        .into_iter()
        .map(|r| match r {
            SignalRequest::AddTrack(t) => format!("add {}", t.cid),
            SignalRequest::Offer(o) => format!("offer {}", o.sdp),
            other => format!("{other:?}"),
        })
        .collect()
}

const MIC: i32 = track_source::MICROPHONE;
const CAM: i32 = track_source::CAMERA;

#[test]
fn a_microphone_joined_without_the_permission_is_published_when_it_comes() {
    let mut s = joined_with(&[]);
    add(&mut s, "audio", TrackKind::Audio, MIC);
    s.offer("v=0 a").unwrap();
    assert!(asked(&mut s).is_empty());
    assert_eq!(s.add_track("audio", "", TrackKind::Audio, MIC, 0, 0, false, false, false, false), Err(Error::Argument));
    // Somebody else's permission is not ours, nor is one for the camera.
    let bob = ParticipantInfo { sid: "PA_bob".into(), ..me(&[MIC]) };
    s.feed(&SignalResponse::Update(ParticipantUpdate { participants: vec![bob] }).encode(), 0).unwrap();
    permit(&mut s, &[CAM]);
    assert!(asked(&mut s).is_empty());
    permit(&mut s, &[MIC, CAM]);
    assert_eq!(asked(&mut s), ["add audio"]);
    permit(&mut s, &[MIC, CAM]);
    assert!(asked(&mut s).is_empty());
    published(&mut s, "audio", "TR_a", MIC);
    assert_eq!(asked(&mut s), ["offer v=0 a"]);
}

#[test]
fn a_parked_microphone_does_not_hold_the_cameras_offer_back() {
    let mut s = joined_with(&[CAM]);
    add(&mut s, "audio", TrackKind::Audio, MIC);
    add(&mut s, "video", TrackKind::Video, CAM);
    s.offer("v=0 av").unwrap();
    assert_eq!(asked(&mut s), ["add video"]);
    published(&mut s, "video", "TR_v", CAM);
    assert_eq!(asked(&mut s), ["offer v=0 av"]);
    // can_publish with no source named is every source.
    let every = ParticipantInfo {
        permission: Some(ParticipantPermission { can_publish: true, ..Default::default() }),
        ..me(&[])
    };
    s.feed(&SignalResponse::Update(ParticipantUpdate { participants: vec![every] }).encode(), 0).unwrap();
    assert_eq!(asked(&mut s), ["add audio"]);
}

#[test]
fn a_parked_screen_whose_share_ended_is_not_published_by_the_permission() {
    let mut s = joined_with(&[MIC]);
    add(&mut s, "audio", TrackKind::Audio, MIC);
    published(&mut s, "audio", "TR_a", MIC);
    asked(&mut s);
    add(&mut s, "screen", TrackKind::Video, track_source::SCREEN_SHARE);
    s.drop_track("screen").unwrap();
    permit(&mut s, &[MIC, track_source::SCREEN_SHARE]);
    assert!(asked(&mut s).is_empty());
    // Shared again it goes out; one sent already is the server's to answer.
    add(&mut s, "screen", TrackKind::Video, track_source::SCREEN_SHARE);
    s.drop_track("screen").unwrap();
    assert_eq!(asked(&mut s), ["add screen"]);
    assert_eq!(s.add_track("screen", "", TrackKind::Video, 3, 0, 0, false, false, false, false), Err(Error::Argument));
}

#[test]
fn a_track_the_server_refuses_is_parked_or_dropped() {
    // A server that says nothing of our permission, only the refusal.
    let refuse = |s: &mut Session, reason| {
        let add_track = Some(AddTrackRequest { cid: "audio".into(), ..Default::default() });
        s.feed(&SignalResponse::RequestResponse(RequestResponse { reason, add_track }).encode(), 0).unwrap();
    };
    let mut s = joined();
    add(&mut s, "audio", TrackKind::Audio, MIC);
    s.offer("v=0 a").unwrap();
    assert_eq!(asked(&mut s), ["add audio"]);
    refuse(&mut s, request_reason::NOT_ALLOWED);
    assert!(asked(&mut s).is_empty());
    permit(&mut s, &[MIC]);
    assert_eq!(asked(&mut s), ["add audio"]);
    // Refused for another reason (too many tracks): the offer goes without.
    events(&mut s);
    refuse(&mut s, request_reason::LIMIT_EXCEEDED);
    assert_eq!(asked(&mut s), ["offer v=0 a"]);
    let e = events(&mut s);
    assert_eq!(e, [Event::TrackRefused { cid: "audio".into(), reason: request_reason::LIMIT_EXCEEDED }]);
    assert_eq!(e[0].to_record().get("reason").and_then(Value::as_str), Some("LIMIT_EXCEEDED"));
    // An answer about no track that waits, and one only put off, say nothing.
    refuse(&mut s, request_reason::LIMIT_EXCEEDED);
    add(&mut s, "audio", TrackKind::Audio, MIC);
    refuse(&mut s, request_reason::QUEUED);
    assert!(events(&mut s).is_empty());
}

#[test]
fn a_permission_taken_away_and_given_back() {
    let mut s = joined_with(&[MIC, CAM]);
    add(&mut s, "audio", TrackKind::Audio, MIC);
    s.offer("v=0 a").unwrap();
    published(&mut s, "audio", "TR_a", MIC);
    assert_eq!(asked(&mut s), ["add audio", "offer v=0 a"]);
    events(&mut s);
    // The server's order: the track gone, then our participant.
    s.feed(&SignalResponse::TrackUnpublished(TrackUnpublishedResponse { track_sid: "TR_a".into() }).encode(), 0).unwrap();
    assert_eq!(events(&mut s), [Event::TrackUnpublished { cid: "audio".into(), sid: "TR_a".into() }]);
    // Added again at once, before the permission was heard of: refused.
    add(&mut s, "audio", TrackKind::Audio, MIC);
    permit(&mut s, &[CAM]);
    assert_eq!(asked(&mut s), ["add audio"]);
    // An offer that takes the line down goes out: the connection is up.
    s.offer("v=0 inactive").unwrap();
    assert_eq!(asked(&mut s), ["offer v=0 inactive"]);
    permit(&mut s, &[MIC, CAM]);
    assert_eq!(asked(&mut s), ["add audio"]);
    published(&mut s, "audio", "TR_a2", MIC);
    events(&mut s);
    // The server's word lost with a socket: the permission alone tells it.
    permit(&mut s, &[CAM]);
    assert_eq!(events(&mut s)[0], Event::TrackUnpublished { cid: "audio".into(), sid: "TR_a2".into() });
    s.feed(&SignalResponse::TrackUnpublished(TrackUnpublishedResponse { track_sid: "TR_a2".into() }).encode(), 0).unwrap();
    assert_eq!(events(&mut s), [Event::TrackUnpublished { cid: String::new(), sid: "TR_a2".into() }]);
}

#[test]
fn server_events_become_records() {
    let mut s = joined();
    events(&mut s);
    for r in [
        SignalResponse::Update(ParticipantUpdate {
            participants: vec![ParticipantInfo { sid: "PA_c".into(), identity: "c".into(), state: 3, ..Default::default() }],
        }),
        SignalResponse::TrackSubscribed(TrackSubscribed { track_sid: "TR_b".into() }),
        SignalResponse::Mute(MuteTrackRequest { sid: "TR_cam".into(), muted: true }),
        SignalResponse::RefreshToken("new.jwt".into()),
        SignalResponse::SpeakersChanged(SpeakersChanged { speakers: vec![SpeakerInfo { sid: "PA_bob".into(), level: 0.25, active: true }] }),
        SignalResponse::ConnectionQuality(ConnectionQualityUpdate {
            updates: vec![ConnectionQualityInfo { participant_sid: "PA_bob".into(), quality: 2, score: 4.5 }],
        }),
        SignalResponse::RoomUpdate(RoomUpdate::default()),
        SignalResponse::Other(25),
    ] {
        s.feed(&r.encode(), 0).unwrap();
    }
    let records: Vec<Value> = events(&mut s).iter().map(Event::to_record).collect();
    let types: Vec<&str> = records.iter().map(|r| r.get("type").and_then(Value::as_str).unwrap()).collect();
    assert_eq!(types, ["ParticipantUpdate", "TrackSubscribed", "Mute", "RefreshToken", "Speakers", "Quality"]);
    let speaker = &records[4].get("speakers").and_then(Value::as_list).unwrap()[0];
    assert_eq!(speaker.get("level").and_then(Value::as_int), Some(250));
    let q = &records[5].get("quality").and_then(Value::as_list).unwrap()[0];
    assert_eq!(q.get("score").and_then(Value::as_int), Some(4500));
    assert_eq!(records[3].get("jwt").and_then(Value::as_str), Some("new.jwt"));
    let gone = &records[0].get("participants").and_then(Value::as_list).unwrap()[0];
    assert_eq!(gone.get("state").and_then(Value::as_str), Some("DISCONNECTED"));
    let t = Event::Trickle { subscriber: true, candidate: "{}".into(), last: false }.to_record();
    assert_eq!((t.get("type").and_then(Value::as_str), t.get("target").and_then(Value::as_int)), (Some("Trickle"), Some(1)));
    for (state, name) in [(0, "JOINING"), (1, "JOINED"), (2, "ACTIVE"), (9, "UNKNOWN")] {
        let p = Event::Participants(vec![ParticipantInfo { state, ..Default::default() }]).to_record();
        assert_eq!(p.get("participants").and_then(Value::as_list).unwrap()[0].get("state").and_then(Value::as_str), Some(name));
    }
}

#[test]
fn pings_pongs_and_the_timeout() {
    let mut s = joined();
    events(&mut s);
    s.tick(5999);
    assert!(sent(&mut s).is_empty());
    s.tick(6000);
    assert_eq!(sent(&mut s), [SignalRequest::Ping(Ping { timestamp: 6000, rtt: 0 })]);
    s.feed(&SignalResponse::Pong(Pong { last_ping_timestamp: 6000, timestamp: 1 }).encode(), 6040).unwrap();
    assert_eq!(events(&mut s), [Event::Pong { rtt_ms: 40 }]);
    s.tick(11_000);
    assert_eq!(sent(&mut s), [SignalRequest::Ping(Ping { timestamp: 11_000, rtt: 40 })]);
    // The old pong keeps the last rtt.
    s.feed(&SignalResponse::PongLegacy(5).encode(), 11_010).unwrap();
    assert_eq!(events(&mut s), [Event::Pong { rtt_ms: 40 }]);
    // No pong for 15 s after the last one: one Timeout, then quiet.
    s.tick(26_010);
    assert!(events(&mut s).is_empty());
    s.tick(26_011);
    s.tick(30_000);
    assert_eq!(events(&mut s), [Event::Timeout]);
    assert_eq!(Event::Timeout.to_record().get("type").and_then(Value::as_str), Some("Timeout"));
    // A server that names no interval gets the default of 30 s.
    let mut d = Session::new(Options::default());
    d.connect_url("wss://h", "t", false).unwrap();
    d.feed(&SignalResponse::Join(JoinResponse::default()).encode(), 0).unwrap();
    d.tick(29_999);
    assert!(sent(&mut d).is_empty());
    d.tick(30_000);
    assert_eq!(sent(&mut d).len(), 1);
    // Not joined: nothing.
    let mut idle = Session::new(Options::default());
    idle.tick(1_000_000);
    assert!(idle.next_frame().is_none());
}

#[test]
fn resume_and_sync_state() {
    let mut s = joined();
    events(&mut s);
    let offer = SessionDescription { kind: "offer".into(), sdp: "o".into(), id: 9, ..Default::default() };
    s.feed(&SignalResponse::Offer(offer.clone()).encode(), 0).unwrap();
    s.answer("a").unwrap();
    s.add_track("mic", "m", TrackKind::Audio, 2, 0, 0, false, false, false, true).unwrap();
    s.feed(
        &SignalResponse::TrackPublished(TrackPublishedResponse {
            cid: "mic".into(),
            track: Some(TrackInfo { sid: "TR_mic".into(), ..Default::default() }),
        })
        .encode(),
        0,
    )
    .unwrap();
    s.subscribe(&["TR_x", "TR_y"], false).unwrap();
    s.subscribe(&["TR_y"], true).unwrap();
    s.track_settings("TR_z", true, 0, 0, 0).unwrap();
    s.trickle(false, "c", false).unwrap();
    sent(&mut s);
    // The server asks for a resume.
    s.feed(&SignalResponse::Leave(LeaveRequest { can_reconnect: true, reason: 9, action: leave_action::RESUME }).encode(), 0).unwrap();
    assert_eq!(s.state(), SessionState::Joined);
    let url = s.connect_url("wss://sfu.example", "jwt2", true).unwrap();
    assert!(url.contains("&reconnect=1&sid=PA_me&"));
    assert_eq!(s.state(), SessionState::Resuming);
    assert!(s.next_frame().is_none());
    s.feed(&SignalResponse::Reconnect(ReconnectResponse { ice_servers: vec![], last_message_seq: 0 }).encode(), 50).unwrap();
    assert_eq!(s.state(), SessionState::Joined);
    let ev = events(&mut s);
    assert!(matches!(ev.last(), Some(Event::Reconnect { .. })));
    let leave = ev.iter().find(|e| matches!(e, Event::Leave { .. })).unwrap().to_record();
    assert_eq!(leave.get("action").and_then(Value::as_str), Some("RESUME"));
    s.sync_state().unwrap();
    let frames: [SignalRequest; 1] = sent(&mut s).try_into().unwrap();
    let [SignalRequest::SyncState(sync)] = frames else { panic!() };
    assert_eq!(sync.offer, Some(offer));
    assert_eq!(sync.answer.unwrap().sdp, "a");
    // auto_subscribe: what was turned off is listed, with subscribe false.
    assert_eq!(sync.subscription, Some(UpdateSubscription { track_sids: vec!["TR_x".into()], subscribe: false }));
    assert_eq!(sync.publish_tracks.len(), 1);
    assert_eq!(sync.track_sids_disabled, ["TR_z"]);
    // A full reconnect forgets everything.
    s.connect_url("wss://sfu.example", "jwt3", false).unwrap();
    assert_eq!((s.state(), s.sid()), (SessionState::Connecting, ""));
}

#[test]
fn requests_made_while_resuming_go_out_on_the_resumed_socket() {
    let mut s = joined();
    events(&mut s);
    sent(&mut s);
    // The socket is gone: an unmute made in the back-off, before the
    // resume's dial, and one made while it dials.
    s.mute("TR_mic", false).unwrap();
    s.connect_url("wss://sfu.example", "jwt2", true).unwrap();
    s.subscribe(&["TR_b"], false).unwrap();
    let kept = sent(&mut s);
    assert!(matches!(kept.as_slice(), [SignalRequest::Mute(m), SignalRequest::Subscription(_)] if m.sid == "TR_mic" && !m.muted), "{kept:?}");
    // A fresh join drops what was queued for the old session.
    s.mute("TR_mic", true).unwrap();
    s.connect_url("wss://sfu.example", "jwt3", false).unwrap();
    assert!(s.next_frame().is_none());
}

#[test]
fn leaving_and_being_told_to_leave() {
    let mut s = joined();
    s.leave().unwrap();
    assert_eq!(
        sent(&mut s),
        [SignalRequest::Leave(LeaveRequest { can_reconnect: false, reason: disconnect_reason::CLIENT_INITIATED, action: leave_action::DISCONNECT })]
    );
    assert_eq!(s.state(), SessionState::Closed);
    assert_eq!(s.leave(), Err(Error::State));
    assert_eq!(s.feed(&join_response().encode(), 0), Err(Error::State));
    for (action, name) in [(leave_action::DISCONNECT, "DISCONNECT"), (leave_action::RECONNECT, "RECONNECT")] {
        let mut s = joined();
        events(&mut s);
        s.feed(&SignalResponse::Leave(LeaveRequest { can_reconnect: false, reason: 4, action }).encode(), 0).unwrap();
        let r = events(&mut s)[0].to_record();
        assert_eq!(r.get("action").and_then(Value::as_str), Some(name));
        assert_eq!(s.state() == SessionState::Closed, action == leave_action::DISCONNECT);
    }
}
