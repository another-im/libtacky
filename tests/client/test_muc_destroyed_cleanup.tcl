# A destroyed room is left as a room we leave is (anotherim-js#95 follow-up):
# muc tells a destroy as <Destroyed> alone, with no <Left>, so every module
# that drops a room's state on muc <Left> drops it on <Destroyed> too
# (since 1.2.7): author, avatar, message, omemo, push, groupcall (a hidden
# call room's mucHidden:<Destroyed> as well) and captcha.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set dc_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

set ROOM room@muc.example.com

# The variable NAME of module MOD's instance, fully qualified.
proc dc_var {mod name} { lindex [c {*}$mod info vars $name] 0 }

# Joined to $ROOM as me (no bookmark), with an occupant x present.
proc dc_joined {} {
    c muc join -jid $::ROOM -nick me
    c.conn feed [j presence -from $::ROOM/x {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -affiliation member -role participant -jid x@example.com/r
        }
    }]
    c.conn feed [j presence -from $::ROOM/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -affiliation owner -role moderator
            j status -code 110
        }
    }]
}

# The room's <destroy/> presence for us, as another owner's destroy sends it.
proc dc_destroy {} {
    c.conn feed [j presence -from $::ROOM/me -type unavailable {
        j x -ns http://jabber.org/protocol/muc#user {
            j destroy
            j item -affiliation none -role none
        }
    }]
}

test muc-destroyed-cleanup-joined-state-in-the-modules \
    {a destroy of a room we are in drops its state in omemo (Rooms), message (JoinHistory, RoomWalkQueue) and avatar (parked vCard hashes) as a <Left> does} -constraints omemoBuilt \
    {*}$dc_common \
    -body {
        dc_joined
        set om [lindex [c.omemo.roomplan info vars Rooms] 0]
        dict set $om $ROOM {}
        set jh [lindex [c message stamps info vars JoinHistory] 0]
        dict set $jh $ROOM 1
        set wq [dc_var {message roomwalks} RoomWalkQueue]
        dict set $wq $ROOM?join 1
        set pv [dc_var avatar PendingVCardHash]
        dict set $pv $ROOM/x h1
        set before [list [dict exists [set $om] $ROOM] [dict exists [set $jh] $ROOM] \
            [dict exists [set $wq] $ROOM?join] [dict exists [set $pv] $ROOM/x]]
        dc_destroy
        list $before [c muc is_joined -jid $ROOM] [dict exists [set $om] $ROOM] \
            [dict exists [set $jh] $ROOM] [dict exists [set $wq] $ROOM?join] \
            [dict exists [set $pv] $ROOM/x]
    } -result {{1 1 1 1} 0 0 0 0 0}

test muc-destroyed-cleanup-author-presence-only-occupants \
    {author forgets the occupants it knew from the room's presence alone} \
    {*}$dc_common \
    -body {
        dc_joined
        set po [dc_var author PresenceOnly]
        dict set $po $ROOM?join $ROOM/x 1
        set before [dict size [dict get [set $po] $ROOM?join]]
        dc_destroy
        list $before [expr {[dict exists [set $po] $ROOM?join]
            ? [dict size [dict get [set $po] $ROOM?join]] : 0}]
    } -result {1 0}

test muc-destroyed-cleanup-push-recomputes-the-muted-rooms \
    {push recomputes the muted rooms it registered, as on <Left>} \
    {*}$dc_common \
    -body {
        dc_joined
        set mt [dc_var push MuteTimer]
        catch {after cancel [set $mt]}
        set $mt ""
        dc_destroy
        set armed [expr {[set $mt] ne ""}]
        catch {after cancel [set $mt]}
        set $mt ""
        set armed
    } -result 1

test muc-destroyed-cleanup-groupcall-call-room \
    {a group call's room destroyed (mucHidden:<Destroyed>) ends the call's room state as its <Left> does; a chat room's (muc:<Destroyed>) too} \
    {*}$dc_common \
    -body {
        set mj [dc_var groupcall Muji]
        set ${mj}($ROOM) {}
        set ${mj}(chat@muc.example.com) {}
        c bus publish mucHidden:<Destroyed> -jid $ROOM -altRoom "" -reason ""
        c bus publish muc:<Destroyed> -jid chat@muc.example.com -altRoom "" -reason ""
        list [info exists ${mj}($ROOM)] [info exists ${mj}(chat@muc.example.com)]
    } -result {0 0}

test muc-destroyed-cleanup-captcha-stops-the-proof-of-work \
    {a room destroyed while its join's challenge is being solved stops the solving, as <Left> does} \
    {*}$dc_common \
    -body {
        set p [dc_var captcha Pending]
        set ${p}(c1) [dict create from $ROOM solve ""]
        set ${p}(c2) [dict create from other@muc.example.com solve ""]
        c bus publish muc:<Destroyed> -jid $ROOM -altRoom "" -reason ""
        lsort [array names $p]
    } -result {c2}

cleanupTests
