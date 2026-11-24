# MLS in a MUX text channel (`https://ns.another.im/mls/1`), the client

| | |
|---|---|
| **Namespace** | `https://ns.another.im/mls/1` |
| **Status** | Implemented in libtacky (since 1.3.0-rc1); the service side is the MUX component's. features.md: 🟡 PARTIAL until the e2e against the component |
| **Since** | libtacky v1.3.0-rc1 |
| **Wire** | the MUX component's `docs/protocol/mux-mls-1.md` (the definition, the IQs, the fan-out, the errors, §8 the client's checks); `requires` from `mux-0.md` §7.1 |
| **Code** | `tacky/xmpp/modules/mlschannel.tcl` (the `-ds service` profile, the mls module's component), `mls.tcl` (verbs, hooks), `tacky-mls/src/ds.rs` (the device's and the service's halves over OpenMLS 0.9), `historyrelay.tcl` (history from members) |

This note says what libtacky does with that wire; the wire itself is the
component's note.

## The channel

A MUX text channel whose `requires` names `https://ns.another.im/mls/1`
(its disco#info also lists the feature, and its `#info` form the
`mls#*` fields). It has no XEP-0045 face: `muc join` refuses it locally
(`no_muc_face`), and the chat `CHANNEL?join` is filled by mls alone. The
room's native join (`mux join`) joins the room's MLS channels; `mls
channel_join` joins one.

## Joining (§7, §8)

1. disco#info of the channel: the group id, the external sender (the TLS
   `ExternalSender` of RFC 9420 §12.1.8.1), the device cap, the history
   rules.
2. `<group-info/>`: the GroupInfo with its tree, checked by tacky-mls
   (`inspect_group_info`: the signature against the signer's leaf, the
   tree's own signatures and hashes). Refused when its group id is not
   the channel's or its `external_senders` is not exactly the published
   entry.
3. Every leaf's credential (`<bare JID>/<OMEMO device>/<sig>`, as mls/0)
   classified against the OMEMO identity pinned for that device; a key not
   pinned is fetched and waited for (10 s).
4. An external commit (`join_external`), `<commit epoch='E'>` with the
   GroupInfo after it. `conflict`: the group built (OpenMLS merged it at
   once) is deleted and the join made again, five times at most.
   `item-not-found` for the GroupInfo: this device makes the group and
   hands the service an epoch-0 `<commit/>` with its GroupInfo alone.
5. Nobody joins otherwise: mls/1 has no Add and no Welcome (the wire's
   §4, the user's ruling that nobody is added without knowing it). A
   Welcome that comes is dropped; a commit that adds anyone is not applied.
   A device of one's own account joins by its own external commit too.

## Invitations

`mls channel_invite -jid C -to J`: a single-use token of C's room scoped
to C (`mux invite`), sent as a XEP-0249 invitation naming C, which J's
server keeps and pushes while J is away. J accepts with `muc
accept_invite`: J's device joins the room with the token, C subscribed
at `all`, then C's group by its own external commit. A channel with
requirements is never bookmarked or joined as a XEP-0045 room.

## Trust, after every commit

Every leaf: vouched (its credential checks, OMEMO would encrypt to the
device: trusted, or undecided under blind trust, and on its JID's device
list; and its JID is in the channel's participant list, asked at the
channel and read whole, page by page (RSM; the service caps a page at
250), a missing JID read again once before it counts) or not. A leaf is
`unvouched` only on a fact: its credential does not check under the key
fetched, it names no device, or its JID is missing from a whole list read
after it was first missed; `gone` when its JID's device list, read again
for the device (the list held may predate it: a member that is no contact
sends no +notify), no longer names it. A key fetch that fails or times out (the device's
server slow or away), a fetch still running, a list still being read or
one that could not be read are no facts: the leaf is being judged, the
channel `verifying`, our sends held, nothing asked of the service; the
fetch is made again (30 s, doubled up to 10 min) and the list read again.
A leaf that is not vouched makes the channel `compromised`: nothing is
sealed to the group, every send waits, and the service is asked once an
epoch to remove the leaf (`<remove><reason>unvouched</reason></remove>`,
`gone` for a device its OMEMO list no longer names). The group's
`external_senders` is compared again each time. An application message
is shown only when the service's stamped `from`, the credential's JID and
the envelope's `<from/>` agree and its sender's leaf is vouched; one from a
leaf not judged yet (its key being fetched, its JID not read yet) is held
up to 30 s, then shown or dropped. A commit whose committer is not the JID
the service stamped, or that adds anyone, is not applied (tacky-mls
`process_ds` refuses it unapplied): the channel is `compromised`, a notice
`mls_channel` `refused` says the service's fault, nothing is sent.

## Order

Everything comes as bodyless groupchat from the channel's bare JID,
delivered live as the MUC/Sub `messages` item to our bare JID (the room's
join subscribes the channel at `all`; libtacky sets it after joining the
group), never to a full JID: the channel has no presence. The
module walks the channel's archive forward (XEP-0313, `after` the last id
it applied, kept), files each page into `CHANNEL?join` (as a MIX channel's
is) and applies handshakes in the archive's order; a live message that
comes while a walk runs waits for it; a commit past our epoch starts a
walk; one at our epoch that does not apply makes the device join again.
Our own commit is pending until its verdict (merged on the result,
dropped on a refusal, its held proposals kept unless the epoch moved);
`commit-needed` is answered after a random wait under 3 s (longer in a
bigger group, at most 15 s; a hint during a walk waits for it); a daily
empty commit refreshes our leaf. The service's rates (mls-1 §10a) are
kept here: per service, handshakes (a commit, a proposal, a `<remove/>`)
go one per 2 s and 30 a minute at most, `group-info` reads 6 a minute,
queued and paced, never in a burst; a refusal for the rate
(`resource-constraint`, or any error of type `wait`) backs the queue off
(5 s, doubled up to 5 min, jitter on top) and the IQ goes again, up to six
times, before its asker hears the refusal.

## Sending

`message send` to `CHANNEL?join` as for a room. The content goes into a
XEP-0420 envelope (padded to 256 bytes) inside an MLS application
message: `<mls type='app' epoch='E'/>`, `<store/>`, EME; no body, no
fallback. What the service needs (ids, `<store/>`, chat states) stays
outside. A file (`send_file`, an album's, a forward's) goes as into a
room MLS seals (mls-0 §3.3): always uploaded encrypted, its key, share
and thumbnail only inside the envelope.

## History

`since-join` at the service. Older rows come from members' verified
devices where the channel's `history-from-members` is on
(history-relay-0.md, "Members of an MLS channel").

## Voice frame keys (wire §12)

A voice channel whose `requires` names mls/1 (`voice#e2ee` `mls`):
muxvoice joins the voice channel's own group first (`mls VoiceGroup`,
an external commit), then `<join/>`; at the SFU's JoinResponse it opens
LiveKit's frame cryptor (tacky::livekit's, through tacky::media::e2ee as
MatrixRTC's calls: the native frame hook or the browser's), sets a random
32-byte key at index 0 and sends it as an application message of the
group (`<frame-key channel identity index/>` in the envelope) before
publishing. A commit adding a leaf: our current key again; removing one:
a new key at index + 1, taken by our encryptor a second later; every hour
a new one. A member's key is taken only when the participant list gives
its occupant id to the sender's credential JID (else dropped, the list
read once more first); a participant with no key plays nothing.
Leaving: LiveKit, `<leave/>`, then a SelfRemove. `mls voice_keys` answers
MlsVoiceKeys (none, waiting, partial, ready). A device without MLS or a
frame hook is refused `no-e2ee`, never joined in clear.
