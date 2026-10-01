# Tests for taco_captcha: XEP-0158 challenges that arrive in a message, the
# <Challenge> the host hears, and the answer it sends back.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set captcha_common [tacky_env -mock conn -account user@example.com \
    -bound-jid user@example.com/res1 \
    -extra-setup {
        $::_client.conn clear
        set ::ch {}
        tacky listen captcha <Challenge> {apply {{ev} { set ::ch $ev }}}
    }]

set ::png [binary encode base64 "\x89PNG-not-really"]

# A 4.1 challenge from $from, message id $id; $challenge is what the form's
# challenge field says (the id itself unless a test lies).
proc captcha_msg {from id {challenge ""} {body "Solve this to join"}} {
    if {$challenge eq ""} { set challenge $id }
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
                        j uri -type image/png -body cid:sha1+c@bob.xmpp.org
                    }
                }
            }
        }
        j data -ns urn:xmpp:bob -cid sha1+c@bob.xmpp.org -type image/png -body $::png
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

test captcha-from-a-stranger-is-not-known {a challenge from someone who is neither our server nor a room of ours still reaches the host, marked known 0} \
    {*}$captcha_common \
    -body {
        $::_client.conn feed [captcha_msg mallory@evil.example/x ch6]
        list [dict get $::ch -from] [dict get $::ch -known]
    } -result {mallory@evil.example/x 0}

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
    set old $::taco_muc::JoinTimeoutMs
    set ::taco_muc::JoinTimeoutMs $ms
    try {
        set ::joinerr {}
        $::_client muc join -jid room@conference.example.com -nick me \
            -onerror [list apply {{e} { set ::joinerr $e }}]
        uplevel 1 $script
    } finally {
        set ::taco_muc::JoinTimeoutMs $old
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
