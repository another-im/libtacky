# Polls as they are kept.
#
# A poll's votes are its reactions (message_reaction), read when the
# poll is (poll_view over reactionSets); what changes on the poll itself
# (its close, the creator's answer, a close's check) is its column.

tacky::type tacky_messagestore_pollrows {
    store_part

    # Replace the poll column of the row at $ts ("" makes the row words).
    method setPoll {chatJid ts poll} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET poll=$poll WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts}
    }

    # The chat's rows that carry a poll or a poll's close: {ts poll ...},
    # oldest first (the chat_message_poll index).
    method pollRows {chatJid} {
        $db eval {SELECT timestamp, poll FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND poll != '' ORDER BY timestamp}
    }

    # Whether the row at $ts carries a poll (or a poll's close).
    method isPoll {chatJid ts} {
        set ts [Int $ts]
        Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts AND poll != ''}
    }
}
namespace eval ::tacky_messagestore_pollrows { namespace path [list ::tacky_messagestore {*}[namespace path]] }
