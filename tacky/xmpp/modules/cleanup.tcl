# tacky_cleanup - the one-time cleanup of what 1.3 betas kept and 1.3.0
# no longer reads. Beta data is not carried over: nothing below is read,
# only deleted, once per device (docs/protocol/sync-0.md section 7).
#
# Local, at the module's construction (before mtproto and matrix load
# their state), in one commit, marked by module state cleanup/local:
#   - module state syncmigrate/* (the one-time move into the sync store),
#     profilestyle_meta/*, profilestyle_data/*, cover_meta/*, cover_data/*
#     (the profile style and cover modules);
#   - the account settings draft:<chat>, draft_cleared:<chat>,
#     chatsync_pins, chatsync_pins_ts, chatsync_styles,
#     chatsync_styles_ts, chatsync_style_publish,
#     chatsync_style_publish_ts (drafts, pins and chat styles);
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
# logged and tried again at the next session; nothing waits on it.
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
    # 1 once this session tried the nodes.
    variable Tried 0
    # Deletes of this run still unanswered, and the nodes still there.
    variable Todo 0
    variable Left {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        if {[catch {$self Local} err]} {
            jlog warn "cleanup: the old local data was not deleted, tried again at the next start: $err"
        }
        $client bus subscribe $self <Ready> [mymethod OnReady]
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
        set ops {}
        foreach m $MODULES {
            foreach k [dict keys [$st module_prefix $acc $m]] {
                lappend ops [::tacky::core::storage::op_module_delete $acc $m $k]
            }
        }
        foreach k [dict keys [$st module_prefix $acc setting]] {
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

    # -- remote ----------------------------------------------------------------

    method OnReady {args} {
        if {$Tried || $Todo > 0} return
        set Tried 1
        if {[$self Done remote]} return
        if {![catch {$client anonymous} anon] && $anon} {
            $self MarkRemote
            return
        }
        set Left $NODES
        set Todo [llength $NODES]
        foreach node $NODES {
            $client iq request -type set -to [$client bare] \
                -payload [j pubsub -ns $NS_OWNER { j delete -node $node }] \
                -command [mymethod OnAnswer $node]
        }
    }

    # The condition is read from the stanza: a server's <text/> (ejabberd
    # writes one) is no condition.
    method OnAnswer {node stanza} {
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
