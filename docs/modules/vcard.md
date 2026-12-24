### Profiles: vCard4 and vcard-temp

A profile is one shape over two cards. XEP-0292 puts a vCard4 (RFC 6350
in its RFC 6351 XML form) on the person's PEP node `urn:xmpp:vcard4`.
XEP-0054 vcard-temp is the older card at the bare JID. `vcard get -jid`
asks for both at once (the vCard4 node with `max_items` 1) and stores
them. It answers them merged:

- When the person has a vCard4 item, that item is their profile, written
  by them, and every field comes from it. vcard-temp fills only the name
  fields (fn, given, family, nickname) that the item leaves empty.
  A vcard-temp copy is often older, and one written under "contacts" holds
  only the name.
- When there is no vCard4 item, vcard-temp is the profile.
- `source` says which card the profile came from: `vcard4`, `vcardtemp`, or
  `""` when there is neither.

An error saying a card is not there or not ours to read (item-not-found,
forbidden, service-unavailable, ...) counts as "no card". Any other
failure, such as a timeout, keeps what was stored. When both requests
fail, the stored profile comes back with `fetched` 0. `-cached 1` answers
from the store and sends nothing.

`vcard <Changed> -jid` fires when a held profile changes. That happens on
a vCard4 event (we advertise `urn:xmpp:vcard4+notify`, and events are taken
only from contacts and from our own account), when a `get` finds something
different, on our own `set`, and when a contact's XEP-0153 photo hash
moves: a vcard-temp we already hold is then asked for again.

Fields:

| field | vCard4 | vcard-temp |
|---|---|---|
| fn | `fn/text` | `FN` |
| given | `n/given` | `N/GIVEN` |
| family | `n/surname` | `N/FAMILY` |
| nickname | `nickname/text` (the first) | `NICKNAME` |
| email (list) | `email/text`, each (a `mailto:` URI read too) | `EMAIL/USERID`, each |
| tel (list) | `tel/uri` (`tel:` stripped) or `tel/text`, each | `TEL/NUMBER`, each |
| urls (list) | `url/uri`, each | `URL`, each |
| impp (list) | `impp/uri`, each | `JABBERID`, as `xmpp:` (only the first `xmpp:` one is written) |
| org | `org/text`, the first | `ORG/ORGNAME` |
| orgunit | `org/text`, the rest | `ORG/ORGUNIT` |
| title | `title/text` | `TITLE` |
| role | `role/text` | `ROLE` |
| bday | `bday/date` (else text) | `BDAY` |
| desc | `note/text` | `DESC` |
| tz | `tz/text` (IANA name), `tz/utc-offset` or `tz/uri` | `TZ` |
| pronouns | `pronouns/text` (RFC 9554) | none |
| street, locality, region, postcode, country | `adr/street`, `locality`, `region`, `code`, `country` of the first `adr` | `ADR/STREET`, `LOCALITY`, `REGION`, `PCODE`, `CTRY` of the first `ADR` |

`url` is the first of `urls`, kept for hosts written before 1.1.7. A
peer's text has its control and bidi-override characters removed. Fields
are cut at 1024 characters (desc at 8192) and lists at 20 entries. Neither
card's photo or other binary property is stored here, since the avatar
module keeps pictures.

Writing (`vcard set`) replaces only the fields given. Every other element
of either card is kept as it was: PHOTO, gender, lang, key, a second
address, anyone's extension. An email, tel, url or impp whose value stays
keeps its element whole, parameters and all. New elements are written in
these shapes:

- tel as a `tel:` URI when it is a plain number, else as text;
- bday as `<date>`;
- tz as `<text>`, or `<utc-offset>` for `+hh:mm`;
- n with all five components.

The order:

1. Both cards are read when they are not held this session. An unreadable
   vCard4 item, anything but item-not-found, stops the write, and so does
   an unreadable vcard-temp, with one exception (since 1.5.0): a server
   that refuses our own vcard-temp with service-unavailable or
   feature-not-implemented does not offer it. The vCard4 item is then
   written and read alone, and nothing is mirrored. `vcard get` with our own
   address answers the item. Where the server offers no PEP either, both
   are an error. The older methods below write the item there too, and the
   avatar's vcard-temp mirror has nothing to do, which is no failure.
2. The vCard4 item `current` is published with `pubsub#access_model`
   `presence` (access `contacts`, the default) or `open` (`public`). With
   no `access` given, the last choice is kept. That choice is read off
   the node configuration at sign-in, so a choice made in Gajim is
   honoured: open reads as public, anything narrower as contacts.
3. vcard-temp is written as the item's mirror. vcard-temp is anyone's to
   read on most servers, so under `contacts` it keeps FN, N and NICKNAME
   only, and every other element this module writes is removed from it,
   whether it was given or not. Under `public` it carries every mapped
   field. A server that advertises `urn:xmpp:pep-vcard-conversion:0`
   (XEP-0398) gets no vcard-temp write: the feature is taken to mean the
   server builds vcard-temp from the PEP nodes, as Prosody's
   mod_vcard_legacy does for the whole profile. XEP-0398 itself covers
   only the avatar, and ejabberd, which advertises it, converts only the
   avatar: there vcard-temp keeps what it held before (the interop runs
   of 2026-11-07).
4. A server with no PEP can hold only a public profile, written to
   vcard-temp alone. Asking for `contacts` there is an error.

The older vcard-temp methods (`set_name`, `set_nick`, `set_fields`) still
write vcard-temp. They also carry their change into our vCard4 item when
there is one, so the card others read first never keeps the old name.
An item that already holds the change is not published again: a server
that turns vcard-temp into the vCard4 item itself (Prosody's
mod_vcard_legacy) announces the converted item before it answers the
write, and libtacky does not echo it back. Our vCard4 publishes go out one
at a time, each built from the card as held when it leaves, so a publish
retried after its node was configured never lands after a newer one.

Clients, as of October 2026:

- Gajim reads and writes vCard4 (public switch: open or presence).
- Movim reads and writes vCard4 (presence) and reads vcard-temp's fields.
- Conversations, Dino and Monal use vcard-temp for avatars only and show
  no profile fields.

Avatars stay on XEP-0084 with the XEP-0153/0398 mirror and are never
touched by a profile edit.
