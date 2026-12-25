# Unit tests for styling.tcl (XEP-0393 Message Styling): the parser against
# every example the XEP gives, the rows the store hands out, and the
# <unstyled/> hint on the live and the stored path.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set st_live [tacky_env -mock conn -account $acc]

# The store under test, as test_messagestore.tcl builds one.
set st_common {
    -setup {
        tacky_store create st_store
        tacky_messagestore create store -store st_store \
            -account [st_store account_id juliet@example.com]
    }
    -cleanup {
        store destroy
        st_store destroy
    }
}

proc st_msg {args} {
    set defaults {
        timestamp 1000000 chat_jid alice@example.com
        from_jid alice@example.com/phone body hello
        server_id "" own_id "" raw_xml ""
    }
    return [dict merge $defaults $args]
}

proc st_latest {} {
    lindex [dict get [store get latest alice@example.com] messages] 0
}

# =============================================================================
# Blocks (XEP §6.1)
# =============================================================================

test styling-ex2-spans-do-not-escape-blocks {Example 2: one plain block per line, no span across them} -body {
    styling::parse "There are three blocks in this body, one per line,\nbut there is no *formatting\nas spans* may not escape blocks."
} -result {{kind plain runs {{text {There are three blocks in this body, one per line,} styles {} marker 0}}} {kind plain runs {{text {but there is no *formatting} styles {} marker 0}}} {kind plain runs {{text {as spans* may not escape blocks.} styles {} marker 0}}}}

test styling-numeric-body-stays-its-text {a body that reads as a number parses as its own text, not the number} -body {
    lmap body {0x10 1e5 0b101 0o7 007 NaN 1.50 { 42 }} {
        dict get [lindex [dict get [lindex [styling::parse $body] 0] runs] 0] text
    }
} -result {0x10 1e5 0b101 0o7 007 NaN 1.50 { 42 }}

test styling-ex3-preformatted-block {Example 3: a fenced block with a language, the fences not in the text} -body {
    styling::parse "```ignored\n(println \"Hello, world!\")\n```\n\nThis should show up as monospace, preformatted text ⤴"
} -result {{kind pre text {(println "Hello, world!")} lang ignored fence 1} {kind plain runs {}} {kind plain runs {{text {This should show up as monospace, preformatted text ⤴} styles {} marker 0}}}}

test styling-ex4-unclosed-fence-in-a-quote {Example 4: an unclosed fence runs to the end of its parent, the quote} -body {
    styling::parse "> ```\n> (println \"Hello, world!\")\n\nThe entire blockquote is a preformatted text block, but this line\nis plaintext!"
} -result {{kind quote depth 1 blocks {{kind pre text {(println "Hello, world!")} lang {} fence 1}}} {kind plain runs {}} {kind plain runs {{text {The entire blockquote is a preformatted text block, but this line} styles {} marker 0}}} {kind plain runs {{text {is plaintext!} styles {} marker 0}}}}

test styling-unclosed-fence-runs-to-the-end {a fence nobody closed takes every remaining line} -body {
    set blk [lindex [styling::parse "```\ncode\nmore"] 0]
    list [dict get $blk kind] [dict get $blk lang] [split [dict get $blk text] \n]
} -result {pre {} {code more}}

test styling-fence-language-and-text-after {the language is what follows the opening fence; text after the closing fence is its own block} -body {
    styling::parse "```tcl\nputs hi\n```\nafter"
} -result {{kind pre text {puts hi} lang tcl fence 1} {kind plain runs {{text after styles {} marker 0}}}}

test styling-closing-fence-is-three-graves-alone {a line with more than the three graves does not close the block} -body {
    set blk [lindex [styling::parse "```\nx\n```y\n```"] 0]
    split [dict get $blk text] \n
} -result {x ```y}

test styling-no-spans-inside-pre {directives inside a preformatted block are text} -body {
    styling::parse "```\n*not bold*\n```"
} -result {{kind pre text {*not bold*} lang {} fence 1}}

test styling-ex5-quotation {Example 5: a quote, then a blank line, then plain text} -body {
    styling::parse "> That that is, is.\n\nSaid the old hermit of Prague."
} -result {{kind quote depth 1 blocks {{kind plain runs {{text {That that is, is.} styles {} marker 0}}}}} {kind plain runs {}} {kind plain runs {{text {Said the old hermit of Prague.} styles {} marker 0}}}}

test styling-ex6-nested-quotation {Example 6: a quote inside a quote carries depth 2} -body {
    styling::parse ">> That that is, is.\n> Said the old hermit of Prague.\n\nWho?"
} -result {{kind quote depth 1 blocks {{kind quote depth 2 blocks {{kind plain runs {{text {That that is, is.} styles {} marker 0}}}}} {kind plain runs {{text {Said the old hermit of Prague.} styles {} marker 0}}}}} {kind plain runs {}} {kind plain runs {{text Who? styles {} marker 0}}}}

test styling-quote-strips-one-whitespace {only the first leading whitespace after > is trimmed; none is fine too} -body {
    styling::parse ">a\n>  b\n>"
} -result {{kind quote depth 1 blocks {{kind plain runs {{text a styles {} marker 0}}} {kind plain runs {{text { b} styles {} marker 0}}} {kind plain runs {}}}}}

test styling-quote-ends-at-a-plain-line {the quote stops at the first line without a >} -body {
    styling::parse "> a\nb"
} -result {{kind quote depth 1 blocks {{kind plain runs {{text a styles {} marker 0}}}}} {kind plain runs {{text b styles {} marker 0}}}}

test styling-spans-inside-a-quote {the quoted text is parsed for spans} -body {
    styling::parse "> *bold* in quote"
} -result {{kind quote depth 1 blocks {{kind plain runs {{text * styles bold marker 1} {text bold styles bold marker 0} {text * styles bold marker 1} {text { in quote} styles {} marker 0}}}}}}

# =============================================================================
# Spans (XEP §6.2): the list of what is styled
# =============================================================================

test styling-span-plain {plain span} -body {
    styling::parse "plain span"
} -result {{kind plain runs {{text {plain span} styles {} marker 0}}}}

test styling-span-strong {*strong span*: the directives are marker runs with the span's style} -body {
    styling::parse "*strong span*"
} -result {{kind plain runs {{text * styles bold marker 1} {text {strong span} styles bold marker 0} {text * styles bold marker 1}}}}

test styling-span-emphasis-between-plain {plain _emphasis_ plain} -body {
    styling::parse "plain _emphasis_ plain"
} -result {{kind plain runs {{text {plain } styles {} marker 0} {text _ styles italic marker 1} {text emphasis styles italic marker 0} {text _ styles italic marker 1} {text { plain} styles {} marker 0}}}}

test styling-span-pre-then-strong {`pre` plain *strong*} -body {
    styling::parse "`pre` plain *strong*"
} -result {{kind plain runs {{text ` styles mono marker 1} {text pre styles mono marker 0} {text ` styles mono marker 1} {text { plain } styles {} marker 0} {text * styles bold marker 1} {text strong styles bold marker 0} {text * styles bold marker 1}}}}

test styling-span-strong-then-text-with-a-stray-directive {*strong*plain*: the last * follows a letter and opens nothing} -body {
    styling::parse "*strong*plain*"
} -result {{kind plain runs {{text * styles bold marker 1} {text strong styles bold marker 0} {text * styles bold marker 1} {text plain* styles {} marker 0}}}}

test styling-span-directive-followed-by-space-is-text {* plain *strong*} -body {
    styling::parse "* plain *strong*"
} -result {{kind plain runs {{text {* plain } styles {} marker 0} {text * styles bold marker 1} {text strong styles bold marker 0} {text * styles bold marker 1}}}}

# The XEP's list of what styles nothing.

test styling-nothing-closing-without-opening {not strong*} -body {
    styling::parse "not strong*"
} -result {{kind plain runs {{text {not strong*} styles {} marker 0}}}}

test styling-nothing-unclosed {*not strong} -body {
    styling::parse "*not strong"
} -result {{kind plain runs {{text {*not strong} styles {} marker 0}}}}

test styling-nothing-across-lines {*not \n strong*: a span never crosses a line} -body {
    styling::parse "*not \n strong*"
} -result {{kind plain runs {{text {*not } styles {} marker 0}}} {kind plain runs {{text { strong*} styles {} marker 0}}}}

test styling-nothing-closer-after-space {*not *strong: a * after whitespace closes nothing} -body {
    styling::parse "*not *strong"
} -result {{kind plain runs {{text {*not *strong} styles {} marker 0}}}}

test styling-nothing-two-directives {**} -body {
    styling::parse "**"
} -result {{kind plain runs {{text ** styles {} marker 0}}}}

test styling-nothing-three-directives {***} -body {
    styling::parse "***"
} -result {{kind plain runs {{text *** styles {} marker 0}}}}

test styling-nothing-four-directives {****} -body {
    styling::parse "****"
} -result {{kind plain runs {{text **** styles {} marker 0}}}}

test styling-nothing-closer-preceded-by-space {*not bold *} -body {
    styling::parse "*not bold *"
} -result {{kind plain runs {{text {*not bold *} styles {} marker 0}}}}

test styling-nothing-opener-followed-by-space {_ not_} -body {
    styling::parse "_ not_"
} -result {{kind plain runs {{text {_ not_} styles {} marker 0}}}}

test styling-nothing-opener-inside-a-word {dis~likes~: a directive after a letter opens nothing} -body {
    styling::parse "dis~likes~"
} -result {{kind plain runs {{text dis~likes~ styles {} marker 0}}}}

test styling-nothing-after-a-closing-directive {*a*_b_: after a closing directive is not a place to open} -body {
    styling::parse "*a*_b_"
} -result {{kind plain runs {{text * styles bold marker 1} {text a styles bold marker 0} {text * styles bold marker 1} {text _b_ styles {} marker 0}}}}

# The XEP's examples per style.

test styling-ex7-plain-before-a-span {Example 7: two spans} -body {
    styling::parse "Two spans, both *alike in dignity*"
} -result {{kind plain runs {{text {Two spans, both } styles {} marker 0} {text * styles bold marker 1} {text {alike in dignity} styles bold marker 0} {text * styles bold marker 1}}}}

test styling-ex8-italic {Example 8: emphasis, on two lines} -body {
    styling::parse "The full title is _Twelfth Night, or What You Will_ but\n_most_ people shorten it."
} -result {{kind plain runs {{text {The full title is } styles {} marker 0} {text _ styles italic marker 1} {text {Twelfth Night, or What You Will} styles italic marker 0} {text _ styles italic marker 1} {text { but} styles {} marker 0}}} {kind plain runs {{text _ styles italic marker 1} {text most styles italic marker 0} {text _ styles italic marker 1} {text { people shorten it.} styles {} marker 0}}}}

test styling-ex9-strong {Example 9: strong} -body {
    styling::parse "The full title is \"Twelfth Night, or What You Will\" but\n*most* people shorten it."
} -result {{kind plain runs {{text {The full title is "Twelfth Night, or What You Will" but} styles {} marker 0}}} {kind plain runs {{text * styles bold marker 1} {text most styles bold marker 0} {text * styles bold marker 1} {text { people shorten it.} styles {} marker 0}}}}

test styling-ex10-strike-closes-inside-a-word {Example 10: ~dis~likes} -body {
    styling::parse "Everyone ~dis~likes cake."
} -result {{kind plain runs {{text {Everyone } styles {} marker 0} {text ~ styles strike marker 1} {text dis styles strike marker 0} {text ~ styles strike marker 1} {text {likes cake.} styles {} marker 0}}}}

test styling-ex11-monospace {Example 11: a preformatted span} -body {
    styling::parse "Wow, I can write in `monospace`!"
} -result {{kind plain runs {{text {Wow, I can write in } styles {} marker 0} {text ` styles mono marker 1} {text monospace styles mono marker 0} {text ` styles mono marker 1} {text ! styles {} marker 0}}}}

test styling-mono-is-not-parsed-inside {This is `*monospace*`: directives inside a mono span are text} -body {
    styling::parse "This is `*monospace*`"
} -result {{kind plain runs {{text {This is } styles {} marker 0} {text ` styles mono marker 1} {text *monospace* styles mono marker 0} {text ` styles mono marker 1}}}}

test styling-mono-inside-strong {This is *`monospace and bold`*: the mono span accumulates the outer style} -body {
    styling::parse "This is *`monospace and bold`*"
} -result {{kind plain runs {{text {This is } styles {} marker 0} {text * styles bold marker 1} {text ` styles {bold mono} marker 1} {text {monospace and bold} styles {bold mono} marker 0} {text ` styles {bold mono} marker 1} {text * styles bold marker 1}}}}

test styling-nested-italic-in-bold {*bold _ital_ x*: nested spans accumulate} -body {
    styling::parse "*bold _ital_ x*"
} -result {{kind plain runs {{text * styles bold marker 1} {text {bold } styles bold marker 0} {text _ styles {bold italic} marker 1} {text ital styles {bold italic} marker 0} {text _ styles {bold italic} marker 1} {text { x} styles bold marker 0} {text * styles bold marker 1}}}}

test styling-nested-right-after-the-opener {*_bold italic_*: a directive may open right after another opening directive} -body {
    styling::parse "*_bold italic_*"
} -result {{kind plain runs {{text * styles bold marker 1} {text _ styles {bold italic} marker 1} {text {bold italic} styles {bold italic} marker 0} {text _ styles {bold italic} marker 1} {text * styles bold marker 1}}}}

test styling-lazy-closer-skips-an-invalid-one {*not *strong*: the first valid closer ends the span, the * after a space inside is text} -body {
    styling::parse "*not *strong*"
} -result {{kind plain runs {{text * styles bold marker 1} {text {not *strong} styles bold marker 0} {text * styles bold marker 1}}}}

test styling-unicode-whitespace-counts {a no-break space before a directive lets it open} -body {
    set runs [dict get [lindex [styling::parse "a\u00a0*b*"] 0] runs]
    list [llength $runs] [string length [dict get [lindex $runs 0] text]] [dict get [lindex $runs 2] styles]
} -result {4 2 bold}

test styling-empty-body {an empty body is one empty plain block} -body {
    styling::parse ""
} -result {{kind plain runs {}}}

# =============================================================================
# The gate and the hint
# =============================================================================

test styling-wants {only the five characters make a body worth parsing} -body {
    list [styling::wants "hello there"] [styling::wants "a > b"] [styling::wants "x_y"] \
        [styling::wants "1 ~ 2"] [styling::wants "a`b"] [styling::wants "2*3"]
} -result {0 1 1 1 1 1}

test styling-unstyled-hint {the hint is found in a stanza whichever quotes it uses, and not in a body that names the namespace} -body {
    list [styling::unstyled_hint "<message><body>&gt; _ &lt;</body><unstyled xmlns='urn:xmpp:styling:0'/></message>"] \
        [styling::unstyled_hint {<message><unstyled xmlns="urn:xmpp:styling:0"></unstyled><body>x</body></message>}] \
        [styling::unstyled_hint "<message><body>see urn:xmpp:styling:0</body></message>"] \
        [styling::unstyled_hint ""]
} -result {1 1 0 0}

# =============================================================================
# Rows from the store (RowToDict)
# =============================================================================

test styling-row-with-a-span-gets-styled {a stored *bold* row carries the tree beside the body as it was sent, and no span list} \
    {*}$st_common \
    -body {
        store store [list [st_msg body "*bold*"]]
        set m [st_latest]
        list [dict get $m styled] [dict get $m content body] [dict exists $m content formatting]
    } -result {{{kind plain runs {{text * styles bold marker 1} {text bold styles bold marker 0} {text * styles bold marker 1}}}} *bold* 0}

test styling-row-plain-has-no-key {a row without a directive character has no styled key} \
    {*}$st_common \
    -body {
        store store [list [st_msg body "hello there"]]
        dict exists [st_latest] styled
    } -result 0

test styling-row-any-directive-character-gets-the-key {a > in the middle of a line is enough for the key, and parses as plain text} \
    {*}$st_common \
    -body {
        store store [list [st_msg body "a > b"]]
        dict get [st_latest] styled
    } -result {{kind plain runs {{text {a > b} styles {} marker 0}}}}

test styling-row-unstyled-hint-from-raw-xml {the stored stanza's <unstyled/> keeps the key off} \
    {*}$st_common \
    -body {
        store store [list [st_msg body "> _ <" \
            raw_xml "<message xmlns='jabber:client'><body>&gt; _ &lt;</body><unstyled xmlns='urn:xmpp:styling:0'/></message>"]]
        set m [st_latest]
        list [dict exists $m styled] [dict get $m content body]
    } -result {0 {> _ <}}

test styling-row-url-only-share-has-no-key {a share whose body is only its url styles nothing} \
    {*}$st_common \
    -body {
        set url https://share.example.com/~ann/a_b.png
        store store [list [st_msg body $url \
            attachments [list [dict create url $url type image name a_b.png]]]]
        set m [st_latest]
        list [dict get $m content type] [dict exists $m styled]
    } -result {media 0}

test styling-row-caption-is-styled {a share with a caption styles the caption} \
    {*}$st_common \
    -body {
        store store [list [st_msg body "look, _this_" \
            attachments [list [dict create url https://share.example.com/x.png type image name x.png]]]]
        dict get [st_latest] styled
    } -result {{kind plain runs {{text {look, } styles {} marker 0} {text _ styles italic marker 1} {text this styles italic marker 0} {text _ styles italic marker 1}}}}

# =============================================================================
# The live path: ParseMessage reads the hint, the store reads it back
# =============================================================================

test styling-live-parsemessage-reads-the-hint {ParseMessage sets unstyled from <unstyled xmlns='urn:xmpp:styling:0'/>, and writes it into raw_xml} \
    {*}$st_live \
    -body {
        set hinted [j message -from alice@example.com/x -type chat {
            j body -body "> _ <"
            j unstyled -ns urn:xmpp:styling:0
        }]
        set plain [j message -from alice@example.com/x -type chat {
            j body -body "> _ <"
        }]
        set m1 [$::_client message ParseMessage $hinted \
            -chat_jid alice@example.com -timestamp 1000 -server_id ""]
        set m2 [$::_client message ParseMessage $plain \
            -chat_jid alice@example.com -timestamp 1001 -server_id ""]
        list [dict get $m1 unstyled] [styling::unstyled_hint [dict get $m1 raw_xml]] \
            [dict get $m2 unstyled] [styling::unstyled_hint [dict get $m2 raw_xml]]
    } -result {1 1 0 0}

test styling-live-stored-row-honours-the-hint {the hinted row comes back without styled, the plain one with a quote} \
    {*}$st_live \
    -body {
        set hinted [j message -from alice@example.com/x -type chat {
            j body -body "> _ <"
            j unstyled -ns urn:xmpp:styling:0
        }]
        set plain [j message -from alice@example.com/x -type chat {
            j body -body "> _ <"
        }]
        $::_client message messagestore store [list \
            [$::_client message ParseMessage $hinted \
                -chat_jid alice@example.com -timestamp 1000 -server_id s1] \
            [$::_client message ParseMessage $plain \
                -chat_jid alice@example.com -timestamp 1001 -server_id s2]]
        set rows [dict get [$::_client message messagestore get latest alice@example.com] messages]
        list [dict exists [lindex $rows 0] styled] [dict get [lindex $rows 1] styled]
    } -result {0 {{kind quote depth 1 blocks {{kind plain runs {{text {_ <} styles {} marker 0}}}}}}}

# =============================================================================
# XEP-0245 The /me Command: the row's `me`, the previews, the wire
# =============================================================================

# The live client with notifications undelayed, and Alice in the roster, so
# the author module names her before anything asks it.
set st_me [tacky_env -mock conn -account $acc -extra-setup {
    [$::_client cget -owner] setting set -key notify_delay_ms -value 0
    $::_client roster StoreItem [j item -jid alice@example.com -name Alice -subscription both]
    set ::st_alerts {}
    tacky listen notify <Notify> {apply {{ev} {
        lappend ::st_alerts [list [dict get $ev -jid] [dict get $ev -nick] [dict get $ev -body]]
    }}}
}]

proc st_feed_chat {id body {replaceId ""}} {
    $::_client conn feed [j message -type chat -from alice@example.com/phone -id $id {
        j origin-id -ns urn:xmpp:sid:0 -id $id
        j body -body $body
        if {$replaceId ne ""} {
            j replace -ns urn:xmpp:message-correct:0 -id $replaceId
        }
    }]
}

proc st_live_latest {chat} {
    lindex [dict get [$::_client message messagestore get latest $chat] messages] end
}

proc st_chat_entry {chat} {
    foreach e [$::_client chatlist get] {
        if {[dict get $e jid] eq $chat} { return $e }
    }
    return ""
}

test styling-me-rule {only "/me " at the very start of the body is the command: the space is part of it, case and position matter} -body {
    lmap body [list "/me waves" "/me " "/me  waves" "/me waves\nand more" \
                    "/me" "/me\nwaves" "/me\twaves" "/meh" "/ME waves" \
                    " /me waves" "hi\n/me waves" "> /me waves" ""] {
        styling::is_me $body
    }
} -result {1 1 1 1 0 0 0 0 0 0 0 0 0}

test styling-me-text {the name stands where the command was; the rest is kept as written} -body {
    list [styling::me_text "/me waves" Alice] [styling::me_text "/me  shrugs\nok" bob] \
        [styling::me_text "/me " Alice]
} -result [list {* Alice waves} "* bob  shrugs\nok" {* Alice }]

test styling-me-row-flag {a stored /me row says me and keeps its body as sent; "/me" alone and "/me" then a newline do not} \
    {*}$st_common \
    -body {
        store store [list [st_msg timestamp 1 body "/me waves"] \
            [st_msg timestamp 2 body "/me"] [st_msg timestamp 3 body "/me\nwaves"] \
            [st_msg timestamp 4 body "say /me waves"]]
        lmap m [dict get [store get latest alice@example.com] messages] {
            list [dict getdef $m me 0] [dict get $m content body]
        }
    } -result [list {1 {/me waves}} {0 /me} [list 0 "/me\nwaves"] {0 {say /me waves}}]

test styling-me-row-styled-from-the-rest {a /me row's styled is the text after the command; a plain action has none} \
    {*}$st_common \
    -body {
        store store [list [st_msg timestamp 1 body "/me waves *hard*"] \
            [st_msg timestamp 2 body "/me waves"]]
        lassign [dict get [store get latest alice@example.com] messages] a b
        list [dict get $a me] [dict get $a styled] [dict get $b me] [dict exists $b styled]
    } -result {1 {{kind plain runs {{text {waves } styles {} marker 0} {text * styles bold marker 1} {text hard styles bold marker 0} {text * styles bold marker 1}}}} 1 0}

test styling-me-row-caption {a share whose caption begins with /me is an action too} \
    {*}$st_common \
    -body {
        store store [list [st_msg body "/me found this" \
            attachments [list [dict create url https://share.example.com/x.png type image name x.png]]]]
        set m [st_latest]
        list [dict get $m content type] [dict get $m me]
    } -result {media 1}

test styling-me-live-1to1-notification-and-chat-list {an incoming /me reads "* <name> <rest>" on the notification and the chat list's last line} \
    {*}$st_me \
    -body {
        st_feed_chat m1 "/me waves"
        set m [st_live_latest alice@example.com]
        set tail [dict get [st_chat_entry alice@example.com] last_message]
        list [dict get $m me] [dict get $m content body] $::st_alerts \
            [dict get $tail me] [dict get $tail me_text]
    } -result {1 {/me waves} {{alice@example.com Alice {* Alice waves}}} 1 {* Alice waves}}

test styling-me-plain-message-has-no-stand-in {a plain message's notification and last line are its body, with no me_text} \
    {*}$st_me \
    -body {
        st_feed_chat m1 "/meh, whatever"
        set tail [dict get [st_chat_entry alice@example.com] last_message]
        list [dict exists $tail me] [dict exists $tail me_text] [lindex $::st_alerts 0 2]
    } -result {0 0 {/meh, whatever}}

test styling-me-edit-keeps-the-rule {a correction is judged by its new body: into an action, kept one, out of it} \
    {*}$st_me \
    -body {
        st_feed_chat m1 "waves"
        set out [list [dict exists [st_live_latest alice@example.com] me]]
        st_feed_chat m2 "/me waves" m1
        set m [st_live_latest alice@example.com]
        lappend out [dict get $m me] [dict get $m edited] \
            [dict get [st_chat_entry alice@example.com] last_message me_text]
        st_feed_chat m3 "/me waves back" m1
        lappend out [dict get [st_live_latest alice@example.com] me]
        st_feed_chat m4 "waves" m1
        set m [st_live_latest alice@example.com]
        lappend out [dict exists $m me] [dict get $m content body] \
            [llength [dict get [$::_client message messagestore get latest alice@example.com] messages]]
    } -result {0 1 1 {* Alice waves} 1 0 waves 1}

test styling-me-groupchat {a room's /me action is flagged and named by the occupant's nick} \
    {*}$st_me \
    -body {
        $::_client muc join -jid room@muc.example.com -nick me
        $::_client conn feed [j presence -from room@muc.example.com/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                j status -code 110
            }
        }]
        tacky notify set -acc $acc -chat room@muc.example.com?join -muted 0
        $::_client conn feed [j message -type groupchat -id r1 \
            -from room@muc.example.com/bob {
                j body -body "/me pours the coffee"
            }]
        set m [st_live_latest room@muc.example.com?join]
        set tail [dict get [st_chat_entry room@muc.example.com?join] last_message]
        list [dict get $m me] [dict get $m from_jid] $::st_alerts [dict get $tail me_text]
    } -result {1 room@muc.example.com/bob {{room@muc.example.com?join bob {* bob pours the coffee}}} {* bob pours the coffee}}

test styling-me-send-goes-as-typed {message send sends "/me waves" as the body, and our own row is an action too} \
    {*}$st_me \
    -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "/me waves"
        set bodies {}
        foreach stanza [$::_client conn get_written] {
            if {[dict get $stanza tag] eq "message"} {
                lappend bodies [xsearch $stanza body -get body]
            }
        }
        set m [st_live_latest alice@example.com]
        list $bodies [dict get $m is_outgoing] [dict get $m me] $::st_alerts
    } -result {{{/me waves}} 1 1 {}}

test styling-me-crosses-the-wire {me is a JSON boolean on a history row and on a chat entry's last_message, me_text a string} \
    {*}$st_me \
    -body {
        package require tacky::core::wire
        st_feed_chat m1 "/me waves"
        set row [st_live_latest alice@example.com]
        set entry [st_chat_entry alice@example.com]
        set history [::tacky::core::wire::jsonify convert message/history [list $row]]
        set item [::tacky::core::wire::jsonify convert chatlist/<Item> \
            [dict create jid alice@example.com item $entry]]
        list [string match {*"me":true*} $history] \
            [string match {*"body":"/me waves"*} $history] \
            [string match {*"last_message":\{*"me":true*"me_text":"\* Alice waves"*} $item]
    } -result {1 1 1}

# =============================================================================
# Size: the parser runs on every row read, so a remote body must not stall
# the backend (review 2026-09-24, finding 2)
# =============================================================================

# The styles under marks as each character's own answer, what MarkRuns must say.
proc st_by_character {runs at marks} {
    set out {}
    foreach r $runs {
        foreach ch [split [dict get $r text] ""] {
            set styles [dict get $r styles]
            foreach m $marks {
                if {$at < [dict get $m begin] || $at >= [dict get $m end]} continue
                foreach s [dict get $m styles] { if {$s ni $styles} { lappend styles $s } }
            }
            lappend out [list $ch $styles [dict get $r marker]]
            incr at
        }
    }
    return $out
}

test styling-marks-cut-a-line-where-they-begin-and-end \
    {over 400 small lines with styles of their own and up to five marks, overlapping, outside, over a line's end: the runs say of every character what the marks over it do, and no two neighbours are alike} \
    -body {
        expr {srand(157)}
        set r [list apply {{n} { expr {int(rand() * $n)} }}]
        set bad {}
        for {set k 0} {$k < 400 && $bad eq ""} {incr k} {
            set runs {}
            set len 0
            for {set j [{*}$r 4]} {$j >= 0} {incr j -1} {
                set t [string range "añb 😀 c&d" 0 [{*}$r 9]]
                incr len [string length $t]
                lappend runs [styling::Run $t [lindex {{} bold {italic mono}} [{*}$r 3]] [{*}$r 2]]
            }
            set at [{*}$r 6]
            set marks {}
            for {set j [{*}$r 6]} {$j > 0} {incr j -1} {
                set b [{*}$r [expr {$at + $len + 3}]]
                lappend marks [dict create kind markup begin $b end [expr {$b + 1 + [{*}$r 12]}] \
                    styles [lindex {bold {italic strike} mono} [{*}$r 3]]]
            }
            set got [styling::MarkRuns $runs $at $len $marks]
            if {[st_by_character $got 0 {}] ne [st_by_character $runs $at $marks]} { set bad [list $runs $at $marks $got] }
            foreach a [lrange $got 0 end-1] b [lrange $got 1 end] {
                if {[dict remove $a text] eq [dict remove $b text]} { set bad [list alike $got] }
            }
        }
        set bad
    } -result {}

test styling-size-cap-64k-body-unstyled {a 64 KiB body gets no styled key, and answering takes no time} \
    -body {
        set body [string repeat "*a " 21846]
        set ms [lindex [time {set out [styling::row_blocks $body ""]}] 0]
        list [string length $body] $out [expr {$ms / 1000 < 1000}]
    } -result {65538 {} 1}

test styling-size-directive-heavy-body-is-linear {15 KB of opening directives that never close parse in well under a second} \
    -body {
        set body [string repeat "*a " 5000]
        set ms [expr {[lindex [time {set blocks [styling::row_blocks $body ""]}] 0] / 1000}]
        set runs [dict get [lindex $blocks 0] runs]
        list [llength $blocks] [llength $runs] [dict get [lindex $runs 0] styles] \
            [expr {$ms < 1000}] $ms
    } -result {1 1 {} 1 *} -match glob

test styling-size-deep-quote-is-bounded {4000 nested quote markers parse in well under a second; nesting stops at the cap} \
    -body {
        set body "[string repeat {>} 4000]x"
        set ms [expr {[lindex [time {set blocks [styling::parse $body]}] 0] / 1000}]
        set depth 0
        set b [lindex $blocks 0]
        while {[dict get $b kind] eq "quote"} {
            set depth [dict get $b depth]
            set b [lindex [dict get $b blocks] 0]
        }
        list $depth [dict get $b kind] [string range [dict get [lindex [dict get $b runs] 0] text] 0 3] \
            [expr {$ms < 1000}] $ms
    } -result {8 plain >>>> 1 *} -match glob

test styling-a-text-read-is-kept {the blocks of a text read before are the same ones, no more than KEPT texts are kept, and the unstyled hint is asked each time} -body {
    set a [styling::row_blocks "*one*" ""]
    set n0 [dict size $::styling::Read]
    set b [styling::row_blocks "*one*" ""]
    set hint [styling::row_blocks "*one*" "<m><unstyled xmlns='urn:xmpp:styling:0'/></m>"]
    for {set i 0} {$i < 100} {incr i} { styling::row_blocks "*n$i*" "" }
    list [expr {$a eq $b}] $hint [expr {[dict size $::styling::Read] <= $::styling::KEPT}] [expr {[styling::row_blocks "*one*" ""] eq $a}]
} -result {1 {} 1 1}

test styling-size-spans-still-close-across-a-long-line {the linear closer finds the same closer the scan did} \
    -body {
        set body "*bold* [string repeat {*a } 3000]tail"
        set runs [dict get [lindex [styling::parse $body] 0] runs]
        list [llength $runs] [lmap r [lrange $runs 0 2] {list [dict get $r text] [dict get $r styles] [dict get $r marker]}] \
            [dict get [lindex $runs 3] styles] [string range [dict get [lindex $runs 3] text] 0 5]
    } -result {4 {{* bold 1} {bold bold 0} {* bold 1}} {} { *a *a}}
