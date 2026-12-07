/*
 * tacky_core.h - the C ABI of tacky-core, libtacky_core: the stream core, the XML view, TLS and JSON (tacky_stream.h until 2026-10-08).
 *
 * Written by hand, not generated: the Rust behind it (src/ffi/stream.rs,
 * src/ffi/xml.rs, src/ffi/json.rs, src/view.rs) is kept out of cbindgen's tacky_ffi.h, which
 * includes this file for the types the two share (the certificate report
 * and the trust overrides of tacky_net_tls_*, the sans-io TLS client that
 * was tacky_tls_* until 2026-10-07, its info struct tacky_tls_info_t).
 *
 * The stream core is what the host cannot do well itself: bytes to elements
 * and back on a secured connection. It resolves a domain (SRV, XEP-0156
 * host-meta), connects (TCP with STARTTLS or direct TLS, or a WebSocket),
 * verifies the certificate (with the host's pins and exceptions), reads the
 * stream into elements under fixed bounds and writes elements out. It knows
 * nothing an element means: authentication, binding, stream management and
 * every stanza are the host's. No JSON crosses this ABI; an element crosses
 * as the plain C view below, both ways.
 *
 * Three parts:
 *
 *   tacky_xml_node_t   the element view: a node, its attributes, its
 *            text and its children, every string a pointer and a length.
 *   tacky_stream_*     one handle per connection: connect, poll events,
 *            open (and restart) the stream, send elements, close.
 *   tacky_xml_*        the same view for XML that never was on a wire (an
 *            OMEMO envelope, a bookmark's extensions): parse and write.
 *   tacky_json_*       JSON text parsed into a view of the same kind
 *            (tacky_json_node_t), for a host with no parser of its own.
 *
 * Conventions, for every function below:
 *   - Statuses are TACKY_STREAM_OK (0) or a negative TACKY_STREAM_E_* code.
 *     On a failure tacky_stream_last_error() holds a NUL-terminated message
 *     for the calling thread, valid until the next failing call on it. The
 *     slot is the library's one (tacky_net_tls_last_error and
 *     tacky_keyring_last_error read the same), so read it before making
 *     another call.
 *   - Strings are tacky_str_t: UTF-8, not NUL-terminated, a pointer and a
 *     length. A length of 0 is the empty string whatever the pointer (it
 *     may be NULL). Strings handed in are checked: not UTF-8 is
 *     TACKY_STREAM_E_ARG.
 *   - A result of a length only the call knows is written by the
 *     out/out_cap/out_len convention of tacky_crypto.h: *out_len always
 *     receives the length, on success and on TACKY_STREAM_E_LENGTH from a
 *     too small out_cap, when nothing is written to out. out_cap 0 and out
 *     NULL ask for the length alone.
 *   - What the core hands out (an event's view, the link, a parsed
 *     fragment) is read-only to the host and lives as each function says.
 *     What the host hands in is read during the call only; the core keeps
 *     no pointer into it.
 *   - A Rust panic inside any call is caught at the boundary and answered
 *     TACKY_STREAM_E_PANIC with its message in tacky_stream_last_error();
 *     nothing unwinds into the host and the handle stays valid. The
 *     functions returning void record it and return.
 *   - Every tacky_stream_* function on one handle is called from one host
 *     thread, the same one for the handle's whole life. Different handles
 *     may live on different threads. The tacky_xml_* and tacky_json_*
 *     functions may be called from any thread.
 */
#ifndef TACKY_CORE_H
#define TACKY_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ------------------------------------------------------------------------
 * Status codes
 */

#define TACKY_STREAM_OK             0
/* A NULL where something was needed, a view or a value the call does not
 * take (a name that is not an XML NCName, text XML cannot carry, a view
 * past the bounds below, an unknown constant), a string that is not UTF-8,
 * XML that is not one well-formed element. */
#define TACKY_STREAM_E_ARG         (-1)
/* Not in this state: a send before the stream is open, a second connect,
 * an open before OPEN. */
#define TACKY_STREAM_E_STATE       (-2)
/* The connection has ended (CLOSED was polled or is waiting): only
 * tacky_stream_poll, tacky_stream_release, tacky_stream_info,
 * tacky_stream_stats, tacky_stream_set_max_bytes, tacky_stream_finish and
 * tacky_stream_destroy still answer. */
#define TACKY_STREAM_E_CLOSED      (-3)
/* out_cap is too small for the result; *out_len holds its length. */
#define TACKY_STREAM_E_LENGTH      (-4)
/* Not here: a channel binding this connection cannot give (no TLS, TLS 1.2
 * without extended master secret, a certificate whose hash has none), or a
 * function this build lacks. Never answered with empty data instead. */
#define TACKY_STREAM_E_UNAVAILABLE (-5)
/* A Rust panic, caught at the boundary. */
#define TACKY_STREAM_E_PANIC       (-6)

/* ------------------------------------------------------------------------
 * The element view
 *
 * A node is the host's own tree node field for field, so a binding is one
 * walk each way:
 *
 *   <message xmlns='jabber:client' to='a@b'>lead<body>hi</body>tail</message>
 *
 * is a node tag "message", ns "jabber:client", one attribute (ns "", name
 * "to", value "a@b"), body "lead", and one child: tag "body", ns
 * "jabber:client", body "hi", tail "tail". Character data is the node's
 * `body` (the text before its first child), then each child's `tail` (the
 * text after that child) in order, so mixed content is kept exactly.
 *
 * Attributes: `ns` "" for an unqualified one, else its namespace URI
 * ("http://www.w3.org/XML/1998/namespace" for xml:lang). Namespace
 * declarations are never attributes: a node says its namespace in `ns`, and
 * the writer makes every declaration the element needs. The one exception is
 * a stream header (HEADER, tacky_stream_open), whose `xmlns` attribute names
 * the stream's content namespace.
 *
 * Inbound (an event's node, a parsed fragment), `ns` is always the resolved
 * namespace and a root's `tail` is "". Outbound, a node's `ns` "" inherits
 * its parent's; a root's "" inherits the stream's content namespace in
 * tacky_stream_send, and is written with no namespace by tacky_xml_write,
 * where there is no parent to inherit from.
 *
 * Bounds, both ways: 100 levels, the root counting as 1, 65,536 elements in
 * one tree, 256 attributes in one start tag (namespace declarations
 * included), and 1 MiB of XML for one stanza or fragment, its start tag
 * included. Any one token (a name, an attribute value) may be as long as
 * the stanza bound leaves room for: a stanza whose attribute is longer is
 * refused as over 1 MiB, nothing narrower (an attribute over 8 KiB ended
 * the stream until 2026-10-07). Inbound, the core builds nothing past them
 * (a stream breaching them is CLOSED io, a fragment TACKY_STREAM_E_ARG);
 * outbound, a view past them is TACKY_STREAM_E_ARG before a byte is
 * written: the attributes are counted with the declarations the writer
 * adds (one default xmlns, one prefix per attribute namespace other than
 * xml), and the element's written length against 1 MiB, so the core never
 * writes what it would refuse to read. So is, outbound, a
 * tag or attribute name that is not an XML NCName, text (a body, a tail, an
 * attribute value, a namespace) holding a character outside XML's Char
 * production, an attribute given twice (one ns, one name), an attribute
 * named xmlns or in the namespace "http://www.w3.org/2000/xmlns/", or a
 * node in that namespace. Inbound, an attribute given twice (by its name as
 * written, or by its resolved name under two prefixes of one namespace) is
 * not well-formed, and so is a stream whose root is not the RFC 6120
 * stream header: CLOSED io.
 */

/* UTF-8 text, not NUL-terminated. len 0 is "", whatever p is. */
typedef struct {
    const char *p;
    size_t len;
} tacky_str_t;

typedef struct {
    tacky_str_t ns;                         /* "" when unqualified */
    tacky_str_t name;
    tacky_str_t value;
} tacky_xml_attr_t;

typedef struct tacky_xml_node {
    tacky_str_t tag;
    tacky_str_t ns;                         /* outbound "" inherits the parent's */
    tacky_str_t body;                       /* text before the first child */
    tacky_str_t tail;                       /* text after this node; "" at the root */
    const tacky_xml_attr_t *attrs;          /* NULL when n_attrs is 0 */
    size_t n_attrs;
    const struct tacky_xml_node *children;  /* contiguous, in document order */
    size_t n_children;
} tacky_xml_node_t;

/* ------------------------------------------------------------------------
 * Certificates and trust
 */

/* A certificate the verifier refused, as the facts a user decides on.
 * `reason` is one word: self_signed, unknown_issuer, expired,
 * not_yet_valid, hostname_mismatch, revoked or other; `detail` the TLS
 * library's own words; `subject` and `issuer` "CN=..., O=..." in the
 * certificate's order, "" when it could not be read; `sha256` the hash of
 * the leaf's DER. The validity is in seconds since the epoch, INT64_MIN
 * when not known. */
typedef struct {
    tacky_str_t host;
    tacky_str_t reason;
    tacky_str_t detail;
    tacky_str_t subject;
    tacky_str_t issuer;
    uint8_t sha256[32];
    int64_t not_before;
    int64_t not_after;
} tacky_cert_report_t;

/* A certificate the user accepted although it does not verify, for the
 * server name `host`: the pin of one exact leaf (`sha256_hex`, 64 hex digits,
 * colons and spaces ignored; "" for none), an exception for one exact leaf
 * (`ignore_sha256_hex`, the same way) until `ignore_until` (seconds since the
 * epoch; 0 or less for none), or both. An exception with no
 * ignore_sha256_hex accepts nothing: one for any certificate would take an
 * attacker's as readily as the one the user was shown. Consulted only after
 * normal verification refused; the handshake's signature is checked as
 * always. An entry with no host, or a sha256_hex or ignore_sha256_hex that
 * is not 32 bytes of hex, is TACKY_STREAM_E_ARG (TACKY_NET_TLS_E_ARG in
 * tacky_net_tls_*): a pin that pinned nothing would fail for a reason nothing
 * names. */
typedef struct {
    tacky_str_t host;
    tacky_str_t sha256_hex;
    int64_t ignore_until;
    tacky_str_t ignore_sha256_hex;
} tacky_trust_override_t;

/* What a tacky_net_tls_* connection negotiated (tacky_ffi.h), filled by its
 * info call. The strings are "" for what is not known yet: `protocol`
 * ("TLSv1_3", ...), `cipher`, `alpn` ("http/1.1" or ""), `server_name`,
 * `error` (the failure that ended the connection). `exception` and `pinned`
 * are the verdicts of tacky_stream_link_t under the same names: an
 * exception accepts the one leaf the user was shown for its host
 * (ignore_sha256_hex), a certificate nothing verified and possibly an
 * attacker's, so a host sends no credential over a connection that has
 * `exception` and not `pinned`, as the XMPP session keeps to channel-bound mechanisms on
 * such a stream. `certificate` is NULL, or the report of the certificate the
 * verifier refused. Everything it points at is the TLS handle's, valid
 * until the next call on that handle. (`exception` and `pinned` since
 * 2026-10-07, in what was padding before `certificate`: the size and every
 * other offset are as they were.) */
typedef struct {
    tacky_str_t protocol;
    tacky_str_t cipher;
    tacky_str_t alpn;
    tacky_str_t server_name;
    tacky_str_t error;
    uint8_t handshaking;                    /* 1 until the handshake completes */
    uint8_t peer_closed;                    /* 1 once close_notify arrived */
    uint8_t exception;                      /* 1: the certificate passed only
                                             * by a user's exception; 0
                                             * before the handshake */
    uint8_t pinned;                         /* 1: it passed by a user's pin
                                             * (0 for a pinned certificate
                                             * that verified on its own) */
    const tacky_cert_report_t *certificate;
} tacky_net_tls_info_t;

/* ------------------------------------------------------------------------
 * The stream
 *
 * One handle is one connection, new for every dial: a host that redials
 * makes a new handle and ignores whatever the old one still says.
 *
 * Life of a connection:
 *   1. tacky_stream_new, then tacky_stream_connect with the configuration.
 *      An I/O thread resolves, connects and secures; the call returns at
 *      once.
 *   2. OPEN arrives with the link (transport, host, TLS facts). With TLS
 *      REQUIRED the core has already spoken STARTTLS's preamble, so the
 *      host's first header is the secured stream's.
 *   3. The host opens the stream (tacky_stream_open with its header); the
 *      server's header arrives as HEADER, then its elements as ELEMENT.
 *      Each stream restart (after SASL success) is another
 *      tacky_stream_open on the same handle.
 *   4. tacky_stream_send writes one element; inbound ones keep arriving.
 *   5. The end is one CLOSED event, whatever ended it; FOOTER first when
 *      the server closed its stream in good order on its own. After the
 *      host's polite close, what the server sends in the grace is read
 *      only for its footer, and CLOSED comes alone. Nothing the server
 *      sends after its footer is kept or shown, and past 1 MiB of it the
 *      connection ends, CLOSED io.
 *
 * Threading: wake runs on the I/O thread. It fires when poll goes from
 * having nothing to having something, and again only after poll has once
 * answered kind 0. It may also run on the host's own thread from inside a
 * call: from tacky_stream_close(s, 0), which queues CLOSED itself, from a
 * tacky_stream_connect whose thread cannot start, from a
 * tacky_stream_send or tacky_stream_open whose element would take the
 * bytes not yet on the wire past 8 MiB (which ends the connection), and in
 * a browser build (which has no I/O thread) from any call or callback. It
 * must only nudge the host's event loop and must not call into the
 * library. It never runs once tacky_stream_destroy has
 * returned, so its user data may be freed right after. destroy cuts the
 * connection without waiting for the thread; the thread ends without
 * touching the handle.
 *
 * Back-pressure is the connection's own: input the host does not poll is
 * buffered to a cap, and past it the core stops reading the socket. Output
 * not yet on the wire (`queued_out`) is held to 8 MiB: a send that would
 * pass it, a server that has stopped reading, ends the connection.
 */

typedef struct tacky_stream tacky_stream_t;

/* "Events are waiting, come and poll." */
typedef void (*tacky_stream_wake_fn)(void *ud);

/* Event kinds (tacky_stream_event_t.kind). */
#define TACKY_STREAM_EV_NONE    0   /* nothing waiting */
#define TACKY_STREAM_EV_OPEN    1   /* connected and secured: `link` */
#define TACKY_STREAM_EV_HEADER  2   /* the server's stream header: `node` */
#define TACKY_STREAM_EV_ELEMENT 3   /* one top-level element: `node` */
#define TACKY_STREAM_EV_FOOTER  4   /* the server closed its stream: `node`
                                     * is a WebSocket <close/>, else NULL */
#define TACKY_STREAM_EV_CERT    5   /* a certificate was refused: `cert` */
#define TACKY_STREAM_EV_LOG     6   /* `code` a level, `text` the line */
#define TACKY_STREAM_EV_TRACE   7   /* `code` a direction, `text` the bytes */
#define TACKY_STREAM_EV_CLOSED  8   /* the end: `code` why, `text` in words */

/* LOG levels (`code` of a LOG event). */
#define TACKY_STREAM_LOG_ERROR 1
#define TACKY_STREAM_LOG_WARN  2
#define TACKY_STREAM_LOG_INFO  3
#define TACKY_STREAM_LOG_DEBUG 4

/* TRACE directions (`code` of a TRACE event): what the core said and heard
 * on its own, before the host's stream (the STARTTLS preamble), for a
 * console. */
#define TACKY_STREAM_TRACE_IN  0
#define TACKY_STREAM_TRACE_OUT 1

/* Why the connection ended (`code` of a CLOSED event). */
#define TACKY_STREAM_CLOSED_IO      1   /* a socket error, input that is
                                         * not XML, or the TLS cut without
                                         * close_notify before the server's
                                         * footer (truncated) */
#define TACKY_STREAM_CLOSED_TLS     2   /* the handshake or a record failed */
#define TACKY_STREAM_CLOSED_CERT    3   /* the certificate was refused; a
                                         * CERT event came first */
#define TACKY_STREAM_CLOSED_TIMEOUT 4   /* a step outlived its timeout */
#define TACKY_STREAM_CLOSED_RESOLVE 5   /* no address for the domain:
                                         * no candidate resolved */
#define TACKY_STREAM_CLOSED_EOF     6   /* the server ended the connection:
                                         * in the clear, with close_notify,
                                         * or after its footer; and the
                                         * host's own close */
#define TACKY_STREAM_CLOSED_REFUSED 7   /* every candidate refused us. A
                                         * walk whose candidates failed in
                                         * different ways ends with the
                                         * last one's code, io in place of
                                         * refused or resolve */
#define TACKY_STREAM_CLOSED_OVERSIZE 8  /* a stanza too large to skip: past
                                         * the 16 MiB skip ceiling, or a
                                         * token (a name, an attribute
                                         * value) over 1 MiB. One over a
                                         * per-stanza cap short of that is
                                         * skipped: an ELEMENT stub with a
                                         * <refused xmlns='https://ns.another.im/
                                         * refused/0'/> child. Not to be
                                         * resumed: the server would replay
                                         * it */

/* Channel bindings (tacky_stream_binding's `type`). */
#define TACKY_STREAM_CB_EXPORTER       1   /* tls-exporter, RFC 9266 (TLS 1.3) */
#define TACKY_STREAM_CB_TLS12_EXPORTER 2   /* the same label over TLS 1.2,
                                            * extended master secret only */
#define TACKY_STREAM_CB_END_POINT      3   /* tls-server-end-point, RFC 5929 */

/* Endpoints (tacky_stream_config_t.endpoint). */
#define TACKY_STREAM_ENDPOINT_SRV       0   /* look the domain up: SRV
                                             * (_xmpps-client, _xmpp-client),
                                             * then domain:5222 */
#define TACKY_STREAM_ENDPOINT_TCP       1   /* `host`:`port`, `direct_tls` or
                                             * STARTTLS */
#define TACKY_STREAM_ENDPOINT_WEBSOCKET 2   /* `url`, ws:// or wss:// (RFC 7395) */

/* TLS policy (tacky_stream_config_t.tls). */
#define TACKY_STREAM_TLS_REQUIRED 0   /* STARTTLS or direct TLS, or no stream */
#define TACKY_STREAM_TLS_PREFER   1   /* STARTTLS when offered; features
                                       * without it are handed over in the
                                       * clear */
#define TACKY_STREAM_TLS_NONE     2   /* plain TCP (components, tests) */

/* What tacky_stream_connect dials. Read during the call only. A zeroed
 * config with a domain looks the domain up and requires TLS. The struct
 * has no size or version field: new fields are appended at its end
 * (happy_eyeballs in 1.2.0, 168 to 176 bytes; lang in 1.3.0, 176 to 192
 * bytes; public_only in 1.3.8, 192 to 200 bytes on LP64), and a host built against an older tacky_core.h must be
 * rebuilt against the new one, since tacky_stream_connect reads every
 * field this header declares. */
typedef struct {
    tacky_str_t domain;                     /* the XMPP domain: SNI, the
                                             * certificate's name, the SRV
                                             * lookup */
    int endpoint;                           /* TACKY_STREAM_ENDPOINT_* */
    tacky_str_t host;                       /* TCP */
    tacky_str_t url;                        /* WEBSOCKET */
    uint16_t port;                          /* TCP; 0 is 5222, or 5223 with
                                             * direct_tls */
    int direct_tls;                         /* TCP: 1 for TLS from the first
                                             * byte (XEP-0368) */
    int tls;                                /* TACKY_STREAM_TLS_* */
    tacky_str_t ca_pem;                     /* PEM anchors trusted beside the
                                             * platform's roots; "" none */
    const tacky_trust_override_t *overrides;
    size_t n_overrides;
    int discover_websocket;                 /* SRV: 1 to try XEP-0156's
                                             * wss:// last. The host-meta
                                             * document is fetched under the
                                             * roots, ca_pem and the pins,
                                             * never an exception: what it
                                             * names is dialled verified for
                                             * its own host */
    uint32_t step_timeout_ms;               /* each connect step as a
                                             * whole: resolving a host and
                                             * connecting to it (all its
                                             * addresses together, each
                                             * started 250 ms after the one
                                             * before, RFC 8305), the
                                             * STARTTLS preamble, a TLS
                                             * handshake, a WebSocket's
                                             * handshake; 0 the default
                                             * (10 s). The SRV lookup has
                                             * its own 0.5 s per name. */
    tacky_str_t proxy_host;                 /* a SOCKS5 proxy every
                                             * candidate is dialled
                                             * through, named to it and
                                             * never resolved here (RFC
                                             * 1928); "" dials directly.
                                             * Through one, SRV looks
                                             * nothing up (neither SRV nor
                                             * host-meta) and dials the
                                             * domain on 5222. Refused by
                                             * the browser build */
    uint16_t proxy_port;                    /* with proxy_host: 1 to 65535 */
    tacky_str_t proxy_username;             /* RFC 1929; with
                                             * proxy_password "" offers no
                                             * login */
    tacky_str_t proxy_password;
    int happy_eyeballs;                     /* SRV: 1 for XEP-0495, the
                                             * targets of one SRV priority
                                             * resolved and raced together
                                             * (IPv6 first, the families
                                             * alternating, 250 ms apart)
                                             * before the next priority;
                                             * 0 one target after another.
                                             * Since 1.2.0 */
    tacky_str_t lang;                       /* a BCP 47 tag: xml:lang on the
                                             * header the core writes
                                             * itself (the STARTTLS
                                             * preamble's); "" none. Since
                                             * 1.3.0 */
    int public_only;                        /* 1 to dial none of a host's
                                             * loopback, private,
                                             * link-local, unique-local or
                                             * other special-purpose
                                             * addresses: a target the
                                             * server named (a redirect, a
                                             * resume location); a host
                                             * with no other address fails
                                             * as a resolve. Ignored
                                             * through a proxy. Since
                                             * 1.3.8 */
} tacky_stream_config_t;

/* What the connection is, as the host reports it. Valid until destroy. */
typedef struct {
    tacky_str_t transport;                  /* "tcp" or "websocket" */
    tacky_str_t host;                       /* the host connected to */
    tacky_str_t endpoint_source;            /* "srv" (looked up, or the domain
                                             * on 5222 for want of records),
                                             * "host-meta" (XEP-0156) or
                                             * "manual" (named in the config) */
    tacky_str_t tls_version;                /* "TLSv1.3", "TLSv1.2"; "" in the
                                             * clear or where the core does not
                                             * see the TLS (a browser's
                                             * WebSocket) */
    tacky_str_t cipher;                     /* as rustls names it, or "" */
    uint16_t port;
    uint8_t direct_tls;                     /* 1: TLS from the first byte */
    uint8_t encrypted;                      /* 1: the stream is under TLS */
    uint8_t exception;                      /* 1: the certificate passed only
                                             * by a user's exception */
    uint8_t pinned;                         /* 1: it passed by a user's pin
                                             * (0 for a pinned certificate
                                             * that verified on its own) */
    uint8_t opened;                         /* 1: the core has already written
                                             * the client's stream header and
                                             * read the server's, which happens
                                             * only with TLS PREFER when the
                                             * features offered no <starttls/>:
                                             * the HEADER and features ELEMENT
                                             * read in the clear follow OPEN,
                                             * and the host does not call
                                             * tacky_stream_open until a
                                             * restart. 0 in every other case
                                             * (REQUIRED after the preamble,
                                             * NONE, PREFER after STARTTLS):
                                             * the host opens the stream itself
                                             * after OPEN. */
    tacky_cert_report_t certificate;        /* the leaf's facts; reason and
                                             * detail "" when it verified */
} tacky_stream_link_t;

/* One event, filled by tacky_stream_poll. Every pointer in it (and every
 * string, node and report they reach) is valid until the next
 * tacky_stream_poll on the handle, tacky_stream_release or
 * tacky_stream_destroy, and is zeroed when it goes (an element may carry a
 * token). `link` is the exception: tacky_stream_info's, valid until
 * destroy. */
typedef struct {
    int kind;                               /* TACKY_STREAM_EV_* */
    int code;                               /* LOG: a level; TRACE: a
                                             * direction; CLOSED: why; else 0 */
    const tacky_xml_node_t *node;           /* HEADER, ELEMENT, FOOTER */
    tacky_str_t text;                       /* LOG, TRACE: the line; CLOSED:
                                             * the reason in words */
    const tacky_stream_link_t *link;        /* OPEN */
    const tacky_cert_report_t *cert;        /* CERT */
} tacky_stream_event_t;

typedef struct {
    uint64_t bytes_in;                      /* plaintext read (after TLS) */
    uint64_t bytes_out;
    uint64_t last_read_ms;                  /* tacky_stream_now_ms() of the
                                             * last read; 0 none yet */
    uint64_t queued_out;                    /* bytes written but not yet sent */
} tacky_stream_stats_t;

/* A new handle, not connected. `wake` may be NULL for a host that polls on
 * its own schedule. NULL only when out of memory. */
tacky_stream_t *tacky_stream_new(tacky_stream_wake_fn wake, void *ud);

/* Start the connection `cfg` describes; the outcome arrives as OPEN or
 * CLOSED (with CERT before it for a refused certificate). Once per handle:
 * again is TACKY_STREAM_E_STATE. A config that cannot work (no domain, an
 * unknown constant, a TCP endpoint without a host, a WebSocket without a
 * url, a malformed override, ca_pem without a certificate) is
 * TACKY_STREAM_E_ARG and the handle stays unconnected. */
int tacky_stream_connect(tacky_stream_t *s, const tacky_stream_config_t *cfg);

/* The next event into *ev, or kind TACKY_STREAM_EV_NONE when nothing waits.
 * Drops the previous event's view first. Answers after CLOSED too: kind 0
 * for ever once CLOSED has been polled. */
int tacky_stream_poll(tacky_stream_t *s, tacky_stream_event_t *ev);

/* Drop (and zero) the last polled event's view now rather than at the next
 * poll. */
void tacky_stream_release(tacky_stream_t *s);

/* Write a stream header and reset the reader, keeping the input not yet
 * parsed: the first open after OPEN, and every restart (RFC 6120 4.3.3).
 * `header` is a childless node in the shape HEADER arrives in: attributes
 * to, from, id, version, xml:lang, and `xmlns`, the stream's content
 * namespace ("jabber:client" when absent). On a WebSocket it is written as
 * <open/>. A header with xmlns "jabber:component:accept" (XEP-0114) maps
 * that namespace to and from "jabber:client" in every element after it, so
 * the host speaks one namespace either way: the stanza and each descendant
 * in the stream's namespace, down to the first element in another one,
 * under which nothing is mapped (a "jabber:client" message forwarded
 * inside "urn:xmpp:forward:0" crosses as it is, both ways). Before OPEN is
 * TACKY_STREAM_E_STATE. When the link says `opened` (the core opened the
 * stream in the clear), the host's first open is already the restart.
 * A restart is exact only when open is called before the next
 * tacky_stream_poll after the element that asks for it (<success/>,
 * <proceed/>): call it while handling that element. */
int tacky_stream_open(tacky_stream_t *s, const tacky_xml_node_t *header);

/* Write one element (one WebSocket frame). `*wire_len` (when not NULL)
 * receives the bytes it took on the wire, before TLS. Before the first
 * tacky_stream_open is TACKY_STREAM_E_STATE; a view the writer refuses is
 * TACKY_STREAM_E_ARG with nothing written. An element that would take the
 * bytes not yet on the wire past 8 MiB is TACKY_STREAM_E_CLOSED, nothing
 * queued, and ends the connection: CLOSED io, its text saying the server
 * is not reading. */
int tacky_stream_send(tacky_stream_t *s, const tacky_xml_node_t *el, size_t *wire_len);

/* The most bytes one element may take on the wire from now on: the
 * server's XEP-0478 <max-bytes/>, which the host reads from the stream
 * features and sets again from each new set of them (2026-10-08). An
 * element written longer is TACKY_STREAM_E_ARG from tacky_stream_send,
 * nothing written, its message naming both lengths, instead of a stream
 * the server closes with policy-violation. 0 sets no limit beyond the
 * writer's own 1 MiB, which a larger limit does not lift; a new handle has
 * none. Any state, the closed one included; it holds for this handle only. */
int tacky_stream_set_max_bytes(tacky_stream_t *s, size_t max_bytes);

/* End the connection. `polite` 1 writes the stream footer and waits (2 s at
 * most, counted from this call, whatever is still being written) for the
 * server's, then ends the TLS with close_notify before cutting; what the
 * server sends meanwhile is read only for its footer (no ELEMENT or FOOTER
 * follows). 0 cuts at once, dropping what was not polled yet, and may
 * follow a polite close still under way. CLOSED follows either way, with
 * code TACKY_STREAM_CLOSED_EOF and the text "closed by the host". */
int tacky_stream_close(tacky_stream_t *s, int polite);

/* Let a polite close under way finish before the handle goes: this
 * blocks, `wait_ms` at most, until what was queued and the footer are
 * written, the server's footer (or its hang-up) read, the TLS close_notify
 * written and the connection ended; the wait for the server's footer is
 * cut short of `wait_ms` (by a quarter, 100 ms at most) rather than the
 * whole grace, so the close_notify still goes out. Reading up to the
 * server's footer means it has read ours: a hang-up right behind our
 * footer, with the server's last stanzas unread (a reset), can reach a
 * busy server before the footer does. `*finished` (when not NULL) is 1
 * when it has, or when no polite close is under way (never closed, cut,
 * already over), 0 at the bound, the close still under way (the destroy
 * that follows cuts it). Call it right before tacky_stream_destroy, which
 * alone cuts at once: a footer still queued behind the host's last
 * stanzas would never reach the server, which then keeps the session for
 * a resumption (XEP-0198) that will not come. The browser's core never
 * waits (the page sends what it was given). */
int tacky_stream_finish(tacky_stream_t *s, uint32_t wait_ms, int *finished);

/* The channel binding `type` (TACKY_STREAM_CB_*) of the secured connection,
 * by the out/out_cap/out_len convention. A binding this connection cannot
 * give is TACKY_STREAM_E_UNAVAILABLE. The bytes never appear in an event
 * or a log. */
int tacky_stream_binding(tacky_stream_t *s, int type,
                         uint8_t *out, size_t out_cap, size_t *out_len);

/* The link, the same pointer OPEN carried, valid until destroy. Before OPEN
 * is TACKY_STREAM_E_STATE. */
int tacky_stream_info(tacky_stream_t *s, const tacky_stream_link_t **link);

/* Counters, any time. */
int tacky_stream_stats(const tacky_stream_t *s, tacky_stream_stats_t *st);

/* Cut the connection and free the handle; NULL is ignored. The last event's
 * view is zeroed and gone, and wake never runs again once this returns. */
void tacky_stream_destroy(tacky_stream_t *s);

/* Milliseconds on a monotonic clock (CLOCK_MONOTONIC; in a browser,
 * performance.now()), for deadlines that a change of the wall clock must
 * not move. Only differences mean anything. */
uint64_t tacky_stream_now_ms(void);

/* The message of the last failure on the calling thread, NUL-terminated;
 * "" when there has been none. Never NULL. */
const char *tacky_stream_last_error(void);

/* ------------------------------------------------------------------------
 * Fragments: the view for XML that never was on a wire
 *
 * The XML a stanza carries (a decrypted OMEMO envelope, a bookmark's
 * extensions) is a remote party's, so it is parsed under the stream reader's
 * bounds: 1 MiB of text, 100 levels, 65,536 elements, refused while
 * building. The codes are the stream's: TACKY_STREAM_E_ARG for anything
 * refused (with the reason in tacky_stream_last_error()), TACKY_STREAM_E_PANIC.
 */

typedef struct tacky_xml_doc tacky_xml_doc_t;

/* Parse exactly one element from `len` bytes of UTF-8 at `text` into *out,
 * freed with tacky_xml_free. *out is NULL on failure. */
int tacky_xml_parse(const uint8_t *text, size_t len, tacky_xml_doc_t **out);

/* The parsed element, valid until tacky_xml_free. NULL for a NULL doc. */
const tacky_xml_node_t *tacky_xml_root(const tacky_xml_doc_t *d);

/* Zero and free a parsed document; NULL is ignored. */
void tacky_xml_free(tacky_xml_doc_t *d);

/* Serialise one element to UTF-8 into *out, *out_len bytes (not
 * NUL-terminated), freed with tacky_xml_bytes_free. A carried element names
 * its own namespace; a root whose ns is "" is written without one. *out is
 * NULL on failure. */
int tacky_xml_write(const tacky_xml_node_t *el, uint8_t **out, size_t *out_len);

/* Zero and free what tacky_xml_write handed out; NULL is ignored. */
void tacky_xml_bytes_free(uint8_t *p, size_t len);

/* RFC 4013 SASLprep of `len` bytes of UTF-8 at `text`, prepared as a query
 * string (RFC 5802 2.2: unassigned code points allowed), into *out, *out_len
 * bytes (not NUL-terminated), freed with tacky_xml_bytes_free. Not UTF-8,
 * prohibited output (RFC 4013 2.3) and a bidirectional violation (RFC 3454
 * 6) are TACKY_STREAM_E_ARG naming what tripped; *out is NULL then, and for
 * an empty string. Printable ASCII comes back unchanged. */
int tacky_saslprep(const uint8_t *text, size_t len, uint8_t **out, size_t *out_len);

/* ------------------------------------------------------------------------
 * JSON: text to a view, for a host that reads JSON without a parser of its
 * own (an OAuth discovery document, a request on the wire, a backup file)
 *
 * Exactly one value, whitespace around it, parsed by serde_json; nesting
 * past 128 levels is refused. An object's members keep their document order
 * and a repeated key stays repeated. A number's text is an integer as it
 * was written when it fits 64 bits, any other number the shortest text that
 * reads back as the same double (1.50 is "1.5", 1e300 is "1e300"); a number
 * too large for a double is refused. A string's text is unescaped UTF-8 and
 * may hold U+0000; a lone surrogate escape reads as U+FFFD. Writing JSON is the
 * host's. The codes are the stream's: TACKY_STREAM_E_ARG for anything
 * refused (the reason in tacky_stream_last_error()), TACKY_STREAM_E_PANIC.
 */

#define TACKY_JSON_NULL   0
#define TACKY_JSON_FALSE  1
#define TACKY_JSON_TRUE   2
#define TACKY_JSON_NUMBER 3                 /* text is the number */
#define TACKY_JSON_STRING 4                 /* text is the string */
#define TACKY_JSON_ARRAY  5                 /* children are the elements */
#define TACKY_JSON_OBJECT 6                 /* children are the members' values */

typedef struct tacky_json_node {
    uint32_t kind;                          /* TACKY_JSON_* */
    tacky_str_t key;                        /* the member's name in an object; "" otherwise */
    tacky_str_t text;                       /* NUMBER and STRING; "" otherwise */
    const struct tacky_json_node *children; /* contiguous, in document order */
    size_t n_children;
} tacky_json_node_t;

typedef struct tacky_json_doc tacky_json_doc_t;

/* Parse exactly one JSON value from `len` bytes of UTF-8 at `text` into
 * *out, freed with tacky_json_free. *out is NULL on failure. */
int tacky_json_parse(const uint8_t *text, size_t len, tacky_json_doc_t **out);

/* The parsed value, valid until tacky_json_free. NULL for a NULL doc. */
const tacky_json_node_t *tacky_json_root(const tacky_json_doc_t *d);

/* Zero and free a parsed document; NULL is ignored. */
void tacky_json_free(tacky_json_doc_t *d);

#ifdef __cplusplus
}
#endif

#endif /* TACKY_CORE_H */
