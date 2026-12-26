# sha1.tcl - the SHA-1 the protocols still ask for.
#
#   tacky::xmpp::sha1 BYTES     -> the raw digest, 20 bytes
#   tacky::xmpp::sha1hex BYTES  -> the same in lower-case hex
#
# A name, not a seal: a XEP-0084 or XEP-0153 avatar's id, a XEP-0115 hash, a
# cid, the name a downloaded file is kept under. By tacky::crypto where the
# build has it, else by tcllib's sha1, written in Tcl, which takes some
# hundred microseconds for a url and tenths of a second for a picture: both
# give the same digest. BYTES are bytes: the caller encodes a text.

package require sha1

namespace eval ::tacky::xmpp {
    # 1 when tacky::crypto computes it, "" until it was looked for.
    variable Sha1Native ""
}

proc ::tacky::xmpp::sha1 {bytes} {
    variable Sha1Native
    if {$Sha1Native eq ""} {
        set Sha1Native [expr {![catch {
            package require tacky::crypto
            ::tacky::crypto::digest sha-1 ""
        }]}]
    }
    if {$Sha1Native} { return [::tacky::crypto::digest sha-1 $bytes] }
    return [::sha1::sha1 -bin -- $bytes]
}

# A string, not the byte array `binary encode hex` makes: sqlite binds a pure
# byte array as a BLOB, which no TEXT key of the store equals.
proc ::tacky::xmpp::sha1hex {bytes} {
    return [string tolower [binary encode hex [sha1 $bytes]]]
}
