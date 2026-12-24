# XEP-0461 replies and the XEP-0428 fallback spans a reply's body carries
# (reply.tcl): what strip_fallback removes, and what it refuses to guess at.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc]

# A <message/> node with a body and the given fallback nodes (each a
# {for {{start end} ...}} pair; a pair of "" "" is a <body/> with neither
# attribute, and a for with no pairs at all is a <fallback/> with no <body/>).
proc fb_node {body fallbacks} {
    j message {
        j body -body $body
        foreach {for spans} $fallbacks {
            j fallback -ns urn:xmpp:fallback:0 -for $for {
                foreach span $spans {
                    lassign $span s e
                    set a {}
                    if {$s ne ""} { lappend a -start $s }
                    if {$e ne ""} { lappend a -end $e }
                    j body {*}$a
                }
            }
        }
    }
}

proc strip {body fallbacks} {
    reply::strip_fallback [fb_node $body $fallbacks] $body
}

test reply-fallback-with-no-body-child-strips-the-whole-body \
    {a <fallback for=reply/> naming no <body/> says the whole body is fallback} \
    -body {
        strip "> quoted\nreal" {urn:xmpp:reply:0 {}}
    } -result {}

test reply-fallback-overlapping-spans-are-merged \
    {two overlapping spans remove their union once, not the second against shifted offsets} \
    -body {
        # 0123456789
        # abcdefghij: spans 1-5 and 3-8 are one span 1-8, leaving a, i, j.
        strip abcdefghij {urn:xmpp:reply:0 {{1 5} {3 8}}}
    } -result {aij}

test reply-fallback-nested-span-is-merged \
    {a span inside another removes nothing more} \
    -body {
        strip abcdefghij {urn:xmpp:reply:0 {{2 4} {0 6}}}
    } -result {ghij}

test reply-fallback-disjoint-spans-index-the-original-body \
    {two disjoint spans each cut what they name in the body as sent} \
    -body {
        strip abcdefghij {urn:xmpp:reply:0 {{0 2} {5 7}}}
    } -result {cdehij}

test reply-fallback-malformed-offsets-are-skipped \
    {a span whose offsets are not non-negative integers is skipped, the others still apply} \
    -body {
        list [strip abcdef {urn:xmpp:reply:0 {{x 2}}}] \
             [strip abcdef {urn:xmpp:reply:0 {{0 1.5}}}] \
             [strip abcdef {urn:xmpp:reply:0 {{-3 2}}}] \
             [strip abcdef {urn:xmpp:reply:0 {{0 -1}}}] \
             [strip abcdef {urn:xmpp:reply:0 {{x y} {0 2}}}]
    } -result {abcdef abcdef abcdef abcdef cdef}

test reply-fallback-inverted-or-empty-span-strips-nothing \
    {start at or past end names no text} \
    -body {
        list [strip abcdef {urn:xmpp:reply:0 {{4 2}}}] \
             [strip abcdef {urn:xmpp:reply:0 {{3 3}}}]
    } -result {abcdef abcdef}

test reply-fallback-end-past-the-body-is-clamped \
    {an end beyond the body stops at its end} \
    -body {
        strip abcdef {urn:xmpp:reply:0 {{2 999}}}
    } -result {ab}

test reply-fallback-open-ended-body-runs-to-the-end \
    {a <body/> with a start and no end runs to the body's end, one with neither is the whole body} \
    -body {
        list [strip abcdef {urn:xmpp:reply:0 {{2 ""}}}] \
             [strip abcdef {urn:xmpp:reply:0 {{"" ""}}}]
    } -result {ab {}}

test reply-fallback-ranges-and-offsets \
    {fallback_ranges merges, and map_offset moves an offset past the removed spans} \
    -body {
        set node [fb_node abcdefghij {urn:xmpp:reply:0 {{1 5} {3 8}}}]
        set r [reply::fallback_ranges $node abcdefghij]
        list $r [reply::map_offset $r 0] [reply::map_offset $r 4] [reply::map_offset $r 8] \
            [reply::map_offset $r 10]
    } -result {{{1 8}} 0 -1 1 3}

test reply-fallback-end-in-another-unit-is-read-in-the-one-that-closes-a-line \
    {a reply's end counted in UTF-16 units (Kaidan, QXmpp) or UTF-8 bytes is read so when code points would not close the quote's line} \
    -body {
        list [strip "> 👋👋\nok" {urn:xmpp:reply:0 {{0 7}}}] \
            [strip "> 👋 мир\n\nОтвет 🎉" {urn:xmpp:reply:0 {{0 10}}}] \
            [strip "> мир\nok" {urn:xmpp:reply:0 {{0 9}}}] \
            [strip "> 👋\nb\nc" {urn:xmpp:reply:0 {{0 4}}}] \
            [strip "> a\nbc" {urn:xmpp:reply:0 {{0 5}}}] \
            [strip "> 👋👋\nok" {urn:other:0 {{0 7}}} ]
    } -result [list ok "Ответ 🎉" ok "b\nc" c "> 👋👋\nok"]

test reply-fallback-live-reply-counted-in-utf16-keeps-its-words \
    {a live reply whose quote holds emoji and whose end counts UTF-16 units is stored with its own words, not dropped as all quote} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id k1 -from alice@example.com/phone {
            j body -body "> 👋👋\nok"
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id x1
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 { j body -start 0 -end 7 }
        }]
        lmap m [dict get [$::_client message messagestore get latest alice@example.com] messages] {
            dict get $m content body
        }
    } -result {ok}

test reply-fallback-live-reply-that-is-all-fallback \
    {a live reply whose fallback names no span has nothing of its own to show and is not stored} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id w1 -from alice@example.com/phone {
            j body -body "> all of it is quote"
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id x1
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0
        }]
        $::_client message messagestore count alice@example.com
    } -result {0}


# Message.reply_fallback (PA1 #15 of r14): the host strips no quote of its
# own where tacky took out the one the sender marked.
test reply-fallback-flags-the-row-whose-marked-quote-went \
    {a reply whose marked quote was taken out of the body carries reply_fallback, the sender's own quote line after it stays; one with no marked quote, one kept whole and a plain message do not; our own reply does, also from the store} \
    {*}$common -body {
        foreach {id body fb} {
            r1 "> asked\n> quoting Carol\nmine" {0 8}
            r2 "> asked\nmine" ""
            r3 "> asked" {0 7}
        } {
            $::_client conn feed [j message -type chat -id $id -from alice@example.com/phone {
                j body -body $body
                j reply -ns urn:xmpp:reply:0 -to alice@example.com -id x1
                if {$fb ne ""} {
                    j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 {
                        j body -start [lindex $fb 0] -end [lindex $fb 1]
                    }
                }
            }]
        }
        $::_client conn feed [j message -type chat -id r4 -from alice@example.com/phone { j body -body "plain" }]
        $::_client omemo set_enabled -jid alice@example.com -value 0
        set ts [dict get [lindex [dict get [$::_client message messagestore get latest alice@example.com] messages] end] timestamp]
        tacky message send -acc $acc -chat alice@example.com -body "> mine too" -reply_ts $ts
        lmap m [dict get [$::_client message messagestore get latest alice@example.com] messages] {
            list [dict get $m content body] [dict getdef $m reply_fallback 0]
        }
    } -result [list [list "> quoting Carol\nmine" 1] [list "> asked\nmine" 0] [list "> asked" 0] {plain 0} [list "> mine too" 1]]

# anotherim-js #131: a quote line the author puts first when correcting a
# reply is theirs; the correction decides reply_fallback for its own words.
proc rf_reply {id body fb} {
    $::_client conn feed [j message -type chat -id $id -from alice@example.com/phone {
        j body -body $body
        j reply -ns urn:xmpp:reply:0 -to alice@example.com -id x1
        if {$fb ne ""} {
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 {
                j body -start [lindex $fb 0] -end [lindex $fb 1]
            }
        }
    }]
}
proc rf_correct {id target body {reply 0} {fb ""}} {
    $::_client conn feed [j message -type chat -id $id -from alice@example.com/phone {
        j body -body $body
        j replace -ns urn:xmpp:message-correct:0 -id $target
        if {$reply} { j reply -ns urn:xmpp:reply:0 -to alice@example.com -id x1 }
        if {$fb ne ""} {
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 {
                j body -start [lindex $fb 0] -end [lindex $fb 1]
            }
        }
    }]
}
proc rf_rows {} {
    lmap m [dict get [$::_client message messagestore get latest alice@example.com] messages] {
        list [dict get $m content body] [dict getdef $m reply_fallback 0]
    }
}

test reply-fallback-a-correction-decides-it-for-its-words \
    {a correction with no <reply/> holds no reply fallback, so a quote put first is kept and flagged, also on a reply that quoted unmarked; one with <reply/> and its quote marked is cut and flagged; one with an unmarked quote leaves it to the host} \
    {*}$common -body {
        rf_reply r1 "> asked\nmine" {0 8}
        rf_reply r2 "> asked\nmine" ""
        rf_reply r3 "> asked\nmine" ""
        rf_reply r4 "> asked\nmine" {0 8}
        rf_correct c1 r1 "> my own quote\nmine"
        rf_correct c2 r2 "> my own quote\nmine"
        rf_correct c3 r3 "> asked\n> my own quote\nmine" 1 {0 8}
        rf_correct c4 r4 "> asked\nmine, edited" 1
        rf_rows
    } -result [list [list "> my own quote\nmine" 1] [list "> my own quote\nmine" 1] \
        [list "> my own quote\nmine" 1] [list "> asked\nmine, edited" 0]]

test reply-fallback-our-correction-keeps-a-quote-put-first \
    {our own correction of a reply, one stored before 1.3.0 with the flag unset included, keeps the quote line its author put first; a bounce of it puts the flag back with the words} \
    {*}$common -body {
        rf_reply r1 "> asked\nmine" {0 8}
        $::_client omemo set_enabled -jid alice@example.com -value 0
        set ts [dict get [lindex [dict get [$::_client message messagestore get latest alice@example.com] messages] end] timestamp]
        tacky message send -acc $acc -chat alice@example.com -body "my answer" -reply_ts $ts
        set ownRow [lindex [dict get [$::_client message messagestore get latest alice@example.com] messages] end]
        set own [dict get $ownRow timestamp]
        [[$::_client message messagestore cget -store] db] eval {
            UPDATE chat_message SET reply_fallback=0 WHERE chat_jid='alice@example.com' AND timestamp=$own
        }
        set before [lindex [rf_rows] end]
        tacky message edit -acc $acc -chat alice@example.com -id [dict get $ownRow id] -body "> a line of mine\nmy answer"
        set cid [xsearch [lindex [$::_client conn get_written] end] -get @id]
        set after [lindex [rf_rows] end]
        $::_client conn feed [j message -type error -id $cid -from alice@example.com {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        list $before $after [lindex [rf_rows] end]
    } -result [list {{my answer} 0} [list "> a line of mine\nmy answer" 1] {{my answer} 0}]

test reply-a-correction-of-a-reply-names-it-again \
    {our correction of a reply carries the reply's <reply/> (to and id as the reply sent them) and an empty quote mark, so a reader taking the correction for the whole message keeps the link; the thread goes with it as before} \
    {*}$common -body {
        rf_reply r1 "> asked\nmine" {0 8}
        $::_client omemo set_enabled -jid alice@example.com -value 0
        set ts [dict get [lindex [dict get [$::_client message messagestore get latest alice@example.com] messages] end] timestamp]
        tacky message send -acc $acc -chat alice@example.com -body "my answer" -reply_ts $ts
        set sent [lindex [$::_client conn get_written] end]
        set ownRow [lindex [dict get [$::_client message messagestore get latest alice@example.com] messages] end]
        tacky message edit -acc $acc -chat alice@example.com -id [dict get $ownRow id] -body "my answer, edited"
        set c [lindex [$::_client conn get_written] end]
        list [expr {[llength [xsearch $c replace -ns urn:xmpp:message-correct:0]] == 1}] \
            [expr {[reply::parse $c] eq [reply::parse $sent] && [lindex [reply::parse $c] 0] ne ""}] \
            [xsearch $c fallback -ns urn:xmpp:fallback:0 -get @for] \
            [xsearch $c fallback body -get @start] [xsearch $c fallback body -get @end] \
            [xsearch $c body -get body]
    } -result {1 1 urn:xmpp:reply:0 0 0 {my answer, edited}}

test reply-fallback-a-correction-marking-an-empty-quote-keeps-its-words \
    {a correction with <reply/> and a reply fallback marking an empty span (ours since 1.3.1) holds no quote: a > line put first is the author's own, kept and flagged} \
    {*}$common -body {
        rf_reply r1 "> asked\nmine" {0 8}
        rf_correct c1 r1 "> my own quote\nmine" 1 {0 0}
        rf_rows
    } -result [list [list "> my own quote\nmine" 1]]

test reply-fallback-naming-only-a-subject-keeps-the-body \
    {a <fallback for=reply/> whose only child is a <subject/> covers none of the body (XEP-0428 §2: only a childless one covers it all), and the live reply is stored} \
    {*}$common -body {
        set node [j message {
            j body -body "my answer"
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 { j subject -start 0 -end 3 }
        }]
        $::_client conn feed [j message -type chat -id w2 -from alice@example.com/phone {
            j subject -body "Re:"
            j body -body "my answer"
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id x1
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 { j subject -start 0 -end 3 }
        }]
        list [reply::strip_fallback $node "my answer"] \
             [$::_client message messagestore count alice@example.com]
    } -result {{my answer} 1}

test message-advertises-what-it-reads \
    {corrections, retractions, fallbacks, styling, replies, OOB and SIMS are in our disco features} \
    {*}$common -body {
        set vars [xsearch [$::_client caps BuildQueryNode] feature -gather @var]
        lmap f {urn:xmpp:message-correct:0 urn:xmpp:message-retract:1 urn:xmpp:fallback:0
                urn:xmpp:styling:0 urn:xmpp:reply:0 jabber:x:oob urn:xmpp:sims:1} {
            expr {$f in $vars}
        }
    } -result {1 1 1 1 1 1 1}

test message-advertises-eme-and-names-no-listed-method \
    {urn:xmpp:eme:0 is in our disco features (XEP-0380 3.3, interop C17); the marker naming no name for a listed method is test_omemo_client's and test_omemo_muc's} \
    {*}$common -body {
        set vars [xsearch [$::_client caps BuildQueryNode] feature -gather @var]
        list [expr {"urn:xmpp:eme:0" in $vars}]
    } -result {1}

test message-send-carries-an-origin-id \
    {a message, a correction, a reaction and a retraction each carry a XEP-0359 origin-id equal to their id} \
    {*}$common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "helo"
        set ts [dict get [lindex [dict get [$::_client message messagestore get latest alice@example.com] messages] 0] timestamp]
        tacky message edit -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -body "hello"
        tacky message react -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -emoji 👍
        tacky message retract -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]
        lmap st [$::_client conn get_written] {
            if {[dict get $st tag] ne "message"} continue
            expr {[xsearch $st origin-id -ns urn:xmpp:sid:0 -get @id] eq [xsearch $st -get @id]
                  && [xsearch $st -get @id] ne ""}
        }
    } -result {1 1 1 1}

# message send with the ratchet stood in for, under profile $p: what encrypt
# was handed ({plaintext extra}) and the stanza written.
proc reply_under_omemo {p} {
    set ::_enc_seen {}
    set ::_enc_profile $p
    mock_rename ::tacky_omemo encrypt_message encrypt_message.real
    mock_proc ::tacky_omemo encrypt_message {chatJid plaintext {extra {}}} {
        set ::_enc_seen [list $plaintext $extra]
        return [list [j encrypted -ns [::xmpp::client::omemo::ns $::_enc_profile] { j payload -body ZmFrZQ== }]]
    }
    try {
        $::_client omemo set_enabled -jid alice@example.com -value 1
        $::_client message messagestore store [list [dict create timestamp 1000000 \
            chat_jid alice@example.com from_jid alice@example.com body "hi there" \
            origin_id q1 server_id "" own_id ""]]
        $::_client conn clear
        tacky message send -acc $::acc -chat alice@example.com -body "hello" -reply_ts 1000000
        return [list {*}$::_enc_seen [lindex [$::_client conn get_written] end]]
    } finally {
        mock_rename ::tacky_omemo encrypt_message {}
        mock_rename ::tacky_omemo encrypt_message.real encrypt_message
    }
}

test reply-under-omemo-2-quotes-inside-the-envelope \
    {a reply in an OMEMO 2 chat encrypts the quote with the body and carries its fallback inside the envelope} -constraints omemoBuilt \
    {*}$common -body {
        lassign [reply_under_omemo v2] plain extra stanza
        set fb ""
        foreach n $extra { if {[dict get $n tag] eq "fallback"} { set fb $n } }
        list [string equal $plain "> hi there\nhello"] \
            [lsort [lmap n $extra {dict get $n tag}]] \
            [xsearch $fb body -get @end] \
            [llength [xsearch $stanza fallback -ns urn:xmpp:fallback:0]]
    } -result {1 {active fallback markable reply request} 11 0}

test reply-under-legacy-omemo-quotes-with-the-fallback-beside \
    {under the legacy profile the quote is in the encrypted body and its fallback beside the ciphertext, where legacy readers look} -constraints omemoBuilt \
    {*}$common -body {
        lassign [reply_under_omemo legacy] plain extra stanza
        list [string equal $plain "> hi there\nhello"] \
            [xsearch $stanza fallback -ns urn:xmpp:fallback:0 -get @for] \
            [xsearch $stanza fallback -ns urn:xmpp:fallback:0 body -get @end] \
            [llength [xsearch $stanza reply -ns urn:xmpp:reply:0]]
    } -result {1 urn:xmpp:reply:0 11 1}

test reply-by-stamp-is-refused \
    {-reply_to_ts was removed in 1.3.0: message send, send_file and send_album refuse it, naming -reply_to_id, and nothing is stored or sent} \
    {*}$common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client message messagestore store [list [dict create timestamp 1000000 \
            chat_jid alice@example.com from_jid alice@example.com body "hi there" \
            origin_id q1 server_id "" own_id ""]]
        $::_client conn clear
        set r {}
        foreach call {
            {message send -body hello}
            {message send_file -url https://up.example/a.jpg -name a.jpg -mime image/jpeg}
            {message send_album -files {{url https://up.example/b.jpg name b.jpg mime image/jpeg}}}
        } {
            lassign $call m v
            lappend r [catch {tacky $m $v -acc $::acc -chat alice@example.com {*}[lrange $call 2 end] \
                -reply_to_ts 1000000} err] [string match *-reply_to_id* $err]
        }
        lappend r [llength [$::_client conn get_written]] \
            [llength [$::_client message messagestore rows alice@example.com]]
    } -result {1 1 1 1 1 1 0 1}

# message send in the clear as a reply to a stored row (`row`, a
# dict over the row's defaults): the <body/>, the fallback's end and the
# <reply/>'s id of the stanza written.
proc reply_in_the_clear {row} {
    $::_client omemo set_enabled -jid alice@example.com -value 0
    $::_client message messagestore store [list [dict merge [dict create \
        timestamp 1000000 chat_jid alice@example.com from_jid alice@example.com \
        origin_id q1 server_id "" own_id ""] $row]]
    $::_client conn clear
    tacky message send -acc $::acc -chat alice@example.com -body "hello" -reply_ts 1000000
    set st [lindex [$::_client conn get_written] end]
    list [xsearch $st body -get body] \
        [xsearch $st fallback -ns urn:xmpp:fallback:0 body -get @end] \
        [xsearch $st reply -ns urn:xmpp:reply:0 -get @id]
}

test reply-in-the-clear-quotes-a-message-in-the-clear \
    {a reply sent unencrypted to an unencrypted message quotes it} \
    {*}$common -body {
        reply_in_the_clear {body "hi there"}
    } -result {{> hi there
hello} 11 q1}

test reply-in-the-clear-quotes-nothing-of-an-encrypted-message \
    {a reply sent unencrypted to an OMEMO message carries no quote and no fallback, only the pointer (BUG_89)} \
    {*}$common -body {
        reply_in_the_clear {body "the secret" encryption omemo}
    } -result {hello {} q1}

test reply-in-the-clear-to-an-encrypted-file-leaks-no-key \
    {a reply sent unencrypted to an OMEMO file puts neither its URL nor its key on the wire (BUG_89)} \
    {*}$common -body {
        set url aesgcm://up.example/[string repeat a 40]/n.pdf#[string repeat f 88]
        set r [reply_in_the_clear [dict create body $url encryption omemo \
            attachments [list [dict create url $url type file name n.pdf]]]]
        list $r [string match *aesgcm* [lindex [$::_client conn get_written] end]]
    } -result {{hello {} q1} 0}

test reply-to-a-file-quotes-its-name-not-its-url \
    {the quote of a file is its caption or name, as reply_body is, never the URL its body carries} \
    {*}$common -body {
        set url https://up.example/[string repeat a 40]/n.pdf
        reply_in_the_clear [dict create body $url \
            attachments [list [dict create url $url type file name n.pdf]]]
    } -result {{> n.pdf
hello} 8 q1}

test reply-to-a-photo-with-no-caption-quotes-nothing \
    {a photo with no caption leaves the quote out rather than send an empty one} \
    {*}$common -body {
        set url https://up.example/[string repeat a 40]/IMG_1.jpg
        reply_in_the_clear [dict create body $url \
            attachments [list [dict create url $url type image mime image/jpeg name IMG_1.jpg]]]
    } -result {hello {} q1}

# A <fallback/> read from the clear beside a legacy OMEMO body: omemo.tcl's
# SynthesisePlain marks it `outside`, and fallback_ranges then takes only a
# quote at the body's start (the user, 2026-10-05: "in message with replies
# both reply and fallback displays").
proc outside_node {body fallbacks} {
    set n [fb_node $body $fallbacks]
    dict set n children [lmap c [dict get $n children] {
        if {[dict get $c tag] eq "fallback"} { dict set c outside 1 }
        set c
    }]
    return $n
}

proc strip_outside {body fallbacks} {
    reply::strip_fallback [outside_node $body $fallbacks] $body
}

test reply-fallback-from-the-clear-strips-a-quote \
    {a fallback beside a legacy OMEMO body cuts the quote it marks, one line or several} \
    -body {
        list [strip_outside "> hi there\nhello" {urn:xmpp:reply:0 {{0 11}}}] \
            [strip_outside "> one\n> two\nhello" {urn:xmpp:reply:0 {{0 12}}}]
    } -result {hello hello}

test reply-fallback-from-the-clear-cuts-nothing-but-a-quote \
    {one that marks the sender's own words, starts past the body's start, names no span or runs past the quote cuts nothing} \
    -body {
        set words "secret words\nhello"
        set quoted "> q\nhello"
        list [string equal [strip_outside $words {urn:xmpp:reply:0 {{0 13}}}] $words] \
            [string equal [strip_outside $quoted {urn:xmpp:reply:0 {{4 9}}}] $quoted] \
            [string equal [strip_outside $quoted {urn:xmpp:reply:0 {}}] $quoted] \
            [string equal [strip_outside $quoted {urn:xmpp:reply:0 {{0 9}}}] $quoted]
    } -result {1 1 1 1}

test reply-fallback-quote-lines \
    {quote_lines: > lines only, blank lines between them allowed, at least one} \
    -body {
        list [reply::quote_lines "> a\n"] [reply::quote_lines "> a\n\n>b"] \
            [reply::quote_lines "> a\nb"] [reply::quote_lines ""] [reply::quote_lines "\n"]
    } -result {1 1 0 0 0}

test reply-legacy-omemo-fallback-from-the-clear-is-read-as-a-quote \
    {a legacy OMEMO reply (Conversations', and ours) keeps its fallback from the clear, marked, and the quote goes; under :2 an outer one is still not the sender's} \
    {*}$common -body {
        set stanza [j message -from bob@example.com/phone -to $::acc -type chat {
            j reply -ns urn:xmpp:reply:0 -id m1 -to bob@example.com
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 { j body -start 0 -end 11 }
            j encrypted -ns eu.siacs.conversations.axolotl
        }]
        set plain "> hi there\nhello"
        set legacy [$::_client omemo SynthesisePlain $stanza $plain fp legacy]
        set v2 [$::_client omemo SynthesisePlain $stanza $plain fp v2]
        list [reply::strip_fallback $legacy $plain] \
            [dict exists [lindex [xsearch $legacy fallback -ns urn:xmpp:fallback:0] 0] outside] \
            [llength [xsearch $v2 fallback -ns urn:xmpp:fallback:0]] \
            [string first outside [::tacky::core::xml::write $legacy]]
    } -result {hello 1 0 -1}

# A quote of the replied-to message left at the start of a reply's words:
# unmarked (a client without XEP-0428), or put in a second time after the
# quote the sender marked (the owner's screenshot of 2026-11-28: the banner,
# then the same Cyrillic line again as a quote over the answer).
set ::echo_target "ну чёт любовь закончилась эта как только ты траповать начала, не в этом суть, сущность в том"

test reply-echo-len-measures-a-quote-of-the-target's-start \
    {echo_len: the leading > lines and one blank line after, in code points, when they quote where the target begins (cut short, re-wrapped, nested or not); 0 for any other quote, a quote not at the start, no target, or nothing left} \
    -body {
        set t $::echo_target
        set lead "> ну чёт любовь закончилась эта как только ты траповать начала,\n"
        list [expr {[reply::echo_len "${lead}ну и кстати раньше" $t] == [string length $lead]}] \
            [reply::echo_len "> 👋 привет 🎉\n\nответ" "👋 привет 🎉 и ещё"] \
            [reply::echo_len "> ну чёт любовь…\nда" $t] \
            [reply::echo_len "> ну чёт любовь...\nда" $t] \
            [reply::echo_len "> line one\n>line   two\nmine" "line one\nline two\nline three"] \
            [reply::echo_len "> > older\n> target words\nmine" "target words"] \
            [reply::echo_len "> something else\nmine" $t] \
            [reply::echo_len "> чёт любовь\nmine" $t] \
            [reply::echo_len "mine\n> ну чёт" $t] \
            [reply::echo_len "> ну чёт\n\n" $t] \
            [reply::echo_len "> ну чёт\nmine" ""] \
            [reply::echo_len ">\nmine" $t]
    } -result {1 14 17 19 23 25 0 0 0 0 0 0}

# Our message q1 to alice, stored; alice's reply to it parsed as `body`
# with the reply fallback span `fb` ({} for none; a pair of code points),
# `decrypted` set when it came out of OMEMO. Answers {body reply_fallback}.
proc echo_reply {body fb {decrypted 0}} {
    if {[$::_client message messagestore count alice@example.com] == 0} {
    $::_client message messagestore store [list [dict create timestamp 1000000 \
        chat_jid alice@example.com from_jid $::acc body $::echo_target \
        origin_id q1 own_id q1 server_id ""]]
    }
    set node [j message -type chat -id e1 -from alice@example.com/phone {
        j body -body $body
        j reply -ns urn:xmpp:reply:0 -to $::acc -id q1
        if {$fb ne ""} {
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 {
                j body -start [lindex $fb 0] -end [lindex $fb 1]
            }
        }
    }]
    if {$decrypted} { dict set node decrypted 1 }
    set m [$::_client message ParseMessage $node -chat_jid alice@example.com \
        -timestamp 2000000 -server_id ""]
    list [dict get $m body] [dict getdef $m reply_fallback 0]
}

test reply-echo-a-second-quote-after-the-marked-one-goes \
    {a reply whose marked quote (code points, Cyrillic) is followed by the start of the same message quoted again keeps only its answer, in the clear and out of OMEMO; a quote of something else after it stays} \
    {*}$common -body {
        set full "> $::echo_target\n"
        set part "> ну чёт любовь закончилась эта как только ты траповать начала,\n"
        set n [string length $full]
        list [echo_reply "$full${part}ну и кстати раньше" [list 0 $n]] \
            [echo_reply "$full${part}ну и кстати раньше" [list 0 $n] 1] \
            [echo_reply "$full> про кошку\nну и кстати раньше" [list 0 $n]]
    } -result [list {{ну и кстати раньше} 1} {{ну и кстати раньше} 1} \
        [list "> про кошку\nну и кстати раньше" 1]]

test reply-echo-an-unmarked-quote-of-the-target-goes \
    {a reply with no fallback (an older client) loses a leading quote of where the answered message begins, cut short or whole, emoji and Cyrillic; one quoting anything else, or a reply to a message not here, is left whole for the host} \
    {*}$common -body {
        list [echo_reply "> ну чёт любовь закончилась…\nответ 🎉" ""] \
            [echo_reply "> $::echo_target\n\nответ" ""] \
            [echo_reply "> про кошку\nответ" ""]
    } -result [list [list "ответ 🎉" 1] {ответ 1} [list "> про кошку\nответ" 0]]

test reply-echo-a-marked-quote-in-code-points-with-emoji \
    {a marked quote counted in code points over Cyrillic and emoji cuts exactly the quote} \
    {*}$common -body {
        set q "> 👋 ну чёт 🎉\n"
        list [echo_reply "${q}ответ 🎉" [list 0 [string length $q]]] [string length $q]
    } -result [list {{ответ 🎉} 1} 13]

test reply-echo-offsets-map-back-to-the-body-as-sent \
    {unmap_offset and add_range give the stripped quote's span in the body as sent; the words kept after an unmarked quote} \
    {*}$common -body {
        $::_client message messagestore store [list [dict create timestamp 1000000 \
            chat_jid alice@example.com from_jid $::acc body "hi there" \
            origin_id q1 own_id q1 server_id ""]]
        set body "> hi there\nok $::acc"
        set node [j message -type chat -id e2 -from alice@example.com/phone {
            j body -body $body
            j reply -ns urn:xmpp:reply:0 -to $::acc -id q1
        }]
        set ranges [reply::add_range {} 0 11]
        list [reply::unmap_offset $ranges 0] [reply::unmap_offset {{0 4} {6 8}} 3] [reply::unmap_offset {{0 4} {6 8}} 1] \
            [reply::add_range {{0 4}} 4 9] \
            [dict get [$::_client message ParseMessage $node -chat_jid alice@example.com \
                -timestamp 2000001 -server_id ""] body]
    } -result [list 11 9 5 {{0 9}} "ok $::acc"]

test reply-we-send-the-quote-end-in-code-points \
    {our reply's fallback end counts code points over Cyrillic and emoji (the quote "> " line and its newline)} \
    {*}$common -body {
        list [reply::quote "👋 ну чёт 🎉"] [reply::quote "а\nб"]
    } -result [list [list "> 👋 ну чёт 🎉\n" 13] [list "> а\n> б\n" 8]]

# Issue #140's leak elsewhere: a room's private chat (room/nick) reaches
# someone who may know our nick alone, and a reply to a message of ours, or
# a forward of one, named its author by our bare JID.
proc pm_join {} {
    $::_client conn configure -bound-jid $::acc/res
    $::_client conn fire_ready 0
    $::_client muc join -jid room@muc.example.com -nick me
    $::_client conn feed [j presence -from room@muc.example.com/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
    $::_client omemo set_enabled -jid romeo@example.com -value 0
    $::_client conn clear
}

test reply-in-a-rooms-private-chat-names-us-by-our-nick \
    {a reply to a message of our own in a room's private chat says to='room/ournick', our JID nowhere in the stanza, and still finds the message it answers; so does the occupant's reply to it} \
    {*}$common -body {
        pm_join
        set chat room@muc.example.com/bob
        $::_client message send -chat $chat -body first
        set row [lindex [dict get [$::_client message messagestore get latest $chat] messages] end]
        set first [dict get $row timestamp]
        $::_client message send -chat $chat -body second -reply_ts $first
        set st [lindex [$::_client conn get_written] end]
        set id [xsearch $st reply -ns urn:xmpp:reply:0 -get @id]
        $::_client conn feed [j message -type chat -id b1 -from $chat -to $::acc/res {
            j body -body third
            j reply -ns urn:xmpp:reply:0 -to room@muc.example.com/me -id $id
            j x -ns http://jabber.org/protocol/muc#user
        }]
        list [xsearch $st reply -ns urn:xmpp:reply:0 -get @to] \
            [string first $::acc [::tacky::core::xml::write $st]] \
            [lmap m [dict get [$::_client message messagestore get latest $chat] messages] {
                expr {[dict getdef $m reply_to_ts 0] eq $first}
            }]
    } -result {room@muc.example.com/me -1 {0 1 1}}

test forward-into-a-rooms-private-chat-names-us-by-our-nick \
    {our own message forwarded from a one-to-one chat into a room's private chat or the room names its author room/ournick; into another one-to-one chat our bare JID, as before} \
    {*}$common -body {
        pm_join
        $::_client message send -chat romeo@example.com -body mine
        set row [lindex [dict get [$::_client message messagestore get latest romeo@example.com] messages] end]
        lmap to {room@muc.example.com/bob room@muc.example.com?join romeo@example.com} {
            $::_client message forward -chat romeo@example.com -id [row_id_of $::_client romeo@example.com [dict get $row timestamp]] -to $to
            set st [lindex [$::_client conn get_written] end]
            list [xsearch $st forwarded -ns urn:xmpp:forward:0 message -get @from] \
                [expr {[string first $::acc [::tacky::core::xml::write $st]] >= 0}]
        }
    } -result {{room@muc.example.com/me 0} {room@muc.example.com/me 0} {user@test.example.com 1}}

# One message of 1000 spans over 100000 characters held the client for 105 s
# (each span from 0 walked the body twice, several times a message).
test reply-fallback-spans-are-bounded-per-message \
    {more than MAX_SPANS spans, over all the <fallback/>s, and none is read: the body is whole, at once; as many as that are read} \
    -body {
        set body [string repeat "\u00e9\U1F600cdefghi " 10000]
        set len [string length $body]
        set max $::reply::MAX_SPANS
        set many {}
        for {set i 0} {$i < 1000} {incr i} { lappend many [list 0 [expr {$len - 1 - $i}]] }
        set t [clock milliseconds]
        set whole [string equal [strip $body [list urn:xmpp:reply:0 $many]] $body]
        set quick [expr {[clock milliseconds] - $t < 5000}]
        # $max - 1 spans of one character, and a <fallback/> of one or two more.
        set some {}
        for {set i 1} {$i < $max} {incr i} { lappend some [list [expr {2 * $i}] [expr {2 * $i + 1}]] }
        set short [string repeat "xy" $max]
        set at [strip $short [list urn:xmpp:reply:0 $some urn:xmpp:sfs:0 {{0 1}}]]
        set over [strip $short [list urn:xmpp:reply:0 $some urn:xmpp:sfs:0 {{0 1} {0 1}}]]
        list $whole $quick [expr {2 * $max - [string length $at] == $max - 1}] [expr {[string length $over] == 2 * $max}]
    } -result {1 1 1 1}
