# Tests for tacky_avatar: the answers to the data fetch and to a forced
# refresh of the metadata, and a tagged request cancelled before its answer.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require sha1

set avatar_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -extra-setup {
    # PEP nicks and avatars are taken from contacts only (pubsub.tcl -contacts).
    foreach who {alice bob carol mallory} {
        c roster StoreItem [j item -jid $who@example.com -subscription both]
    }
}]

proc avf_watch {} {
    set ::avf_updates {}
    tacky listen avatar <Update> {apply {{ev} {
        lappend ::avf_updates [list [dict get $ev -jid] [dict get $ev -hash]]
    }}}
}

# XEP-0084 names an image by its SHA-1, and the client holds it to that.
set avf_png "raw\x00png\xffbytes"
set avf_h1 [::sha1::sha1 -hex $avf_png]
set avf_h2 [::sha1::sha1 -hex "a jpeg"]

proc avf_metadata_push {from hash} {
    j message -from $from {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:avatar:metadata {
                j item -id $hash {
                    j metadata -ns urn:xmpp:avatar:metadata {
                        j info -id $hash -type image/png -bytes 10 \
                            -width 64 -height 64
                    }
                }
            }
        }
    }
}

# The last iq written for PEP node $node.
proc avf_request {node} {
    set found ""
    foreach s [c.conn get_written] {
        if {[xsearch $s pubsub items -get @node] eq $node} { set found $s }
    }
    return $found
}

# A visible contact announces $hash, which asks for the data node.
proc avf_announce {jid hash} {
    c avatar visible -jid $jid
    c.conn clear
    c.conn feed [avf_metadata_push $jid $hash]
    avf_request urn:xmpp:avatar:data
}

# -- the data fetch -----------------------------------------------------------

test avatar-data-result-stores-bytes {the data answer is decoded, stored under the announced hash and announced} \
    {*}$avatar_common \
    -body {
        set req [avf_announce alice@example.com $::avf_h1]
        avf_watch
        set b64 [binary encode base64 -maxlen 20 $::avf_png]
        c.conn feed [j iq -type result -from alice@example.com -id [xsearch $req -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:data {
                    j item -id other-id {
                        j data -ns urn:xmpp:avatar:data -body "$b64 \t"
                    }
                }
            }
        }]
        list [xsearch $req -get @to] [xsearch $req pubsub items -get @max_items] \
             [expr {[c avatar data -hash $::avf_h1] eq $::avf_png}] $::avf_updates
    } -result [list alice@example.com 1 1 [list [list alice@example.com $avf_h1]]]

test avatar-data-under-a-foreign-hash-stores-nothing {bytes whose SHA-1 is not the announced id are dropped, so no contact can publish an image under another's hash} \
    {*}$avatar_common \
    -body {
        # Mallory announces the hash of Alice's image and serves her own.
        set req [avf_announce mallory@example.com $::avf_h1]
        avf_watch
        set b64 [binary encode base64 -maxlen 0 "mallory's image"]
        c.conn feed [j iq -type result -from mallory@example.com -id [xsearch $req -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:data {
                    j item -id $::avf_h1 {
                        j data -ns urn:xmpp:avatar:data -body $b64
                    }
                }
            }
        }]
        list [c avatar data -hash $::avf_h1] $::avf_updates
    } -result {{} {}}

test avatar-metadata-with-a-non-sha1-id-is-ignored {an info id that is not forty hex digits records nothing and fetches nothing} \
    {*}$avatar_common \
    -body {
        set req [avf_announce alice@example.com ../../etc/passwd]
        list $req [c avatar metadata -jid alice@example.com]
    } -result {{} {}}

test avatar-metadata-id-is-matched-without-case {an upper-case hex id names the same image as its lower-case form} \
    {*}$avatar_common \
    -body {
        set req [avf_announce alice@example.com [string toupper $::avf_h1]]
        c.conn feed [j iq -type result -from alice@example.com -id [xsearch $req -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:data {
                    j item {
                        j data -ns urn:xmpp:avatar:data -body [binary encode base64 $::avf_png]
                    }
                }
            }
        }]
        list [dict get [c avatar metadata -jid alice@example.com] hash] \
             [expr {[c avatar data -hash $::avf_h1] eq $::avf_png}]
    } -result [list $avf_h1 1]

test avatar-metadata-from-a-full-jid-is-ignored {avatar metadata sent by a room occupant is not recorded for the room} \
    {*}$avatar_common \
    -body {
        c avatar visible -jid room@muc.example.com
        c.conn clear
        c.conn feed [avf_metadata_push room@muc.example.com/mallory $::avf_h1]
        list [c avatar metadata -jid room@muc.example.com] [c.conn get_written]
    } -result {{} {}}

test avatar-metadata-from-a-stranger-is-ignored {avatar metadata from a bare JID not in the roster is not recorded and fetches nothing, even for a JID on screen} \
    {*}$avatar_common \
    -body {
        c avatar visible -jid stranger@example.com
        c.conn clear
        c.conn feed [avf_metadata_push stranger@example.com $::avf_h1]
        list [c avatar metadata -jid stranger@example.com] [c.conn get_written]
    } -result {{} {}}

# The server pushes a contact's last metadata the moment our initial
# presence carries the +notify, ahead of the session's roster fetch; on a
# store with no roster yet (a first sign-in) the contact is no contact until
# the fetch lands, and the push is judged then (pubsub.tcl Held).
proc avf_roster_lands {args} {
    c roster StoreResult [j iq -type result {
        j query -ns jabber:iq:roster -ver 1 {
            foreach who $args { j item -jid $who -subscription both }
        }
    }]
}

test avatar-metadata-before-the-roster-waits-for-it {a contact's metadata pushed before the session's roster has landed is taken once it lands, not dropped as a stranger's} \
    {*}$avatar_common \
    -body {
        c avatar visible -jid dave@example.com
        c.conn clear
        c.conn feed [avf_metadata_push dave@example.com $::avf_h1]
        set before [list [c avatar metadata -jid dave@example.com] [avf_request urn:xmpp:avatar:data]]
        avf_roster_lands dave@example.com
        set req [avf_request urn:xmpp:avatar:data]
        list $before [dict get [c avatar metadata -jid dave@example.com] hash] [xsearch $req -get @to]
    } -result [list {{} {}} $avf_h1 dave@example.com]

test avatar-metadata-held-for-the-roster-from-a-stranger-is-dropped {a push held for the roster from a JID the roster does not name is dropped when it lands, and once it has landed a stranger's is dropped at once} \
    {*}$avatar_common \
    -body {
        c avatar visible -jid stranger@example.com
        c.conn clear
        c.conn feed [avf_metadata_push stranger@example.com $::avf_h1]
        avf_roster_lands dave@example.com
        c.conn feed [avf_metadata_push stranger@example.com $::avf_h2]
        list [c avatar metadata -jid stranger@example.com] [c.conn get_written]
    } -result {{} {}}

# S11 (the audit of 2026-10-08): a session whose roster fetch fails gets no
# <Changed> -action clear; the fetch's failure ends the wait instead, and what
# was held is judged by the stored roster (here a contact a push stored
# meanwhile), not kept until the disconnect.
test avatar-metadata-held-for-a-roster-that-fails-is-judged-by-the-store \
    {when the session's roster fetch fails, a held contact's metadata is judged against the stored roster and taken} \
    {*}$avatar_common \
    -body {
        c avatar visible -jid dave@example.com
        c.conn clear
        c.conn feed [avf_metadata_push dave@example.com $::avf_h1]
        c roster StoreItem [j item -jid dave@example.com -subscription both]
        set before [c avatar metadata -jid dave@example.com]
        c roster OnResult 0 "" "" [j iq -type error {
            j error -type wait { j internal-server-error -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set req [avf_request urn:xmpp:avatar:data]
        list $before [dict get [c avatar metadata -jid dave@example.com] hash] [xsearch $req -get @to]
    } -result [list {} $avf_h1 dave@example.com]

test avatar-data-error-stores-nothing {a refused data fetch stores no bytes and announces nothing} \
    {*}$avatar_common \
    -body {
        set req [avf_announce alice@example.com $::avf_h1]
        avf_watch
        c.conn feed [j iq -type error -from alice@example.com -id [xsearch $req -get @id] {
            j error -type cancel {
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        list [c avatar data -hash $::avf_h1] $::avf_updates [dict get [c avatar metadata -jid alice@example.com] hash]
    } -result [list {} {} $avf_h1]

test avatar-data-empty-stores-nothing {a data answer with no payload stores nothing} \
    {*}$avatar_common \
    -body {
        set req [avf_announce alice@example.com $::avf_h1]
        avf_watch
        c.conn feed [j iq -type result -from alice@example.com -id [xsearch $req -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:data
            }
        }]
        list [c avatar data -hash $::avf_h1] $::avf_updates
    } -result {{} {}}

# -- refresh ------------------------------------------------------------------

test avatar-refresh-result-updates-metadata {a refresh answer records the metadata it carries, for the JID asked} \
    {*}$avatar_common \
    -body {
        c.conn clear
        c avatar refresh -jid bob@example.com
        set req [avf_request urn:xmpp:avatar:metadata]
        # The answer names no sender beyond the service; the JID asked is the owner.
        c.conn feed [j iq -type result -from bob@example.com -id [xsearch $req -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:metadata {
                    j item -id $::avf_h2 {
                        j metadata -ns urn:xmpp:avatar:metadata {
                            j info -id $::avf_h2 -type image/jpeg -bytes 99 -width 32 -height 16
                        }
                    }
                }
            }
        }]
        list [xsearch $req -get @to] [c avatar metadata -jid bob@example.com]
    } -result [list bob@example.com [list hash $avf_h2 type image/jpeg bytes 99 width 32 height 16]]

test avatar-refresh-error-keeps-cache {a refused refresh leaves the cached avatar as it was} \
    {*}$avatar_common \
    -body {
        c avatar inject -jid bob@example.com -data old -width 8 -height 8
        set before [c avatar metadata -jid bob@example.com]
        avf_watch
        c.conn clear
        c avatar refresh -jid bob@example.com
        set req [avf_request urn:xmpp:avatar:metadata]
        c.conn feed [j iq -type error -from bob@example.com -id [xsearch $req -get @id] {
            j error -type cancel {
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        list [expr {[c avatar metadata -jid bob@example.com] eq $before}] $::avf_updates
    } -result {1 {}}

# -- cancel -------------------------------------------------------------------

test avatar-cancel-silences-tagged-publish {a publish cancelled by its tag answers neither -command nor -onerror} \
    {*}$avatar_common \
    -body {
        set ::avf_reply none
        c.conn clear
        c avatar publish -acc user@test.example.com -data png -tag t1 \
            -command {apply {{m} { set ::avf_reply ok }}} \
            -onerror {apply {{m} { set ::avf_reply [list err $m] }}}
        c avatar cancel -tag t1
        c.conn feed [j iq -type error -id [xsearch [lindex [c.conn get_written] end] -get @id] {
            j error -type cancel {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set ::avf_reply
    } -result {none}

test avatar-uncancelled-tag-still-answers {a tagged publish not cancelled answers -onerror as usual} \
    {*}$avatar_common \
    -body {
        set ::avf_reply none
        c.conn clear
        c avatar publish -acc user@test.example.com -data png -tag t2 \
            -onerror {apply {{m} { set ::avf_reply [list err $m] }}}
        c avatar cancel -tag some-other-tag
        c.conn feed [j iq -type error -id [xsearch [lindex [c.conn get_written] end] -get @id] {
            j error -type cancel {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set ::avf_reply
    } -result {err {Avatar data publish failed}}
