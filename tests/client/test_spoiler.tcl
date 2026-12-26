# XEP-0382 spoiler messages, whole messages: the sends' -spoiler and
# -spoiler_hint (spoilers.tcl SpoilerArgs, message.tcl BuildMessageStanza's `spoiler`),
# what a received <spoiler/> makes of a row (ParseSpoiler, live, carbons,
# the archive, corrections), its alert (notify.tcl SpoilerPreview) and the
# disco feature. The OMEMO placements are test_omemo_client.tcl's. At the
# end, the previews tacky writes of a spoiler over some of a message's words
# (spans-0.md, content::cover_spoilers): a reply's quote and an alert.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set NS_SPOILER urn:xmpp:spoiler:0

set sp_env [tacky_env -mock conn -account $acc -extra-setup {
    $::_client omemo set_enabled -jid alice@example.com -value 0
    [$::_client cget -owner] setting set -key notify_delay_ms -value 0
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    set ::alerts {}
    tacky listen notify <Notify> {apply {{ev} {
        lappend ::alerts [list [dict get $ev -body] [dict getdef $ev -spoiler ""]]
    }}}
}]

proc sp_latest {jid} {
    lindex [dict get [$::_client message messagestore get latest $jid] messages] end
}

proc sp_last_message {} {
    set out ""
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "message" && [xsearch $st body -get node] ne ""} { set out $st }
    }
    return $out
}

# The <spoiler/> elements of a stanza, as {hint} each.
proc sp_elements {st} {
    lmap c [dict get $st children] {
        if {[dict get $c tag] ne "spoiler" || [dict get $c ns] ne $::NS_SPOILER} continue
        dict getdef $c body ""
    }
}

# The row's spoiler fields, {spoiler spoiler_hint}, "-" for an absent one.
proc sp_row {row} {
    list [dict getdef $row spoiler -] [dict getdef $row spoiler_hint -]
}

test spoiler-a-send-carries-the-element-with-its-hint {send -spoiler 1 -spoiler_hint writes <spoiler xmlns='urn:xmpp:spoiler:0'>hint</spoiler> beside the body and the row keeps both; an ordinary send has neither} \
    {*}$sp_env -body {
        tacky message send -acc $acc -chat alice@example.com -body "the butler did it" \
            -spoiler 1 -spoiler_hint "  the ending  "
        set sent [sp_last_message]
        set row [sp_latest alice@example.com]
        tacky message send -acc $acc -chat alice@example.com -body "plain"
        list [sp_elements $sent] [xsearch $sent body -get body] [sp_row $row] \
            [sp_elements [sp_last_message]] [sp_row [sp_latest alice@example.com]]
    } -result {{{the ending}} {the butler did it} {1 {the ending}} {} {- -}}

test spoiler-a-send-without-a-hint-has-an-empty-element {-spoiler 1 alone sends an empty <spoiler/>; a hint without -spoiler is no spoiler} \
    {*}$sp_env -body {
        tacky message send -acc $acc -chat alice@example.com -body "hidden" -spoiler 1
        set a [list [sp_elements [sp_last_message]] [sp_row [sp_latest alice@example.com]]]
        tacky message send -acc $acc -chat alice@example.com -body "shown" -spoiler_hint "nothing"
        list $a [sp_elements [sp_last_message]] [sp_row [sp_latest alice@example.com]]
    } -result {{{{}} {1 {}}} {} {- -}}

test spoiler-a-long-hint-is-cut {a hint is trimmed and cut at 256 characters, sent and stored so} \
    {*}$sp_env -body {
        tacky message send -acc $acc -chat alice@example.com -body "x" -spoiler 1 \
            -spoiler_hint [string repeat h 300]
        list [string length [lindex [sp_elements [sp_last_message]] 0]] \
            [string length [dict get [sp_latest alice@example.com] spoiler_hint]]
    } -result {256 256}

test spoiler-a-retry-sends-the-element-again {a spoiler row still pending is resent with its <spoiler/> and hint} \
    {*}$sp_env -body {
        $::_client message messagestore store [list [dict create \
            timestamp 100 chat_jid alice@example.com \
            from_jid user@test.example.com body "again, hidden" \
            server_id "" own_id retry-spoiler raw_xml "" server_status pending \
            spoiler 1 spoiler_hint "act two"]]
        $::_client conn clear
        $::_client message RetryPending
        sp_elements [sp_last_message]
    } -result {{act two}}

test spoiler-a-file-carries-the-element {send_file -spoiler 1 (a url the host uploaded) goes out with the <spoiler/> and its row is a spoiler} \
    {*}$sp_env -body {
        tacky message send_file -acc $acc -chat alice@example.com -url https://up.example/a.png \
            -name a.png -size 10 -mime image/png -spoiler 1 -spoiler_hint "a picture"
        list [sp_elements [sp_last_message]] [sp_row [sp_latest alice@example.com]]
    } -result {{{a picture}} {1 {a picture}}}

test spoiler-a-received-spoiler-is-a-spoiler-row-and-its-alert-hides-the-words {a message with <spoiler/> is stored with spoiler and its hint, its words kept; its <Notify> body is the hint and says spoiler} \
    {*}$sp_env -body {
        $::_client conn feed [j message -type chat -id r1 -from alice@example.com/phone {
            j body -body "Snape kills Dumbledore"
            j spoiler -ns urn:xmpp:spoiler:0 -body "book six"
        }]
        set row [sp_latest alice@example.com]
        list [sp_row $row] [dict get $row content body] $::alerts
    } -result {{1 {book six}} {Snape kills Dumbledore} {{{book six} 1}}}

test spoiler-a-received-spoiler-without-a-hint-alerts-as-spoiler {an empty <spoiler/> stores an empty hint and alerts with the word Spoiler; an ordinary message alerts with its words and spoiler 0} \
    {*}$sp_env -body {
        $::_client conn feed [j message -type chat -id r2 -from alice@example.com/phone {
            j body -body "secret words"
            j spoiler -ns urn:xmpp:spoiler:0
        }]
        set a [sp_row [sp_latest alice@example.com]]
        $::_client conn feed [j message -type chat -id r3 -from alice@example.com/phone {
            j body -body "open words"
        }]
        list $a [sp_row [sp_latest alice@example.com]] $::alerts
    } -result {{1 {}} {- -} {{Spoiler 1} {{open words} 0}}}

test spoiler-the-first-hint-of-several-is-taken {several <spoiler/>s (one per xml:lang): the first with a hint is the row's} \
    {*}$sp_env -body {
        $::_client conn feed [j message -type chat -id r4 -from alice@example.com/phone {
            j body -body "words"
            j spoiler -ns urn:xmpp:spoiler:0
            j spoiler -ns urn:xmpp:spoiler:0 -xml:lang en -body "english hint"
            j spoiler -ns urn:xmpp:spoiler:0 -xml:lang de -body "deutscher Hinweis"
        }]
        sp_row [sp_latest alice@example.com]
    } -result {1 {english hint}}

test spoiler-a-carbon-of-our-own-spoiler-send-is-a-spoiler {our other device's spoiler, as a sent carbon, is a spoiler row of ours} \
    {*}$sp_env -body {
        $::_client conn feed [j message -from user@test.example.com -to user@test.example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id c9 -from user@test.example.com/phone -to alice@example.com {
                        j body -body "from the phone, hidden"
                        j spoiler -ns urn:xmpp:spoiler:0 -body "phone"
                    }
                }
            }
        }]
        set row [sp_latest alice@example.com]
        list [dict get $row is_outgoing] [sp_row $row]
    } -result {1 {1 phone}}

test spoiler-an-archived-spoiler-is-a-spoiler {a spoiler met in the archive catch-up is stored as one} \
    {*}$sp_env -body {
        tacky_catchup_run [dict create complete 1 messages [list \
            [j result -ns urn:xmpp:mam:2 -id a1 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp 2024-01-01T00:00:01Z
                    j message -from alice@example.com/phone -to $::acc -type chat -id m-a1 {
                        j body -body "archived ending"
                        j spoiler -ns urn:xmpp:spoiler:0 -body "old news"
                    }
                }
            }]]]
        set row [sp_latest alice@example.com]
        list [dict get $row content body] [sp_row $row]
    } -result {{archived ending} {1 {old news}}}

test spoiler-a-correction-adds-and-takes-the-spoiler-away {a peer's correction carrying <spoiler/> makes the row one with the new hint; the next, without it, takes it away} \
    {*}$sp_env -body {
        $::_client conn feed [j message -type chat -id e1 -from alice@example.com/phone {
            j body -body "first words"
        }]
        $::_client conn feed [j message -type chat -id e2 -from alice@example.com/phone {
            j body -body "first words, hidden"
            j replace -ns urn:xmpp:message-correct:0 -id e1
            j spoiler -ns urn:xmpp:spoiler:0 -body "now hidden"
        }]
        set a [sp_row [sp_latest alice@example.com]]
        $::_client conn feed [j message -type chat -id e3 -from alice@example.com/phone {
            j body -body "first words, open again"
            j replace -ns urn:xmpp:message-correct:0 -id e1
        }]
        set row [sp_latest alice@example.com]
        list $a [sp_row $row] [dict get $row content body]
    } -result {{1 {now hidden}} {- -} {first words, open again}}

test spoiler-our-edit-keeps-sets-and-clears-it {edit without -spoiler sends the row's <spoiler/> again and keeps it; -spoiler 1 with a new hint changes it; -spoiler 0 takes it away} \
    {*}$sp_env -body {
        set ts [tacky message send -acc $acc -chat alice@example.com -body "v1" -spoiler 1 -spoiler_hint h1]
        set id [dict get [sp_latest alice@example.com] id]
        tacky message edit -acc $acc -chat alice@example.com -id $id -body "v2"
        set a [list [sp_elements [sp_last_message]] [sp_row [sp_latest alice@example.com]]]
        tacky message edit -acc $acc -chat alice@example.com -id $id -body "v3" -spoiler 1 -spoiler_hint h3
        set b [list [sp_elements [sp_last_message]] [sp_row [sp_latest alice@example.com]]]
        tacky message edit -acc $acc -chat alice@example.com -id $id -body "v4" -spoiler 0
        set c [list [sp_elements [sp_last_message]] [sp_row [sp_latest alice@example.com]]]
        list $a $b $c [dict get [sp_latest alice@example.com] content body]
    } -result {{h1 {1 h1}} {h3 {1 h3}} {{} {- -}} v4}

test spoiler-a-tombstone-is-no-spoiler {a retracted spoiler row says no spoiler} \
    {*}$sp_env -body {
        $::_client conn feed [j message -type chat -id t1 -from alice@example.com/phone {
            j body -body "gone soon"
            j origin-id -ns urn:xmpp:sid:0 -id t1
            j spoiler -ns urn:xmpp:spoiler:0 -body "hint"
        }]
        $::_client conn feed [j message -type chat -id t2 -from alice@example.com/phone {
            j retract -ns urn:xmpp:message-retract:1 -id t1
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1
            j body -body "retracted"
        }]
        set row [sp_latest alice@example.com]
        list [dict get $row retracted] [sp_row $row]
    } -result {1 {- -}}

test spoiler-the-feature-is-advertised {urn:xmpp:spoiler:0 is among our disco features} \
    {*}$sp_env -body {
        expr {"urn:xmpp:spoiler:0" in [dict get [$::_client caps own] features]}
    } -result 1

test spoiler-parse-reads-a-direct-child-only {ParseSpoiler takes a <spoiler/> of its namespace as a direct child, not one of another namespace or nested} \
    -body {
        list [ParseSpoiler [j message { j body -body x; j spoiler -ns urn:xmpp:spoiler:0 -body " h " }]] \
            [ParseSpoiler [j message { j body -body x; j spoiler -ns urn:example:other -body h }]] \
            [ParseSpoiler [j message { j body -body x; j x -ns urn:example { j spoiler -ns urn:xmpp:spoiler:0 } }]]
    } -result {{1 h} {0 {}} {0 {}}}

test spoiler-a-reply-to-a-spoiler-quotes-nothing {a reply to a spoiler carries its <reply/> and no quote of the hidden words in its body} \
    {*}$sp_env -body {
        $::_client conn feed [j message -type chat -id q1 -from alice@example.com/phone {
            j body -body "the twist"
            j origin-id -ns urn:xmpp:sid:0 -id q1
            j spoiler -ns urn:xmpp:spoiler:0
        }]
        set id [dict get [sp_latest alice@example.com] id]
        tacky message send -acc $acc -chat alice@example.com -body "no way" -reply_to_id $id
        set st [sp_last_message]
        list [xsearch $st body -get body] [xsearch $st reply -get @id] \
            [llength [xsearch $st fallback -ns urn:xmpp:fallback:0]]
    } -result {{no way} q1 0}

test spoiler-a-reply-row-quotes-the-hint-alone {a row replying to a spoiler has reply_kind spoiler and its reply_body the hint, never the hidden words} \
    {*}$sp_env -body {
        $::_client conn feed [j message -type chat -id k1 -from alice@example.com/phone {
            j body -body "the twist"
            j origin-id -ns urn:xmpp:sid:0 -id k1
            j spoiler -ns urn:xmpp:spoiler:0 -body "movie"
        }]
        $::_client conn feed [j message -type chat -id k2 -from alice@example.com/phone {
            j body -body "did you see it?"
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id k1
        }]
        set row [sp_latest alice@example.com]
        list [dict get $row reply_kind] [dict get $row reply_body]
    } -result {spoiler movie}

# --- a spoiler over some of the words (spans-0.md) ----------------------------

set NS_SPANS https://ns.another.im/spans/0

test spoiler-a-reply-quote-covers-the-words-of-a-spoiler-span {a row replying to a message with a spoiler over some of its words quotes the rest, the covered words out of sight} \
    {*}$sp_env -body {
        $::_client conn feed [j message -type chat -id w1 -from alice@example.com/phone {
            j body -body "the butler did it, said Ann"
            j origin-id -ns urn:xmpp:sid:0 -id w1
            j spans -ns $::NS_SPANS { j spoiler -start 4 -end 17 }
        }]
        $::_client conn feed [j message -type chat -id w2 -from alice@example.com/phone {
            j body -body "no!"
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id w1
        }]
        set row [sp_latest alice@example.com]
        list [dict getdef $row reply_kind -] [dict get $row reply_body]
    } -result [list - "the \u2588\u2588\u2588, said Ann"]

test spoiler-a-reply-quoting-an-earlier-form-covers-it-whole {a reply quoting what a message said before its correction covers the whole quote when the message has a spoiler span: the spans are counted on its words as they stand now} \
    {*}$sp_env -body {
        $::_client conn feed [j message -type chat -id v1 -from alice@example.com/phone {
            j body -body "the butler did it"
            j origin-id -ns urn:xmpp:sid:0 -id v1
            j spans -ns $::NS_SPANS { j spoiler -start 4 -end 17 }
        }]
        $::_client conn feed [j message -type chat -id v2 -from alice@example.com/phone {
            j body -body "really?"
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id v1
        }]
        after 2
        $::_client conn feed [j message -type chat -id v3 -from alice@example.com/phone {
            j body -body "in the end, the gardener did it"
            j replace -ns urn:xmpp:message-correct:0 -id v1
            j spans -ns $::NS_SPANS { j spoiler -start 16 -end 31 }
        }]
        set row [sp_latest alice@example.com]
        list [dict get $row content body] [dict get $row reply_body]
    } -result [list really? \u2588\u2588\u2588]

test spoiler-an-alert-covers-the-words-of-a-spoiler-span {a message with a spoiler over some of its words alerts with the rest, the covered words out of sight, and says no spoiler: the message itself is none} \
    {*}$sp_env -body {
        $::_client conn feed [j message -type chat -id u1 -from alice@example.com/phone {
            j body -body "ending: the butler did it"
            j spans -ns $::NS_SPANS { j spoiler -start 8 -end 25 }
        }]
        set ::alerts
    } -result [list [list "ending: \u2588\u2588\u2588" 0]]
