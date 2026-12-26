if 0 {
    tacky_omemo_chatchoice - the chats' switches and modes synced with our
    other devices: the OMEMO module's part `chatchoice`.

    A choice is a setting (omemo.enabled.JID, omemo.mode.JID); each chat
    with one is an entry of the sync store's verified tier. A choice made
    here goes there, one another device of ours made comes back into the
    settings, and the host hears of it as of the user's own.
}

tacky::type tacky_omemo_chatchoice {
    option -client -readonly yes
    option -omemo -readonly yes

    variable client
    # The facade (omemo.tcl): everything of the module this part does not own.
    variable omemo

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set omemo $options(-omemo)
    }

    # -- Synced with our other devices: the chats' switches and modes --------
    #
    # Since 1.4.0 each chat with an explicit choice is one entry of the
    # sync store's verified tier (sync.tcl, docs/protocol/sync-0.md section
    # 7.4), merged per key, the newer (ts, dev) winning:
    #   omemo-chat/<jid>  {"enabled":true|false,"mode":"auto|modern|legacy"}
    # <jid> the chat's bare JID (a room's without ?join); `enabled` left out
    # when the user never switched the chat, `mode` always written, auto when
    # not set. A chat back to the default (no switch, mode auto) is a
    # tombstone. The tier is read only from this device or one of ours the
    # user verified, so the server cannot switch a chat's encryption
    # off, nor replay an old "off" (the store's stamps).
    #
    # Before, the choices went as one list on our private node
    # https://ns.another.im/omemo-chats/0 (seal.tcl), stamped
    # omemo.chats_ts:
    #   <chats xmlns='https://ns.another.im/omemo-chats/0'>
    #     <chat jid='J' enabled='0|1' mode='auto|modern|legacy'/>...
    #   </chats>
    # a newer list replacing the choices whole. That node is read once per
    # device, to move its list into the store (MoveStart), and never written.

    # The entry of $jid's choice as the settings hold it: its JSON, "" for
    # the default (no entry).
    method ChatEntry {jid} {
        set en [$omemo Setting omemo.enabled.$jid]
        set mode [$omemo Setting omemo.mode.$jid]
        if {![dict exists $::xmpp::client::omemo::MODES $mode]} { set mode auto }
        if {$en ne ""} { set en [expr {!![string is true -strict $en]}] }
        ChatJson $en $mode
    }

    # A choice changed here: its entry into the store, a tombstone for the
    # default. The choice stays here when the store cannot take it.
    method ChatChoiceChanged {jid} {
        if {[catch {
            set T [$omemo SyncTier]
            set json [$self ChatEntry $jid]
            if {$json eq ""} {
                $T own_delete omemo-chat/$jid
            } else {
                $T own_set omemo-chat/$jid $json
            }
        } err]} {
            jlog inform "OMEMO: the choice for $jid stays on this device, not synced: $err"
        }
    }

    # The store's entry for a chat ($key, $entry as own_list gives it)
    # applied here: a tombstone back to the default; an entry whose jid is no
    # chat's bare JID, whose enabled is no boolean or whose mode is none left
    # out. 1 when the choice here moved.
    method ApplyChatEntry {key entry} {
        set jid [string range $key [string length omemo-chat/] end]
        if {[string match {*\?join} $jid] || ![::tacky_chatsync::IsChatJid $jid]} { return 0 }
        set en ""
        set mode auto
        if {![dict get $entry del]} {
            if {[catch {::tacky::core::json::parse [dict get $entry value]} v] || [catch {dict size $v}]} {
                return 0
            }
            set en [dict getdef $v enabled ""]
            set mode [dict getdef $v mode auto]
            if {$en ni {"" true false} || ![dict exists $::xmpp::client::omemo::MODES $mode]} { return 0 }
            if {$en ne ""} { set en [expr {$en eq "true"}] }
        }
        if {[ChatJson $en $mode] eq [$self ChatEntry $jid]} { return 0 }
        set unheard [$omemo OnlyUnheard $jid]
        $client setting set -key omemo.enabled.$jid -value $en
        $client setting set -key omemo.mode.$jid -value [expr {$mode eq "auto" ? "" : $mode}]
        if {$unheard} { $omemo TellHeard $jid }
        $self ChatChoiceTold $jid
        return 1
    }

    # The hosts hear of a choice moved by another device as they would of
    # the user's own switch.
    method ChatChoiceTold {jid} {
        if {[$omemo IsRoom $jid]} {
            $client emit omemo <Enabled> -jid $jid -value [$omemo IsRoomEnabled $jid]
            $omemo EmitRoomStatus $jid
            $omemo EmitChatState $jid
        } else {
            $omemo EmitChatState $jid
            $client emit omemo <Enabled> -jid $jid -value [$omemo IsEnabled $jid]
        }
    }

    # The store's watcher: what another device of ours changed, applied;
    # this device's own writes are what it holds already. Until this device
    # moved its list the store's entries wait (MoveChats applies those that
    # won), so an older one does not overwrite a choice the move puts.
    method ChatEntryChanged {key entry remote} {
        if {$remote && [MovedHere $client omemo-chats]} { $self ApplyChatEntry $key $entry }
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_chatchoice { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
