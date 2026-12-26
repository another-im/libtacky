# A client's sessions, push and address (`https://ns.another.im/client-access/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/client-access/0` (children of a XEP-0494 `<client/>`) |
| **Status** | Implemented, client side (read) |
| **Since** | v1.1.8 |
| **Code** | `tacky/xmpp/devices/clientaccess.tcl` (`OnList`: the row's `sessions`, `push` and `last_ip`; `supported`) |
| **Server** | anotherim-server's `mod_client_access` (ejabberd), its README |
| **Disco feature** | none of its own; the server lists `urn:xmpp:cam:0` in the account's disco#info when its owner asks |
| **Depends on** | XEP-0494 (`urn:xmpp:cam:0`), XEP-0198, XEP-0357 |

## 1. Purpose and requirements

XEP-0494 lists the clients that have access to an account, but has no
element for a session's resource and address, nor for the push
registrations a client made. A device list needs both: "this device" is
the session whose resource is the one the server bound for us, and an "End
session" button that also stops the pushes should say which push services
the client has. These elements carry them, in their own namespace, inside
the XEP's `<client/>`; a client that does not know them ignores them.

## 2. Version history

- v1.1.8: first version (read by libtacky; written by mod_client_access).

## 3. Wire format

Children of `<client xmlns='urn:xmpp:cam:0'/>` in a `<clients/>` answer to
the XEP's `<list/>`, each element in `https://ns.another.im/client-access/0`:

| element | attributes |
|---|---|
| `<session/>`, one per live or hibernated session | `resource`; `ip` (the address it connected from; an IPv4-mapped IPv6 one as IPv4); `state` `online` or `hibernated` (the connection lost, waiting for XEP-0198 resumption); `since` (DateTime: when the client's stream started, kept across resumption); `conn` (the server's connection type, ejabberd's `c2s`, `c2s_tls`, `websocket`, ...) when known |
| `<push/>`, one per push registration (XEP-0357) | `service`, the push service's JID; the node and the publish-options are not shown |
| `<last-address/>`, for a client not connected, only when the server keeps addresses (mod_client_access `store_ip: true`) | `ip`, the address its last session came from |

```xml
<iq type='result' id='l1'>
  <clients xmlns='urn:xmpp:cam:0'>
    <client connected='true' id='cP1q…' type='session'>
      <first-seen>2026-10-20T08:12:03Z</first-seen>
      <last-seen>2026-10-27T09:30:00Z</last-seen>
      <auth><fast/><password/></auth>
      <permission status='unrestricted'/>
      <user-agent><software>another.im</software><device>Pixel 8</device></user-agent>
      <session xmlns='https://ns.another.im/client-access/0' resource='another.im.Ab3dE…'
               ip='203.0.113.9' state='hibernated' since='2026-10-27T07:58:41Z' conn='c2s_tls'/>
      <push xmlns='https://ns.another.im/client-access/0' service='push.another.im'/>
    </client>
    <client connected='false' id='cQ7z…' type='access'>
      <last-seen>2026-10-25T18:02:11Z</last-seen>
      <auth><fast/></auth>
      <permission status='unrestricted'/>
      <last-address xmlns='https://ns.another.im/client-access/0' ip='198.51.100.4'/>
    </client>
  </clients>
</iq>
```

## 4. Processing

The reader (`clientaccess.tcl OnList`) adds to each `clients list` row:

- `sessions`: one `{resource ip state since conn}` per `<session/>`, in
  document order, a missing attribute `""`; `{}` when there is none;
- `push`: the `service` of each `<push/>`; `{}` when there is none;
- `last_ip`: the first `<last-address/>`'s `ip`; `""` when there is none.

Elements in other namespaces, and these in the XEP's or Prosody's, are not
read. A row is never refused for a missing or odd value: the values are
shown, not acted on. Since 1.3.0 the row whose `sessions[].resource` is
the bound JID's resource is marked `self` 2 (this device, surely), and
`clients revoke` refuses it without `force`; without these elements the
mark is a guess by the user agent (`self` 1, see the Client type).

`clients supported` answers 1 when the account's (or its server's)
disco#info lists `urn:xmpp:cam:0`, else when a `<list/>` (in the XEP's
namespace, then in Prosody's `xmpp:prosody.im/protocol/manage-clients`) is
answered with `<clients/>`; 0 otherwise.

## 5. Security considerations

The addresses and push services are the account's own, given to the
account's own sessions only (the server answers anyone else `forbidden`,
and libtacky takes a reply only from its own server). A server that keeps
addresses for clients not connected (`store_ip`) keeps personal data; it is
off by default.

## 6. Interoperability

Other servers send none of these: the rows carry `{}`, `{}` and `""`, and
everything the XEP gives is as before. Other clients ignore the elements.
