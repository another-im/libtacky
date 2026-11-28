# A MUX voice call's keys bound to OMEMO (`https://ns.another.im/mux-voice-omemo/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/mux-voice-omemo/0`, an identifier only: nothing of this namespace is on the wire. The binding travels inside the sealed `<key/>` of a pairwise call (the MUX service's docs/protocol/mux-voice-0.md §9.1), which the service relays without reading. |
| **Status** | Implemented, client side (WIP). features.md: not listed |
| **Since** | libtacky v1.3.0 (branch feat/om-mux-omemo, the OM round of 2026-11-28; not yet in a tag) |
| **Code** | `tacky/xmpp/modules/muxvoice.tcl` (`binding_bytes`, `binding_encode`, `binding_parse`, `wrap`, `open_key`, `BindsOmemo`, `OwnBinding`, `TakeBinding`, `Vouch`, `KeysView`), `tacky/xmpp/modules/omemo.tcl` (`VoiceDevice`, `VoiceSign`, `VoiceVouch`, `MuxOccupantJid`) |
| **Depends on** | XEP-0384 (the device identity and its XEdDSA signature, as OMEMO 0.3 signs its signed pre-key), the MUX voice channel's pairwise mode (mux-voice-0 §9.1) |

## 1. Purpose

A pairwise MUX voice call seals each participant's frame keys to every
other participant under an X25519 key pair made for the call, its public
half published in the participant's occupancy item by the service. The
service could publish a key of its own instead and sit in the middle; the
call's code (seven SAS emoji over every public key) finds that when read
aloud. In a MUX channel (members only, non-anonymous, OMEMO: the OM ruling
of 2026-11-28) every member already has an OMEMO identity the others may
have verified. This binding lets such an identity vouch for the call key,
so a call between members whose OMEMO devices are trusted is authenticated
without comparing the code.

## 2. When

A binding is sent and read only in a call whose channel's disco#info (read
at the join) names both `muc_membersonly` and `muc_nonanonymous`, and only
by a device that is no guest (`account add -anonymous`): a room's lobby is
semi-anonymous (sending a binding would hand the participants our JID) and
a guest's identity is the session's own and vouches for nothing (contract
G4). Elsewhere the call is as mux-voice-0 §9.1 has it: the code alone.

## 3. The binding

Sender S (bare JID `J`, OMEMO device `D`), its call key pair's public half
`P` (32 bytes), its occupant id in the call `O`, in channel `C` (bare JID):

    signed = "another.im voice omemo 0" 0x00 C 0x00 O 0x00 P 0x00 J 0x00 decimal(D)

(UTF-8, `P` raw). `sig` = XEdDSA over `signed` with the device's identity
key, as `tacky::omemo::ratchet store sign` makes it (OMEMO 0.3's form of the
identity, the one every device row keeps). The binding is

    0x01 | len(J) (2 bytes, big-endian) | J | D (4 bytes, big-endian) | sig (64 bytes)

and is sealed after the frame key: the AES-256-GCM plaintext of a `<key/>`
(mux-voice-0 §9.1) is `KEY (32 bytes) || binding`. A receiver that does not
know the binding takes the first 32 bytes as before.

## 4. Reading it

The receiver R opens the `<key/>` under S's public key `P'` as the occupancy
item gives it, takes the 32-byte key, and parses what follows (anything that
is not a version-1 binding of a valid bare JID and a device id > 0 is
ignored, logged). It then checks that `J` is the real bare JID the channel
says holds S's occupant id: the presences of the room's channels pair an
occupant id with a real JID (a MUX room's occupant ids are the same in all
its channels), and the binding must name exactly that JID. With no such
pairing known the verdict is `none`; with another JID it is `bad` (a
trusted member's valid binding put on someone else's slot, the service's
key in their place, must not vouch for it). Then it rebuilds `signed` with
`P'` and S's occupant id as the call knows them, and verifies `sig` under
the identity key it holds for `J`/`D` (a key it lacks: the device's bundles are asked, at most once a
minute, and the call's state told again). Because the signature covers `P`,
a service that swapped S's public key for its own cannot pass S's binding
on: it does not verify under `P'`, and it cannot make one of its own.

Each participant's verdict is on groupcall `<State>`'s `keys.omemo`
(GroupcallKeyBinding: `verify` none, ok, bad or unknown, with the device's
trust; none and bad never count); `keys.authenticated` is true when every other participant's
binding verifies under a device this account trusts. The frame key is used
whatever the verdict (a `bad` one may be a peer whose identity changed
since we pinned it): the host shows the call as unauthenticated and offers
the code. The code stays the same seven emoji over the public keys for
everyone, bound or not, so participants with and without the binding still
compare one code.

## 5. Not done

The OMEMO fingerprints are not folded into the code: a verified binding
already authenticates the key the code is computed over, and a code that
mixed in fingerprints would differ between participants who see different
devices. A guest's call keys are SAS-only (§2).
