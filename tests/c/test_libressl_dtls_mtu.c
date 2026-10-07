/*
 * tacky-media/patches/libressl-dtls-no-query-mtu.patch, against the LibreSSL the tree
 * links: a DTLS client set up as libdatachannel sets one up -- its own BIO,
 * which answers BIO_CTRL_DGRAM_QUERY_MTU and BIO_CTRL_DGRAM_GET_FALLBACK_MTU
 * with 0, SSL_OP_NO_QUERY_MTU and an MTU of its own -- whose ClientHello
 * nobody answers. Unpatched, the third retransmission cut the MTU to the
 * BIO's 0, dtls1_do_write's OPENSSL_assert failed and OpenSSLDie _exit(1)ed
 * the process (a group call leg to a peer that went away killed the client).
 * Patched, the handshake just times out. Exit 0 and "ok" when it holds.
 */
#include <openssl/bio.h>
#include <openssl/err.h>
#include <openssl/ssl.h>
#include <stdio.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

static int sent;

static int bio_write(BIO *b, const char *in, int inl) { (void)b; (void)in; sent++; return inl; }
static int bio_read(BIO *b, char *out, int outl) { (void)out; (void)outl; BIO_set_retry_read(b); return -1; }
static long bio_ctrl(BIO *b, int cmd, long num, void *ptr) {
    (void)b; (void)num; (void)ptr;
    switch (cmd) {
    case BIO_CTRL_FLUSH: return 1;
    default: return 0; /* QUERY_MTU and GET_FALLBACK_MTU among them */
    }
}
static int bio_create(BIO *b) { BIO_set_init(b, 1); return 1; }

int main(void) {
    SSL_CTX *ctx = SSL_CTX_new(DTLS_method());
    SSL_CTX_set_options(ctx, SSL_OP_NO_QUERY_MTU);
    SSL *ssl = SSL_new(ctx);
    BIO_METHOD *m = BIO_meth_new(BIO_TYPE_BIO, "unanswered");
    BIO_meth_set_write(m, bio_write);
    BIO_meth_set_read(m, bio_read);
    BIO_meth_set_ctrl(m, bio_ctrl);
    BIO_meth_set_create(m, bio_create);
    BIO *b = BIO_new(m);
    SSL_set_bio(ssl, b, b);
    SSL_set_connect_state(ssl);
    SSL_set_mtu(ssl, 1232);
    SSL_do_handshake(ssl);
    /* Retransmit as libdatachannel's handleTimeout does, waiting out each
     * timer: 1 s, 2 s, 4 s, ... */
    for (int i = 0; i < 3; i++) {
        struct timeval tv;
        if (!DTLSv1_get_timeout(ssl, &tv)) break;
        usleep((useconds_t)(tv.tv_sec * 1000000 + tv.tv_usec) + 20000);
        if (DTLSv1_handle_timeout(ssl) < 0) break;
    }
    printf("ok: %d datagrams sent, the process is alive\n", sent);
    SSL_free(ssl);
    SSL_CTX_free(ctx);
    BIO_meth_free(m);
    return sent >= 4 ? 0 : 1;
}
