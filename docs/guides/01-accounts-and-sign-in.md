## Accounts and sign-in

**Startup.** Ask `storage status` first. `locked` means no other module
works yet: show the lock screen (`storage info` says which slots exist, a
passphrase, a PIN or a device key) and gate everything below on `storage
unlock` succeeding. `pending-encrypt` and `pending-decrypt` mean a requested
migration runs before anything else does; `storage <MigrateProgress>`
reports it and `storage cancel_pending` drops it. Once `plaintext` or
`unlocked`, the backend connects every enabled account by itself; there is
no connect call. Run `account list {enabled: 1}` and open the main window if
it answers anything, the setup screen if it does not.

**Sign-in.** Creating the account is the credential check. Subscribe to
`conn <State>`, `conn <AuthError>` and `conn <ConnError>` for the account,
then send `account add` with the JID and the password and `account enable`.
Keep the account when `<State>` reaches `connected`; on `<AuthError>` show
its `message` and send `account remove`, since `add` stored the account
before anything was verified. `<ConnError>` is a transport failure the
session retries on its own (`<State>` says `waiting` with `retry_in`).
`account <CertificateUntrusted>` is the one question asked during a connect:
the server's certificate was refused (unknown issuer or self-signed, expired,
a name it does not carry), and the host answers with `account
trust_certificate` (pin that exact certificate for the host, by its
`sha256`), `account ignore_certificate_errors` (any certificate on that host
for seven days) or nothing, in which case the account stays offline.

**Sign-up.** XEP-0077 registration runs through the `register` module, one
session per `token`: `register connect` opens the session (with the server's
`preauth` from an invitation link when there is one), `register form`
answers the server's form, `register submit` sends it filled, `register
cancel` abandons it. A server behind a proof of work (anotherim-server) puts
an XEP-0158 `SHA-256` field in the form whose label is the hex suffix the
client's `sha256(from + counter)` must end with; the clients solve it with
the native solver. When the submit succeeds, `account add` and `account
enable` as above.

**A second device.** On the signed-in device, `account link_device` asks
the server for a token a second device can sign in with (XEP-0484) and
answers it with the JID, the mechanism and the WebSocket URL, also as an
`xmpp:...?login` URI to show as a QR code. On the new device, `account
add_from_uri` with that URI (or `account add` with the `token` and
`token-mechanism` fields) creates the account and signs it in without the
password; after its first session every device holds a FAST token of its
own, so the password is never typed again. When such a device's token, its
only credential, is refused as dead, `conn <AuthError>` carries `relink` 1:
the token is kept (a server that refused it by mistake does not lock the
device out), and the host offers to link the device again; `add_from_uri`
with a new link for the same account replaces the token and signs in. Any
other `<AuthError>` has `relink` 0. The same `add_from_uri` takes an
XEP-0445 invitation link (`xmpp:domain?register;preauth=TOKEN`): it holds
the token for the domain, and the next `register connect` to it presents it,
so the server asks for no proof of work.

**Going offline.** `account disable` disconnects and keeps the account;
`conn suspend` and `conn resume` are for a host that is about to be frozen
(a phone in the background); `conn set_online` tells the sessions whether
there is a network at all, so they wait instead of retrying.
