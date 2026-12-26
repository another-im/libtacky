# tacky/http: `tacky::http`, HTTP/1.1 in Tcl

The HTTP client every transfer of libtacky goes through (the builtin
transfer backend, `tacky/xmpp/client/httptransfer.tcl`, and through it file
sharing and a host's `http` module calls), and a library any
Tcl program can `package require tacky::http`. It speaks HTTP/1.1 over a
socket `tacky::core::net::socket::connect` dials (the stream core's resolve,
happy eyeballs and deadline) and, for https, over the channel a TLS library
wraps around that socket: by default `tacky::core::net::tls::import`
(rustls, the XMPP connection's roots and the user's anchor), or any other
the handle is given. It is Tcl from end to end and loads no C until its
first dial.

It does what uploads and downloads need and no more: GET, PUT and POST, one
request per connection, `Connection: close`, a body by Content-Length, a
response body by Content-Length, chunked or to the close, redirects, 1xx
skipped, a deadline, a cancel, progress, a size bound, a download resumed
from an offset (`Range: bytes=N-` with `If-Range`). No keep-alive, no
pipelining, no HTTP/2, no compression, no cookies, no proxies, no auth
schemes, no other ranges.

## The model

**A handle** (`open`) is a command to hear events and a TLS plug. It runs
any number of **transfers** at once, each started by `start` with a
**spec**, a dict:

| key | what |
|---|---|
| `id` | the caller's name for it, unique among the handle's running ones |
| `method` | `GET`, `PUT` or `POST` |
| `url` | `https://...`, or `http://...` to this machine only |
| `path` | a GET's sink file; a PUT's or POST's body file |
| `body`, `type` | a text body (sent as UTF-8) and its Content-Type |
| `secret_body` | `1`: the body, a text or a file, is a secret (a sign-in code, a token): a redirect repeats it within its origin only, and it is not sent over a certificate only an exception let through. Without it, the same holds for a form or JSON text carrying one of OAuth's (`code`, `code_verifier`, `refresh_token`, `client_secret`); a file is not read for one, `carries_secret TEXT` answers for a caller that has its text |
| `headers` | `{NAME VALUE ...}`, sent to the URL's origin only |
| `timeout_ms` | one deadline for the whole transfer, redirects included (0: none) |
| `max_bytes` | the most a response body may be (0: none) |
| `ca_file` | a PEM bundle trusted beside the platform's roots |
| `tls_overrides` | `{{host H ?sha256 S? ?ignore_until EPOCH?} ...}`: certificates the user accepted for H although they do not verify |
| `proxy` | `""` or `{host H port N ?username U? ?password W?}`: a SOCKS5 proxy every dial of the transfer goes through, redirects' included; the host is named to it and never looked up here, and nothing is dialled around it |
| `redirect_allowed` | a command asked `{*}CMD URL` before each redirect is followed (true, false, or `public`: follow, public-only from there) |
| `offset` | a GET's resume: the first N bytes of the body are at `path` already. `Range: bytes=N-` is asked (with `if_range` as If-Range) on every hop; a 206 starting at N is appended (a Content-Range starting elsewhere is the error `bad Content-Range: ...`), a 200 is written from the start, any other answer (a 416 among them) goes to memory and leaves the file as it was. Progress and `max_bytes` count the whole file |
| `if_range` | the validator a resume sends as If-Range: a done's `validator` |
| `public` | `1`: a fetch nobody asked for, to the public internet only: https, no proxy, and no dial (a redirect's neither) to an address of this device or a private, shared, link-local, unique-local, multicast or reserved range |

A GET with `path` streams its body to that file and never holds it in
memory; any other answer goes to memory, a mebibyte at most. A spec that is
wrong in shape is refused by `start` itself; everything else that can go
wrong (the URL, the headers, the trust anchor, the connection, TLS, the
answer) ends the transfer with a done event whose `error` says why.

**Events** reach the handle's command as `{*}CMD HANDLE EVENTS`, a list of
dicts, oldest first, always from the event loop and never from inside a
call of the library:

    {type progress id ID received N total N}
    {type done id ID status N error TEXT body TEXT url URL ?certificate C? ?retry_after S?
     ?validator V offset N? ?length N?}

Progress comes a few times a second at most and always at the end. The done
comes exactly once per started transfer, last: `status` is the HTTP code of
a completed exchange (any code; the caller judges it) with `error` empty, or
0 with `error` one of `cancelled`, `timeout`, `too large` or the reason. A
transfer whose certificate the TLS refused carries the refused leaf's report
in `certificate`. A 429 or 503 whose `Retry-After` says when to ask again
carries it in `retry_after`, whole seconds from now (an HTTP-date counted
down), a day at most. A download to a file whose 200 or 206 began writing
it carries `validator` (the answer's strong ETag, else its Last-Modified,
"" for neither) and `offset` (where that answer's bytes begin in the
file), an error's done too, so a caller can resume the file from its size
with `offset` and `if_range`; `cancel` answers the same fields at once.
`length` is the whole body's length when an answer said it.

**The TLS plug** is a command prefix, the handle's `-tls`. For an https URL
the library calls it with the dialled socket:

    {*}PLUG CHAN -servername HOST ?-cafile PEM? ?-pin SHA256? ?-ignore-until EPOCH?

and speaks HTTP/1.1 over the channel it answers (usually CHAN, TLS stacked
in place). `-pin` and `-ignore-until` come from the `tls_overrides` entry of
the host being dialled, the origin's or a redirect's, and are never given
for any other host. A `tacky::core::net::tls` channel has its handshake
driven by the library, so a refusal is reported with its reason and its
certificate; another library's channel does its handshake inside the first
reads and writes. A plug that raises ends the transfer with `https: MESSAGE`.

**The exception rule.** An exception accepts the one leaf the user was shown
for its host (`-ignore-sha256`, until `-ignore-until`), a certificate nothing
verified and possibly an attacker's, so over a `tacky::core::net::tls`
channel whose certificate passed only by one (a pin does not count), a
request that would send a credential ends, after the handshake and before
any of it goes out, with `the server's certificate is accepted only by an
exception; no credential is sent over it`. A credential is an
`Authorization`, `Proxy-Authorization` or `Cookie` header among those this
exchange sends (the origin's only), or a body that is a secret
(`secret_body`, the SSO code exchange, a refresh). It is the XMPP session's rule, which
keeps such a stream to channel-bound mechanisms; HTTP has none, so the
credential stays home. A request without one goes ahead.

**The loopback rule.** Plain http goes only to this machine (127.0.0.0/8,
`::1`, `localhost`): an http URL for any other host, by the spec or by a
redirect, ends the transfer with `plain http only to this machine: URL` and
is never dialled. Everything else is https.

**Redirects** (301, 302, 303, 307, 308 with a Location) are followed ten
deep. 303, and 301/302 of a PUT or POST, become a GET; 307 and 308 repeat
the request, a file body from its start. Never from https to http. The
caller's headers, and a text body that is a secret, stay with the
origin. `redirect_allowed`, when given, is asked first and a false answer
refuses the hop before anything is dialled; the answer `public` follows the
hop and holds the rest of the transfer to `public` (https, public addresses,
no proxy).

**The one-call verbs** `get`, `post` and `put` start a transfer on one
process-wide handle and call back once with the done dict; `cancel ID`
cancels one. They take the spec's keys as options (`-path`, `-body`,
`-type`, `-headers`, `-timeout-ms`, `-max-bytes`, `-ca-file`,
`-tls-overrides`, `-proxy`) plus `-progress` and `-command`.

## Concurrency

One handle runs any number of transfers at once, each on its own socket and
its own TLS channel, and nothing serialises them. Every step of a transfer
is a callback of the event loop (the dial's answer, a `fileevent`, an
`fcopy -command`, an `after`) that does a bounded piece of work and
returns; nothing in the library blocks, waits or spins:

- A step moves at most `CHUNK` bytes, 64 KiB: one read of the socket, one
  write of a text body, one `fcopy -size` of a file body or of a body going
  to a file. A turn of the event loop costs each busy transfer that much
  work and the TLS records for it, whatever the number of transfers.
- Sockets are non-blocking; the only blocking channels are the body and
  sink files on the local disk.
- The library never calls `vwait`, `update` or a bare `after MS`.
- Two costs are paid at once rather than in chunks: a text body is
  converted to UTF-8 when the transfer begins (send large bodies as files),
  and a memory answer, a mebibyte at most, is converted when it ends.
- The first TLS channel of a process loads the platform's root certificates
  inside `tacky::core::net::tls::import`, once.

`bulk` answers how many transfers are moving a file's bytes at the moment.
The XMPP sessions of the same process ask it before they give up a stream
whose probe went unanswered: a probe sent while an upload fills a phone's
uplink waits behind the upload's bytes, and the grace of an idle link
(a second) dropped the stream again and again for as long as it ran.

What a host or a caller must not do: block the event loop. The handle's
command, a verb's callbacks, a `redirect_allowed` rule and the TLS plug all
run inside the loop that drives every transfer of every handle; they must
return promptly and must never `vwait` or `update`, or every transfer waits
with them. tests/http/test_http_parallel.tcl holds the library to this:
several downloads and uploads of a few MiB at once, plain and TLS, under a
heartbeat that fails the suite when the loop is ever kept for 50 ms.

## Files

| file | holds |
|---|---|
| http.tcl | the package: its header is the API reference; the bounds; the handle API (`open`, `start`, `cancel`, `close`); the errors |
| spec.tcl | the spec: its keys and defaults, the body kind and the sink, what `start` refuses |
| url.tcl | URLs: parsing, resolving a Location (RFC 3986 §5.2), the loopback rule, Host and rendering |
| transfer.tcl | the state machine of one transfer: its state dict and documented keys, Step, Begin, Exchange, Finish, the deadline; the event queue and delivery; the concurrency model |
| connect.tcl | the dial over `socket::connect`, the TLS plug's wrap, the handshake, the trust options of the dialled host |
| request.tcl | the checks of the caller's headers and trust anchor, the request head, the body writer (text by `fileevent writable`, files by `fcopy`) |
| response.tcl | the response head's parsing, the body's framing, the chunked, Content-Length and to-the-close decoders (pure) |
| receive.tcl | reading the answer: the head, interim answers, the body into its sink (the decoder, or `fcopy` for a file), the bounds, completion |
| redirect.tcl | the redirect policy (pure) and the step that follows a hop |
| verbs.tcl | the one-call verbs over one shared handle |
| pkgIndex.tcl | `package ifneeded tacky::http 0.2` |

Every file is one set of procedures in `::tacky::http`; the public ones are
the seven in lower case, the rest are capitalised. A transfer's state is
one dict (transfer.tcl lists its keys), a handle's a few arrays (http.tcl).
The tests: tests/client/test_https.tcl is the conformance suite (every rule
above, over loopback servers and tacky-core's TLS test server);
tests/http/ holds a unit suite per concern (test_http_url, test_http_spec,
test_http_response, test_http_redirect), the plug's (test_http_tls_plug)
and the parallel one (test_http_parallel).

## An example

A program that downloads a file over https, with progress, and uploads it
again to a slot, on one handle, both at once:

```tcl
package require tacky::http

proc on_events {handle events} {
    foreach ev $events {
        set id [dict get $ev id]
        if {[dict get $ev type] eq "progress"} {
            puts "$id: [dict get $ev received] of [dict get $ev total]"
        } elseif {[dict get $ev error] ne ""} {
            puts "$id failed: [dict get $ev error]"
            incr ::left -1
        } else {
            puts "$id: HTTP [dict get $ev status] from [dict get $ev url]"
            incr ::left -1
        }
    }
}

set h [tacky::http::open -command on_events]
tacky::http::start $h {id photo method GET url https://example.org/photo.jpg
    path /tmp/photo.jpg timeout_ms 60000 max_bytes 104857600}
tacky::http::start $h {id notes method PUT url https://upload.example.org/slot/abc
    path /tmp/notes.txt type text/plain headers {Authorization {Bearer s3cret}}}
set left 2
while {$left > 0} { vwait left }
tacky::http::close $h
```

The `vwait` is the program's own main loop; the callback never waits. With
the verbs the download is one call:

```tcl
tacky::http::get https://example.org/photo.jpg -path /tmp/photo.jpg \
    -command {apply {{done} { puts [dict get $done status]; set ::finished 1 }}}
vwait finished
```
