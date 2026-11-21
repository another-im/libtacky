# Personal file storage service (`https://ns.another.im/storage/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/storage/0` (disco feature only) |
| **Status** | Implemented, client side (no service in this repository); 🔵 MOSTLY in docs/features.md |
| **Since** | libtacky v0.9.9-alpha3 (https://ns.another.im/ name since v1.3.0-beta4, the `urn:` one of README.md's rename table from v1.0.0-alpha7) |
| **Code** | `tacky/xmpp/modules/file.tcl` (`OnDiscoInfo`, `PickService`, `keep`, `services`) |
| **Disco feature** | `https://ns.another.im/storage/0`, advertised by the server's storage component beside `urn:xmpp:http:upload:0`; never by a client |
| **Depends on** | XEP-0030, XEP-0050 (the `keep` command), XEP-0363 HTTP File Upload, XEP-0454 (aesgcm URLs) |

## 1. Purpose and requirements

XEP-0363 upload services usually expire files after a while or by size. A
user's own files (the chat with oneself, things meant to be kept) need a
store that does not expire, bound by a quota instead. This feature marks an
XEP-0363 service as that *personal storage*, so a client can tell it from
the transient upload service on the same domain, and copy a transient file
into it.

## 2. Version history

- `:0`. Under https://ns.another.im/ since v1.3.0-beta4, the `urn:` prefix of README.md's rename table from
  v1.0.0-alpha7; urn:libtacky:storage:0 from
  v0.9.9-alpha6 to v1.0.0-alpha6, and an older prefix before that (since
  v0.9.9-alpha3); the old names are not read.

## 3. Wire format

The storage service's disco#info carries both features and the XEP-0363
form with its own limit:

```xml
<iq type='result' from='storage.example.org' id='d2'>
  <query xmlns='http://jabber.org/protocol/disco#info'>
    <identity category='store' type='file' name='Storage'/>
    <feature var='urn:xmpp:http:upload:0'/>
    <feature var='https://ns.another.im/storage/0'/>
    <x xmlns='jabber:x:data' type='result'>
      <field var='FORM_TYPE' type='hidden'><value>urn:xmpp:http:upload:0</value></field>
      <field var='max-file-size'><value>4294967296</value></field>
    </x>
  </query>
</iq>
```

(The identity is the service's choice; the client reads only the features
and the form.)

Uploading to it is plain XEP-0363 (a `<request/>` for a slot, PUT, GET).

Keeping a transient file: the XEP-0050 command `keep` on the storage
service, one field `url`; the completed answer's form carries the new `url`
(`file.tcl:keep`, `OnKeepStage`):

```xml
<iq type='set' to='storage.example.org' id='k1'>
  <command xmlns='http://jabber.org/protocol/commands' node='keep'>
    <x xmlns='jabber:x:data' type='submit'>
      <field var='url'><value>https://media.example.org/abc/photo.jpg</value></field>
    </x>
  </command>
</iq>
```

```xml
<iq type='result' from='storage.example.org' id='k1'>
  <command xmlns='http://jabber.org/protocol/commands' node='keep'
           status='completed' sessionid='s1'>
    <x xmlns='jabber:x:data' type='result'>
      <field var='url'><value>https://storage.example.org/u/alice/photo.jpg</value></field>
    </x>
  </command>
</iq>
```

## 4. Node and configuration

Not applicable.

## 5. Processing

- Discovery (`file.tcl:DiscoverService`, `ProbeNext`, `OnDiscoInfo`): every
  item of the account domain's disco#items is asked disco#info, one at a
  time. The first item with both `urn:xmpp:http:upload:0` and
  `https://ns.another.im/storage/0` is the personal storage; the first with the upload
  feature alone is the transient upload service. Each gets its own
  `max-file-size`, read only from the form whose FORM_TYPE is
  `urn:xmpp:http:upload:0`. The result is kept for the session and asked
  again after a reconnect.
- `file upload -personal 1` and `file slot -personal 1` ask the storage
  service; without one they fall back to the upload service and log it
  (`file.tcl:PickService`). The chat with oneself uploads with `-personal`
  (`message.tcl`, `IsSelfChat`).
- `file keep -url U`: needs a storage service ("no personal storage
  advertised by server" otherwise). An `aesgcm://` URL is sent as its
  `https://` form, without the fragment; the fragment (IV and key) is put
  back on the URL that comes out, since the service copies the ciphertext
  byte for byte. A stage other than `completed`, or no `url` field, is a
  failure, and so is a `url` that is not `https://`, or whose host is not
  within the domain of the storage service, of the upload service or of
  the account (since 1.2.10; see §6).
- `file services` reports both services and their limits.

## 6. Business rules

- At most one personal storage service per session (the first found).
- A storage service is never used as the transient upload service.
- The `url` a `keep` answers with is taken only as `https://` on a host
  within the storage service's domain, the upload service's or the
  account's (a subdomain counts): the client puts an aesgcm key on it and
  shares it as the user's own copy, so one on another host would hand
  that host the file's readers (refused since 1.2.10; before, any URL was
  taken).

## 7. Security considerations

- The service sees what any XEP-0363 service sees: file names, sizes, types,
  and the bytes, which are ciphertext for an encrypted share. The aesgcm key
  never goes to it, including on `keep`.
- The feature is believed from the account's own domain's disco only; a
  server could point the client at any service, as it can for XEP-0363.
- Slot answers get the same checks as plain uploads (HTTPS only, the three
  allowed headers, no cross-origin redirect of the PUT).

## 8. Interoperability

Servers without such a service answer no item with the feature; the client
uploads everything to the transient service as before. Recipients see
ordinary HTTPS (or aesgcm) URLs. The `keep` command is specific to such a
service; no standard service offers it.
