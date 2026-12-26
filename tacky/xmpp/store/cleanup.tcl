# tacky_cleanup - the one-time cleanup of what 1.3 betas kept and 1.3.0
# no longer reads. Beta data is not carried over: nothing below is read,
# only deleted, once per device (docs/protocol/sync-0.md section 7), save
# the drafts and pinned messages libtacky 1.2 kept in the account's
# settings, which go into the sync store once before they are deleted
# (section 7.3).
#
# Local, at the module's construction (before mtproto and matrix load
# their state), in one commit, marked by module state cleanup/local:
#   - module state syncmigrate/* (the one-time move into the sync store),
#     profilestyle_meta/*, profilestyle_data/*, cover_meta/*, cover_data/*
#     (the profile style and cover modules);
#   - the account settings draft:<chat>, draft_cleared:<chat>,
#     chatsync_pins, chatsync_pins_ts, chatsync_styles,
#     chatsync_styles_ts, chatsync_style_publish,
#     chatsync_style_publish_ts (drafts, pins and chat styles), the
#     drafts and pins first written once into the sync store (Carry,
#     below): they are where libtacky 1.2 keeps a user's unsent drafts
#     and pinned messages. A secret chat's (an OTR chat, an MTProto secret
#     chat of version 1 still here) never goes to the store, which every
#     device reads: its draft:<chat> and draft_cleared:<chat> stay as they
#     are, and chatsync_pins (with chatsync_pins_ts) stays holding those
#     chats' pins alone, on this device only (a backup leaves them out,
#     backup.tcl WithoutSecret), for the host to read with `setting get`
#     (docs/protocol/sync-0.md 7.3);
#   - the Telegram secret chats of version 0 (mtproto_chat rows keyed
#     <peer>@D/e2e-<C>, with their mtproto_file rows); their messages stay;
#   - a matrix-e2e/0 device: every module state matrix/* row when the
#     stored device id is not the sixteen characters megolm-0 §1.2
#     computes (the Olm account, its sessions and trust go; the device
#     starts as a new one).
#
# Remote, once a session is up, until every node is gone (module state
# cleanup/remote): our own PEP nodes of the 1.3 betas' cosmetics (NODES),
# each deleted; item-not-found, feature-not-implemented and
# service-unavailable count as gone. A delete that fails otherwise is
# logged and tried again at the next session (the next <Ready> after the
# stream went down; a resumed stream is the same session); nothing waits
# on it.
#
# The 1.2 line's urn:tacky:* nodes are neither read nor deleted: a 1.2
# device of the account may still use them.
#
# The installation's settings of the old chat-list tags (tags_custom,
# tags_ts, workspaces_default) go at the backend's start
# (::tacky_cleanup::installation).

tacky::type tacky_cleanup {
    option -client -readonly yes

    typevariable MODULE cleanup
    typevariable NS_OWNER http://jabber.org/protocol/pubsub#owner
    # Our own nodes of the 1.3 betas, deleted once.
    typevariable NODES {
        https://ns.another.im/drafts/0
        https://ns.another.im/pins/0
        https://ns.another.im/tags/0
        https://ns.another.im/chatstyle/0
        https://ns.another.im/style-publish/0
        https://ns.another.im/profile-style/0
        https://ns.another.im/profile-style/0#wallpaper
        https://ns.another.im/cover/0#metadata
        https://ns.another.im/cover/0#data
        https://ns.another.im/autofetch/0
    }
    # Module state deleted whole.
    typevariable MODULES {syncmigrate profilestyle_meta profilestyle_data cover_meta cover_data}
    # Account settings deleted (and every draft:* and draft_cleared:*).
    typevariable SETTINGS {
        chatsync_pins chatsync_pins_ts chatsync_styles chatsync_styles_ts
        chatsync_style_publish chatsync_style_publish_ts
    }

    variable client
    # 1 once this session tried the nodes; the stream going down makes the
    # next <Ready> a session of its own (OnDown).
    variable Tried 0
    # The run the answers belong to; deletes of it still unanswered, and
    # the nodes still there.
    variable Serial 0
    variable Todo 0
    variable Left {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        if {[catch {$self Local} err]} {
            jlog warn "cleanup: the old local data was not deleted, tried again at the next start: $err"
        }
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self omemo:<ListsOut> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDown]
        $client bus subscribe $self <Interrupted> [mymethod OnDown]
    }

    destructor {
        catch {$client bus unsubscribe $self}
    }

    method Store {} { $client store }
    method Acc {} { $client account_id }

    method Done {key} {
        expr {[[$self Store] module_get_text [$self Acc] $MODULE $key] eq "1"}
    }

    # -- local -----------------------------------------------------------------

    method Local {} {
        if {[$self Done local]} return
        set st [$self Store]
        set acc [$self Acc]
        $self Carry [$st module_prefix $acc setting]
        set ops {}
        foreach m $MODULES {
            foreach k [dict keys [$st module_prefix $acc $m]] {
                lappend ops [::tacky::core::storage::op_module_delete $acc $m $k]
            }
        }
        # A secret chat's draft and pins stay on this device (header).
        set keep [lmap c [::tacky_cleanup::SecretChats $st $acc] {
            if {[::tacky_cleanup::MtprotoV0 $c]} continue
            set c
        }]
        set settings [$st module_prefix $acc setting]
        set pins ""
        if {[llength $keep] && [dict exists $settings chatsync_pins]} {
            set pins [encoding convertfrom utf-8 [dict get $settings chatsync_pins]]
            if {[catch {dict size $pins}]} { set pins "" }
            set pins [dict filter $pins script {chat list} { expr {$chat in $keep} }]
        }
        foreach k [dict keys $settings] {
            if {[regexp {^draft(?:_cleared)?:(.+)$} $k -> chat] && $chat in $keep} continue
            if {[dict size $pins] && $k in {chatsync_pins chatsync_pins_ts}} {
                if {$k eq "chatsync_pins"} {
                    lappend ops [::tacky::core::storage::op_module_put_text $acc setting $k $pins]
                }
                continue
            }
            if {$k in $SETTINGS || [string match draft:* $k] || [string match draft_cleared:* $k]} {
                lappend ops [::tacky::core::storage::op_module_delete $acc setting $k]
            }
        }
        foreach row [$st mtproto_chats $acc] {
            set chat [dict get $row chat_jid]
            if {[::tacky_cleanup::MtprotoV0 $chat]} {
                lappend ops [::tacky::core::storage::op_mtproto_chat_delete $acc $chat] \
                    [::tacky::core::storage::op_mtproto_files_delete $acc $chat]
            }
        }
        set a [$st module_get_text $acc matrix account]
        if {![catch {dict getdef $a device_id ""} dev] && $dev ne ""
                && ![regexp {^[A-Z2-7]{16}$} $dev]} {
            foreach k [dict keys [$st module_prefix $acc matrix]] {
                lappend ops [::tacky::core::storage::op_module_delete $acc matrix $k]
            }
            jlog inform "cleanup: the matrix-e2e/0 device $dev is gone; a new device is made"
        }
        set n [llength $ops]
        lappend ops [::tacky::core::storage::op_module_put_text $acc $MODULE local 1]
        $st commit $ops
        if {$n} { jlog inform "cleanup: $n rows the 1.3 betas kept were deleted" }
    }

    # -- 1.2's drafts and pins -------------------------------------------------

    # The drafts and pinned messages libtacky 1.2 kept in the account's
    # settings ($rows, module_prefix's), written once into the sync store
    # under the well-known keys (docs/protocol/sync-0.md 7.1, 7.3) at
    # their own stamps, so a newer entry another device wrote wins and an
    # older one gives way:
    #   draft:<chat> {TS TEXT} (TS microseconds) -> draft/<chat>
    #       {"text": TEXT} at TS; a tombstone at the clear's stamp when
    #       draft_cleared:<chat> is that late or later;
    #   chatsync_pins {<chat> {{id ID at SECS} ...}} -> pins/<chat>
    #       [{"id": ID, "at": SECS}, ...] in pin order, at chatsync_pins_ts
    #       (else the chat's newest pin, else 1).
    # A secret chat's (an OTR chat, an MTProto secret chat, the shapes of
    # their JIDs) stays out: every device of the account reads the store.
    # An entry the store refuses (too large, the store full) is logged by
    # key and left; nothing else stops the cleanup.
    method Carry {rows} {
        set settings {}
        foreach {k v} $rows {
            if {[string match draft:* $k] || [string match draft_cleared:* $k]
                    || $k in {chatsync_pins chatsync_pins_ts}} {
                dict set settings $k [encoding convertfrom utf-8 $v]
            }
        }
        if {![dict size $settings]} return
        set secret [::tacky_cleanup::SecretChats [$self Store] [$self Acc]]
        set entries {}
        dict for {k v} $settings {
            if {![regexp {^draft:(.+)$} $k -> chat]} continue
            if {[catch {lassign $v ts text}] || [llength $v] != 2} continue
            if {![string is entier -strict $ts] || $ts <= 0 || $text eq ""} continue
            if {![::tacky_cleanup::Carried $chat $secret]} continue
            set cleared [dict getdef $settings draft_cleared:$chat ""]
            if {[string is entier -strict $cleared] && $cleared >= $ts} {
                dict set entries draft/$chat [list "" $cleared 1]
            } else {
                dict set entries draft/$chat \
                    [list [::tacky::core::json::object text [::tacky::core::json::string $text]] $ts 0]
            }
        }
        set pins [dict getdef $settings chatsync_pins ""]
        if {[catch {dict size $pins}]} { set pins {} }
        set pts [dict getdef $settings chatsync_pins_ts 0]
        if {![string is entier -strict $pts] || $pts < 0} { set pts 0 }
        dict for {chat list} $pins {
            if {![::tacky_cleanup::Carried $chat $secret]} continue
            set items {}
            set newest 0
            foreach p $list {
                if {[catch {dict get $p id} id] || $id eq ""} continue
                set at [dict getdef $p at 0]
                if {![string is entier -strict $at] || $at < 0} { set at 0 }
                if {$at > $newest} { set newest $at }
                lappend items [::tacky::core::json::object id [::tacky::core::json::string $id] at $at]
            }
            if {![llength $items]} continue
            set ts [expr {$pts > 0 ? $pts : ($newest > 0 ? $newest * 1000000 : 1)}]
            dict set entries pins/$chat [list [::tacky::core::json::array {*}$items] $ts 0]
        }
        set n 0
        dict for {key vt} $entries {
            lassign $vt value ts del
            if {[catch {$client sync put shared $key $value $ts 0 $del} r]} {
                jlog inform "cleanup: $key was not carried into the sync store: $r"
                continue
            }
            if {$r} { incr n }
        }
        if {$n} { jlog inform "cleanup: $n of 1.2's drafts and pinned-message lists carried into the sync store" }
    }

    # -- remote ----------------------------------------------------------------

    method OnReady {args} {
        if {$Tried} return
        set Tried 1
        if {[$self Done remote]} return
        # A new device's OMEMO lists first (omemo FirstListing): at their
        # word, or at the next <Ready>.
        if {[$client has omemo] && [$client omemo FirstListing]} {
            set Tried 0
            return
        }
        if {![catch {$client anonymous} anon] && $anon} {
            $self MarkRemote
            return
        }
        set serial [incr Serial]
        set Left $NODES
        set Todo [llength $NODES]
        foreach node $NODES {
            $client iq request -type set -to [$client bare] \
                -payload [j pubsub -ns $NS_OWNER { j delete -node $node }] \
                -command [mymethod OnAnswer $serial $node]
        }
    }

    # The stream went down: the next <Ready> is a new session, which tries
    # again what this one left. A resumed stream brings no <Ready>, and its
    # answers still count for the run they belong to.
    method OnDown {args} {
        set Tried 0
    }

    # The condition is read from the stanza: a server's <text/> (ejabberd
    # writes one) is no condition. An answer of an earlier run is dropped.
    method OnAnswer {serial node stanza} {
        if {$serial != $Serial} return
        if {[xsearch $stanza -get @type] ne "result"} {
            set cond [dict get [stanza_error $stanza] condition]
            if {$cond ni {item-not-found feature-not-implemented service-unavailable}} {
                jlog inform "cleanup: $node was not deleted ($cond), tried again at the next session"
                $self Answered
                return
            }
        }
        set Left [lsearch -all -inline -not -exact $Left $node]
        $self Answered
    }

    method Answered {} {
        incr Todo -1
        if {$Todo > 0} return
        if {![llength $Left]} {
            $self MarkRemote
        }
    }

    method MarkRemote {} {
        if {[catch {[$self Store] commit [list [::tacky::core::storage::op_module_put_text \
                [$self Acc] $MODULE remote 1]]} err]} {
            jlog warn "cleanup: could not mark the old nodes deleted: $err"
        }
    }
}

namespace eval ::tacky_cleanup {
    # The installation's settings of the old chat-list tags.
    variable INSTALLATION {tags_custom tags_ts workspaces_default}
}

# The secret chats' JIDs this store knows: OTR's (module state otr/chats)
# and every MTProto secret chat's (mtproto_chat), read from the store, as
# neither module is up yet.
proc ::tacky_cleanup::SecretChats {st acc} {
    set out {}
    catch {
        foreach row [$st mtproto_chats $acc] { lappend out [dict get $row chat_jid] }
    }
    catch {
        set raw [$st module_get_text $acc otr chats]
        if {$raw ne "" && ![catch {llength $raw}]} { lappend out {*}$raw }
    }
    return $out
}

# 1 when chat $chat's draft or pins may go into the sync store: a chat
# JID that is no secret chat ($secret, SecretChats) nor of a secret chat's
# shape (an MTProto secret chat's of version 0, <peer>@D/e2e-<C> and
# .../mtproto-<C>, and of version 1, <peer>+e2e-<id>@D).
proc ::tacky_cleanup::Carried {chat secret} {
    if {![::tacky_chatsync::IsChatJid $chat] || $chat in $secret} { return 0 }
    expr {![string match */e2e-* $chat] && ![string match */mtproto-* $chat]
          && ![string match *+e2e-*@* $chat]}
}

# 1 for a Telegram secret chat's JID of version 0, <peer>@D/e2e-<C>.
proc ::tacky_cleanup::MtprotoV0 {chat} {
    regexp {^[^@/]+@[^@/]+/e2e-(-?[0-9]{1,11})$} $chat
}

# The installation's old settings deleted where present ($db the
# installation's store); an error is logged, the next start tries again.
proc ::tacky_cleanup::installation {db} {
    variable INSTALLATION
    if {[catch {
        set ops {}
        foreach k $INSTALLATION {
            if {[$db app_get setting $k] ne ""} {
                lappend ops [::tacky::core::storage::op_app_delete setting $k]
            }
        }
        if {[llength $ops]} { $db commit $ops }
    } err]} {
        catch {jlog warn "cleanup: the installation's old settings were not deleted: $err"}
    }
}
