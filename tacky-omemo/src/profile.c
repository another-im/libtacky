#include <stdio.h>
#include <string.h>

#include "tacky_omemo.h"

#define NS_LEGACY "eu.siacs.conversations.axolotl"
#define NS_V2     "urn:xmpp:omemo:2"

const char *ao_profile_namespace(ao_profile p) {
    return p == AO_PROFILE_V2 ? NS_V2 : NS_LEGACY;
}

const char *ao_profile_devices_node(ao_profile p) {
    return p == AO_PROFILE_V2 ? "urn:xmpp:omemo:2:devices"
                              : "eu.siacs.conversations.axolotl.devicelist";
}

int ao_profile_bundles_node(ao_profile p, uint32_t device_id, char *out, size_t cap) {
    if (!out || cap == 0) return -1;
    /* Legacy publishes one bundle node per device; OMEMO 2 uses a single node
     * with one item per device, so the id is irrelevant there. */
    if (p == AO_PROFILE_V2) {
        return snprintf(out, cap, "urn:xmpp:omemo:2:bundles");
    }
    return snprintf(out, cap, "eu.siacs.conversations.axolotl.bundles:%u", device_id);
}

ao_profile ao_profile_from_namespace(const char *ns) {
    if (!ns) return 0;
    if (!strcmp(ns, NS_LEGACY)) return AO_PROFILE_LEGACY;
    if (!strcmp(ns, NS_V2)) return AO_PROFILE_V2;
    return 0;
}

const char *ao_status_str(ao_status s) {
    switch (s) {
    case AO_OK:            return "ok";
    case AO_E_ARG:         return "invalid argument";
    case AO_E_PARSE:       return "malformed or unexpected element";
    case AO_E_RANGE:       return "value out of range for this profile";
    case AO_E_NOMEM:       return "out of memory";
    case AO_E_CRYPTO:      return "ratchet or cipher refused";
    case AO_E_NO_SESSION:  return "no session with this device";
    case AO_E_UNTRUSTED:   return "identity key changed or device not trusted";
    case AO_E_DUPLICATE:   return "message already decrypted";
    case AO_E_NOT_READY:   return "device lists or bundles still to fetch";
    case AO_E_NO_RECIPIENTS: return "no usable recipient devices";
    case AO_E_NOT_FOR_US:  return "message carries no key for this device";
    case AO_E_THROTTLED:   return "rate limited";
    case AO_E_NO_PREKEYS:  return "bundle has no pre-keys";
    case AO_E_PAYLOAD:     return "payload failed authentication";
    }
    return "unknown status";
}
