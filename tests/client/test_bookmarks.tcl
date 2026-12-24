# Tests for tacky_bookmarks room join-state tracking
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set bookmarks_common [tacky_env -mock conn -own-pep 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

# Helper: insert a bookmark row directly
proc bm_insert {jid args} {
    array set opts {name "" autojoin 0 nick "" password ""}
    array set opts $args
    c bookmarks Put [dict create jid $jid name $opts(name) autojoin $opts(autojoin) \
        nick $opts(nick) password $opts(password) extensions_xml ""]
}

# Helper: {jid name autojoin} of every stored bookmark, flattened, in JID order
proc bm_rows {} {
    set out {}
    foreach r [c bookmarks Rows] {
        lappend out [dict get $r jid] [dict get $r name] [dict get $r autojoin]
    }
    return $out
}

# Helper: {room_state room_reason} for $jid as reported by bookmarks get
proc bm_state {jid} {
    foreach item [c bookmarks get] {
        if {[dict get $item jid] eq $jid} {
            return [list [dict get $item room_state] \
                [dict get $item room_reason]]
        }
    }
    return missing
}

test bookmarks-get-item-shape {get returns the full item dict incl. derived room state} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room" autojoin 1 nick me password pw
        c bookmarks get
    } -result {{jid room@muc.example.com name Room autojoin 1 nick me password pw pinned 0 listed {} groups {} notification unspecified room_state idle room_reason {} room_error {}}}

test bookmarks-jid-input-canonicalized {-jid accepts a chat JID with ?join suffix} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com autojoin 1
        c bookmarks autojoin -jid room@muc.example.com?join
    } -result {1}

test bookmarks-item-join-suffix-one-row \
    {item -jid with a ?join suffix updates the bare-keyed row, not a second one} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room" nick me
        c bookmarks item -jid room@muc.example.com?join -autojoin 1
        bm_rows
    } -result {room@muc.example.com Room 1}

test bookmarks-item-join-suffix-publishes-bare-jid \
    {the published item id is the bare room JID, not the ?join chat JID} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room" nick me
        c.conn clear
        c bookmarks item -jid room@muc.example.com?join -autojoin 1
        set iq [lindex [c.conn get_written] end]
        xsearch $iq pubsub publish item -get @id
    } -result {room@muc.example.com}

test bookmarks-room-state-lifecycle {room state follows the muc join lifecycle, last event wins} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room"
        set states [list [bm_state room@muc.example.com]]
        c bus publish muc:<Joining> -jid room@muc.example.com
        lappend states [bm_state room@muc.example.com]
        c bus publish muc:<Joined> -jid room@muc.example.com -nick me
        lappend states [bm_state room@muc.example.com]
        c bus publish muc:<Error> -jid room@muc.example.com -error not-authorized -stanza {}
        lappend states [bm_state room@muc.example.com]
        c bus publish muc:<Joined> -jid room@muc.example.com -nick me
        lappend states [bm_state room@muc.example.com]
        set states
    } -result {{idle {}} {joining {}} {joined {}} {error {Password required or incorrect}} {joined {}}}

test bookmarks-room-state-left {a dropped room reads disconnected for members, idle otherwise} \
    {*}$bookmarks_common \
    -body {
        bm_insert member@muc.example.com name "Member" autojoin 1
        bm_insert guest@muc.example.com name "Guest" autojoin 0
        foreach jid {member@muc.example.com guest@muc.example.com} {
            c bus publish muc:<Joined> -jid $jid -nick me
            c bus publish muc:<Left> -jid $jid -nick me
        }
        list [bm_state member@muc.example.com] [bm_state guest@muc.example.com]
    } -result {{disconnected {}} {idle {}}}

test bookmarks-room-state-event {<RoomState> carries jid, state and reason} \
    {*}$bookmarks_common \
    -body {
        set ev {}
        tacky listen bookmarks <RoomState> \
            {apply {{ev} { set ::ev $ev }}}
        c bus publish muc:<Error> -jid room@muc.example.com -error forbidden -stanza {}
        set err [list [dict get $ev -jid] [dict get $ev -state] [dict get $ev -reason]]
        c bus publish muc:<Joined> -jid room@muc.example.com -nick me
        set ok [list [dict get $ev -state] [dict get $ev -reason]]
        list $err $ok
    } -result {{room@muc.example.com error {You are banned from this room}} {joined {}}}

test bookmarks-room-state-disconnect-resets {disconnect clears tracked room state back to idle} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room" autojoin 1
        c bus publish muc:<Error> -jid room@muc.example.com -error forbidden -stanza {}
        c bus publish <Disconnect>
        bm_state room@muc.example.com
    } -result {idle {}}

test bookmarks-republishing-a-nickless-bookmark-adds-no-nick {M16: a bookmark stored without a nick (another device's) republished by item keeps none; a new one takes the default nick} \
    {*}$bookmarks_common \
    -body {
        bm_insert theirs@muc.example.com name Theirs autojoin 1
        c.conn clear
        c bookmarks item -jid theirs@muc.example.com -autojoin 0
        set conf1 [lindex [xsearch [lindex [c.conn get_written] end] pubsub publish item conference -ns urn:xmpp:bookmarks:1] 0]
        c bookmarks item -jid new@muc.example.com -autojoin 0
        set conf2 [lindex [xsearch [lindex [c.conn get_written] end] pubsub publish item conference -ns urn:xmpp:bookmarks:1] 0]
        list [llength [xsearch $conf1 nick]] [xsearch $conf1 -get @autojoin] \
            [expr {[xsearch $conf2 nick -get body] eq [c bookmarks default_nick]}]
    } -result {0 false 1}

test bookmarks-wire-publish {item publishes a XEP-0402 item with whitelist publish-options} \
    {*}$bookmarks_common \
    -body {
        c bookmarks item -jid room@muc.example.com -name "Room" -autojoin 1 -nick me
        set iq [lindex [c.conn get_written] end]
        set item [lindex [xsearch $iq pubsub publish item] 0]
        set conf [lindex [xsearch $item conference -ns urn:xmpp:bookmarks:1] 0]
        set access ""
        foreach f [xsearch $iq pubsub publish-options x field] {
            if {[xsearch $f -get @var] eq "pubsub#access_model"} {
                set access [xsearch $f value -get body]
            }
        }
        list [xsearch $iq -get @type] \
            [xsearch $iq pubsub publish -get @node] \
            [xsearch $item -get @id] \
            [xsearch $conf -get @autojoin] \
            [xsearch $conf -get @name] \
            [xsearch $conf nick -get body] \
            $access
    } -result {set urn:xmpp:bookmarks:1 room@muc.example.com true Room me whitelist}

test bookmarks-wire-retract {remove sends a notifying retract for the item} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room"
        c.conn clear
        c bookmarks remove -jid room@muc.example.com
        set iq [lindex [c.conn get_written] end]
        list [xsearch $iq pubsub retract -get @node] \
            [xsearch $iq pubsub retract -get @notify] \
            [xsearch $iq pubsub retract item -get @id]
    } -result {urn:xmpp:bookmarks:1 true room@muc.example.com}

# The <items/> result carrying one bookmark for $room, with an optional
# extensions script.
proc bm_items_result {room {extScript ""}} {
    c bookmarks request
    set req [lindex [c.conn get_written] end]
    c.conn clear
    c.conn feed [j iq -type result -id [xsearch $req -get @id] {
        j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:bookmarks:1 {
                j item -id $room {
                    j conference -ns urn:xmpp:bookmarks:1 \
                        -autojoin true -name "Room" {
                        j nick -body me
                        if {$extScript ne ""} { j extensions $extScript }
                    }
                }
            }
        }
    }]
}

test bookmarks-wire-result {items result populates the store and triggers autojoin} \
    {*}$bookmarks_common \
    -body {
        bm_items_result room@muc.example.com
        muc_room_there room@muc.example.com
        set p [lindex [lmap st [c.conn get_written] {
            if {[dict get $st tag] ne "presence"} continue
            set st
        }] end]
        list [bm_state room@muc.example.com] \
            [xsearch $p -get @to] \
            [expr {[xsearch $p x -ns http://jabber.org/protocol/muc] ne ""}]
    } -result {{joining {}} room@muc.example.com/me 1}

test bookmarks-wire-notification {pubsub notifications add and retract bookmarks} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        set actions {}
        tacky listen bookmarks <Changed> \
            {apply {{ev} { lappend ::actions [dict get $ev -action] }}}
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id room@muc.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 \
                            -autojoin true -name "Room" {
                            j nick -body me
                        }
                    }
                }
            }
        }]
        set joined [expr {[llength [c.conn get_written]] > 0}]
        set stored [bm_state room@muc.example.com]
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:bookmarks:1 {
                    j retract -id room@muc.example.com
                }
            }
        }]
        set gone [expr {[bm_state room@muc.example.com] eq "missing"}]
        list $actions $joined $stored $gone
    } -result {{add remove} 1 {joining {}} 1}

test bookmarks-unparsable-item-ids-are-skipped {an item with no id, or one that is no JID, is skipped in a result and in a notification, and the rest still land} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        c bookmarks request
        set req [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $req -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:bookmarks:1 {
                    j item { j conference -ns urn:xmpp:bookmarks:1 }
                    j item -id a@b@c { j conference -ns urn:xmpp:bookmarks:1 }
                    j item -id one@muc.example.com { j conference -ns urn:xmpp:bookmarks:1 }
                }
            }
        }]
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id x@y@z { j conference -ns urn:xmpp:bookmarks:1 }
                    j item -id two@muc.example.com { j conference -ns urn:xmpp:bookmarks:1 }
                    j retract -id p@q@r
                }
            }
        }]
        lmap r [c bookmarks Rows] { dict get $r jid }
    } -result {one@muc.example.com two@muc.example.com}

test bookmarks-wire-extensions-preserved {republish keeps extensions from the server copy} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id room@muc.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 \
                            -autojoin false -name "Room" {
                            j nick -body me
                            j extensions {
                                j pinned -ns urn:example:pinning
                            }
                        }
                    }
                }
            }
        }]
        c.conn clear
        c bookmarks item -jid room@muc.example.com -name "Renamed"
        set iq [lindex [c.conn get_written] end]
        set conf [lindex [xsearch $iq pubsub publish item conference] 0]
        list [xsearch $conf -get @name] \
            [llength [xsearch $conf extensions pinned -ns urn:example:pinning]]
    } -result {Renamed 1}

test bookmarks-notification-default-unspecified {no extensions at all resolves to unspecified} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room"
        c bookmarks get_notification -jid room@muc.example.com
    } -result unspecified

test bookmarks-notification-set-then-get {set_notification is visible to get_notification} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room"
        c bookmarks set_notification -jid room@muc.example.com -value always
        c bookmarks get_notification -jid room@muc.example.com
    } -result always

test bookmarks-notification-specificity {a setting for this client's own identity (client/pc) wins over the account-wide one, and another client kind reads the account-wide one} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room"
        c bookmarks set_notification -jid room@muc.example.com -value never
        c bookmarks set_notification -jid room@muc.example.com \
            -category client -type pc -value always
        list [c bookmarks get_notification -jid room@muc.example.com] \
            [c bookmarks get_notification -jid room@muc.example.com \
                -category client -type phone]
    } -result {always never}

test bookmarks-notification-get-reads-the-reading-clients-identity \
    {XEP-0492's selectors are the reading client's disco identity: a client/pc setting another client wrote applies here, a room-identity one does not} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id room@muc.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 -autojoin false {
                            j extensions {
                                j notify -ns urn:xmpp:notification-settings:1 {
                                    j never -identity-category client -identity-type phone
                                    j on-mention -identity-category client -identity-type pc
                                    j always -identity-category conference -identity-type text
                                    j always
                                }
                            }
                        }
                    }
                }
            }
        }]
        list [c bookmarks get_notification -jid room@muc.example.com] \
            [c bookmarks get_notification -jid room@muc.example.com -category client -type phone] \
            [c bookmarks get_notification -jid room@muc.example.com -category gateway]
    } -result {on-mention never always}

proc bm_feed_notify {args} {
    c configure -jid user@test.example.com/res
    c.conn feed [j message -from user@test.example.com {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:bookmarks:1 {
                j item -id room@muc.example.com {
                    j conference -ns urn:xmpp:bookmarks:1 -autojoin false {
                        j extensions {
                            j notify -ns urn:xmpp:notification-settings:1 {
                                foreach {tag attrs} $args { j $tag {*}$attrs }
                            }
                        }
                    }
                }
            }
        }
    }]
}

test bookmarks-notification-alpha1-conference-text-reads-as-unscoped \
    {a conference/text setting, which 0.9.9-alpha1 wrote for an unscoped notificationSet, still mutes the room after the upgrade} \
    {*}$bookmarks_common \
    -body {
        bm_feed_notify never {-identity-category conference -identity-type text}
        list [c bookmarks get_notification -jid room@muc.example.com] \
            [c bookmarks get_notification -jid room@muc.example.com \
                -category client -type phone]
    } -result {never never}

test bookmarks-notification-alpha1-setting-yields-to-unscoped-and-is-replaced \
    {a real unscoped setting wins over the alpha1 conference/text one, and setting the unscoped value drops the alpha1 one} \
    {*}$bookmarks_common \
    -body {
        bm_feed_notify never {-identity-category conference -identity-type text} \
            always {}
        set before [c bookmarks get_notification -jid room@muc.example.com]
        c bookmarks set_notification -jid room@muc.example.com -value on-mention
        set iq [lindex [c.conn get_written] end]
        set notify [lindex [xsearch $iq pubsub publish item conference extensions notify \
            -ns urn:xmpp:notification-settings:1] 0]
        list $before [lmap ch [dict get $notify children] { dict get $ch tag }] \
            [c bookmarks get_notification -jid room@muc.example.com]
    } -result {always on-mention on-mention}

test bookmarks-notification-type-needs-category \
    {set_notification refuses -type without -category (XEP-0492)} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room"
        catch {c bookmarks set_notification -jid room@muc.example.com -type pc -value never} err
        set err
    } -match glob -result {*-type needs -category*}

test bookmarks-notification-set-keeps-advanced \
    {setting the account-wide value keeps <advanced/> and the other clients' settings inside <notify/>} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id room@muc.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 -autojoin false {
                            j extensions {
                                j notify -ns urn:xmpp:notification-settings:1 {
                                    j never -identity-category client -identity-type phone
                                    j always
                                    j advanced {
                                        j quiet-hours -ns urn:example:quiet -from 22:00
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }]
        c.conn clear
        c bookmarks set_notification -jid room@muc.example.com -value on-mention
        set iq [lindex [c.conn get_written] end]
        set notify [lindex [xsearch $iq pubsub publish item conference extensions notify \
            -ns urn:xmpp:notification-settings:1] 0]
        list [lmap ch [dict get $notify children] { dict get $ch tag }] \
            [xsearch $notify advanced quiet-hours -get @from]
    } -result {{never advanced on-mention} 22:00}

test bookmarks-notification-rewrite-keeps-the-settings-own-advanced \
    {rewriting the account-wide value carries the <advanced/> inside the setting it replaces over to the new one (XEP-0492 §3 MUST NOT delete or alter it); another client's setting keeps its own} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id room@muc.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 -autojoin false {
                            j extensions {
                                j notify -ns urn:xmpp:notification-settings:1 {
                                    j never -identity-category client -identity-type phone {
                                        j advanced { j night -ns urn:example:night }
                                    }
                                    j always {
                                        j advanced { j rule -ns urn:example:rules -day sunday }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }]
        c.conn clear
        c bookmarks set_notification -jid room@muc.example.com -value on-mention
        set iq [lindex [c.conn get_written] end]
        set notify [lindex [xsearch $iq pubsub publish item conference extensions notify \
            -ns urn:xmpp:notification-settings:1] 0]
        list [lmap ch [dict get $notify children] { dict get $ch tag }] \
            [xsearch $notify on-mention advanced rule -get @day] \
            [llength [xsearch $notify never advanced night]]
    } -result {{never on-mention} sunday 1}

# The notify settings of the last bookmark publish: each as tag plus its
# identity-category, and the tags inside its <advanced/>.
proc bm_published_settings {} {
    set iq [lindex [c.conn get_written] end]
    set notify [lindex [xsearch $iq pubsub publish item conference extensions notify \
        -ns urn:xmpp:notification-settings:1] 0]
    lmap ch [dict get $notify children] {
        list [dict get $ch tag] [dict getdef [dict get $ch attrs] identity-category ""] \
            [lmap adv [dict getdef $ch children {}] {
                if {[dict get $adv tag] ne "advanced"} continue
                lindex [lmap a [dict getdef $adv children {}] { dict get $a tag }] 0
            }]
    }
}

test bookmarks-notification-scoped-adds-the-fallback \
    {a scoped set_notification on a bookmark with no attribute-free setting writes one with the same value (XEP-0492 §3 SHOULD), and another client kind reads it} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room"
        c.conn clear
        c bookmarks set_notification -jid room@muc.example.com \
            -category client -type pc -value never
        list [bm_published_settings] \
            [c bookmarks get_notification -jid room@muc.example.com -category client -type phone]
    } -result {{{never client {}} {never {} {}}} never}

test bookmarks-notification-scoped-keeps-the-existing-fallback \
    {a scoped set_notification next to an attribute-free setting adds no second fallback} \
    {*}$bookmarks_common \
    -body {
        bm_feed_notify always {}
        c.conn clear
        c bookmarks set_notification -jid room@muc.example.com \
            -category client -type pc -value never
        bm_published_settings
    } -result {{always {} {}} {never client {}}}

test bookmarks-notification-scoped-alpha1-counts-as-the-fallback \
    {an alpha1 conference/text setting, read as the attribute-free one, is the fallback: no second is added} \
    {*}$bookmarks_common \
    -body {
        bm_feed_notify always {-identity-category conference -identity-type text}
        c.conn clear
        c bookmarks set_notification -jid room@muc.example.com \
            -category client -type pc -value never
        bm_published_settings
    } -result {{always conference {}} {never client {}}}

test bookmarks-notification-scoped-unspecified-adds-nothing \
    {clearing a scoped setting writes no fallback} \
    {*}$bookmarks_common \
    -body {
        bm_feed_notify never {-identity-category client -identity-type pc}
        c.conn clear
        c bookmarks set_notification -jid room@muc.example.com \
            -category client -type pc -value unspecified
        c.conn get_written
        set iq [lindex [c.conn get_written] end]
        llength [xsearch $iq pubsub publish item conference extensions notify \
            -ns urn:xmpp:notification-settings:1]
    } -result 0

test bookmarks-notification-unscoped-keeps-the-alpha1-advanced \
    {the unscoped write that replaces an alpha1 conference/text setting carries its <advanced/> over (XEP-0492 §3 MUST NOT delete it)} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id room@muc.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 -autojoin false {
                            j extensions {
                                j notify -ns urn:xmpp:notification-settings:1 {
                                    j never -identity-category conference -identity-type text {
                                        j advanced { j night -ns urn:example:night }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }]
        c.conn clear
        c bookmarks set_notification -jid room@muc.example.com -value on-mention
        bm_published_settings
    } -result {{on-mention {} night}}

test bookmarks-notification-unspecified-clears {setting back to unspecified removes the entry, not just its value} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room"
        c bookmarks set_notification -jid room@muc.example.com -value always
        c bookmarks set_notification -jid room@muc.example.com -value unspecified
        c bookmarks get_notification -jid room@muc.example.com
    } -result unspecified

test bookmarks-notification-wire-shape {set_notification republishes urn:xmpp:notification-settings:1 inside extensions} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room"
        c.conn clear
        c bookmarks set_notification -jid room@muc.example.com -value on-mention
        set iq [lindex [c.conn get_written] end]
        set conf [lindex [xsearch $iq pubsub publish item conference] 0]
        set setting [lindex [xsearch $conf extensions notify \
            -ns urn:xmpp:notification-settings:1 on-mention] 0]
        list [expr {$setting ne ""}] [dict get $setting attrs]
    } -result {1 {}}

test bookmarks-notification-scoped-wire-shape {a scoped set_notification writes the client identity it names} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room"
        c.conn clear
        c bookmarks set_notification -jid room@muc.example.com \
            -category client -type phone -value never
        set iq [lindex [c.conn get_written] end]
        set setting [lindex [xsearch $iq pubsub publish item conference extensions notify \
            -ns urn:xmpp:notification-settings:1 never] 0]
        list [xsearch $setting -get @identity-category] \
            [xsearch $setting -get @identity-type]
    } -result {client phone}

test bookmarks-notification-preserves-foreign-extensions \
    {set_notification keeps another client's unrelated extensions element} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id room@muc.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 \
                            -autojoin false -name "Room" {
                            j nick -body me
                            j extensions {
                                j pinned -ns urn:example:pinning
                            }
                        }
                    }
                }
            }
        }]
        c.conn clear
        c bookmarks set_notification -jid room@muc.example.com -value never
        set iq [lindex [c.conn get_written] end]
        set conf [lindex [xsearch $iq pubsub publish item conference] 0]
        list [llength [xsearch $conf extensions pinned -ns urn:example:pinning]] \
            [llength [xsearch $conf extensions notify \
                -ns urn:xmpp:notification-settings:1 never]]
    } -result {1 1}

test bookmarks-wire-foreign-notification-dropped {bookmark events from other senders are ignored} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j message -from attacker@evil.example {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id trap@muc.evil.example {
                        j conference -ns urn:xmpp:bookmarks:1 \
                            -autojoin true -name "Trap" {
                            j nick -body me
                        }
                    }
                }
            }
        }]
        list [bm_state trap@muc.evil.example] [llength [c.conn get_written]]
    } -result {missing 0}

# -- XEP-0469 Bookmark Pinning -------------------------------------------------

# Helper: {pinned notification} of $jid as `bookmarks get` answers it
proc bm_pin_row {jid} {
    foreach item [c bookmarks get] {
        if {[dict get $item jid] eq $jid} {
            return [list [dict get $item pinned] [dict get $item notification]]
        }
    }
    return missing
}

test bookmarks-pin-wire-shape \
    {pin republishes the bookmark with <pinned xmlns='urn:xmpp:bookmarks-pinning:0'/> in its extensions} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room" nick me
        c.conn clear
        c bookmarks pin -jid room@muc.example.com -pinned 1
        set iq [lindex [c.conn get_written] end]
        set conf [lindex [xsearch $iq pubsub publish item conference] 0]
        list [llength [xsearch $conf extensions pinned -ns urn:xmpp:bookmarks-pinning:0]] \
            [xsearch $conf -get @name] [bm_pin_row room@muc.example.com]
    } -result {1 Room {1 unspecified}}

# Helper: answer every iq written so far with a result, so the room's
# write on the wire is done and the next goes at once (one write of a room
# on the wire at a time, since 1.2.1).
proc bm_settle {} {
    foreach iq [c.conn get_written] {
        if {[dict get $iq tag] ne "iq"} continue
        c.conn feed [j iq -type result -id [xsearch $iq -get @id]]
    }
}

test bookmarks-unpin-removes-the-element \
    {unpinning republishes the bookmark without <pinned/> and get says pinned 0} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room"
        c bookmarks pin -jid room@muc.example.com -pinned 1
        bm_settle
        c.conn clear
        c bookmarks pin -jid room@muc.example.com -pinned 0
        set iq [lindex [c.conn get_written] end]
        set conf [lindex [xsearch $iq pubsub publish item conference] 0]
        list [llength [xsearch $conf extensions pinned -ns urn:xmpp:bookmarks-pinning:0]] \
            [bm_pin_row room@muc.example.com]
    } -result {0 {0 unspecified}}

test bookmarks-pin-without-bookmark-refused \
    {pin on a room with no bookmark fails and makes no bookmark} \
    {*}$bookmarks_common \
    -body {
        c.conn clear
        set rc [catch {c bookmarks pin -jid room@muc.example.com -pinned 1} err]
        list $rc $err [llength [c.conn get_written]] [llength [c bookmarks get]]
    } -result {1 {bookmarks pin: no bookmark for room@muc.example.com} 0 0}

test bookmarks-pin-repeated-sends-nothing \
    {pinning a pinned room, or by its chat JID, publishes nothing} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@muc.example.com name "Room"
        c bookmarks pin -jid room@muc.example.com -pinned 1
        c.conn clear
        c bookmarks pin -jid room@muc.example.com -pinned true
        c bookmarks pin -jid room@muc.example.com?join -pinned 1
        llength [c.conn get_written]
    } -result 0

test bookmarks-pin-keeps-notification-and-foreign-extensions \
    {pin keeps the XEP-0492 setting and another client's extension, and set_notification keeps the pin} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id room@muc.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 \
                            -autojoin false -name "Room" {
                            j nick -body me
                            j extensions {
                                j other -ns urn:example:other
                            }
                        }
                    }
                }
            }
        }]
        c bookmarks set_notification -jid room@muc.example.com -value never
        bm_settle
        c.conn clear
        c bookmarks pin -jid room@muc.example.com -pinned 1
        bm_settle
        c.conn clear
        c bookmarks set_notification -jid room@muc.example.com -value on-mention
        set iq [lindex [c.conn get_written] end]
        set conf [lindex [xsearch $iq pubsub publish item conference] 0]
        list [llength [xsearch $conf extensions other -ns urn:example:other]] \
            [llength [xsearch $conf extensions pinned -ns urn:xmpp:bookmarks-pinning:0]] \
            [llength [xsearch $conf extensions notify \
                -ns urn:xmpp:notification-settings:1 on-mention]] \
            [bm_pin_row room@muc.example.com]
    } -result {1 1 1 {1 on-mention}}

# Helper: feed our own bookmark node's event for room@muc.example.com, as
# another of our devices publishes it, with or without <pinned/> and with a
# <never/> XEP-0492 setting.
proc bm_feed_pinned {pinned} {
    c.conn feed [j message -from user@test.example.com {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:bookmarks:1 {
                j item -id room@muc.example.com {
                    j conference -ns urn:xmpp:bookmarks:1 \
                        -autojoin false -name "Room" {
                        j nick -body me
                        j extensions {
                            if {$pinned} { j pinned -ns urn:xmpp:bookmarks-pinning:0 }
                            j notify -ns urn:xmpp:notification-settings:1 {
                                j never
                            }
                        }
                    }
                }
            }
        }
    }]
}

test bookmarks-pin-from-another-device-is-read \
    {a bookmark event carrying <pinned/> from another of our devices reads as pinned, and its removal as unpinned} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        bm_feed_pinned 1
        set a [bm_pin_row room@muc.example.com]
        bm_feed_pinned 0
        list $a [bm_pin_row room@muc.example.com]
    } -result {{1 never} {0 never}}

# The id of the last publish of ours on the wire.
proc bm_last_publish_id {} {
    set id ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st pubsub publish] ne ""} {
            set id [xsearch $st -get @id]
        }
    }
    return $id
}

test bookmarks-echo-of-an-earlier-write-while-the-next-is-out-changes-nothing \
    {autojoin turned off while the server has not yet answered that publish: the echo of the earlier publish (autojoin on) is no other device turning it on, and joins nothing} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn configure -bound-jid user@test.example.com/res
        c bookmarks item -jid room@muc.example.com -autojoin 0 -nick me
        c.conn feed [j iq -type result -id [bm_last_publish_id]]
        c bookmarks item -jid room@muc.example.com -autojoin 1 -nick me
        c.conn feed [j iq -type result -id [bm_last_publish_id]]
        c muc leave -jid room@muc.example.com
        c bookmarks item -jid room@muc.example.com -autojoin 0
        c.conn clear
        # The server's notification of the autojoin-on publish, ahead of
        # its answer to the autojoin-off one.
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id room@muc.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 -autojoin true { j nick -body me }
                    }
                }
            }
        }]
        set joins 0
        foreach st [c.conn get_written] {
            if {[dict get $st tag] eq "presence" && [xsearch $st x -ns http://jabber.org/protocol/muc] ne ""} {
                incr joins
            }
        }
        list $joins [c bookmarks autojoin -jid room@muc.example.com]
    } -result {0 0}

test bookmarks-autojoin-on-while-a-leave-is-out-joins-again \
    {in the room, left (the room has not answered the leave), then autojoin turned on: the room is joined again, not left behind as one we are in} \
    {*}$bookmarks_common \
    -body {
        c.conn configure -bound-jid user@test.example.com/res
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [j presence -from room@muc.example.com/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                j status -code 110
            }
        }]
        c muc leave -jid room@muc.example.com
        c.conn clear
        c bookmarks item -jid room@muc.example.com -autojoin 1 -nick me
        set joins {}
        foreach st [c.conn get_written] {
            if {[dict get $st tag] eq "presence" && [xsearch $st -get @type] eq ""
                    && [xsearch $st x -ns http://jabber.org/protocol/muc] ne ""} {
                lappend joins [xsearch $st -get @to]
            }
        }
        set joins
    } -result {room@muc.example.com/me}

test bookmarks-purge-keeps-a-room-being-written \
    {another device purges the list while our publish of one room is out: that room's row stays (our write puts it back on the server), the others go} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        bm_insert a@muc.example.com nick me
        c bookmarks item -jid b@muc.example.com -autojoin 0 -nick me
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event { j purge -node urn:xmpp:bookmarks:1 }
        }]
        lmap r [c bookmarks Rows] { dict get $r jid }
    } -result {b@muc.example.com}

# r14 (the report of 2026-11-18): an autojoin room whose join failed for a
# reason that passes is joined again after a growing wait, a resumed stream
# keeping the timer; what the room decided is not asked again. Until 1.2.18
# the failed join stayed failed for the whole session. JoinRetryMs is
# shortened here.
proc bm_retry_knobs {ms script} {
    set old $::tacky_bookmarks::JoinRetryMs
    set ::tacky_bookmarks::JoinRetryMs $ms
    # No spread, and no sooner steps for a service that is away.
    set spread $::tacky_bookmarks::JoinSpread
    set soon $::tacky_bookmarks::JoinSoonMs
    set ::tacky_bookmarks::JoinSpread 0
    set ::tacky_bookmarks::JoinSoonMs {}
    try { uplevel 1 $script } finally {
        set ::tacky_bookmarks::JoinRetryMs $old
        set ::tacky_bookmarks::JoinSpread $spread
        set ::tacky_bookmarks::JoinSoonMs $soon
    }
}

proc bm_join_error {jid condition {type wait}} {
    c bus publish muc:<Error> -jid $jid -error $condition -stanza [j presence -type error -from $jid/me {
        j error -type $type { j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
}

proc bm_settle {ms} {
    set ::bm_tick 0
    after $ms {set ::bm_tick 1}
    vwait ::bm_tick
}

# Whether a join of $jid is in flight: the library's own join asks the
# room's disco#info first (JoinIfExists), its timer armed meanwhile.
proc bm_joining {jid} { c muc IsJoining $jid }

test bookmarks-join-retry-after-a-passing-failure \
    {an autojoin room's join refused with resource-constraint (ejabberd's CAPTCHA limiter) is joined again after JoinRetryMs, the next failure waiting the next step} \
    {*}$bookmarks_common \
    -body {
        bm_retry_knobs {40 400} {
            bm_insert room@muc.example.com autojoin 1 nick me
            bm_join_error room@muc.example.com resource-constraint
            set before [bm_joining room@muc.example.com]
            bm_settle 80
            set first [bm_joining room@muc.example.com]
            c muc leave -jid room@muc.example.com
            c muc CancelJoinTimer room@muc.example.com
            catch {c muc CleanupRoom room@muc.example.com}
            bm_join_error room@muc.example.com resource-constraint
            bm_settle 80
            set early [bm_joining room@muc.example.com]
            bm_settle 400
            list $before $first $early [bm_joining room@muc.example.com]
        }
    } -result {0 1 0 1}

test bookmarks-join-retry-not-for-decisions \
    {a ban, members only, a refused password, a room that is not autojoin: no join is asked again} \
    {*}$bookmarks_common \
    -body {
        bm_retry_knobs {20} {
            bm_insert ban@muc.example.com autojoin 1 nick me
            bm_insert members@muc.example.com autojoin 1 nick me
            bm_insert pw@muc.example.com autojoin 1 nick me password secret
            bm_insert manual@muc.example.com autojoin 0 nick me
            bm_join_error ban@muc.example.com forbidden auth
            bm_join_error members@muc.example.com registration-required auth
            bm_join_error pw@muc.example.com not-authorized auth
            bm_join_error manual@muc.example.com resource-constraint
            bm_settle 60
            lmap r {ban members pw manual} { bm_joining $r@muc.example.com }
        }
    } -result {0 0 0 0}

test bookmarks-join-retry-a-failed-captcha \
    {a join refused not-authorized by a room with no password (a CAPTCHA that failed or expired) is asked again} \
    {*}$bookmarks_common \
    -body {
        bm_retry_knobs {20} {
            bm_insert cap@muc.example.com autojoin 1 nick me
            bm_join_error cap@muc.example.com not-authorized auth
            bm_settle 60
            bm_joining cap@muc.example.com
        }
    } -result 1

# A room's image CAPTCHA, the user's to read, on our join to $room.
proc bm_image_captcha {room id} {
    set png [binary encode base64 "\x89PNG-not-really"]
    set cid [::tacky::bob::cid [binary decode base64 $png]]
    j message -from $room -to user@test.example.com/res -id $id {
        j body -body "Solve this to join"
        j captcha -ns urn:xmpp:captcha {
            j x -ns jabber:x:data -type form {
                j field -type hidden -var FORM_TYPE { j value -body urn:xmpp:captcha }
                j field -type hidden -var from { j value -body $room }
                j field -type hidden -var challenge { j value -body $id }
                j field -type hidden -var sid { j value -body s1 }
                j field -var ocr -label "Enter the text you see" {
                    j required
                    j media -ns urn:xmpp:media-element -width 290 -height 80 {
                        j uri -type image/png -body cid:$cid
                    }
                }
            }
        }
        j data -ns urn:xmpp:bob -cid $cid -type image/png -body $png
    }
}

# The join the CAPTCHA came on, given up as muc gives it up.
proc bm_drop_join {room} {
    catch {c muc CancelJoinTimer $room}
    catch {c muc CleanupRoom $room}
}

test bookmarks-join-retry-not-for-a-captcha-the-user-was-asked \
    {a join that failed on an image CAPTCHA the user was shown (unanswered: the room's timeout; answered wrong: not-authorized) is not asked again, which would show a fresh one at every step; once the room takes us, a later failure is retried again (r14 review L3)} \
    {*}$bookmarks_common \
    -body {
        bm_retry_knobs {20} {
            foreach r {img wrong} {
                bm_insert $r@muc.example.com autojoin 1 nick me
                c muc join -jid $r@muc.example.com -nick me
                c conn feed [bm_image_captcha $r@muc.example.com ch-$r]
                bm_drop_join $r@muc.example.com
            }
            set asked [lmap r {img wrong} { c captcha HostAsked $r@muc.example.com }]
            bm_join_error img@muc.example.com remote-server-timeout cancel
            bm_join_error wrong@muc.example.com not-authorized auth
            bm_settle 60
            set out [list $asked [lmap r {img wrong} { bm_joining $r@muc.example.com }]]
            c bus publish muc:<Joined> -jid img@muc.example.com -nick me
            bm_join_error img@muc.example.com remote-server-timeout cancel
            bm_settle 60
            lappend out [c captcha HostAsked img@muc.example.com] [bm_joining img@muc.example.com]
        }
    } -result {{1 1} {0 0} 0 1}

test bookmarks-autojoin-not-for-a-captcha-the-user-was-asked-across-streams \
    {an autojoin room whose image CAPTCHA the user was shown and did not answer is not joined by itself on the next stream (a reload or a restart: the mark is in the store), nor once dismissed (captcha cancel); the user's own join (force_join) still joins it, and once the room takes us the next stream joins it again (forge anotherim-js #300)} \
    {*}$bookmarks_common \
    -body {
        bm_insert img@muc.example.com autojoin 1 nick me
        bm_insert plain@muc.example.com autojoin 1 nick me
        c muc join -jid img@muc.example.com -nick me
        c conn feed [bm_image_captcha img@muc.example.com ch-x]
        bm_drop_join img@muc.example.com
        c bus publish <Disconnect>
        c bookmarks AutojoinAll
        set out [lmap r {img plain} { bm_joining $r@muc.example.com }]
        bm_drop_join plain@muc.example.com
        c captcha cancel -id ch-x
        c bus publish <Disconnect>
        c bookmarks AutojoinAll
        lappend out [bm_joining img@muc.example.com]
        c bookmarks force_join -jid img@muc.example.com
        lappend out [bm_joining img@muc.example.com]
        c bus publish muc:<Joined> -jid img@muc.example.com -nick me
        bm_drop_join img@muc.example.com
        c bus publish <Disconnect>
        c bookmarks AutojoinAll
        lappend out [c captcha HostAsked img@muc.example.com] [bm_joining img@muc.example.com]
    } -result {0 1 0 1 0 1}

test bookmarks-autojoin-captcha-mark-expires \
    {a room's CAPTCHA mark older than captcha's ASKED_HOLD_SECS no longer holds its autojoin (forge anotherim-js #300)} \
    {*}$bookmarks_common \
    -body {
        bm_insert old@muc.example.com autojoin 1 nick me
        set acc [c account_id]
        [c store] commit [list [::tacky::core::storage::op_module_put_text $acc \
            captcha asked:old@muc.example.com [expr {[tacky::clock seconds] - 604801}]]]
        set out [c captcha HostAsked old@muc.example.com]
        c bookmarks AutojoinAll
        lappend out [bm_joining old@muc.example.com]
        bm_drop_join old@muc.example.com
        [c store] commit [list [::tacky::core::storage::op_module_put_text $acc \
            captcha asked:old@muc.example.com [expr {[tacky::clock seconds] - 60}]]]
        lappend out [c captcha HostAsked old@muc.example.com]
        c bookmarks AutojoinAll
        lappend out [bm_joining old@muc.example.com]
    } -result {0 1 1 0}

test bookmarks-join-retry-survives-a-resume-not-a-leave \
    {the retry's timer outlives a resumed stream; our own leave, <Joined> and a disconnect drop it} \
    {*}$bookmarks_common \
    -body {
        bm_retry_knobs {40} {
            foreach r {a b c d} { bm_insert $r@muc.example.com autojoin 1 nick me }
            foreach r {a b c d} { bm_join_error $r@muc.example.com remote-server-timeout }
            c bus publish <Resumed>
            c bus publish muc:<Left> -jid b@muc.example.com -nick me -involuntary 0 -codes {}
            c bus publish muc:<Joined> -jid c@muc.example.com -nick me
            bm_settle 80
            set out [lmap r {a b c} { bm_joining $r@muc.example.com }]
            bm_join_error d@muc.example.com remote-server-timeout
            c bus publish <Disconnect>
            bm_settle 80
            lappend out [bm_joining d@muc.example.com]
        }
    } -result {1 0 0 0}

# libtacky #51: a gateway's room (its service identity category gateway)
# refused item-not-found or gone -- the gateway answering while it loads
# the user's groups again after a relink, or with the link gone -- is no
# room deleted: it is joined again after GatewayRetryMs, and every such
# room of the gateway at once when the gateway is back (its presence
# available again, a registration with it completed). A MUC service's
# room and a room's own <destroy/> stay final. GatewayRetryMs is
# shortened here.
proc bm_gw_knobs {ms script} {
    set old $::tacky_bookmarks::GatewayRetryMs
    set ::tacky_bookmarks::GatewayRetryMs $ms
    try { uplevel 1 $script } finally { set ::tacky_bookmarks::GatewayRetryMs $old }
}

# Answer the disco#info asked of service $dom: a gateway when $gw, else a
# MUC service. "" when none was asked (the answer cached already).
proc bm_service_info {dom gw} {
    set q ""
    foreach st [lreverse [c.conn get_written]] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $dom
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} { set q $st; break }
    }
    if {$q eq ""} { return "" }
    c.conn feed [j iq -type result -id [xsearch $q -get @id] -from $dom -to user@test.example.com/res {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text
            if {$gw} { j identity -category gateway -type telegram }
        }
    }]
    update idletasks
    return $q
}

# Our join of $jid given up (as muc gives up a join that failed).
proc bm_unjoin {jid} {
    catch {c muc CancelJoinTimer $jid}
    catch {c muc CleanupRoom $jid}
}

test bookmarks-gateway-room-not-found-is-retried \
    {an autojoin room of a gateway refused item-not-found is joined again after GatewayRetryMs, each step longer, then no more; a MUC service's room so refused is not} \
    {*}$bookmarks_common \
    -body {
        bm_gw_knobs {40 120 200} {
            c.conn configure -bound-jid user@test.example.com/res
            bm_insert -1001@tg.example.com autojoin 1 nick me
            bm_insert gone@muc.example.com autojoin 1 nick me
            bm_join_error -1001@tg.example.com item-not-found cancel
            bm_join_error gone@muc.example.com item-not-found cancel
            set out [list [expr {[bm_service_info tg.example.com 1] ne ""}] \
                [expr {[bm_service_info muc.example.com 0] ne ""}]]
            bm_settle 80
            lappend out [bm_joining -1001@tg.example.com] [bm_joining gone@muc.example.com]
            # Refused again: the next step, 120 ms.
            bm_unjoin -1001@tg.example.com
            bm_join_error -1001@tg.example.com item-not-found cancel
            bm_settle 60
            lappend out [bm_joining -1001@tg.example.com]
            bm_settle 120
            lappend out [bm_joining -1001@tg.example.com]
            # The third step, then nothing.
            bm_unjoin -1001@tg.example.com
            bm_join_error -1001@tg.example.com gone cancel
            bm_settle 260
            lappend out [bm_joining -1001@tg.example.com]
            bm_unjoin -1001@tg.example.com
            bm_join_error -1001@tg.example.com item-not-found cancel
            bm_settle 260
            lappend out [bm_joining -1001@tg.example.com]
        }
    } -result {1 1 1 0 0 1 1 0}

test bookmarks-gateway-back-joins-its-refused-rooms \
    {the rooms of a gateway refused for good (registration-required, item-not-found) are joined at once when the gateway's presence is available again, or a registration with it completes; another service's rooms, and a destroyed room, are not} \
    {*}$bookmarks_common \
    -body {
        bm_gw_knobs {60000} {
            c.conn configure -bound-jid user@test.example.com/res
            c roster StoreItem [j item -jid tg.example.com -subscription both]
            foreach r {-1001 -1002 -1003} { bm_insert $r@tg.example.com autojoin 1 nick me }
            bm_insert members@muc.example.com autojoin 1 nick me
            c.conn feed [j presence -from tg.example.com -to user@test.example.com]
            bm_settle 20
            bm_join_error -1001@tg.example.com registration-required auth
            bm_join_error -1002@tg.example.com item-not-found cancel
            bm_join_error -1003@tg.example.com item-not-found cancel
            bm_join_error members@muc.example.com registration-required auth
            bm_service_info tg.example.com 1
            bm_service_info muc.example.com 0
            # -1003 destroyed meanwhile: its autojoin goes.
            c bus publish muc:<Destroyed> -jid -1003@tg.example.com
            set out [lmap r {-1001 -1002 -1003} { bm_joining $r@tg.example.com }]
            # The gateway unavailable (the unlink), then available (the link again).
            c.conn feed [j presence -type unavailable -from tg.example.com -to user@test.example.com]
            bm_settle 20
            lappend out [lmap r {-1001 -1002} { bm_joining $r@tg.example.com }]
            c.conn feed [j presence -from tg.example.com -to user@test.example.com]
            bm_settle 20
            lappend out [lmap r {-1001 -1002 -1003} { bm_joining $r@tg.example.com }] \
                [bm_joining members@muc.example.com]
            # Refused again; then a registration with the gateway completes.
            foreach r {-1001 -1002} {
                bm_unjoin $r@tg.example.com
                bm_join_error $r@tg.example.com registration-required auth
            }
            bm_settle 20
            lappend out [lmap r {-1001 -1002} { bm_joining $r@tg.example.com }]
            c bus publish search:<Linked> -jid tg.example.com
            lappend out [lmap r {-1001 -1002} { bm_joining $r@tg.example.com }]
        }
    } -result {0 0 0 {0 0} {1 1 0} 0 {0 0} {1 1}}

# -- Channels shown in the chat list (https://ns.another.im/chatlist-channels/0)

# Answer every iq written so far (bm_settle's first form, redefined above).
proc bm_ack {} {
    foreach iq [c.conn get_written] {
        if {[dict get $iq tag] ne "iq"} continue
        c.conn feed [j iq -type result -id [xsearch $iq -get @id]]
    }
}

proc bm_listed {jid} {
    foreach item [c bookmarks get] {
        if {[dict get $item jid] eq $jid} { return [dict get $item listed] }
    }
    return missing
}

# The channels a room lists are the sync store's entry channels/<room>
# (since 1.4.0; docs/protocol/sync-0.md section 7.4); the bookmark is not
# rewritten for them. This client has no OMEMO identity: its store is local.
proc bm_channels {jid} { [c sync tier open] own_get channels/$jid }

proc bm_changed {} {
    set ::bm_changed {}
    tacky listen bookmarks <Changed> {apply {{ev} {
        lappend ::bm_changed [dict get $ev -action] [dict getdef $ev -jid ""]
    }}}
}

# Another device's bookmark of $jid, its extensions naming $channels in
# the old <channels/> of https://ns.another.im/chatlist-channels/0.
proc bm_feed_listed {jid channels} {
    c configure -jid user@test.example.com/res
    c.conn feed [j message -from user@test.example.com {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:bookmarks:1 {
                j item -id $jid {
                    j conference -ns urn:xmpp:bookmarks:1 -autojoin false -name "Room" {
                        j nick -body me
                        j extensions {
                            j channels -ns https://ns.another.im/chatlist-channels/0 {
                                foreach ch $channels { j channel -jid $ch }
                            }
                        }
                    }
                }
            }
        }
    }]
}

test bookmarks-set-listed-is-a-store-entry \
    {set_listed writes the sync store's entry channels/<room>, each channel in order, the room itself and repeats left out; no bookmark goes up; get answers it as listed and <Changed> says so} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@mux.example.com name "Room" nick me
        bm_changed
        c.conn clear
        c bookmarks set_listed -jid room@mux.example.com \
            -channels {room.voice@mux.example.com Room.Dev@mux.example.com room@mux.example.com room.voice@mux.example.com}
        list [dict get [bm_channels room@mux.example.com] value] [llength [c.conn get_written]] \
            [bm_listed room@mux.example.com] $::bm_changed
    } -result {{["room.voice@mux.example.com","room.dev@mux.example.com"]} 0 {room.voice@mux.example.com room.dev@mux.example.com} {update room@mux.example.com}}

test bookmarks-set-listed-empty-removes \
    {an empty list leaves a tombstone for the room's entry, and the bookmark as it was} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@mux.example.com name "Room"
        c bookmarks set_listed -jid room@mux.example.com -channels {room.dev@mux.example.com}
        c.conn clear
        c bookmarks set_listed -jid room@mux.example.com -channels {}
        list [dict get [bm_channels room@mux.example.com] del] [llength [c.conn get_written]] \
            [bm_listed room@mux.example.com]
    } -result {1 0 {}}

test bookmarks-listed-from-the-store-of-another-device \
    {another device's entry for a room's channels reads as listed (a bad JID left out) and says <Changed>; its tombstone lists none} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@mux.example.com name "Room"
        bm_changed
        c sync put tacky channels/room@mux.example.com {["room.dev@mux.example.com","not a jid@@"]} 5000 777
        c bookmarks ChannelsFromStore channels/room@mux.example.com [bm_channels room@mux.example.com] 1
        set one [list [bm_listed room@mux.example.com] $::bm_changed]
        c sync put tacky channels/room@mux.example.com "" 6000 777 1
        c bookmarks ChannelsFromStore channels/room@mux.example.com [bm_channels room@mux.example.com] 1
        list $one [bm_listed room@mux.example.com] $::bm_changed
    } -result {{room.dev@mux.example.com {update room@mux.example.com}} {} {update room@mux.example.com update room@mux.example.com}}

test bookmarks-channels-move-into-the-store \
    {the open tier's first read moves each bookmark's old <channels/> into the store when the store holds nothing for the room, an entry already there winning; the room whose listed changes says <Changed>; from then on the extension is not read, and a rewrite of the bookmark keeps it} \
    {*}$bookmarks_common \
    -body {
        bm_feed_listed a@mux.example.com {a.dev@mux.example.com a.voice@mux.example.com}
        bm_feed_listed b@mux.example.com {b.old@mux.example.com}
        c sync put tacky channels/b@mux.example.com {["b.new@mux.example.com"]} 5000 777
        set before [list [bm_listed a@mux.example.com] [bm_listed b@mux.example.com]]
        bm_changed
        c bookmarks OnSyncSettled -tier open -state ready
        set moved [list [dict get [bm_channels a@mux.example.com] value] \
            [dict get [bm_channels b@mux.example.com] value] [c sync moved channels] [c sync was_moved open channels] $::bm_changed]
        # Another device of 1.3.10 changes the old element: not read any more.
        bm_feed_listed a@mux.example.com {a.other@mux.example.com}
        c.conn clear
        c bookmarks set_notification -jid a@mux.example.com -value never
        set conf [lindex [xsearch [lindex [c.conn get_written] end] pubsub publish item conference] 0]
        set held [lindex [xsearch $conf extensions channels -ns https://ns.another.im/chatlist-channels/0] 0]
        list $before $moved [bm_listed a@mux.example.com] [xsearch $held channel -gather @jid]
    } -result {{{a.dev@mux.example.com a.voice@mux.example.com} b.new@mux.example.com} {{["a.dev@mux.example.com","a.voice@mux.example.com"]} {["b.new@mux.example.com"]} 1 1 {}} {a.dev@mux.example.com a.voice@mux.example.com} a.other@mux.example.com}

test bookmarks-channels-wait-for-a-store-read \
    {a store kept local (no OMEMO identity) moves nothing: the old element is still read} \
    {*}$bookmarks_common \
    -body {
        bm_feed_listed a@mux.example.com {a.dev@mux.example.com}
        c bookmarks OnSyncSettled -tier open -state local
        list [c sync moved channels] [bm_channels a@mux.example.com] [bm_listed a@mux.example.com]
    } -result {0 {} a.dev@mux.example.com}

test bookmarks-set-listed-refusals \
    {set_listed refuses a room with no bookmark and a JID with no local part, sending nothing} \
    {*}$bookmarks_common \
    -body {
        c.conn clear
        set a [catch {c bookmarks set_listed -jid room@mux.example.com -channels {}} e1]
        bm_insert room@mux.example.com name "Room"
        set b [catch {c bookmarks set_listed -jid room@mux.example.com -channels {mux.example.com}} e2]
        list $a $e1 $b $e2 [llength [c.conn get_written]]
    } -result {1 {bookmarks set_listed: no bookmark for room@mux.example.com} 1 {bookmarks set_listed: not a channel JID: mux.example.com} 0}

test bookmarks-set-listed-same-sends-nothing \
    {a list already as asked publishes nothing} \
    {*}$bookmarks_common \
    -body {
        bm_insert room@mux.example.com name "Room"
        c bookmarks set_listed -jid room@mux.example.com -channels {room.dev@mux.example.com}
        bm_ack
        c.conn clear
        c bookmarks set_listed -jid room@mux.example.com?join -channels {room.dev@mux.example.com}
        llength [c.conn get_written]
    } -result 0

test bookmarks-listed-from-another-device \
    {another device's bookmark with <channels/> reads as listed, a bad JID left out, and set_notification keeps it} \
    {*}$bookmarks_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id room@mux.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 \
                            -autojoin false -name "Room" {
                            j nick -body me
                            j extensions {
                                j channels -ns https://ns.another.im/chatlist-channels/0 {
                                    j channel -jid room.dev@mux.example.com
                                    j channel -jid {not a jid@@}
                                    j channel -jid room.voice@mux.example.com
                                }
                            }
                        }
                    }
                }
            }
        }]
        set before [bm_listed room@mux.example.com]
        c.conn clear
        c bookmarks set_notification -jid room@mux.example.com -value never
        set iq [lindex [c.conn get_written] end]
        set conf [lindex [xsearch $iq pubsub publish item conference] 0]
        set held [lindex [xsearch $conf extensions channels -ns https://ns.another.im/chatlist-channels/0] 0]
        list $before [xsearch $held channel -gather @jid]
    } -result {{room.dev@mux.example.com room.voice@mux.example.com} {room.dev@mux.example.com {not a jid@@} room.voice@mux.example.com}}

