/* The wire types: PEP node names, key lookup and struct lifecycle.
 *
 * Parsing and serialising OMEMO elements is the host's job now, so what used
 * to be a parser suite is what remains library-side. The element shapes the
 * two profiles disagree about are pinned in the host's own binding suite.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <protobuf-c/protobuf-c.h>

#include "WhisperTextProtocol.pb-c.h"
#include "tacky_omemo.h"

static int failed = 0;

static void check(const char *name, int cond) {
    printf("  %-4s %s\n", cond ? "ok" : "FAIL", name);
    if (!cond) failed++;
}

static void test_nodes(void) {
    puts("pep nodes");
    char buf[128];
    ao_profile_bundles_node(AO_PROFILE_LEGACY, 42, buf, sizeof buf);
    check("legacy bundles node is per-device",
          !strcmp(buf, "eu.siacs.conversations.axolotl.bundles:42"));
    ao_profile_bundles_node(AO_PROFILE_V2, 42, buf, sizeof buf);
    check("v2 bundles node is shared", !strcmp(buf, "urn:xmpp:omemo:2:bundles"));
    check("namespace lookup round-trips",
          ao_profile_from_namespace(ao_profile_namespace(AO_PROFILE_V2)) == AO_PROFILE_V2);
    check("unknown namespace is not a profile",
          ao_profile_from_namespace("urn:xmpp:otr:0") == 0);
    check("legacy devices node",
          !strcmp(ao_profile_devices_node(AO_PROFILE_LEGACY),
                  "eu.siacs.conversations.axolotl.devicelist"));
    check("v2 devices node",
          !strcmp(ao_profile_devices_node(AO_PROFILE_V2), "urn:xmpp:omemo:2:devices"));
}

static void test_key_for(void) {
    puts("key lookup");
    ao_key_entry keys[2];
    memset(keys, 0, sizeof keys);
    keys[0].recipient_device_id = 11;
    keys[1].recipient_device_id = 22;
    ao_encrypted e;
    memset(&e, 0, sizeof e);
    e.keys = keys;
    e.key_count = 2;

    check("a key addressed to us is found", ao_encrypted_key_for(&e, 22) == &keys[1]);
    check("one addressed elsewhere is not", ao_encrypted_key_for(&e, 33) == NULL);
    check("no element is not a match", ao_encrypted_key_for(NULL, 11) == NULL);
}

static void test_free(void) {
    puts("struct lifecycle");
    /* Every free runs on partly-filled structs: the host fills these field by
     * field out of an element, and may give up halfway. */
    ao_encrypted e;
    memset(&e, 0, sizeof e);
    e.keys = calloc(1, sizeof *e.keys);
    e.key_count = 1;
    e.keys[0].data = malloc(4);
    e.keys[0].data_len = 4;
    ao_encrypted_free(&e);
    check("freeing an encrypted element clears it", e.keys == NULL && e.key_count == 0);
    ao_encrypted_free(&e);
    check("and freeing it twice is safe", e.keys == NULL);

    ao_bundle b;
    memset(&b, 0, sizeof b);
    b.identity_key = malloc(33);
    b.identity_key_len = 33;
    b.pre_keys = calloc(2, sizeof *b.pre_keys);
    b.pre_key_count = 2;
    b.pre_keys[0].key = malloc(33);
    ao_bundle_free(&b);
    check("freeing a bundle clears it", b.pre_keys == NULL && b.identity_key == NULL);

    ao_device_list l;
    memset(&l, 0, sizeof l);
    l.devices = calloc(3, sizeof *l.devices);
    l.count = 3;
    ao_device_list_free(&l);
    check("freeing a device list clears it", l.devices == NULL && l.count == 0);

    ao_encrypted_free(NULL);
    ao_bundle_free(NULL);
    ao_device_list_free(NULL);
    check("NULL is accepted everywhere", 1);
}

/* The vendored protobuf-c tag parser on a field tag of five varint bytes:
 * the fifth byte is shifted by 25, and with bit 6 set the value leaves an
 * int's width, which was undefined before the (uint32_t) cast (review
 * 2026-09-28 L6, seen under UBSan on random key-exchange input). Such a tag
 * is nobody's field, so the parser records it as unknown and the message
 * still unpacks; under UBSan the old code aborted here. */
static void test_wide_tag(void) {
    puts("protobuf-c: a five-byte field tag");
    /* tag 0x0f | ... , wire type 0 (varint): four continuation bytes, then
     * 0x40 -- bit 6 set, so the shift by 25 sets bit 31 -- then the varint
     * value 0. */
    static const uint8_t wide[] = { 0xf8, 0xff, 0xff, 0xff, 0x40, 0x00 };
    ProtobufCMessage *m = protobuf_c_message_unpack(
        &textsecure__signal_message__descriptor, NULL, sizeof wide, wide);
    check("a message with a tag past 2^31 still unpacks", m != NULL);
    check("the tag is kept as one unknown field",
          m != NULL && m->n_unknown_fields == 1);
    if (m != NULL) protobuf_c_message_free_unpacked(m, NULL);

    /* The same with bit 6 clear (tag 2^28 + ...): defined either way. */
    static const uint8_t narrow[] = { 0xf8, 0xff, 0xff, 0xff, 0x08, 0x00 };
    m = protobuf_c_message_unpack(
        &textsecure__signal_message__descriptor, NULL, sizeof narrow, narrow);
    check("a five-byte tag under 2^31 unpacks too", m != NULL && m->n_unknown_fields == 1);
    if (m != NULL) protobuf_c_message_free_unpacked(m, NULL);
}

static void test_status_str(void) {
    puts("status strings");
    /* The binding hands these to Tcl as the error message, so every status
     * the library returns has its own, and none is the fallback. */
    int distinct = 1, named = 1;
    for (int a = AO_OK; a <= AO_E_PAYLOAD; a++) {
        const char *sa = ao_status_str((ao_status)a);
        if (!sa || !*sa || !strcmp(sa, "unknown status")) named = 0;
        for (int b = AO_OK; b < a; b++)
            if (!strcmp(sa, ao_status_str((ao_status)b))) distinct = 0;
    }
    check("every status has a message of its own", named && distinct);
    check("ok reads as ok", !strcmp(ao_status_str(AO_OK), "ok"));
    check("a value past the last status is unknown",
          !strcmp(ao_status_str((ao_status)(AO_E_PAYLOAD + 1)), "unknown status"));
}

int main(void) {
    test_nodes();
    test_key_for();
    test_free();
    test_wide_tag();
    test_status_str();
    printf("%s\n", failed ? "FAILED" : "all passed");
    return failed ? 1 : 0;
}
