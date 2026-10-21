# Auto-download hosts (`urn:tacky:autofetch:0`)

| | |
|---|---|
| **Namespace** | `urn:tacky:autofetch:0` (node and payload) |
| **Status** | Implemented (no row in docs/features.md yet; the schema's `autofetch` module documents it) |
| **Since** | libtacky v1.0.0-beta3 |
| **Code** | `tacky/xmpp/modules/autofetch.tcl` (the list), `tacky/xmpp/modules/file.tcl` (declares the sync), `tacky/xmpp/modules/pte_seal.tcl` (`tacky_pte_list`) |
| **Disco feature** | `urn:tacky:autofetch:0+notify` (XEP-0163 notification filter; `tacky/xmpp/modules/pte_seal.tcl:tacky_pte_list` constructor). No plain feature. |
| **Depends on** | XEP-0060, XEP-0163, XEP-0223, XEP-0477, [sealed-1.md](sealed-1.md) |

## 1. Purpose and requirements

The user's whitelist of hosts whose files are fetched without asking: a file
whose URL names a listed host, exactly, is downloaded automatically as long
as it is no larger than the device's own size limit. The list belongs to the
installation, over every account at once, and follows the user to their
other devices; the size limit does not (it stays per device).

- One list; a newer list replaces the older one whole.
- The server must neither read the list nor plant a host in it (a planted
  host would make devices fetch from it unasked).

## 2. Version history

- `urn:tacky:autofetch:0`: the only version, always sealed under
  `urn:tacky:sealed:1`.
- Since 1.1.0-beta1 a list is read only when signed by this device or one
  the user verified; 1.0.x took any own device OMEMO would encrypt to. The
  wire is unchanged.

## 3. Wire format

The plaintext, built by `tacky/xmpp/modules/autofetch.tcl:Serialize`:

```xml
<hosts xmlns='urn:tacky:autofetch:0'>
  <host name='files.example.org'/>
  <host name='upload.example.net'/>
  <host name='192.0.2.7'/>
</hosts>
```

- One `<host/>` per host, in the order added. `name` is a DNS name or
  address as a URL carries it: lowercase, letters, digits, hyphens and
  dots, no empty label, no trailing dot, at most 253 characters
  (`autofetch.tcl:Norm`).
- A subdomain is no part of its parent: each host is listed on its own.
- An empty `<hosts/>` is a valid list (every host removed).

On the node the item is a XEP-0477 item under `urn:tacky:sealed:1`, item id
`current`, published with the private options; see
[chatpins-0.md](chatpins-0.md) section 3 for the full publish, which differs
only in the node name.

## 4. Node and configuration

- Node `urn:tacky:autofetch:0` on each signed-in account's own PEP service,
  one item, id `current`.
- Publish-options (`pte_seal.tcl:privateOptions` with 1):
  `pubsub#persist_items` true, `pubsub#max_items` 1,
  `pubsub#send_last_published_item` never, `pubsub#access_model`
  whitelist; through `pubsub.tcl:publishPrivate` only.
- PEP notifications with `+notify`; events from the account's own bare JID
  only.

## 5. Processing

Declared by `tacky/xmpp/modules/file.tcl` (constructor), on every account
whose client has a backend holding the list, as `pte_seal sync autofetch`
with: `-signer verified`, `-stamp {autofetch ts}`, `-snapshot {autofetch
snapshot}`, `-apply {autofetch applyRemote}`; no `-merge`, no `-ahead`.

Writer:

- The list is the installation setting `autofetch_hosts` (the plaintext
  above) with `autofetch_hosts_ts`, its stamp in microseconds
  (`autofetch.tcl:Save`).
- `autofetch add` and `remove` change the list only when it moves, stamp it
  past the clock and the old stamp (`autofetch.tcl:Changed`) and have every
  account's node publish.
- A list never written (stamp 0) is not published. After the read on
  `<Ready>` the list goes up when its stamp is newer than the node's.

Reader (`pte_seal.tcl:tacky_pte_list Apply`, then
`autofetch.tcl:applyRemote` and `autofetch.tcl:Parse`):

1. Sealed, by this account, stamped, signed by this device or another of ours the user verified (`-signer verified`;
   one blind trust alone takes is ignored, `UNVERIFIED`, and read again once
   verified),
   opened (see [sealed-1.md](sealed-1.md)); otherwise refused with a fixed
   reason, never the content.
2. A stamp no newer than `autofetch_hosts_ts` is ignored.
3. The plaintext must be `<hosts xmlns='urn:tacky:autofetch:0'/>`. A
   `name` that is no host name after normalising is left out, a repeated
   one kept once.
4. The list replaces the one here whole, takes the item's stamp, is
   announced (`autofetch <Changed>`) and is passed on to every other
   account's node.

## 6. Business rules

- Matching is by exact host name; the size limit and the other
  automatic-fetch settings are the device's.
- An automatic fetch from a listed host goes ahead whatever the
  `attachment_autofetch` policy, the foreign-host setting or the sender
  would say; the size cap still holds
  (`tacky/xmpp/modules/file.tcl:attachment_host_listed`, `AutofetchRefusal`,
  `AutofetchHostAllowed`). A redirect to a listed host is followed
  (`file.tcl:AutofetchHostAllowed`, `http.tcl:AutofetchHostAllowed`).

## 7. Security considerations

- The server sees the node, item id, stamp, size and recipient device ids,
  not the hosts.
- It cannot plant a host: an unsigned item is refused, and so is one signed
  by any device but this one or another of ours the user verified. Under
  blind trust a device the server adds to the account's OMEMO device list
  is one OMEMO encrypts to, so a list it signed would otherwise have our
  devices fetch from a host of the server's choosing without asking; the
  signer rule is therefore `verified`, as for the OMEMO choice and trust
  lists ([omemo-chats-0.md](omemo-chats-0.md)), since 1.1.0-beta1 (1.0.x
  took any own device OMEMO would encrypt to). A user who verified none of
  their own devices does not sync the list until they do.
- It can withhold the item or replay an older one of ours; an older stamp
  is never applied.

## 8. Interoperability

No other client reads this node; the node is whitelist. Without an OMEMO
identity on an account the list is neither published nor read there.
