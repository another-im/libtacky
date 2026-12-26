# tackyotr

The Tcl 9 binding of `tacky-otr` (`include/tacky_otr.h`): OTR version 3's
cryptography as the package `tacky::otr`, commands `tacky::otr::*`, every key
and secret of the protocol behind a handle, public bytes in and out. The
protocol itself (the messages, the AKE's and SMP's state machines,
fragments, TLVs, the store) is `tacky/xmpp/encryption/otr/otr-protocol.tcl`, the package
`tacky::xmpp::otr`. Until 1.3 these were the commands `tacky::crypto::otr::*`
of the package `tacky::crypto`; the names after the namespace, the arguments
and the results are unchanged.

    package require tacky::otr 0.1

## Commands

     tacky::otr::dsa_generate | dsa_import PRIV   -> otrdsaN
     tacky::otr::dsa_export H                     -> the private format
         (BYTE 1, MPIs p q g y x: to store, sealed in the account's store)
     tacky::otr::dsa_public H                     -> PUBKEY
     tacky::otr::dsa_fingerprint H                -> 20 bytes
     tacky::otr::dsa_sign H MAC32                 -> r || s (40 bytes)
     tacky::otr::dsa_verify PUBKEY MAC32 SIG      -> 1 or 0 (0 too for
         a key no OTR client makes)
     tacky::otr::fingerprint PUBKEY               -> 20 bytes
     tacky::otr::dh_new                           -> otrdhN
     tacky::otr::dh_public H                      -> MPI(g^x)
     tacky::otr::dh_commit H                      -> {AES_r(MPI(g^x)) SHA256(MPI(g^x))}
     tacky::otr::dh_reveal H                      -> r
     tacky::otr::dh_agree H MPI                   -> ssid (8 bytes)
     tacky::otr::dh_mac H m1|m2|m1p|m2p DATA      -> HMAC-SHA256 (32)
     tacky::otr::dh_verify H m1|m2|m1p|m2p DATA MAC -> 1 or 0
     tacky::otr::dh_crypt H c|cp DATA             -> AES128-CTR, zero IV
     tacky::otr::open_commit R ENC HASH           -> their MPI(g^x), or CRYPTO
         when ENC under R does not hash to HASH
     tacky::otr::dh_forget H                      (r and the AKE keys go)
     tacky::otr::dh_check MPI                     -> 1 for a legal D-H key
     tacky::otr::keys_new DH MPI                  -> otrkeysN
     tacky::otr::keys_encrypt|keys_decrypt K CTR8 DATA -> bytes
     tacky::otr::keys_mac K DATA                  -> HMAC-SHA1 (20)
     tacky::otr::keys_verify K DATA MAC           -> 1 or 0
     tacky::otr::keys_reveal K                    -> the receiving MAC key
     tacky::otr::smp_new                          -> otrsmpN
     tacky::otr::smp_step1|smp_step2b S OURFP THEIRFP SSID SECRET -> payload
     tacky::otr::smp_step2a S PAYLOAD
     tacky::otr::smp_step3 S PAYLOAD              -> payload
     tacky::otr::smp_step4 S PAYLOAD              -> {payload match}
     tacky::otr::smp_step5 S PAYLOAD              -> match
     tacky::otr::dsa_free|dh_free|keys_free|smp_free H

A handle (`otrdsaN`, `otrdhN`, `otrkeysN`, `otrsmpN`) is this interpreter's,
wiped when freed or when the interpreter goes; an unknown one is
`BAD_HANDLE`. A key, proof or step the object refuses is a `CRYPTO` error, a
wrong length an `ARG` one.

Errors raise with `-errorcode {TACKY tacky::otr <code> <NAME>}`, NAME one of
`ARG` (1), `CRYPTO` (2) and `INTERNAL` (4: a panic tacky-otr caught or a NULL
it was handed, a bug on this side and never the peer's forgery), the codes
`tacky::crypto` raised them with.

## Build and test

```sh
docker/run.sh docker/in-image.sh otr       # _build/ext/otr/tackyotr.so + pkgIndex.tcl
docker/run.sh docker/in-image.sh test-otr  # tests/test_otr.tcl, then the fault suite
```

`deps.mk` builds tacky-otr's static library first (cargo in release) and
links it into the extension, exporting `Tackyotr_Init` and the C ABI only.
The fault suite, `tests/test_otr_faults.tcl`, runs under
`tests/c/fault_shim.c` (LD_PRELOAD), which answers the calls
`::env(TACKY_FAULT)` names with the code given: a panic caught below is
`INTERNAL`, no randomness says so. An embedder linking the extension
statically registers `Tackyotr_Init`.
