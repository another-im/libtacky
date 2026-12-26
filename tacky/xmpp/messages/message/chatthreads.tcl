if 0 {
    tacky_message_chatthreads - a chat's XEP-0201 threads as the host lists
    them: the message module's part `chatthreads`.

    A thread is opened from a message, and its id is the id a XEP-0461 reply
    to that message would name (reply::pick_id: the stanza-id in a room, the
    origin-id in a 1:1). So every client finds the root by an id it resolves
    already, and nothing marks the root after the fact.

    The face:
      touched CHAT                   what `threads` answers for the chat moved
      titled CHAT THREAD TS TITLE    a title a message of the thread carried
      inserted -jid CHAT -threaded B   rows stored (messagestore:<Inserted>)
    and of the API threads and thread_id.

    <Threads> (since 1.4.0) is told once a chat for a burst, at idle, when a
    row was stored in one of its threads (a catch-up's too), a title learnt, a
    thread read (mark_own_read -thread), or the read point of a chat with
    threads moved.
}

tacky::type tacky_message_chatthreads {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store
    # chat -> the idle timer that will tell it.
    variable Due {}

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    destructor {
        foreach id [dict values $Due] { catch {tacky::clock after cancel $id} }
    }

    # === What the host asks ===

    # threads -chat $jid ?-general 0|1? ?-light 0|1?
    # Newest activity first: a list of dicts {thread parent count first_ts
    # last_ts root_ts ?root? ?last? ..}. `root` is the message the thread was
    # opened from, when it is stored here; a thread another client started
    # under an id of its own, or whose root is not in the cache, has root_ts 0
    # and no root. `last` is its newest row.
    # -light 1: the counts alone, for a timeline's footers; a root, a newest
    # row and a title are reads for every thread of the chat.
    method threads {args} {
        set opts [dict merge {-general 0 -light 0} $args]
        set chatJid [dict get $opts -chat]
        set general [string is true -strict [dict get $opts -general]]
        if {[string is true -strict [dict get $opts -light]]} {
            # Not read, so not told: 0 and "" would say read and untitled.
            return [lmap thread [$store threads $chatJid $general 1] {
                dict set thread root_ts 0
                dict remove $thread unread title
            }]
        }
        set threads [$store threads $chatJid $general]
        # Each one's root and newest row, dressed together.
        set rows [$self Rows $chatJid [concat {*}[lmap thread $threads {
            list [dict get $thread root_ts] [dict get $thread last_ts]
        }]]]
        lmap thread $threads {
            foreach {key at} {root root_ts last last_ts} {
                set ts [dict get $thread $at]
                if {[dict exists $rows $ts]} { dict set thread $key [dict get $rows $ts] }
            }
            if {[dict get $thread root_ts] eq ""} { dict set thread root_ts 0 }
            set thread
        }
    }

    # The rows at $stamps ("" is none): ts -> message dict.
    method Rows {chatJid stamps} {
        set rows {}
        foreach row [$store get ids $chatJid [lsort -unique [lsearch -all -inline -not -exact $stamps ""]]] {
            if {$row ne ""} { dict set rows [dict get $row timestamp] $row }
        }
        return $rows
    }

    # thread_id -chat $chatJid -id $id
    # The thread a client opens from the message: {thread T parent P}. P is
    # the thread the message is itself in, "" on the timeline, so a thread
    # opened inside a thread says where it branched from. T is "" for a
    # message with no id yet, which cannot anchor a thread: a send not yet
    # confirmed, or in a room one a stream management ack confirmed before the
    # room's reflection brought its stanza-id (the reflection tells
    # <Confirmed> again with it).
    method thread_id {args} {
        set args [$message RowArgs $args]
        set chatJid [dict get $args -chat]
        set row [$message MessageRowAt $chatJid [dict get $args -timestamp]]
        if {$row eq ""} { return {thread "" parent ""} }
        dict create thread [reply::pick_id [IsRoomChatJid $chatJid] \
            {*}[lmap key {server_id origin_id own_id} { dict get $row $key }]] \
            parent [dict getdef $row thread ""]
    }

    # === That they moved ===

    method touched {chatJid} {
        if {[dict exists $Due $chatJid]} return
        dict set Due $chatJid [tacky::clock after idle [mymethod Tell $chatJid]]
    }

    method Tell {chatJid} {
        dict unset Due $chatJid
        $client emit message <Threads> -jid $chatJid
    }

    method inserted {args} {
        if {[dict getdef $args -threaded 0]} { $self touched [dict get $args -jid] }
    }

    # The <subject/> beside a <thread/> (XEP-0045 section 8.1): of a message,
    # or of a room's message with a subject alone, which names the thread and
    # leaves the room's subject as it was (muc). The thread's title, unless a
    # newer one is kept.
    method titled {chatJid thread ts title} {
        if {$thread eq "" || [string trim $title] eq ""} return
        if {[catch {$store setThreadTitle $chatJid $thread $ts $title} moved]} {
            jlog warn "thread title of $chatJid not kept: $moved"
            return
        }
        if {$moved} { $self touched $chatJid }
    }
}
# The message module's own procs by their bare names.
namespace eval ::tacky_message_chatthreads { namespace path [list ::tacky_message {*}[namespace path]] }
