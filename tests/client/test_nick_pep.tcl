# Tests for tacky_nick (XEP-0172): fetching a contact's nick, nick
# notifications, and the pubsub dispatcher letting go of a node.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set nick_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -extra-setup {
    c configure -jid user@test.example.com/res
    # PEP nicks and avatars are taken from contacts only (pubsub.tcl -contacts).
    foreach who {alice bob carol mallory} {
        c roster StoreItem [j item -jid $who@example.com -subscription both]
    }
    set ::nick_changed {}
    tacky listen nick <Changed> {apply {{ev} { lappend ::nick_changed [dict get $ev -jid] }}}
}]

proc nickp_answer {type script} {
    set req [lindex [c.conn get_written] end]
    c.conn feed [uplevel 1 [list j iq -type $type -from [xsearch $req -get @to] \
        -id [xsearch $req -get @id] $script]]
}

proc nickp_push {from nick} {
    j message -from $from {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node http://jabber.org/protocol/nick {
                j item -id current {
                    j nick -ns http://jabber.org/protocol/nick -body $nick
                }
            }
        }
    }
}

test nick-fetch-caches-and-announces {fetch asks the contact's nick node and caches what it holds} \
    {*}$nick_common \
    -body {
        c nick fetch -jid Alice@Example.com
        set req [lindex [c.conn get_written] end]
        nickp_answer result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node http://jabber.org/protocol/nick {
                    j item -id current {
                        j nick -ns http://jabber.org/protocol/nick -body Alice
                    }
                }
            }
        }
        list [xsearch $req -get @to] [xsearch $req pubsub items -get @node] \
             [c nick get -jid alice@example.com] $::nick_changed
    } -result {alice@example.com http://jabber.org/protocol/nick Alice alice@example.com}

test nick-event-from-a-full-jid-is-dropped {a nick event from a room occupant is not filed under the room, nor one from a contact's resource under the contact} \
    {*}$nick_common \
    -body {
        c.conn feed [nickp_push room@muc.example.com/mallory Mallory]
        c.conn feed [nickp_push alice@example.com/phone Phone]
        list [c nick get -jid room@muc.example.com] [c nick get -jid alice@example.com] \
             $::nick_changed
    } -result {{} {} {}}

test nick-event-from-a-stranger-is-ignored {a nick event from a bare JID not in the roster files nothing; one from our own account and one from a contact do} \
    {*}$nick_common \
    -body {
        c.conn feed [nickp_push stranger@example.com "Your Bank"]
        c.conn feed [nickp_push user@test.example.com Me]
        c.conn feed [nickp_push alice@example.com Alice]
        list [c nick get -jid stranger@example.com] [c nick get -jid user@test.example.com] \
             [c nick get -jid alice@example.com] $::nick_changed
    } -result {{} Me Alice {user@test.example.com alice@example.com}}

test nick-fetch-empty-keeps-cached {an empty fetch means nothing published, not a cleared nick} \
    {*}$nick_common \
    -body {
        c.conn feed [nickp_push alice@example.com Old]
        set ::nick_changed {}
        c nick fetch -jid alice@example.com
        nickp_answer result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node http://jabber.org/protocol/nick
            }
        }
        list [c nick get -jid alice@example.com] $::nick_changed
    } -result {Old {}}

test nick-fetch-error-ignored {a refused fetch caches and announces nothing} \
    {*}$nick_common \
    -body {
        c nick fetch -jid alice@example.com
        nickp_answer error {
            j error -type cancel {
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }
        list [c nick get -jid alice@example.com] $::nick_changed
    } -result {{} {}}

test nick-notification-caches-for-bare-sender {a nick notification is cached under the sender's JID in lower case} \
    {*}$nick_common \
    -body {
        c.conn feed [nickp_push Bob@Example.com Bobby]
        list [c nick get -jid bob@example.com] $::nick_changed
    } -result {Bobby bob@example.com}

test nick-published-is-cleaned-and-cut-as-a-carried-one {a contact's published nick, pushed or fetched, is kept with controls made spaces, the bidi and invisible characters out and 256 characters at most; one of nothing else is no nick} \
    {*}$nick_common \
    -body {
        c.conn feed [nickp_push alice@example.com "\u202eecilA\u2066 of\nVerona\u200b"]
        set out [list [c nick get -jid alice@example.com]]
        c.conn feed [nickp_push bob@example.com [string repeat b 5000]]
        lappend out [string length [c nick get -jid bob@example.com]]
        c.conn feed [nickp_push bob@example.com "\u202e\u200b"]
        lappend out [c nick get -jid bob@example.com]
        c nick fetch -jid carol@example.com -command {apply {{n} { set ::got $n }}}
        nickp_answer result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node http://jabber.org/protocol/nick {
                    j item -id current { j nick -ns http://jabber.org/protocol/nick -body "Ca\u202erol" }
                }
            }
        }
        lappend out $::got [c nick get -jid carol@example.com]
    } -result {{ecilA of Verona} 256 {} Carol Carol}

test nick-notification-replaces {a later notification replaces the cached nick} \
    {*}$nick_common \
    -body {
        c.conn feed [nickp_push bob@example.com One]
        c.conn feed [nickp_push bob@example.com Two]
        list [c nick get -jid bob@example.com] [llength $::nick_changed]
    } -result {Two 2}

# -- pubsub unhandler -----------------------------------------------------------

test pubsub-unhandler-releases-node {after unhandler a node's events are no longer claimed or dispatched} \
    {*}$nick_common \
    -body {
        set ::seen 0
        c pubsub handler urn:example:node {apply {{st} { incr ::seen }}}
        set ev [j message -from carol@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:example:node
            }
        }]
        set first [c pubsub OnMessage $ev]
        c pubsub unhandler urn:example:node
        set second [c pubsub OnMessage $ev]
        list $first $second $::seen
    } -result {1 0 1}

test pubsub-unhandler-own-only-node {unhandler also forgets the own-only mark of a node} \
    {*}$nick_common \
    -body {
        set ::seen {}
        c pubsub handler urn:example:own -own-only {apply {{st} { lappend ::seen own }}}
        c pubsub unhandler urn:example:own
        c pubsub handler urn:example:own {apply {{st} { lappend ::seen open }}}
        set ev [j message -from stranger@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:example:own
            }
        }]
        list [c pubsub OnMessage $ev] $::seen
    } -result {1 open}

test pubsub-unhandler-unknown-node {unhandler of a node never registered is harmless} \
    {*}$nick_common \
    -body {
        c pubsub unhandler urn:example:never
    } -result {}

# -- our own nick on the wire -----------------------------------------------------

test nick-publish-wire-shape {publish writes one item holding <nick xmlns='http://jabber.org/protocol/nick'> to our own nick node} \
    {*}$nick_common \
    -body {
        c.conn clear
        c nick publish -nick "Ishmael"
        set iq [lindex [c.conn get_written] end]
        set nick [lindex [xsearch $iq pubsub publish item nick] 0]
        list [xsearch $iq -get @type] [xsearch $iq -get @to] \
            [xsearch $iq pubsub -get ns] [xsearch $iq pubsub publish -get @node] \
            [dict get $nick ns] [dict get $nick body] \
            [llength [xsearch $iq pubsub publish-options]]
    } -result {set {} http://jabber.org/protocol/pubsub http://jabber.org/protocol/nick http://jabber.org/protocol/nick Ishmael 0}

test nick-publish-result-caches-and-announces-our-own {the server's result caches our nick under our bare JID and answers -command with "", not the server's stanza} \
    {*}$nick_common \
    -body {
        set ::done NEVER
        c nick publish -nick Ishmael -command {apply {{st} { set ::done [list answered $st] }}}
        nickp_answer result {}
        list [c nick get -jid user@test.example.com] $::nick_changed $::done
    } -result {Ishmael user@test.example.com {answered {}}}

test nick-publish-error-answers-onerror-and-caches-nothing {a refused publish answers -onerror with the server's text and leaves the cache alone} \
    {*}$nick_common \
    -body {
        set ::err ""
        c nick publish -nick Ishmael -command {apply {{st} { set ::err ok }}} \
            -onerror {apply {{m} { set ::err $m }}}
        nickp_answer error {
            j error -type auth {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "No PEP for you"
            }
        }
        list $::err [c nick get -jid user@test.example.com] $::nick_changed
    } -result {{No PEP for you} {} {}}

test nick-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused publish is an error <MethodError> naming the method and the account, never silence} \
    {*}$nick_common \
    -body {
        set ::got NONE
        set me [method_errors {
            c nick publish -nick Ishmael -command {apply {{st} { set ::got ok }}}
            nickp_answer error {
                j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }
        }]
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc]
    } -result {NONE 1 nick publish user@test.example.com}

test nick-set-publishes-pep-vcard-and-bookmarks {set publishes the PEP nick and asks for the vCard to change NICKNAME, and makes it the bookmarks' default} \
    {*}$nick_common \
    -body {
        c.conn clear
        c nick set -nick Ishmael -bookmarks skip
        set iqs [c.conn get_written]
        set pub [lsearch -inline -glob $iqs *pubsub*]
        list [xsearch $pub pubsub publish -get @node] \
            [xsearch $pub pubsub publish item nick -get body] \
            [llength [lmap iq $iqs { if {[xsearch $iq vCard -get ns] ne "vcard-temp"} continue; set iq }]] \
            [c bookmarks default_nick]
    } -result {http://jabber.org/protocol/nick Ishmael 1 Ishmael}

test nick-set-that-fails-early-answers-once {a set whose bookmarks step throws answers its caller once, with the error, and publishes nothing} \
    {*}$nick_common \
    -body {
        rename ::c.bookmarks ::c.bookmarks.real
        proc ::c.bookmarks {args} {
            if {[lindex $args 0] eq "set_nick_all"} { error "bookmarks broke" }
            ::c.bookmarks.real {*}$args
        }
        c.conn clear
        set ::replies {}
        try {
            tacky_call c nick set -nick Ishmael \
                -command {apply {{r} { lappend ::replies result }}} \
                -onerror {apply {{m} { lappend ::replies [list error $m] }}}
        } finally {
            rename ::c.bookmarks {}
            rename ::c.bookmarks.real ::c.bookmarks
        }
        set pub [lsearch -inline -glob [c.conn get_written] *pubsub*]
        if {$pub ne ""} {
            c.conn feed [j iq -type result -from [xsearch $pub -get @to] \
                -id [xsearch $pub -get @id]]
        }
        list $::replies [expr {$pub eq ""}]
    } -result {{{error {bookmarks broke}}} 1}

test nick-publish-refused-without-pep {once the account says it has no PEP, publish writes nothing and answers -onerror} \
    {*}$nick_common \
    -body {
        c pubsub OnOwnInfo [j iq -type result {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category account -type registered
            }
        }]
        c.conn clear
        set ::err ""
        c nick publish -nick Ishmael -onerror {apply {{m} { set ::err $m }}}
        update
        list [llength [c.conn get_written]] $::err
    } -result {0 {The server offers no PEP service}}

# -- what a notification says -------------------------------------------------------

test nick-notification-in-another-namespace-is-no-nick {a <nick/> not in http://jabber.org/protocol/nick is ignored} \
    {*}$nick_common \
    -body {
        c.conn feed [nickp_push bob@example.com Bobby]
        set ::nick_changed {}
        c.conn feed [j message -from bob@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node http://jabber.org/protocol/nick {
                    j item { j nick -ns urn:example:other -body Mallory }
                }
            }
        }]
        list [c nick get -jid bob@example.com] $::nick_changed
    } -result {Bobby {}}

test nick-notification-retract-clears {a retraction of the nick item drops the cached nick and announces it} \
    {*}$nick_common \
    -body {
        c.conn feed [nickp_push bob@example.com Bobby]
        set ::nick_changed {}
        c.conn feed [j message -from bob@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node http://jabber.org/protocol/nick { j retract -id current }
            }
        }]
        list [c nick get -jid bob@example.com] $::nick_changed
    } -result {{} bob@example.com}

test nick-notification-empty-nick-clears {an item with an empty <nick/> clears the nick; one for a JID with none announces nothing} \
    {*}$nick_common \
    -body {
        c.conn feed [nickp_push bob@example.com Bobby]
        set ::nick_changed {}
        c.conn feed [nickp_push bob@example.com ""]
        c.conn feed [nickp_push carol@example.com ""]
        list [c nick get -jid bob@example.com] $::nick_changed
    } -result {{} bob@example.com}

test nick-notification-without-from-is-our-own {an event with no from is filed under our own bare JID, not an empty one} \
    {*}$nick_common \
    -body {
        c.conn feed [j message {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node http://jabber.org/protocol/nick {
                    j item { j nick -ns http://jabber.org/protocol/nick -body Me }
                }
            }
        }]
        list [c nick get -jid user@test.example.com] $::nick_changed
    } -result {Me user@test.example.com}

test nick-notification-newest-item-wins {of several items in one event the last, newest, is the nick} \
    {*}$nick_common \
    -body {
        c.conn feed [j message -from bob@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node http://jabber.org/protocol/nick {
                    j item -id a { j nick -ns http://jabber.org/protocol/nick -body Old }
                    j item -id b { j nick -ns http://jabber.org/protocol/nick -body New }
                }
            }
        }]
        c nick get -jid bob@example.com
    } -result New
