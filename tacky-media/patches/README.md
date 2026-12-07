# patches/

What tacky-media changes in the sources it builds, and where each change
stands upstream. The Makefile applies `libdatachannel-*.patch` to the
hard-linked copy of the submodule and `libressl-*.patch` to the LibreSSL it
builds (`make libressl`, `win-libressl`); a patch that upstream has taken is
removed here once the pinned version carries the fix.

| patch | upstream | status |
|---|---|---|
| `libressl-dtls-no-query-mtu.patch` | LibreSSL (OpenBSD `src/lib/libssl/d1_lib.c`) | **not reported yet** as of 2026-10-05; still present in OpenBSD `d1_lib.c` r1.70 (2026-09-21). The report below is ready to send. |
| `libdatachannel-ipv6-ice-url.patch` | libdatachannel (`src/configuration.cpp`, `parse_url`) | **not reported yet** as of 2026-10-07; still in v0.24.6. Upstream-worthy as it stands: the IPv6 branch of `IceServer::IceServer` is dead code without it. The report below is ready to send. |
| `libdatachannel-dcep-open-once.patch` | libdatachannel (`src/impl/datachannel.cpp`, `OutgoingDataChannel::open`) | **not reported yet** as of 2026-10-07; still in v0.24.6. Upstream-worthy: a channel created as the SCTP transport connects sends its DCEP OPEN twice and the peer closes it (found by `test_contract`'s glare section, the side that opens on "connected"). The patch's header is the report. |
| `libdatachannel-capi-exit-order.patch` | libdatachannel (`src/capi.cpp`, the C API's globals) | **not reported yet** as of 2026-11-10; still in v0.24.6 and on master. Upstream-worthy: `userPointerMap` and `mutex` are destroyed before the maps whose destructors' callbacks read them, so exit() with a peer connection open segfaults under glibc 2.43 / gcc 16 (Debian forky; found by `test_contract`'s exit section). The patch's header is the report. |
| `libdatachannel-capi-certificate.patch` | libdatachannel (`include/rtc/rtc.h`, `src/capi.cpp`) | **ours, not for upstream as it stands** (2026-12-07): the C API gains `rtcConfiguration.certificatePem`/`keyPem` (the C++ Configuration has them) and `rtcGenerateCertificatePem`, for `tacky_media_generate_certificate` (ABI 1.9). Upstream would want the generator in its own shape; the struct fields are worth offering. |
| ~~`libdatachannel-dtls-bio-lock.patch`~~ | libdatachannel | fixed upstream in 0.24.4 ("fix: OpenSSL DTLS input BIO synchronization"); removed 2026-10-05 with the bump to 0.24.6 |
| ~~`libdatachannel-export-media-api.patch`~~ | libdatachannel | fixed upstream in 0.24.4 ("Export remaining C-API symbols for the Windows DLL"); removed 2026-10-05 |

## The LibreSSL report

Send to `tech@openbsd.org` (libssl is developed in OpenBSD's tree; diffs go
there), plain text, the diff inline, no attachment and no HTML; or open it
at <https://github.com/libressl/portable/issues>. The diff was made with
`diff -up` against `src/lib/libssl/d1_lib.c` r1.70 of 2026-09-21 (the
`libressl/openbsd` mirror of the OpenBSD tree) and applies to LibreSSL
4.3.2's `ssl/d1_lib.c` with a 52-line offset. The text:

---

Subject: libssl: DTLS drops the MTU after retransmissions even with SSL_OP_NO_QUERY_MTU

Hi,

I am not a libssl developer, so please bear with me; I ran into this while
building a small WebRTC stack on libdatachannel over LibreSSL 4.3.2, and
the fix looks small enough that I am sending it rather than only a report.

What happens: libdatachannel sets SSL_OP_NO_QUERY_MTU and its own MTU with
SSL_set_mtu(), and its BIO is a custom one that does not know the DGRAM
controls (it returns 0 for them). When a DTLS handshake gets no answer at
all, which is normal for us (a call to a browser that already closed),
libssl retransmits. After the second retransmission dtls1_check_timeout_num()
in lib/libssl/d1_lib.c replaces the MTU with the BIO's answer to
BIO_CTRL_DGRAM_GET_FALLBACK_MTU, which is 0 here. The third retransmission
then hits the OPENSSL_assert(s->d1->mtu >= dtls1_min_mtu()) in
dtls1_do_write() and the whole process exits. I would have expected the
handshake to fail with SSL_R_READ_TIMEOUT_EXPIRED after DTLS1_TMO_ALERT_COUNT
tries, which is what happens once the MTU is left alone.

The other place that asks the BIO about the MTU, dtls1_do_write(), skips it
when SSL_OP_NO_QUERY_MTU is set; dtls1_check_timeout_num() does not check
the option. OpenSSL checks it in the same function (since 1.0.2, if I read
their history right), so the diff below just does the same.

I have been building LibreSSL 4.3.2 with this change for a while now: the
crash is gone, and the DTLS handshakes and our test suite behave as before.
The diff is against -current's d1_lib.c (r1.70); it applies to 4.3.2 as
well with an offset.

Index: lib/libssl/d1_lib.c
--- lib/libssl/d1_lib.c
+++ lib/libssl/d1_lib.c
@@ -305,7 +305,8 @@ dtls1_check_timeout_num(SSL *s)
 	s->d1->timeout.num_alerts++;
 
 	/* Reduce MTU after 2 unsuccessful retransmissions */
-	if (s->d1->timeout.num_alerts > 2) {
+	if (s->d1->timeout.num_alerts > 2 &&
+	    !(SSL_get_options(s) & SSL_OP_NO_QUERY_MTU)) {
 		s->d1->mtu = BIO_ctrl(SSL_get_wbio(s),
 		    BIO_CTRL_DGRAM_GET_FALLBACK_MTU, 0, NULL);
 

If it helps, the way to see it without WebRTC is a DTLS client over a
BIO_s_mem() pair with SSL_OP_NO_QUERY_MTU and SSL_set_mtu(ssl, 1200), whose
peer's flight is never delivered, calling DTLSv1_handle_timeout() at each
DTLSv1_get_timeout(): the third timeout aborts without the diff and keeps
retransmitting with it.

Thanks for looking,
<your name>

---

## The libdatachannel report

Open at <https://github.com/paullouisageneau/libdatachannel/issues> (or as a
pull request with the patch's hunk). The text:

---

Title: IceServer refuses URLs with an IPv6 literal host ("stun:[2001:db8::1]:3478")

`rtc::IceServer(const string &url)` throws "Invalid ICE server port in URL"
for an ICE server given by an IPv6 address, e.g. `stun:[2001:db8::1]:3478`
or `turn:user:pass@[2001:db8::1]:3478?transport=udp` (RFC 7064/7065 URIs
take an RFC 3986 IP-literal there). `parse_url` in `src/configuration.cpp`
matches the host as `[^:/?#]*`, which stops at the first colon inside the
brackets, so the port group gets `2001:db8::1]:3478` and `std::stoul`
fails. The constructor already strips the brackets of an IPv6 literal, but
that branch cannot be reached.

Letting the host group take a bracketed literal fixes it without moving
any group index:

    (([[][^]/?#]*[]]|[^:/?#]*)(:([^/?#]*))?)

(bracket expressions for `[` and `]`, because libstdc++'s
`std::regex::extended` rejects `\[`). With it the five URLs of our test
(IPv4 and IPv6, STUN and TURN, percent-encoded credentials, `turns:` with a
host name) parse as before or now parse, and `foo://bar` is still refused
by the scheme check. Tested against v0.24.6.

---

## When upstream takes it

For LibreSSL: bump the pin (`LIBRESSL_VER`, `LIBRESSL_SHA256` in the
Makefile) to the release that carries the fix, delete
`libressl-dtls-no-query-mtu.patch` (the Makefile's glob then applies
nothing), and move its row above into the struck-through part of the table
with the version. For libdatachannel: move the submodule
(`third_party/libdatachannel`) to that release, delete
the libdatachannel patch it carries, and strike its row through the same way.
