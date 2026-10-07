# ::tacky::bob::* (tacky/xmpp/bob.tcl): the XEP-0231 primitives an entity's
# bob module (tacky/xmpp/modules/bob.tcl) is built over -- cid, valid, check,
# data, the served store and answer -- against the package alone, no client.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp
package require sha1

::tcltest::testConstraint hasTackycrypto [expr {![catch {package require tacky::crypto}]}]

# -- cid / valid -------------------------------------------------------------

test bob-cid-is-sha1-the-xep-names {cid is sha1+HEX@bob.xmpp.org, the hex tcllib's own sha1 gives} -body {
    set bytes "hello bob"
    set a [::tacky::bob::cid $bytes]
    set b "sha1+[::sha1::sha1 $bytes]@bob.xmpp.org"
    expr {$a eq $b}
} -result 1

test bob-cid-needs-no-native-extension {a plain cid works whether or not tacky::crypto is loaded (it never requires it)} -body {
    expr {![catch {::tacky::bob::cid "whatever bytes"}]}
} -result 1

test bob-valid-shapes {valid cids in sha1 or a XEP-0300 function; everything else is not} -body {
    set sha1 [::tacky::bob::cid "x"]
    set sha256 "sha-256+[binary encode hex [::tacky::crypto::digest sha-256 x]]@bob.xmpp.org"
    list [::tacky::bob::valid $sha1] [::tacky::bob::valid $sha256] \
        [::tacky::bob::valid "md5+00@bob.xmpp.org"] \
        [::tacky::bob::valid "not-a-cid"] \
        [::tacky::bob::valid "sha1+NOTHEX@bob.xmpp.org"] \
        [::tacky::bob::valid "sha1+00@bob.example.com"]
} -constraints hasTackycrypto -result {1 1 0 0 0 0}

test bob-valid-sha1-shapes-with-no-crypto {sha1's own shapes need no extension} -body {
    set sha1 [::tacky::bob::cid "x"]
    list [::tacky::bob::valid $sha1] [::tacky::bob::valid "md5+00@bob.xmpp.org"] \
        [::tacky::bob::valid "not-a-cid"]
} -result {1 0 0}

# -- check ---------------------------------------------------------------

test bob-check-takes-bytes-hashing-to-their-cid {check returns the bytes when they hash to the cid, strictly base64 and within max} -body {
    set bytes "the actual picture"
    set b64 [binary encode base64 $bytes]
    set cid [::tacky::bob::cid $bytes]
    ::tacky::bob::check $cid $b64 1000000
} -result "the actual picture"

test bob-check-refuses-a-cid-not-matching-the-bytes {other bytes under a cid that is not theirs is an error} -body {
    set cid [::tacky::bob::cid "the actual picture"]
    expr {[catch {::tacky::bob::check $cid [binary encode base64 "forged"] 1000000}] ? 1 : 0}
} -result 1

test bob-check-refuses-over-max {bytes over max are refused before and after decoding} -body {
    set bytes [string repeat x 100]
    set cid [::tacky::bob::cid $bytes]
    list [catch {::tacky::bob::check $cid [binary encode base64 $bytes] 10}] \
         [catch {::tacky::bob::check $cid [binary encode base64 $bytes] 1000}]
} -result {1 0}

test bob-check-refuses-non-base64 {b64 that is not strictly base64 is an error, whitespace aside} -body {
    set cid [::tacky::bob::cid "x"]
    list [catch {::tacky::bob::check $cid "not base64 at all ***" 1000}] \
         [catch {::tacky::bob::check $cid " [binary encode base64 x]\n " 1000}]
} -result {1 0}

test bob-check-refuses-a-malformed-cid {a cid with no XEP-0231 shape, or in a function we cannot check, is an error} -body {
    list [catch {::tacky::bob::check "not-a-cid" [binary encode base64 x] 1000}] \
         [catch {::tacky::bob::check "md5+00@bob.xmpp.org" [binary encode base64 x] 1000}]
} -result {1 1}

test bob-check-sha-256-cid {a XEP-0300 cid (sha-256) checks the same way} -constraints hasTackycrypto -body {
    set bytes "another picture"
    set cid "sha-256+[binary encode hex [::tacky::crypto::digest sha-256 $bytes]]@bob.xmpp.org"
    ::tacky::bob::check $cid [binary encode base64 $bytes] 1000000
} -result "another picture"

# -- data ------------------------------------------------------------------

test bob-data-node {data builds the <data xmlns='urn:xmpp:bob'/> XEP-0231 names} -body {
    set bytes "picture bytes"
    set node [::tacky::bob::data sha1+abc@bob.xmpp.org image/png $bytes 30]
    list [dict get $node tag] [xsearch $node -get ns] [xsearch $node -get @cid] \
        [xsearch $node -get @type] [xsearch $node -get @max-age] \
        [expr {[xsearch $node -get body] eq [binary encode base64 $bytes]}]
} -result {data urn:xmpp:bob sha1+abc@bob.xmpp.org image/png 30 1}

test bob-data-node-no-max-age {omitted max-age carries no attribute at all} -body {
    set node [::tacky::bob::data sha1+abc@bob.xmpp.org image/png "x"]
    xsearch $node -get @max-age
} -result {}

# -- store -------------------------------------------------------------------

test bob-store-put-get-drop {put answers the cid, get answers {type bytes max-age}, drop forgets it} -body {
    set s [::tacky::bob::store new]
    set cid [::tacky::bob::store put $s image/png "bytes1"]
    set got [::tacky::bob::store get $s $cid]
    ::tacky::bob::store drop $s $cid
    set gone [::tacky::bob::store get $s $cid]
    ::tacky::bob::store destroy $s
    list [expr {$cid eq [::tacky::bob::cid "bytes1"]}] \
        [dict get $got type] [dict get $got bytes] [dict get $got max-age] $gone
} -result {1 image/png bytes1 86400 {}}

test bob-store-put-is-keyed-by-the-bytes-hash {putting the same bytes twice answers the same cid and is still served once} -body {
    set s [::tacky::bob::store new]
    set c1 [::tacky::bob::store put $s image/png "same"]
    set c2 [::tacky::bob::store put $s image/webp "same"]
    set got [::tacky::bob::store get $s $c1]
    ::tacky::bob::store destroy $s
    list [expr {$c1 eq $c2}] [dict get $got type]
} -result {1 image/webp}

test bob-store-max-entries-evicts-oldest-first {past -max-entries the oldest go, newest first out order, the one just put always stays} -body {
    set s [::tacky::bob::store new -max-entries 2]
    set c1 [::tacky::bob::store put $s image/png "one"]
    set c2 [::tacky::bob::store put $s image/png "two"]
    set c3 [::tacky::bob::store put $s image/png "three"]
    set have [list [::tacky::bob::store get $s $c1] [::tacky::bob::store get $s $c2] \
        [::tacky::bob::store get $s $c3]]
    ::tacky::bob::store destroy $s
    lmap h $have { expr {$h eq {} ? 0 : 1} }
} -result {0 1 1}

test bob-store-max-bytes-evicts-oldest-first {past -max-bytes the oldest go, even under -max-entries} -body {
    set s [::tacky::bob::store new -max-entries 10 -max-bytes 10]
    set c1 [::tacky::bob::store put $s image/png [string repeat a 6]]
    set c2 [::tacky::bob::store put $s image/png [string repeat b 6]]
    set have [list [::tacky::bob::store get $s $c1] [::tacky::bob::store get $s $c2]]
    ::tacky::bob::store destroy $s
    lmap h $have { expr {$h eq {} ? 0 : 1} }
} -result {0 1}

test bob-store-the-one-just-put-always-stays {a single blob bigger than the cap is still served: eviction never drops the last one} -body {
    set s [::tacky::bob::store new -max-entries 1 -max-bytes 1]
    set cid [::tacky::bob::store put $s image/png [string repeat a 100]]
    set got [::tacky::bob::store get $s $cid]
    ::tacky::bob::store destroy $s
    expr {$got ne {}}
} -result 1

test bob-store-max-age-expires {a blob put with -max-age S is gone after it, served meanwhile} -body {
    set s [::tacky::bob::store new]
    set cid [::tacky::bob::store put $s image/png "soon gone" -max-age 1]
    set before [expr {[::tacky::bob::store get $s $cid] ne {}}]
    after 1100
    set afterward [::tacky::bob::store get $s $cid]
    ::tacky::bob::store destroy $s
    list $before $afterward
} -result {1 {}}

test bob-store-max-age-0-never-expires-on-its-own {max-age 0 (a receiver must not cache it) is served until dropped, not expired by time} -body {
    set s [::tacky::bob::store new]
    set cid [::tacky::bob::store put $s image/png "x" -max-age 0]
    after 1100
    set got [::tacky::bob::store get $s $cid]
    ::tacky::bob::store destroy $s
    expr {$got ne {}}
} -result 1

test bob-store-bad-options {-max-entries/-max-bytes must be positive counts; -max-age too} -body {
    list [catch {::tacky::bob::store new -max-entries 0}] \
         [catch {::tacky::bob::store new -max-bytes -1}] \
         [catch {::tacky::bob::store new -nonsense 1}]
} -result {1 1 1}

test bob-store-put-bad-age {a put with a negative or non-numeric -max-age is an error} -body {
    set s [::tacky::bob::store new]
    set c [catch {::tacky::bob::store put $s image/png "x" -max-age -1}]
    ::tacky::bob::store destroy $s
    set c
} -result 1

test bob-store-put-needs-a-type {a blob put with no MIME type is an error} -body {
    set s [::tacky::bob::store new]
    set c [catch {::tacky::bob::store put $s "" "x"}]
    ::tacky::bob::store destroy $s
    set c
} -result 1

test bob-store-unknown-store {every verb errors over an id no store (or a destroyed one) answers to} -body {
    set s [::tacky::bob::store new]
    ::tacky::bob::store destroy $s
    list [catch {::tacky::bob::store put $s image/png "x"}] \
         [catch {::tacky::bob::store get $s "sha1+00@bob.xmpp.org"}]
} -result {1 1}

# -- answer ------------------------------------------------------------------

test bob-answer-serves-a-cid-we-put {answer builds the <data/> for an iq get naming a cid we serve} -body {
    set s [::tacky::bob::store new]
    set cid [::tacky::bob::store put $s image/webp "the bytes" -max-age 60]
    set iq [j iq -type get -id q1 -from someone@example.com -to us.example.com {
        j data -ns urn:xmpp:bob -cid $cid
    }]
    set node [::tacky::bob::answer $s $iq]
    ::tacky::bob::store destroy $s
    list [xsearch $node -get @cid] [xsearch $node -get @type] [xsearch $node -get @max-age] \
        [expr {[xsearch $node -get body] eq [binary encode base64 "the bytes"]}]
} -result [list [::tacky::bob::cid "the bytes"] image/webp 60 1]

test bob-answer-is-empty-for-an-unserved-cid {an iq get naming a cid we do not serve answers nothing, for the caller to turn into item-not-found} -body {
    set s [::tacky::bob::store new]
    set iq [j iq -type get -id q1 -from someone@example.com -to us.example.com {
        j data -ns urn:xmpp:bob -cid "sha1+00@bob.xmpp.org"
    }]
    set node [::tacky::bob::answer $s $iq]
    ::tacky::bob::store destroy $s
    set node
} -result {}

test bob-answer-is-empty-for-a-non-get {answer only ever answers a get} -body {
    set s [::tacky::bob::store new]
    set cid [::tacky::bob::store put $s image/webp "the bytes"]
    set iq [j iq -type set -id q1 -from someone@example.com -to us.example.com {
        j data -ns urn:xmpp:bob -cid $cid
    }]
    set node [::tacky::bob::answer $s $iq]
    ::tacky::bob::store destroy $s
    set node
} -result {}

test bob-answer-is-empty-with-no-cid-named {an iq get with no <data cid=.../> at all answers nothing} -body {
    set s [::tacky::bob::store new]
    set iq [j iq -type get -id q1 -from someone@example.com -to us.example.com {}]
    set node [::tacky::bob::answer $s $iq]
    ::tacky::bob::store destroy $s
    set node
} -result {}
