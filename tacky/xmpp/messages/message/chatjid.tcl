# What a chat's address says (chat_jid, message.tcl's head): a room's chat, a
# private chat in one or a person's, and who an author is in each.

proc IsMucChatJid {chatJid} {
    expr {[string match {*\?join} $chatJid] || [string match */* $chatJid]}
}

# A room's groupchat (`room@muc?join`) alone, not a PM: what the room itself
# stamps and moderates. A PM's partner never sees the room's archive id and
# retracts its own messages, as a 1:1 peer does.
proc IsRoomChatJid {chatJid} {
    string match {*\?join} $chatJid
}

# Author identity within a chat: full `room/nick` for MUC chats (resource
# is the participant's stable nick), bare JID for 1:1 (resource is an
# ephemeral client tag with no identity meaning). chat_jid shapes:
# `room@muc?join` (groupchat) and `room@muc/nick` (PM) are MUC; anything
# else is 1:1.
proc NormalizeAuthorJid {chatJid fromJid} {
    if {[IsMucChatJid $chatJid]} {
        return $fromJid
    }
    return [jid bare $fromJid]
}

# The author a reply quotes (messagestore RowToDict's reply_author_jid), as
# NormalizeAuthorJid has it, or "" when there is none to tell: the reply's
# to= is a SHOULD (XEP-0461) and arrives missing, or is the peer's attribute
# stored as sent and no JID, and a quoted row the store lacks has no from_jid
# to fall back on. Reading a row back never fails over it, which would fail
# every history page and chat-list update that row is on.
proc ReplyAuthorJid {chatJid jid} {
    if {$jid eq "" || [catch {NormalizeAuthorJid $chatJid $jid} author]} { return "" }
    return $author
}

# Resource component for 1:1 senders (the ephemeral client tag — useful
# for debug / per-resource features). Empty for MUC, where the resource
# is the nick and lives in from_jid.
proc SplitFromResource {chatJid fromJid} {
    if {[IsMucChatJid $chatJid]} {
        return ""
    }
    return [jid resource $fromJid]
}
