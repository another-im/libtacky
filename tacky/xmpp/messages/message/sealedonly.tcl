if 0 {
    tacky_message_sealedonly - encrypted or not at all (require_encryption):
    the message module's part `sealedonly`.

    A chat reads as encrypted from the first moment, before the contact's
    OMEMO device lists are read, and a line written then goes in the clear
    after all when the lists turn out empty (sealing rowMode). A caller that
    wants none of that says so with the call. It is looked at twice:
      at the call        the chat is not encrypted, or has not said yet
                         whether it is: an error, nothing is stored (need)
      as the row leaves  each time it does, a retry's too: where its turn
                         would put it in the clear it fails, `not_encrypted`
                         (RetrySend, WriteOrFail, httpupload, albums, directs)

    So a row sent so is kept by its id, in the store too (module
    message_sealed_only, id -> chat): over a restart and for a retry. It is
    kept while the row can still leave: until the server has it, and then
    until KeepUs after it was written, since a line that was acked may be
    refused after that, or turn out lost in its room, and goes again.
    `resend -plaintext 1`, the user's own word, takes it off.

    A correction, a reaction and an app's update have no row: theirs is kept
    with the change (changes.tcl), or the call waits for nothing (webxdc). A
    correction's words are its row's too, which may go again with them: the
    row is held as well (message.tcl edit).

    The face:
      now CHAT               1 where what is sent now goes encrypted, and that
                             is known
      need WHAT CHAT         an error unless it is so; refuse is that error
      mark OID CHAT          the row is one of them, from before it is stored
      hold CHAT ROW          the same for a row that is there: what is to
                             follow it (its caption) with it
      lift CHAT ROW          it is none any more
      held OID               1 for one of them
      fails OID CHAT TS ENC  for a row with files, whose message goes under
                             ENC: 1, and the row failed, where that is the clear
      stops OID CHAT TS      1, and the row failed, where its chat is not known
                             to be encrypted
      reason OID CHAT        the fail_reason of one that could not be encrypted
      over OID CHAT          its stanza in the clear does not go: the row failed
}

tacky::type tacky_message_sealedonly {
    option -client -readonly yes
    option -message -readonly yes
    option -store -readonly yes

    variable client
    variable message
    variable store

    typevariable TABLE message_sealed_only
    typevariable REASON not_encrypted
    typevariable WORDS "the chat is not encrypted: nothing was sent"
    # A day, as roomlost.tcl looks back, and an hour: no row the server took
    # longer ago goes again by itself or fails.
    typevariable KeepUs [expr {25 * 3600 * 1000000}]

    # own id -> chat; "-" until read from the store. Oldest looked at first.
    variable Rows -

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    method now {chatJid} {
        if {[$message sealing openpgpChosen $chatJid]} { return 1 }
        if {[$message lobby pending $chatJid] || [catch {$client omemo ChatState $chatJid} st]} { return 0 }
        expr {[dict get $st enabled] && [dict get $st reason] ne "mode_pending"}
    }

    method refuse {what chatJid} {
        return -code error -errorcode {TACKY_MESSAGE SEND NOT_ENCRYPTED} \
            "$what: $chatJid is not encrypted, or has not said yet whether it is: nothing was sent"
    }
    method need {what chatJid} {
        if {![$self elsewhere $chatJid] && ![$self now $chatJid]} { $self refuse $what $chatJid }
    }

    # CHAT is written by other means than this: a secret chat or a carrier's,
    # never in the clear; a Matrix one under Megolm, whose queue has a gate of
    # its own for a room that turns out not encrypted (olm sendqueue Plain).
    method elsewhere {chatJid} {
        expr {[$message writers private $chatJid] ne "" || [$message writers of $chatJid] ne ""
            || [$message writers carried $chatJid]}
    }

    # A row that cannot be kept so is not sent: the call fails.
    method mark {oid chatJid} {
        $self Read
        [$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] $TABLE $oid $chatJid]]
        # Each new one looks at the two that were looked at longest ago, so the
        # table does not grow past a day's. One without a row stays until the
        # next start: it may be marked and not stored yet.
        foreach {id chat} [lrange $Rows 0 3] {
            dict unset Rows $id
            if {[$self Done $id $chat 0]} { tacky::kept::drop $client $TABLE $id } else { dict set Rows $id $chat }
        }
        dict set Rows $oid $chatJid
    }

    # ROW as messagestore rowAt has it.
    method hold {chatJid row} {
        if {[dict get $row own_id] eq ""} return
        $self mark [dict get $row own_id] $chatJid
        $self Follows $chatJid $row 1
    }
    method lift {chatJid row} {
        if {![$self held [dict get $row own_id]]} return
        dict unset Rows [dict get $row own_id]
        tacky::kept::drop $client $TABLE [dict get $row own_id]
        $self Follows $chatJid $row 0
    }
    # The caption that waits for the row's message (followups.tcl).
    method Follows {chatJid row on} {
        set attach [dict getdef $row attach ""]
        if {$attach eq "" || [dict getdef $attach state ""] ne "wait"} return
        $store setAttach $chatJid [dict get $row timestamp] [dict replace $attach sealed_only $on]
    }

    method held {oid} { expr {$oid ne "" && [dict exists [$self Read] $oid]} }

    method stops {oid chatJid ts} {
        if {![$self held $oid] || [$self now $chatJid]} { return 0 }
        $message httpupload fail $chatJid $oid $ts $WORDS {} $REASON
        return 1
    }
    method fails {oid chatJid ts encMode} {
        if {[Encrypts $encMode] || ![$self held $oid]} { return 0 }
        $message httpupload fail $chatJid $oid $ts $WORDS {} $REASON
        return 1
    }
    method over {oid chatJid} {
        jlog inform "message: $chatJid oid=$oid: to be sent encrypted or not at all, and the chat is not encrypted; not sent"
        $message ClearWired $oid
        $message MarkOutgoingFailed $chatJid $oid $REASON 0 $WORDS
    }

    # The fail_reason of a row that could not be encrypted.
    method reason {oid chatJid} {
        # A store that cannot say keeps no row from failing.
        if {[catch {$self held $oid} held] || !$held || [$self now $chatJid]} { return encrypt }
        return $REASON
    }

    # Whether the row cannot leave any more: the server's, and written long
    # ago, or GONE where there is none. Looked for in every chat: a room's
    # private one takes another name with its occupant's (pmchats move). Nor
    # while a correction held so waits, whose words the row has already.
    method Done {oid chatJid gone} {
        if {[$message changes sealedOnly $chatJid $oid]
                || [$client ask of sealedEdit $chatJid $oid]} { return 0 }
        foreach {status ts} [$store ownStates $chatJid $oid] {
            set gone 1
            if {$status in {uploading pending failed} || $ts >= [tacky::clock microseconds] - $KeepUs} { return 0 }
        }
        return $gone
    }

    # Read the first time it is asked. A store that cannot be read is an
    # error here, not an empty table: nothing goes on a guess.
    method Read {} {
        if {$Rows ne "-"} { return $Rows }
        set kept [[$client store] module_prefix [$client account_id] $TABLE ""]
        # Kept only once read whole: a store that fails on a row fails the
        # next question too, and no row is taken for one free to go clear.
        set rows [dict create]
        foreach {id chat} $kept {
            set chat [encoding convertfrom utf-8 $chat]
            if {[$self Done $id $chat 1]} { tacky::kept::drop $client $TABLE $id } else { dict set rows $id $chat }
        }
        return [set Rows $rows]
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_sealedonly { namespace path [list ::tacky_message {*}[namespace path]] }
