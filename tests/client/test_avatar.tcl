# Tests for tacky_avatar: cache priming on visible, XEP-0084 over XEP-0153
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set avatar_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -extra-setup {
    # PEP nicks and avatars are taken from contacts only (pubsub.tcl -contacts).
    foreach who {alice bob carol mallory} {
        c roster StoreItem [j item -jid $who@example.com -subscription both]
    }
}]

# Helper: seed a cached avatar. -data "" stores metadata without the blob.
proc avatar_seed {jid hash args} {
    array set opts {-source pubsub -data "imagebytes" -width 64 -height 64}
    array set opts $args
    set bytes [string length $opts(-data)]
    if {$opts(-data) ne ""} {
        c avatar Cache $jid $hash $opts(-data) image/png $bytes \
            $opts(-width) $opts(-height) $opts(-source)
    } else {
        c avatar PutMeta $jid $hash image/png $bytes $opts(-width) $opts(-height) $opts(-source)
    }
}

# Helper: collect avatar <Update> events as {jid hash} pairs
proc avatar_watch {} {
    set ::avatar_updates {}
    tacky listen avatar <Update> {apply {{ev} {
        lappend ::avatar_updates [list [dict get $ev -jid] [dict get $ev -hash]]
    }}}
}

proc avatar_row {jid} {
    set meta [c avatar Meta $jid]
    if {$meta eq ""} { return {} }
    return [list [dict get $meta hash] [dict get $meta width] [dict get $meta source]]
}

# Helper: a vCard IQ result carrying a PHOTO
proc vcard_result {jid data} {
    set b64 [binary encode base64 -maxlen 0 $data]
    j iq -type result -from $jid {
        j vCard -ns vcard-temp {
            j PHOTO {
                j TYPE -body image/png
                j BINVAL -body $b64
            }
        }
    }
}

# Helper: presence with <x xmlns='vcard-temp:x:update'>; empty hash = an
# empty <photo/> (no avatar), -not-ready = no <photo> at all (XEP-0153 §3.2)
proc vcard_presence {from hash} {
    if {$hash eq "-not-ready"} {
        return [j presence -from $from {
            j x -ns vcard-temp:x:update
        }]
    }
    if {$hash eq ""} {
        return [j presence -from $from {
            j x -ns vcard-temp:x:update { j photo }
        }]
    }
    j presence -from $from {
        j x -ns vcard-temp:x:update {
            j photo -body $hash
        }
    }
}

# visible primes from cache

test avatar-visible-primes-cached {visible surfaces an already-cached avatar} \
    {*}$avatar_common \
    -body {
        avatar_seed room@muc.example.com abc123 -source vcard
        avatar_watch
        c avatar visible -jid room@muc.example.com
        update idletasks
        set ::avatar_updates
    } -result {{room@muc.example.com abc123}}

test avatar-visible-primes-strips-join {a group chat JID's ?join suffix is not part of the lookup} \
    {*}$avatar_common \
    -body {
        avatar_seed room@muc.example.com abc123 -source vcard
        avatar_watch
        c avatar visible -jid room@muc.example.com?join
        update idletasks
        set ::avatar_updates
    } -result {{room@muc.example.com abc123}}

test avatar-visible-no-data-silent {an <Update> waits for the bytes, it does not announce a hash the cache cannot serve} \
    {*}$avatar_common \
    -body {
        avatar_seed room@muc.example.com abc123 -source vcard -data ""
        avatar_watch
        c avatar visible -jid room@muc.example.com
        update idletasks
        set ::avatar_updates
    } -result {}

test avatar-visible-primes-every-mark {a re-mark primes again, not only the first mark} \
    {*}$avatar_common \
    -body {
        avatar_seed room@muc.example.com abc123 -source vcard
        avatar_watch
        c avatar visible -jid room@muc.example.com
        c avatar visible -jid room@muc.example.com
        update idletasks
        llength $::avatar_updates
    } -result 2

test avatar-visible-reprimes-after-invisible {a dropped mark is no bar to the next one priming} \
    {*}$avatar_common \
    -body {
        avatar_seed room@muc.example.com abc123 -source vcard
        avatar_watch
        c avatar visible -jid room@muc.example.com
        c avatar invisible -jid room@muc.example.com
        c avatar visible -jid room@muc.example.com
        update idletasks
        llength $::avatar_updates
    } -result 2

# Helper: a PEP metadata push announcing $hash
proc pep_metadata {from hash} {
    j message -from $from {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:avatar:metadata {
                j item -id $hash {
                    j metadata -ns urn:xmpp:avatar:metadata {
                        j info -id $hash -type image/png -bytes 10 \
                            -width 64 -height 64
                    }
                }
            }
        }
    }
}

proc avatar_data_requested {} {
    foreach stanza [c.conn get_written] {
        if {[xsearch $stanza pubsub items -get @node] eq "urn:xmpp:avatar:data"} {
            return 1
        }
    }
    return 0
}

proc avatar_vcard_requested {} {
    foreach stanza [c.conn get_written] {
        if {[xsearch $stanza vCard -ns vcard-temp] ne ""} {
            return 1
        }
    }
    return 0
}

test avatar-visible-survives-disconnect {a dropped connection leaves a visible JID marked} \
    {*}$avatar_common \
    -body {
        c avatar visible -jid alice@example.com
        c bus publish <Disconnect>
        c.conn clear
        c.conn feed [pep_metadata alice@example.com [::sha1::sha1 -hex newimage]]
        avatar_data_requested
    } -result 1

test avatar-invisible-parks-fetch {an unmarked JID's new hash is parked, not fetched} \
    {*}$avatar_common \
    -body {
        c.conn clear
        c.conn feed [pep_metadata alice@example.com [::sha1::sha1 -hex newimage]]
        avatar_data_requested
    } -result 0

# Bytes missing behind a cached hash: what a failed fetch, or a process that
# ended between the announcement and the download, leaves in the metadata table.
# The pending-hash dicts that would re-ask are dropped with the session, so a
# mark - or the session coming up under one already placed - is what re-asks.

test avatar-visible-refetches-missing-pubsub-bytes {a mark re-fetches PEP bytes the cache is missing} \
    {*}$avatar_common \
    -body {
        avatar_seed alice@example.com abc123 -data ""
        c.conn clear
        c avatar visible -jid alice@example.com
        avatar_data_requested
    } -result 1

test avatar-visible-refetches-missing-vcard-bytes {a vCard avatar is re-asked of the JID, not of its PEP node} \
    {*}$avatar_common \
    -body {
        avatar_seed room@muc.example.com/nick abc123 -source vcard -data ""
        c.conn clear
        c avatar visible -jid room@muc.example.com/nick
        list [avatar_vcard_requested] [avatar_data_requested]
    } -result {1 0}

test avatar-visible-refetches-missing-bytes-once {a repeated mark does not re-ask for bytes this session already went after} \
    {*}$avatar_common \
    -body {
        avatar_seed alice@example.com abc123 -data ""
        c avatar visible -jid alice@example.com
        c.conn clear
        c avatar visible -jid alice@example.com
        avatar_data_requested
    } -result 0

test avatar-visible-refetches-changed-hash {a hash that moved on since the unanswered fetch is asked for} \
    {*}$avatar_common \
    -body {
        avatar_seed alice@example.com abc123 -data ""
        c avatar visible -jid alice@example.com
        avatar_seed alice@example.com def456 -data ""
        c.conn clear
        c avatar visible -jid alice@example.com
        avatar_data_requested
    } -result 1

# A session coming up is the other end of that throttle: a frontend that lived
# through the reconnect has no list to rebuild, so nothing places the mark that
# would otherwise carry the re-ask.

# <Ready> reaches every module, and the rest want a bound JID to work from, so
# these run against a session that came up once already.
set avatar_ready_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res -extra-setup {
    # PEP nicks and avatars are taken from contacts only (pubsub.tcl -contacts).
    foreach who {alice bob carol mallory} {
        c roster StoreItem [j item -jid $who@example.com -subscription both]
    }
}]

test avatar-ready-refetches-missing-bytes {a new session goes after bytes a marked JID is still missing} \
    {*}$avatar_ready_common \
    -body {
        avatar_seed alice@example.com abc123 -data ""
        c avatar visible -jid alice@example.com
        c bus publish <Disconnect>
        c.conn clear
        c.conn fire_ready 0
        avatar_data_requested
    } -result 1

test avatar-ready-leaves-a-served-jid-alone {a session up is silent about avatars the cache can serve} \
    {*}$avatar_ready_common \
    -body {
        avatar_seed alice@example.com abc123
        c avatar visible -jid alice@example.com
        c bus publish <Disconnect>
        c.conn clear
        avatar_watch
        c.conn fire_ready 0
        update idletasks
        list $::avatar_updates [avatar_data_requested]
    } -result {{} 0}

test avatar-ready-ignores-an-unmarked-jid {an unmarked JID is not re-asked for} \
    {*}$avatar_ready_common \
    -body {
        avatar_seed alice@example.com abc123 -data ""
        c bus publish <Disconnect>
        c.conn clear
        c.conn fire_ready 0
        avatar_data_requested
    } -result 0

test avatar-visible-cached-asks-for-nothing {bytes already held are served without a round trip} \
    {*}$avatar_common \
    -body {
        avatar_seed alice@example.com abc123
        c.conn clear
        c avatar visible -jid alice@example.com
        list [avatar_vcard_requested] [avatar_data_requested]
    } -result {0 0}

test avatar-visible-unknown-jid-asks-for-nothing {a JID with no metadata row has nothing to re-fetch} \
    {*}$avatar_common \
    -body {
        c.conn clear
        c avatar visible -jid stranger@example.com
        list [avatar_vcard_requested] [avatar_data_requested]
    } -result {0 0}

# XEP-0084 (PEP) beats XEP-0153 (vCard)

test avatar-vcard-keeps-pubsub {a vCard result never overwrites a PEP avatar} \
    {*}$avatar_common \
    -body {
        avatar_seed alice@example.com pephash -source pubsub
        avatar_watch
        c avatar OnVCardResult alice@example.com \
            [vcard_result alice@example.com "legacybytes"]
        update idletasks
        list [avatar_row alice@example.com] $::avatar_updates
    } -result {{pephash 64 pubsub} {}}

test avatar-vcard-svg-is-no-avatar {a vCard PHOTO whose TYPE is image/svg+xml is not stored or told to the host; one of image/jpeg is} \
    {*}$avatar_common \
    -body {
        avatar_watch
        set svg {<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>}
        c avatar OnVCardResult bob@example.com [string map {image/png image/svg+xml} [vcard_result bob@example.com $svg]]
        c avatar OnVCardResult carol@example.com [string map {image/png image/jpeg} [vcard_result carol@example.com "\xff\xd8\xffjpeg"]]
        update idletasks
        list [avatar_row bob@example.com] [lmap u $::avatar_updates { lindex $u 0 }]
    } -result {{} carol@example.com}

test avatar-vcard-presence-no-wipe {an empty vCard photo does not clear a PEP avatar} \
    {*}$avatar_common \
    -body {
        avatar_seed alice@example.com pephash -source pubsub
        avatar_watch
        c avatar OnVCardPresence alice@example.com \
            [vcard_presence alice@example.com ""]
        update idletasks
        list [avatar_row alice@example.com] $::avatar_updates
    } -result {{pephash 64 pubsub} {}}

test avatar-vcard-presence-clears-vcard {an empty vCard photo does clear a vCard avatar} \
    {*}$avatar_common \
    -body {
        avatar_seed room@muc.example.com/nick vc -source vcard
        avatar_watch
        c avatar OnVCardPresence room@muc.example.com/nick \
            [vcard_presence room@muc.example.com/nick ""]
        update idletasks
        list [avatar_row room@muc.example.com/nick] $::avatar_updates
    } -result {{} {{room@muc.example.com/nick {}}}}

test avatar-vcard-presence-not-ready-keeps-vcard {an update element with no <photo> is a client not ready to say, and leaves the vCard avatar alone} \
    {*}$avatar_common \
    -body {
        avatar_seed room@muc.example.com/nick vc -source vcard
        avatar_watch
        c avatar OnVCardPresence room@muc.example.com/nick \
            [vcard_presence room@muc.example.com/nick -not-ready]
        update idletasks
        list [avatar_row room@muc.example.com/nick] $::avatar_updates
    } -result {{vc 64 vcard} {}}

# S25 (the audit of 2026-10-08): occupant avatar state is pruned. The parked
# hashes are capped (oldest out first), an occupant's goes when it leaves or
# changes nick, and leaving a room drops its occupants' metadata and the
# bytes nobody else names.
proc avatar_pending {} {
    set var [lindex [c avatar info vars PendingVCardHash] 0]
    dict keys [set $var]
}

test avatar-parked-vcard-hashes-are-capped {past MaxPendingVCard the oldest parked hash goes} \
    {*}$avatar_common \
    -body {
        set saved $::tacky_avatar::MaxPendingVCard
        set ::tacky_avatar::MaxPendingVCard 3
        try {
            for {set i 0} {$i < 5} {incr i} {
                c avatar OnVCardPresence room@muc.example.com/n$i \
                    [vcard_presence room@muc.example.com/n$i h$i]
            }
            avatar_pending
        } finally {
            set ::tacky_avatar::MaxPendingVCard $saved
        }
    } -result {room@muc.example.com/n2 room@muc.example.com/n3 room@muc.example.com/n4}

test avatar-parked-vcard-hash-goes-with-the-occupant {an occupant leaving or changing nick takes its parked hash with it} \
    {*}$avatar_common \
    -body {
        foreach n {a b c} {
            c avatar OnVCardPresence room@muc.example.com/$n [vcard_presence room@muc.example.com/$n h$n]
        }
        c bus publish muc:<Unavailable> -jid room@muc.example.com -nick a -reason "" -codes {} -occupant {}
        c bus publish muc:<NickChanged> -jid room@muc.example.com -oldNick b -newNick bb -self 0
        avatar_pending
    } -result {room@muc.example.com/c}

test avatar-leaving-a-room-drops-its-occupants-metadata {leaving a room drops its occupants' rows, and the bytes only they named} \
    {*}$avatar_common \
    -body {
        avatar_seed alice@example.com shared -source pubsub
        avatar_seed room@muc.example.com/a shared -source vcard
        avatar_seed room@muc.example.com/b own -source vcard
        avatar_seed room@muc.example.com own2 -source vcard
        c bus publish muc:<Left> -jid room@muc.example.com -nick me -involuntary 0 -codes {}
        list [avatar_row room@muc.example.com/a] [avatar_row room@muc.example.com/b] \
            [lindex [avatar_row room@muc.example.com] 0] [lindex [avatar_row alice@example.com] 0] \
            [expr {[c avatar data -hash shared] ne ""}] [expr {[c avatar data -hash own] ne ""}]
    } -result {{} {} own2 shared 1 0}

# inject: offline cache seeding

test avatar-inject-seeds-cache {inject caches bytes and metadata and emits <Update>} \
    {*}$avatar_common \
    -body {
        avatar_watch
        set hash [c avatar inject -jid alice@example.com -data "seededbytes" \
                      -width 64 -height 64]
        update idletasks
        list [expr {$hash eq [::sha1::sha1 -hex "seededbytes"]}] \
             [c avatar metadata -jid alice@example.com] \
             [c avatar data -hash $hash] \
             $::avatar_updates
    } -result [list 1 \
        [list hash [::sha1::sha1 -hex "seededbytes"] type image/png bytes 11 \
              width 64 height 64] \
        seededbytes \
        [list [list alice@example.com [::sha1::sha1 -hex "seededbytes"]]]]

test avatar-inject-outranks-vcard {an injected avatar is not clobbered by a vCard presence} \
    {*}$avatar_common \
    -body {
        set hash [c avatar inject -jid room@muc.example.com/nick -data "seededbytes"]
        avatar_watch
        c avatar OnVCardPresence room@muc.example.com/nick \
            [vcard_presence room@muc.example.com/nick otherhash]
        update idletasks
        list [lindex [avatar_row room@muc.example.com/nick] 0] $::avatar_updates
    } -result [list [::sha1::sha1 -hex "seededbytes"] {}]

test avatar-inject-empty-clears {empty -data clears the JID and signals removal} \
    {*}$avatar_common \
    -body {
        c avatar inject -jid alice@example.com -data "seededbytes"
        avatar_watch
        set res [c avatar inject -jid alice@example.com -data ""]
        update idletasks
        list $res [avatar_row alice@example.com] $::avatar_updates
    } -result {{} {} {{alice@example.com {}}}}

test avatar-inject-empty-uncached-silent {clearing a JID with no avatar emits nothing} \
    {*}$avatar_common \
    -body {
        avatar_watch
        c avatar inject -jid alice@example.com -data ""
        update idletasks
        set ::avatar_updates
    } -result {}

# publish/disable: local cache and the -command/-onerror contract

proc avatar_iq_error {id text} {
    j iq -type error -id $id {
        j error -type cancel {
            j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
            j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text
        }
    }
}

test avatar-publish-caches-before-echo {a confirmed publish caches locally and answers -command} \
    {*}$avatar_common \
    -body {
        avatar_watch
        set ::avatar_reply pending
        c.conn clear
        c avatar publish -acc user@test.example.com -data "pngbytes" \
            -width 128 -height 128 \
            -command {apply {{msg} {set ::avatar_reply [list replied $msg]}}}
        c.conn feed [j iq -type result \
            -id [xsearch [lindex [c.conn get_written] end] -get @id]]
        c.conn feed [j iq -type result \
            -id [xsearch [lindex [c.conn get_written] end] -get @id]]
        update idletasks
        list $::avatar_reply [avatar_row user@test.example.com] $::avatar_updates
    } -result [list {replied {}} \
        [list [::sha1::sha1 -hex pngbytes] 128 pubsub] \
        [list [list user@test.example.com [::sha1::sha1 -hex pngbytes]]]]

test avatar-publish-rejected {a rejected publish reports through -onerror} \
    {*}$avatar_common \
    -body {
        set ::avatar_err ""
        c.conn clear
        c avatar publish -acc user@test.example.com -data "pngbytes" \
            -onerror {apply {{msg} {set ::avatar_err $msg}}}
        c.conn feed [avatar_iq_error \
            [xsearch [lindex [c.conn get_written] end] -get @id] "No room"]
        list $::avatar_err [avatar_row user@test.example.com]
    } -result {{No room} {}}

test avatar-publish-early-failure-answers {a publish failing before the wire still answers} \
    {*}$avatar_common \
    -body {
        set ::avatar_err ""
        c avatar publish -acc user@test.example.com \
            -onerror {apply {{msg} {set ::avatar_err $msg}}}
        expr {$::avatar_err ne ""}
    } -result 1

test avatar-publish-refuses-over-72-kib {an avatar over 72 KiB, the PNG or the other rendition, is refused before the wire with words saying so; 72 KiB itself goes} \
    {*}$avatar_common \
    -body {
        set out {}
        foreach {what args} [list \
                png [list -data [string repeat x 73729]] \
                jpeg [list -type image/jpeg -data [string repeat x 73729] -png [string repeat y 100]] \
                fallback [list -type image/jpeg -data [string repeat x 100] -png [string repeat y 73729]]] {
            set ::avatar_err ""
            c.conn clear
            c avatar publish -acc user@test.example.com {*}$args \
                -onerror {apply {{msg} {set ::avatar_err $msg}}}
            lappend out $what [string match "*over the 72 KiB*" $::avatar_err] \
                [llength [c.conn get_written]]
        }
        set ::avatar_err ""
        c.conn clear
        c avatar publish -acc user@test.example.com -data [string repeat x 73728] \
            -onerror {apply {{msg} {set ::avatar_err $msg}}}
        lappend out at-cap $::avatar_err [expr {[llength [c.conn get_written]] > 0}]
    } -result {png 1 0 jpeg 1 0 fallback 1 0 at-cap {} 1}

test avatar-disable-clears-own-cache {a confirmed disable drops the local copy and signals removal} \
    {*}$avatar_common \
    -body {
        avatar_seed user@test.example.com abc123
        avatar_watch
        c.conn clear
        c avatar disable
        c.conn feed [j iq -type result \
            -id [xsearch [lindex [c.conn get_written] end] -get @id]]
        update idletasks
        list [avatar_row user@test.example.com] $::avatar_updates
    } -result {{} {{user@test.example.com {}}}}

test avatar-disable-rejected {a rejected disable keeps the cache and reports through -onerror} \
    {*}$avatar_common \
    -body {
        avatar_seed user@test.example.com abc123
        avatar_watch
        set ::avatar_err ""
        c.conn clear
        c avatar disable -onerror {apply {{msg} {set ::avatar_err $msg}}}
        c.conn feed [avatar_iq_error \
            [xsearch [lindex [c.conn get_written] end] -get @id] "No room"]
        update idletasks
        list $::avatar_err [lindex [avatar_row user@test.example.com] 0] \
            $::avatar_updates
    } -result {{No room} abc123 {}}

# vCard IQs written, each as {to}.
proc avatar_vcard_requests {} {
    set out {}
    foreach stanza [c.conn get_written] {
        if {[xsearch $stanza vCard -ns vcard-temp] ne "" && [xsearch $stanza -get @type] eq "get"} {
            lappend out [xsearch $stanza -get @to]
        }
    }
    return $out
}

test avatar-vcard-hash-asked-once-a-connection {a hash announced again after its vCard came back empty is not asked again this connection; a new hash is, and so is the same one on the next connection (2026-10-30: a room occupant's empty vCard fetched twice in 11 s)} \
    {*}$avatar_common \
    -body {
        set occ room@muc.example.com/untrusem
        set hash dc5ea4869c7375970b982ae4926483d66753de84
        c avatar visible -jid $occ
        c.conn clear
        c avatar OnVCardPresence $occ [vcard_presence $occ $hash]
        c avatar OnVCardResult $occ [j iq -type result -from $occ { j vCard -ns vcard-temp }]
        c avatar OnVCardPresence $occ [vcard_presence $occ $hash]
        set same [llength [avatar_vcard_requests]]
        c avatar OnVCardPresence $occ [vcard_presence $occ [::sha1::sha1 -hex other]]
        set other [llength [avatar_vcard_requests]]
        c avatar OnDisconnect
        c avatar OnVCardPresence $occ [vcard_presence $occ $hash]
        list $same $other [llength [avatar_vcard_requests]]
    } -result {1 2 3}

test avatar-vcard-asked-once-while-on-its-way {M15: a room's join asking its vCard and its x:update hash right after make one get; a 104's recheck meanwhile adds none; a hash announced while a get that named none is out, answered with another photo, is asked once more} \
    {*}$avatar_common \
    -body {
        set room avroom@muc.example.com
        set png [binary decode base64 iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==]
        set hash [::sha1::sha1 -hex $png]
        c avatar visible -jid $room
        c.conn clear
        c avatar ensureVCard $room
        c avatar OnVCardPresence $room [vcard_presence $room $hash]
        c avatar FetchVCard $room
        set first [llength [avatar_vcard_requests]]
        c avatar OnVCardResult $room [j iq -type result -from $room {
            j vCard -ns vcard-temp { j PHOTO { j TYPE -body image/png; j BINVAL -body [binary encode base64 $png] } }
        }]
        set answered [llength [avatar_vcard_requests]]
        # A hash announced while a get that named none is out, and that get
        # answered with another photo: asked once more.
        set other [::sha1::sha1 -hex other]
        set room avroom2@muc.example.com
        c avatar visible -jid $room
        c avatar ensureVCard $room
        c avatar OnVCardPresence $room [vcard_presence $room $other]
        set two [llength [avatar_vcard_requests]]
        c avatar OnVCardResult $room [j iq -type result -from $room {
            j vCard -ns vcard-temp { j PHOTO { j TYPE -body image/png; j BINVAL -body [binary encode base64 $png] } }
        }]
        list $first $answered $two [llength [avatar_vcard_requests]] [dict get [c avatar Meta $room] hash]
    } -result [list 1 1 2 3 [::sha1::sha1 -hex [binary decode base64 iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==]]]

test avatar-vcard-passing-failure-asked-again {a vCard fetch that failed for a passing reason (a timeout) is asked again after VCardRetryMs while its hash is still the one wanted, VCardRetries times at most; a settled refusal is not (audit 2026-10-30 A1 L3)} \
    {*}$avatar_common \
    -body {
        set saved $::tacky_avatar::VCardRetryMs
        set ::tacky_avatar::VCardRetryMs 20
        try {
            set occ room@muc.example.com/slow
            set hash dc5ea4869c7375970b982ae4926483d66753de84
            set timeout [j iq -type error -from $occ {
                j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            c avatar visible -jid $occ
            c.conn clear
            c avatar OnVCardPresence $occ [vcard_presence $occ $hash]
            c avatar OnVCardResult $occ $timeout
            set n0 [llength [avatar_vcard_requests]]
            after 60 {set ::avr 1}; vwait ::avr
            set n1 [llength [avatar_vcard_requests]]
            # Every retry times out too: three, then no more.
            foreach i {1 2 3 4} {
                c avatar OnVCardResult $occ $timeout
                after 200 {set ::avr 1}; vwait ::avr
            }
            set n2 [llength [avatar_vcard_requests]]
            # A refusal for good is not asked again.
            set other room@muc.example.com/gone
            c avatar visible -jid $other
            c avatar OnVCardPresence $other [vcard_presence $other $hash]
            c avatar OnVCardResult $other [j iq -type error -from $other {
                j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            after 60 {set ::avr 1}; vwait ::avr
            list $n0 $n1 $n2 [llength [lsearch -all [avatar_vcard_requests] $other]]
        } finally {
            set ::tacky_avatar::VCardRetryMs $saved
        }
    } -result {1 2 4 1}

test avatar-vcard-writes-when-no-pubsub {vCard still stores an avatar for a JID with no PEP row} \
    {*}$avatar_common \
    -body {
        avatar_watch
        set data "occupantbytes"
        c avatar OnVCardResult room@muc.example.com/nick \
            [vcard_result room@muc.example.com/nick $data]
        update idletasks
        set hash [::sha1::sha1 $data]
        list [avatar_row room@muc.example.com/nick] \
             [expr {$::avatar_updates eq [list [list room@muc.example.com/nick $hash]]}]
    } -result [list [list [::sha1::sha1 "occupantbytes"] 0 vcard] 1]

# XEP-0398: on <Ready>, disco#info our own bare JID for
# urn:xmpp:pep-vcard-conversion:0, and mirror our own PEP avatar into
# vcard-temp only when the server does not advertise it.

proc discoinfo_result {id jid features} {
    j iq -type result -id $id -from $jid {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category pubsub -type pep
            foreach f $features {
                j feature -var $f
            }
        }
    }
}

# tacky_vcard also fetches on <Ready>, and tacky_push now probes its own bare
# JID too. avatar subscribes to <Ready> before push, so its otherwise
# indistinguishable self-directed disco#info is the first matching IQ.
# tacky_blocking probes the server domain, hence the -to filter.
proc avatar_disco_info_iq {} {
    set found {}
    foreach iq [c.conn get_written] {
        if {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $iq -get @to] eq "user@test.example.com"} {
            return $iq
        }
    }
    return $found
}

test avatar-vcard-conversion-disco-sent-on-ready \
    {<Ready> disco#info's our own bare JID for the conversion feature} \
    {*}$avatar_ready_common \
    -body {
        set iq [avatar_disco_info_iq]
        list [xsearch $iq -get @type] [xsearch $iq -get @to] [expr {$iq ne ""}]
    } -result {get user@test.example.com 1}

test avatar-publish-mirrors-vcard-when-unsupported \
    {publish also writes vcard-temp when the server never confirmed the conversion feature} \
    {*}$avatar_common \
    -body {
        c.conn clear
        c avatar publish -acc user@test.example.com -data "pngbytes"
        c.conn feed [j iq -type result \
            -id [xsearch [lindex [c.conn get_written] end] -get @id]]
        c.conn feed [j iq -type result \
            -id [xsearch [lindex [c.conn get_written] end] -get @id]]
        update idletasks
        # vCard mirror: GET (fetch current vCard) then SET (with PHOTO)
        set fetchIq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $fetchIq -get @id] {
            j vCard -ns vcard-temp
        }]
        update idletasks
        set setIq [lindex [c.conn get_written] end]
        list [xsearch $fetchIq -get @type] \
            [expr {[xsearch $fetchIq vCard] ne ""}] \
            [xsearch $setIq -get @type] \
            [xsearch $setIq vCard PHOTO TYPE -get body]
    } -result {get 1 set image/png}

test avatar-publish-skips-vcard-mirror-when-supported \
    {publish writes no vcard-temp once the server confirmed the conversion feature, and reads back the PHOTO the server wrote, its hash in our presence} \
    {*}$avatar_ready_common \
    -body {
        set discoIq [avatar_disco_info_iq]
        c.conn feed [discoinfo_result [xsearch $discoIq -get @id] \
            user@test.example.com {urn:xmpp:pep-vcard-conversion:0}]
        update idletasks
        c.conn clear
        c avatar publish -acc user@test.example.com -data "pngbytes"
        c.conn feed [j iq -type result \
            -id [xsearch [lindex [c.conn get_written] end] -get @id]]
        c.conn feed [j iq -type result \
            -id [xsearch [lindex [c.conn get_written] end] -get @id]]
        update idletasks
        set read [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $read -get @id] {
            j vCard -ns vcard-temp {
                j PHOTO { j TYPE -body image/png; j BINVAL -body [binary encode base64 pngbytes] }
            }
        }]
        update idletasks
        set photo ""
        foreach st [c.conn get_written] {
            if {[dict get $st tag] eq "presence"} {
                set photo [xsearch $st x photo -get body]
            }
        }
        list [llength [lmap iq [c.conn get_written] {
                if {[xsearch $iq vCard -ns vcard-temp] eq ""} continue
                xsearch $iq -get @type
            }]] [xsearch $read -get @type] [expr {$photo eq [::sha1::sha1 -hex pngbytes]}]
    } -result {1 get 1}

# A converting server: the metadata published becomes the card's PHOTO, and a
# card written with a PHOTO becomes the metadata. It answers what was sent, in
# order, each request by what it holds when it reads it; answers go back one
# round later, as on a real link.
proc avatar_converting_server {{card {}}} {
    set seen {}
    set ::av_card $card
    if {![llength $card]} { set ::av_meta "" }
    # ::av_late, where set: how many reads of the card are still answered as
    # it was before a published picture is written into it. What a call has
    # answered the next one does not again then (::av_seen).
    set late [expr {[info exists ::av_late] && $::av_late ne ""}]
    if {$late} { set seen $::av_seen }
    set photos [dict create]
    while 1 {
        set answers {}
        foreach iq [c.conn get_written] {
            set id [xsearch $iq -get @id]
            if {[dict get $iq tag] ne "iq" || $id in $seen || [xsearch $iq -get @type] ni {get set}} continue
            lappend seen $id
            set ::av_seen $seen
            set node [lindex [xsearch $iq pubsub publish -get @node] 0]
            set card [lindex [xsearch $iq vCard -ns vcard-temp] 0]
            if {$node eq "urn:xmpp:avatar:data"} {
                dict set photos [xsearch $iq pubsub publish item -get @id] \
                    [xsearch $iq pubsub publish item data -get body]
            } elseif {$node eq "urn:xmpp:avatar:metadata" && $late} {
                set ::av_meta [xsearch $iq pubsub publish item metadata info -get @id]
                set ::av_photo [dict get $photos $::av_meta]
            } elseif {$node eq "urn:xmpp:avatar:metadata"} {
                set ::av_meta [xsearch $iq pubsub publish item metadata info -get @id]
                set ::av_card [lmap c_ $::av_card {
                    if {[dict get $c_ tag] eq "PHOTO"} continue
                    set c_
                }]
                if {$::av_meta ne "" && ![dict exists $photos $::av_meta]} { incr ::av_undone }
                if {$::av_meta ne ""} {
                    lappend ::av_card [j PHOTO {
                        j TYPE -body image/png
                        j BINVAL -body [dict getdef $photos $::av_meta ""]
                    }]
                }
            } elseif {$card ne "" && [xsearch $iq -get @type] eq "get"} {
                lappend answers [j iq -type result -id $id {
                    j vCard -ns vcard-temp { foreach c_ $::av_card { j #as-is $c_ } }
                }]
                incr ::av_reads
                if {$late && $::av_photo ne "" && [incr ::av_late -1] <= 0} {
                    set ::av_card [lmap c_ $::av_card {
                        if {[dict get $c_ tag] eq "PHOTO"} continue
                        set c_
                    }]
                    lappend ::av_card [j PHOTO {
                        j TYPE -body image/png
                        j BINVAL -body $::av_photo
                    }]
                    set ::av_photo ""
                }
                continue
            } elseif {$card ne ""} {
                set ::av_card [dict get $card children]
                set b64 [xsearch $card PHOTO BINVAL -get body]
                set now ""
                if {$b64 ne ""} { set now [::sha1::sha1 -hex [binary decode base64 $b64]] }
                # Contacts are told of it, though a later write may mend it.
                if {$now ne $::av_meta} { incr ::av_undone }
                set ::av_meta $now
                # Prosody empties the avatar's nodes at a card set and
                # publishes the card's own PHOTO: any other data is gone.
                set photos [if {$now ne ""} {dict create $now $b64}]
            } else continue
            lappend answers [j iq -type result -id $id]
        }
        if {![llength $answers]} return
        foreach a $answers { c.conn feed $a }
        update
    }
}

# A picture and a nickname in one breath, the server's answers served until
# the nickname's is in: {what was answered, the card's picture, its nickname}.
proc avatar_late_pair {picture nick} {
    c.conn clear
    set ::av_got {}
    set ::av_seen {}
    set done {apply {{what args} { lappend ::av_got $what }}}
    c avatar publish -acc user@test.example.com -data $picture -command [list {*}$done picture]
    c vcard set_nick -nick $nick -command [list {*}$done nick]
    set end [expr {[clock milliseconds] + 5000}]
    while {"nick" ni $::av_got && [clock milliseconds] < $end} {
        avatar_converting_server $::av_card
        after 5 { set ::av_tick 1 }
        vwait ::av_tick
    }
    set card [j x { foreach c_ $::av_card { j #as-is $c_ } }]
    list $::av_got [binary decode base64 [xsearch $card PHOTO BINVAL -get body]] \
        [xsearch $card NICKNAME -get body]
}

proc avatar_late_first {} {
    c.conn feed [discoinfo_result [xsearch [avatar_disco_info_iq] -get @id] \
        user@test.example.com {urn:xmpp:pep-vcard-conversion:0}]
    update idletasks
    set ::av_late ""
    set ::av_photo ""
    set ::av_undone 0
    c avatar publish -acc user@test.example.com -data first
    avatar_converting_server
}

test avatar-and-nick-together-where-the-photo-is-written-after-the-answer \
    {a picture and a nickname in one breath on a server that answers the publish and writes the PHOTO two reads of the card later (Openfire): the nickname waits for the new picture and keeps it} \
    {*}$avatar_ready_common \
    -body {
        avatar_late_first
        set ::av_late 2
        set out [avatar_late_pair second One]
        unset ::av_late
        set out
    } -result {{picture nick} second One}

test avatar-and-nick-together-where-the-photo-is-never-written \
    {on a server that says it writes the PHOTO and never does, a nickname set with a picture is held up a moment and goes out, and with the next picture it is not held up again} \
    {*}$avatar_ready_common \
    -body {
        avatar_late_first
        set ::av_late 1000
        set ::av_reads 0
        set out [list [avatar_late_pair second One] [expr {$::av_reads > 3}]]
        set ::av_reads 0
        lappend out [avatar_late_pair third Two] $::av_reads
        unset ::av_late
        set out
    } -result {{{picture nick} first One} 1 {{picture nick} first Two} 2}

test avatar-publish-that-fails-lets-the-nickname-go \
    {a nickname set while a picture's upload, or its taking away, is on its way waits for it, and goes out and is answered when that is refused, never answered, or cut off by the end of the stream} \
    {*}$avatar_ready_common \
    -body {
        set out {}
        set ::av_meta ""
        set done {apply {{what args} { lappend ::av_got $what }}}
        c iq configure -default-timeout 50 -offline-timeout 60
        foreach what {picture none} {
            foreach how {refused unanswered cut} {
                set ::av_got {}
                set ::av_undone 0
                c.conn clear
                if {$what eq "picture"} {
                    c avatar publish -acc user@test.example.com -data new -command [list {*}$done yes] -onerror [list {*}$done no]
                } else {
                    c avatar disable -command [list {*}$done yes] -onerror [list {*}$done no]
                }
                c vcard set_nick -nick $how -command [list {*}$done nick] -onerror [list {*}$done nonick]
                set sent [lsearch -all -inline -glob [c.conn get_written] *iq*]
                lappend out [llength $sent]
                c.conn clear
                switch $how {
                    refused { c.conn feed [j iq -type error -id [xsearch [lindex $sent 0] -get @id] { j error -type wait { j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas } }] }
                    cut { c iq live 0; c bus publish <Disconnect> }
                }
                set end [expr {[clock milliseconds] + 3000}]
                while {"nick" ni $::av_got && [clock milliseconds] < $end} {
                    after 5 { set ::av_tick 1 }
                    vwait ::av_tick
                    avatar_converting_server [list [j x]]
                }
                if {$how eq "cut"} { c iq live 1 }
                lappend out $::av_got
            }
        }
        set out
    } -result [lrepeat 6 1 {no nick}]

foreach {name when known resumed} {
    "" "" 1 0
    -after-a-resume ", the stream resumed since its features were told" 1 1
    -before-its-features-are-known ", which has not told its features yet" 0 0
} {
test avatar-and-nick-together-on-a-converting-server$name \
    "a picture changed, or taken away, and a nickname in one breath on a server that writes the PHOTO itself$when: both hold, and the picture before does not come back, not for a moment either" \
    {*}$avatar_ready_common \
    -body [string map [list KNOWN $known RESUMED $resumed] {
        set discoIq [avatar_disco_info_iq]
        if {KNOWN} {
            c.conn feed [discoinfo_result [xsearch $discoIq -get @id] \
                user@test.example.com {urn:xmpp:pep-vcard-conversion:0}]
        }
        update idletasks
        if {RESUMED} {
            c bus publish <Disconnect>
            c bus publish <Resumed>
            update
        }
        set out {}
        set ::av_got {}
        set ::av_undone 0
        set done {apply {{what args} { lappend ::av_got $what }}}
        c avatar publish -acc user@test.example.com -data first
        avatar_converting_server
        foreach {picture nick} {second One {} Two third Three} {
            c.conn clear
            set held $::av_card
            if {$picture ne ""} {
                c avatar publish -acc user@test.example.com -data $picture -command [list {*}$done picture]
            } else {
                c avatar disable -command [list {*}$done disabled]
            }
            c vcard set_nick -nick $nick -command [list {*}$done nick]
            avatar_converting_server $held
            set want [expr {$picture eq "" ? {} : [::sha1::sha1 -hex $picture]}]
            lappend out [expr {$::av_meta eq $want}] \
                [xsearch [j x { foreach c_ $::av_card { j #as-is $c_ } }] NICKNAME -get body]
        }
        list $out [lsort $::av_got] $::av_undone
    }] -result {{1 One 1 Two 1 Three} {disabled nick nick nick picture picture} 0}
}

# -- sizes: ints the schema promises, a cap, and bytes nobody names --------

proc pep_metadata_sized {from hash bytes width height} {
    j message -from $from {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:avatar:metadata {
                j item -id $hash {
                    j metadata -ns urn:xmpp:avatar:metadata {
                        j info -id $hash -type image/png -bytes $bytes \
                            -width $width -height $height
                    }
                }
            }
        }
    }
}

test avatar-metadata-sizes-that-are-not-integers-are-empty {an info whose bytes, width or height is not a size records no size, not a string the wire's int cannot carry} \
    {*}$avatar_common \
    -body {
        c.conn feed [pep_metadata_sized alice@example.com \
            [::sha1::sha1 -hex img] lots 1e3 -3]
        set m [c avatar metadata -jid alice@example.com]
        list [dict get $m bytes] [dict get $m width] [dict get $m height]
    } -result {{} {} {}}

test avatar-metadata-over-the-cap-is-ignored {an image announced larger than the cap is neither recorded nor fetched} \
    {*}$avatar_common \
    -body {
        c avatar visible -jid alice@example.com
        c.conn clear
        c.conn feed [pep_metadata_sized alice@example.com \
            [::sha1::sha1 -hex img] 99999999 64 64]
        list [c avatar metadata -jid alice@example.com] [avatar_data_requested]
    } -result {{} 0}

test avatar-data-over-the-cap-stores-nothing {a data answer past the cap is not decoded or stored, whatever the metadata claimed} \
    {*}$avatar_common \
    -body {
        set ::tacky_avatar::MaxBytes 16
        try {
            set big [string repeat x 64]
            set hash [::sha1::sha1 -hex $big]
            c avatar visible -jid alice@example.com
            c.conn clear
            c.conn feed [pep_metadata_sized alice@example.com $hash 8 64 64]
            set req [lindex [c.conn get_written] end]
            c.conn feed [j iq -type result -from alice@example.com -id [xsearch $req -get @id] {
                j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node urn:xmpp:avatar:data {
                        j item -id $hash {
                            j data -ns urn:xmpp:avatar:data -body [binary encode base64 $big]
                        }
                    }
                }
            }]
            c avatar data -hash $hash
        } finally {
            set ::tacky_avatar::MaxBytes 1048576
        }
    } -result {}

test avatar-vcard-photo-over-the-cap-stores-nothing {a vCard PHOTO past the cap is not stored} \
    {*}$avatar_common \
    -body {
        set ::tacky_avatar::MaxBytes 16
        try {
            c avatar OnVCardResult room@muc.example.com/nick \
                [vcard_result room@muc.example.com/nick [string repeat x 64]]
            c avatar metadata -jid room@muc.example.com/nick
        } finally {
            set ::tacky_avatar::MaxBytes 1048576
        }
    } -result {}

test avatar-vcard-photo-is-stored-under-its-hex-sha1 {a vCard PHOTO is stored under the same hex SHA-1 a PEP id would name it by} \
    {*}$avatar_common \
    -body {
        c avatar OnVCardResult room@muc.example.com/nick \
            [vcard_result room@muc.example.com/nick "legacybytes"]
        expr {[lindex [avatar_row room@muc.example.com/nick] 0] eq [::sha1::sha1 -hex legacybytes]}
    } -result 1

test avatar-bytes-no-jid-names-are-dropped {the bytes of an image go when the last JID naming it moves on or forgets it} \
    {*}$avatar_common \
    -body {
        avatar_seed alice@example.com aaaa -data one
        avatar_seed bob@example.com aaaa -data one
        avatar_seed alice@example.com bbbb -data two
        set shared [c avatar data -hash aaaa]
        c avatar Forget bob@example.com
        list $shared [c avatar data -hash aaaa] [c avatar data -hash bbbb]
    } -result {one {} two}

# XEP-0398: the disable path's vCard mirror.
test avatar-disable-clears-the-vcard-photo-when-the-server-does-not-convert \
    {a confirmed disable, with no pep-vcard-conversion on the account, publishes the vCard again without its PHOTO} \
    {*}$avatar_common \
    -body {
        c.conn clear
        c avatar disable
        c.conn feed [j iq -type result -id [xsearch [lindex [c.conn get_written] end] -get @id]]
        update idletasks
        set fetch [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $fetch -get @id] {
            j vCard -ns vcard-temp {
                j FN -body Me
                j PHOTO { j TYPE -body image/png; j BINVAL -body abcd }
            }
        }]
        update idletasks
        set set_ [lindex [c.conn get_written] end]
        list [xsearch $fetch -get @type] [xsearch $fetch vCard -get ns] \
            [xsearch $set_ -get @type] [xsearch $set_ vCard FN -get body] \
            [llength [xsearch $set_ vCard PHOTO]]
    } -result {get vcard-temp set Me 0}

test avatar-disable-leaves-the-vcard-when-the-server-converts \
    {a confirmed disable on an account with pep-vcard-conversion writes no vCard, it reads it again} \
    {*}$avatar_ready_common \
    -body {
        set discoIq [avatar_disco_info_iq]
        c.conn feed [discoinfo_result [xsearch $discoIq -get @id] \
            user@test.example.com {urn:xmpp:pep-vcard-conversion:0}]
        update idletasks
        c.conn clear
        c avatar disable
        c.conn feed [j iq -type result -id [xsearch [lindex [c.conn get_written] end] -get @id]]
        update idletasks
        lmap iq [c.conn get_written] {
            if {[xsearch $iq vCard -ns vcard-temp] eq ""} continue
            xsearch $iq -get @type
        }
    } -result get

# A shown contact with nothing cached has its node asked once (Probe): a
# contact offline since before the session gets no +notify push of its last
# metadata item (ejabberd 26.09), and had no picture at all.

# The metadata asks written, as the JIDs asked, in order.
proc probe_asks {} {
    set out {}
    foreach s [c.conn get_written] {
        if {[xsearch $s pubsub items -get @node] eq "urn:xmpp:avatar:metadata"} {
            lappend out [xsearch $s -get @to]
        }
    }
    return $out
}

# The last stanza written to $to that $script (an xsearch path test) matches.
proc probe_last {to node} {
    foreach s [lreverse [c.conn get_written]] {
        if {[xsearch $s -get @to] ne $to} continue
        if {$node eq "vcard"} {
            if {[xsearch $s vCard -ns vcard-temp] ne ""} { return $s }
        } elseif {[xsearch $s pubsub items -get @node] eq $node} {
            return $s
        }
    }
    error "nothing asked of $to for $node"
}

proc probe_meta_answer {from hash} {
    set req [probe_last $from urn:xmpp:avatar:metadata]
    c.conn feed [j iq -type result -from $from -id [xsearch $req -get @id] {
        j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:avatar:metadata {
                j item -id $hash {
                    j metadata -ns urn:xmpp:avatar:metadata {
                        j info -id $hash -type image/png -bytes 10 -width 64 -height 64
                    }
                }
            }
        }
    }]
}

proc probe_error {from node cond} {
    set req [probe_last $from $node]
    c.conn feed [j iq -type error -from $from -id [xsearch $req -get @id] {
        j error -type cancel {
            j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }
    }]
}

proc probe_data_answer {from data} {
    set req [probe_last $from urn:xmpp:avatar:data]
    c.conn feed [j iq -type result -from $from -id [xsearch $req -get @id] {
        j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:avatar:data {
                j item -id [::sha1::sha1 -hex $data] {
                    j data -ns urn:xmpp:avatar:data -body [binary encode base64 $data]
                }
            }
        }
    }]
}

test avatar-probe-offline-contact-gets-its-picture {a shown contact with nothing cached has its metadata node asked, and its picture arrives} \
    {*}$avatar_ready_common \
    -body {
        set img offline-image
        set hash [::sha1::sha1 -hex $img]
        c.conn clear
        avatar_watch
        c avatar visible -jid alice@example.com
        set asked [probe_asks]
        probe_meta_answer alice@example.com $hash
        probe_data_answer alice@example.com $img
        list $asked $::avatar_updates [c avatar data -hash $hash]
    } -result [list alice@example.com [list [list alice@example.com [::sha1::sha1 -hex offline-image]]] offline-image]

test avatar-probe-bytes-not-the-hash-are-dropped {a probed data answer whose SHA-1 is not the announced id stores nothing} \
    {*}$avatar_ready_common \
    -body {
        set hash [::sha1::sha1 -hex real-image]
        c.conn clear
        avatar_watch
        c avatar visible -jid alice@example.com
        probe_meta_answer alice@example.com $hash
        probe_data_answer alice@example.com forged-image
        list $::avatar_updates [c avatar HasBytes $hash]
    } -result {{} 0}

test avatar-probe-no-node-falls-back-to-vcard {a contact with no metadata node has its vCard asked, and its PHOTO arrives} \
    {*}$avatar_ready_common \
    -body {
        set img vcard-image
        c.conn clear
        avatar_watch
        c avatar visible -jid alice@example.com
        probe_error alice@example.com urn:xmpp:avatar:metadata item-not-found
        set req [probe_last alice@example.com vcard]
        set r [vcard_result alice@example.com $img]
        dict set r attrs id [xsearch $req -get @id]
        c.conn feed [j iq -type result -from alice@example.com -id [xsearch $req -get @id] {
            j vCard -ns vcard-temp {
                j PHOTO {
                    j TYPE -body image/png
                    j BINVAL -body [binary encode base64 -maxlen 0 $img]
                }
            }
        }]
        list $::avatar_updates [lindex [avatar_row alice@example.com] 2]
    } -result [list [list [list alice@example.com [::sha1::sha1 -hex vcard-image]]] vcard]

test avatar-probe-empty-metadata-falls-back-to-vcard {an empty metadata answer asks the vCard too} \
    {*}$avatar_ready_common \
    -body {
        c.conn clear
        c avatar visible -jid alice@example.com
        set req [probe_last alice@example.com urn:xmpp:avatar:metadata]
        c.conn feed [j iq -type result -from alice@example.com -id [xsearch $req -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:metadata
            }
        }]
        expr {[catch {probe_last alice@example.com vcard}] == 0}
    } -result 1

test avatar-probe-nothing-anywhere-is-not-asked-again {a contact with no avatar anywhere is asked once, however often it is shown, and not again after a reconnect} \
    {*}$avatar_ready_common \
    -body {
        c.conn clear
        avatar_watch
        c avatar visible -jid alice@example.com
        probe_error alice@example.com urn:xmpp:avatar:metadata item-not-found
        c.conn feed [j iq -type result -from alice@example.com \
            -id [xsearch [probe_last alice@example.com vcard] -get @id] {
                j vCard -ns vcard-temp
            }]
        c.conn clear
        c avatar invisible -jid alice@example.com
        c avatar visible -jid alice@example.com
        c avatar visible -jid alice@example.com
        c bus publish <Disconnect>
        c.conn fire_ready 0
        c avatar visible -jid alice@example.com
        list $::avatar_updates [probe_asks] [catch {probe_last alice@example.com vcard}] \
            [avatar_row alice@example.com]
    } -result {{} {} 1 {}}

test avatar-probe-bounded {a long list of shown contacts has at most three asks out, the waiting ones marked last going first} \
    {*}$avatar_ready_common \
    -body {
        for {set i 0} {$i < 10} {incr i} {
            c roster StoreItem [j item -jid p$i@example.com -subscription both]
        }
        c.conn clear
        for {set i 0} {$i < 10} {incr i} {
            c avatar visible -jid p$i@example.com
        }
        set first [probe_asks]
        # Of those waiting, p9 was marked last and goes first, but p5,
        # marked again now, before it.
        c avatar visible -jid p5@example.com
        set p1 [probe_last p1@example.com urn:xmpp:avatar:metadata]
        probe_error p0@example.com urn:xmpp:avatar:metadata item-not-found
        set vc [probe_last p0@example.com vcard]
        c.conn clear
        c.conn feed [j iq -type result -from p0@example.com -id [xsearch $vc -get @id] {
            j vCard -ns vcard-temp
        }]
        set next [probe_asks]
        c.conn clear
        c.conn feed [j iq -type error -from p1@example.com -id [xsearch $p1 -get @id] {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        c.conn feed [j iq -type result -from p1@example.com \
            -id [xsearch [probe_last p1@example.com vcard] -get @id] { j vCard -ns vcard-temp }]
        list $first $next [probe_asks]
    } -result {{p0@example.com p1@example.com p2@example.com} p5@example.com p9@example.com}

test avatar-probe-unshown-at-its-turn-is-dropped {a JID no longer shown when its turn comes is not asked, and is asked when shown again} \
    {*}$avatar_ready_common \
    -body {
        foreach who {p0 p1 p2 p3} {
            c roster StoreItem [j item -jid $who@example.com -subscription both]
        }
        c.conn clear
        foreach who {p0 p1 p2 p3} { c avatar visible -jid $who@example.com }
        c avatar invisible -jid p3@example.com
        probe_meta_answer p0@example.com [::sha1::sha1 -hex x]
        set after [probe_asks]
        c avatar visible -jid p3@example.com
        list $after [lindex [probe_asks] end]
    } -result {{p0@example.com p1@example.com p2@example.com} p3@example.com}

test avatar-probe-cache-hit-asks-nothing {a shown contact the cache holds is not asked} \
    {*}$avatar_ready_common \
    -body {
        avatar_seed alice@example.com abc123
        c.conn clear
        c avatar visible -jid alice@example.com
        list [probe_asks] [avatar_vcard_requested] [avatar_data_requested]
    } -result {{} 0 0}

test avatar-probe-held-hash-fetches-no-bytes {a probed hash whose bytes the cache holds for another JID is served without a data ask} \
    {*}$avatar_ready_common \
    -body {
        set hash [::sha1::sha1 -hex shared-image]
        c avatar Cache bob@example.com $hash shared-image image/png 12 64 64 pubsub
        c.conn clear
        avatar_watch
        c avatar visible -jid alice@example.com
        probe_meta_answer alice@example.com $hash
        list $::avatar_updates [avatar_data_requested]
    } -result [list [list [list alice@example.com [::sha1::sha1 -hex shared-image]]] 0]

test avatar-probe-skips-strangers-rooms-and-occupants {only contacts are asked: not a stranger, a room or an occupant} \
    {*}$avatar_ready_common \
    -body {
        c.conn clear
        c avatar visible -jid stranger@example.com
        c avatar visible -jid room@muc.example.com
        c avatar visible -jid room@muc.example.com/nick
        list [probe_asks] [avatar_vcard_requested]
    } -result {{} 0}

test avatar-probe-offline-waits-for-the-session {a mark while no session is up is asked once one comes} \
    {*}$avatar_ready_common \
    -body {
        c bus publish <Disconnect>
        c.conn fire_state disconnected
        c.conn clear
        c avatar visible -jid alice@example.com
        set before [probe_asks]
        c.conn fire_ready 0
        list $before [probe_asks]
    } -result {{} alice@example.com}

test avatar-probe-cut-by-a-disconnect-is-asked-again {an ask the connection dropped is asked on the next session, and its late answer is ignored} \
    {*}$avatar_ready_common \
    -body {
        c.conn clear
        c avatar visible -jid alice@example.com
        set old [probe_last alice@example.com urn:xmpp:avatar:metadata]
        c bus publish <Disconnect>
        c.conn clear
        c.conn fire_ready 0
        set again [probe_asks]
        # The old connection's error: no vCard asked for it.
        c.conn clear
        c.conn feed [j iq -type error -from alice@example.com -id [xsearch $old -get @id] {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        list $again [avatar_vcard_requested]
    } -result {alice@example.com 0}

test avatar-probe-notified-is-not-asked {a contact whose node told of its avatar this session is not asked} \
    {*}$avatar_ready_common \
    -body {
        c.conn feed [pep_metadata alice@example.com [::sha1::sha1 -hex img]]
        c avatar Forget alice@example.com
        c.conn clear
        c avatar visible -jid alice@example.com
        probe_asks
    } -result {}

test avatar-probe-marked-before-the-roster {a JID shown before the roster said it is a contact is asked once the roster is in} \
    {*}$avatar_ready_common \
    -body {
        c.conn clear
        c avatar visible -jid dave@example.com
        set before [probe_asks]
        c roster StoreItem [j item -jid dave@example.com -subscription both]
        c bus publish roster:<Changed> -action clear
        list $before [probe_asks]
    } -result {{} dave@example.com}
