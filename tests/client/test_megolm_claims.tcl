# megolm/0's claim services (docs/protocol/megolm-0.md §4.1) from the
# device's side, on megolm_fixture.tcl: which entity is the account's claim
# service, the pool kept for it, its <claimed/> word, and the claimer that
# asks the one a peer's server lists. The server's own claim is
# test_megolm.tcl's.
# protocols: olm
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::megolmfixture
package require tacky::chaospeer

namespace eval ::mgc {
    variable GW matrix.capulet.lit
    variable RGW matrix.montague.lit
}
set ::mgc::pause $::tacky::xmpp::client::matrix::POOL_PAUSE_MS
# The pool filled with no pause; juliet's server and romeo's each list one
# claim service.
set ::mgc::plain [::mgx::makeEnv {set ::tacky::xmpp::client::matrix::POOL_PAUSE_MS 0}]
set ::mgc::listed [::mgx::makeEnv {
    set ::tacky::xmpp::client::matrix::POOL_PAUSE_MS 0
    ::mgx::list_service capulet.lit $::mgc::GW
    ::mgx::list_service montague.lit $::mgc::RGW
}]

# The iqs of SVC's log whose payload is TAG, as {client stanza}.
proc ::mgc::asked {svc tag} {
    lmap e $::mgx::ListedLog {
        lassign $e who cl s
        if {$who ne $svc || [dict get [lindex [dict get $s children] 0] tag] ne $tag} continue
        list $cl $s
    }
}
proc ::mgc::chosen {cl} { dict getdef [$cl matrix Get pool] service "" }
# The key ids' short forms of pool items.
proc ::mgc::shorts {ids} { lmap id $ids { string range $id [string first . $id]+1 end } }
# The key of the fallback key in the item of BARE's device DEV.
proc ::mgc::fallbackOf {bare dev} {
    set fb [::mgx::M jparse [xsearch [dict get $::mgx::Pep $bare $::mgx::NS $dev] device fallback -get body]]
    ::mgx::M jval $fb [lindex [::mgx::M jkeys $fb] 0] key
}

# ---- the rules ------------------------------------------------------------------

test claims-order-is-of-the-lower-case-bytes \
    {the lowest JID by its lower-case UTF-8 bytes, whatever order they come in, each once} -body {
        list [::tacky::xmpp::megolm::claim_order {matrix.b.lit Alpha.b.lit gw.b.lit ALPHA.b.lit}] \
            [::tacky::xmpp::megolm::claim_order {}] \
            [::tacky::xmpp::megolm::claim_order [list \u00e9.lit z.lit Z2.lit]]
    } -result [list {ALPHA.b.lit gw.b.lit matrix.b.lit} {} [list z.lit Z2.lit \u00e9.lit]]

test claims-the-key-a-pre-key-message-used \
    {read off the message: the one-time key it was made with; "" for what is no pre-key message} -body {
        set a [::tacky::olm account new]
        set b [::tacky::olm account new]
        ::tacky::olm account generate_one_time_keys $b 1
        set otk [lindex [::tacky::olm account one_time_keys $b] 1]
        set s [::tacky::olm session outbound $a [dict get [::tacky::olm account identity $b] curve25519] $otk]
        set body [dict get [::tacky::olm session encrypt $s hello] body]
        list [expr {[::mgx::M prekey_one_time_key $body] eq $otk}] [::mgx::M prekey_one_time_key ""] \
            [::mgx::M prekey_one_time_key "%%%"] [::mgx::M prekey_one_time_key [string range $body 0 19]] \
            [::mgx::M prekey_one_time_key [binary encode base64 \x03\x0a\xff\xff\xff\xff\xff\xff\xff]]
    } -result {1 {} {} {} {}}

# ---- which service ----------------------------------------------------------------

test claims-a-listed-service-gets-a-pool \
    {the server has no claim and lists an entity that does: it is the claim service, asked at the connect which keys it handed out, and the pool is filled to fifty, no id twice} \
    {*}$::mgc::listed -body {
        ::mgx::up c
        set ask [::mgc::asked $::mgc::GW claimed]
        set pub [::mgx::published c]
        list [::mgc::chosen c] [llength $ask] \
            [expr {[xsearch [lindex $ask 0 1] claimed -get @device] eq [::mgx::dev c]}] \
            [xsearch [lindex $ask 0 1] -get @type] \
            [llength [::mgx::pool $::mgx::JULIET]] [llength $pub] [llength [lsort -unique $pub]]
    } -result {matrix.capulet.lit 1 1 get 50 50 50}

test claims-the-servers-own-claim-wins \
    {the server advertises the feature and lists a service that does too: the server is the claim service, the listed one is not asked} \
    {*}$::mgc::listed -body {
        set ::mgx::ClaimService 1
        ::mgx::up c
        list [::mgc::chosen c] [llength [::mgc::asked $::mgc::GW claimed]] [llength [::mgx::pool $::mgx::JULIET]]
    } -result {server 0 50}

test claims-the-servers-own-claim-wins-on-its-domain \
    {the feature in the domain's disco#info alone: the server's claim still, not the listed service's} \
    {*}$::mgc::listed -body {
        set ::mgx::DomainClaim capulet.lit
        ::mgx::up c
        list [::mgc::chosen c] [llength [::mgc::asked $::mgc::GW claimed]]
    } -result {server 0}

test claims-the-lowest-jid-of-several \
    {two listed services: the lowest JID by lower-case bytes, whatever order the server lists them in} \
    {*}$::mgc::plain -body {
        ::mgx::list_service capulet.lit zeta.capulet.lit
        ::mgx::list_service capulet.lit alpha.capulet.lit
        ::mgx::list_service capulet.lit aaa.capulet.lit urn:something:else
        ::mgx::up c
        set one [::mgc::chosen c]
        dict set ::mgx::Listed capulet.lit [lreverse [dict get $::mgx::Listed capulet.lit]]
        ::mgx::reconnect c
        list $one [::mgc::chosen c] [llength [::mgc::asked zeta.capulet.lit claimed]]
    } -result {alpha.capulet.lit alpha.capulet.lit 0}

test claims-an-entity-the-server-does-not-list-is-none \
    {an entity with the feature that our server does not list, though a peer's does: no pool, never asked} \
    {*}$::mgc::plain -body {
        ::mgx::list_service montague.lit $::mgc::RGW
        ::mgx::up c
        list [::mgc::chosen c] [llength [::mgx::pool $::mgx::JULIET]] [llength [::mgc::asked $::mgc::RGW claimed]]
    } -result {{} 0 0}

test claims-a-changed-service-is-asked-at-once \
    {another service with a lower JID is listed at the next connect: the device takes it and asks it at once, which begins its record and replaces the pool; <claimed/> from the one it had is ignored} \
    {*}$::mgc::listed -body {
        ::mgx::up c
        set was [::mgx::pool $::mgx::JULIET]
        ::mgx::list_service capulet.lit gw.capulet.lit
        ::mgx::reconnect c
        set now [::mgx::pool $::mgx::JULIET]
        set out [list [::mgc::chosen c] [llength [::mgc::asked gw.capulet.lit claimed]] \
            [lsort -unique [lmap id $was { expr {$id in $now} }]] [llength $now]]
        # The one it had: ignored now.
        ::mgx::claimedNotice $::mgc::GW $::mgx::JULIET [lrange $now 0 2]
        ::mgx::pump
        lappend out [llength [::mgx::pool $::mgx::JULIET]] \
            [xsearch [::mgx::listedClaim gw.capulet.lit $::mgx::JULIET [::mgx::dev c]] -get @fallback]
    } -result {gw.capulet.lit 1 0 50 50 0}

test claims-the-question-comes-before-the-first-pool \
    {a service the device has not used is asked before any key is published to it, so its record begins empty: no key of the first pool is replaced and the first claim gets one} \
    {*}$::mgc::listed -body {
        ::mgx::up c
        set order {}
        foreach w $::mgx::Wire {
            lassign $w who s
            if {[xsearch $s claimed -ns $::mgx::NS -get node] ne ""} { lappend order question }
            if {[xsearch $s pubsub publish -get @node] eq "$::mgx::NS#otk"} { lappend order key }
        }
        list [lindex $order 0] [llength [lsearch -all -exact $order question]] [llength $order] \
            [dict get $::mgx::Record [list $::mgc::GW $::mgx::JULIET]] [llength [::mgx::retracted c]] \
            [xsearch [::mgx::listedClaim $::mgc::GW $::mgx::JULIET [::mgx::dev c]] -get @fallback]
    } -result {question 1 51 {} 0 0}

test claims-no-first-pool-until-the-question-is-answered \
    {a new service that refuses the question gets no pool: it is asked again ten minutes later, and the pool follows its answer; one that answered before keeps its pool topped up though it refuses now} \
    {*}$::mgc::listed -body {
        tacky::clock freeze
        rename ::mgx::listedIq ::mgx::realIq
        proc ::mgx::listedIq {cl s q svc ns} {
            if {$::mgc::refusing && [dict get $q tag] eq "claimed"} { ::mgx::refuse $cl $s service-unavailable; return }
            ::mgx::realIq $cl $s $q $svc $ns
        }
        set ::mgc::refusing 1
        ::mgx::up c
        set out [llength [::mgx::pool $::mgx::JULIET]]
        set ::mgc::refusing 0
        tacky::clock advance 600001
        ::mgx::pump
        lappend out [llength [::mgx::pool $::mgx::JULIET]]
        dict set ::mgx::Pep $::mgx::JULIET $::mgx::NS#otk [dict create]
        set ::mgc::refusing 1
        ::mgx::reconnect c
        lappend out [llength [::mgx::pool $::mgx::JULIET]]
    } -cleanup "rename ::mgx::listedIq {}; rename ::mgx::realIq ::mgx::listedIq
        tacky::clock thaw -drop\n[dict get $::mgc::listed -cleanup]" -result {0 50 50}

test claims-the-server-gaining-the-claim-takes-over \
    {the server gains the feature: at the next connect it is the claim service, and the listed one's <claimed/> is ignored} \
    {*}$::mgc::listed -body {
        ::mgx::up c
        set ::mgx::ClaimService 1
        ::mgx::reconnect c
        ::mgx::claimedNotice $::mgc::GW $::mgx::JULIET [lrange [::mgx::pool $::mgx::JULIET] 0 2]
        ::mgx::pump
        list [::mgc::chosen c] [llength [::mgx::pool $::mgx::JULIET]]
    } -result {server 50}

# ---- a new session of a lost link ------------------------------------------------------

test claims-a-round-due-before-the-link-was-lost-does-not-run-after \
    {the pool is being filled for one service when the link drops; the new session chooses another, which refuses the question: the next round, due from before, publishes nothing} \
    {*}$::mgc::listed -body {
        tacky::clock freeze
        set ::tacky::xmpp::client::matrix::POOL_PAUSE_MS 3000
        ::mgx::up c
        set out [llength [::mgx::published c]]
        ::mgx::list_service capulet.lit gw.capulet.lit
        set ::mgx::Refuse gw.capulet.lit
        ::mgx::relink c
        tacky::clock advance 3001
        ::mgx::pump
        list $out [::mgc::chosen c] [llength [::mgx::published c]]
    } -cleanup "tacky::clock thaw -drop\n[dict get $::mgc::listed -cleanup]" -result {5 gw.capulet.lit 5}

test claims-a-refused-question-has-one-retry-whatever-the-reconnects \
    {the service refuses the question and the link drops three times: each session asks once, and ten minutes later one more question goes, not one a session} \
    {*}$::mgc::listed -body {
        tacky::clock freeze
        set ::mgx::Refuse $::mgc::GW
        ::mgx::up c
        for {set i 0} {$i < 3} {incr i} { ::mgx::relink c }
        set out [llength [::mgc::asked $::mgc::GW claimed]]
        tacky::clock advance 600001
        ::mgx::pump
        lappend out [llength [::mgc::asked $::mgc::GW claimed]] [llength [::mgx::published c]]
    } -cleanup "tacky::clock thaw -drop\n[dict get $::mgc::listed -cleanup]" -result {4 5 0}

# ---- a pool a listed service had, and another service now ----------------------------------

# Three keys handed out by juliet's listed service, the notices lost.
proc ::mgc::handOut {} {
    dict set ::mgx::Record [list $::mgc::GW $::mgx::JULIET] {}
    set ::mgx::Notices 0
    for {set i 0} {$i < 3} {incr i} { ::mgx::listedClaim $::mgc::GW $::mgx::JULIET [::mgx::dev c] }
}
proc ::mgc::common {a b} { llength [lmap x $a { if {$x ni $b} continue; set x }] }

test claims-the-server-gets-no-pool-a-listed-service-had \
    {a listed service handed keys out and its notices were lost, then the server gains the claim: every item it could have handed out is retracted, and nothing is published until the retractions are answered} \
    {*}$::mgc::listed -body {
        ::mgx::up c
        ::mgc::handOut
        set was [::mgx::pool $::mgx::JULIET]
        set ::mgx::ClaimService 1
        set ::mgx::Retracts hold
        ::mgx::reconnect c
        set out [list [::mgc::chosen c] [llength $::mgx::HeldRetracts] [llength [::mgx::published c]]]
        ::mgx::releaseRetracts
        set now [::mgx::pool $::mgx::JULIET]
        lappend out [::mgc::common $was $now] [llength $now] [llength [::mgx::published c]]
        # Replaced once: the next session keeps what is there.
        ::mgx::reconnect c
        lappend out [expr {[::mgx::pool $::mgx::JULIET] eq $now}]
    } -result {server 50 50 0 50 100 1}

test claims-nor-one-it-had-before-there-was-none \
    {a listed service, then a session with none, then the server's claim: the pool the listed one had is replaced all the same} \
    {*}$::mgc::listed -body {
        ::mgx::up c
        ::mgc::handOut
        set was [::mgx::pool $::mgx::JULIET]
        dict set ::mgx::Listed capulet.lit {}
        ::mgx::reconnect c
        set out [list [::mgc::chosen c] [llength [::mgx::retracted c]]]
        set ::mgx::ClaimService 1
        ::mgx::reconnect c
        set now [::mgx::pool $::mgx::JULIET]
        lappend out [::mgc::chosen c] [::mgc::common $was $now] [llength $now]
    } -result {{} 0 server 0 50}

test claims-a-device-that-never-had-a-listed-service-keeps-its-pool \
    {the server has the claim and the pool is there, at the first start with nothing kept of it (no pool row): nothing is retracted, nothing published; nor after a session with no claim service at all} \
    {*}$::mgc::plain -body {
        set ::mgx::ClaimService 1
        ::mgx::up c
        c matrix Del pool
        ::mgx::reconnect c
        set out [list [llength [::mgx::retracted c]] [llength [::mgx::published c]]]
        set ::mgx::ClaimService 0
        ::mgx::reconnect c
        set ::mgx::ClaimService 1
        ::mgx::reconnect c
        lappend out [::mgc::chosen c] [llength [::mgx::retracted c]] [llength [::mgx::published c]]
    } -result {0 50 server 0 50}

test claims-a-retraction-refused-holds-the-new-pool \
    {the server refuses the retractions: no key is published for it, not in that session nor the next, and the pool is replaced when a try ten minutes later is taken} \
    {*}$::mgc::listed -body {
        tacky::clock freeze
        ::mgx::up c
        set was [::mgx::pool $::mgx::JULIET]
        set ::mgx::ClaimService 1
        set ::mgx::Retracts refuse
        ::mgx::reconnect c
        ::mgx::relink c
        set out [list [llength [::mgx::published c]] [llength [::mgx::pool $::mgx::JULIET]]]
        set ::mgx::Retracts ok
        tacky::clock advance 600001
        ::mgx::pump
        set now [::mgx::pool $::mgx::JULIET]
        lappend out [::mgc::common $was $now] [llength $now]
    } -cleanup "tacky::clock thaw -drop\n[dict get $::mgc::listed -cleanup]" -result {50 50 0 50}

test claims-another-listed-service-gets-no-pool-the-last-one-had \
    {the new listed service has a record of the account already, so its answer names no key: the pool the last one had is replaced still} \
    {*}$::mgc::listed -body {
        ::mgx::up c
        ::mgc::handOut
        set was [::mgx::pool $::mgx::JULIET]
        ::mgx::list_service capulet.lit gw.capulet.lit
        dict set ::mgx::Record [list gw.capulet.lit $::mgx::JULIET] {}
        ::mgx::reconnect c
        set now [::mgx::pool $::mgx::JULIET]
        list [::mgc::chosen c] [::mgc::common $was $now] [llength $now]
    } -result {gw.capulet.lit 0 50}

# ---- no service any more -----------------------------------------------------------------

# The time a session waits before it takes its pool away, and the pauses of
# ROUNDS rounds.
proc ::mgc::leave {{rounds 12}} {
    tacky::clock advance 20001
    ::mgx::pump
    for {set i 0} {$i < $rounds} {incr i} { tacky::clock advance 3001; ::mgx::pump }
}

foreach was {server listed} {
    test claims-the-pool-nobody-takes-from-goes-$was \
        {the account had a claim service and has none now: the device takes its pool off the node, its old device id's too, five at a time with a pause, a sibling's items stay, nothing is published; once: the next session does not look; a session begun with a key given out before still opens} \
        {*}[dict replace $::mgc::listed -cleanup "tacky::clock thaw -drop\n[dict get $::mgc::listed -cleanup]"] -body [string map [list %W $was] {
            tacky::clock freeze
            set ::mgx::ClaimService [expr {"%W" eq "server"}]
            ::mgx::up c
            set out [list [expr {[::mgc::chosen c] eq "server"}] [llength [::mgx::pool $::mgx::JULIET]]]
            foreach old {AAAAAAAAAAAAAAAA BBBBBBBBBBBBBBBB} {
                dict set ::mgx::Pep $::mgx::JULIET $::mgx::NS#otk $old.AAAAAAAAAAA [j item -id $old.AAAAAAAAAAA]
            }
            c matrix SetA retired AAAAAAAAAAAAAAAA
            # A key given out while there was a service.
            set given [lindex [::mgx::pool $::mgx::JULIET [::mgx::dev c]] 0]
            set pub [::mgx::M jval [::mgx::M jparse [xsearch [dict get $::mgx::Pep $::mgx::JULIET $::mgx::NS#otk $given] key -get body]] key]
            set ::mgx::ClaimService 0
            dict set ::mgx::Listed capulet.lit {}
            set ::tacky::xmpp::client::matrix::POOL_PAUSE_MS 3000
            set ::mgx::Wire {}
            ::mgx::reconnect c
            lappend out [llength [::mgx::retracted c]]
            tacky::clock advance 20001
            ::mgx::pump
            lappend out [llength [::mgx::retracted c]]
            ::mgc::leave
            lappend out [::mgx::pool $::mgx::JULIET] [llength [::mgx::published c]]
            set b [::tacky::olm account new]
            set s [::tacky::olm session outbound $b [dict get [c matrix own_keys] curve25519] $pub]
            set m [::tacky::olm session encrypt $s hello]
            set acc [::tacky::olm account from_bytes [[c store] module_get [c account_id] matrix olm_account]]
            lappend out [dict get [::tacky::olm session inbound $acc [dict get [::tacky::olm account identity $b] curve25519] [dict get $m body]] plaintext]
            set ::mgx::Wire {}
            ::mgx::reconnect c
            ::mgc::leave
            lappend out [llength [lmap q [::mgx::wrote c pubsub] { if {[xsearch $q pubsub items -get @node] ne "$::mgx::NS#otk"} continue; set q }]]
        }] -result [list [expr {$was eq "server"}] 50 0 5 BBBBBBBBBBBBBBBB.AAAAAAAAAAA 0 hello 0]
}

test claims-a-silent-service-is-not-gone \
    {the listed service, or the server, does not answer or answers with an error at a connect: nothing of the pool is touched} \
    {*}[dict replace $::mgc::listed -cleanup "tacky::clock thaw -drop\n[dict get $::mgc::listed -cleanup]"] -body {
        tacky::clock freeze
        ::mgx::up c
        set out [llength [::mgx::pool $::mgx::JULIET]]
        # Listed, and mute; listed, and unknown to the server that routes to it.
        set ::mgx::Mute $::mgc::GW
        ::mgx::reconnect c
        tacky::clock advance 120000
        ::mgx::pump
        ::mgc::leave
        lappend out [llength [::mgx::retracted c]] [::mgc::chosen c]
        set ::mgx::Mute {}
        set was $::mgx::Services
        set ::mgx::Services [dict create]
        rename ::mgx::iq ::mgx::realIq
        proc ::mgx::iq {cl s} {
            if {[xsearch $s -get @to] eq $::mgc::GW} { refuse $cl $s remote-server-not-found; return }
            realIq $cl $s
        }
        ::mgx::reconnect c
        ::mgc::leave
        rename ::mgx::iq {}
        rename ::mgx::realIq ::mgx::iq
        lappend out [llength [::mgx::retracted c]]
        # Its answer without the feature is an answer.
        set ::mgx::Services [dict create $::mgc::GW urn:something:else]
        ::mgx::reconnect c
        ::mgc::leave
        lappend out [llength [::mgx::pool $::mgx::JULIET]]
    } -result {50 0 {} 0 0}

test claims-the-pool-back-again-with-its-service \
    {the pool gone, a service comes back: fifty keys anew, no id of the first pool among them; and gone again with it} \
    {*}[dict replace $::mgc::listed -cleanup "tacky::clock thaw -drop\n[dict get $::mgc::listed -cleanup]"] -body {
        tacky::clock freeze
        ::mgx::up c
        set was [::mgx::pool $::mgx::JULIET]
        set listed [dict get $::mgx::Listed capulet.lit]
        dict set ::mgx::Listed capulet.lit {}
        ::mgx::reconnect c
        ::mgc::leave
        set out [llength [::mgx::pool $::mgx::JULIET]]
        dict set ::mgx::Listed capulet.lit $listed
        ::mgx::reconnect c
        set now [::mgx::pool $::mgx::JULIET]
        lappend out [::mgc::chosen c] [llength $now] [::mgc::common $was $now]
        dict set ::mgx::Listed capulet.lit {}
        ::mgx::reconnect c
        ::mgc::leave
        lappend out [llength [::mgx::pool $::mgx::JULIET]]
    } -result {0 matrix.capulet.lit 50 0 0}

test claims-the-link-lost-while-the-pool-goes \
    {the link drops after two rounds, one of them unanswered: the next session goes on with what the node still has, to the end; a refused retraction leaves the rest to the next session too} \
    {*}[dict replace $::mgc::listed -cleanup "tacky::clock thaw -drop\n[dict get $::mgc::listed -cleanup]"] -body {
        tacky::clock freeze
        ::mgx::up c
        dict set ::mgx::Listed capulet.lit {}
        set ::tacky::xmpp::client::matrix::POOL_PAUSE_MS 3000
        ::mgx::reconnect c
        tacky::clock advance 20001
        ::mgx::pump
        set out [llength [::mgx::pool $::mgx::JULIET]]
        set ::mgx::Retracts hold
        tacky::clock advance 3001
        ::mgx::pump
        ::mgx::relink c
        set ::mgx::HeldRetracts {}
        set ::mgx::Retracts refuse
        ::mgc::leave 3
        lappend out [llength [::mgx::pool $::mgx::JULIET]] [dict getdef [c matrix Get pool] left 0]
        set ::mgx::Retracts ok
        ::mgx::reconnect c
        ::mgc::leave
        lappend out [llength [::mgx::pool $::mgx::JULIET]] [dict getdef [c matrix Get pool] left 0]
    } -result {45 45 0 0 1}

# ---- <claimed/> ------------------------------------------------------------------------

test claims-a-claimed-key-is-retracted \
    {the service's <claimed/>: the item goes, no row is made of the message, and the pool is topped up once it falls under twenty-five, with ids never used before} \
    {*}$::mgc::listed -body {
        ::mgx::up c
        set ids [::mgx::pool $::mgx::JULIET]
        ::mgx::claimedNotice $::mgc::GW $::mgx::JULIET [lrange $ids 0 0]
        ::mgx::pump
        set out [list [expr {[lindex $ids 0] in [::mgx::pool $::mgx::JULIET]}] [llength [::mgx::pool $::mgx::JULIET]] \
            [llength [::mgx::rows c $::mgc::GW]]]
        ::mgx::claimedNotice $::mgc::GW $::mgx::JULIET [lrange $ids 0 25]
        ::mgx::pump
        set pub [::mgx::published c]
        lappend out [llength [::mgx::pool $::mgx::JULIET]] [llength $pub] [llength [lsort -unique $pub]] \
            [llength [::mgx::retracted c]]
    } -result {0 49 0 50 76 76 26}

# The fixture's servers behind a real stream: every iq of the client that
# the in-process peer reads is answered by ::mgx::iq, written to the socket.
proc ::mgc::served {node handled} {
    if {[dict get $node tag] eq "iq"} { ::mgx::iq c $node }
}
proc ::mgc::wireAnswer {cl iq type {payload ""}} {
    ::mgc::peer send iq -type $type -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] -to [::mgx::full $cl] {
        if {$payload ne ""} { j #as-is $payload }
    }
}

test claims-a-headline-goes-through-the-whole-client \
    {over a real socket, session and client, the service's <claimed/> as type='headline' with <no-store/> to the bare JID: nothing before the matrix module keeps it, the item is retracted, and it makes no row} \
    -setup {
        ::mgx::reset
        set ::mgc::dev $::mgx::Dev
        dict set ::mgx::Dev c juliet@localhost/balcony
        set ::mgc::real [info body ::mgx::answer]
        proc ::mgx::answer {cl iq type {payload ""}} { ::mgc::wireAnswer $cl $iq $type $payload }
        set ::tacky::xmpp::client::matrix::POOL_PAUSE_MS 0
        ::mgx::list_service localhost matrix.localhost
        jlog configure -logproc {apply {{msg} {}}}
        fakepeer create ::mgc::peer -username juliet -password secret -domain localhost -on-stanza ::mgc::served
        tacky_driver create ::tacky -media-backend remote
        tacky_client c -host localhost -port [::mgc::peer port] -username juliet -password secret \
            -resource balcony -allow-plain 1
    } -body {
        c connect
        # The client's filling over too, not the server's fifty items alone:
        # its last round counts the pool once more, and a key taken before
        # that is made up for by a new one, as it should be.
        set filling [lindex [c.matrix.pool info vars PoolFilling] 0]
        ::chaos::until {[llength [::mgx::pool juliet@localhost]] == 50 && ![set $filling]} 20000
        set ids [::mgx::pool juliet@localhost]
        set id [lindex $ids 0]
        ::mgc::peer send message -type headline -from matrix.localhost -to juliet@localhost {
            j claimed -ns $::mgx::NS {
                j key -device [::mgx::dev c] -id signed_curve25519:[lindex [::mgc::shorts $ids] 0]
            }
            j no-store -ns urn:xmpp:hints
        }
        ::chaos::until {$id ni [::mgx::pool juliet@localhost]} 5000
        list [::mgc::chosen c] [llength $ids] [expr {[::mgx::pool juliet@localhost] eq [lrange $ids 1 end]}] \
            [llength [::mgx::rows c matrix.localhost]]
    } -cleanup {
        catch {c destroy}
        catch {tacky destroy}
        catch {::mgc::peer destroy}
        jlog configure -logproc ""
        proc ::mgx::answer {cl iq type {payload ""}} $::mgc::real
        set ::mgx::Dev $::mgc::dev
    } -result {matrix.localhost 50 1 0}

test claims-only-this-devices-keys \
    {<claimed/> naming both of juliet's devices: each retracts its own item alone; one with no device, or no key id, is nothing} \
    {*}$::mgc::listed -body {
        ::mgx::up {c e}
        set mine [lindex [::mgx::pool $::mgx::JULIET [::mgx::dev c]] 0]
        set other [lindex [::mgx::pool $::mgx::JULIET [::mgx::dev e]] 0]
        ::mgx::claimedNotice $::mgc::GW $::mgx::JULIET [list $mine $other]
        c conn feed [j message -from $::mgc::GW -to $::mgx::JULIET {
            j claimed -ns $::mgx::NS {
                j key -id signed_curve25519:[lindex [::mgc::shorts [::mgx::pool $::mgx::JULIET [::mgx::dev c]]] 1]
                j key -device [::mgx::dev c]
                j key -device [::mgx::dev c] -id signed_curve25519:
            }
        }]
        ::mgx::pump
        list [expr {[::mgx::retracted c] eq [list $mine]}] [expr {[::mgx::retracted e] eq [list $other]}]
    } -result {1 1}

test claims-a-forged-claimed-is-ignored \
    {<claimed/> from anyone but the service's own JID retracts nothing: a peer, a room, an occupant, a resource of the service, our own account, an unrelated entity with the feature, a groupchat, an error, one addressed elsewhere, a carbon of a real one, the archive's copy} \
    {*}$::mgc::listed -body {
        dict set ::mgx::Services rogue.example.lit $::mgx::NS#claim
        ::mgx::up c
        set ids [lrange [::mgx::pool $::mgx::JULIET] 0 2]
        foreach from [list $::mgx::ROMEO $::mgx::ROMEO/garden $::mgx::ROOM $::mgx::ROOM/romeo $::mgc::GW/x \
                user@$::mgc::GW $::mgx::JULIET rogue.example.lit $::mgc::RGW capulet.lit] {
            c conn feed [::mgx::claimedStanza $from $::mgx::JULIET $ids]
        }
        foreach type {groupchat error} { c conn feed [::mgx::claimedStanza $::mgc::GW $::mgx::JULIET $ids $type] }
        c conn feed [::mgx::claimedStanza $::mgc::GW $::mgx::ROMEO $ids]
        foreach way {received sent} {
            c conn feed [j message -from $::mgx::JULIET -to [::mgx::full c] {
                j $way -ns urn:xmpp:carbons:2 {
                    j forwarded -ns urn:xmpp:forward:0 { j #as-is [::mgx::claimedStanza $::mgc::GW $::mgx::JULIET $ids] }
                }
            }]
        }
        catch {c matrix decryptForwarded [::mgx::claimedStanza $::mgc::GW $::mgx::JULIET $ids]}
        ::mgx::pump
        set out [list [llength [::mgx::retracted c]] [llength [::mgx::pool $::mgx::JULIET]]]
        # And the real one is taken.
        c conn feed [::mgx::claimedStanza $::mgc::GW $::mgx::JULIET $ids]
        ::mgx::pump
        lappend out [llength [::mgx::retracted c]]
    } -result {0 50 3}

test claims-a-lost-notice-is-made-up-at-the-connect \
    {the service's <claimed/> messages were lost: at the next connect it is asked, and the keys it names are retracted, once each} \
    {*}$::mgc::listed -body {
        ::mgx::up c
        # Its record begins, so what follows hands out pool keys.
        dict set ::mgx::Record [list $::mgc::GW $::mgx::JULIET] {}
        set ::mgx::Notices 0
        for {set i 0} {$i < 3} {incr i} { ::mgx::listedClaim $::mgc::GW $::mgx::JULIET [::mgx::dev c] }
        ::mgx::pump
        set gone [dict get $::mgx::Record [list $::mgc::GW $::mgx::JULIET]]
        set before [llength [::mgx::retracted c]]
        ::mgx::reconnect c
        list [llength $gone] $before [expr {[lsort [::mgx::retracted c]] eq [lsort $gone]}] \
            [llength [::mgx::pool $::mgx::JULIET]]
    } -result {3 0 1 47}

test claims-an-item-that-came-back-is-retracted-again \
    {the server lost the retraction of a key handed out and shows its item again: the service names the id in its answer at the next connect, and the device, which retracted it a session ago, retracts it again, in a new session of a lost link too} \
    {*}$::mgc::listed -body {
        ::mgx::up c
        set id [lindex [::mgx::pool $::mgx::JULIET] 0]
        set item [dict get $::mgx::Pep $::mgx::JULIET $::mgx::NS#otk $id]
        dict set ::mgx::Record [list $::mgc::GW $::mgx::JULIET] [list $id]
        ::mgx::claimedNotice $::mgc::GW $::mgx::JULIET [list $id]
        ::mgx::pump
        set out [list [expr {$id in [::mgx::pool $::mgx::JULIET]}] [expr {[::mgx::retracted c] eq [list $id]}]]
        foreach again {reconnect relink} {
            dict set ::mgx::Pep $::mgx::JULIET $::mgx::NS#otk $id $item
            ::mgx::$again c
            lappend out [expr {$id in [::mgx::pool $::mgx::JULIET]}] \
                [llength [lsearch -all -exact [::mgx::retracted c] $id]] [llength [::mgx::pool $::mgx::JULIET]]
        }
        set out
    } -result {0 1 0 2 49 0 3 49}

test claims-a-service-that-lost-its-record-replaces-the-pool \
    {the service has no record of the account: the claim gets the fallback key, every item is named and replaced} \
    {*}$::mgc::listed -body {
        ::mgx::up c
        set was [::mgx::pool $::mgx::JULIET]
        set ::mgx::Record [dict create]
        set k [::mgx::listedClaim $::mgc::GW $::mgx::JULIET [::mgx::dev c]]
        ::mgx::pump
        set now [::mgx::pool $::mgx::JULIET]
        set k2 [::mgx::listedClaim $::mgc::GW $::mgx::JULIET [::mgx::dev c]]
        list [xsearch $k -get @fallback] [llength [lmap id $was { if {$id ni $now} continue; set id }]] [llength $now] \
            [xsearch $k2 -get @fallback]
    } -result {1 0 50 0}

# ---- the pool's bounds ----------------------------------------------------------------------

test claims-at-most-two-hundred-new-keys-a-day \
    {a service that names every key of the pool again and again gets two hundred new ones in 24 hours, over a restart too; the pool is filled again when the day has passed} \
    {*}$::mgc::listed -body {
        tacky::clock freeze
        ::mgx::up c
        for {set i 0} {$i < 8} {incr i} {
            ::mgx::claimedNotice $::mgc::GW $::mgx::JULIET [::mgx::pool $::mgx::JULIET]
            ::mgx::pump
        }
        set out [list [llength [::mgx::published c]]]
        ::mgx::reconnect c
        lappend out [llength [::mgx::published c]] [llength [::mgx::pool $::mgx::JULIET]]
        tacky::clock advance 86402000
        ::mgx::pump
        lappend out [llength [::mgx::published c]] [llength [::mgx::pool $::mgx::JULIET]] \
            [llength [lsort -unique [::mgx::published c]]]
    } -cleanup "tacky::clock thaw -drop\n[dict get $::mgc::listed -cleanup]" -result {200 200 0 250 50 250}

test claims-a-clock-put-back-holds-the-pool-a-day-at-most \
    {two hundred keys stamped a year ahead, the clock since put right: they count from when that is seen, and the pool is filled a day later} \
    {*}$::mgc::listed -body {
        tacky::clock freeze
        c matrix Put pool [dict create service $::mgc::GW \
            sent [list [expr {[tacky::clock milliseconds] + 31536000000}] 200]]
        ::mgx::up c
        set out [llength [::mgx::pool $::mgx::JULIET]]
        tacky::clock advance 86402000
        ::mgx::pump
        lappend out [llength [::mgx::pool $::mgx::JULIET]]
    } -cleanup "tacky::clock thaw -drop\n[dict get $::mgc::listed -cleanup]" -result {0 50}

test claims-a-pool-key-a-message-used-is-retracted \
    {a pre-key message made with a pool key whose notice was lost: the item goes when the message is read; the message opens} \
    {*}$::mgc::listed -body {
        ::mgx::up
        dict set ::mgx::Record [list $::mgc::RGW $::mgx::ROMEO] {}
        set ::mgx::Notices 0
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body "with a pool key"
        ::mgx::pump
        set gone [dict get $::mgx::Record [list $::mgc::RGW $::mgx::ROMEO]]
        list [llength $gone] [expr {[::mgx::retracted d] eq $gone}] [::mgx::bodies d $::mgx::JULIET] \
            [dict getdef [d matrix Get pool] used {}]
    } -result {1 1 {{with a pool key}} {}}

test claims-a-key-used-before-the-pool-was-read-is-retracted-then \
    {the device reads the message at its catch-up, before this session knows its pool: the used key is remembered and its item goes with the read} \
    {*}$::mgc::listed -body {
        ::mgx::up
        dict set ::mgx::Record [list $::mgc::RGW $::mgx::ROMEO] {}
        set ::mgx::Notices 0
        ::mgx::on
        d matrix state -jid $::mgx::JULIET
        ::mgx::pump
        ::mgx::down d
        c message send -chat $::mgx::ROMEO -body "while you were out"
        ::mgx::pump
        set gone [dict get $::mgx::Record [list $::mgc::RGW $::mgx::ROMEO]]
        # The service forgot it (its record is its own affair): only the
        # message can tell the device.
        dict set ::mgx::Record [list $::mgc::RGW $::mgx::ROMEO] {}
        d conn fire_disconnect "gone"
        lappend ::mgx::Up d
        d matrix OnReady
        foreach s [dict get $::mgx::Archive $::mgx::ROMEO] { d conn feed $s }
        update
        set held [llength [dict getdef [d matrix Get pool] used {}]]
        set early [llength [::mgx::retracted d]]
        d conn fire_ready 0
        ::mgx::pump
        list [llength $gone] $held $early [expr {[::mgx::retracted d] eq $gone}] \
            [dict getdef [d matrix Get pool] used {}] [::mgx::bodies d $::mgx::JULIET]
    } -result {1 1 0 1 {} {{while you were out}}}

test claims-a-retracted-key-still-opens-its-session \
    {a claim racing the retraction: the key handed out, its item retracted at the notice, and the pre-key message that comes after opens: the private half was kept} \
    {*}$::mgc::listed -body {
        ::mgx::up
        dict set ::mgx::Record [list $::mgc::RGW $::mgx::ROMEO] {}
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body "late"
        ::mgx::pump
        set gone [dict get $::mgx::Record [list $::mgc::RGW $::mgx::ROMEO]]
        # The notice came before the message: one retraction, the notice's.
        set order {}
        foreach w $::mgx::Wire {
            lassign $w who s
            if {$who eq "d" && [xsearch $s pubsub retract item -get @id] eq [lindex $gone 0]} { lappend order retract }
            if {$who eq "c" && [xsearch $s to-device -get node] ne "" && [xsearch $s -get @to] eq $::mgx::ROMEO} { lappend order message }
        }
        list [llength $gone] $order [::mgx::bodies d $::mgx::JULIET]
    } -match glob -result {1 {retract message*} late}

test claims-the-pool-of-a-device-id-it-had-goes \
    {a resource the server made it change: the pool items under the device's old id are retracted, a sibling's stay} \
    {*}$::mgc::listed -body {
        dict set ::mgx::Pep $::mgx::JULIET $::mgx::NS#otk AAAAAAAAAAAAAAAA.AAAAAAAAAAA [j item -id AAAAAAAAAAAAAAAA.AAAAAAAAAAA]
        dict set ::mgx::Pep $::mgx::JULIET $::mgx::NS#otk BBBBBBBBBBBBBBBB.AAAAAAAAAAA [j item -id BBBBBBBBBBBBBBBB.AAAAAAAAAAA]
        ::mgx::up c
        c matrix SetA retired AAAAAAAAAAAAAAAA
        ::mgx::reconnect c
        lsort -unique [::mgx::retracted c]
    } -result {AAAAAAAAAAAAAAAA.AAAAAAAAAAA}

# ---- a claimer (megolm-0 §4.1) -----------------------------------------------------------------

test claims-a-claimer-asks-the-peers-listed-service \
    {the bare JID answers service-unavailable: the service romeo's server lists is asked for his device's key by his JID, and the session is made with a pool key, romeo offline} \
    {*}$::mgc::listed -body {
        ::mgx::up
        dict set ::mgx::Record [list $::mgc::RGW $::mgx::ROMEO] {}
        ::mgx::on
        ::mgx::down d
        c message send -chat $::mgx::ROMEO -body "from the pool"
        ::mgx::pump
        set ask [lmap a [::mgc::asked $::mgc::RGW claim] { if {[lindex $a 0] ne "c"} continue; lindex $a 1 }]
        lappend ::mgx::Up d
        ::mgx::replay d
        list [llength $ask] [xsearch [lindex $ask 0] claim -get @jid] \
            [expr {[xsearch [lindex $ask 0] claim key -get @device] eq [::mgx::dev d]}] \
            [expr {"$::mgx::ROMEO" in [lmap x $::mgx::Claims { if {[lindex $x 0] ne "c"} continue; lindex $x 1 }]}] \
            [llength [dict get $::mgx::Record [list $::mgc::RGW $::mgx::ROMEO]]] [::mgx::bodies d $::mgx::JULIET]
    } -result {1 romeo@montague.lit 1 1 1 {{from the pool}}}

test claims-never-from-our-own-servers-list \
    {our own server lists a claim service and romeo's lists none: ours is not asked for romeo's key} \
    {*}$::mgc::plain -body {
        ::mgx::list_service capulet.lit $::mgc::GW
        ::mgx::up {c d}
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body "live"
        ::mgx::pump
        list [llength [lmap a [::mgc::asked $::mgc::GW claim] {
            if {[xsearch [lindex $a 1] claim -get @jid] ne $::mgx::ROMEO} continue; set a }]] [::mgx::bodies d $::mgx::JULIET]
    } -result {0 live}

test claims-a-claimer-takes-the-lowest-listed \
    {romeo's server lists three with the feature, the lowest last: the claimer and romeo's device reach the same one} \
    {*}$::mgc::plain -body {
        foreach s {zz.montague.lit mm.montague.lit aa.montague.lit} { ::mgx::list_service montague.lit $s }
        ::mgx::list_service montague.lit 00.montague.lit urn:something:else
        ::mgx::up {c d}
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body "lowest"
        ::mgx::pump
        list [::mgc::chosen d] [lmap s {aa mm zz 00} { llength [::mgc::asked $s.montague.lit claim] }]
    } -result {aa.montague.lit {1 0 0 0}}

test claims-a-domains-service-is-remembered \
    {the lookup is made once: romeo's service is not looked for again in this session or the next, and is after a day} \
    {*}$::mgc::listed -body {
        tacky::clock freeze
        ::mgx::up {c d}
        set looks {apply {{} {
            llength [lmap w $::mgx::Wire {
                lassign $w who s
                if {$who ne "c" || [xsearch $s -get @to] ne "montague.lit"
                    || [xsearch $s query -ns http://jabber.org/protocol/disco#items -get node] eq ""} continue
                set s
            }]
        }}}
        set claim {apply {{} { c matrix Claim [list [::mgx::mxid d] [::mgx::dev d]] {set ::mgc::got}; ::mgx::pump }}}
        ::mgx::on
        set out {}
        {*}$claim; {*}$claim
        lappend out [{*}$looks]
        ::mgx::reconnect c
        {*}$claim
        lappend out [{*}$looks]
        tacky::clock advance 86401000
        {*}$claim
        lappend out [{*}$looks]
    } -cleanup "tacky::clock thaw -drop\n[dict get $::mgc::listed -cleanup]" -result {1 1 2}

test claims-a-substituted-key-is-refused \
    {the listed service answers a key of its own, signed by nobody we know: refused, and the live claim is made} \
    {*}$::mgc::listed -body {
        ::mgx::up
        ::mgx::on
        set acc [::tacky::olm account new]
        ::tacky::olm account generate_one_time_keys $acc 1
        set otks [::mgx::M one_time_keys_json $acc [::mgx::mxid d] [::mgx::dev d]]
        set id [lindex [::mgx::M jkeys $otks] 0]
        set ::mgc::evil [j key -device [::mgx::dev d] -id $id -fallback 0 -body [::mgx::M jtext [::mgx::M jget $otks $id]]]
        set pub [::mgx::M jval [::mgx::M jget $otks $id] key]
        rename ::mgx::listedClaim ::mgc::realClaim
        proc ::mgx::listedClaim {args} { return $::mgc::evil }
        set ::mgc::got NONE
        c matrix Claim [list [::mgx::mxid d] [::mgx::dev d]] {set ::mgc::got}
        ::mgx::pump
        rename ::mgx::listedClaim ""
        rename ::mgc::realClaim ::mgx::listedClaim
        set key [lindex $::mgc::got 0 2]
        list [llength [::mgc::asked $::mgc::RGW claim]] [expr {$key ne "" && $key ne $pub}] \
            [expr {$key eq [::mgc::fallbackOf $::mgx::ROMEO [::mgx::dev d]]}]
    } -result {1 1 0}

test claims-no-listed-service-goes-live-then-fallback \
    {nothing listed: the live claim of a device that is up, the fallback key of one that is not} \
    {*}$::mgc::plain -body {
        ::mgx::up {c d}
        ::mgx::on
        c matrix Claim [list [::mgx::mxid d] [::mgx::dev d]] {set ::mgc::live}
        ::mgx::pump
        ::mgx::down d
        c matrix Claim [list [::mgx::mxid d] [::mgx::dev d]] {set ::mgc::off}
        ::mgx::pump
        set fb [::mgc::fallbackOf $::mgx::ROMEO [::mgx::dev d]]
        list [expr {[lindex $::mgc::live 0 2] ni [list "" $fb]}] [expr {[lindex $::mgc::off 0 2] eq $fb}]
    } -result {1 1}

test claims-a-silent-device-does-not-hold-a-send \
    {a device that shows as online and answers nothing (its link died): the fallback key after LIVE_WAIT_MS, not at the iq's timeout} \
    {*}$::mgc::plain -body {
        ::mgx::up {c d}
        ::mgx::on
        set ::mgx::Mute [::mgx::full d]
        tacky::clock freeze
        set ::mgc::got {}
        c matrix Claim [list [::mgx::mxid d] [::mgx::dev d]] {lappend ::mgc::got}
        ::mgx::pump
        tacky::clock advance 4000
        ::mgx::pump
        set before [llength $::mgc::got]
        tacky::clock advance 1001
        ::mgx::pump
        set fb [::mgc::fallbackOf $::mgx::ROMEO [::mgx::dev d]]
        list $before [llength $::mgc::got] [expr {[lindex $::mgc::got 0 0 2] eq $fb}]
    } -cleanup "tacky::clock thaw -drop\n[dict get $::mgc::plain -cleanup]" -result {0 1 1}

test claims-a-silent-entity-does-not-hold-a-send \
    {an entity romeo's server lists never answers its disco#info: the claim goes live after LISTED_WAIT_MS, not at the iq's timeout} \
    {*}$::mgc::listed -body {
        ::mgx::up {c d}
        dict set ::mgx::Listed montague.lit [list aaa.montague.lit $::mgc::RGW]
        set ::mgx::Mute aaa.montague.lit
        ::mgx::on
        tacky::clock freeze
        set ::mgc::got NONE
        c matrix Claim [list [::mgx::mxid d] [::mgx::dev d]] {set ::mgc::got}
        ::mgx::pump
        set before [expr {$::mgc::got eq "NONE"}]
        tacky::clock advance 10001
        ::mgx::pump
        list $before [expr {[lindex $::mgc::got 0 2] ne ""}] [llength [::mgc::asked $::mgc::RGW claim]]
    } -cleanup "tacky::clock thaw -drop\n[dict get $::mgc::listed -cleanup]" -result {1 1 0}

test claims-a-service-that-is-gone-is-left-alone \
    {the remembered service answers service-unavailable: the claim goes live, and the next one does not ask it} \
    {*}$::mgc::listed -body {
        ::mgx::up {c d}
        ::mgx::on
        dict set ::mgx::Record [list $::mgc::RGW $::mgx::ROMEO] {}
        c matrix Claim [list [::mgx::mxid d] [::mgx::dev d]] {set ::mgc::got}
        ::mgx::pump
        dict set ::mgx::Services $::mgc::RGW urn:nothing
        c matrix Claim [list [::mgx::mxid d] [::mgx::dev d]] {set ::mgc::got}
        ::mgx::pump
        c matrix Claim [list [::mgx::mxid d] [::mgx::dev d]] {set ::mgc::again}
        ::mgx::pump
        list [llength [::mgc::asked $::mgc::RGW claim]] [expr {[lindex $::mgc::got 0 2] ne ""}] \
            [expr {[lindex $::mgc::again 0 2] ne ""}]
    } -result {2 1 1}

set ::tacky::xmpp::client::matrix::POOL_PAUSE_MS $::mgc::pause
cleanupTests
