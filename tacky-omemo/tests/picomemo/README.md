# picomemo, vendored as the interop oracle

mierenhoop's picomemo (https://github.com/mierenhoop/picomemo, ISC, see
LICENSE), at commit 616b7014ea293a1fd5f785b2535db5bdaa0acfdf of 2026-08-03:
`omemo.c`/`omemo.h` (X3DH, the Double Ratchet and the protobuf framing of
OMEMO 0.3) and `hacl.c` (its HACL* Curve25519 and Ed25519 arithmetic, with
`driver.h` naming what a symmetric-crypto driver must supply). The crate's
`oracle` feature compiles them into the test build, with the symmetric
driver supplied from tacky-crypto by the tests themselves, so that
tacky-omemo is checked against an independent implementation of the
ratchet and of the curve: what picomemo wraps, tacky-omemo must unwrap,
and the other way round. Nothing of this is part of the library.

`omemo2.c` (ours) compiles `omemo.c` a second time with `OMEMO2` defined,
its exported names prefixed `omemo2`, so that picomemo's OMEMO 2 ratchet
links into the same test binary as its OMEMO 0.3 one and holds the crate's
`V2` profile to account the same way.
