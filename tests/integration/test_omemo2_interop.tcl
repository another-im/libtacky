# OMEMO 2 interop against real peers: the omemo-bot container's three bots
# (tests/servers/omemo-bot, with_bot.sh), each a python-omemo client of one
# kind --
#
#   OMEMO_BOT_LEGACY_JID  bot@       legacy  OMEMO 0.3 alone, as Gajim
#   OMEMO_BOT_V2_JID      bot-v2@    v2      OMEMO 2 alone (urn:xmpp:omemo:2
#                                            with XEP-0420), as Kaidan
#   OMEMO_BOT_DUAL_JID    bot-dual@  dual    both, as Conversations with v2
#
# -- and our account omemo2@example.local (tests/servers/_lib.sh USERS, an
# account of its own so the other suites' dead device ids stay off it).
#
# A bot answers "INFO:<text>" with "INFO:<text> rx=<p> got=<list>": rx the
# version that opened our message, got the versions of every <encrypted/>
# our stanza carried, in order. In a room it answers every live message
# with "[<bot> rx=<p> got=<list>] <text>". What we put on the wire and what
# the bot's answer carried are read off our account's XML console
# (`account xml_console`, `account <XmlConsole>`): the <encrypted/>
# elements of the stanza, in order, as profiles.
#
# Constraints: withServer (tests/run.tcl -integration), botLegacy / botV2 /
# botDual (with_bot.sh exported that bot), omemo2 (this build speaks OMEMO
# 2: the binding seals under `-profile v2` and the omemo module lists v2
# among its profiles). Every case that needs OMEMO 2 to pass carries
# omemo2; the others pass on a legacy-only build too.
# protocols: omemo

package require tcltest
package require tacky::testhelpers
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace import ::tcltest::*

namespace eval ::test::omemo2_int {

    variable HOST    example.local
    variable TIMEOUT 20000
    variable ME      omemo2@example.local
    variable PASS    omemo2pass

    proc envJid {args} {
        foreach v $args {
            if {[info exists ::env($v)] && $::env($v) ne ""} { return $::env($v) }
        }
        return ""
    }
    proc user {jid} { lindex [split $jid @] 0 }
    variable LEGACY [envJid OMEMO_BOT_LEGACY_JID OMEMO_BOT_JID]
    variable V2     [envJid OMEMO_BOT_V2_JID]
    variable DUAL   [envJid OMEMO_BOT_DUAL_JID]

    # The namespaces of <encrypted/>, as profiles.
    variable NS {
        eu.siacs.conversations.axolotl legacy
        urn:xmpp:omemo:2               v2
    }

    # Whether this build speaks OMEMO 2: the binding seals under the v2
    # profile (Contract A) and the omemo module counts v2 among the
    # profiles it speaks (PROFILES, while that variable is how it says so).
    proc v2Spoken {} {
        if {[catch {package require tacky::omemo}]} { return 0 }
        if {[catch {::tacky::omemo::ratchet::payload::seal x -profile v2}]} { return 0 }
        if {[info exists ::xmpp::client::omemo::PROFILES]
                && "v2" ni $::xmpp::client::omemo::PROFILES} { return 0 }
        return 1
    }
    testConstraint botLegacy [expr {$LEGACY ne ""}]
    testConstraint botV2     [expr {$V2 ne ""}]
    testConstraint botDual   [expr {$DUAL ne ""}]
    testConstraint omemo2    [v2Spoken]

    variable Seq 0
    variable Console {}
    variable ConsoleTag ""

    # ---- waiting ----------------------------------------------------------

    proc pause {ms} {
        set v [namespace current]::_tick[incr [namespace current]::Seq]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
        unset $v
    }

    # Evaluate $cond in the caller until it holds or $ms pass; its last
    # value (1 when it held).
    proc waitFor {cond {ms 0}} {
        variable TIMEOUT
        if {$ms == 0} { set ms $TIMEOUT }
        set deadline [expr {[clock milliseconds] + $ms}]
        while {1} {
            if {[uplevel 1 [list expr $cond]]} { return 1 }
            if {[clock milliseconds] >= $deadline} { return 0 }
            pause 200
        }
    }

    # Run $script and wait for an incoming message in $chat (as $acc sees
    # it on the main front end) whose text starts with $prefix; its text,
    # or "timeout".
    proc awaitText {chat prefix script {ms 0}} {
        variable ME
        variable TIMEOUT
        if {$ms == 0} { set ms $TIMEOUT }
        set var [namespace current]::_text[incr [namespace current]::Seq]
        set $var ""
        set tag [tacky listen message <New> -acc $ME -jid $chat [list apply {{var prefix ev} {
            set m [dict get $ev -message]
            if {[dict get $m is_outgoing]} return
            set text [string trimright [::test::helpers::msgText $m]]
            if {[string first $prefix $text] == 0 && [set $var] eq ""} { set $var $text }
        }} $var $prefix]]
        uplevel 1 $script
        catch {wait_var $var $ms}
        tacky unlisten $tag
        set text [set $var]
        unset $var
        expr {$text eq "" ? "timeout" : $text}
    }

    # Every incoming text in $chat starting with one of $prefixes, until
    # each has been seen once or $ms pass: {prefix text ...}, "timeout"
    # for one not seen.
    proc awaitTexts {chat prefixes script {ms 0}} {
        variable ME
        variable TIMEOUT
        if {$ms == 0} { set ms $TIMEOUT }
        set var [namespace current]::_texts[incr [namespace current]::Seq]
        set $var [dict create]
        set done ${var}_done
        set $done 0
        set tag [tacky listen message <New> -acc $ME -jid $chat [list apply {{var done prefixes ev} {
            set m [dict get $ev -message]
            if {[dict get $m is_outgoing]} return
            set text [string trimright [::test::helpers::msgText $m]]
            foreach p $prefixes {
                if {[string first $p $text] == 0 && ![dict exists [set $var] $p]} {
                    dict set $var $p $text
                }
            }
            if {[dict size [set $var]] == [llength $prefixes]} { set $done 1 }
        }} $var $done $prefixes]]
        uplevel 1 $script
        catch {wait_var $done $ms}
        tacky unlisten $tag
        set out {}
        foreach p $prefixes {
            lappend out $p [dict getdef [set $var] $p timeout]
        }
        unset $var $done
        return $out
    }

    # ---- the console -----------------------------------------------------

    proc OnConsole {ev} {
        variable Console
        lappend Console [list [dict get $ev -dir] [dict get $ev -xml]]
    }

    proc consoleMark {} {
        variable Console
        llength $Console
    }

    # The value of attribute $name on the root element of $xml, or "".
    proc rootAttr {xml name} {
        if {![regexp {^\s*<[^\s>/]+([^>]*)>} $xml -> attrs]} { return "" }
        if {[regexp "\\s${name}=(?:'(\[^'\]*)'|\"(\[^\"\]*)\")" " $attrs" -> a b]} {
            return "$a$b"
        }
        return ""
    }

    # The profiles of the <encrypted/> elements of a stanza, in order.
    proc profilesIn {xml} {
        variable NS
        set out {}
        foreach {- a b} [regexp -all -inline {<encrypted\s[^>]*xmlns=(?:'([^']*)'|"([^"]*)")} $xml] {
            set ns "$a$b"
            if {[dict exists $NS $ns]} { lappend out [dict get $NS $ns] }
        }
        return $out
    }

    # The profiles of the <encrypted/> elements in $xml that carry a key for
    # one of $peer's devices, in order: what the peer was written under,
    # whatever our own other devices got beside it (each of ours gets the
    # best version it speaks, and every test leaves a device of ours behind
    # on both lists, so a stanza to a legacy peer carries a :2 element for
    # them).
    proc peerProfilesIn {xml peer} {
        variable ME
        variable NS
        set devs [lmap row [[tacky client $ME] omemo trust_list -jid $peer] { dict get $row device }]
        set out {}
        foreach el [regexp -all -inline {<encrypted\s.*?</encrypted>} $xml] {
            if {![regexp {xmlns=(?:'([^']*)'|"([^"]*)")} $el - a b]} continue
            if {![dict exists $NS "$a$b"]} continue
            set rids [regexp -all -inline {rid=['"]([0-9]+)['"]} $el]
            foreach {- rid} $rids {
                if {$rid in $devs} { lappend out [dict get $NS "$a$b"]; break }
            }
        }
        return $out
    }

    # The text of the <encrypted/> element of profile $p in $xml, or "".
    proc encryptedOf {xml p} {
        set ns [expr {$p eq "v2" ? "urn:xmpp:omemo:2" : "eu.siacs.conversations.axolotl"}]
        set re "<encrypted\\s\[^>\]*xmlns=\['\"\][string map {. \\.} $ns]\['\"\].*?</encrypted>"
        if {[regexp $re $xml whole]} { return $whole }
        return ""
    }

    # The message stanzas since console mark $mark: $dir (in, out) whose
    # `to` (out) or `from` (in) has the bare JID $peer, carrying an OMEMO
    # payload (not a key transport or heartbeat); their XML, oldest first.
    proc stanzas {mark dir peer} {
        variable Console
        set out {}
        foreach line [lrange $Console $mark end] {
            lassign $line d xml
            if {$d ne $dir || ![string match "<message*" [string trimleft $xml]]} continue
            set who [rootAttr $xml [expr {$dir eq "out" ? "to" : "from"}]]
            if {[jid bare $who] ne $peer} continue
            if {[profilesIn $xml] eq "" || ![string match *<payload* $xml]} continue
            lappend out $xml
        }
        return $out
    }

    # ---- set-up ----------------------------------------------------------

    proc setup {} {
        variable HOST
        variable ME
        variable PASS
        variable TIMEOUT
        variable Console {}
        variable ConsoleTag
        tacky account add -acc $ME -password $PASS -domain $HOST -username omemo2
        tacky account enable -acc $ME
        wait_events [list \
            [list conn <State> -acc $ME -state connected] \
            [list message <CatchupDone> -acc $ME -jid ""]] $TIMEOUT
        set c [tacky client $ME]
        if {![waitFor {[$c omemo device_id] ne "" && [$c omemo device_id] != 0}]} {
            error "our OMEMO identity never came up"
        }
        # Our device on our own lists of every profile, as the server has
        # them: each list goes out only once that profile's bundle is up, so
        # a peer told of the device finds its bundles. Talking to a bot
        # before that raced it: a dual bot that learnt the device from one
        # list and fetched the other profile's bundle too early held a key
        # that was not ours (MongooseIM, 2026-10-21, once every earlier
        # session of the account had closed for good rather than linger).
        if {![waitFor {[ownProfiles $c] == [llength $::xmpp::client::omemo::PROFILES]}]} {
            error "our device never reached our own lists of every profile"
        }
        tacky account xml_console -acc $ME -enabled 1
        set ConsoleTag [tacky listen account <XmlConsole> -acc $ME ::test::omemo2_int::OnConsole]
    }

    # How many profiles' lists, as the server sent them back, carry our own
    # device.
    proc ownProfiles {c} {
        variable ME
        set dev [$c omemo device_id]
        foreach row [$c omemo trust_list -jid $ME] {
            if {[dict get $row device] == $dev} { return [llength [dict get $row profiles]] }
        }
        return 0
    }

    proc cleanup {} {
        variable ConsoleTag
        if {$ConsoleTag ne ""} { catch {tacky unlisten $ConsoleTag} }
        set ConsoleTag ""
        if {[info commands ::tacky2] ne ""} { catch {::tacky2 destroy} }
    }

    # Warm OMEMO for $peer: its device lists and bundles fetched.
    proc prepare {peer} {
        variable ME
        set c [tacky client $ME]
        set v [namespace current]::_prep[incr [namespace current]::Seq]
        set $v 0
        $c omemo prepare_chat -jid $peer -command [list apply {{v args} { set $v 1 }} $v]
        if {![set $v]} { catch {wait_var $v 15000} }
        unset $v
    }

    # Send $body to $peer and wait for the answer starting with $prefix:
    # {sent <profiles of our stanza> answer <text> answered <profiles of the
    # answer's stanza>}.
    proc exchange {peer body prefix} {
        variable ME
        prepare $peer
        set mark [consoleMark]
        set text [awaitText $peer $prefix {
            tacky message send -acc $::test::omemo2_int::ME -chat $peer -body $body
        }]
        set sent [lindex [stanzas $mark out $peer] 0]
        set answer [lindex [stanzas $mark in $peer] end]
        list sent [peerProfilesIn $sent $peer] answer $text answered [profilesIn $answer]
    }

    # The OMEMO profiles each of $peer's devices speaks, as trust_list says,
    # one entry per distinct set, sorted.
    proc deviceProfiles {peer} {
        variable ME
        set c [tacky client $ME]
        lsort -unique [lmap row [$c omemo trust_list -jid $peer] {
            dict get $row profiles
        }]
    }

    # The newest row of $chat on client $c whose text is $body, or "".
    proc rowWithBody {c chat body} {
        set rows [dict get [$c message messagestore get latest $chat 200] messages]
        foreach m [lreverse $rows] {
            if {[string trimright [::test::helpers::msgText $m]] eq $body} { return $m }
        }
        return ""
    }

    # A members-only, non-anonymous room of ours (eligible for OMEMO) with
    # every JID of $members a member, invited and present.
    proc makeRoom {members} {
        variable ME
        variable Seq
        set room "o2-[incr Seq]-[clock milliseconds]@conference.example.local"
        set c [tacky client $ME]
        set v [namespace current]::_join[incr Seq]
        set $v ""
        set tag [tacky listen muc <Joined> -acc $ME -jid $room [list apply {{v args} { set $v 1 }} $v]]
        $c muc join -jid $room -nick me
        wait_var $v 15000
        tacky unlisten $tag
        unset $v
        set form [wait_call $c muc get_config -jid $room]
        set form [::tacky::forms::apply $form \
            {muc#roomconfig_membersonly 1 muc#roomconfig_whois anyone}]
        wait_call $c muc set_config -jid $room -form $form
        foreach m $members {
            wait_call $c muc affiliation -jid $room -target $m -affiliation member
            $c muc invite -jid $room -to $m -reason "OMEMO 2 interop"
        }
        set present [list apply {{room members} {
            set here {}
            foreach p [dict get [tacky muc people -acc $::test::omemo2_int::ME -jid $room] people] {
                if {[dict get $p present]} { lappend here [dict get $p jid] }
            }
            foreach m $members { if {$m ni $here} { return 0 } }
            return 1
        }} $room $members]
        if {![waitFor {[{*}$present]}]} {
            error "not every member joined $room: [tacky muc people -acc $ME -jid $room]"
        }
        if {![waitFor {[dict get [$c omemo room_status -jid $room] eligible]}]} {
            error "$room never became eligible: [$c omemo room_status -jid $room]"
        }
        foreach m $members { prepare $m }
        return $room
    }

    # Our second device: another backend (::tacky2) signed in to the same
    # account, its own transient store and so its own OMEMO identity. Its
    # events reach the main front end's listeners too (one `tacky emit`),
    # so what it holds is read from its own client. Answers that client
    # once its device is on our device list as the main device sees it.
    proc secondDevice {} {
        variable HOST
        variable ME
        variable PASS
        tacky_type create ::tacky2 -transient 1 \
            {*}[tacky_backend_args [tacky_test_backend]] {*}[server_args backend]
        ::tacky2 setting set -key messages_from_strangers -value 1
        ::tacky2 account add -acc $ME -password $PASS -domain $HOST -username omemo2
        ::tacky2 account enable -acc $ME
        set c2 [::tacky2 client $ME]
        if {![waitFor {[$c2 omemo device_id] ne "" && [$c2 omemo device_id] != 0}]} {
            error "the second device's OMEMO identity never came up"
        }
        set c [tacky client $ME]
        set dev2 [$c2 omemo device_id]
        if {![waitFor {$dev2 in [$c omemo device_list -jid $ME]}]} {
            error "the second device $dev2 never reached our device list"
        }
        return $c2
    }

    set common [concat {-constraints withServer} \
        [tacky_env -backend-args [server_args backend] \
            -extra-setup { ::test::omemo2_int::setup } \
            -extra-cleanup { ::test::omemo2_int::cleanup }]]

    proc with {args} {
        variable common
        set c $common
        lset c 1 [concat [lindex $c 1] $args]
        return $c
    }

    # ---- 1:1 with each kind of peer --------------------------------------

    test omemo2-int-legacy-peer \
        {a Gajim-like peer (OMEMO 0.3 only) reads us under legacy and we read it} \
        {*}[with botLegacy] -body {
            ::test::omemo2_int::exchange $::test::omemo2_int::LEGACY \
                "INFO:to legacy" "INFO:to legacy"
        } -result {sent legacy answer {INFO:to legacy rx=legacy got=legacy} answered legacy}

    test omemo2-int-legacy-peer-devices \
        {the legacy peer's devices speak legacy alone} \
        {*}[with botLegacy] -body {
            ::test::omemo2_int::prepare $::test::omemo2_int::LEGACY
            ::test::omemo2_int::deviceProfiles $::test::omemo2_int::LEGACY
        } -result {legacy}

    test omemo2-int-v2-peer \
        {a Kaidan-like peer (OMEMO 2 only) reads us under v2, with XEP-0420, and we read it} \
        {*}[with botV2 omemo2] -body {
            ::test::omemo2_int::exchange $::test::omemo2_int::V2 \
                "INFO:to v2" "INFO:to v2"
        } -result {sent v2 answer {INFO:to v2 rx=v2 got=v2} answered v2}

    test omemo2-int-v2-peer-devices \
        {the v2 peer's devices speak v2 alone} \
        {*}[with botV2 omemo2] -body {
            ::test::omemo2_int::prepare $::test::omemo2_int::V2
            ::test::omemo2_int::deviceProfiles $::test::omemo2_int::V2
        } -result {v2}

    # An album (since 1.3.0-rc1) to a peer on OMEMO 2 alone keeps its form
    # sealed: the announcement, three source messages and the caption, each
    # an OMEMO 2 envelope. The bot does not know albums; it answers what it
    # opened (CONTENT:, bot.py): the announcement's three shares, each
    # source's <attach-to/> and <sources/>, the caption's <attach-to/>. On
    # the wire nothing of the album stands beside the ciphertext.
    test omemo2-int-v2-peer-album-sealed \
        {an album to a Kaidan-like peer (OMEMO 2 only) goes as four envelopes and the caption's, each opened by the peer to the album's parts, nothing of them in the clear} \
        {*}[with botV2 omemo2] -body {
            set peer $::test::omemo2_int::V2
            set me $::test::omemo2_int::ME
            # One exchange first: the bot learns this device and the session
            # is set both ways, so its five answers, written at once, are
            # not raced by its own device-list update (bot.py answers them
            # concurrently).
            ::test::omemo2_int::exchange $peer "INFO:album warm-up" "INFO:album warm-up"
            set files [lmap n {a b c} i {1 2 3} {
                dict create url "aesgcm://up.example/x/$n.jpg#[string repeat 0$i 12][string repeat cd 32]" \
                    name $n.jpg size [expr {$i * 10}] mime image/jpeg \
                    hash [binary encode base64 [string repeat $i 32]]
            }]
            set var ::test::omemo2_int::_album
            set $var {}
            set tag [tacky listen message <New> -acc $me -jid $peer [list apply {{var ev} {
                set m [dict get $ev -message]
                if {[dict get $m is_outgoing]} return
                set text [string trimright [::test::helpers::msgText $m]]
                if {[string match CONTENT:* $text]} { lappend $var $text }
            }} $var]]
            set mark [::test::omemo2_int::consoleMark]
            tacky message send_album -acc $me -chat $peer -files $files -caption "album caption"
            ::test::omemo2_int::waitFor {[llength [set ::test::omemo2_int::_album]] >= 5}
            tacky unlisten $tag
            set got [set $var]
            set sent [::test::omemo2_int::stanzas $mark out $peer]
            set clear {}
            foreach xml $sent {
                regsub -all {<encrypted\s.*?</encrypted>} $xml {} rest
                foreach w {file-sharing urn:xmpp:sfs attach-to aesgcm "album caption" esfs up.example} {
                    if {[string first $w $rest] >= 0} { lappend clear $w }
                }
            }
            list sent [llength $sent] \
                [lsort -unique [lmap x $sent { ::test::omemo2_int::peerProfilesIn $x $peer }]] \
                clear [lsort -unique $clear] \
                shares [llength [lsearch -all $got "*file-sharing=3*"]] \
                sources [llength [lsearch -all $got "*attach-to=1*sources=1*"]] \
                caption [llength [lmap t $got { if {![string match *attach-to=1* $t] || [string match *sources=* $t]} continue; set t }]] \
                rx [lsort -unique [lmap t $got { lindex [split $t] end }]]
        } -result {sent 5 v2 clear {} shares 1 sources 3 caption 1 rx rx=v2}

    test omemo2-int-dual-peer \
        {a peer that speaks both is spoken to in v2, and answers in v2} \
        {*}[with botDual omemo2] -body {
            ::test::omemo2_int::exchange $::test::omemo2_int::DUAL \
                "INFO:to dual" "INFO:to dual"
        } -result {sent v2 answer {INFO:to dual rx=v2 got=v2} answered v2}

    test omemo2-int-dual-peer-devices \
        {the dual peer's devices speak both, newest first} \
        {*}[with botDual omemo2] -body {
            ::test::omemo2_int::prepare $::test::omemo2_int::DUAL
            ::test::omemo2_int::deviceProfiles $::test::omemo2_int::DUAL
        } -result {{v2 legacy}}

    test omemo2-int-dual-peer-roundtrips \
        {plain echoes both ways: three messages to the dual peer, three answers} \
        {*}[with botDual] -body {
            set peer $::test::omemo2_int::DUAL
            ::test::omemo2_int::prepare $peer
            set out {}
            foreach body {one "два" "\U0001F44B three"} {
                lappend out [::test::omemo2_int::awaitText $peer $body {
                    tacky message send -acc $::test::omemo2_int::ME -chat $peer -body $body
                }]
            }
            set out
        } -result [list one "два" "\U0001F44B three"]

    # ---- omemo mode (XEP-0384 per-chat choice; auto by default) ----------

    test omemo2-int-mode-default-auto {a chat's mode is auto until set} \
        {*}[with botDual omemo2] -body {
            tacky omemo mode -acc $::test::omemo2_int::ME -jid $::test::omemo2_int::DUAL
        } -result auto

    test omemo2-int-mode-legacy-to-dual \
        {mode legacy speaks OMEMO 0.3 even to a peer that speaks both, which answers under the best both speak (the mode is what we write)} \
        {*}[with botDual omemo2] -body {
            set peer $::test::omemo2_int::DUAL
            tacky omemo set_mode -acc $::test::omemo2_int::ME -jid $peer -mode legacy
            list mode [tacky omemo mode -acc $::test::omemo2_int::ME -jid $peer] \
                {*}[::test::omemo2_int::exchange $peer "INFO:forced legacy" "INFO:forced legacy"]
        } -result {mode legacy sent legacy answer {INFO:forced legacy rx=legacy got=legacy} answered v2}

    test omemo2-int-mode-modern-to-v2 \
        {mode modern speaks OMEMO 2 to a v2 peer} \
        {*}[with botV2 omemo2] -body {
            set peer $::test::omemo2_int::V2
            tacky omemo set_mode -acc $::test::omemo2_int::ME -jid $peer -mode modern
            ::test::omemo2_int::exchange $peer "INFO:modern" "INFO:modern"
        } -result {sent v2 answer {INFO:modern rx=v2 got=v2} answered v2}

    test omemo2-int-mode-modern-refuses-legacy-peer \
        {mode modern refuses a peer whose devices speak 0.3 alone: the send fails closed} \
        {*}[with botLegacy omemo2] -body {
            set c [tacky client $::test::omemo2_int::ME]
            set peer $::test::omemo2_int::LEGACY
            ::test::omemo2_int::prepare $peer
            tacky omemo set_mode -acc $::test::omemo2_int::ME -jid $peer -mode modern
            set mark [::test::omemo2_int::consoleMark]
            tacky message send -acc $::test::omemo2_int::ME -chat $peer -body "modern only"
            ::test::omemo2_int::waitFor {[set row [::test::omemo2_int::rowWithBody $c $peer "modern only"]] ne ""
                && [dict get $row server_status] eq "failed"} 10000
            set row [::test::omemo2_int::rowWithBody $c $peer "modern only"]
            list status [dict get $row server_status] \
                on_the_wire [llength [::test::omemo2_int::stanzas $mark out $peer]]
        } -result {status failed on_the_wire 0}

    # ---- a room with a Kaidan and a Gajim in it ---------------------------

    test omemo2-int-room-legacy-member \
        {a room with a legacy-only member: our message carries legacy, its answer reads} \
        {*}[with botLegacy] -body {
            set bot $::test::omemo2_int::LEGACY
            set room [::test::omemo2_int::makeRoom [list $bot]]
            set mark [::test::omemo2_int::consoleMark]
            set nick [::test::omemo2_int::user $bot]
            set got [::test::omemo2_int::awaitTexts $room?join [list "\[$nick "] {
                tacky message send -acc $::test::omemo2_int::ME -chat $room?join -body "room hello"
            }]
            # What the bot says our stanza carried (got=) names the :2
            # element our other devices get beside its own; only what it
            # read (rx=) is its own.
            regsub { got=[^\]]*} [lindex $got 1] {} answer
            list sent [::test::omemo2_int::peerProfilesIn \
                    [lindex [::test::omemo2_int::stanzas $mark out $room] 0] $bot] \
                answer $answer
        } -result [list sent legacy answer {[bot rx=legacy] room hello}]

    test omemo2-int-room-v2-and-legacy \
        {one message to a room with a v2-only and a legacy-only member reads for both (two <encrypted/>), and both answers read} \
        {*}[with botLegacy botV2 omemo2] -body {
            set legacy $::test::omemo2_int::LEGACY
            set v2 $::test::omemo2_int::V2
            set room [::test::omemo2_int::makeRoom [list $legacy $v2]]
            set mark [::test::omemo2_int::consoleMark]
            set got [::test::omemo2_int::awaitTexts $room?join \
                    [list "\[[::test::omemo2_int::user $legacy] " "\[[::test::omemo2_int::user $v2] "] {
                tacky message send -acc $::test::omemo2_int::ME -chat $room?join -body "both of you"
            }]
            set c [tacky client $::test::omemo2_int::ME]
            list sent [::test::omemo2_int::profilesIn \
                    [lindex [::test::omemo2_int::stanzas $mark out $room] 0]] \
                legacy_answer [lindex $got 1] v2_answer [lindex $got 3] \
                profile [dict get [$c omemo room_status -jid $room] profile]
        } -result [list sent {legacy v2} \
            legacy_answer {[bot rx=legacy got=legacy,v2] both of you} \
            v2_answer {[bot-v2 rx=v2 got=legacy,v2] both of you} \
            profile v2]

    # Issue 12: a member with no OMEMO device does not stop the room; the
    # bot gets the message, our row names whom it left out.
    test omemo2-int-room-member-without-omemo-is-left-out \
        {a room with a legacy bot and a member who has no OMEMO device: the bot reads our message, the row names the other member as left out, and the send does not fail} \
        {*}[with botLegacy] -body {
            set bot $::test::omemo2_int::LEGACY
            set none search6b@$::test::omemo2_int::HOST
            set c [tacky client $::test::omemo2_int::ME]
            set room [::test::omemo2_int::makeRoom [list $bot]]
            wait_call $c muc affiliation -jid $room -target $none -affiliation member
            ::test::omemo2_int::waitFor {$none in [lmap m [dict get [$c omemo room_status -jid $room] members] {
                dict get $m jid
            }]}
            set nick [::test::omemo2_int::user $bot]
            set got [::test::omemo2_int::awaitTexts $room?join [list "\[$nick "] {
                tacky message send -acc $::test::omemo2_int::ME -chat $room?join -body "partial room"
            }]
            regsub { got=[^\]]*} [lindex $got 1] {} answer
            set row [::test::omemo2_int::rowWithBody $c $room?join "partial room"]
            list answer $answer status [expr {[dict get $row server_status] ne "failed"}] \
                left_out [dict getdef $row omemo_left_out {}] \
                unreachable [dict get [$c omemo room_status -jid $room] unreachable]
        } -result [list answer {[bot rx=legacy] partial room} status 1 \
            left_out [list search6b@example.local] \
            unreachable [list [list jid search6b@example.local reason no_devices]]]

    # ---- group-call invites (XEP-0482) inside the envelope ---------------

    # Interop#1 S1 (since 1.2.1): in a chat whose OMEMO is on, `groupcall
    # invite` goes inside an OMEMO 2 envelope to the peer's :2 devices, with
    # nothing of the invite beside the ciphertext, and is refused to a peer
    # whose devices speak 0.3 alone. Answers the profiles keyed for the
    # peer's devices, whether the call-invites namespace shows anywhere in
    # the stanza, and the error code of a refusal.
    proc callInvite {peer} {
        variable ME
        prepare $peer
        set mark [consoleMark]
        set room "call-[incr [namespace current]::Seq]@conference.example.local"
        if {[catch {tacky groupcall invite -acc $ME -jid $room -to $peer} err opts]} {
            pause 1000
            # Any message to the peer at all, sealed or in the clear.
            variable Console
            set wire 0
            foreach line [lrange $Console $mark end] {
                lassign $line d xml
                if {$d eq "out" && [string match "<message*" [string trimleft $xml]]
                        && [jid bare [rootAttr $xml to]] eq $peer} { incr wire }
            }
            return [list refused [dict get $opts -errorcode] on_the_wire $wire]
        }
        waitFor {[llength [stanzas $mark out $peer]] > 0}
        set sent [lindex [stanzas $mark out $peer] 0]
        # Beside the ciphertext: since 1.2.4 XEP-0384's fallback body (an
        # invite rings: a push service wakes for an OMEMO message with a
        # body), the XEP-0380 marker and <store/>, nothing of the call.
        regsub -all {<encrypted\s.*?</encrypted>} $sent "" outer
        set tags [lmap {- t} [regexp -all -inline {<([A-Za-z][A-Za-z0-9_-]*)[\s/>]} $outer] { set t }]
        set text ""
        regexp {<body[^>]*>([^<]*)</body>} $outer -> text
        set text [string map {&apos; ' &quot; \" &lt; < &gt; > &amp; &} $text]
        list sent [peerProfilesIn $sent $peer] \
            clear [expr {[string first urn:xmpp:call-invites:0 $sent] >= 0}] \
            outer [lrange $tags 1 end] \
            fallback [expr {$text eq $::xmpp::client::omemo::FALLBACK_BODY}]
    }

    test omemo2-int-groupcall-invite-v2-peer \
        {a call invite to a Kaidan-like peer goes inside the OMEMO 2 envelope, nothing of it in the clear: beside it XEP-0384's fallback body, the marker and <store/>} \
        {*}[with botV2 omemo2] -body {
            ::test::omemo2_int::callInvite $::test::omemo2_int::V2
        } -result {sent v2 clear 0 outer {body encryption store} fallback 1}

    test omemo2-int-groupcall-invite-dual-peer \
        {a call invite to a peer that speaks both goes to its OMEMO 2 device alone, inside the envelope, the fallback body, the marker and <store/> beside it} \
        {*}[with botDual omemo2] -body {
            ::test::omemo2_int::callInvite $::test::omemo2_int::DUAL
        } -result {sent v2 clear 0 outer {body encryption store} fallback 1}

    test omemo2-int-groupcall-invite-legacy-peer-refused \
        {a call invite to a Gajim-like peer (OMEMO 0.3 alone) is refused, nothing sent} \
        {*}[with botLegacy] -body {
            ::test::omemo2_int::callInvite $::test::omemo2_int::LEGACY
        } -result {refused {TACKY GROUPCALL ENCRYPTED} on_the_wire 0}

    # ---- our own second device -------------------------------------------

    # Two libtacky clients on one account: what the first sends to a peer
    # is copied to the second (XEP-0280), keyed for its device in the same
    # stanza, and the second decrypts it; the peer's answer, encrypted to
    # every device of ours, reads there too.
    proc carbonCase {peer profile body} {
        variable ME
        set c [tacky client $ME]
        set c2 [secondDevice]
        set dev2 [$c2 omemo device_id]
        prepare $peer
        set mark [consoleMark]
        set answer [awaitText $peer $body {
            tacky message send -acc $::test::omemo2_int::ME -chat $peer -body $body
        }]
        set sent [lindex [stanzas $mark out $peer] 0]
        set keyed [regexp "rid=\['\"\]$dev2\['\"\]" $sent]
        set copy [expr {[waitFor {[rowWithBody $c2 $peer $body] ne ""}]
            ? [dict get [rowWithBody $c2 $peer $body] is_outgoing] : "none"}]
        set want [string trimright $answer]
        set answered [expr {[waitFor {[rowWithBody $c2 $peer $want] ne ""}] ? "read" : "none"}]
        list sent [peerProfilesIn $sent $peer] keyed_for_second $keyed \
            second_has_copy_outgoing $copy second_reads_answer $answered
    }

    test omemo2-int-second-device-carbon-legacy \
        {our second device decrypts the carbon of a legacy message, and the peer's answer} \
        {*}[with botLegacy] -body {
            ::test::omemo2_int::carbonCase $::test::omemo2_int::LEGACY legacy "INFO:carbon legacy"
        } -result {sent legacy keyed_for_second 1 second_has_copy_outgoing 1 second_reads_answer read}

    test omemo2-int-second-device-carbon-v2 \
        {our second device decrypts the carbon of a v2 message (keyed under v2), and the peer's answer} \
        {*}[with botV2 omemo2] -body {
            ::test::omemo2_int::carbonCase $::test::omemo2_int::V2 v2 "INFO:carbon v2"
        } -result {sent v2 keyed_for_second 1 second_has_copy_outgoing 1 second_reads_answer read}

    # The other way round (r14, 2026-11-19): the device added last writes,
    # and the one that was there first reads its carbon -- and its own next
    # send, a sealed receipt or a message, is keyed for the new one. A
    # first device whose list of ours missed the new one (a lost +notify,
    # a publish of ours that crossed the new one's) is put right by the new
    # device's first message (XEP-0384 §6).
    test omemo2-int-new-device-writes-and-the-first-reads \
        {a message from our newly added device reads on the device that was there before it, and that device's next send is keyed for the new one} \
        {*}[with botV2 omemo2] -body {
            set peer $::test::omemo2_int::V2
            set c [tacky client $::test::omemo2_int::ME]
            set c2 [::test::omemo2_int::secondDevice]
            set dev2 [$c2 omemo device_id]
            ::test::omemo2_int::prepare $peer
            set body "INFO:from the new device"
            ::tacky2 message send -acc $::test::omemo2_int::ME -chat $peer -body $body
            set read [expr {[::test::omemo2_int::waitFor {
                [::test::omemo2_int::rowWithBody $c $peer $body] ne ""}] ? "read" : "none"}]
            set mark [::test::omemo2_int::consoleMark]
            set back "INFO:from the first device"
            ::test::omemo2_int::awaitText $peer $back {
                tacky message send -acc $::test::omemo2_int::ME -chat $peer -body $back
            }
            set sent [lindex [::test::omemo2_int::stanzas $mark out $peer] 0]
            list first_reads $read keyed_for_new [regexp "rid=\['\"\]$dev2\['\"\]" $sent]
        } -result {first_reads read keyed_for_new 1}

    # Which resource each of our devices last sent from (r14 SF2, since
    # 1.3.0): a host's own sessions list pairs a session with its OMEMO
    # key by it, every another.im install labelling itself alike. The
    # second device writes; the first, reading its carbon, names the
    # second's bound resource in its row of our list.
    test omemo2-int-own-device-resource \
        {a message from our second device names, on the first, the resource the second is bound to} \
        {*}[with botV2 omemo2] -body {
            set peer $::test::omemo2_int::V2
            set me $::test::omemo2_int::ME
            set c [tacky client $me]
            set c2 [::test::omemo2_int::secondDevice]
            set dev2 [$c2 omemo device_id]
            ::test::omemo2_int::prepare $peer
            set body "INFO:which resource"
            ::tacky2 message send -acc $me -chat $peer -body $body
            ::test::omemo2_int::waitFor {[::test::omemo2_int::rowWithBody $c $peer $body] ne ""}
            set row [lsearch -inline -index 1 [lmap r [$c omemo trust_list -jid $me] {
                list x [dict get $r device] [dict getdef $r resource ""] [dict getdef $r resource_seen 0]
            }] $dev2]
            set want [jid resource [$c2 cget -jid]]
            list known [expr {$want ne "" && [lindex $row 2] eq $want}] dated [expr {[lindex $row 3] > 0}]
        } -result {known 1 dated 1}
}


