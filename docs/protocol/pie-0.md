# Client data in a portable backup (`https://ns.another.im/pie/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/pie/0`, inside a XEP-0227 document (`urn:xmpp:pie:0`) |
| **Status** | Implemented. A file format, not on the XMPP wire. features.md: its own row and the XEP-0227 row, 🔵 MOSTLY |
| **Since** | libtacky v0.9.9-alpha3 under an older prefix (https://ns.another.im/ name since v1.3.0-beta4, the `urn:` one of README.md's rename table from v1.0.0-alpha7) |
| **Code** | `tacky/xmpp/modules/backup.tcl` (`export`, `WriteDocument`, `WriteUser`, `RowExtension`, `import`, `ImportClientChild`, `ImportArchived`, `RowFromResult`) |
| **Disco feature** | none |
| **Depends on** | XEP-0227, XEP-0313, XEP-0297, XEP-0203, XEP-0359, RFC 6121 |

## 1. Purpose and requirements

The portable backup is the whole installation as one XEP-0227 document, plain
or sealed under a passphrase. XEP-0227 covers what a server holds: accounts,
rosters, PEP nodes and the message archive. A client holds more: per-row
facets of its message store, read markers, notification settings, reactions,
module state, sticker packs, installation settings. That extra data travels
in `https://ns.another.im/pie/0`, placed where XEP-0227 allows extensions, so that a
reader that ignores the namespace still gets a complete, meaningful account
(servers and migration tools read the same file).

Requirements:

- a document is valid XEP-0227 without the extension;
- nothing that belongs to the device (OMEMO identity, pre-keys and sessions,
  stream-management state, FAST tokens, push registrations, caches) is
  exported: a restored installation is a new device;
- an import never leaves a half-restored installation.

## 2. Version history

- Under https://ns.another.im/ since v1.3.0-beta4, the `urn:` prefix of README.md's rename table from v1.0.0-alpha7;
  urn:libtacky:pie:0 v0.9.9-alpha6 to
  v1.0.0-alpha6, and an older prefix before that (since v0.9.9-alpha3); the
  old names are not read, so a backup written before v1.0.0-alpha7 restores
  only its XEP-0227 part.
- Additions under `:0` without a namespace bump (an older reader ignores
  them): `sticker`, `sticker-pack` attributes on `<row/>` and the
  `<sticker-pack/>` child (v1.0.6), `sticker-pack-uri` (v1.0.8), `published`
  and `replaces` on `<sticker-pack/>` (v1.1.0-beta1). A document without `published` imports the pack as not
  published, so the next sign-in publishes it again.
  `wire-id` on `<row/>` (v1.2.1); in another program's document (no
  `<row/>`) a one-to-one message from someone else takes its id attribute
  as it, where that differs from its origin-id, as a live one is stored.
- The sealed container is version 2 (`AIMBAK2`); version 1 (`AIMBAK1`, a
  SQLCipher-page backup) is refused.

## 3. Wire format

The document (`backup.tcl:WriteDocument`, `WriteUser`):

```xml
<?xml version='1.0' encoding='UTF-8'?>
<server-data xmlns='urn:xmpp:pie:0'>
  <installation xmlns='https://ns.another.im/pie/0' created='2026-10-21T10:00:00.000000Z' generator='...'>
    <app-state module='setting' key='theme'>ZGFyaw==</app-state>
  </installation>
  <host jid='capulet.lit'>
    <user name='juliet' password='...'>
      <query xmlns='jabber:iq:roster' ver='5'>
        <item jid='romeo@montague.lit' subscription='both' name='Romeo'><group>Friends</group></item>
      </query>
      <vCard xmlns='vcard-temp'><FN>Juliet Capulet</FN></vCard>
      <pubsub xmlns='http://jabber.org/protocol/pubsub#owner'>
        <configure node='urn:xmpp:bookmarks:1'>...</configure>
      </pubsub>
      <pubsub xmlns='http://jabber.org/protocol/pubsub'>
        <items node='urn:xmpp:bookmarks:1'>
          <item id='room@conference.capulet.lit'><conference xmlns='urn:xmpp:bookmarks:1' .../></item>
        </items>
      </pubsub>
      <archive xmlns='urn:xmpp:pie:0#mam'>
        <result xmlns='urn:xmpp:mam:2' id='stanza-id-1'>
          <forwarded xmlns='urn:xmpp:forward:0'>
            <delay xmlns='urn:xmpp:delay' stamp='2026-10-20T09:00:00.000000Z'/>
            <message xmlns='jabber:client' type='chat' from='romeo@montague.lit/garden'
                     to='juliet@capulet.lit' id='m1'>
              <body>Hello</body>
              <stanza-id xmlns='urn:xmpp:sid:0' id='stanza-id-1' by='juliet@capulet.lit'/>
            </message>
          </forwarded>
          <row xmlns='https://ns.another.im/pie/0' chat='romeo@montague.lit' ts='1792486800000000'
               from='romeo@montague.lit' resource='garden' server-id='stanza-id-1'
               encryption='omemo' sender-fp='...'/>
        </result>
        <call xmlns='https://ns.another.im/pie/0' chat='romeo@montague.lit' ts='1792486900000000'
              from='romeo@montague.lit'>...</call>
        <hole xmlns='https://ns.another.im/pie/0' chat='romeo@montague.lit' ts='1792400000000000'/>
      </archive>
      <client xmlns='https://ns.another.im/pie/0'>
        <account enabled='true' resource='phone'/>
        <read chat='romeo@montague.lit' ts='1792486800000000' id='m1'/>
        <notify chat='room@conference.capulet.lit?join' muted='true' mentions='true'/>
        <reaction chat='romeo@montague.lit' target='m1' sender='romeo@montague.lit' ts='...'>👍</reaction>
        <deleted chat='romeo@montague.lit' id='stanza-id-7' kind='server' ts='...'/>
        <module-state module='roster' key='...'>BASE64</module-state>
        <pep-item node='...' id='...' at='...'>BASE64</pep-item>
        <sticker-pack id='...' hash='...' restricted='0' position='0' published='1'>&lt;pack .../&gt;</sticker-pack>
      </client>
    </user>
  </host>
</server-data>
```

Elements of `https://ns.another.im/pie/0`:

| element | where | content |
|---|---|---|
| `<installation created generator>` | first child of `<server-data/>` | `<app-state module key>` children, Base64 values of the installation-wide `app_state` table |
| `<row/>` | inside a `<result/>`, after `<forwarded/>` | the stored row's facets: `chat`, `ts` (µs, required), `from`, and when set `resource`, `server-id`, `own-id`, `origin-id`, `wire-id` (since 1.2.1: the id attribute of someone else's one-to-one message where it differs from its origin-id, which a correction, retraction, reaction or reply may name), `occupant-id`, `reply-id`, `reply-to`, `thread`, `thread-parent`, `server-status`, `remote-status`, `encryption`, `sender-fp`, `fail-reason`, `media`, `invite-room`, `invite-id`, `invite-state`, `edited-ts`, `retracted='1'`, `mentions-me='1'`, `sticker='1'`, `sticker-pack`, `sticker-pack-uri`, `attach-to`, `attached-ts`, `silent='1'` (since 1.1.5), `reply-fallback='1'` (since 1.3.0: a reply whose quote, the sender's XEP-0428 fallback, is not in the body), `spoiler='1'` and `spoiler-hint` (since 1.3.10: a XEP-0382 spoiler and its hint), `eph-ttl`, `eph-expires` (since 1.1.9), on a `retracted='1'` row `moderated-by` and `retract-reason` (since 1.2.6: a room's XEP-0425 moderator and reason); children `<attachments/>`, `<forward/>`, `<mentions/>`, `<invite/>`, `<poll/>`, `<contact/>`, `<spans/>`, `<notice/>`, `<location/>` (since 1.1.5), `<quick/>` and `<link-metadata/>` (since 1.1.9) holding the store's values as text (`RowExtension`) |
| `<call chat ts from>` | in `<archive/>` | a call record, the store's value as text; it has no stanza |
| `<hole chat ts>` | in `<archive/>` | a gap marker in a chat's history |
| `<client/>` | last child of `<user/>` | `<account/>` (`enabled`, `resource`, `websocket-url`, `host`, `port`, `tls`), `<read chat ts id>`, `<notify chat muted mentions>`, `<reaction chat target sender ts label own seal>emojis</reaction>` (`seal`, since 1.5.0: the bare JID whose device sealed it end to end, `-` for one in the clear, left out when not known), `<deleted chat id kind ts from resource hash>` (since 1.2.0: an id of a message the user deleted on the device, `message delete`; `kind` is `server`, `own` or `origin`, and an `origin` id names its author by `from` and `resource` and carries the body's sha-256 as `hash`, hex, so a one-to-one copy from another resource with the same text is known; the restored store drops the message's copy when an archive brings it again), `<module-state module key>`, `<pep-item node id at>` (a PEP payload that would not convert to XML), `<sticker-pack id hash restricted position published replaces>` (the pack's XML as text) |

**The sealed file** (`.aimbak`, `backup.tcl:export`):

```
AIMBAK2\n
{"v":2,"created":<unix>,"accounts":N,"format":"urn:xmpp:pie:0","compression":"gzip",
 "kdf":{"alg":"argon2id","m":65536,"t":3,"p":1,"salt":b64},
 "dek":{"nonce":b64,"ct":b64},"stream":b64}\n
<chunk>*
```

A random 32-byte DEK is sealed with XChaCha20-Poly1305 (24-byte nonce) under
Argon2id(passphrase, 16-byte salt), associated data `aimbak/dek`. The document
is gzipped and cut into chunks of at most 64 KiB of plaintext, each
`flag(1) len(4, big-endian) ciphertext`, sealed under the DEK with nonce
`stream(16) || counter(8, big-endian)` and associated data `aimbak/stream ||
flag`; the flag is 1 on the last chunk only (`WriteChunk`). A plain export is
the document itself (`.xml`, mode 0600); a gzipped one is read too.

## 4. Node and configuration

PEP nodes are exported as XEP-0227 has them, with a `<configure/>` per node
(`NodeConfig`). Nodes whose name begins with `eu.siacs.conversations.axolotl`
or `urn:xmpp:omemo` are skipped both ways (`PepNodesSkipped`); only items the
account itself published are written.

## 5. Processing

**Export** (`backup.tcl:export`): `-format sealed|plain`, `-passwords 0|1`
(the `<user password/>` attribute), `-generator`. The output file must not
exist. Module state is exported only for modules `setting`, `roster`,
`bookmarks` and OMEMO keys prefixed `device/` or `pending/` (the peers'
identities and the user's trust decisions; `ModuleStateKept`), and since
1.5.0-beta1 `mux_mode` where it says a MUX channel is encrypted (a channel
known as clear is neither written nor taken from a file: a restore never
makes a channel clear). OMEMO rows
this device cannot read and device notices are left out.

**Import** (`backup.tcl:import`, `ImportDocument`):

- a sealed header is checked: magic, `v` 2, `kdf.alg` argon2id, `format`
  `urn:xmpp:pie:0`, `compression` empty or gzip (`ReadSealedHeader`); Argon2
  parameters beyond m 1 GiB, t 32, p 16, or below t 1, p 1, 8 KiB per lane are
  refused before deriving (`CheckArgon2`); a chunk that fails its tag is
  "tampered", a file without a last chunk "truncated";
- the inflated document may be at most 256 MiB and 64 levels deep
  (`WithinSize`); it is never parsed whole: a scanner (`Walk`) hands one
  element at a time to the bounded XML parser;
- `<module-state/>` is imported only for the kept modules and keys; a
  certificate record in installation state is reduced to its pin and an
  exception of at most 7 days from now (`CertOnImport`);
- a `<sticker-pack/>` is parsed again and dropped unless its `<pack/>` id
  matches the `id` attribute;
- a `<result/>` without our `<row/>` (another tool's export) is turned into a
  row from the stanza (`RowFromResult`); a `<row/>` without `ts` fails the
  import;
- everything is written into a staging directory first; the target is
  touched only when every table is in, and a failure leaves it as it was.

Unknown elements, including `<otr-key/>` or `<otr-fingerprint/>` from old
documents and `<archive-sync/>`, are ignored.

## 6. Business rules

1. A writer puts every extension element in `https://ns.another.im/pie/0`, never in
   `urn:xmpp:pie:0`.
2. The archive is written oldest first; one row per (chat, microsecond): an
   imported row whose stamp is taken is moved on by a microsecond
   (`InsertRow`).
3. A stored stanza under `jabber:server` or no namespace is moved to
   `jabber:client` with its descendants (`Rehome`).

## 7. Security considerations

- A plain export holds the account passwords (unless `-passwords 0`) and the
  whole history in clear; it is created mode 0600 (`CreatePrivate`).
- A sealed export costs an attacker what a keyring slot does (the same
  Argon2id parameters). The header, the account count and the creation time
  are in clear.
- A document is untrusted input: size and depth bounds, Argon2 bounds and
  the certificate-exception bound keep a crafted file from exhausting memory
  or planting a long-lived certificate exception.

## 8. Interoperability

XEP-0227 readers (servers, migration tools) ignore `https://ns.another.im/pie/0` and get
the roster, PEP nodes and the archive. libtacky reads XEP-0227 documents from
other tools, deriving its rows from the archived stanzas.
