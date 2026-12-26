# XEP-0421 Occupant identifiers: a room's word for who an occupant is, on a
# message and as the author a share's hashes are kept under.

# The sender's XEP-0421 <occupant-id/> off a message node, or "": the one key
# message.tcl stores as occupant_id and compares a room's authors by.
proc stanza_occupant_id {msgNode} {
    return [xsearch $msgNode occupant-id -ns urn:xmpp:occupant-id:0 -get @id]
}

# Who a share's advertised hashes are recorded for (hashes.tcl ExpectHashes
# -from, sfs_hash_key): the author as NormalizeAuthorJid has it, except a
# room occupant the room vouches an occupant-id for (XEP-0421; OccupantIdOf,
# a row's occupant_id), which is that id in the room, written
# `occupant-id:ID@room`: a nick is not an identity, and another occupant
# who takes it later must not be judged by the hashes the first one gave,
# nor have its own judged by them. No JID is spelt so (a localpart has no
# ':'), so neither a contact nor a nick can stand for it. A room's
# occupant with none stays room/nick. The real JID behind a nick is not
# used: the occupant list says who holds the nick now, which for a page of
# the archive is not who held it then.
proc HashAuthorKey {chatJid fromJid occupantId} {
    if {$occupantId ne "" && [IsRoomChatJid $chatJid] && [jid valid $fromJid]
            && [jid resource $fromJid] ne ""} {
        return "occupant-id:$occupantId@[jid norm [jid bare $fromJid]]"
    }
    return [NormalizeAuthorJid $chatJid $fromJid]
}
