# Holes: where history may be missing between the rows held (the head of
# messagestore.tcl says what a hole is), and what the archive walk asks of
# them: one placed, taken away once a page proved the rows on either side to
# meet, or looked for.

tacky::type tacky_messagestore_holes {
    store_part -client

    # Bounds of the gap immediately $direction of $anchor, inclusive of the
    # anchor on its side; holes are found via timestamp > lo AND timestamp < hi.
    # A citizen (kind='message' with a server_id) bounds the far side; with
    # none, the gap runs to the end of time.
    proc GapBounds {db account jid direction anchor} {
        switch -- $direction {
            older {
                set bound [One $db {SELECT MAX(timestamp) FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid
                      AND kind='message' AND server_id != '' AND timestamp < $anchor}]
                if {$bound eq ""} { set bound $::tacky_messagestore::MIN_TS }
                return [list $bound $anchor]
            }
            newer {
                set bound [One $db {SELECT MIN(timestamp) FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid
                      AND kind='message' AND server_id != '' AND timestamp > $anchor}]
                if {$bound eq ""} { set bound $::tacky_messagestore::MAX_TS }
                return [list $anchor $bound]
            }
            default { error "direction must be older or newer, got: $direction" }
        }
    }

    # Insert a hole in the gap immediately $direction of $anchorTs.
    # direction is `older` | `newer`. At most one per gap; landing outside the
    # gap (a packed run of stamps) means there is no gap to mark. 1 when the
    # gap is marked now, 0 when there was no room.
    method "hole add" {jid direction anchorTs} {
        # No chat, no gap in it (NeedChat).
        if {$jid eq ""} { return 0 }
        set anchor [Int $anchorTs]
        $db transaction {
            lassign [GapBounds $db $account $jid $direction $anchor] lo hi
            if {[Exists $db {SELECT 1 FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid AND kind='hole'
                      AND timestamp > $lo AND timestamp < $hi LIMIT 1}]} {
                return 1
            }
            set step [expr {$direction eq "older" ? -1 : 1}]
            set ts [BumpTs $db $account $jid [expr {$anchor + $step}] $step]
            # Landing outside the gap would mark a gap that is not there;
            # nowhere to land means the two citizens came out of one
            # contiguous batch.
            if {$ts <= $lo || $ts >= $hi} { return 0 }
            $db eval {INSERT INTO chat_message(account_id, timestamp, chat_jid, kind)
                VALUES ($account, $ts, $jid, 'hole')}
        }
        $self HolesMoved [list $jid]
        return 1
    }

    # Remove any hole(s) in the gap immediately $direction of $anchorTs.
    method "hole remove" {jid direction anchorTs} {
        set anchor [Int $anchorTs]
        $db transaction {
            lassign [GapBounds $db $account $jid $direction $anchor] lo hi
            $db eval {DELETE FROM chat_message WHERE account_id=$account AND chat_jid=$jid
                AND kind='hole' AND timestamp > $lo AND timestamp < $hi}
            if {[$db changes]} { $self HolesMoved [list $jid] }
        }
        return
    }

    # Delete holes strictly between $loTs and $hiTs (post-MAM sweep).
    method "hole removeBetween" {jid loTs hiTs} {
        set lo [Int $loTs]
        set hi [Int $hiTs]
        $db eval {DELETE FROM chat_message WHERE account_id=$account AND chat_jid=$jid
            AND kind='hole' AND timestamp > $lo AND timestamp < $hi}
        if {[$db changes]} { $self HolesMoved [list $jid] }
        return
    }

    # `hole removeBetween $jid $loTs <the end of time>` for every 1:1 chat
    # (no `?join`) newestArchived names -- one with a row the archive gave,
    # or an unreadable one it counted -- in one statement over the holes'
    # own index (message.tcl SettleCatchup's sweep of a complete forward
    # run): the account's holes, each chat's archived row asked by the key.
    method "hole removeAboveArchived" {loTs} {
        set lo [Int $loTs]
        set chats [Hinted eval $db {DELETE FROM chat_message WHERE rowid IN (
            SELECT h.rowid FROM chat_message h INDEXED BY chat_message_hole
            WHERE h.account_id=$account AND h.kind='hole'
              AND h.timestamp > $lo AND h.timestamp < 9223372036854775807
              AND substr(h.chat_jid, -5) != '?join'
              AND (EXISTS (SELECT 1 FROM chat_message m WHERE m.account_id=$account
                        AND m.chat_jid=h.chat_jid AND m.kind='message' AND m.server_id != '')
                   OR EXISTS (SELECT 1 FROM chat_unreadable_msg u WHERE u.account_id=$account
                        AND u.chat_jid=h.chat_jid AND u.server_id != '')))
            RETURNING chat_jid}]
        $self HolesMoved [lsort -unique $chats]
        return
    }

    # The holes of these chats are others now: a chat's count of the unread
    # may be whole, or no more (unreadMore; chatlist listens).
    method HolesMoved {chats} {
        if {[llength $chats] && $options(-client) ne ""} {
            $options(-client) bus publish messagestore:<Holes> -jids $chats
        }
    }

    # Whether $jid holds a citizen strictly between $loTs and $hiTs.
    method citizenBetween {jid loTs hiTs} {
        set lo [Int $loTs]
        set hi [Int $hiTs]
        Exists $db {SELECT 1 FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND kind='message'
              AND server_id != '' AND timestamp > $lo AND timestamp < $hi LIMIT 1}
    }

    # The stamp of $jid's newest message under a hole that no archived one
    # stands above (the archive past it is unknown), else "". It may have no
    # archive id (a server that names none on what it delivers).
    # Read on every open of a chat, so from the chat's newest hole down
    # (the hole index) rather than over the chat's rows: none, or an
    # archived row above the newest, means no hole stands above them.
    method "hole above" {jid} {
        set hole [One $db {SELECT MAX(timestamp) FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND kind='hole'}]
        if {$hole eq ""} { return "" }
        if {[Exists $db {SELECT 1 FROM chat_message
                WHERE account_id=$account AND chat_jid=$jid AND timestamp > $hole
                  AND kind='message' AND server_id != '' LIMIT 1}]} { return "" }
        set top [One $db {SELECT timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND timestamp < $hole
              AND kind='message'
            ORDER BY timestamp DESC LIMIT 1}]
        return $top
    }

    # Tests-only: ordered list of hole timestamps.
    method "hole list" {jid} {
        $db eval {SELECT timestamp FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='hole' ORDER BY timestamp ASC}
    }
}
namespace eval ::tacky_messagestore_holes { namespace path [list ::tacky_messagestore {*}[namespace path]] }
