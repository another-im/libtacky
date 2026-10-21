/*
 * libotr_peer.c - libotr 4.1 (the reference OTR implementation) as one side
 * of tests/otr-interop/interop.py: the driver's line protocol on stdin and
 * stdout, every payload hex ("-" for none).
 *
 *   commands  query | recv HEX | send HEX | smp SECRET QUESTION|- |
 *             smpr SECRET | smpabort | end | info | max N | quit
 *   events    fp FINGERPRINT (at start) | out HEX | msg HEX | smp EVENT Q |
 *             ended | error HEX | info STATE FP SSID BOLD | fail HEX, and
 *             `ok` closing each command's answer
 *
 * The policy is ALLOW_V2 | ALLOW_V3, libotr's "manual" default, so its
 * query offers both versions and the other side has to pick 3 from a mixed
 * offer, as in the world. Fragments go out whole until `max N` sets
 * max_message_size; libotr then splits with OTRL_FRAGMENT_SEND_ALL.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <libotr/proto.h>
#include <libotr/message.h>
#include <libotr/privkey.h>
#include <libotr/instag.h>
#include <libotr/userstate.h>
#include <libotr/context.h>
#include <libotr/tlv.h>

#define ME    "libotr@example.org"
#define PEER  "tacky@example.org"
#define PROTO "xmpp"
#define POLICY (OTRL_POLICY_ALLOW_V2 | OTRL_POLICY_ALLOW_V3)

static OtrlUserState us;
static int max_size;

static void
hexout(const char *word, const unsigned char *p, size_t n)
{
    size_t i;
    printf("%s ", word);
    if (n == 0) printf("-");
    for (i = 0; i < n; i++) printf("%02x", p[i]);
    printf("\n");
}

static size_t
unhex(const char *h, unsigned char *out, size_t cap)
{
    size_t n = 0;
    if (strcmp(h, "-") == 0) return 0;
    while (h[0] && h[1] && n < cap) {
        unsigned v;
        if (sscanf(h, "%2x", &v) != 1) break;
        out[n++] = (unsigned char) v;
        h += 2;
    }
    return n;
}

static ConnContext *
child(void)
{
    return otrl_context_find(us, PEER, ME, PROTO, OTRL_INSTAG_BEST, 0, NULL, NULL, NULL);
}

static OtrlPolicy cb_policy(void *o, ConnContext *c) { (void) o; (void) c; return POLICY; }
static int cb_logged_in(void *o, const char *a, const char *p, const char *r) { (void) o; (void) a; (void) p; (void) r; return 1; }
static void
cb_inject(void *o, const char *a, const char *p, const char *r, const char *msg)
{
    (void) o; (void) a; (void) p; (void) r;
    hexout("out", (const unsigned char *) msg, strlen(msg));
}
static void cb_update(void *o) { (void) o; }
static void cb_new_fp(void *o, OtrlUserState u, const char *a, const char *p, const char *n, unsigned char f[20])
{ (void) o; (void) u; (void) a; (void) p; (void) n; (void) f; }
static void cb_write_fp(void *o) { (void) o; }
static void cb_secure(void *o, ConnContext *c) { (void) o; (void) c; }
static void cb_insecure(void *o, ConnContext *c) { (void) o; (void) c; }
static void cb_still(void *o, ConnContext *c, int r) { (void) o; (void) c; (void) r; }
static int cb_max(void *o, ConnContext *c) { (void) o; (void) c; return max_size; }
static void cb_timer(void *o, unsigned int i) { (void) o; (void) i; }

static void
cb_smp(void *o, OtrlSMPEvent ev, ConnContext *c, unsigned short pct, char *question)
{
    (void) o; (void) c; (void) pct;
    switch (ev) {
    case OTRL_SMPEVENT_ASK_FOR_SECRET: printf("smp asked -\n"); break;
    case OTRL_SMPEVENT_ASK_FOR_ANSWER:
        hexout("smp asked", (const unsigned char *) (question ? question : ""), question ? strlen(question) : 0);
        break;
    case OTRL_SMPEVENT_IN_PROGRESS: printf("smp progress -\n"); break;
    case OTRL_SMPEVENT_SUCCESS: printf("smp succeeded -\n"); break;
    case OTRL_SMPEVENT_FAILURE: printf("smp failed -\n"); break;
    case OTRL_SMPEVENT_ABORT: case OTRL_SMPEVENT_CHEATED: case OTRL_SMPEVENT_ERROR:
        printf("smp aborted -\n");
        break;
    default: break;
    }
}

static void
cb_msg_event(void *o, OtrlMessageEvent ev, ConnContext *c, const char *message, gcry_error_t err)
{
    (void) o; (void) c; (void) err;
    if (ev == OTRL_MSGEVENT_CONNECTION_ENDED) printf("ended\n");
    if (ev == OTRL_MSGEVENT_RCVDMSG_UNREADABLE || ev == OTRL_MSGEVENT_RCVDMSG_MALFORMED ||
        ev == OTRL_MSGEVENT_RCVDMSG_GENERAL_ERR) {
        hexout("error", (const unsigned char *) (message ? message : "?"), message ? strlen(message) : 1);
    }
}

static OtrlMessageAppOps ops = {
    .policy = cb_policy,
    .is_logged_in = cb_logged_in,
    .inject_message = cb_inject,
    .update_context_list = cb_update,
    .new_fingerprint = cb_new_fp,
    .write_fingerprints = cb_write_fp,
    .gone_secure = cb_secure,
    .gone_insecure = cb_insecure,
    .still_secure = cb_still,
    .max_message_size = cb_max,
    .handle_smp_event = cb_smp,
    .handle_msg_event = cb_msg_event,
    .timer_control = cb_timer,
};

static void
fingerprint_hex(const unsigned char *fp, char out[41])
{
    int i;
    for (i = 0; i < 20; i++) sprintf(out + 2 * i, "%02X", fp[i]);
}

int
main(void)
{
    static char line[1 << 20];
    static unsigned char buf[1 << 19];
    char human[OTRL_PRIVKEY_FPRINT_HUMAN_LEN], fp[64];
    FILE *kf, *tf;
    size_t i, j;

    setvbuf(stdout, NULL, _IOLBF, 0);
    OTRL_INIT;
    us = otrl_userstate_create();
    kf = tmpfile();
    tf = tmpfile();
    if (kf == NULL || tf == NULL || otrl_privkey_generate_FILEp(us, kf, ME, PROTO) != 0 ||
        otrl_instag_generate_FILEp(us, tf, ME, PROTO) != 0) {
        fprintf(stderr, "libotr key setup failed\n");
        return 2;
    }
    otrl_privkey_fingerprint(us, human, ME, PROTO);
    for (i = 0, j = 0; human[i]; i++) if (human[i] != ' ') fp[j++] = human[i];
    fp[j] = '\0';
    printf("fp %s\nok\n", fp);

    while (fgets(line, sizeof line, stdin) != NULL) {
        char *cmd = strtok(line, " \n"), *a1 = strtok(NULL, " \n"), *a2 = strtok(NULL, " \n");
        size_t n;
        if (cmd == NULL) continue;
        if (strcmp(cmd, "query") == 0) {
            char *q = otrl_proto_default_query_msg(ME, POLICY);
            hexout("out", (const unsigned char *) q, strlen(q));
            free(q);
        } else if (strcmp(cmd, "max") == 0 && a1) {
            max_size = atoi(a1);
        } else if (strcmp(cmd, "recv") == 0 && a1) {
            char *newmsg = NULL;
            OtrlTLV *tlvs = NULL;
            int ignore;
            n = unhex(a1, buf, sizeof buf - 1);
            buf[n] = '\0';
            ignore = otrl_message_receiving(us, &ops, NULL, ME, PROTO, PEER, (const char *) buf,
                                            &newmsg, &tlvs, NULL, NULL, NULL);
            if (!ignore) {
                const char *shown = newmsg ? newmsg : (const char *) buf;
                ConnContext *c = child();
                if (c && c->msgstate == OTRL_MSGSTATE_ENCRYPTED && newmsg)
                    hexout("msg", (const unsigned char *) shown, strlen(shown));
                else
                    hexout("plain", (const unsigned char *) shown, strlen(shown));
            }
            if (tlvs && otrl_tlv_find(tlvs, OTRL_TLV_DISCONNECTED)) printf("ended\n");
            if (newmsg) otrl_message_free(newmsg);
            if (tlvs) otrl_tlv_free(tlvs);
        } else if (strcmp(cmd, "send") == 0 && a1) {
            char *msg = NULL;
            ConnContext *c = child();
            n = unhex(a1, buf, sizeof buf - 1);
            buf[n] = '\0';
            if (otrl_message_sending(us, &ops, NULL, ME, PROTO, PEER, c ? c->their_instance : OTRL_INSTAG_BEST,
                                     (const char *) buf, NULL, &msg, OTRL_FRAGMENT_SEND_ALL, NULL, NULL, NULL) != 0) {
                printf("fail 73656e64\n");
            } else if (msg != NULL) {
                hexout("out", (const unsigned char *) msg, strlen(msg));
                otrl_message_free(msg);
            }
        } else if (strcmp(cmd, "smp") == 0 && a1 && a2) {
            unsigned char q[1024];
            size_t qn = unhex(a2, q, sizeof q - 1);
            n = unhex(a1, buf, sizeof buf);
            q[qn] = '\0';
            if (qn) otrl_message_initiate_smp_q(us, &ops, NULL, child(), (const char *) q, buf, n);
            else otrl_message_initiate_smp(us, &ops, NULL, child(), buf, n);
        } else if (strcmp(cmd, "smpr") == 0 && a1) {
            n = unhex(a1, buf, sizeof buf);
            otrl_message_respond_smp(us, &ops, NULL, child(), buf, n);
        } else if (strcmp(cmd, "smpabort") == 0) {
            otrl_message_abort_smp(us, &ops, NULL, child());
        } else if (strcmp(cmd, "end") == 0) {
            ConnContext *c = child();
            otrl_message_disconnect(us, &ops, NULL, ME, PROTO, PEER, c ? c->their_instance : OTRL_INSTAG_BEST);
        } else if (strcmp(cmd, "info") == 0) {
            ConnContext *c = child();
            const char *st = "plaintext";
            char theirs[41] = "-", ssid[17] = "-";
            const char *bold = "-";
            if (c && c->msgstate == OTRL_MSGSTATE_ENCRYPTED) st = "encrypted";
            if (c && c->msgstate == OTRL_MSGSTATE_FINISHED) st = "finished";
            if (c && c->msgstate == OTRL_MSGSTATE_ENCRYPTED && c->active_fingerprint) {
                fingerprint_hex(c->active_fingerprint->fingerprint, theirs);
                for (i = 0; i < 8 && i < c->sessionid_len; i++) sprintf(ssid + 2 * i, "%02x", c->sessionid[i]);
                bold = c->sessionid_half == OTRL_SESSIONID_FIRST_HALF_BOLD ? "first" : "second";
            }
            printf("info %s %s %s %s\n", st, theirs, ssid, bold);
        } else if (strcmp(cmd, "quit") == 0) {
            printf("ok\n");
            break;
        } else {
            printf("fail 3f\n");
        }
        printf("ok\n");
    }
    otrl_userstate_free(us);
    return 0;
}
