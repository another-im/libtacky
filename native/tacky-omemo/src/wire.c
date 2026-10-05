/* The dual-stack OMEMO wire types.
 *
 * The two profiles differ in more than namespace:
 *
 *   device list   <list/>                    vs  <devices/>
 *   bundle        signedPreKeyPublic, ...    vs  spk, spks, ik, pk
 *   keys          <key/> under <header/>     vs  <keys jid='...'> groups
 *   new session   prekey='true'              vs  kex='true'
 *   iv            <iv/> on the wire          vs  none -- inside the SCE envelope
 *
 * Those are *element* differences, and elements are XMPP, not OMEMO. The
 * library therefore no longer parses or serialises XML: it takes and returns
 * ao_device_list, ao_bundle and ao_encrypted, and the host maps them onto
 * whatever its XML layer already produces. What is left here is the lifecycle
 * of those three structs.
 */

#include <stdlib.h>
#include <string.h>

#include "tacky_omemo.h"
#include "internal.h"

/* ---- device list -------------------------------------------------------- */

void ao_device_list_free(ao_device_list *l) {
    if (!l) return;
    free(l->devices);
    l->devices = NULL;
    l->count = 0;
}

/* ---- encrypted ---------------------------------------------------------- */

const ao_key_entry *ao_encrypted_key_for(const ao_encrypted *e, uint32_t device_id) {
    if (!e) return NULL;
    for (size_t i = 0; i < e->key_count; i++) {
        if (e->keys[i].recipient_device_id == device_id) return &e->keys[i];
    }
    return NULL;
}

void ao_encrypted_free(ao_encrypted *e) {
    if (!e) return;
    for (size_t i = 0; i < e->key_count; i++) {
        free(e->keys[i].jid);
        free(e->keys[i].data);
    }
    free(e->keys);
    free(e->iv);
    free(e->payload);
    memset(e, 0, sizeof *e);
}

/* ---- bundle ------------------------------------------------------------- */

void ao_bundle_free(ao_bundle *b) {
    if (!b) return;
    for (size_t i = 0; i < b->pre_key_count; i++) free(b->pre_keys[i].key);
    free(b->pre_keys);
    free(b->identity_key);
    free(b->signed_pre_key);
    free(b->signature);
    memset(b, 0, sizeof *b);
}
