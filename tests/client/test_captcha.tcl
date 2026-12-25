# Tests for tacky_captcha: XEP-0158 challenges that arrive in a message, the
# <Challenge> the host hears, and the answer it sends back; and who may ask
# (the stranger rule, which the fixture leaves open and the
# tests about it close).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set captcha_common [tacky_env -mock conn -account user@example.com \
    -bound-jid user@example.com/res1 \
    -extra-setup {
        $::_client.conn clear
        set ::ch {}
        set ::blocked {}
        tacky listen captcha <Challenge> {apply {{ev} { set ::ch $ev }}}
        tacky listen message <Blocked> {apply {{ev} { lappend ::blocked [dict get $ev -from] }}}
    }]

proc captcha_closed {} { tacky setting set -key messages_from_strangers -value 0 }

# What `answer -id $id` does: the addressee of the IQ it sent, or the
# refusal it gave instead.
proc captcha_answer {id} {
    $::_client.conn clear
    set ::err ""
    tacky captcha answer -acc user@example.com -id $id -values {ocr x} \
        -command {apply {{r} {}}} -onerror {apply {{m} { set ::err $m }}}
    set sent [$::_client.conn get_written]
    if {[llength $sent]} { return [xsearch [lindex $sent end] -get @to] }
    return $::err
}

set ::png [binary encode base64 "\x89PNG-not-really"]
# Its XEP-0231 cid: the challenge's <data/> counts only when its bytes hash
# to it.
set ::pngcid [::tacky::bob::cid [binary decode base64 $::png]]

# A 4.1 challenge from $from, message id $id; $challenge is what the form's
# challenge field says (the id itself unless a test lies).
proc captcha_msg {from id {challenge ""} {body "Solve this to join"} {dataType image/png} {data ""}} {
    if {$challenge eq ""} { set challenge $id }
    if {$data eq ""} { set data $::png }
    j message -from $from -to user@example.com/res1 -id $id {
        j body -body $body
        j captcha -ns urn:xmpp:captcha {
            j x -ns jabber:x:data -type form {
                j field -type hidden -var FORM_TYPE { j value -body urn:xmpp:captcha }
                j field -type hidden -var from { j value -body room@conference.example.com }
                j field -type hidden -var challenge { j value -body $challenge }
                j field -type hidden -var sid { j value -body s1 }
                j field -var ocr -label "Enter the text you see" {
                    j required
                    j media -ns urn:xmpp:media-element -width 290 -height 80 {
                        j uri -type image/png -body https://captcha.example.com/c.png
                        j uri -type image/png -body cid:$::pngcid
                    }
                }
            }
        }
        j data -ns urn:xmpp:bob -cid $::pngcid -type $dataType -body $data
    }
}

proc captcha_field {x var} {
    foreach f [xsearch $x field] {
        if {[xsearch $f -get @var] eq $var} { return [xsearch $f value -get body] }
    }
    return MISSING
}

test captcha-challenge-reaches-the-host {a challenge from our server is <Challenge> with its id, asker, form, text and inline image, and is not stored as a chat message} \
    {*}$captcha_common \
    -body {
        set ::new 0
        tacky listen message <New> {apply {{ev} { incr ::new }}}
        $::_client.conn feed [captcha_msg example.com ch1]
        set form [dict get $::ch -form]
        set ocr [lindex [dict get $form fields] end]
        list [dict get $::ch -id] [dict get $::ch -from] [dict get $::ch -about] [dict get $::ch -known] \
            [dict get $::ch -text] [dict get $ocr var] [dict get $ocr media uri] \
            [expr {[dict get $::ch -media ocr data] eq $::png}] \
            $::new
    } -result {ch1 example.com room@conference.example.com 1 {Solve this to join} ocr https://captcha.example.com/c.png 1 0}

test captcha-an-image-that-does-not-hash-to-its-cid-is-dropped {a <data/> whose bytes do not hash to the cid the field names never reaches the host; the challenge does, without the image (XEP-0231 2)} \
    {*}$captcha_common \
    -body {
        $::_client.conn feed [captcha_msg example.com ch-bob1 "" "Solve this" image/png \
            [binary encode base64 "\x89PNG-something-else"]]
        list [dict get $::ch -id] [dict get $::ch -media]
    } -result {ch-bob1 {}}

test captcha-an-image-that-is-not-a-raster-picture-is-dropped {an inline image of type image/svg+xml, even one hashing to its cid, never reaches the host: only png, jpeg, gif and webp do} \
    {*}$captcha_common \
    -body {
        $::_client.conn feed [captcha_msg example.com ch-bob2 "" "Solve this" image/svg+xml]
        set svg [dict get $::ch -media]
        $::_client.conn feed [captcha_msg example.com ch-bob3 "" "Solve this" " Image/PNG "]
        list $svg [dict get $::ch -media ocr type]
    } -result {{} image/png}

test captcha-an-image-past-the-cap-is-dropped {an inline image of more than 1 MiB never reaches the host, though it hashes to its cid} \
    {*}$captcha_common \
    -body {
        # Past the size a message is read up to: off, for the image's own cap.
        [$::_client cget -owner] setting set -key message_max_kib -value 0
        set big [string repeat x [expr {[form_media_max] + 1}]]
        set png $::pngcid
        set ::pngcid [::tacky::bob::cid $big]
        set msg [captcha_msg example.com ch-bob4 "" "Solve this" image/png [binary encode base64 $big]]
        set ::pngcid $png
        $::_client.conn feed $msg
        list [dict get $::ch -id] [dict get $::ch -media]
    } -result {ch-bob4 {}}

test captcha-answer-is-sent-and-accepted {answer sends the filled form to the challenger in <captcha/>, hidden fields and all, and a result answers -command} \
    {*}$captcha_common \
    -body {
        $::_client.conn feed [captcha_msg example.com ch2]
        set ::ok pending
        tacky captcha answer -acc user@example.com -id ch2 -values {ocr 7h3x} \
            -command {apply {{r} { set ::ok [list done $r] }}}
        set iq [lindex [$::_client.conn get_written] end]
        set x [xsearch $iq captcha -ns urn:xmpp:captcha x -ns jabber:x:data -get node]
        set sent [list [xsearch $iq -get @type] [xsearch $iq -get @to] [xsearch $x -get @type] \
            [captcha_field $x FORM_TYPE] [captcha_field $x challenge] [captcha_field $x sid] [captcha_field $x ocr]]
        $::_client.conn feed [j iq -type result -from example.com -id [xsearch $iq -get @id]]
        list $sent $::ok
    } -result {{set example.com submit urn:xmpp:captcha ch2 s1 7h3x} {done {}}}

test captcha-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, the challenger's refusal is an error <MethodError> naming the method and the account, never silence} \
    {*}$captcha_common \
    -body {
        $::_client.conn feed [captcha_msg example.com ch9]
        set ::me {}
        set tag [tacky listen error <MethodError> [list apply {{a} { lappend ::me $a }}]]
        set ::got NONE
        tacky captcha answer -acc user@example.com -id ch9 -values {ocr nope} \
            -command {apply {{r} { set ::got $r }}}
        set iq [lindex [$::_client.conn get_written] end]
        $::_client.conn feed [j iq -type error -from example.com -id [xsearch $iq -get @id] {
            j error -type modify { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        tacky unlisten $tag
        set e [lindex $::me 0]
        list $::got [llength $::me] [dict get $e -module] [dict get $e -method] [dict get $e -acc] \
            [dict get $e -message]
    } -result {NONE 1 captcha answer user@example.com {The answer was not accepted}}

test captcha-wrong-answer-reaches-onerror {a not-acceptable answer reaches -onerror, and the challenge is spent} \
    {*}$captcha_common \
    -body {
        $::_client.conn feed [captcha_msg example.com ch3]
        set ::err ""
        tacky captcha answer -acc user@example.com -id ch3 -values {ocr nope} \
            -command {apply {{r} {}}} -onerror {apply {{m} { set ::err $m }}}
        set iq [lindex [$::_client.conn get_written] end]
        $::_client.conn feed [j iq -type error -from example.com -id [xsearch $iq -get @id] {
            j error -type modify { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set first $::err
        tacky captcha answer -acc user@example.com -id ch3 -values {ocr again} \
            -command {apply {{r} {}}} -onerror {apply {{m} { set ::err $m }}}
        list $first $::err
    } -result {{The answer was not accepted} {No such challenge (it expired or was answered)}}

test captcha-empty-answer-sends-nothing {an answer leaving the required field empty is refused before the wire and the challenge stays} \
    {*}$captcha_common \
    -body {
        $::_client.conn feed [captcha_msg example.com ch4]
        $::_client.conn clear
        set ::err ""
        tacky captcha answer -acc user@example.com -id ch4 -values {ocr ""} \
            -command {apply {{r} {}}} -onerror {apply {{m} { set ::err $m }}}
        set a [list $::err [llength [$::_client.conn get_written]]]
        tacky captcha answer -acc user@example.com -id ch4 -values {ocr abc} -command {apply {{r} {}}}
        lappend a [llength [$::_client.conn get_written]]
    } -result {{Enter the text you see is required} 0 1}

test captcha-challenge-field-must-repeat-the-id {a form whose challenge field is not the message's id is no challenge: no <Challenge>, nothing to answer} \
    {*}$captcha_common \
    -body {
        $::_client.conn feed [captcha_msg example.com ch5 other]
        set ::err ""
        tacky captcha answer -acc user@example.com -id ch5 -values {ocr x} \
            -command {apply {{r} {}}} -onerror {apply {{m} { set ::err $m }}}
        list $::ch $::err
    } -result {{} {No such challenge (it expired or was answered)}}

test captcha-from-a-stranger-is-blocked {with the stranger rule closed a challenge from someone who is neither our server, a room of ours nor a contact never reaches the host: no <Challenge>, nothing to answer, and it is told as <Blocked> like any other stanza of theirs} \
    {*}$captcha_common \
    -body {
        captcha_closed
        $::_client.conn feed [captcha_msg mallory@evil.example/x ch6]
        list $::ch $::blocked [captcha_answer ch6]
    } -result {{} mallory@evil.example {No such challenge (it expired or was answered)}}

# The server of someone we wrote to challenges the message in its own name
# (XEP-0158 3.1), the form's `from` naming them: without it reaching the
# host the message is never delivered. Any other bare domain is a stranger
# (issue #141).
test captcha-from-the-server-of-someone-we-wrote-to-is-taken \
    {with the stranger rule closed a bare domain's challenge naming a user of its own we wrote to reaches the host, marked known 0; one naming a user we never wrote to, or another domain's, does not} \
    {*}$captcha_common \
    -body {
        captcha_closed
        $::_client roster StoreResult [j iq -type result]
        $::_client search NoteListed {} 1
        $::_client message send -chat bob@victim.example -body hi
        set out {}
        foreach {server whom id} {
            victim.example eve@victim.example cv1
            evil.example bob@victim.example cv2
            victim.example bob@victim.example cv3
        } {
            set ::ch {}
            $::_client.conn feed [string map [list room@conference.example.com $whom] \
                [captcha_msg $server $id]]
            lappend out [if {$::ch ne ""} {list [dict get $::ch -id] [dict get $::ch -known]}]
        }
        # The same on the next stream, its link lost and its list not here.
        set ::ch {}
        $::_client OnInterrupted gone
        $::_client conn fire_ready 0
        update
        $::_client.conn feed [string map [list room@conference.example.com bob@victim.example] \
            [captcha_msg victim.example cv4]]
        lappend out [if {$::ch ne ""} {list [dict get $::ch -id] [dict get $::ch -known]}]
        list $out $::blocked
    } -result {{{} {} {cv3 0} {cv4 0}} {victim.example evil.example}}

test captcha-from-a-stranger-the-rule-admits-is-not-known {with the open door the same challenge reaches the host, marked known 0, and a contact's is taken too} \
    {*}$captcha_common \
    -body {
        $::_client.conn feed [captcha_msg mallory@evil.example/x ch6b]
        set stranger [list [dict get $::ch -from] [dict get $::ch -known]]
        captcha_closed
        $::_client roster StoreItem [j item -jid friend@example.org -subscription both]
        $::_client.conn feed [captcha_msg friend@example.org/pc ch6c]
        list $stranger [dict get $::ch -id] [dict get $::ch -known] $::blocked
    } -result {{mallory@evil.example/x 0} ch6c 0 {}}

test captcha-cancel-forgets-it {cancel forgets a challenge and sends nothing} \
    {*}$captcha_common \
    -body {
        $::_client.conn feed [captcha_msg example.com ch7]
        $::_client.conn clear
        tacky captcha cancel -acc user@example.com -id ch7
        set ::err ""
        tacky captcha answer -acc user@example.com -id ch7 -values {ocr x} \
            -command {apply {{r} {}}} -onerror {apply {{m} { set ::err $m }}}
        list [llength [$::_client.conn get_written]] $::err
    } -result {0 {No such challenge (it expired or was answered)}}

test captcha-is-advertised {urn:xmpp:captcha is among our disco features (XEP-0158 5)} \
    {*}$captcha_common \
    -body {
        expr {"urn:xmpp:captcha" in [xsearch [$::_client caps BuildQueryNode] feature -gather @var]}
    } -result 1

test captcha-id-held-by-another-asker-is-not-taken-over {a second challenge reusing a pending id from another sender is ignored, so the answer still goes to the first} \
    {*}$captcha_common \
    -body {
        $::_client.conn feed [captcha_msg example.com ch8]
        set ::ch {}
        $::_client.conn feed [captcha_msg mallory@evil.example/x ch8]
        $::_client.conn clear
        tacky captcha answer -acc user@example.com -id ch8 -values {ocr x} -command {apply {{r} {}}}
        list $::ch [xsearch [lindex [$::_client.conn get_written] end] -get @to]
    } -result {{} example.com}

# -- A room's challenge holds its join -----------------------------------------

proc captcha_wait {ms} {
    after $ms {set ::captcha_waited 1}
    vwait ::captcha_waited
}

# Join room@conference.example.com with the join timeout at $ms, run
# $script, and give back {the join's error, the room still known}.
proc captcha_join_with_timeout {ms script} {
    set old $::tacky_muc::JoinTimeoutMs
    set ::tacky_muc::JoinTimeoutMs $ms
    try {
        set ::joinerr {}
        $::_client muc join -jid room@conference.example.com -nick me \
            -onerror [list apply {{e} { set ::joinerr $e }}]
        uplevel 1 $script
    } finally {
        set ::tacky_muc::JoinTimeoutMs $old
    }
    list $::joinerr [$::_client muc IsKnown room@conference.example.com]
}

test captcha-a-rooms-challenge-holds-its-join \
    {a join the room answers with a CAPTCHA is not given up at the join timeout while the challenge waits for the user} \
    {*}$captcha_common \
    -body {
        captcha_join_with_timeout 30 {
            $::_client.conn feed [captcha_msg room@conference.example.com ch9]
            captcha_wait 150
        }
    } -result {{} 1}

test captcha-answering-a-rooms-challenge-restarts-its-join-timer \
    {once the challenge is answered the join waits the usual timeout again, and a room that then says nothing is given up} \
    {*}$captcha_common \
    -body {
        captcha_join_with_timeout 30 {
            $::_client.conn feed [captcha_msg room@conference.example.com ch10]
            captcha_wait 100
            tacky captcha answer -acc user@example.com -id ch10 -values {ocr x} \
                -command {apply {{r} {}}}
            captcha_wait 150
        }
    } -result {{The room did not answer} 0}

test captcha-another-rooms-challenge-does-not-hold-the-join \
    {a challenge from some other sender leaves the join's timer alone} \
    {*}$captcha_common \
    -body {
        captcha_join_with_timeout 30 {
            $::_client.conn feed [captcha_msg other@conference.example.com ch11]
            captcha_wait 150
        }
    } -result {{The room did not answer} 0}

# -- Who may ask (the stranger rule) ---------------------------------------------

test captcha-from-our-server-and-a-joining-room-is-taken \
    {with the stranger rule closed a challenge from our server, and one from a room we are joining (from its bare JID or our own occupant JID, before it has answered the join), are taken as known, and nothing is told as blocked} \
    {*}$captcha_common \
    -body {
        captcha_closed
        $::_client.conn feed [captcha_msg example.com ch12]
        set server [list [dict get $::ch -id] [dict get $::ch -known]]
        set ::ch {}
        set join [captcha_join_with_timeout 30 {
            $::_client.conn feed [captcha_msg room@conference.example.com ch13]
            set ::room [list [dict get $::ch -id] [dict get $::ch -known]]
            set ::ch {}
            $::_client.conn feed [captcha_msg room@conference.example.com/me ch14]
            set ::roomnick [list [dict get $::ch -id] [dict get $::ch -known]]
            tacky captcha cancel -acc user@example.com -id ch13
            tacky captcha cancel -acc user@example.com -id ch14
            captcha_wait 150
        }]
        list $server $::room $::roomnick $::blocked $join
    } -result {{ch12 1} {ch13 1} {ch14 1} {} {{The room did not answer} 0}}

# Audit S19: another occupant of the room being joined may not ask in the
# room's name: no <Challenge>, no answer to it, the join not held.
test captcha-from-another-occupant-of-a-joining-room-is-no-challenge \
    {a challenge from room/nick of a room we are joining, the nick not ours, reaches no host, holds no join and cannot be answered} \
    {*}$captcha_common \
    -body {
        set join [captcha_join_with_timeout 30 {
            $::_client.conn feed [captcha_msg room@conference.example.com/mallory ch20]
            captcha_wait 150
        }]
        list $::ch [captcha_answer ch20] $join
    } -result {{} {No such challenge (it expired or was answered)} {{The room did not answer} 0}}

test captcha-a-strangers-flood-cannot-evict-a-rooms-challenge-nor-take-its-id \
    {with the table filled by admitted strangers' challenges the room's stays pending (the oldest of theirs goes instead), a stranger reusing the room's id is ignored, and the answer still goes to the room} \
    {*}$captcha_common \
    -body {
        set join [captcha_join_with_timeout 30 {
            $::_client.conn feed [captcha_msg room@conference.example.com room1]
            for {set i 1} {$i <= 20} {incr i} {
                $::_client.conn feed [captcha_msg mallory$i@evil.example/x f$i]
            }
            set ::ch {}
            $::_client.conn feed [captcha_msg mallory@evil.example/x room1]
            set ::reuse $::ch
            set ::first [captcha_answer f1]
            set ::last [captcha_answer f20]
            set ::room [captcha_answer room1]
            captcha_wait 150
        }]
        list $::reuse $::first $::last $::room $join
    } -result {{} {No such challenge (it expired or was answered)} mallory20@evil.example/x room@conference.example.com {{The room did not answer} 0}}

test captcha-an-asker-holds-at-most-four-challenges \
    {an admitted asker that keeps asking, from whatever resource, holds its newest four: its oldest are gone, its newest answerable} \
    {*}$captcha_common \
    -body {
        for {set i 1} {$i <= 6} {incr i} {
            $::_client.conn feed [captcha_msg mallory@evil.example/r$i m$i]
        }
        list [captcha_answer m1] [captcha_answer m2] [captcha_answer m3] [captcha_answer m6]
    } -result {{No such challenge (it expired or was answered)} {No such challenge (it expired or was answered)} mallory@evil.example/r3 mallory@evil.example/r6}

# -- A room's proof of work is solved by the library ---------------------------
#
# ejabberd's challenge with captcha_pow (ejabberd_captcha mk_pow_field): the
# SHA-256 field whose label is the hex suffix sha256(<from field><counter>)
# must end with, beside the image's ocr field or alone.

# A challenge from $from (message id $id) whose form carries the SHA-256
# field labelled $label, and the ocr field and image when $ocr.
proc captcha_pow_msg {from id label {ocr 1} {about room@conference.example.com/me}} {
    j message -from $from -to user@example.com/res1 -id $id {
        j body -body "Solve this to join"
        j captcha -ns urn:xmpp:captcha {
            j x -ns jabber:x:data -type form {
                j field -type hidden -var FORM_TYPE { j value -body urn:xmpp:captcha }
                j field -type hidden -var from { j value -body $about }
                j field -type hidden -var challenge { j value -body $id }
                j field -type hidden -var sid { j value -body s1 }
                if {$ocr} {
                    j field -type fixed -var captcha-fallback-text { j value -body "Visit the page" }
                    j field -var ocr -label "Enter the text you see" {
                        j required
                        j media -ns urn:xmpp:media-element {
                            j uri -type image/png -body cid:$::pngcid
                        }
                    }
                }
                j field -type text-single -var SHA-256 -label $label { j required }
            }
        }
        if {$ocr} { j data -ns urn:xmpp:bob -cid $::pngcid -type image/png -body $::png }
    }
}

# Waits up to $ms for an IQ set to go out, and gives it back ("" for none).
proc captcha_pow_iq {{ms 5000}} {
    set deadline [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $deadline} {
        foreach s [$::_client.conn get_written] {
            if {[xsearch $s -get tag] eq "iq" && [xsearch $s captcha -ns urn:xmpp:captcha -get node] ne ""} {
                return $s
            }
        }
        captcha_wait 10
    }
    return ""
}

proc captcha_pow_fields {iq} {
    set out {}
    foreach f [xsearch $iq captcha -ns urn:xmpp:captcha x -ns jabber:x:data field] {
        dict set out [xsearch $f -get @var] [xsearch $f value -get body]
    }
    return $out
}

# Runs $script with a room's proof of work allowed $n hex digits, for the
# tests that need a solve still turning (16 digits: never found in time).
proc captcha_room_digits {n script} {
    set saved $::tacky_captcha::ROOM_POW_MAX_DIGITS
    set ::tacky_captcha::ROOM_POW_MAX_DIGITS $n
    try {
        uplevel 1 $script
    } finally {
        set ::tacky_captcha::ROOM_POW_MAX_DIGITS $saved
    }
}

test captcha-pow-a-rooms-proof-of-work-is-solved-and-the-join-completes \
    {a room answering the join with a proof of work (beside an image) is answered by the library: no <Challenge>, an IQ set to the room carrying the hidden fields and a SHA-256 solution prefixed by the form's from whose digest ends with the label, no ocr, and the room's presence then completes the join} \
    {*}$captcha_common \
    -body {
        $::_client muc join -jid room@conference.example.com -nick me
        $::_client.conn clear
        $::_client.conn feed [captcha_pow_msg room@conference.example.com pw1 a]
        set iq [captcha_pow_iq]
        set vals [captcha_pow_fields $iq]
        set sol [dict get $vals SHA-256]
        $::_client.conn feed [j iq -type result -from room@conference.example.com -id [xsearch $iq -get @id]]
        $::_client.conn feed [j presence -from room@conference.example.com/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation none
                j status -code 110
            }
        }]
        list $::ch [xsearch $iq -get @type] [xsearch $iq -get @to] \
            [lsort [dict keys $vals]] [dict get $vals challenge] \
            [string match room@conference.example.com/me* $sol] \
            [string match *a [::sha2::sha256 -hex $sol]] \
            [$::_client muc is_joined -jid room@conference.example.com]
    } -result {{} set room@conference.example.com {FORM_TYPE SHA-256 challenge from sid} pw1 1 1 1}

test captcha-pow-alone-is-solved-too \
    {a form with the proof of work alone (no image) is solved and answered the same way, from our server too} \
    {*}$captcha_common \
    -body {
        $::_client.conn feed [captcha_pow_msg example.com pw2 b 0 example.com]
        set iq [captcha_pow_iq]
        set sol [dict get [captcha_pow_fields $iq] SHA-256]
        list $::ch [xsearch $iq -get @to] [string match example.com* $sol] \
            [string match *b [::sha2::sha256 -hex $sol]]
    } -result {{} example.com 1 1}

test captcha-pow-an-image-only-challenge-still-reaches-the-host \
    {a room's challenge without the SHA-256 field is the host's <Challenge>, and nothing is sent} \
    {*}$captcha_common \
    -body {
        $::_client muc join -jid room@conference.example.com -nick me
        $::_client.conn clear
        $::_client.conn feed [captcha_msg room@conference.example.com pw3]
        list [dict get $::ch -id] [captcha_pow_iq 100]
    } -result {pw3 {}}

test captcha-pow-a-label-refused-is-not-attempted \
    {a label that is not hex, or past 20 digits (past the room's 6 too), is not solved: the host hears the <Challenge> with the form and nothing is sent} \
    {*}$captcha_common \
    -body {
        $::_client muc join -jid room@conference.example.com -nick me
        $::_client.conn clear
        $::_client.conn feed [captcha_pow_msg room@conference.example.com pw4 zz]
        set a [list [dict get $::ch -id] [captcha_pow_iq 100]]
        set ::ch {}
        $::_client.conn feed [captcha_pow_msg room@conference.example.com pw5 [string repeat 0 21]]
        lappend a [dict get $::ch -id] [captcha_pow_iq 100]
    } -result {pw4 {} pw5 {}}

# A room's proof of work is capped lower than a registration's (from
# asxpi's PR #11): 6 hex digits and 60 s, against hashcash.tcl's 20 and
# register.tcl's 90 s, which our own server's challenge keeps too.
test captcha-pow-a-room-asks-at-most-six-digits \
    {a room's label of 7 hex digits is not solved (the host hears the <Challenge>, nothing is sent) while hashcash still accepts up to 20 for a registration; a room's solve has 60 s, our server's 90 s and a registration's 90 s} \
    {*}$captcha_common \
    -body {
        $::_client muc join -jid room@conference.example.com -nick me
        $::_client.conn clear
        $::_client.conn feed [captcha_pow_msg room@conference.example.com pd1 [string repeat 0 7]]
        set out [list [dict get $::ch -id] [captcha_pow_iq 100] \
            [::tacky::hashcash::problem [string repeat 0 7] example.com] \
            [::tacky::hashcash::problem [string repeat 0 20] example.com] \
            [string match "too hard*" [::tacky::hashcash::problem [string repeat 0 21] example.com]]]
        set ::ch {}
        # Labels no digest of a short solve ends with soon: the solves are
        # looked at while they turn, then stopped.
        $::_client.conn feed [captcha_pow_msg room@conference.example.com pd2 ffffff]
        set room [lmap t [array names ::tacky::hashcash::Solves] {
            dict get $::tacky::hashcash::Solves($t) seconds
        }]
        $::_client bus publish <Disconnect>
        $::_client.conn feed [captcha_pow_msg example.com pd3 [string repeat f 16] 0 example.com]
        set server [lmap t [array names ::tacky::hashcash::Solves] {
            dict get $::tacky::hashcash::Solves($t) seconds
        }]
        $::_client bus publish <Disconnect>
        lappend out $room $server $::tacky_register_session::PowDeadlineMs $::ch
    } -result {pd1 {} {} {} 1 60 90 90000 {}}

test captcha-pow-from-an-unknown-asker-is-the-hosts \
    {an admitted stranger's proof of work is not solved for them: <Challenge>, marked known 0, and nothing is sent} \
    {*}$captcha_common \
    -body {
        $::_client.conn feed [captcha_pow_msg mallory@evil.example/x pw6 a 0]
        list [dict get $::ch -id] [dict get $::ch -known] [captcha_pow_iq 100]
    } -result {pw6 0 {}}

# Until 1.2.0 the parser read `example.com?x@evil.example` as our bare
# domain with a ?query, so OwnServer solved a stranger's proof of work as
# our server's, unasked and unshown (the review of 2026-11-07, H1).
test captcha-pow-from-a-lookalike-of-our-server-is-the-hosts \
    {a proof of work from a user whose localpart holds a ? (example.com?x at evil.example) is a stranger's, not our server's: the host hears the <Challenge> marked known 0 and nothing is solved or sent} \
    {*}$captcha_common \
    -body {
        $::_client.conn feed [captcha_pow_msg example.com?x@evil.example pw9 b 0 example.com?x@evil.example]
        list [dict get $::ch -id] [dict get $::ch -known] [captcha_pow_iq 100]
    } -result {pw9 0 {}}

test captcha-pow-refused-falls-back-to-the-host \
    {a solution the room refuses gives the host the <Challenge> after all, which it can answer (the image beside the proof)} \
    {*}$captcha_common \
    -body {
        $::_client muc join -jid room@conference.example.com -nick me
        $::_client.conn clear
        $::_client.conn feed [captcha_pow_msg room@conference.example.com pw7 a]
        set iq [captcha_pow_iq]
        set before $::ch
        $::_client.conn feed [j iq -type error -from room@conference.example.com -id [xsearch $iq -get @id] {
            j error -type cancel { j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set vars [lmap f [dict get $::ch -form fields] { dict get $f var }]
        list $before [dict get $::ch -id] [dict get $::ch -from] \
            [expr {"SHA-256" in $vars}] [expr {"ocr" in $vars}] [captcha_answer pw7]
    } -result {{} pw7 room@conference.example.com 0 1 room@conference.example.com}

test captcha-pow-deadline-gives-it-to-the-host \
    {a proof of work not found within the deadline is the host's <Challenge>, and nothing is sent} \
    {*}$captcha_common \
    -body {
        set saved $::tacky_captcha::POW_DEADLINE_MS
        set ::tacky_captcha::POW_DEADLINE_MS 30
        try {
            $::_client.conn feed [captcha_pow_msg example.com pw8 0123456789abcdef 0 example.com]
            set deadline [expr {[clock milliseconds] + 5000}]
            while {$::ch eq "" && [clock milliseconds] < $deadline} { captcha_wait 10 }
            list [dict get $::ch -id] [captcha_pow_iq 10]
        } finally {
            set ::tacky_captcha::POW_DEADLINE_MS $saved
        }
    } -result {pw8 {}}

test captcha-pow-cancel-stops-the-solve \
    {a disconnect while the proof of work is solved stops it: nothing is sent and no <Challenge> follows} \
    {*}$captcha_common \
    -body {
        $::_client.conn feed [captcha_pow_msg example.com pw9 0123456789abcdef 0 example.com]
        $::_client bus publish <Disconnect>
        captcha_wait 100
        list $::ch [captcha_pow_iq 10] [array size ::tacky::hashcash::Solves]
    } -result {{} {} 0}

test captcha-pow-a-room-asking-again-supersedes-its-solve \
    {a second proof of work from the same room stops the first one's solve: only the second is answered, and the first is gone} \
    {*}$captcha_common \
    -body {
        $::_client muc join -jid room@conference.example.com -nick me
        $::_client.conn clear
        captcha_room_digits 16 {
            $::_client.conn feed [captcha_pow_msg room@conference.example.com pw10 0123456789abcdef]
        }
        $::_client.conn feed [captcha_pow_msg room@conference.example.com pw11 c]
        set iq [captcha_pow_iq]
        captcha_wait 100
        set iqs [lmap s [$::_client.conn get_written] {
            if {[xsearch $s captcha -ns urn:xmpp:captcha -get node] eq ""} continue
            dict get [captcha_pow_fields $s] challenge
        }]
        list $iqs $::ch [captcha_answer pw10]
    } -result {pw11 {} {No such challenge (it expired or was answered)}}

# The prefix is pinned to the room (from asxpi's PR #11): a hostile room
# could hand us another server's registration proof of work, its `from`
# field that server's JID, and relay our solution.
test captcha-pow-a-foreign-prefix-is-not-solved \
    {a room's proof of work whose from field names another entity (a victim server, another room) or is missing is not solved: the host hears the <Challenge>, with the field as -about, and nothing is sent; the room's own bare JID is solved} \
    {*}$captcha_common \
    -body {
        $::_client muc join -jid room@conference.example.com -nick me
        $::_client.conn clear
        set out {}
        set n 0
        foreach about {victim.example other@conference.example.com/me {} room@conference.example.com} {
            set ::ch {}
            $::_client.conn clear
            $::_client.conn feed [captcha_pow_msg room@conference.example.com pf[incr n] a 1 $about]
            set iq [captcha_pow_iq 200]
            lappend out [expr {$::ch eq "" ? "-" : [list [dict get $::ch -id] [dict get $::ch -about]]}] \
                [expr {$iq ne ""}]
        }
        set out
    } -result {{pf1 victim.example} 0 {pf2 other@conference.example.com/me} 0 {pf3 {}} 0 - 1}

# Each digest hashes the whole prefix, the form's `from` field, which the
# challenger writes (audit 2026-10-30 A1 H1: a 120 KB one held a single
# 200000-digest slice ten seconds, every account and call frozen meanwhile).

test captcha-pow-a-prefix-longer-than-a-jid-is-not-attempted \
    {a room's proof of work whose from field is longer than any JID (3071 bytes) is not solved: the host hears the <Challenge> and nothing is sent} \
    {*}$captcha_common \
    -body {
        $::_client muc join -jid room@conference.example.com -nick me
        $::_client.conn clear
        $::_client.conn feed [captcha_pow_msg room@conference.example.com pw12 a 1 \
            room@conference.example.com/[string repeat x 4000]]
        list [dict get $::ch -id] [captcha_pow_iq 100]
    } -result {pw12 {}}

test captcha-hashcash-refuses-a-prefix-longer-than-a-jid \
    {hashcash problem refuses a prefix past 3071 bytes of UTF-8 and accepts one of 3071; solve with such a prefix fails as malformed without hashing} \
    -body {
        set ::hcFail {}
        set t [::tacky::hashcash::solve [string repeat \u00e9 1536] a 1000 \
            {apply {{s} { set ::hcFail [list done $s] }}} \
            {apply {{w} { set ::hcFail $w }}}]
        set deadline [expr {[clock milliseconds] + 2000}]
        while {$::hcFail eq "" && [clock milliseconds] < $deadline} { captcha_wait 10 }
        list [::tacky::hashcash::problem a [string repeat x 3071]] \
            [string match "malformed: the prefix is 3072 bytes*" \
                [::tacky::hashcash::problem a [string repeat x 3072]]] \
            [lindex $::hcFail 0]
    } -result {{} 1 malformed}

test captcha-hashcash-progress-is-reported-between-slices \
    {a solve given a progress command hears the counters tried, at most once per interval, before its answer (since 1.3.0-rc1, the anonymous login's proof of work); without one it is solved as before} \
    -body {
        set ::hcProg {}
        set ::hcDone ""
        # Ten hex zeros: never found within the time the test gives it.
        set t [::tacky::hashcash::solve pfx 0000000000 60000 \
            {apply {{s} { set ::hcDone $s }}} {apply {{w} { set ::hcDone $w }}} \
            {apply {{n} { lappend ::hcProg $n }}} 50]
        set deadline [expr {[clock milliseconds] + 600}]
        while {[clock milliseconds] < $deadline} { captcha_wait 10 }
        ::tacky::hashcash::cancel $t
        set sorted [expr {$::hcProg eq [lsort -integer $::hcProg]}]
        list [expr {[llength $::hcProg] >= 2 && [llength $::hcProg] <= 13}] $sorted \
            [expr {[lindex $::hcProg 0] > 0}] $::hcDone
    } -result {1 1 1 {}}

test captcha-hashcash-a-slice-hashes-a-bounded-number-of-bytes \
    {a slice tries 200000 digests (512 in pure Tcl) for a short prefix and fewer as the prefix grows, never hashing more than SliceBytes, never fewer than one} \
    -body {
        set budget $::tacky::hashcash::SliceBytes
        set n [::tacky::hashcash::SliceTries 3071 1]
        set m [::tacky::hashcash::SliceTries 3071 0]
        list [::tacky::hashcash::SliceTries 30 1] [::tacky::hashcash::SliceTries 30 0] \
            [expr {$n < 200000 && $n * 3091 <= [dict get $budget native]}] \
            [expr {$m < 512 && $m * 3091 <= [dict get $budget tcl]}] \
            [::tacky::hashcash::SliceTries 100000000 1]
    } -result {200000 512 1 1 1}

# A room's proof of work is solved for our join to it alone (audit
# 2026-10-30 A1 M1): a room we are in already, or one only bookmarked, could
# keep a core busy for as long as it liked.

proc captcha_joined {room} {
    $::_client muc join -jid $room -nick me
    $::_client.conn feed [j presence -from $room/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation none
            j status -code 110
        }
    }]
    $::_client.conn clear
}

test captcha-pow-from-a-room-we-are-in-is-the-hosts \
    {a room we are in already (no join in flight) that sends a proof of work is not solved for: the host hears the <Challenge>, marked known, and nothing is sent} \
    {*}$captcha_common \
    -body {
        captcha_joined room@conference.example.com
        $::_client.conn feed [captcha_pow_msg room@conference.example.com pw13 a]
        list [dict get $::ch -id] [dict get $::ch -known] [captcha_pow_iq 100]
    } -result {pw13 1 {}}

test captcha-pow-from-a-bookmarked-room-not-joining-is-the-hosts \
    {a bookmarked room we are not joining is a known asker, but its proof of work is the host's} \
    {*}$captcha_common \
    -body {
        $::_client bookmarks Put {jid book@conference.example.com name Book autojoin 0 nick me password "" extensions ""}
        $::_client.conn clear
        $::_client.conn feed [captcha_pow_msg book@conference.example.com pw14 a 0 book@conference.example.com/me]
        list [dict get $::ch -id] [dict get $::ch -known] [captcha_pow_iq 100]
    } -result {pw14 1 {}}

# Since 1.2.15 (lane PW, 2026-11-16): ejabberd challenges a MUC/Sub
# subscribe as it does a join, and the app follows every room it joins. A
# subscriber let through the CAPTCHA kills an ejabberd 26.09 room at its next
# stanza, so the challenge is never answered nor the host's: the subscribe
# fails at once, and the room, a known asker then, is no stranger.
proc captcha_subscribe {room} {
    set ::suberr ""
    $::_client mucsub subscribe -jid $room -nick me \
        -command {apply {{r} { set ::suberr ok }}} -onerror {apply {{e} { set ::suberr $e }}}
    $::_client.conn clear
}

test captcha-pow-a-rooms-challenge-to-our-subscribe-fails-it {a room we are in that challenges our MUC/Sub subscribe to it: nothing solved or sent, no <Challenge>, and the subscribe fails saying so} \
    {*}$captcha_common \
    -body {
        captcha_joined room@conference.example.com
        captcha_subscribe room@conference.example.com
        $::_client.conn feed [captcha_pow_msg room@conference.example.com pw30 a 0]
        list $::ch [captcha_pow_iq 200] $::suberr [$::_client mucsub IsSubscribing room@conference.example.com]
    } -result {{} {} {The room asks a CAPTCHA to subscribe} 0}

test captcha-pow-a-room-we-subscribe-to-is-no-stranger {with the stranger rule closed, a room we are only subscribing to (no join, no bookmark) is a known asker: its challenge fails the subscribe and is not dropped as a stranger's} \
    {*}$captcha_common \
    -body {
        captcha_closed
        captcha_subscribe sub@conference.example.com
        $::_client.conn feed [captcha_pow_msg sub@conference.example.com pw31 b 0 sub@conference.example.com/me]
        list $::ch $::blocked $::suberr
    } -result {{} {} {The room asks a CAPTCHA to subscribe}}

test captcha-pow-a-join-in-flight-is-still-solved-beside-a-subscribe {a room's challenge while our join to it is in flight is the join's, solved as before, even with a subscribe of ours out} \
    {*}$captcha_common \
    -body {
        captcha_subscribe room@conference.example.com
        $::_client muc join -jid room@conference.example.com -nick me
        $::_client.conn clear
        $::_client.conn feed [captcha_pow_msg room@conference.example.com pw32 a 0]
        set iq [captcha_pow_iq]
        list $::ch [xsearch $iq -get @to] $::suberr
    } -result {{} room@conference.example.com {}}

test captcha-pow-leaving-the-room-stops-the-solve \
    {leaving a room while its proof of work is solved stops the solve: nothing is sent and no <Challenge> follows} \
    {*}$captcha_common \
    -body {
        $::_client muc join -jid room@conference.example.com -nick me
        $::_client.conn clear
        captcha_room_digits 16 {
            $::_client.conn feed [captcha_pow_msg room@conference.example.com pw15 0123456789abcdef]
        }
        $::_client muc leave -jid room@conference.example.com
        captcha_wait 100
        list $::ch [captcha_pow_iq 10] [captcha_answer pw15] [array size ::tacky::hashcash::Solves]
    } -result {{} {} {No such challenge (it expired or was answered)} 0}

test captcha-pow-a-refused-join-stops-the-solve \
    {the room refusing the join while its proof of work is solved stops the solve} \
    {*}$captcha_common \
    -body {
        $::_client muc join -jid room@conference.example.com -nick me
        $::_client.conn clear
        captcha_room_digits 16 {
            $::_client.conn feed [captcha_pow_msg room@conference.example.com pw16 0123456789abcdef]
        }
        $::_client.conn feed [j presence -from room@conference.example.com/me -type error {
            j error -type auth { j not-authorized -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        captcha_wait 100
        list $::ch [captcha_pow_iq 10] [array size ::tacky::hashcash::Solves]
    } -result {{} {} 0}

test captcha-pow-refused-holds-the-join-again \
    {a proof of work the room refuses holds the join again while the host answers the fallback CAPTCHA: the join does not time out at the usual join timeout (audit 2026-10-30 A1 L4)} \
    {*}$captcha_common \
    -body {
        set saved $::tacky_muc::JoinTimeoutMs
        set ::tacky_muc::JoinTimeoutMs 300
        try {
            $::_client muc join -jid room@conference.example.com -nick me
            $::_client.conn clear
            $::_client.conn feed [captcha_pow_msg room@conference.example.com pw17 a]
            set iq [captcha_pow_iq]
            $::_client.conn feed [j iq -type error -from room@conference.example.com -id [xsearch $iq -get @id] {
                j error -type cancel { j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            captcha_wait 700
            list [dict get $::ch -id] [$::_client muc IsJoining room@conference.example.com]
        } finally {
            set ::tacky_muc::JoinTimeoutMs $saved
        }
    } -result {pw17 1}
