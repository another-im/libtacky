# The message store's words of SQL: the columns a row dict carries, the
# conditions several statements share, and the calls that run a statement in
# the caller's frame. Procs of the type's namespace: a method of
# tacky_messagestore calls them bare, a part by its `namespace path`.

namespace eval ::tacky_messagestore {

    # The columns a row dict carries, in this order; `COLS` in a statement
    # is their list. A row's key in the table is (chat_jid, timestamp), and
    # the stamp may move (BumpTs, ConfirmPending, relocate); its identity is
    # `id`, given at insert and kept by every move, since each is an UPDATE.
    # A new column goes at the end (RowDicts' callers go by the order), and
    # into store/backup.tcl's RowColumns if a backup and another device of
    # ours are to have it.
    proc Cols {} {
        return {timestamp chat_jid from_jid from_resource body server_id own_id
                origin_id occupant_id edited_ts retracted reply_id reply_to raw_xml
                kind server_status remote_status encryption sender_fp fail_reason
                mentions_me attachments call forward thread thread_parent media mentions
                invite invite_room invite_id invite_state omemo_profiles omemo_left_out
                unreadable unreadable_run notice location sticker sticker_pack
                sticker_pack_uri fail_text silent attach_to attached_ts attach
                poll contact spans link_metadata quick eph_ttl eph_expires
                moderated_by retract_reason reply_fallback id transferred_from
                spoiler spoiler_hint unread_again}
    }
    # What a new row is given of them, and an opened one. A column in none of
    # the lists below is a text: the message dict's, "" when it has none
    # (MessageRow), stored with the row, and written anew when a sealed row is
    # opened (sealedOpened). Each list is the answer to a question to ask of a
    # new column; one may be in several. (test_store_plans.tcl holds the
    # schema against them, but for Kept, which only its reader can judge.)
    #
    # Is it what the row is found by? The statements name these themselves.
    variable Key {timestamp chat_jid id}
    # Does no message bring it? The schema's default stands until something
    # else writes it.
    variable Later {edited_ts kind remote_status unreadable_run transferred_from unread_again}
    # Is it stored and in no row dict?
    variable Hidden {wire_id unreadable_live}
    # Does MessageRow make it: a number, or of more than the one field?
    variable Made {mentions_me invite_room invite_id sticker silent attached_ts eph_ttl eph_expires
        reply_fallback spoiler retracted moderated_by retract_reason unreadable_live}
    # Is it to outlive the opening of a sealed row: whose the row is, what
    # the archive or a moderator said of it? One forgotten here is lost then.
    variable Kept {from_jid from_resource server_id server_status wire_id
        retracted moderated_by retract_reason unreadable_live}
    # Is it written then only where the row has none?
    variable Filled {own_id origin_id occupant_id}

    # Of $columns, those in none of $lists.
    proc Without {columns args} {
        set out [concat {*}$args]
        lmap c $columns { if {$c in $out} continue; set c }
    }
    proc Stored {} [list return [concat [Without [Cols] $Key $Later] $Hidden]]
    proc Texts {} [list return [Without [Stored] $Made]]
    proc OpenedSql {} {
        variable Kept
        variable Filled
        join [lmap c [Without [Stored] $Kept] {
            if {$c in $Filled} { string cat "$c = CASE WHEN $c = '' THEN \$$c ELSE $c END" } else { string cat "$c = \$$c" }
        }] ", "
    }

    # Before and after every stamp: a side no hole bounds.
    variable MIN_TS -9223372036854775807
    variable MAX_TS 9223372036854775807

    # A statement's text with its words put in, made once: the texts are
    # the source's own, some hundreds. The words:
    #   COLS                      a row dict's columns
    #   STORED, STORED_VALUES     what a new message's row is given, from
    #                             variables of the columns' names
    #   OPENED                    the SET of a sealed row opened, likewise
    #   IN_SCOPE                  in the thread `$thread` (ScopeSql)
    #   UNREAD, UNREAD(m)         counts as unread but for the read points
    #                             (Unread), of chat_message or an alias
    #   UNREAD_COLUMNS            the columns that says it by
    #   THREAD_READ, ..(m)        not read by its thread alone (ThreadReadSql)
    #   WITH EACH_CHAT            `chats(jid)`, the account's chats (EachChat)
    variable SqlMade {}
    proc Sql {text} {
        variable SqlMade
        if {![dict exists $SqlMade $text]} {
            set words [list COLS [join [Cols] ", "] OPENED [OpenedSql] \
                STORED_VALUES \$[join [Stored] ", \$"] STORED [join [Stored] ", "] \
                IN_SCOPE [ScopeSql] EACH_CHAT [EachChat] \
                UNREAD_COLUMNS [join [dict keys [Unread]] ", "]]
            foreach {mark alias} {(m) m (new) new {} chat_message} {
                lappend words UNREAD$mark [UnreadSql $alias] THREAD_READ$mark [ThreadReadSql $alias]
            }
            dict set SqlMade $text [string map $words $text]
        }
        dict get $SqlMade $text
    }

    # What makes a row of chat_message count as unread, the read points
    # aside: column -> value. To the letter the condition of the index
    # chat_message_unread (storage.tcl), or a count walks the chat.
    proc Unread {} {
        return {kind 'message' attached_ts 0 call '' own_id '' retracted 0 unreadable '' notice '' transferred_from 0}
    }
    proc UnreadSql {alias} {
        join [lmap {column value} [Unread] { string cat "$alias.$column = $value" }] " AND "
    }

    # The SQL condition that the row `alias` is not covered by its thread's
    # own read point (markThreadRead): module_state thread_read, keyed by
    # the chat and the thread ("" for the rows in no thread) on a newline,
    # the stamp read up to its value.
    proc ThreadReadSql {alias} {
        return "NOT EXISTS (SELECT 1 FROM module_state s\
            WHERE s.account_id = $alias.account_id AND s.module = 'thread_read'\
            AND s.key = $alias.chat_jid || char(10) || $alias.thread\
            AND $alias.timestamp <= CAST(CAST(s.value AS TEXT) AS INTEGER))"
    }

    # `chats(jid)`, after WITH: the account's chats, one step down the
    # primary key each, a NULL last. What is asked of each chat is then read
    # from the chat's own end of an index: a DISTINCT or GROUP BY over the
    # account reads its every row.
    proc EachChat {} {
        return {RECURSIVE chats(jid) AS (
            SELECT MIN(chat_jid) FROM chat_message WHERE account_id=$account
            UNION ALL
            SELECT (SELECT MIN(chat_jid) FROM chat_message
                    WHERE account_id=$account AND chat_jid > chats.jid)
                FROM chats WHERE chats.jid IS NOT NULL)}
    }

    # `IN_SCOPE` in a statement: whether a row of chat_message is in the
    # XEP-0201 scope `$thread` (ThreadScope): every row when it is unset,
    # one thread's rows for an id, and for "" the chat's timeline -- the
    # rows in no thread and those in a thread that has no root here, whose
    # id names no message of the chat (Rooted). Such a thread has no row on
    # the timeline to open it from, so its rows would be drawn nowhere at
    # all: Cheogram puts every reply it sends in a room in a thread of a new
    # id (its quoteMessage), and those replies vanished from the timeline
    # while the chat list, which takes the chat's newest row, showed them.
    # The scope "\x01general" (message.tcl GENERAL; no XML can carry it
    # for a thread id) is the rows in no thread alone, rooted threads' or
    # not: a threaded view's General (since 1.4.0, `-general 1`).
    proc ScopeSql {} {
        return "(\$thread IS NULL OR thread = \$thread\
            OR (\$thread = '' AND NOT [Rooted chat_message])\
            OR (\$thread = (char(1) || 'general') AND thread = ''))"
    }

    # The SQL condition that the thread of the row `alias` is rooted in its
    # chat: its id is the stanza-id, origin-id or own id of a message there
    # (the root `threads` names). One EXISTS per id, each implying its
    # partial index's condition.
    proc Rooted {alias} {
        set terms {}
        foreach col {server_id origin_id own_id} {
            lappend terms "EXISTS (SELECT 1 FROM chat_message r\
                WHERE r.account_id = $alias.account_id AND r.chat_jid = $alias.chat_jid\
                AND r.kind = 'message' AND r.$col != '' AND r.$col = $alias.thread)"
        }
        return "($alias.thread != '' AND ([join $terms { OR }]))"
    }

    # A value history bound as an integer: the number, with an integer rep.
    proc Int {v} { expr {int($v)} }

    # The rows of a `SELECT COLS ...` as dicts in column order. The statement
    # binds the caller's variables, as every helper here does.
    proc Rows {db sql} {
        set vals [uplevel 1 [list $db eval [Sql $sql]]]
        RowDicts $vals
    }

    # Rows of a statement that names its index (Hinted).
    proc HintedRows {db sql} {
        RowDicts [uplevel 1 [list Hinted eval $db [Sql $sql]]]
    }

    # The dicts are made in one `dict create` that names every column,
    # written from Cols: a set at a time cost a third more, on every row of
    # every page.
    proc RowDicts {vals} [string cat "set rows {}\nforeach [list [Cols]] \$vals {\n    lappend rows \[dict create" \
        {*}[lmap c [Cols] { string cat " $c \$$c" }] "\]\n}\nreturn \$rows"]

    # The first column of the first row, or "" when there is none (or it is
    # NULL): what an aggregate over nothing and a missing row both answer.
    proc One {db sql} {
        uplevel 1 [list $db onecolumn [Sql $sql]]
    }

    # $db eval (or onecolumn, $how) of a statement naming its index (INDEXED
    # BY, for a count read off the index alone), in the caller's frame; a
    # store without that index (one an outside tool rebuilt: every open
    # makes them, storage.tcl SWEEP_INDEX) gets the statement without the
    # hint and the planner's choice rather than an error that took the whole
    # chat list with it. Likewise an index of that
    # name the statement cannot use ("no query solution"): one whose
    # partial WHERE another build wrote otherwise.
    proc Hinted {how db sql args} {
        set rc [catch {uplevel 1 [list $db $how $sql {*}$args]} out opts]
        if {$rc != 1 || !([string match "no such index:*" $out]
                          || [string match "no query solution*" $out])} {
            # catch's options say -level 0, which would not leave Hinted.
            dict incr opts -level
            return -options $opts $out
        }
        jlog warn "messagestore: $out; the statement runs without its index"
        regsub -all {\mINDEXED BY \w+} $sql {} sql
        uplevel 1 [list $db $how $sql {*}$args]
    }

    # Whether a statement has a row: it stops at the first.
    proc Exists {db sql} {
        uplevel 1 [list $db exists $sql]
    }
}

# The start of a part's type: `store_part ?-option ...?`, its first line. It
# is made by the facade with the facade (-ms, for what other parts answer),
# the sqlite3 command of the account's store (-db) and the account's number
# there, each a variable of its methods; the options named are the facade's
# own (Parts, messagestore.tcl).
tacky::type::macro store_part {args} {
    foreach o [list -ms -db -account {*}$args] { option $o -readonly yes }
    foreach v {ms db account} { variable $v }
    constructor args {
        $self configurelist $args
        foreach v {ms db account} { set $v $options(-$v) }
    }
}
