# Anonymous accounts (tacky/xmpp/account/account.tcl's "Anonymous
# accounts", since 1.3.0-rc1; the guests of 2026-11-23): `account add -acc
# DOMAIN -anonymous 1 -nick N` keeps its row in memory only, builds a client
# over a temporary store that signs in with SASL ANONYMOUS, tells the JID
# the server assigned with account <Ready>, joins rooms under the nick,
# reads nothing of an account that has nothing (roster, bookmarks, archive,
# OMEMO, push), and `account remove` forgets all of it.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

proc the_backend {} { return [info object namespace ::tacky]::backend }
proc store_of_accounts {} { return [[the_backend] account cget -store] }

# The events captured for EVENT of MODULE, each as its args dict.
proc captured {module event} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq $module && [lindex $e 1] eq $event} {
            lappend out [lrange $e 2 end]
        }
    }
    return $out
}

# The namespaces of the payloads the account's conn wrote.
proc written_ns {client} {
    set out {}
    foreach st [$client.conn get_written] {
        foreach c [dict get $st children] {
            lappend out [dict get $c ns]
            foreach cc [dict get $c children] { lappend out [dict get $cc ns] }
        }
    }
    return [lsort -unique $out]
}

set guest_env [tacky_env -mock conn -capture-emit 1]

# Added and enabled, the server's bind (a random localpart) and ready fired.
proc guest_up {{jid 4f2a9c@example.com/r1}} {
    tacky account add -acc example.com -anonymous 1 -nick Guest
    tacky account enable -acc example.com
    set c [tacky client example.com]
    $c.conn configure -bound-jid $jid
    $c.conn fire_bound
    $c.conn fire_ready 0
    return $c
}

test anonymous-add-is-listed-and-kept-in-memory {an anonymous add is listed and answered by get (anonymous 1, the nick, no password) under its domain, announced with <Added>, and makes no row in accounts.db} \
    {*}$guest_env -body {
        tacky account add -acc Example.COM -anonymous 1 -nick Guest
        set row [tacky account get -acc example.com]
        list [tacky account list] [tacky account exists -acc example.com] \
            [dict get $row anonymous] [dict get $row guest] [dict get $row nick] [dict get $row password] [dict get $row enabled] \
            [tacky account get -acc example.com -field nick] \
            [captured account <Added>] [[store_of_accounts] account_find example.com]
    } -result {example.com 1 1 1 Guest {} 0 Guest {{-acc example.com}} {}}

test anonymous-add-refuses-what-it-cannot-be {an anonymous add needs a domain and a nick and takes no credential; -nick on an account that is not anonymous is refused; nothing is left behind by a refusal} \
    {*}$guest_env -body {
        set out {}
        foreach args {
            {-acc example.com -anonymous 1}
            {-acc example.com -anonymous 1 -nick " "}
            {-acc user@example.com -anonymous 1 -nick Guest}
            {-acc example.com -anonymous 1 -nick Guest -password secret}
            {-acc example.com -anonymous 1 -nick Guest -token t}
            {-acc example.com -anonymous 1 -nick Guest -sasl2 0}
            {-acc user@example.com -password pw -nick Guest}
        } {
            set failed [catch {tacky account add {*}$args} msg]
            set colon [string first : $msg]
            lappend out $failed [expr {$colon < 0 ? $msg : [string range $msg 0 $colon]}]
        }
        lappend out [tacky account list]
    } -result {1 {-nick is required:} 1 {Invalid nick:} 1 {Invalid domain:} 1 {Invalid field:} 1 {Invalid field:} 1 {Invalid field:} 1 {-nick is an anonymous account's (-anonymous 1)} {}}

test anonymous-enable-signs-in-anonymously-on-a-throwaway-store {the client of an anonymous account signs in with -anonymous 1 and no username or password, its store a temporary file of its own deleted with it, and its JID the domain until the server binds one} \
    {*}$guest_env -body {
        tacky account add -acc example.com -anonymous 1 -nick Guest
        tacky account enable -acc example.com
        set c [tacky client example.com]
        list [$c.conn cget -anonymous] [$c.conn cget -username] [$c.conn cget -password] \
            [$c cget -store-throwaway] [file exists [$c cget -store-path]] [$c cget -jid] \
            [$c anonymous] [tacky account list -enabled 1] [captured account <Enabled>]
    } -result {1 {} {} 1 1 example.com 1 example.com {{-acc example.com}}}

test anonymous-ready-tells-the-assigned-jid {at the server's bind, account <Ready> carries the JID it assigned, full and bare, with the nick, and every event keeps the domain as -acc} \
    {*}$guest_env -body {
        set c [guest_up]
        set ready [captured account <Ready>]
        set accs [lsort -unique [lmap e $::_emitted {
            if {![dict exists [lrange $e 2 end] -acc]} continue
            dict get [lrange $e 2 end] -acc
        }]]
        list $ready [$c cget -jid] $accs
    } -result {{{-acc example.com -jid 4f2a9c@example.com -full 4f2a9c@example.com/r1 -nick Guest -guest 1}} 4f2a9c@example.com/r1 example.com}

test anonymous-session-reads-and-publishes-nothing-of-the-account {a ready anonymous session asks for no roster, no bookmarks, no archive of the account and no read positions, registers no push, publishes nothing to its PEP but its OMEMO device list and bundle (since 1.3.0, the OM round: a MUX channel is always encrypted), and its OMEMO is off for every chat but a MUX channel} \
    {*}$guest_env -body {
        set c [guest_up]
        update
        set ns [written_ns $c]
        set bad {}
        foreach n {jabber:iq:roster urn:xmpp:bookmarks:1 storage:bookmarks jabber:iq:private urn:xmpp:mam:2
                   urn:xmpp:push:0 urn:xmpp:mds:displayed:0} {
            if {$n in $ns} { lappend bad $n }
        }
        set published {}
        foreach st [$c.conn get_written] {
            foreach node [xsearch $st pubsub publish -gather @node] {
                if {![string match urn:xmpp:omemo:2:* $node] && ![string match eu.siacs.conversations.axolotl.* $node]} {
                    lappend published $node
                }
            }
        }
        $c mux KeepChannel team.dev@mux.example.com [dict create room team@mux.example.com kind text]
        $c mux KeepChannel team@mux.example.com [dict create room team@mux.example.com kind text] none
        list $bad $published [$c omemo IsEnabled friend@example.org] [$c omemo IsEnabled room@conference.example.com] \
            [$c omemo IsEnabled team.dev@mux.example.com] [$c omemo IsEnabled team@mux.example.com]
    } -result {{} {} 0 0 1 0}

test anonymous-room-joins-take-the-nick {a muc join that names no nick goes in under the anonymous account's, one that names a nick under that; setting the nick moves the next join} \
    {*}$guest_env -body {
        set c [guest_up]
        $c.conn clear
        tacky muc join -acc example.com -jid lobby@conference.example.com
        tacky muc join -acc example.com -jid other@conference.example.com -nick Named
        tacky account set -acc example.com -nick Second
        tacky muc join -acc example.com -jid third@conference.example.com
        set tos {}
        foreach st [$c.conn get_written] {
            if {[dict get $st tag] eq "presence" && [dict exists $st attrs to]} {
                lappend tos [dict get $st attrs to]
            }
        }
        list [lsearch -all -inline -glob $tos *@conference.example.com/*] [tacky account get -acc example.com -field nick]
    } -result {{lobby@conference.example.com/Guest other@conference.example.com/Named third@conference.example.com/Second} Second}

test anonymous-remove-forgets-everything {account remove (a guest's logout) closes the session, deletes the temporary store and forgets the account: not listed, not answered, <Removed>; a new add starts afresh} \
    {*}$guest_env -body {
        set c [guest_up]
        set path [$c cget -store-path]
        tacky account remove -acc example.com
        set r [list [file exists $path] [tacky account list] [tacky account exists -acc example.com] \
            [info commands $c] [captured account <Removed>]]
        tacky account add -acc example.com -anonymous 1 -nick Again
        lappend r [tacky account get -acc example.com -field enabled] [tacky account get -acc example.com -field nick]
    } -result {0 {} 0 {} {{-acc example.com}} 0 Again}

test anonymous-beside-a-stored-account {an anonymous account on a domain where a stored account lives is listed beside it and leaves its row alone; the stored account's own events keep its JID} \
    {*}$guest_env -body {
        tacky account add -acc user@example.com -password pw
        tacky account add -acc example.com -anonymous 1 -nick Guest
        set before [tacky account get -acc user@example.com]
        set listed [lsort [tacky account list]]
        tacky account remove -acc example.com
        list $listed [dict get $before anonymous] [dict get $before nick] \
            [tacky account list] [expr {[[store_of_accounts] account_find user@example.com] ne ""}]
    } -result {{example.com user@example.com} 0 {} user@example.com 1}

# The <guest/> a join carries, as "1" or "0", for every MUX join and MUC
# join stanza the account's conn wrote, in order.
proc guest_marks {client} {
    set out {}
    foreach st [$client.conn get_written] {
        set kids [dict get $st children]
        if {[dict get $st tag] eq "iq"} {
            set kid [lindex $kids 0]
            if {[dict get $kid tag] ne "join"} continue
            set kids [dict get $kid children]
        } elseif {[dict get $st tag] ne "presence" || ![dict exists $st attrs to]} {
            continue
        }
        set g 0
        foreach k $kids {
            if {[dict get $k tag] eq "guest" && [dict get $k ns] eq "https://ns.another.im/mux/0"} { set g 1 }
        }
        lappend out "[dict get $st tag]:$g"
    }
    return $out
}

test anonymous-joins-carry-guest {an anonymous account's MUX join, voice join and MUC join each carry MUX's <guest/> (mux-0.md 8.1); a stored account's carry none} \
    {*}$guest_env -body {
        set out {}
        set c [guest_up]
        tacky account add -acc user@example.com -password pw
        tacky account enable -acc user@example.com
        set u [tacky client user@example.com]
        $u.conn configure -bound-jid user@example.com/r
        $u.conn fire_bound
        $u.conn fire_ready 0
        foreach {acc cl} [list example.com $c user@example.com $u] {
            $cl.conn clear
            tacky mux join -acc $acc -room team@mux.example.com -nick N
            tacky muc join -acc $acc -jid lobby@conference.example.com -nick N
            set voice [$cl muxvoice JoinPayload]
            lappend out [guest_marks $cl] [lmap k [dict get $voice children] {
                expr {"[dict get $k ns] [dict get $k tag]" eq "https://ns.another.im/mux/0 guest" ? "voice:1" : "voice:?"}
            }]
        }
        set out
    } -result {{iq:1 presence:1} voice:1 {iq:0 presence:0} {}}

test anonymous-host-writes-are-refused {what a host may call that would publish or register a guest at the server is refused with errorcode {TACKY ANONYMOUS} and writes nothing: push set_target and set_public_target, vcard set_nick, avatar publish, nick publish; chat mutes stay on the device, and any PEP publish is refused not-allowed; a stored account's push set_target goes out} \
    {*}$guest_env -body {
        set c [guest_up]
        update
        $c.conn clear
        set out {}
        foreach call {
            {push set_target -serviceJid push.example.com -node n1}
            {push set_public_target -serviceJid push.example.com -node n1}
            {vcard set_nick -nick Guest}
            {avatar publish -data abc}
            {nick publish -nick Guest}
        } {
            catch {$c {*}$call} msg opts
            lappend out [dict getdef $opts -errorcode ""]
        }
        tacky chats mute -acc example.com -jid bob@example.com
        set ::anon_pub ""
        $c pubsub publishItem urn:example:node [j item] {} {apply {{st} { set ::anon_pub [xsearch $st -get @type] }}}
        update
        lappend out [llength [$c.conn get_written]] $::anon_pub
        tacky account add -acc user@example.com -password pw
        tacky account enable -acc user@example.com
        set u [tacky client user@example.com]
        $u.conn configure -bound-jid user@example.com/r
        $u.conn fire_bound
        $u.conn fire_ready 0
        lappend out [catch {$u push set_target -serviceJid push.example.com -node n1}]
    } -result {{TACKY ANONYMOUS} {TACKY ANONYMOUS} {TACKY ANONYMOUS} {TACKY ANONYMOUS} {TACKY ANONYMOUS} 0 error 0}

test anonymous-remove-deletes-its-downloads {account remove of an anonymous account deletes the downloaded files of the attachments in its history (and nothing else in the directory), unless another account of the installation still holds the file} \
    {*}$guest_env -body {
        set c [guest_up]
        set urls {https://up.example.com/a/one.jpg https://up.example.com/a/two.jpg}
        set i 0
        foreach url $urls {
            $c.conn feed [j message -type chat -from friend@example.org/pc -to 4f2a9c@example.com/r1 -id m[incr i] {
                j body -body $url
                j x -ns jabber:x:oob { j url -body $url }
            }]
        }
        update
        set files {}
        foreach url $urls {
            set f [$c file AttachPath $url]
            file mkdir [file dirname $f]
            close [open $f w]
            lappend files $f
        }
        set keep [file join [file dirname [lindex $files 0]] unrelated.bin]
        close [open $keep w]
        # Another account still holds the second file.
        set twoHash [$c file UrlHash [$c file SourceKey [lindex $urls 1] ""]]
        rename [the_backend] ::anon_backend_real
        proc [the_backend] {args} {
            if {[lindex $args 0] eq "attachKeyRows" && [lindex $args 1] eq $::anon_two} {
                return [list someone@example.com {iv key}]
            }
            ::anon_backend_real {*}$args
        }
        set ::anon_two $twoHash
        set lists [llength [$c message messagestore attachmentLists]]
        try {
            tacky account remove -acc example.com
        } finally {
            rename [the_backend] {}
            rename ::anon_backend_real [the_backend]
        }
        set r [list $lists [file exists [lindex $files 0]] [file exists [lindex $files 1]] [file exists $keep]]
        foreach f [concat $files [list $keep]] { file delete -- $f }
        set r
    } -result {2 0 1 1}

test anonymous-fresh-session-rejoins {a guest the server could not resume comes back under a new JID at a fresh bind: account <Ready> tells it, the MUC room it was in is joined again under its nick, and a MUX room it entered by link is joined natively again with the same token, then its lobby; a module's own -acc never replaces the domain as the event's account} \
    {*}$guest_env -body {
        set c [guest_up 1111111111111111@example.com/r1]
        # In a plain MUC room.
        tacky muc join -acc example.com -jid plain@conference.example.com
        $c.conn feed [j presence -from plain@conference.example.com/Guest -to 1111111111111111@example.com/r1 {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation none
                j status -code 110
            }
        }]
        # A MUX room by link: the native join with the token.
        $c mux JoinByLink team@mux.example.com Tok123 Guest "" ""
        set iq [lindex [$c.conn get_written] end]
        $c.conn feed [j iq -type result -from team@mux.example.com -to 1111111111111111@example.com/r1 \
            -id [dict get $iq attrs id] {
            j joined -ns https://ns.another.im/mux/0 { j nick -ns http://jabber.org/protocol/nick -body Guest }
        }]
        update
        # Then its lobby, as a MUC room.
        $c.conn feed [j presence -from team@mux.example.com/Guest -to 1111111111111111@example.com/r1 {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation none
                j status -code 110
            }
        }]
        update
        set joinedAcc [lmap e [captured mux <Joined>] { dict get $e -acc }]
        $c.conn clear
        set ::_emitted {}
        # The resume failed: a fresh bind under another JID.
        $c.conn configure -bound-jid 2222222222222222@example.com/r2
        $c.conn fire_bound
        $c.conn fire_ready 0
        for {set i 0} {$i < 10} {incr i} { update }
        set out {}
        foreach st [$c.conn get_written] {
            if {[dict get $st tag] eq "presence" && [dict exists $st attrs to]
                    && [string match *conference* [dict get $st attrs to]]} {
                lappend out "presence [dict get $st attrs to]"
            }
            if {[dict get $st tag] eq "iq"} {
                set k [lindex [dict get $st children] 0]
                if {[dict get $k tag] eq "join" && [dict get $k ns] eq "https://ns.another.im/mux/0"} {
                    lappend out "join [dict get $st attrs to] [xsearch $k token -get body]"
                }
            }
        }
        list $joinedAcc [lmap e [captured account <Ready>] { dict get $e -jid }] [lsort $out]
    } -result {example.com 2222222222222222@example.com {{join team@mux.example.com Tok123} {presence plain@conference.example.com/Guest}}}

# anotherim-js#172: the web build's sqlite3 has no codec and refuses any
# key. A guest's throwaway store opens unkeyed there (tacky_throwaway_key),
# so the guest starts and signs in; a keyed store is still refused.
test anonymous-starts-where-the-build-has-no-codec {with the sqlite3 package's codec absent (HasCodec forced false), an anonymous account's client is built on an unkeyed throwaway store, signs in anonymously and is ready at the bind; a store asked for under a key is still refused} \
    {*}[tacky_env -mock conn -capture-emit 1 -extra-setup {
        rename ::tacky::core::storage::HasCodec ::tacky::core::storage::HasCodec_real
        proc ::tacky::core::storage::HasCodec {db} { return 0 }
    } -extra-cleanup {
        rename ::tacky::core::storage::HasCodec {}
        rename ::tacky::core::storage::HasCodec_real ::tacky::core::storage::HasCodec
        file delete -- [file join [::tcltest::temporaryDirectory] isb-keyed.aps]
    }] -body {
        set c [guest_up]
        set f [open [$c cget -store-path] rb]
        set hdr [read $f 15]
        close $f
        set keyed [catch {tacky_store keyedprobe -path [file join [::tcltest::temporaryDirectory] isb-keyed.aps] \
            -rawkey [string repeat x 32]} kmsg]
        list [$c cget -rawkey] [$c cget -store-throwaway] [$c.conn cget -anonymous] $hdr \
            [llength [captured account <Ready>]] $keyed [string match {*no SQLCipher*} $kmsg]
    } -result {{} 1 1 {SQLite format 3} 1 1 1}

test anonymous-store-is-keyed-where-the-build-has-the-codec {with the codec present (the native builds), an anonymous account's throwaway store is keyed with 32 random bytes} \
    {*}$guest_env -body {
        set c [guest_up]
        string length [$c cget -rawkey]
    } -result 32

cleanupTests
