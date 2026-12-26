# tackyopenpgp

The Tcl 9 binding of `tacky-openpgp` (`include/tacky_openpgp.h`): OpenPGP as
the package `tacky::openpgp`, one ensemble of the same name, byte arrays in
and out, no state. The protocol over it (XEP-0373, XEP-0374) is
`tacky/xmpp/encryption/openpgp/openpgp.tcl`. In the 1.3.0 betas this was the ensemble
`tacky::crypto::openpgp`; the subcommands are the same, without `available`:
a build without OpenPGP has no such package.

    package require tacky::openpgp 0.1

    set k [tacky::openpgp keygen "" ann@example.org]   ;# {secret public fpr}
    set m [tacky::openpgp encrypt $plain -to [list $bobPub $annPub] -sign $annSec]
    set d [tacky::openpgp decrypt $m -key $bobSec -verify [list $annPub]]  ;# {plain signed_by valid skipped}
    set s [tacky::openpgp symmetric_encrypt $data $secret -sign $annSec]
    set b [tacky::openpgp secret_encrypt $annSec $backupCode]
    set p [tacky::openpgp minimal $peerKey]            ;# what to store of it

The header comment of `openpgp.c` lists every subcommand. `signed_by` is only
ever a key whose signature verified, never the issuer a signature claims.
Errors raise with `-errorcode {TACKY OPENPGP <NAME>}`: `ARG`, `KEY`,
`MESSAGE`, `DECRYPT`, `PASSPHRASE` or `INTERNAL`. The suite is
`tests/test_openpgp.tcl` (`make test-openpgp`).
