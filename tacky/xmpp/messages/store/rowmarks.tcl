# One fact of a row set at its stamp, and nothing else of it.

tacky::type tacky_messagestore_rowmarks {
    store_part

    # Our own media row's caption and album sources still to send
    # (message.tcl SendAttachTail): a Tcl dict, "" for none.
    method setAttach {chatJid ts attach} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET attach=$attach WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts}
    }

    # The XEP-0511 previews of our own row at $ts (sending.tcl
    # LinkReady: fetched after the row was stored).
    method setLinkMetadata {chatJid ts value} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET link_metadata=$value
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}
        return
    }

    method setRawXml {chatJid ownId rawXml} {
        $db eval {UPDATE chat_message SET raw_xml=$rawXml
            WHERE account_id=$account AND chat_jid=$chatJid AND own_id != '' AND own_id=+$ownId}
        return
    }

    method setEncryption {chatJid ts encryption} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET encryption=$encryption
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}
        return
    }

    # Whose key signed the row, known after it was stored (message.tcl
    # SetSigner).
    method setSenderFp {chatJid ts fp} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET sender_fp=$fp
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}
        return
    }

    # The one-to-one OMEMO rows since $since (seconds) that $jid wrote under
    # the key $fp, in its chat, or where $own in any, marked as from a device
    # its owner's list does not name (`claimed:`, message.tcl
    # SenderUntrusted): the marks `lift`ed, or as they are (`show`): {chat
    # stamp ...}.
    method unlistedLines {how jid fp own since} {
        set since [expr {$since * 1000000}]
        set a claimed:$fp
        set b $a+
        set lift [expr {$how eq "lift"}]
        if {$own} {
            return [$db eval [Sql {WITH EACH_CHAT
                UPDATE chat_message SET sender_fp=CASE WHEN $lift THEN $fp ELSE sender_fp END
                WHERE rowid IN (SELECT m.rowid FROM chats CROSS JOIN chat_message m
                    WHERE m.account_id=$account AND m.chat_jid=chats.jid AND m.timestamp >= $since
                      AND m.own_id != '' AND m.encryption='omemo' AND m.sender_fp IN ($a, $b)
                      AND chats.jid NOT GLOB '*[?/]*')
                RETURNING chat_jid, timestamp}]]
        }
        $db eval {UPDATE chat_message SET sender_fp=CASE WHEN $lift THEN $fp ELSE sender_fp END
            WHERE account_id=$account AND chat_jid=$jid AND timestamp >= $since
              AND encryption='omemo' AND sender_fp IN ($a, $b) RETURNING chat_jid, timestamp}
    }

    # The OMEMO versions a row of ours went out in, as its stanza was built
    # again (a retry, an upload that finished): `v2`, `legacy`, both, or ""
    # for none.
    method setOmemoProfiles {chatJid ts profiles} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET omemo_profiles=$profiles
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}
        return
    }

    # The room members a row of ours left out (omemo.tcl last_left_out), as
    # its stanza was built again: bare JIDs, {} for no one.
    method setOmemoLeftOut {chatJid ts leftOut} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET omemo_left_out=$leftOut
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}
        return
    }
}
namespace eval ::tacky_messagestore_rowmarks { namespace path [list ::tacky_messagestore {*}[namespace path]] }
