# A room's XEP-0158 challenge on a join, against a real server
# (tacky/xmpp/modules/captcha.tcl, hashcash.tcl).
#
# Proof of work. ejabberd 26.09's own rooms never put one in a join's
# challenge: mod_muc_room calls ejabberd_captcha:create_captcha, which builds
# the image's ocr field alone; captcha_pow reaches only create_captcha_x,
# the registration form (test_register.tcl). So the room with a proof of
# work is one in the test itself, on the rig's component listener as
# pow@component.example.local (helpers.tcl: server_component): it answers a
# join with the challenge message ejabberd's create_captcha_x form would
# carry -- FORM_TYPE urn:xmpp:captcha, from (the occupant JID), challenge,
# sid, the SHA-256 field labelled with the hex suffix, with or without the
# ocr field and its image -- checks the IQ answer as ejabberd_captcha
# verify_pow does (at most 256 bytes, the from field as prefix, the hex
# SHA-256 ending with the label) and lets the joiner in. Romeo joins with
# no host answer: no captcha <Challenge>, muc <Joined>.
#
# CAPTCHA. On ejabberd's own conference service, a captcha-protected room
# (muc#roomconfig_captcha_protected, open since the rig sets captcha_cmd)
# challenges romeo with the image alone; the host hears <Challenge> and
# answers the key with_ejabberd.sh's captcha_cmd stand-in wrote into
# XMPP_CAPTCHA_DIR, and romeo is in.
#
# anotherim-server's ejabberd (with_ejabberd.sh XMPP_IMAGE=its image)
# carries ejabberd-captcha-pow-challenges.patch: its captcha-protected rooms
# put captcha_pow's SHA-256 field into the join's challenge too (beside the
# image while captcha_cmd is set, alone with XMPP_NO_CAPTCHA_CMD=1). One
# join at load asks the server's room which it sends: `roomPow` runs the
# case where the library solves it, `noRoomPow` the image case above, whose
# challenge never reaches the host on such a server.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component
package require sha256

namespace eval ::test::muc_captcha_int {

    variable HOST "example.local"
    variable TIMEOUT 10000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable C ""
    variable Events {}
    variable _n 0
    # The component room's challenges: id -> {to J nick N prefix P label L}
    variable Asked
    array set Asked {}
    # What the room made of each answer: {id ok|refused solution}
    variable Answers {}
    # Whether the room's challenge carries the ocr field and image too.
    variable WithImage 0
    variable Challenges {}

    set ::png [binary encode base64 "\x89PNG-not-really"]

    proc onEvent {h ev} {
        variable Events
        lappend Events $ev
        set [namespace current]::tick 1
    }

    proc gw {} { return [dict get [server_component] domain] }
    proc room {} { return pow@[gw] }

    proc attr {node name} {
        if {[dict exists $node attrs $name]} { return [dict get $node attrs $name] }
        return ""
    }

    proc child {node tag} {
        foreach c [dict get $node children] {
            if {[dict get $c tag] eq $tag} { return $c }
        }
        return ""
    }

    # A join (presence with <x muc/>) to the room: the challenge, from the
    # room's bare JID, as create_captcha_x's form with the proof of work.
    proc onPresence {h node} {
        variable Asked
        variable WithImage
        if {[attr $node type] ne ""} return
        if {[child $node x] eq ""} return
        set to [attr $node from]
        set occupant [attr $node to]
        set id ch[clock microseconds]
        set label [format %02x [expr {0x80 | int(rand() * 0x7f)}]]
        set Asked($id) [dict create to $to occupant $occupant prefix $occupant label $label]
        set img $WithImage
        tacky::xmpp::component send $h [j message -from [room] -to $to -id $id {
            j body -body "Your messages to [room] are blocked; solve the challenge to join"
            j captcha -ns urn:xmpp:captcha {
                j x -ns jabber:x:data -type form {
                    j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:captcha }
                    j field -var from -type hidden { j value -body $occupant }
                    j field -var challenge -type hidden { j value -body $id }
                    j field -var sid -type hidden { j value -body [attr $node id] }
                    if {$img} {
                        j field -var captcha-fallback-text -type fixed { j value -body "Visit the web page" }
                        j field -var ocr -type text-single -label "Enter the text you see" {
                            j required
                            j media -ns urn:xmpp:media-element {
                                j uri -type image/png -body cid:sha1+c@bob.xmpp.org
                            }
                        }
                    }
                    j field -var SHA-256 -type text-single -label $label { j required }
                }
            }
            if {$img} { j data -ns urn:xmpp:bob -cid sha1+c@bob.xmpp.org -type image/png -max-age 0 -body $::png }
        }]
    }

    proc formValue {x var} {
        foreach f [dict get $x children] {
            if {[attr $f var] ne $var} continue
            set v [child $f value]
            if {$v ne ""} { return [dict get $v body] }
        }
        return ""
    }

    # The answer, checked as ejabberd_captcha check_captcha_pow and
    # verify_pow do; the joiner is let in on a good one.
    proc onAnswer {h req} {
        variable Asked
        variable Answers
        set x [child [child $req captcha] x]
        set id [formValue $x challenge]
        set sol [formValue $x SHA-256]
        if {![info exists Asked($id)]} {
            lappend Answers [list $id unknown $sol]
            tacky::xmpp::component fail item-not-found
        }
        set a $Asked($id)
        unset Asked($id)
        set prefix [dict get $a prefix]
        set ok [expr {[string length $sol] <= 256
            && [string equal -length [string length $prefix] $sol $prefix]
            && [string match *[dict get $a label] [::sha2::sha256 -hex $sol]]}]
        lappend Answers [list $id [expr {$ok ? "ok" : "refused"}] $sol [formValue $x ocr]]
        if {!$ok} { tacky::xmpp::component fail not-allowed -text "The CAPTCHA verification has failed" }
        tacky::xmpp::component reply $h $req
        tacky::xmpp::component send $h [j presence -from [dict get $a occupant] -to [dict get $a to] {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -affiliation none -role participant
                j status -code 110
            }
        }]
    }

    proc componentUp {} {
        variable C
        variable Events
        variable TIMEOUT
        if {$C ne "" && [dict get [tacky::xmpp::component status $C] ready]} return
        if {$C eq ""} {
            set c [server_component]
            set C [tacky::xmpp::component new -domain [dict get $c domain] \
                -secret [dict get $c secret] -host [server_address] -port [dict get $c port] \
                -name "Rooms" -backoff {500} -command [namespace current]::onEvent]
            tacky::xmpp::component disco $C identity conference text -name Rooms
            tacky::xmpp::component disco $C feature http://jabber.org/protocol/muc
            tacky::xmpp::component handle $C presence [namespace current]::onPresence
            tacky::xmpp::component handle $C iq set urn:xmpp:captcha [namespace current]::onAnswer
        }
        tacky::xmpp::component connect $C
        set end [expr {[clock milliseconds] + $TIMEOUT}]
        while {![dict get [tacky::xmpp::component status $C] ready]} {
            if {[clock milliseconds] > $end} { error "the room service never became ready: $Events" }
            set tid [after 50 [list set [namespace current]::tick 0]]
            vwait [namespace current]::tick
            after cancel $tid
        }
    }

    proc componentDown {} {
        variable C
        if {$C eq ""} return
        catch {tacky::xmpp::component destroy $C}
        set C ""
    }

    proc setup {accounts} {
        variable HOST
        variable Answers
        variable Challenges
        array unset [namespace current]::Asked
        set Answers {}
        set Challenges {}
        server_tacky
        set waits {}
        foreach acc $accounts {
            set user [lindex [split $acc @] 0]
            tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
            tacky account enable -acc $acc
            lappend waits [list conn <State> -acc $acc -state connected] \
                [list message <CatchupDone> -acc $acc -jid ""]
        }
        # The suites' budget, not wait_events' ten seconds: a rig that has
        # run the whole tree catches up slowly (2026-11-07).
        wait_events $waits 30000
        tacky listen captcha <Challenge> [list apply {{ev} {
            lappend ::test::muc_captcha_int::Challenges $ev
        }}]
    }

    proc cleanup {} { catch {tacky destroy} }

    # Join $room as $acc/$nick and wait for <Joined> or the join's error.
    proc joinWait {acc room nick} {
        variable TIMEOUT
        set var [namespace current]::_join_[incr [namespace current]::_n]
        set $var ""
        set tag [tacky listen muc <Joined> -acc $acc -jid $room [list apply {{var ev} {
            set $var joined
        }} $var]]
        [tacky client $acc] muc join -jid $room -nick $nick \
            -onerror [list apply {{var e} { set $var [list error $e] }} $var]
        try {
            wait_var $var $TIMEOUT
        } finally {
            tacky unlisten $tag
        }
        set r [set $var]
        unset $var
        return $r
    }

    proc captchaKey {} {
        if {![info exists ::env(XMPP_CAPTCHA_DIR)]} {
            error "XMPP_CAPTCHA_DIR is not set: with_ejabberd.sh makes it, in_image.sh passes it"
        }
        set f [open [file join $::env(XMPP_CAPTCHA_DIR) key]]
        try { return [string trim [read $f]] } finally { close $f }
    }

    proc vars {form} { lmap f [dict get $form fields] { dict get $f var } }

    test muc-captcha-int-proof-of-work-alone-is-solved \
        {a room answering the join with a proof of work alone is answered by the library: the room checks the solution as ejabberd's verify_pow and lets romeo in, with no <Challenge> to the host} \
        -constraints withServer \
        -setup { ::test::muc_captcha_int::componentUp; ::test::muc_captcha_int::setup $::test::muc_captcha_int::ROMEO } \
        -cleanup { ::test::muc_captcha_int::cleanup } \
        -body {
            variable ROMEO
            variable WithImage 0
            set r [joinWait $ROMEO [room] romeo]
            set a [lindex $::test::muc_captcha_int::Answers 0]
            list $r [llength $::test::muc_captcha_int::Answers] [lindex $a 1] \
                [string match "[room]/romeo*" [lindex $a 2]] [llength $::test::muc_captcha_int::Challenges]
        } -result {joined 1 ok 1 0}

    test muc-captcha-int-proof-of-work-beside-an-image-is-solved \
        {with the ocr field and its image beside the proof of work (ejabberd with captcha_cmd and captcha_pow) the proof is answered, no ocr is sent, and romeo is in with no <Challenge>} \
        -constraints withServer \
        -setup { ::test::muc_captcha_int::componentUp; ::test::muc_captcha_int::setup $::test::muc_captcha_int::ROMEO } \
        -cleanup { ::test::muc_captcha_int::cleanup } \
        -body {
            variable ROMEO
            variable WithImage 1
            set r [joinWait $ROMEO [room] romeo]
            set a [lindex $::test::muc_captcha_int::Answers 0]
            list $r [lindex $a 1] [lindex $a 3] [llength $::test::muc_captcha_int::Challenges]
        } -result {joined ok {} 0}

    # A fresh room per run, made captcha-protected by its owner.
    proc captchaRoom {owner} {
        set room "cap-[clock microseconds]@conference.example.local"
        set c [tacky client $owner]
        set r [joinWait $owner $room juliet]
        if {$r ne "joined"} { error "the owner could not make $room: $r" }
        wait_call $c muc create_instant -jid $room
        set form [wait_call $c muc get_config -jid $room]
        # ejabberd names the field captcha_protected (muc#roomconfig_ in
        # front on other servers).
        set var [lsearch -inline -glob [vars $form] *captcha_protected]
        if {$var eq ""} { error "$room offers no CAPTCHA protection: [vars $form]" }
        wait_call $c muc set_config -jid $room -form [::tacky::forms::apply $form [list $var 1]]
        return $room
    }

    # The var names of the data form $x (a node).
    proc formVars {x} {
        set out {}
        foreach f [dict get $x children] {
            if {[dict get $f tag] eq "field"} { lappend out [attr $f var] }
        }
        return $out
    }

    # Whether the server's captcha-protected room puts the proof of work in
    # a join's challenge: romeo starts a join and the debug tap reads the
    # challenge as it comes; pow, image, or "" when none came.
    proc probeRoomPow {} {
        variable ROMEO
        variable JULIET
        variable TIMEOUT
        setup [list $JULIET $ROMEO]
        try {
            set room [captchaRoom $JULIET]
            set var [namespace current]::_probe
            set $var ""
            set tap [tacky debugtap on -acc $ROMEO]
            set ttag [tacky listen debugtap <Stanza> [list apply {{var ev} {
                set st [dict get $ev -stanza]
                if {[dict get $ev -dir] ne "in"} return
                set c [::test::muc_captcha_int::child $st captcha]
                if {$c eq ""} return
                set $var [expr {"SHA-256" in [::test::muc_captcha_int::formVars \
                    [::test::muc_captcha_int::child $c x]] ? "pow" : "image"}]
            }} $var]]
            [tacky client $ROMEO] muc join -jid $room -nick romeo
            catch {wait_var $var $TIMEOUT}
            tacky unlisten $ttag
            tacky debugtap off -tap $tap
            return [set $var]
        } finally {
            cleanup
        }
    }
    if {[::tcltest::testConstraint withServer] && [::tcltest::testConstraint notProsody]
            && [::tcltest::testConstraint notMongoose] && [::tcltest::testConstraint notOpenfire]} {
        set pow [probeRoomPow]
        ::tcltest::testConstraint roomPow [expr {$pow eq "pow"}]
        ::tcltest::testConstraint noRoomPow [expr {$pow eq "image"}]
    }

    test muc-captcha-int-ejabberd-image-captcha-is-the-hosts \
        {ejabberd's own captcha-protected room challenges with the image alone (no proof of work in a room's challenge on 26.09): the host hears <Challenge>, answers the key, and romeo is in} \
        -constraints {withServer notProsody notMongoose notOpenfire noRoomPow} \
        -setup { ::test::muc_captcha_int::setup [list $::test::muc_captcha_int::JULIET $::test::muc_captcha_int::ROMEO] } \
        -cleanup { ::test::muc_captcha_int::cleanup } \
        -body {
            variable ROMEO
            variable JULIET
            variable TIMEOUT
            set room [captchaRoom $JULIET]
            set var [namespace current]::_cap
            set $var ""
            set tag [tacky listen captcha <Challenge> -acc $ROMEO [list apply {{var ev} { set $var $ev }} $var]]
            set jvar [namespace current]::_joined
            set $jvar ""
            set jtag [tacky listen muc <Joined> -acc $ROMEO -jid $room [list apply {{v ev} { set $v joined }} $jvar]]
            [tacky client $ROMEO] muc join -jid $room -nick romeo
            wait_var $var $TIMEOUT
            set ev [set $var]
            set ok [wait_call [tacky client $ROMEO] captcha answer -id [dict get $ev -id] \
                -values [list ocr [captchaKey]]]
            wait_var $jvar $TIMEOUT
            tacky unlisten $tag
            tacky unlisten $jtag
            set fv [vars [dict get $ev -form]]
            list [expr {[dict get $ev -from] eq $room}] [dict get $ev -known] [expr {"ocr" in $fv}] \
                [expr {"SHA-256" in $fv}] $ok [set $jvar]
        } -result {1 1 1 0 {} joined}

    # anotherim-js #300: an autojoin room's CAPTCHA left unanswered (the
    # dialog dismissed) is not asked again by the library's own join on the
    # next session, the account disabled and enabled as a restart or a
    # page reload does; the user's own join (force_join) asks it anew, and
    # the answer lets romeo in.
    test muc-captcha-int-ejabberd-autojoin-not-asked-again-after-a-restart \
        {an autojoin room's image CAPTCHA dismissed unanswered: no new <Challenge> and no join after the account is disabled and enabled; force_join gets a new one, answered romeo is in} \
        -constraints {withServer notProsody notMongoose notOpenfire noRoomPow} \
        -setup { ::test::muc_captcha_int::setup [list $::test::muc_captcha_int::JULIET $::test::muc_captcha_int::ROMEO] } \
        -cleanup {
            catch {wait_call [tacky client $::test::muc_captcha_int::ROMEO] bookmarks remove \
                -jid $::test::muc_captcha_int::_bmroom}
            ::test::muc_captcha_int::cleanup
        } \
        -body {
            variable ROMEO
            variable JULIET
            variable TIMEOUT
            set room [captchaRoom $JULIET]
            set ::test::muc_captcha_int::_bmroom $room
            set c [tacky client $ROMEO]
            set n [llength $::test::muc_captcha_int::Challenges]
            $c bookmarks item -jid $room -autojoin 1 -nick romeo
            set end [expr {[clock milliseconds] + $TIMEOUT}]
            while {[llength $::test::muc_captcha_int::Challenges] == $n && [clock milliseconds] < $end} {
                after 100 [list set [namespace current]::tick 1]
                vwait [namespace current]::tick
            }
            set first [lindex $::test::muc_captcha_int::Challenges end]
            $c captcha cancel -id [dict get $first -id]
            set n [llength $::test::muc_captcha_int::Challenges]
            tacky account disable -acc $ROMEO
            set seen [expect_events [list [list message <CatchupDone> -acc $ROMEO -jid ""]]]
            tacky account enable -acc $ROMEO
            wait_expected $seen 30000
            # The room would ask within a second of a join; give it five.
            after 5000 [list set [namespace current]::tick 1]
            vwait [namespace current]::tick
            set c [tacky client $ROMEO]
            set quiet [list [expr {[llength $::test::muc_captcha_int::Challenges] - $n}] \
                [$c muc is_joined -jid $room] [$c muc IsJoining $room]]
            set var [namespace current]::_cap
            set $var ""
            set tag [tacky listen captcha <Challenge> -acc $ROMEO [list apply {{var ev} { set $var $ev }} $var]]
            set jvar [namespace current]::_joined
            set $jvar ""
            set jtag [tacky listen muc <Joined> -acc $ROMEO -jid $room [list apply {{v ev} { set $v joined }} $jvar]]
            $c bookmarks force_join -jid $room
            wait_var $var $TIMEOUT
            set ev [set $var]
            set ok [wait_call $c captcha answer -id [dict get $ev -id] -values [list ocr [captchaKey]]]
            wait_var $jvar $TIMEOUT
            tacky unlisten $tag
            tacky unlisten $jtag
            list [expr {[dict get $first -from] eq $room}] $quiet [expr {[dict get $ev -from] eq $room}] \
                $ok [set $jvar] [$c captcha HostAsked $room]
        } -result {1 {0 0 0} 1 {} joined 0}

    # anotherim-server's patched ejabberd: the room's challenge carries the
    # proof of work, which the library answers with no host answer. The
    # debug tap shows the challenge as it came and the answer as it went.
    test muc-captcha-int-ejabberd-room-proof-of-work-is-solved \
        {ejabberd's own captcha-protected room (patched for captcha_pow) challenges with the proof of work: the library solves it, answers SHA-256 alone to the room, and romeo is in with no <Challenge>} \
        -constraints {withServer notProsody notMongoose notOpenfire roomPow} \
        -setup { ::test::muc_captcha_int::setup [list $::test::muc_captcha_int::JULIET $::test::muc_captcha_int::ROMEO] } \
        -cleanup { ::test::muc_captcha_int::cleanup } \
        -body {
            variable ROMEO
            variable JULIET
            variable TIMEOUT
            set room [captchaRoom $JULIET]
            set ::test::muc_captcha_int::Tapped {}
            set tap [tacky debugtap on -acc $ROMEO]
            set ttag [tacky listen debugtap <Stanza> [list apply {{ev} {
                set st [dict get $ev -stanza]
                set c [::test::muc_captcha_int::child $st captcha]
                if {$c ne ""} {
                    lappend ::test::muc_captcha_int::Tapped [list [dict get $ev -dir] [dict get $st tag] \
                        [::test::muc_captcha_int::attr $st type] \
                        [::test::muc_captcha_int::formVars [::test::muc_captcha_int::child $c x]]]
                }
            }}]]
            set r [joinWait $ROMEO $room romeo]
            tacky unlisten $ttag
            tacky debugtap off -tap $tap
            set in [lsearch -inline -index 0 $::test::muc_captcha_int::Tapped in]
            set out [lsearch -inline -index 0 $::test::muc_captcha_int::Tapped out]
            list $r [llength $::test::muc_captcha_int::Challenges] \
                [lindex $in 1] [expr {"SHA-256" in [lindex $in 3]}] \
                [lindex $out 1] [lindex $out 2] [expr {"SHA-256" in [lindex $out 3]}] [expr {"ocr" in [lindex $out 3]}]
        } -result {joined 0 message 1 iq set 1 0}

    # Since 1.2.15 (lane PW, 2026-11-16): the app follows (MUC/Sub) every
    # room it joins, after each connect too. The patched room challenges a
    # subscribe as it does a join and keeps one held stanza per full JID: a
    # subscribe sent beside the join displaced it and the join never
    # completed; and a subscriber let through the CAPTCHA kills an ejabberd
    # 26.09 room at its next stanza (its handle_info takes the subscribe's
    # reply for the room's state). Now the subscribe waits for the join, its
    # challenge is not answered and the subscribe fails: romeo is in, the
    # host was asked nothing, and the room still carries juliet's message.
    test muc-captcha-int-ejabberd-join-and-follow-together \
        {a join and a MUC/Sub subscribe to the patched captcha-protected room at once: romeo is in, the subscribe is answered with no <Challenge> -- refused on the room's CAPTCHA, or taken where the room waives it for an occupant (ejabberd #4659) -- and the room lives on} \
        -constraints {withServer notProsody notMongoose notOpenfire roomPow} \
        -setup { ::test::muc_captcha_int::setup [list $::test::muc_captcha_int::JULIET $::test::muc_captcha_int::ROMEO] } \
        -cleanup { ::test::muc_captcha_int::cleanup } \
        -body {
            variable ROMEO
            variable JULIET
            variable TIMEOUT
            set room [captchaRoom $JULIET]
            set c [tacky client $ROMEO]
            set var [namespace current]::_sub
            set $var ""
            set jvar [namespace current]::_joined
            set $jvar ""
            set jtag [tacky listen muc <Joined> -acc $ROMEO -jid $room [list apply {{v ev} { set $v joined }} $jvar]]
            $c muc join -jid $room -nick romeo
            $c mucsub subscribe -jid $room -nick romeo \
                -command [list apply {{v r} { set $v subscribed }} $var] \
                -onerror [list apply {{v e} { set $v $e }} $var]
            wait_var $jvar $TIMEOUT
            wait_var $var $TIMEOUT
            tacky unlisten $jtag
            [tacky client $JULIET] message send -chat ${room}?join -body "still here"
            set said ""
            set end [expr {[clock milliseconds] + $TIMEOUT}]
            while {$said eq "" && [clock milliseconds] < $end} {
                after 200 [list set [namespace current]::tick 1]
                vwait [namespace current]::tick
                foreach m [wait_call $c message history -chat ${room}?join -limit 20] {
                    if {[string first "still here" $m] >= 0} { set said "still here" }
                }
            }
            # A room with ejabberd #4659 (production's patch deb since
            # 2026-11-18) waives the CAPTCHA for an occupant's subscribe and
            # takes it; one without it challenges it, and the subscribe fails.
            # Either way the subscribe is answered, nothing reaches the host,
            # and the room lives on.
            set got [set $var]
            set answered [expr {$got in {subscribed {The room asks a CAPTCHA to subscribe}}}]
            list [set $jvar] $answered [$c muc is_joined -jid $room] \
                [expr {[$c mucsub subscribed -jid $room] == ($got eq "subscribed")}] \
                [llength $::test::muc_captcha_int::Challenges] $said
        } -result {joined 1 1 1 0 {still here}}

    componentDown
}
