# XEP-0444 reactions: what a <reaction/> may hold, and one reactor's set per
# message whichever of the message's ids it was sent against.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc]

proc rx_latest {jid} {
    dict get [$::_client message messagestore get latest $jid] messages
}

test reaction-one-emoji-accepts-single-graphemes \
    {one emoji, a ZWJ family, a flag, a subdivision flag, a keycap and a skin tone are each one emoji} \
    -body {
        lmap e [list 👍 ❤️ 👨‍👩‍👧 🇩🇪 🏴󠁧󠁢󠁥󠁮󠁧󠁿 1️⃣ #⃣ 👍🏽 ☺] { reaction_is_one_emoji $e }
    } -result {1 1 1 1 1 1 1 1 1}

test reaction-one-emoji-accepts-the-emoji-unicode-files-as-punctuation \
    {double exclamation, interrobang, information, wavy dash and part alternation mark are emoji, with or without U+FE0F} \
    -body {
        lmap e [list ‼️ ⁉️ ℹ️ 〰️ 〽️ ‼ ℹ] { reaction_is_one_emoji $e }
    } -result {1 1 1 1 1 1 1}

test reaction-incoming-keeps-double-exclamation \
    {a received reaction of U+203C U+FE0F is kept} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body hi
        }]
        $::_client conn feed [j message -type chat -id r1 -from alice@example.com/phone {
            j reactions -ns urn:xmpp:reactions:0 -id m1 {
                j reaction -body ‼️
            }
        }]
        dict keys [dict get [lindex [rx_latest alice@example.com] 0] reactions]
    } -result ‼️

test reaction-one-emoji-refuses-the-rest \
    {text, two emoji, two flags, a bare digit, a dangling joiner, a space and a long run are not one emoji} \
    -body {
        lmap e [list "" a lol 👍👍 🇩🇪🇫🇷 1 "👍‍" " 👍" "👍 " < 好 [string repeat 👍 40] \
                "‍👍" "️"] {
            reaction_is_one_emoji $e
        }
    } -result {0 0 0 0 0 0 0 0 0 0 0 0 0 0}

test reaction-one-emoji-refuses-unassigned-private-use-and-surrogates \
    {an unassigned code point, a private-use one, a lone surrogate, and an emoji modified by one of them are not one emoji} \
    -body {
        lmap cp {0x1FAFF 0x1F7DA 0xE000 0xF0000 0x10FFFD 0xD83D 0xDE00} {
            set ch [format %c $cp]
            list [reaction_is_one_emoji $ch] [reaction_is_one_emoji $ch\uFE0F] \
                [reaction_is_one_emoji 👍\u200D$ch]
        }
    } -result {{0 0 0} {0 0 0} {0 0 0} {0 0 0} {0 0 0} {0 0 0} {0 0 0}}

test reaction-incoming-keeps-only-single-emoji \
    {a received set keeps each <reaction/> that is one emoji and drops the others} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body hi
        }]
        $::_client conn feed [j message -type chat -id r1 -from alice@example.com/phone {
            j reactions -ns urn:xmpp:reactions:0 -id m1 {
                j reaction -body lol
                j reaction -body 👍
                j reaction -body 👍👍
                j reaction -body [string repeat x 5000]
                j reaction -body 👍
            }
        }]
        dict keys [dict get [lindex [rx_latest alice@example.com] 0] reactions]
    } -result {👍}

test reaction-incoming-set-is-bounded \
    {one reactor's set keeps at most twenty emoji} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body hi
        }]
        set many {😀 😁 😂 🤣 😃 😄 😅 😆 😉 😊 😋 😎 😍 😘 🥰 😗 😙 😚 🙂 🤗 🤩 🤔 🤨 😐}
        $::_client conn feed [j message -type chat -id r1 -from alice@example.com/phone {
            j reactions -ns urn:xmpp:reactions:0 -id m1 {
                foreach e $many { j reaction -body $e }
            }
        }]
        dict size [dict get [lindex [rx_latest alice@example.com] 0] reactions]
    } -result {20}

test reaction-react-refuses-what-is-not-one-emoji \
    {message react with text or two emoji is an error and sends nothing} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body hi
        }]
        set ts [dict get [lindex [rx_latest alice@example.com] 0] timestamp]
        $::_client conn clear
        set r [catch {tacky message react -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -emoji lol} err]
        list $r [string match "*not one emoji*" $err] [llength [$::_client conn get_written]]
    } -result {1 1 0}

test reaction-one-set-per-reactor-whichever-id-it-names \
    {a sender citing a message by origin-id and then by stanza-id has one set, the newer} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j origin-id -ns urn:xmpp:sid:0 -id m1
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by user@test.example.com
            j body -body hi
        }]
        $::_client conn feed [j message -type chat -id r1 -from alice@example.com/phone {
            j reactions -ns urn:xmpp:reactions:0 -id m1 { j reaction -body 👍 }
        }]
        $::_client conn feed [j message -type chat -id r2 -from alice@example.com/phone {
            j reactions -ns urn:xmpp:reactions:0 -id srv1 { j reaction -body 🎉 }
        }]
        dict get [lindex [rx_latest alice@example.com] 0] reactions
    } -result {🎉 {reactors alice@example.com mine 0}}

test reaction-sets-filed-before-the-message-are-one-reactor \
    {two sets one sender filed under two ids before the message was stored count once, the newer} \
    {*}$common -body {
        $::_client message messagestore applyReaction alice@example.com m1 alice@example.com alice@example.com 0 {👍} 100
        $::_client message messagestore applyReaction alice@example.com srv1 alice@example.com alice@example.com 0 {🎉} 200
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j origin-id -ns urn:xmpp:sid:0 -id m1
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by user@test.example.com
            j body -body hi
        }]
        dict get [lindex [rx_latest alice@example.com] 0] reactions
    } -result {🎉 {reactors alice@example.com mine 0}}

test reaction-to-a-correction-lands-on-the-original \
    {a reaction naming a correction's id is a reaction to the message it corrected} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body helo
        }]
        $::_client conn feed [j message -type chat -id m2 -from alice@example.com/phone {
            j replace -ns urn:xmpp:message-correct:0 -id m1
            j body -body hello
        }]
        $::_client conn feed [j message -type chat -id r1 -from bob@example.com/pc {
            j body -body unrelated
        }]
        $::_client conn feed [j message -type chat -id r2 -from alice@example.com/phone {
            j reactions -ns urn:xmpp:reactions:0 -id m2 { j reaction -body 👍 }
        }]
        dict keys [dict get [lindex [rx_latest alice@example.com] 0] reactions]
    } -result {👍}
