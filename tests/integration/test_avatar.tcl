# Backported from legacy-tacky/tests/tacky_integration/test_avatar.tcl on
# 2026-09-18. The one change: `tacky_init` in setup became `server_tacky`,
# which makes the front end transient and hands it the test server's
# certificate (`-tls-ca $::env(SPOOF_SSL_CERT)`); without it no connection
# completes against the launcher's self-signed server. `tacky avatar
# publish/disable/data/metadata/visible`, `avatar <Update>`, `tacky roster
# subscribe/approve` and `presence <Changed>` are unchanged in this tree, so
# every test body is as it was.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require base64
package require sha1

namespace eval ::test::avatar_int {

    variable HOST "example.local"
    variable PORT $::test::server::PORT
    variable TIMEOUT 10000

    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

    # 1x1 transparent PNG pixel (~68 bytes). publish is passthrough: the bytes
    # are stored and sent verbatim, so the on-wire hash is over these bytes.
    variable SAMPLE_PNG_B64 "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/PchI7wAAAABJRU5ErkJggg=="
    variable SAMPLE_PNG_RAW [::base64::decode $SAMPLE_PNG_B64]
    variable SAMPLE_PNG_HASH [::sha1::sha1 -hex $SAMPLE_PNG_RAW]

    # Helper: awaitEvent
    #
    # Registers a tacky listener with filters, runs a script, waits for the
    # event via wait_var. Returns the event args list.
    #
    # Usage:
    #   awaitEvent module <Event> ?-field value ...? script

    proc awaitEvent {args} {
        variable TIMEOUT
        set script [lindex $args end]
        set listenerArgs [lrange $args 0 end-1]

        set var [namespace current]::_await_[incr [namespace current]::_awaitCounter]
        set $var ""

        set tag [tacky listen {*}$listenerArgs [list apply {{var argsL} {
            set $var $argsL
        }} $var]]

        uplevel 1 $script

        try {
            wait_var $var $TIMEOUT
        } on error {msg} {
            tacky unlisten $tag
            error "awaitEvent timeout waiting for [lrange $listenerArgs 0 1]: $msg"
        }

        tacky unlisten $tag
        return [set $var]
    }

    variable _awaitCounter 0

    proc publishAndWait {script} {
        set pubVar [namespace current]::_pubDone
        set $pubVar 0
        uplevel 1 $script
        wait_var $pubVar 5000
    }

    # Romeo's link, when it goes through one that can be cut.
    variable proxy ""
    proc setup {{proxied 0}} {
        variable proxy
        variable ROMEO
        variable JULIET
        variable HOST

        server_tacky
        set port {}
        if {$proxied} {
            set proxy [TcpProxy [namespace current]::link [server_address] $::test::server::PORT]
            set port [list -port [$proxy port]]
        }
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo {*}$port
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet

        # Read as the session begins: many cuts in a row climb the schedule.
        if {$proxied} { [tacky client $ROMEO] conn configure -backoff {50 100 200 400} }

        # Armed before the accounts connect. From the second test on the
        # subscription already exists on the server, and the contact's
        # presence then comes with the initial probe, ahead of the
        # subscribe/approve below; ejabberd sends nothing for the redundant
        # approve, so a wait armed after it would never be met.
        set seen [expect_events {
            {presence <Changed> -acc romeo@example.local -jid juliet@example.local}
            {presence <Changed> -acc juliet@example.local -jid romeo@example.local}
        }]
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {conn <State> -acc juliet@example.local -state connected}
        }
        server_befriend $ROMEO $JULIET
        wait_expected $seen
        tacky avatar visible -acc $JULIET -jid $ROMEO
    }

    proc cleanup {} {
        variable ROMEO
        variable TIMEOUT

        catch {
            set var [namespace current]::_disableDone
            set $var 0
            tacky avatar disable -acc $ROMEO -command [list apply {{var result} {
                set $var 1
            }} $var]
            wait_var $var $TIMEOUT
        }

        catch {tacky destroy}
        variable proxy
        catch {$proxy destroy}
        set proxy ""
    }

    set common {
        -constraints withServer
        -setup { ::test::avatar_int::setup }
        -cleanup { ::test::avatar_int::cleanup }
    }

    # --- Romeo publishes, Juliet receives notification ---

    test avatar-int-publish "Romeo publishes avatar, Juliet receives Update with correct hash" {*}$common -body {
        variable SAMPLE_PNG_RAW
        variable SAMPLE_PNG_HASH
        variable ROMEO
        variable JULIET

        set eventArgs [awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO {
            set pubVar [namespace current]::_pubDone
            set $pubVar 0
            tacky avatar publish -acc $ROMEO -data $SAMPLE_PNG_RAW -type image/png \
                -command [list apply {{var result} {
                    set $var 1
                }} $pubVar]
            wait_var $pubVar 5000
        }]

        set hash [dict get $eventArgs -hash]
        expr {$hash eq $SAMPLE_PNG_HASH}
    } -result 1

    # --- Juliet can fetch the actual image data ---

    test avatar-int-fetch-data "Juliet retrieves avatar data matching what Romeo published" {*}$common -body {
        variable SAMPLE_PNG_RAW
        variable SAMPLE_PNG_HASH
        variable ROMEO
        variable JULIET

        awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO {
            set pubVar [namespace current]::_pubDone
            set $pubVar 0
            tacky avatar publish -acc $ROMEO -data $SAMPLE_PNG_RAW -type image/png \
                -command [list apply {{var result} {
                    set $var 1
                }} $pubVar]
            wait_var $pubVar 5000
        }

        set data [tacky avatar data -acc $JULIET -hash $SAMPLE_PNG_HASH]
        expr {$data eq $SAMPLE_PNG_RAW}
    } -result 1

    # --- Juliet has correct metadata ---

    test avatar-int-metadata "Juliet has correct avatar metadata for Romeo" {*}$common -body {
        variable SAMPLE_PNG_RAW
        variable SAMPLE_PNG_HASH
        variable ROMEO
        variable JULIET

        awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO {
            set pubVar [namespace current]::_pubDone
            set $pubVar 0
            tacky avatar publish -acc $ROMEO -data $SAMPLE_PNG_RAW -type image/png \
                -width 128 -height 128 \
                -command [list apply {{var result} {
                    set $var 1
                }} $pubVar]
            wait_var $pubVar 5000
        }

        # Passthrough advertises the caller-supplied type/width/height in <info>.
        # The same image's metadata from an earlier test (no dimensions) may
        # be the <Update> that came first (a loaded MongooseIM rig, once):
        # this item's is waited for, a few seconds at most.
        set meta [tacky avatar metadata -acc $JULIET -jid $ROMEO]
        for {set i 0} {$i < 50 && [dict get $meta width] != 128} {incr i} {
            after 100; update
            set meta [tacky avatar metadata -acc $JULIET -jid $ROMEO]
        }
        list [expr {[dict get $meta hash] eq $SAMPLE_PNG_HASH}] \
            [dict get $meta type] \
            [expr {[dict get $meta bytes] > 0}] \
            [dict get $meta width] [dict get $meta height]
    } -result {1 image/png 1 128 128}

    # --- Two renditions: the PNG survives on the data node (PA2 H1) ---

    # The data node's item $id of $jid's avatar as $acc reads it: its bytes,
    # or "" when the node does not hold it.
    proc dataItem {acc jid id} {
        variable TIMEOUT
        set var [namespace current]::_item_[incr [namespace current]::_awaitCounter]
        set $var ""
        [tacky client $acc] iq request -type get -to $jid -payload \
            [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:data { j item -id $id }
            }] -command [list apply {{var stanza} { set $var $stanza }} $var]
        wait_var $var $TIMEOUT
        set stanza [set $var]
        if {[xsearch $stanza -get @type] ne "result"} { return "" }
        set b64 [xsearch $stanza pubsub items item data -get body]
        if {$b64 eq ""} { return "" }
        ::base64::decode $b64
    }

    # The ids of the <info/>s of $jid's avatar metadata as $acc reads it.
    proc metadataIds {acc jid} {
        variable TIMEOUT
        set var [namespace current]::_meta_[incr [namespace current]::_awaitCounter]
        set $var ""
        [tacky client $acc] iq request -type get -to $jid -payload \
            [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:metadata -max_items 1
            }] -command [list apply {{var stanza} { set $var $stanza }} $var]
        wait_var $var $TIMEOUT
        xsearch [set $var] pubsub items item metadata info -gather @id
    }

    # ejabberd's PEP nodes keep one item by default (node_pep max_items 1),
    # and the rig forces it for the avatar nodes (force_node_config, as
    # ejabberd's example configuration does): the JPEG's data item,
    # published after the PNG, evicted the PNG the metadata names, and
    # juliet never had the avatar. Now the PNG goes out last and survives,
    # and the metadata lists only what the node holds: both on Prosody, the
    # PNG alone where the server keeps one.
    test avatar-int-jpeg-with-its-png "Romeo publishes a JPEG with its PNG; Juliet gets the PNG, and every rendition the metadata lists is in the data node" {*}$common -body {
        variable SAMPLE_PNG_RAW
        variable SAMPLE_PNG_HASH
        variable ROMEO
        variable JULIET

        set jpeg "\xff\xd8\xff\xe0\x00\x10JFIF\x00[string repeat \x07 64]\xff\xd9"
        set eventArgs [awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO {
            set pubVar [namespace current]::_pubDone
            set $pubVar 0
            set ::test::avatar_int::pubResult ""
            tacky avatar publish -acc $ROMEO -data $jpeg -type image/jpeg -png $SAMPLE_PNG_RAW \
                -width 1 -height 1 \
                -command [list apply {{var result} { set $var 1 }} $pubVar] \
                -onerror [list apply {{var m} { set ::test::avatar_int::pubResult $m; set $var 1 }} $pubVar]
            wait_var $pubVar 5000
        }]
        set ids [metadataIds $JULIET $ROMEO]
        set missing {}
        foreach id $ids {
            if {[dataItem $JULIET $ROMEO $id] eq ""} { lappend missing $id }
        }
        list $::test::avatar_int::pubResult \
            [expr {[dict get $eventArgs -hash] eq $SAMPLE_PNG_HASH}] \
            [expr {[tacky avatar data -acc $JULIET -hash $SAMPLE_PNG_HASH] eq $SAMPLE_PNG_RAW}] \
            [expr {[lindex $ids 0] eq $SAMPLE_PNG_HASH}] \
            [expr {[dataItem $JULIET $ROMEO $SAMPLE_PNG_HASH] eq $SAMPLE_PNG_RAW}] $missing
    } -result {{} 1 1 1 1 {}}

    # --- Fresh-startup: Juliet loads Romeo's pre-existing avatar on connect ---

    test avatar-int-fresh-startup "Juliet loads Romeo's pre-existing avatar via initial PEP push on a fresh connect" {*}$common -body {
        variable SAMPLE_PNG_RAW
        variable SAMPLE_PNG_HASH
        variable ROMEO
        variable JULIET

        # Juliet goes offline (simulate app shutdown).
        awaitEvent conn <State> -acc $JULIET -state disconnected {
            tacky account disable -acc $JULIET
        }

        # Romeo publishes an avatar while Juliet is offline, so Juliet never
        # sees a live notification and has nothing cached.
        set pubVar [namespace current]::_pubDone
        set $pubVar 0
        tacky avatar publish -acc $ROMEO -data $SAMPLE_PNG_RAW -type image/png \
            -command [list apply {{var result} {
                set $var 1
            }} $pubVar]
        wait_var $pubVar 5000

        # Juliet starts fresh: reconnect, mark Romeo visible, and expect the
        # avatar to arrive via the server's initial PEP push.
        set eventArgs [awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO {
            tacky account enable -acc $JULIET
            wait_events {
                {conn <State> -acc juliet@example.local -state connected}
            }
            tacky avatar visible -acc $JULIET -jid $ROMEO
        }]

        set hash [dict get $eventArgs -hash]
        expr {$hash eq $SAMPLE_PNG_HASH}
    } -result 1

    # --- Reconnect: visibility set once (as the GUI does) survives a reconnect ---

    test avatar-int-reconnect-visibility "Avatar still fetched after a reconnect without re-marking visible" {*}$common -body {
        variable SAMPLE_PNG_RAW
        variable SAMPLE_PNG_HASH
        variable ROMEO
        variable JULIET

        # setup already marked Romeo visible for Juliet, once. The GUI never
        # re-marks visibility across a reconnect, so model that: bounce Juliet's
        # connection without calling `avatar visible` again.
        awaitEvent conn <State> -acc $JULIET -state disconnected {
            tacky account disable -acc $JULIET
        }
        tacky account enable -acc $JULIET
        wait_events {
            {conn <State> -acc juliet@example.local -state connected}
        }

        # Romeo now publishes. Juliet should still receive and fetch it.
        set eventArgs [awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO {
            set pubVar [namespace current]::_pubDone
            set $pubVar 0
            tacky avatar publish -acc $ROMEO -data $SAMPLE_PNG_RAW -type image/png \
                -command [list apply {{var result} {
                    set $var 1
                }} $pubVar]
            wait_var $pubVar 5000
        }]

        set hash [dict get $eventArgs -hash]
        expr {$hash eq $SAMPLE_PNG_HASH}
    } -result 1

    # --- Romeo disables avatar ---

    # XEP-0398: Prosody's rig (no mod_vcard_legacy) does not advertise
    # urn:xmpp:pep-vcard-conversion:0, so there the PEP publish must be
    # mirrored into vcard-temp by us for XEP-0153-only contacts; ejabberd's
    # (mod_avatar, as anotherim-server runs it) converts it itself and
    # leaves the same PHOTO, so the assertion holds either way; what it
    # catches is a mirror that never runs or never clears.

    # The PHOTO/BINVAL body of $jid's vcard-temp as $acc sees it, or "".
    proc vcardPhoto {acc jid} {
        variable TIMEOUT
        set var [namespace current]::_vcard_[incr [namespace current]::_awaitCounter]
        set $var ""
        [tacky client $acc] iq request -type get -to $jid \
            -payload [j vCard -ns vcard-temp] \
            -command [list apply {{var stanza} { set $var $stanza }} $var]
        wait_var $var $TIMEOUT
        set stanza [set $var]
        if {[xsearch $stanza -get @type] ne "result"} { return "" }
        return [string map {"\n" "" " " ""} [xsearch $stanza vCard PHOTO BINVAL -get body]]
    }

    # The mirror runs after publish's own callback (fetch the vCard, then set
    # it), so poll rather than race it.
    proc vcardPhotoBecomes {acc jid want} {
        set deadline [expr {[clock milliseconds] + 5000}]
        while {[clock milliseconds] < $deadline} {
            set got [vcardPhoto $acc $jid]
            if {$got eq $want} { return 1 }
            after 100
        }
        return 0
    }

    # Not on Openfire (`notOpenfire`): it advertises
    # urn:xmpp:pep-vcard-conversion:0, so the mirror is its own, but its
    # converter (UserAvatarToVCardConvertor.itemsPublished) acts only on a
    # metadata item with an <info/>: the empty <metadata/> of a disabled
    # avatar leaves the vCard's PHOTO in place, and juliet still reads it.
    test avatar-int-vcard-mirror "Romeo's PEP avatar is mirrored into vcard-temp and cleared with it" {*}$common -constraints {withServer notPlainOpenfire} -body {
        variable SAMPLE_PNG_RAW
        variable SAMPLE_PNG_B64
        variable ROMEO
        variable JULIET

        awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO {
            set pubVar [namespace current]::_pubDone
            set $pubVar 0
            tacky avatar publish -acc $ROMEO -data $SAMPLE_PNG_RAW -type image/png \
                -command [list apply {{var result} {
                    set $var 1
                }} $pubVar]
            wait_var $pubVar 5000
        }
        set mirrored [vcardPhotoBecomes $JULIET $ROMEO $SAMPLE_PNG_B64]

        awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO -hash "" {
            set disVar [namespace current]::_disDone
            set $disVar 0
            tacky avatar disable -acc $ROMEO -command [list apply {{var result} {
                set $var 1
            }} $disVar]
            wait_var $disVar 5000
        }
        set cleared [vcardPhotoBecomes $JULIET $ROMEO ""]

        list $mirrored $cleared
    } -result {1 1}

    test avatar-int-disable "Romeo disables avatar, Juliet receives disabled Update" {*}$common -body {
        variable SAMPLE_PNG_RAW
        variable ROMEO
        variable JULIET

        # Publish first
        awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO {
            set pubVar [namespace current]::_pubDone
            set $pubVar 0
            tacky avatar publish -acc $ROMEO -data $SAMPLE_PNG_RAW -type image/png \
                -command [list apply {{var result} {
                    set $var 1
                }} $pubVar]
            wait_var $pubVar 5000
        }

        # Disable and wait for the empty-hash removal notification
        set eventArgs [awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO -hash "" {
            set disVar [namespace current]::_disDone
            set $disVar 0
            tacky avatar disable -acc $ROMEO -command [list apply {{var result} {
                set $var 1
            }} $disVar]
            wait_var $disVar 5000
        }]

        set meta [tacky avatar metadata -acc $JULIET -jid $ROMEO]
        list [dict get $eventArgs -hash] [expr {$meta eq {}}]
    } -result {{} 1}

    # --- The tester on 0.7.17: "You set an avatar, all fine, then you change
    # the name -- the avatar is gone." Romeo publishes a picture and then
    # changes his name the ways the app does (the account page's nickname is
    # `nick set`, the profile sheet's `vcard set_name` or `clear_name` beside
    # `nick publish`, My profile's `vcard set`); juliet, a second client,
    # then reads every place the server keeps a picture: the XEP-0084
    # metadata and data items, the vcard-temp PHOTO, the XEP-0153 hash in
    # romeo's presence (as the server stamps it) and the vCard4 PHOTO. ---

    variable NS_PUBSUB http://jabber.org/protocol/pubsub
    variable NS_V4 urn:ietf:params:xml:ns:vcard-4.0

    # An IQ get from $acc, its reply stanza.
    proc askIq {acc to payload} {
        variable TIMEOUT
        set var [namespace current]::_iq_[incr [namespace current]::_awaitCounter]
        set $var ""
        [tacky client $acc] iq request -type get -to $to -payload $payload \
            -command [list apply {{var stanza} { set $var $stanza }} $var]
        wait_var $var $TIMEOUT
        return [set $var]
    }

    # The items of $owner's PEP node $node as $acc reads them.
    proc pepItems {acc owner node} {
        variable NS_PUBSUB
        set r [askIq $acc $owner [j pubsub -ns $NS_PUBSUB { j items -node $node }]]
        if {[xsearch $r -get @type] ne "result"} { return {} }
        xsearch $r pubsub items item
    }

    # The latest XEP-0153 hash in $from's presence that $acc received, kept
    # by a bus subscription armed in `watchPhotoHash`.
    variable SeenHash
    proc watchPhotoHash {acc from} {
        variable SeenHash
        set SeenHash none
        [tacky client $acc] bus subscribe ::test::avatar_int::hashes <Presence> \
            [list apply {{from stanza} {
                if {[lindex [split [xsearch $stanza -get @from] /] 0] ne $from} return
                set x [lindex [xsearch $stanza x -ns vcard-temp:x:update] 0]
                if {$x eq "" || ![llength [xsearch $x photo]]} return
                set ::test::avatar_int::SeenHash [string trim [xsearch $x photo -get body]]
            } ::test::avatar_int} $from]
    }
    proc unwatchPhotoHash {acc} {
        catch {[tacky client $acc] bus unsubscribe ::test::avatar_int::hashes}
    }

    # Every place the server holds romeo's picture, read by juliet:
    # meta (the metadata item's first <info/> id), data (the data item of
    # the sample's id holds its bytes), temp (SHA-1 of the vcard-temp PHOTO), x153
    # (the hash in a presence romeo sends now, which ejabberd's
    # mod_vcard_xupdate stamps from the stored vcard-temp), v4 (the vCard4
    # PHOTO uri). "" where there is none.
    proc serverPicture {} {
        variable ROMEO
        variable JULIET
        variable NS_V4
        variable SeenHash
        set meta ""
        set item [lindex [pepItems $JULIET $ROMEO urn:xmpp:avatar:metadata] 0]
        if {$item ne ""} { set meta [xsearch $item metadata info -get @id] }
        # The data item is looked for by the sample's id whatever the
        # metadata says: an emptied metadata node leaves it orphaned.
        variable SAMPLE_PNG_HASH
        set data ""
        foreach it [pepItems $JULIET $ROMEO urn:xmpp:avatar:data] {
            if {[xsearch $it -get @id] ne $SAMPLE_PNG_HASH} continue
            set b64 [string map {"\n" "" " " ""} [xsearch $it data -get body]]
            if {![catch {binary decode base64 $b64} raw]} {
                set data [::sha1::sha1 -hex $raw]
            }
        }
        set temp ""
        set b64 [vcardPhoto $JULIET $ROMEO]
        if {$b64 ne "" && ![catch {binary decode base64 $b64} raw]} {
            set temp [::sha1::sha1 -hex $raw]
        }
        # A presence sent now: away then back, so one goes out whatever
        # romeo's own idea of his hash is.
        set SeenHash none
        tacky presence set -acc $ROMEO -show away
        tacky presence set -acc $ROMEO -show available
        set deadline [expr {[clock milliseconds] + 5000}]
        while {$SeenHash eq "none" && [clock milliseconds] < $deadline} {
            set w [namespace current]::_tick
            set $w 0
            after 50 [list set $w 1]
            vwait $w
        }
        set v4 ""
        set item [lindex [pepItems $JULIET $ROMEO urn:xmpp:vcard4] 0]
        if {$item ne ""} {
            set v4 [xsearch $item vcard -ns $NS_V4 photo uri -get body]
        }
        dict create meta $meta data $data temp $temp x153 $SeenHash v4 $v4
    }

    # Wait until romeo's vcard-temp, as juliet reads it, says NICKNAME $nick
    # ("" for none, FN gone with it): the name change has reached the server.
    proc vcardNameBecomes {nick} {
        variable ROMEO
        variable JULIET
        set deadline [expr {[clock milliseconds] + 8000}]
        while {[clock milliseconds] < $deadline} {
            set r [askIq $JULIET $ROMEO [j vCard -ns vcard-temp]]
            set got [string trim [xsearch $r vCard NICKNAME -get body]]
            if {$got eq $nick} { return 1 }
            set w [namespace current]::_tick
            set $w 0
            after 100 [list set $w 1]
            vwait $w
        }
        return 0
    }

    # Publish the sample picture as romeo and wait for juliet to hear it.
    proc publishSample {} {
        variable SAMPLE_PNG_RAW
        variable ROMEO
        variable JULIET
        awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO {
            set pubVar [namespace current]::_pubDone
            set $pubVar 0
            tacky avatar publish -acc $ROMEO -data $SAMPLE_PNG_RAW -type image/png \
                -command [list apply {{var result} { set $var 1 }} $pubVar]
            wait_var $pubVar 5000
        }
    }

    # A request with -command/-onerror, its answer (or the error raised).
    proc call {args} {
        set var [namespace current]::_call[incr [namespace current]::_awaitCounter]
        set $var ""
        tacky {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var 20000
        lassign [set $var] status r
        if {$status ne "ok"} { error $r }
        return $r
    }

    # What every name change below must leave: the sample everywhere the
    # server kept it, and romeo's own cache and juliet's still holding it.
    proc keptEverywhere {} {
        variable SAMPLE_PNG_HASH
        variable ROMEO
        variable JULIET
        set s [serverPicture]
        set h $SAMPLE_PNG_HASH
        set own [tacky avatar metadata -acc $ROMEO -jid $ROMEO]
        set theirs [tacky avatar metadata -acc $JULIET -jid $ROMEO]
        list meta [expr {[dict get $s meta] eq $h}] data [expr {[dict get $s data] eq $h}] \
            temp [expr {[dict get $s temp] eq $h}] x153 [expr {[dict get $s x153] eq $h}] \
            v4 [dict get $s v4] \
            own [expr {$own ne {} && [dict get $own hash] eq $h}] \
            juliet [expr {$theirs ne {} && [dict get $theirs hash] eq $h}]
    }

    variable TOGETHER 20
    variable KEPT {meta 1 data 1 temp 1 x153 1 v4 {} own 1 juliet 1}

    test avatar-int-kept-after-nick-set {the account page's nickname (nick set) after a picture leaves it on the server and in both clients} {*}$common -body {
        variable ROMEO
        variable JULIET
        watchPhotoHash $JULIET $ROMEO
        publishSample
        set nick "Romeo [clock microseconds]"
        call nick set -acc $ROMEO -nick $nick
        set reached [vcardNameBecomes $nick]
        set out [list $reached {*}[keptEverywhere]]
        unwatchPhotoHash $JULIET
        set out
    } -result [list 1 {*}$KEPT]

    # A picture (a new one each time) and a nickname asked for in one breath,
    # $first the first of them: what is not as asked once both are answered
    # and the server has had its time, {} when all is.
    proc togetherOnce {first n} {
        variable SAMPLE_PNG_RAW
        variable ROMEO
        variable JULIET
        set png "$SAMPLE_PNG_RAW[clock microseconds]"
        set hash [::sha1::sha1 -hex $png]
        set nick "Romeo $first [clock microseconds]"
        set var [namespace current]::_together
        set $var 0
        set done [list apply {{var args} { incr $var }} $var]
        set calls [list \
            picture [list tacky avatar publish -acc $ROMEO -data $png -type image/png -command $done -onerror $done] \
            nick [list [tacky client $ROMEO] vcard set_nick -nick $nick -command $done -onerror $done]]
        # Every picture juliet is told of meanwhile, and the one she has.
        variable Told {}
        set held [xsearch [lindex [pepItems $JULIET $ROMEO urn:xmpp:avatar:metadata] 0] metadata info -get @id]
        set tag [tacky listen avatar <Update> -acc $JULIET -jid $ROMEO \
            {apply {{ev} { lappend ::test::avatar_int::Told [dict get $ev -hash] }}}]
        {*}[dict get $calls $first]
        {*}[dict get [dict remove $calls $first] [lindex [dict keys [dict remove $calls $first]] 0]]
        while {[set $var] < 2} { vwait $var }
        set w [namespace current]::_tick
        # Where the server does not write the PHOTO we do, after the answer:
        # a server that stalls a second is given the time.
        set end [expr {[clock milliseconds] + 3000}]
        while {[::sha1::sha1 -hex [binary decode base64 [vcardPhoto $JULIET $ROMEO]]] ne $hash
               && [clock milliseconds] < $end} {
            after 50 [list set $w 1]
            vwait $w
        }
        # A slow server's notice of the new picture comes well after its
        # answer: one that never comes is what is asked about.
        set end [expr {[clock milliseconds] + 10000}]
        while {$hash ni $Told && [clock milliseconds] < $end} {
            after 50 [list set $w 1]
            vwait $w
        }
        after 700 [list set $w 1]
        vwait $w
        tacky unlisten $tag
        set out {}
        # Prosody publishes the card's PHOTO anew at every card set: the
        # picture she has may be told again before the new one, never after.
        while {[llength $Told] && [lindex $Told 0] eq $held} { set Told [lrange $Told 1 end] }
        if {[lsort -unique $Told] ne [list $hash]} { lappend out "$first $n: told of [llength $Told] pictures" }
        set item [lindex [pepItems $JULIET $ROMEO urn:xmpp:avatar:metadata] 0]
        if {$item eq "" || [xsearch $item metadata info -get @id] ne $hash} { lappend out "$first $n: metadata" }
        if {[::sha1::sha1 -hex [binary decode base64 [vcardPhoto $JULIET $ROMEO]]] ne $hash} { lappend out "$first $n: photo" }
        set r [askIq $JULIET $ROMEO [j vCard -ns vcard-temp]]
        if {[string trim [xsearch $r vCard NICKNAME -get body]] ne $nick} { lappend out "$first $n: nickname" }
        return $out
    }

    test avatar-int-picture-and-nick-together {a picture and a nickname changed in one breath, in either order, over a picture before them: both are on the server} {*}$common -body {
        publishSample
        set out {}
        for {set n 0} {$n < $::test::avatar_int::TOGETHER} {incr n} {
            lappend out {*}[togetherOnce picture $n] {*}[togetherOnce nick $n]
        }
        set out
    } -result {}

    # Romeo's link cut and his session resumed (XEP-0198); how many resumes
    # his client told of since.
    proc cutAndResume {} {
        variable ROMEO
        variable proxy
        variable Resumes
        set before $Resumes
        $proxy kill
        set deadline [expr {[clock milliseconds] + 20000}]
        while {$Resumes == $before && [clock milliseconds] < $deadline} {
            set w [namespace current]::_tick
            after 50 [list set $w 1]
            vwait $w
        }
        expr {$Resumes - $before}
    }
    variable Resumes 0

    test avatar-int-picture-and-nick-after-a-resume {as avatar-int-picture-and-nick-together, romeo's session dropped and resumed before each pair} \
        -constraints withServer -setup { ::test::avatar_int::setup 1 } -cleanup { ::test::avatar_int::cleanup } -body {
        set c [tacky client $::test::avatar_int::ROMEO]
        $c bus subscribe ::test::avatar_int::resumes <Resumed> {apply {{args} { incr ::test::avatar_int::Resumes }}}
        publishSample
        set out {}
        for {set n 0} {$n < $::test::avatar_int::TOGETHER} {incr n} {
            if {[cutAndResume] != 1} { lappend out "$n: not resumed" }
            lappend out {*}[togetherOnce picture $n] {*}[togetherOnce nick $n]
        }
        set out
    } -result {}

    test avatar-int-kept-after-set-name {the profile sheet's listed name (vcard set_name, nick publish) after a picture leaves it on the server and in both clients} {*}$common -body {
        variable ROMEO
        variable JULIET
        watchPhotoHash $JULIET $ROMEO
        publishSample
        set nick "Romeo [clock microseconds]"
        call vcard set_name -acc $ROMEO -fn "$nick Montague" -given Romeo -family Montague -nickname $nick
        call nick publish -acc $ROMEO -nick $nick
        set reached [vcardNameBecomes $nick]
        set out [list $reached {*}[keptEverywhere]]
        unwatchPhotoHash $JULIET
        set out
    } -result [list 1 {*}$KEPT]

    test avatar-int-kept-after-clear-name {the profile sheet unlisted (vcard clear_name, nick publish) after a picture leaves it on the server and in both clients} {*}$common -body {
        variable ROMEO
        variable JULIET
        watchPhotoHash $JULIET $ROMEO
        # A listed name first, so clearing it is a change the server sees.
        call vcard set_name -acc $ROMEO -fn "Romeo Listed" -nickname listed
        vcardNameBecomes listed
        publishSample
        call vcard clear_name -acc $ROMEO
        call nick publish -acc $ROMEO -nick "Romeo"
        set reached [vcardNameBecomes ""]
        set out [list $reached {*}[keptEverywhere]]
        unwatchPhotoHash $JULIET
        set out
    } -result [list 1 {*}$KEPT]

    test avatar-int-kept-after-vcard-set {My profile's save (vcard set) after a picture leaves it on the server and in both clients} {*}$common -body {
        variable ROMEO
        variable JULIET
        watchPhotoHash $JULIET $ROMEO
        publishSample
        set fn "Romeo [clock microseconds]"
        set own [call vcard set -acc $ROMEO -access contacts -fn $fn -nickname romeo]
        set out [list [expr {[dict get $own fn] eq $fn}] {*}[keptEverywhere]]
        unwatchPhotoHash $JULIET
        set out
    } -result [list 1 {*}$KEPT]
}
