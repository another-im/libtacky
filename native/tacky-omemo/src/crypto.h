#ifndef AO_CRYPTO_H
#define AO_CRYPTO_H

#include "tacky_omemo.h"
#include "signal_protocol.h"

/** The OpenSSL-backed crypto provider libomemo-c needs. */
signal_crypto_provider ao_crypto_provider(void);

/**
 * Ed25519 public key to its Curve25519 (Montgomery) equivalent.
 *
 * OMEMO 2 publishes identity keys as Ed25519 points; libomemo-c and this
 * library's store want the Montgomery form. Both are little-endian 32-byte
 * values and the map is u = (1 + y) / (1 - y) mod 2^255-19. Returns AO_E_RANGE
 * for a point that is not on the curve's usable range, which is what a
 * truncated or corrupt key looks like.
 */
ao_status ao_ed25519_to_curve25519(const uint8_t ed[32], uint8_t out[32]);

#endif
