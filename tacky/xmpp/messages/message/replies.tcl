if 0 {
    tacky_message_replies - what a reply of ours names and quotes (XEP-0461):
    the message module's part `replies`. The quote as text is reply.tcl's.

    The quote a reply of ours starts with, for readers without XEP-0461, is
    what the message it answers said when the reply was written, unless that
    message was taken back, deleted here or its time ran out since: its words
    do not go out again by us, and the reply names it alone. The row keeps the
    reply's words alone. A stanza once built has the quote (the row's
    raw_xml); of a reply for which none was built yet, parked for keys or
    behind an earlier line, it is kept here and in the store until one is.

    The face:
      target CHAT TS          what a reply to the row at TS names and quotes:
                              {id author quote encryption}
      text CHAT ID AUTHOR     what a received reply answers, as text
      keep CHAT OID QUOTE     our reply OID could not be built yet
      drop OID                it was
      tidy                    a message went: quotes of it go too
      quote CHAT ROW ENC      the quote for ROW as it goes out again under ENC
      kept                    all that is kept: own id -> {chat quote}

    Asked of the module: MessageRowAt, stanzaids believed.
    In the store: message_quotes.
}

tacky::type tacky_message_replies {
    option -client -readonly yes
    option -message -readonly yes
    option -store -readonly yes

    variable client
    variable message
    variable store

    # own id -> {chat quote}, "-" until read.
    variable Quotes -
    typevariable QUOTES message_quotes

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    # Look up the replied-to row and resolve its reply id (reply::pick_id).
    # Returns {replyId author quote encryption}: the quote feeds the wire
    # fallback, the row's body, or for a file its caption or name, as the
    # reply_body of messagestore's ReplyMedia, never the URL its body
    # carries (an aesgcm:// one holds the key); the row's encryption says
    # whether it may go in the clear.
    method target {chatJid ts} {
        set row [$message MessageRowAt $chatJid $ts]
        if {$row eq ""} { return [list "" "" "" ""] }
        set replyId [reply::pick_id [IsRoomChatJid $chatJid] \
            [dict get $row server_id] [dict get $row origin_id] [dict get $row own_id] \
            [$self StampsIds $chatJid] [expr {[dict get $row server_status] eq ""}]]
        set quote [dict get $row body]
        lassign [ReplyMedia $row [$store captionText $chatJid $row]] kind words
        if {$kind ne ""} { set quote $words }
        # A XEP-0382 spoiler is quoted by nothing: a quote would give its
        # words away to every reader of the reply.
        if {[string is true -strict [dict getdef $row spoiler 0]] && [dict getdef $row spoiler 0]} {
            set quote ""
        }
        return [list $replyId [dict get $row from_jid] $quote \
            [dict getdef $row encryption ""]]
    }

    # The text of the message a received reply answers, as a sender quotes
    # it (its body, or a file's caption or name: target's
    # quote), or "" while that message is not stored here.
    method text {chatJid replyId replyTo} {
        set ts [$store resolveReply $chatJid $replyId $replyTo]
        if {$ts eq ""} { return "" }
        set row [$message MessageRowAt $chatJid $ts]
        if {$row eq "" || [dict getdef $row retracted 0]} { return "" }
        set text [dict get $row body]
        lassign [ReplyMedia $row [$store captionText $chatJid $row]] kind words
        if {$kind ne ""} { set text $words }
        return $text
    }

    # Whether a room's stanza-ids name its messages, for reply::pick_id:
    # 1 for a chat that is no room, SidTrust's 1, 0 or "" for one. A room
    # that vouches for none (a room keeping no archive) is answered by the
    # message's own id instead, and so is any room's message that was
    # filed with none (the row settled, server_status "": Prosody's rooms
    # with archiving off, which list urn:xmpp:sid:0 all the same).
    method StampsIds {chatJid} {
        if {![IsRoomChatJid $chatJid]} { return 1 }
        regsub {\?join$} $chatJid {} room
        if {[catch {jid norm [jid bare $room]} room]} { return "" }
        $message stanzaids believed $room
    }

    # All that is kept; a read that failed is made again at the next call.
    method kept {} {
        if {$Quotes ne "-"} { return $Quotes }
        if {[catch {[$client store] module_prefix [$client account_id] $QUOTES} rows]} {
            # Read again at the next call.
            jlog warn "message: the quotes of replies not sent yet could not be read: $rows"
            return {}
        }
        set Quotes [dict create]
        foreach {oid v} $rows {
            set v [encoding convertfrom utf-8 $v]
            if {![catch {llength $v} n] && $n == 2} { dict set Quotes $oid $v }
        }
        $self tidy
        return $Quotes
    }

    method keep {chatJid oid quote} {
        set v [list $chatJid $quote]
        $self kept
        if {$Quotes ne "-"} { dict set Quotes $oid $v }
        if {[catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client account_id] $QUOTES $oid $v]]} err]} {
            jlog warn "message: a reply's quote was not kept in the store: $err"
        }
    }

    method drop {oid} {
        if {![dict exists [$self kept] $oid]} return
        dict unset Quotes $oid
        if {[catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
                [$client account_id] $QUOTES $oid]]} err]} {
            jlog warn "message: a reply's quote was not dropped from the store: $err"
        }
    }

    # Those whose reply is gone, or has gone out, or answers what is no more.
    method tidy {} {
        if {![dict size [$self kept]]} return
        dict for {oid v} $Quotes {
            set row [$store rowByOwnId [lindex $v 0] $oid]
            if {$row eq ""} {
                # Its private chat may have moved (pmchats move).
                if {[llength [$store pendingChatsOf $oid]]} continue
            } elseif {[dict get $row raw_xml] eq "" && ![string is true -strict [dict get $row retracted]]
                    && [$self QuotedRow [lindex $v 0] $row] ne ""} continue
            $self drop $oid
        }
    }

    # The message the reply $row answers, "" when it is here no more or was
    # taken back.
    method QuotedRow {chatJid row} {
        set ts [$store resolveReply $chatJid [dict get $row reply_id] [dict get $row reply_to]]
        if {$ts eq ""} { return "" }
        set target [$store rowAt $chatJid $ts]
        if {$target eq "" || [string is true -strict [dict get $target retracted]]} { return "" }
        return $target
    }

    # That quote for the row $row as it goes out again under $encMode, or "".
    # In the clear only when the message it answers is here and was in the
    # clear itself: an encrypted one's words go nowhere without.
    method quote {chatJid row encMode} {
        set quote [lindex [dict getdef [$self kept] [dict get $row own_id] {}] 1]
        if {$quote eq ""} { set quote [QuoteOf [dict get $row raw_xml]] }
        if {$quote eq ""} { return "" }
        set target [$self QuotedRow $chatJid $row]
        if {$target eq "" || $encMode eq "" && [dict get $target encryption] ne ""} { return "" }
        return $quote
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_replies { namespace path [list ::tacky_message {*}[namespace path]] }
