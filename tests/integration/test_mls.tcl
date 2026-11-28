# MLS for rooms (mls.tcl, https://ns.another.im/mls/0, a build with WITH_MLS=1) against
# a real server: htdev owns a members-only, non-anonymous room, mlsb is a
# member (tests/servers/_lib.sh); `enable` sends a bodyless commit the room
# relays, a welcome reaches mlsb, both read each other's sealed messages,
# and a third device of htdev that was away during the enable joins from
# the archives: the welcome from its own, and it reads what is said after.
# Per server the suite records (as test results) whether the bodyless
# commit is relayed and in the room's archive, and whether a key-package
# item is readable by a non-contact.
#
# Skipped, saying why, by a build without tacky::mls.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::mls_int {

    variable HOST example.local
    variable TIMEOUT 30000
    variable A htdev@example.local
    variable B mlsb@example.local
    variable NS https://ns.another.im/mls/0
    variable ROOM ""
    variable C ""
    variable Seq 0
    variable TwinDir ""
    variable FirstDev 0
    # The third device's store key, the same for its two sessions.
    variable Key [string repeat k 32]

    ::tcltest::testConstraint mlsBuilt [expr {![catch {package require tacky::mls}]}]
    if {![::tcltest::testConstraint mlsBuilt]} {
        puts "test_mls.tcl: skipped: this build has no tacky::mls (make it with WITH_MLS=1)"
    }

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    proc c {acc} { tacky client $acc }

    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::_call[incr [namespace current]::Seq]
        set $var ""
        {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var [expr {2 * $TIMEOUT}]
        return [set $var]
    }

    proc joinAs {client room nick} {
        $client muc join -jid $room -nick $nick
        waitUntil {[$client muc is_joined -jid $room]}
    }

    # A third session of htdev outside tacky's account table, its store in
    # $dir (kept between two of them: the same OMEMO and MLS device).
    proc twin {name dir resource} {
        variable HOST
        set c [tacky_client [namespace current]::$name -username htdev \
            -password htdevpass -host $HOST -resource $resource -owner ::tacky \
            -cache-dir [file join $dir cache] -data-dir [file join $dir data] \
            -store-path [file join $dir htdev.db] -rawkey $::test::mls_int::Key \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        return $c
    }

    # The room's bodyless MLS messages in its archive, as $client reads it:
    # their types.
    proc archived {client room} {
        set v [namespace current]::_mam[incr [namespace current]::Seq]
        set $v ""
        $client mam queryChat ${room}?join -before {} -max 50 -command [list apply {{v r} {
            set out {}
            foreach m [dict getdef $r messages {}] {
                set xml [::tacky::core::xml::write $m]
                foreach tag [regexp -all -inline {<mls [^>]*>} $xml] {
                    if {[string match *https://ns.another.im/mls/0* $tag] && [regexp {type=.([a-z]+).} $tag -> type]} {
                        lappend out $type
                    }
                }
            }
            set $v [list ok $out [llength [dict getdef $r messages {}]] [string range $r 0 300]]
        }} $v]
        wait_var $v 20000
        set ::test::mls_int::LastMam [lrange [set $v] 2 end]
        return [lindex [set $v] 1]
    }

    proc row {client chat body} {
        foreach m [dict get [$client message messagestore get latest $chat] messages] {
            if {[::test::helpers::msgText $m] eq $body} { return $m }
        }
        return ""
    }

    proc ready {client room} {
        dict get [$client mls status -jid $room] ready
    }

    # Until `client` can add htdev's device `dev`: its bundle pinned there and
    # a key package of it on the server (a device holds its key packages
    # before the server does), so that its next message adds the device.
    proc addable {client dev {ms 60000}} {
        variable A
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[$client omemo Fingerprint $A $dev] eq ""} {
                foreach p $::xmpp::client::omemo::PROFILES { $client omemo FetchBundle $A $dev $p }
            } else {
                set v [namespace current]::_kp[incr [namespace current]::Seq]
                set $v ""
                $client mls Packages $A [list apply {{v items} { set $v [list ok $items] }} $v]
                wait_var $v 20000
                foreach it [lindex [set $v] 1] {
                    if {[dict get $it dev] == $dev} return
                }
            }
            settle 1000
        }
        error "htdev's device $dev never became addable for $client"
    }

    proc setup {{withC 0}} {
        variable A
        variable B
        variable C
        variable ROOM
        variable TIMEOUT
        variable TwinDir
        server_tacky
        # The stranger rule as installed (rig helper opens it): htdev and
        # mlsb are no contacts, and the welcome must pass by the room's word.
        tacky setting set -key messages_from_strangers -value 0
        foreach acc [list $A $B] {
            set user [jid username $acc]
            tacky account add -acc $acc -password ${user}pass -domain example.local -username $user
            tacky account enable -acc $acc
        }
        wait_events [lmap acc [list $A $B] { list message <CatchupDone> -acc $acc -jid "" }] $TIMEOUT
        foreach acc [list $A $B] { waitUntil {[[c $acc] omemo device_id] != 0} }
        if {$withC} {
            # The third device comes up once (its OMEMO device listed, its
            # key packages published) and goes, before the enable.
            set TwinDir [file tempdir tacky-mls-twin]
            set C [twin devc $TwinDir devc-[clock microseconds]]
            waitUntil {[$C omemo device_id] != 0}
            waitUntil {[llength [dict keys [$C mls Kps]]] >= 11}
            # Its bundle on the server too, which an adder pins it by.
            set dev [$C omemo device_id]
            set [namespace current]::FirstDev $dev
            set a [c $A]
            set deadline [expr {[clock milliseconds] + 60000}]
            while {[$a omemo Fingerprint $A $dev] eq "" && [clock milliseconds] < $deadline} {
                foreach p $::xmpp::client::omemo::PROFILES { $a omemo FetchBundle $A $dev $p }
                settle 2000
            }
            settle 2000
            set C [[namespace current]::closeTwin]
        }
        set ROOM "mls-[clock microseconds]@conference.example.local"
        set a [c $A]
        joinAs $a $ROOM owner
        wait_call $a muc create_instant -jid $ROOM
        set form [wait_call $a muc get_config -jid $ROOM]
        wait_call $a muc set_config -jid $ROOM -form [::tacky::forms::apply $form \
            {muc#roomconfig_membersonly 1 muc#roomconfig_whois anyone}]
        waitUntil {[dict get [$a muc PrivacyOf $ROOM] members_only]}
        wait_call $a muc affiliation -jid $ROOM -target $B -affiliation member
        joinAs [c $B] $ROOM bee
    }

    proc closeTwin {} {
        variable C
        if {$C ne ""} { catch {$C destroy} }
        return ""
    }

    proc cleanup {} {
        variable C
        variable TwinDir
        if {$C ne ""} { catch {$C destroy} }
        set C ""
        server_tacky_destroy
        if {$TwinDir ne ""} { catch {file delete -force $TwinDir} }
        set TwinDir ""
    }

    set common {
        -constraints {withServer mlsBuilt}
        -cleanup { ::test::mls_int::cleanup }
    }

    test mls-int-enable-the-room-relays-the-commit-and-both-read \
        {htdev turns MLS on: the bodyless commit is relayed (htdev's group is ready only once it came back), mlsb joins by the welcome, a message each way is read as mls, and the room's archive holds the commit} \
        {*}$common -setup { ::test::mls_int::setup } -body {
            variable A
            variable B
            variable ROOM
            set a [c $A]
            set b [c $B]
            set enabled [call $a mls enable -jid $ROOM]
            waitUntil {[ready $a $ROOM] && [dict get [$a mls status -jid $ROOM] epoch] >= 1} 60000
            waitUntil {[ready $b $ROOM]} 60000
            set one "sealed from htdev [clock microseconds]"
            tacky message send -acc $A -chat ${ROOM}?join -body $one
            waitUntil {[row $b ${ROOM}?join $one] ne ""} 60000
            set two "sealed from mlsb [clock microseconds]"
            tacky message send -acc $B -chat ${ROOM}?join -body $two
            waitUntil {[row $a ${ROOM}?join $two] ne ""} 60000
            set inArchive [archived $b $ROOM]
            if {"commit" ni $inArchive} { puts stderr "MAM: $::test::mls_int::LastMam" }
            # The group is the same on both sides; it holds both devices, and
            # any device htdev left on the rig before (a suite that ran
            # earlier on the server: test_history_relay's), which is a member
            # too.
            set members [dict get [$b mls status -jid $ROOM] members]
            list $enabled [dict get [$a mls status -jid $ROOM] people] \
                [expr {$members >= 2 && $members == [dict get [$a mls status -jid $ROOM] members]}] \
                [dict get [row $b ${ROOM}?join $one] encryption] [dict get [row $a ${ROOM}?join $two] encryption] \
                [expr {"commit" in $inArchive}] [expr {"application" in $inArchive}]
        } -result {{ok {}} 2 1 mls mls 1 1}

    test mls-int-a-key-package-item-is-readable-by-a-non-contact \
        {mlsb (no contact of htdev) reads htdev's key-package items: the open PEP node} \
        {*}$common -setup { ::test::mls_int::setup } -body {
            variable A
            variable B
            set a [c $A]
            set b [c $B]
            waitUntil {[llength [dict keys [$a mls Kps]]] >= 11}
            set v ::test::mls_int::_kps
            set $v ""
            $b mls Packages $A [list apply {{v items} { set $v [list ok $items] }} $v]
            wait_var $v 20000
            set items [lindex [set $v] 1]
            list [expr {[llength $items] >= 11}] [expr {[llength [lmap it $items { if {![dict get $it last]} continue; set it }]] >= 1}] \
                [regexp {^kp-} [dict get [lindex $items 0] id]]
        } -result {1 1 1}

    test mls-int-a-device-away-during-the-enable-joins-from-the-archives \
        {a third device of htdev, its key packages published before and offline during the enable, is added; back, it keeps the welcome its account's archive held until it is in the room again, joins by it then, and reads what mlsb says next} \
        {*}$common -setup { ::test::mls_int::setup 1 } -body {
            variable A
            variable B
            variable C
            variable ROOM
            variable TwinDir
            set a [c $A]
            set b [c $B]
            set enabled [call $a mls enable -jid $ROOM]
            waitUntil {[ready $a $ROOM] && [ready $b $ROOM]} 60000
            set added [dict get [$a mls status -jid $ROOM] members]
            set C [twin devc2 $TwinDir devc-[clock microseconds]]
            # A welcome is taken only for a room the client is in (mls-0.md
            # §3.4): one that came first waits for the join.
            joinAs $C $ROOM cee
            if {[catch {waitUntil {[ready $C $ROOM]} 90000} err]} {
                error "$err; htdev's group: $added devices, [lmap m [$a mls members -jid $ROOM] { dict get $m device }]; the third device [$C omemo device_id] (first $::test::mls_int::FirstDev): [$C mls status -jid $ROOM]; the archive holds [archived $a $ROOM] ($::test::mls_int::LastMam)"
            }
            set line "for all three [clock microseconds]"
            tacky message send -acc $B -chat ${ROOM}?join -body $line
            waitUntil {[row $C ${ROOM}?join $line] ne ""} 60000
            # htdev's two devices and mlsb's, and any device htdev left on the
            # rig earlier; the third device is in that same group.
            list $enabled [expr {$added >= 3}] [expr {[dict get [$C mls status -jid $ROOM] members] == $added}] \
                [dict get [row $C ${ROOM}?join $line] encryption]
        } -result {{ok {}} 1 1 mls}

    test mls-int-a-new-device's-hello-is-answered-once \
        {a new device of htdev joins the room after the enable and says hello; mlsb (no contact of htdev's, so htdev's device list it holds is the one it read before the device) adds it at its next message and does not take it out again, and htdev's next one (which saw the same hello before mlsb's commit) takes nothing out: the new device reads mlsb's line that went with its welcome and htdev's, and the group stays at mlsb's epoch (interop mls-5..8's stale hellos, mls-7's new device never added)} \
        {*}$common -setup { ::test::mls_int::setup } -body {
            variable A
            variable B
            variable C
            variable ROOM
            variable TwinDir
            set a [c $A]
            set b [c $B]
            set enabled [call $a mls enable -jid $ROOM]
            waitUntil {[ready $a $ROOM] && [ready $b $ROOM]} 60000
            set TwinDir [file tempdir tacky-mls-twin]
            set C [twin devc $TwinDir devc-[clock microseconds]]
            waitUntil {[$C omemo device_id] != 0}
            waitUntil {[llength [dict keys [$C mls Kps]]] >= 11}
            joinAs $C $ROOM cee
            # It says hello once it is in the room: on the enable's commit
            # in the room's history when the room sends one (Prosody does),
            # else here; once either way (HelloMaybe).
            $C mls HelloMaybe $ROOM
            waitUntil {[dict size [dict get [$a mls Room $ROOM] hellos]] && [dict size [dict get [$b mls Room $ROOM] hellos]]} 60000
            # mlsb can add it (its key packages on the server), and has
            # fetched its bundle: a key row for a device the list mlsb read
            # at the enable does not name, which mlsb took for a device gone
            # from htdev's list and took out again at its next message
            # (htdev, no contact of mlsb's, sends it no +notify).
            addable $b [$C omemo device_id]
            set two "mlsb adds it [clock microseconds]"
            tacky message send -acc $B -chat ${ROOM}?join -body $two
            # mlsb's line goes with the welcome (mls-0 §3.7) and may reach
            # the new device before it has taken it: kept, and read once it
            # has (interop #39 section 8, mls-7's m2).
            if {[catch {waitUntil {[ready $C $ROOM]} 90000} err]} {
                error "$err; htdev [$a mls status -jid $ROOM], mlsb [$b mls status -jid $ROOM] (its group [lmap m [$b mls members -jid $ROOM] { dict get $m device }]), the new device [$C omemo device_id]: [$C mls status -jid $ROOM]"
            }
            waitUntil {[row $a ${ROOM}?join $two] ne ""} 60000
            if {[catch {waitUntil {[row $C ${ROOM}?join $two] ne ""} 30000} err]} {
                error "$err; the new device's rows: [lmap m [dict get [$C message messagestore get latest ${ROOM}?join] messages] { list [dict getdef $m encryption {}] [dict getdef $m unreadable {}] }]"
            }
            set epoch [dict get [$b mls status -jid $ROOM] epoch]
            waitUntil {[dict get [$a mls status -jid $ROOM] epoch] == $epoch} 30000
            set three "htdev after the add [clock microseconds]"
            tacky message send -acc $A -chat ${ROOM}?join -body $three
            waitUntil {[row $b ${ROOM}?join $three] ne ""} 60000
            if {[catch {waitUntil {[row $C ${ROOM}?join $three] ne ""} 30000} err]} {
                error "$err; htdev [$a mls status -jid $ROOM], mlsb [$b mls status -jid $ROOM], the new device [$C mls status -jid $ROOM]"
            }
            list $enabled [dict get [$a mls status -jid $ROOM] epoch] \
                [expr {[dict get [$a mls status -jid $ROOM] epoch] == $epoch && [dict get [$b mls status -jid $ROOM] epoch] == $epoch}] \
                [expr {[dict get [$C mls status -jid $ROOM] members] == [dict get [$a mls status -jid $ROOM] members]}] \
                [dict get [row $C ${ROOM}?join $two] encryption] [dict get [row $C ${ROOM}?join $three] encryption]
        } -result {{ok {}} 2 1 1 mls mls}

    test mls-int-a-device-that-left-and-came-back-is-added-again \
        {mlsb turns MLS off (leave) and htdev's next line takes it out; mlsb turns MLS on again within two minutes of the add that put it in and says hello: htdev's next line adds it back, mlsb takes that welcome (no group of its own) and reads the line (interop #39 mls-11)} \
        {*}$common -setup { ::test::mls_int::setup } -body {
            variable A
            variable B
            variable ROOM
            set a [c $A]
            set b [c $B]
            set enabled [call $a mls enable -jid $ROOM]
            waitUntil {[ready $a $ROOM] && [ready $b $ROOM]} 60000
            set key $B/[$b omemo device_id]
            $b mls disable -jid $ROOM
            waitUntil {[dict exists [dict get [$a mls Room $ROOM] left] $key]} 30000
            tacky message send -acc $A -chat ${ROOM}?join -body "without mlsb [clock microseconds]"
            waitUntil {[dict get [$a mls status -jid $ROOM] epoch] >= 2} 60000
            set out [dict get [$a mls status -jid $ROOM] epoch]
            call $b mls enable -jid $ROOM
            if {[catch {waitUntil {[dict exists [dict get [$a mls Room $ROOM] hellos] $key]} 30000} err]} {
                error "$err; htdev [$a mls status -jid $ROOM] added [dict get [$a mls Room $ROOM] added], mlsb [$b mls status -jid $ROOM]"
            }
            set line "mlsb back [clock microseconds]"
            tacky message send -acc $A -chat ${ROOM}?join -body $line
            if {[catch {waitUntil {[ready $b $ROOM]} 60000} err]} {
                error "$err; htdev [$a mls status -jid $ROOM], mlsb [$b mls status -jid $ROOM]"
            }
            waitUntil {[row $b ${ROOM}?join $line] ne ""} 60000
            list $enabled $out [expr {[dict get [$b mls status -jid $ROOM] epoch] == [dict get [$a mls status -jid $ROOM] epoch]}] \
                [expr {[dict get [$b mls status -jid $ROOM] members] == [dict get [$a mls status -jid $ROOM] members]}] \
                [dict get [row $b ${ROOM}?join $line] encryption]
        } -result {{ok {}} 2 1 1 mls}

    test mls-int-the-member's-early-hello-takes-nobody-out-after-the-idle-time \
        {mlsb says hello on htdev's enabling commit, before its welcome, and htdev takes it for that (the race of interop #39 section 11, the app as committer); htdev stays idle past the two minutes (shortened here) and opens the room, whose newest page comes from the archive: its next line commits nothing, the group stays at its first epoch, and mlsb reads the line} \
        {*}$common -setup { ::test::mls_int::setup } -cleanup {
            set ::tacky_mls::HELLO_RETRY_MS 120000
            ::test::mls_int::cleanup
        } -body {
            variable A
            variable B
            variable ROOM
            set a [c $A]
            set b [c $B]
            set ::tacky_mls::HELLO_RETRY_MS 8000
            set enabled [call $a mls enable -jid $ROOM]
            waitUntil {[ready $a $ROOM] && [ready $b $ROOM]} 60000
            set key $B/[$b omemo device_id]
            # mlsb's hello, said on the commit before the welcome came: in
            # the room's archive after the commit, and taken by htdev for
            # its welcome on the way.
            waitUntil {"hello" in [archived $a $ROOM]} 20000
            waitUntil {[dict exists [dict get [$a mls Room $ROOM] raced] $key]} 20000
            set early [archived $a $ROOM]
            settle 9000
            set page [call $a message history -chat ${ROOM}?join -limit 50]
            settle 1000
            set marks [dict size [dict get [$a mls Room $ROOM] hellos]]
            set line "after the idle time [clock microseconds]"
            tacky message send -acc $A -chat ${ROOM}?join -body $line
            if {[catch {waitUntil {[row $b ${ROOM}?join $line] ne ""} 60000} err]} {
                error "$err; htdev [$a mls status -jid $ROOM], mlsb [$b mls status -jid $ROOM]"
            }
            settle 2000
            list $enabled [lindex $page 0] [lsearch -all -inline $early commit] $marks \
                [dict get [$a mls status -jid $ROOM] epoch] [dict get [$b mls status -jid $ROOM] epoch] \
                [dict get [row $b ${ROOM}?join $line] encryption]
        } -result {{ok {}} ok commit 0 1 1 mls}

    # A file into a room MLS seals (since 1.3.0): with file_never_plain off
    # it still goes up encrypted, and its url, key and share ride only
    # inside the MLS envelope -- no <message/> either side's session wrote
    # or read names them in the clear (the console rings). mlsb's row is a
    # file of the room, encryption mls, which downloads over https and
    # opens to the same bytes, so the server's copy is the ciphertext.
    ::tcltest::testConstraint httpsUpload [info exists ::env(XMPP_UPLOAD_PORT)]

    test mls-int-a-file-goes-up-encrypted-and-only-inside \
        {htdev sends a file to the room MLS seals with file_never_plain off: it goes up encrypted, mlsb gets it as an aesgcm:// file of encryption mls and opens the same bytes, htdev's own row says mls, and no message on either side's wire names its url, key or path in the clear} \
        -constraints {withServer mlsBuilt httpsUpload} -cleanup { ::test::mls_int::cleanup } \
        -setup { ::test::mls_int::setup } -body {
            variable A
            variable B
            variable ROOM
            variable TIMEOUT
            set a [c $A]
            set b [c $B]
            tacky setting set -key tls_ca_file -value [server_tls_ca]
            set enabled [call $a mls enable -jid $ROOM]
            waitUntil {[ready $a $ROOM] && [ready $b $ROOM]} 60000
            foreach x [list $a $b] { $x conn console_backlog 2000 }
            tacky setting set -key file_never_plain -value 0
            set dir [file tempdir tacky-mls-file]
            set plain [string repeat "sealed file bytes " 300]
            # Named in Cyrillic (libtacky#39): the reader takes the name
            # from the envelope, and the server never sees it.
            set name "\u0424\u043e\u0442\u043e-[clock microseconds].png"
            set p [file join $dir mlsfile-[clock microseconds].png]
            set f [open $p wb]; puts -nonewline $f $plain; close $f
            set var [namespace current]::arrived
            set $var ""
            set tag [tacky listen message <New> -acc $B -jid ${ROOM}?join [list apply {{var ev} {
                set m [dict get $ev -message]
                if {[llength [dict getdef $m content attachments {}]]} { set $var $m }
            }} $var]]
            tacky message send_file -acc $A -chat ${ROOM}?join -path $p -name $name
            wait_var $var 60000
            tacky unlisten $tag
            tacky setting set -key file_never_plain -value ""
            set m [set $var]
            set aurl [dict get [lindex [dict get $m content attachments] 0] url]
            set got [namespace current]::landed
            set $got ""
            $b file download -url $aurl \
                -command [list apply {{var args} { set $var ok }} $got] \
                -onerror [list apply {{var e} { set $var $e }} $got]
            wait_var $got $TIMEOUT
            set back [$b file read -url $aurl]
            # Our own row (its stamp may have moved to the room's on the
            # reflection): the one with the file.
            set own ""
            foreach r [dict get [$a message messagestore get latest ${ROOM}?join] messages] {
                if {[dict get $r is_outgoing] && [llength [dict getdef $r content attachments {}]]} {
                    set own [dict get $r encryption]
                }
            }
            # The url's path (its name is unique) and its key (the fragment):
            # in no <message/> written or read, in any form.
            regexp {^aesgcm://[^/]+(/[^#]*)#(.*)$} $aurl -> path frag
            set leaks {}
            set seen 0
            foreach x [list $a $b] {
                foreach e [$x conn console 1] {
                    set xml [dict get $e xml]
                    # Since 1.3.0 the upload slot names neither the file's
                    # name nor its type (upload_hidden_slot).
                    if {![string match <message* $xml]} {
                        if {[string first urn:xmpp:http:upload:0 $xml] < 0} continue
                        foreach needle [list $name image/png] {
                            if {[string first $needle $xml] >= 0} { lappend leaks [dict get $e dir] slot:$needle }
                        }
                        continue
                    }
                    # The sealed message itself, each side: written by
                    # htdev, read by mlsb.
                    if {[string first https://ns.another.im/mls/0 $xml] >= 0 && [string first application $xml] >= 0} { incr seen }
                    foreach needle [list aesgcm:// $path $frag $name] {
                        if {[string first $needle $xml] >= 0} { lappend leaks [dict get $e dir] $needle }
                    }
                }
                $x conn console 0
            }
            file delete -force $dir
            set att [lindex [dict get $m content attachments] 0]
            list $enabled [string match aesgcm://* $aurl] [dict get $m encryption] $own \
                [set $got] [expr {$back eq $plain}] [expr {$seen >= 2}] $leaks \
                [regexp {/[0-9a-f]{16}$} $path] [expr {[dict get $att name] eq $name}] \
                [dict getdef $att mime ""]
        } -result {{ok {}} 1 mls mls ok 1 1 {} 1 1 image/png}
}

cleanupTests
