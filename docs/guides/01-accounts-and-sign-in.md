## Accounts and sign-in

### Startup

1. Ask `storage status`. At the first start it is `plaintext`: nothing is
   encrypted, passwords included, until you send `storage encrypt` with a
   key, a PIN or a passphrase. Do it before the first `account add`
   ([using.md](../using.md#storage-layout)).
2. If `locked`, show the lock screen and wait for `storage unlock` to
   succeed.
3. Run `account list {enabled: 1}`. Open the main window if it returns
   accounts, the setup screen if not.

Enabled accounts connect by themselves. There is no connect call.

### Sign-in

1. Listen for `conn <State>`, `conn <AuthError>` and `conn <ConnError>`.
2. Send `account add` with the JID and password, then `account enable`.
3. When `<State>` is `connected`, the account is good.
4. On `<AuthError>`, show the message and send `account remove`.

`<ConnError>` is a network problem; the session retries by itself.

If the server's certificate is not trusted, `account <CertificateUntrusted>`
asks what to do. Answer with `account trust_certificate`,
`account ignore_certificate_errors`, or nothing to stay offline.

### Sign-up

1. `register connect -domain` opens a session; give it the host, port
   and tls the account will use, if any.
2. `register form` returns the server's form.
3. `register submit` sends it filled in.
4. On success, `account add` and `account enable` as above.

`register cancel` abandons it.

### A second device

1. On the signed-in device, `account link_device` returns an
   `xmpp:...?login` URI. Show it as a QR code.
2. On the new device, `account parse_uri` with that URI. If `way` is not
   empty (`tor`, `i2p`, `proxy`, or a later version's word), the first
   device does not reach the server directly: ask the user whether this one
   should not either.
3. `account add_from_uri` with the URI, `account set` with the route the
   user chose, then `account enable`. The library sets no route by itself.
   For an account this device already has, set the route before
   `add_from_uri`: an enabled one reconnects there at once.

No password is typed. If the link later stops working, `conn <AuthError>`
has `relink` set to 1; link the device again.

The token of a link needs a server that offers SASL2. Where it offers none
(ejabberd over WebSocket, for example), `conn <AuthError>` has the `code`
`TOKEN_UNUSABLE` (since 1.5.0). The password is not wrong: ask for it and set
it with `account set`, or connect another way. Where only the network is in
the way (the XMPP ports are blocked and the domain's WebSocket was tried
instead), the same `code` comes with `conn <ConnError>`: the session goes on
trying the ports, and the link works again once they are reachable.

### Going offline

- `account disable` disconnects and keeps the account. Until
  `account enable`, a file that is on the device still opens, and a request
  that needs the network is refused with the error `account disabled`, code
  `TACKY ACCOUNT DISABLED` (since 1.5.0). What signs the account in still
  works: `account oauth_begin`, `account link_device` and
  `account check_password`, through the account's proxy, Tor or I2P.
- `conn suspend` and `conn resume` are for an app going to the background.
- `conn set_online` tells the sessions whether there is a network. It does not
  keep an account offline: an account that is enabled, restored or resumed
  tries to connect at once all the same. An account that must not connect has
  to be disabled.
