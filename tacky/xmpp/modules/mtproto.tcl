# tacky_mtproto - Telegram-style secret chats (MTProto 2.0 end-to-end) over a
# gateway, for one account: the XMPP side of tacky::xmpp::mtproto
# (tacky/xmpp/mtproto.tcl, the protocol in Tcl over tacky-crypto's
# primitives), the twin of otr.tcl. The wire is https://ns.another.im/mtproto-e2e/1
# (docs/protocol/mtproto-e2e-1.md, over -0.md's iqs): every relay stanza is an iq between this
# device's full JID and the entity that serves the contact (the gateway),
# so nothing of a secret chat enters an archive, a carbon or an offline
# store; the gateway is a courier of DH halves and ciphertext and never holds
# a key. libtacky names no gateway: the contact is a transport's user
# (roster transportUser) whose caps, or whose domain's disco#info, carry the
# feature.
#
# A secret chat is a chat of its own beside the contact's ordinary one: its
# chat JID is a bare JID of its own at the gateway, <peer>+e2e-<chat_id>@D
# (Telegram's int32 chat id; version 0's <peer>@D/e2e-<chat_id> is renamed
# by storage.tcl MigrateMtprotoJids), its chat-list row `kind mtproto` with
# `peer` the contact.
# One device owns it (Telegram's own rule): the device that sent the request
# or whose accept won. It is this device's alone: the key, the counters and
# the rows live in the account's store (the main tier), the rows never in a
# backup, the chat sync, the search index or a notification's text (the
# rules OTR's chats keep, through `client privateChat`).
#
# Public API (wire methods; schema module `mtproto`):
#   start   -jid BARE          dh-config, the checks, the keypair, <request>;
#                              answers the chat JID (async with -command)
#   accept  -chat JID          a pending offer answered (<accept>)
#   decline -chat JID          a pending offer discarded, its row gone
#   end     -chat JID          <discard delete_history='false'>: ended, rows kept;
#                              any device may end a chat owned elsewhere
#   forget  -chat JID          end with delete_history: the rows archived (deleted,
#                              their files and keys with them, under
#                              preserve_history 0), the key gone, the chat kept ended
#   clear_history -chat JID    FlushHistory both sides
#   set_ttl -chat JID -seconds N   the self-destruct timer, 0 off
#   state   -chat JID          -> MtprotoState
#   fingerprint -chat JID      -> MtprotoKey
#   chats                      -> list of MtprotoChatInfo
#   rekey   -chat JID          (internal) a re-key now
#   pull    -event State -chat JID
#   devices -jid BARE          the contact's online devices with the direct mode
#   verify  -chat JID -verified BOOL   the user compared the key (or takes it back)
# Events: mtproto <Request> -chat -peer -name -date -direct -device, <State>
# -chat -state -reason -owner -key_hash -emoji -ttl -layer -verified -direct,
# <Error> -chat -text,
# <Typing> -chat, <Nudge> -chat -peer, <Screenshot> -chat -ids.
#
# Internal (client.tcl privateChat and its message chain, message.tcl,
# chatlist.tcl, file.tcl, notify.tcl, backup.tcl):
#   isChat JID              1 for one of this device's chats (offers too)
#   chats_local             their JIDs
#   entryState JID          {state S owner O ttl T peer BARE}
#   Capable BARE            the contact may have a secret chat (ChatEntry.mtproto_capable)
#   OnMessage STANZA        1 for the gateway's offline nudge (§2.6), claimed
#   claimsArchived NODE     1 for an archived nudge
#   Send / SendFile / Resend / Retract / Displayed / ChatState / RefuseWrite
#   FetchFile URL CMD / OpenFile PART KEY IV SIZE   (file.tcl, mtproto: urls)
#   OnSetting KEY VALUE     mtproto_enabled
#
# Storage (tacky/core/storage.tcl): mtproto_chat, one row per chat with the
# engine's state dict and this module's bookkeeping as one blob, replaced
# whole on every change (op_mtproto_chat_put/delete); mtproto_file, the
# reference, key and iv of every file a message brought or we sent
# (op_mtproto_file_put), keyed by Telegram's file id.
#
# Rules kept:
#   1. Nothing of a secret chat is sent in clear: what Telegram's secret
#      chats cannot carry (an edit, a reaction, a forward, an album, a
#      location) is refused {MTPROTO REFUSED <what>}; a send to a chat that
#      is not ready, or not ours, stores its row failed (fail_reason mtproto).
#   2. Only the owner sends, reads and accepts; an iq from the gateway for a
#      chat this device does not hold is answered not-acceptable <not-owner/>.
#      Every iq must come from <peer>+e2e-<n>@D of a transport's user.
#   3. An offer is a pending row the user accepts or declines; offers are
#      bounded (3 per contact, 32 in all, the oldest dropped here only).
#   4. A gateway delivery (<message>, <service>) is answered only after the
#      engine's state and the rows it made are committed in one transaction;
#      its `seq` deduplicates a redelivery.
#   5. With the installation setting mtproto_enabled at 0 the feature is not
#      advertised, start/accept are refused {MTPROTO REFUSED disabled} and
#      the gateway's iqs are answered service-unavailable.
#   6. One iq in flight per chat (Enqueue/Pump): the gateway gets a chat's
#      messages in the order the engine numbered them. A refused <send>
#      fails its row; a retry sends the same random_id and data (Resend).
#   7. A message the engine seals again for the peer's Resend goes out with
#      its <file/> again, so the gateway uploads it anew (SendAll); a re-key
#      of ours unanswered for REKEY_TIMEOUT is aborted (RekeyTimeout).
#   8. Incoming files are fetched only when the user opens them (file.tcl,
#      `mtproto:` urls), the key's fingerprint checked first, opened as they
#      land (AES-256-IGE, in memory) and kept at rest as any OMEMO file is
#      (file.tcl): by default sealed again under AES-256-GCM with a key of
#      their own in the store's attachment_key, so a locked store is an
#      unreadable file; plaintext only under keep_attachments_decrypted.
#      No plaintext is written on the way.
#   9. Not in the browser build (client.tcl InitModules): its store does not
#      outlive a reload, and a chat's key and counters must.
#  10. No row of a chat is ever deleted here:
#      a timer's end, the peer's DeleteMessages and our retract retract the
#      row, what it said kept as its history (messagestore applyRetractAt,
#      RetractByRid); the peer's FlushHistory, a history deleted with the
#      chat, clear_history and forget clear the chat as `message
#      clear_history` does, its rows moved to the message archive
#      (messagestore clearChat, ArchiveAll). The peer is still sent what
#      Telegram's protocol says, and its app deletes as Telegram's do.
#  11. The direct mode (https://ns.another.im/mtproto-direct/0, docs/protocol/
#      mtproto-direct-0.md, experimental, since 1.2.0): the same engine and
#      rows between two XMPP devices, no gateway. The chat JID is local,
#      <peer bare>/mtproto-<C>, and the chat's `device` is the peer's full
#      JID, which every iq of the chat goes to and the only sender taken;
#      the DH group is fixed (Telegram's prime, g 3). A message the peer's
#      device did not take (offline, no answer) stays at the head of its
#      queue, its row pending, and goes again when the device is online
#      (Stalled, OnPresence, OnReady, Tick). Files are refused there.
#  12. Verification is the user's: `verify` marks a chat's key compared
#      (both modes), nothing is trusted by itself.

namespace eval ::tacky::xmpp::client::mtproto {
    variable NS https://ns.another.im/mtproto-e2e/1
    # Version 0's, for its nudges still in an archive (NoticeChat).
    variable NS0 https://ns.another.im/mtproto-e2e/0
    variable NS_DISCO_INFO http://jabber.org/protocol/disco#info
    variable NS_STANZAS urn:ietf:params:xml:ns:xmpp-stanzas
    # The notification text of a secret chat's message (notify.tcl).
    variable PREVIEW "Secret message"
    variable REQUESTS_PER_PEER 3
    variable REQUESTS_MAX 32
    # The engine's timers (gap, re-key by age) run this often while connected.
    variable TICK_MS 60000
    # A re-key of ours unanswered this long (seconds) is aborted (RekeyTimeout).
    variable REKEY_TIMEOUT 86400
    # How many messages' bookkeeping (date, TTL) a chat keeps, oldest first out.
    variable MSGS_MAX 2048
    # The furthest a gateway's item seq may jump past the last one taken:
    # one far beyond it would make every later real item a "duplicate",
    # answered and dropped.
    variable SEQ_JUMP_MAX 1048576
    # How far behind the last one taken a gateway's item seq may fall and
    # still be a redelivery (an answer of ours that was lost): one further
    # back is a gateway whose counter started again (a restored store), and
    # is taken rather than answered and dropped.
    variable SEQ_RESET_GAP 256
    # The TTL values Telegram offers (seconds); any other non-negative value is
    # taken too.
    variable TTLS {0 5 10 30 60 3600 86400 604800}
    variable CHUNK 65536
    # The direct mode (rule 11): its namespace, its fixed DH group
    # (Telegram's known good 2048-bit prime, core.telegram.org/api/
    # end-to-end "Security guidelines", g 3), how far a <message>'s date
    # may be from our clock before ours is taken, and the errors that
    # mean "the peer's device did not take it, ask again later".
    variable NS_DIRECT https://ns.another.im/mtproto-direct/0
    variable DIRECT_P [binary decode hex [string cat \
        C71CAEB9C6B1C9048E6C522F70F13F73980D40238E3E21C14934D037563D930F \
        48198A0AA7C14058229493D22530F4DBFA336F6E0AC925139543AED44CCE7C37 \
        20FD51F69458705AC68CD4FE6B6B13ABDC9746512969328454F18FAF8C595F64 \
        2477FE96BB2A941D5BCD1D4AC8CC49880708FA9B378E3C4F3A9060BEE67CF9A4 \
        A4A695811051907E162753B56B0F6B410DBA74D8A84B2A14B3144E0EF1284754 \
        FD17ED950D5965B4B9DD46582DB1178D169C6BC465B0D6FF9CA3928FEF5B9AE4 \
        E418FC15E83EBEA0F87FA9FF5EED70050DED2849F47BF959D956850CE929851F \
        0D8115F635B105EE2E4E15D04B2454BF6F4FADF034B10403119CD8E3B92FCC5B]]
    variable DIRECT_G 3
    variable DIRECT_SKEW 86400
    variable DIRECT_HOLD {service-unavailable recipient-unavailable
        remote-server-not-found remote-server-timeout}
}

# A random non-negative int64 / int32 as a decimal string.
proc ::tacky::xmpp::client::mtproto::rand64 {} {
    binary scan [::tacky::crypto::random 8] W v
    set v [expr {$v & 0x7fffffffffffffff}]
    expr {$v == 0 ? 1 : $v}
}
proc ::tacky::xmpp::client::mtproto::rand32 {} {
    binary scan [::tacky::crypto::random 4] I v
    set v [expr {$v & 0x7fffffff}]
    expr {$v == 0 ? 1 : $v}
}

# Decimal attribute values, checked: "" for anything else.
proc ::tacky::xmpp::client::mtproto::int {v} {
    if {![regexp {^-?[0-9]{1,20}$} $v]} { return "" }
    set n [expr {$v + 0}]
    if {$n < -(2**63) || $n >= 2**63} { return "" }
    return $n
}

proc ::tacky::xmpp::client::mtproto::b64 {bytes} { binary encode base64 $bytes }
proc ::tacky::xmpp::client::mtproto::unb64 {text} {
    if {[catch {binary decode base64 -strict [string map {"\n" "" "\r" "" " " ""} $text]} b]} {
        return -code error -errorcode {MTPROTO PARSE} "not base64"
    }
    return $b
}

# The engine's answers as dicts: {state data random_id seq_out} of a sealed
# message (send, set_ttl, delete, flush, rekey) and {state items} of
# receive and tick.
proc ::tacky::xmpp::client::mtproto::flat {r} {
    lassign $r st data rid seq
    dict create state $st data $data random_id $rid seq_out $seq
}
proc ::tacky::xmpp::client::mtproto::pair {r} {
    lassign $r st items
    dict create state $st items $items
}

# A body of the engine ({data random_id seq_out service}) as {data
# random_id service}: what goes to the gateway, as <service/> when the
# engine says it is a service message (sendEncryptedService), else <send/>.
proc ::tacky::xmpp::client::mtproto::out_of {item} {
    set rid [dict getdef $item random_id ""]
    if {$rid eq ""} { set rid [rand64] }
    list [dict get $item data] $rid [dict getdef $item service 1]
}

# A file's name from its media dict, for the url and the attachment.
proc ::tacky::xmpp::client::mtproto::media_name {media mime} {
    foreach a [dict getdef $media attributes {}] {
        if {[dict getdef $a _ ""] eq "documentAttributeFilename"} {
            set n [dict getdef $a file_name ""]
            regsub -all {[/\\\u0000-\u001f]} $n _ n
            if {$n ne ""} { return $n }
        }
    }
    set ext [dict getdef {
        image/jpeg .jpg image/png .png image/gif .gif image/webp .webp
        video/mp4 .mp4 video/quicktime .mov audio/ogg .ogg audio/mpeg .mp3
        audio/mp4 .m4a application/x-tgsticker .tgs application/pdf .pdf
    } $mime ""]
    switch -- [dict getdef $media _ ""] {
        decryptedMessageMediaPhoto { return photo.jpg }
        decryptedMessageMediaVideo { return video[expr {$ext eq "" ? ".mp4" : $ext}] }
        decryptedMessageMediaAudio { return audio[expr {$ext eq "" ? ".ogg" : $ext}] }
    }
    return file[expr {$ext eq "" ? ".bin" : $ext}]
}

# An mtproto: url is mtproto:<file id>/<chat tag>/<name>, the tag the first
# 16 hex digits of the chat JID's SHA-1 (chat_tag): two chats' files of one
# Telegram id are two urls, two references, two cached files.
proc ::tacky::xmpp::client::mtproto::chat_tag {jid} {
    package require sha1
    string range [sha1::sha1 [encoding convertto utf-8 $jid]] 0 15
}

# The Telegram file id an mtproto: url names, or "".
proc ::tacky::xmpp::client::mtproto::url_id {url} {
    if {[regexp {^mtproto:(-?[0-9]{1,20})/} $url -> id]} { return $id }
    return ""
}

tacky::type tacky_mtproto {
    option -client -readonly yes

    variable client
    variable store
    variable accountId
    # chat JID -> the chat (see Fresh): this device's chats and offers.
    variable Chats
    # chat JID -> {chat peer owner state} of the gateway's list, owned elsewhere.
    variable Elsewhere
    # gateway domain -> 1|0 whether its disco#info carries the feature.
    variable DomainFeat
    # gateway domain -> 1 while OnIq's disco#info of it is out.
    variable DomainAsking {}
    # gateway domain -> {version g p} of the last dh-config.
    variable DhCache
    # chat JID -> the outbound queue, one iq in flight (Outq / Busy).
    variable Outq
    variable Busy
    # chat JID -> 1 while this device's accept of the offer is in flight
    # (the dh-config, then the <accept>): a second accept is refused and
    # only the answers of the one in flight act.
    variable Accepting
    # chat JID -> the typing word last sent (true/false).
    variable TypingSent
    # chat JID -> 1 for a direct chat whose head message the peer's device
    # did not take: the queue waits for the device (rule 11).
    variable Stalled
    # "chatJid rid" -> the `after` of a TTL expiry.
    variable TtlTimers
    variable TickTimer ""
    variable Live 0
    # 1 while the chats could not be read from the store (LoadChats): the
    # gateway's iqs are answered service-unavailable, which it retries,
    # never <not-owner/>, which would make it discard every chat on
    # Telegram.
    variable LoadFailed 0

    constructor args {
        $self configurelist $args
        package require tacky::xmpp::mtproto
        set client $options(-client)
        set store [$client store]
        set accountId [$client account_id]
        set Chats [dict create]
        set Elsewhere [dict create]
        set DomainFeat [dict create]
        set DhCache [dict create]
        set Outq [dict create]
        set Busy [dict create]
        set Accepting [dict create]
        set TypingSent [dict create]
        set Stalled [dict create]
        set TtlTimers [dict create]
        $self LoadChats
        $client iq handler set $::tacky::xmpp::client::mtproto::NS [mymethod OnIq]
        $client iq handler get $::tacky::xmpp::client::mtproto::NS [mymethod OnIq]
        $client iq handler set $::tacky::xmpp::client::mtproto::NS_DIRECT [mymethod OnDirectIq]
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        # Any burst's commit that failed, a send's or the durable's
        # (client.tcl RolledBack), rolled the chats' counters back too.
        $client bus subscribe $self <RolledBack> [mymethod Reload]
        $client bus subscribe $self presence:<Changed> [mymethod OnPresence]
        if {[$self Enabled]} {
            $client caps addFeature $::tacky::xmpp::client::mtproto::NS
            $client caps addFeature $::tacky::xmpp::client::mtproto::NS_DIRECT
        }
        $self ArmAllTtl
    }

    destructor {
        catch {$client iq unhandler set $::tacky::xmpp::client::mtproto::NS}
        catch {$client iq unhandler get $::tacky::xmpp::client::mtproto::NS}
        catch {$client iq unhandler set $::tacky::xmpp::client::mtproto::NS_DIRECT}
        catch {$client bus unsubscribe $self}
        if {$TickTimer ne ""} { tacky::clock after cancel $TickTimer }
        dict for {k id} $TtlTimers { tacky::clock after cancel $id }
    }

    # =====================================================================
    # Persistence
    # =====================================================================

    # A chat's fields. The columns of mtproto_chat: chat_id peer access_hash
    # role owner state created; the rest is the blob: engine (the protocol
    # state dict), gw (the gateway's domain), gw_seq (the last delivery
    # taken), reason (why it ended), date (Telegram's), admin and g_a (an
    # offer's), pending (random_id -> an outbound message kept for a retry:
    # {kind data ts file}), msgs (random_id -> {ts dir date ttl expires}),
    # ttl (the chat's timer), read_sent (the max_date last read), asked (an
    # offer's arrival, ms), key_hash (the original key's, kept past the end),
    # device (a direct chat's peer device, its full JID; "" for a gateway's
    # chat), verified (1 once the user marked the key compared).
    method Fresh {} {
        dict create chat_id 0 peer "" access_hash 0 role "" owner "" state "" created 0 \
            engine "" gw "" gw_seq 0 reason "" date 0 admin 0 g_a "" pending {} msgs {} \
            ttl 0 read_sent 0 asked 0 key_hash "" rekeyed_at 0 device "" verified 0
    }

    variable COLUMNS {chat_id peer access_hash role owner state created}

    method LoadChats {{strict 0}} {
        set rows {}
        if {$strict} {
            set rows [$store mtproto_chats $accountId]
        } elseif {[catch {set rows [$store mtproto_chats $accountId]} err]} {
            jlog error "mtproto: the chats could not be read: $err"
            set LoadFailed 1
            return
        }
        foreach row $rows {
            set c [$self Fresh]
            foreach k $COLUMNS { dict set c $k [dict get $row $k] }
            set blob [dict get $row state_blob]
            if {$blob ne "" && ![catch {encoding convertfrom utf-8 $blob} text]
                    && ![catch {dict size $text}]} {
                set c [dict merge $c $text]
            }
            # The engine's state checked as it comes back (versioned, every
            # key there): one that is not ends the chat here, as an abort
            # would, rather than raising inside a delivery later.
            if {[dict get $c engine] ne ""} {
                set e [::tacky::xmpp::mtproto::restore [dict get $c engine]]
                if {[dict get $e state] eq "ended" && [dict get $e reason] eq "state"} {
                    jlog error "mtproto: [dict get $row chat_jid]: its stored state is unreadable; the chat is ended"
                    dict set c engine ""
                    dict set c state ended
                    dict set c reason state
                } else {
                    dict set c engine $e
                }
            }
            dict set Chats [dict get $row chat_jid] $c
        }
    }

    method Save {jid} {
        $store commit [list [$self SaveOp $jid]]
    }

    method SaveOp {jid} {
        set c [dict get $Chats $jid]
        set blob [dict create]
        dict for {k v} $c {
            if {$k ni $COLUMNS} { dict set blob $k $v }
        }
        set fields [dict create state_blob [encoding convertto utf-8 $blob]]
        foreach k $COLUMNS { dict set fields $k [dict get $c $k] }
        ::tacky::core::storage::op_mtproto_chat_put $accountId $jid $fields
    }

    # The installation setting mtproto_enabled: "0" turns the module off.
    method Enabled {} {
        set v ""
        catch {set v [tacky_setting_get $client mtproto_enabled 1]}
        expr {$v ne "0"}
    }

    method OnSetting {key value} {
        if {$key ne "mtproto_enabled"} return
        foreach ns [list $::tacky::xmpp::client::mtproto::NS $::tacky::xmpp::client::mtproto::NS_DIRECT] {
            if {[$self Enabled]} {
                $client caps addFeature $ns
            } else {
                $client caps removeFeature $ns
            }
        }
    }

    # =====================================================================
    # Predicates and the chat list
    # =====================================================================

    method isChat {jid} { dict exists $Chats $jid }

    # Whether the JID has the shape of a Telegram secret chat of a gateway's
    # user (<peer>+e2e-<n>@D), held here or not: `client privateChat` names
    # this module for it, so nothing is ever sent to one in clear, a chat
    # another device owns included.
    #
    # The shape alone is not enough: the bare JID
    # must be a transport's user and no room we know (a room at a gateway's
    # domain named like a chat, room+e2e-5@D, is a room), and
    # its domain must carry the feature: a domain whose disco#info said it
    # does not is no secret chat's; one not asked yet still is, so a send
    # is refused rather than put in the clear before the answer.
    method Claims {jid} {
        if {[dict exists $Chats $jid] || [dict exists $Elsewhere $jid]} { return 1 }
        # A direct chat's local JID (rule 11), held here or not: nothing goes
        # to one in clear; a room's occupant of that nick excepted.
        set d [ParseDirect $jid]
        if {[llength $d]} {
            return [expr {![$self IsRoom [lindex $d 0]]}]
        }
        set p [ParseChat $jid]
        if {![llength $p]} { return 0 }
        set peer [lindex $p 0]
        if {[catch {$client roster transportUser $peer} t] || !$t} { return 0 }
        if {[$self IsRoom $peer]} { return 0 }
        expr {[dict getdef $DomainFeat [jid domain $peer] 1] == 1}
    }

    # A room we are in, joining or have bookmarked.
    method IsRoom {bare} {
        if {![catch {$client message IsKnownRoom $bare} known] && $known} { return 1 }
        if {![catch {$client muc IsKnown $bare} known] && $known} { return 1 }
        return 0
    }

    method chats_local {} { dict keys $Chats }

    # The contact of a chat JID of ours or of a secret chat's shape (a
    # gateway's chat is a bare JID of its own, not the contact's), or "".
    method PeerOf {jid} {
        if {[dict exists $Chats $jid]} { return [dict get $Chats $jid peer] }
        if {[dict exists $Elsewhere $jid]} { return [dict get $Elsewhere $jid peer] }
        set p [ParseChat $jid]
        if {[llength $p]} { return [lindex $p 0] }
        set d [ParseDirect $jid]
        if {[llength $d]} { return [lindex $d 0] }
        return ""
    }

    method entryState {jid} {
        set c [dict get $Chats $jid]
        set device [dict get $c device]
        dict create state [dict get $c state] owner [dict get $c owner] \
            ttl [dict get $c ttl] peer [dict get $c peer] \
            direct [expr {$device ne ""}] \
            device [expr {$device eq "" ? "" : [jid resource $device]}] \
            verified [dict get $c verified]
    }

    # Whether the chat is a direct one (rule 11).
    method Direct {jid} {
        expr {[dict exists $Chats $jid] && [dict get $Chats $jid device] ne ""}
    }

    # A direct chat's local JID, <peer bare>/mtproto-<C>.
    proc DirectJid {peer chatId} { return $peer/mtproto-$chatId }

    # {peer chat_id} of a direct chat's JID, or {} when it is none.
    proc ParseDirect {jid} {
        if {[catch {jid resource $jid} res] || ![regexp {^mtproto-([0-9]{1,10})$} $res -> id]} {
            return {}
        }
        if {$id < 1 || $id > 2147483647} { return {} }
        set bare [jid bare $jid]
        if {[string first @ $bare] < 0} { return {} }
        list [jid norm $bare] $id
    }

    # The contact (a transport's user) may have a secret chat: its caps, or
    # its gateway's disco#info, carry the feature (§2.3).
    method Capable {bare} {
        if {![$self Enabled]} { return 0 }
        set bare [jid norm [jid bare $bare]]
        if {[string first @ $bare] < 0} { return 0 }
        if {[catch {$client roster transportUser $bare} t] || !$t} { return 0 }
        if {![catch {$client caps peerHas $bare [list $::tacky::xmpp::client::mtproto::NS]} h] && $h} {
            return 1
        }
        expr {[dict getdef $DomainFeat [jid domain $bare] 0] == 1}
    }

    # The chat JID of <peer>@D and Telegram's chat id: a bare JID of its
    # own at the gateway, <peer>+e2e-<C>@D (mtproto-e2e-1.md, "The chat's
    # JID").
    proc ChatJid {peer chatId} {
        return [jid username $peer]+e2e-$chatId@[jid domain $peer]
    }

    # {peer chat_id} of a chat JID, or {} when it is none: a bare JID whose
    # localpart ends in +e2e-<C>, the peer's localpart before it.
    proc ParseChat {jid} {
        if {[catch {jid explode $jid e}] || $e(resource) ne ""
                || ![regexp {^(.+)\+e2e-(-?[0-9]{1,11})$} $e(username) -> local id]} {
            return {}
        }
        if {[catch {jid norm $local@$e(domain)} peer]} { return {} }
        list $peer $id
    }

    method OwnResource {} {
        jid resource [$client cget -jid]
    }

    # =====================================================================
    # Events
    # =====================================================================

    method KeyHash {jid} {
        set c [dict get $Chats $jid]
        set kh [dict get $c key_hash]
        if {$kh eq "" && [dict get $c engine] ne ""} {
            catch {set kh [dict get [::tacky::xmpp::mtproto::describe [dict get $c engine]] key_hash]}
        }
        return $kh
    }

    method Describe {jid} {
        set e [dict get $Chats $jid engine]
        if {$e eq "" || [catch {::tacky::xmpp::mtproto::describe $e} d]} { return {} }
        return $d
    }

    method StateReply {jid} {
        if {[dict exists $Elsewhere $jid]} {
            set o [dict get $Elsewhere $jid]
            return [dict create state elsewhere role "" owner [dict get $o owner] layer 0 \
                peer_layer 0 ttl 0 key_hash "" emoji {} hex "" created 0 rekeyed_at 0 reason "" \
                direct 0 device "" verified 0]
        }
        if {![dict exists $Chats $jid]} {
            return -code error -errorcode {MTPROTO NO_CHAT} "no Telegram secret chat $jid"
        }
        set c [dict get $Chats $jid]
        set d [$self Describe $jid]
        set kh [$self KeyHash $jid]
        set emoji {}
        set hex ""
        if {$kh ne ""} {
            catch {set emoji [::tacky::xmpp::mtproto::emoji $kh]}
            catch {set hex [::tacky::xmpp::mtproto::hex $kh]}
        }
        dict create state [dict get $c state] role [dict get $c role] owner [dict get $c owner] \
            layer [dict getdef $d layer 0] peer_layer [dict getdef $d peer_layer 0] \
            ttl [dict get $c ttl] key_hash $kh \
            emoji $emoji hex $hex created [dict get $c created] \
            rekeyed_at [dict get $c rekeyed_at] reason [dict get $c reason] \
            direct [expr {[dict get $c device] ne ""}] device [dict get $c device] \
            verified [dict get $c verified]
    }

    method EmitState {jid} {
        set r [$self StateReply $jid]
        $client emit mtproto <State> -chat $jid -state [dict get $r state] \
            -reason [dict get $r reason] -owner [dict get $r owner] \
            -key_hash [dict get $r key_hash] -emoji [dict get $r emoji] \
            -ttl [dict get $r ttl] -layer [dict get $r layer] \
            -verified [dict get $r verified] -direct [dict get $r direct]
        catch {$client chatlist EmitEntry $jid}
    }

    method EmitError {jid text} {
        $client emit mtproto <Error> -chat $jid -text $text
    }

    # =====================================================================
    # The wire: outbound iqs
    # =====================================================================

    # An iq to the gateway; CMD hears {ok STANZA} or {error {cond app text}}.
    #
    # What the iq says rests on state on disk first:
    # a <send>'s seq_out and the exchange state it spent, an <accept>'s
    # key. A failed commit rolled them back (Settle): nothing is sent, CMD
    # hears an internal-server-error, and what waited in the queues was
    # sealed under undone counters and fails too (FailQueued).
    method Iq {kind to payload cmd} {
        if {[catch {$self Settle} err]} {
            {*}$cmd error [list internal-server-error "" $err]
            return
        }
        $client iq request -type $kind -to $to -payload $payload \
            -command [mymethod OnIqAnswer $cmd]
    }

    method OnIqAnswer {cmd stanza} {
        if {[xsearch $stanza -get @type] eq "result"} {
            {*}$cmd ok $stanza
            return
        }
        {*}$cmd error [$self ErrorOf $stanza]
    }

    # {condition app text} of an error answer; app the namespace's child.
    method ErrorOf {stanza} {
        set cond unknown
        set app ""
        set text ""
        set err [xsearch $stanza error -get node]
        if {$err ne ""} {
            foreach ch [dict getdef $err children {}] {
                set ns [dict getdef $ch ns ""]
                if {$ns eq $::tacky::xmpp::client::mtproto::NS_STANZAS} {
                    if {[dict get $ch tag] eq "text"} {
                        set text [xsearch $ch -get body]
                    } else {
                        set cond [dict get $ch tag]
                    }
                } elseif {$ns eq $::tacky::xmpp::client::mtproto::NS} {
                    set app $ch
                }
            }
        }
        list $cond $app $text
    }

    proc ErrorText {e} {
        lassign $e cond app text
        set out $cond
        if {$app ne ""} { append out " ([dict get $app tag])" }
        if {$text ne ""} { append out ": $text" }
        return $out
    }

    # Every sealed message goes through one queue per chat, one iq in flight,
    # so they reach the gateway in the order the engine numbered them.
    # An entry: {kind send|service rid R data D file F silent S cmd C}.
    method Enqueue {jid entry} {
        dict lappend Outq $jid $entry
        $self Pump $jid
    }

    method Pump {jid} {
        if {[dict getdef $Busy $jid 0] || [dict exists $Stalled $jid]} return
        set q [dict getdef $Outq $jid {}]
        if {![llength $q]} return
        set e [lindex $q 0]
        dict set Outq $jid [lrange $q 1 end]
        dict set Busy $jid 1
        set ns $::tacky::xmpp::client::mtproto::NS
        set data [binary encode base64 [dict get $e data]]
        if {[$self Direct $jid]} {
            # A direct chat's <message> to the peer's device (rule 11): the
            # sealed bytes and the date the peer's read will name; a
            # message held for the device goes again as it was.
            if {![dict exists $e date]} { dict set e date [tacky::clock seconds] }
            set attrs [list -ns $::tacky::xmpp::client::mtproto::NS_DIRECT \
                -chat [dict get $Chats $jid chat_id] -date [dict get $e date]]
            if {[dict get $e kind] ne "send"} { lappend attrs -service true }
            # A file's ciphertext on our upload service: its
            # url, size and key fingerprint beside the seal, as the gateway
            # mode's <send/> has them (no mime).
            set f [expr {[dict get $e kind] eq "send" ? [dict getdef $e file ""] : ""}]
            set payload [j message {*}$attrs {
                j data -body $data
                if {$f ne ""} {
                    j file -url [dict get $f url] -size [dict get $f size] \
                        -key_fingerprint [dict get $f key_fingerprint]
                }
            }]
            $self Iq set [dict get $Chats $jid device] $payload [mymethod Pumped $jid $e]
            return
        }
        if {[dict get $e kind] eq "send"} {
            set f [dict getdef $e file ""]
            set attrs [list -ns $ns -random_id [dict get $e rid]]
            if {[dict getdef $e silent 0]} { lappend attrs -silent true }
            set payload [j send {*}$attrs {
                j data -body $data
                # No mime: the plaintext's type is inside the sealed media,
                # and neither the gateway nor Telegram needs it in the clear.
                if {$f ne ""} {
                    j file -url [dict get $f url] -size [dict get $f size] \
                        -key_fingerprint [dict get $f key_fingerprint]
                }
            }]
        } else {
            set payload [j service -ns $ns -random_id [dict get $e rid] {
                j data -body $data
            }]
        }
        $self Iq set $jid $payload [mymethod Pumped $jid $e]
    }

    method Pumped {jid e verdict answer} {
        dict set Busy $jid 0
        set cmd [dict getdef $e cmd ""]
        if {$verdict eq "error" && [$self Direct $jid]
                && [lindex $answer 0] in $::tacky::xmpp::client::mtproto::DIRECT_HOLD
                && [dict get $Chats $jid state] eq "ready"} {
            # The peer's device did not take it (offline, or no answer):
            # held at the head of the queue, the row still pending, sent
            # again as it is when the device is back (rule 11). One its
            # engine took already is a duplicate there and answered.
            dict set Outq $jid [linsert [dict getdef $Outq $jid {}] 0 $e]
            dict set Stalled $jid 1
            jlog debug "mtproto: $jid: the peer's device did not take a message ([ErrorText $answer]): held"
            return
        }
        if {$verdict eq "error" && [lindex $answer 0] eq "item-not-found" && [dict exists $Chats $jid]} {
            # The chat is gone on the gateway's side, or the peer's device
            # no longer has a direct one.
            $self Ended $jid [expr {[$self Direct $jid] ? "lost" : "gateway"}] 0
        }
        if {$cmd ne ""} {
            if {[catch {{*}$cmd $verdict $answer} err]} {
                jlog warn "mtproto: an answer's handler failed: $err"
            }
        } elseif {$verdict eq "error"} {
            jlog inform "mtproto: a service message to $jid was refused: [ErrorText $answer]"
        }
        $self Pump $jid
    }

    # The engine's sealed service outputs, queued in order.
    #
    # A message the engine seals again (the peer's Resend) keeps its
    # random_id; one of ours that carried a file is sent with the same
    # <file/> again (the url on the account's upload service), so the
    # gateway fetches and uploads it anew: Telegram's encrypted file cannot
    # be pointed at twice. A url the gateway can no longer fetch fails the
    # row (fail_reason mtproto), as a send would (OnResent).
    method SendAll {jid items} {
        foreach item $items {
            lassign [::tacky::xmpp::client::mtproto::out_of $item] data rid service
            set e [dict create kind [expr {$service ? "service" : "send"}] rid $rid data $data]
            if {!$service && [dict exists $Chats $jid msgs $rid]} {
                set m [dict get $Chats $jid msgs $rid]
                if {[dict getdef $m file ""] ne ""} { dict set e file [dict get $m file] }
                if {[dict get $m dir] eq "out"} {
                    dict set e cmd [mymethod OnResent $jid $rid [dict get $m ts]]
                }
            }
            $self Enqueue $jid $e
        }
    }

    method OnResent {jid rid ts verdict answer} {
        if {$verdict eq "ok"} return
        jlog inform "mtproto: a message resent to $jid was refused: [ErrorText $answer]"
        $client message MarkOutgoingFailed $jid $ts mtproto 1 [ErrorText $answer]
    }

    # =====================================================================
    # Inbound iqs (gateway -> device)
    # =====================================================================

    proc Fail {cond {app ""}} {
        if {$app ne ""} {
            ::tacky::xmpp::fail $cond -app [j $app -ns $::tacky::xmpp::client::mtproto::NS]
        }
        ::tacky::xmpp::fail $cond
    }

    method OnIq {stanza} {
        if {![$self Enabled]} { Fail service-unavailable }
        if {$LoadFailed} {
            if {[catch {$self LoadChats 1} err]} {
                jlog error "mtproto: the chats still cannot be read: $err"
                Fail service-unavailable
            }
            set LoadFailed 0
        }
        set from [xsearch $stanza -get @from]
        set p [ParseChat $from]
        if {![llength $p]} { Fail not-allowed }
        lassign $p peer chatId
        if {[catch {$client roster transportUser $peer} t] || !$t || [$self IsRoom $peer]} {
            jlog inform "mtproto: an iq from $from, no transport's user: refused"
            Fail forbidden
        }
        # Only a gateway whose disco#info carries the feature speaks for
        # secret chats (#16): one not asked yet is asked now and the iq
        # answered service-unavailable, which the gateway retries.
        set gwd [jid domain $peer]
        if {![dict exists $DomainFeat $gwd]} {
            if {![dict exists $DomainAsking $gwd]} {
                dict set DomainAsking $gwd 1
                $self DiscoDomain $gwd ""
            }
            Fail service-unavailable
        }
        if {[dict get $DomainFeat $gwd] != 1} {
            jlog inform "mtproto: an iq from $from, a domain without the feature: refused"
            Fail forbidden
        }
        set jid [ChatJid $peer $chatId]
        set child [lindex [dict getdef $stanza children {}] 0]
        set tag [dict get $child tag]
        if {[xsearch $stanza -get @type] eq "get"} { Fail feature-not-implemented }
        # Every item the gateway queued carries its `seq` (a <state> and a
        # <read> as well as a <message> or <service>): one taken already is
        # answered and not acted on again. What it tells at once (an offer,
        # elsewhere, typing, a discard of an offer) carries none.
        set seq ""
        if {$tag in {state read message service}} {
            $self SeqInReach $jid [::tacky::xmpp::client::mtproto::int [xsearch $child -get @seq]]
        }
        if {$tag in {state read}} {
            set seq [::tacky::xmpp::client::mtproto::int [xsearch $child -get @seq]]
            if {[$self SeqTaken $jid $seq]} {
                $client iq respond -for $stanza
                return
            }
        }
        switch -- $tag {
            offer   { $self OnOffer $jid $peer $chatId $child }
            state   { $self OnState $jid $child }
            message - service { $self OnDelivery $jid $tag $child }
            read    { $self OnRead $jid $child }
            typing  {
                $self Owned $jid
                $client emit mtproto <Typing> -chat $jid
            }
            default { Fail feature-not-implemented }
        }
        if {$seq ne "" && [dict exists $Chats $jid] && $seq > [dict get $Chats $jid gw_seq]} {
            dict set Chats $jid gw_seq $seq
            $self Save $jid
        }
        # Rule 4: the result says it is on disk.
        $self SettleOrFail
        $client iq respond -for $stanza
    }

    # The burst committed (client Settle) before a secret chat's answer
    # or iq leaves: a result tells the gateway to forget the item, a
    # <send> spends a seq_out. A commit that failed rolled the burst back,
    # so the chats are read again from the store, which is what holds now
    # (the client's <RolledBack>, Reload), and the caller hears
    # {MTPROTO STORE}.
    method Settle {} {
        if {[catch {$client Settle mtproto} err]} {
            return -code error -errorcode {MTPROTO STORE} $err
        }
    }

    # Settle, or answer the gateway's iq internal-server-error (never a
    # result): it keeps the item and delivers it again.
    method SettleOrFail {} {
        if {[catch {$self Settle}]} { Fail internal-server-error }
    }

    # The chats as the store has them, after a rollback; memory unchanged
    # when the store cannot be read.
    method Reload {} {
        set keep $Chats
        set Chats [dict create]
        if {[catch {$self LoadChats 1} err]} {
            jlog error "mtproto: the chats could not be read again: $err"
            set Chats $keep
        }
        $self FailQueued
    }

    # What waits in the queues was sealed under counters the rollback may
    # have undone: none of it is sent, each row told it failed (a retry
    # seals it again); a service message lost so is the peer's Resend.
    method FailQueued {} {
        set lost {}
        dict for {jid q} $Outq { lappend lost {*}[lmap e $q { list $jid $e }] }
        set Outq [dict create]
        foreach x $lost {
            lassign $x jid e
            set cmd [dict getdef $e cmd ""]
            if {$cmd ne "" && [catch {{*}$cmd error {internal-server-error "" "the store could not save it"}} err]} {
                jlog warn "mtproto: an answer's handler failed: $err"
            }
        }
    }

    # A gateway item's seq no further past the last one taken than
    # SEQ_JUMP_MAX, else bad-request (nothing taken, nothing acked).
    method SeqInReach {jid seq} {
        if {$seq eq "" || ![dict exists $Chats $jid]} return
        if {$seq - [dict get $Chats $jid gw_seq] > $::tacky::xmpp::client::mtproto::SEQ_JUMP_MAX} {
            jlog warn "mtproto: $jid: an item numbered $seq, far past [dict get $Chats $jid gw_seq]: refused"
            Fail bad-request
        }
    }

    # Whether the gateway's item SEQ was taken already (a redelivery):
    # answered, not acted on again. One far behind the last taken is a
    # gateway reset: noted, the counter moved back to just before it, and
    # the item taken (a message the engine has already is still dropped by
    # its own sequence numbers).
    method SeqTaken {jid seq} {
        if {$seq eq "" || ![dict exists $Chats $jid]} { return 0 }
        set last [dict get $Chats $jid gw_seq]
        if {$seq > $last} { return 0 }
        if {$last - $seq > $::tacky::xmpp::client::mtproto::SEQ_RESET_GAP} {
            jlog warn "mtproto: $jid: the gateway's counter went back from $last to $seq: a gateway reset, taken"
            dict set Chats $jid gw_seq [expr {$seq - 1}]
            return 0
        }
        return 1
    }

    # This device holds the chat (owner, not an offer), else not-owner.
    method Owned {jid} {
        if {![dict exists $Chats $jid] || [dict get $Chats $jid state] eq "offered"
                || [dict get $Chats $jid engine] eq ""} {
            Fail not-acceptable not-owner
        }
    }

    method OnOffer {jid peer chatId child} {
        if {[dict exists $Chats $jid]} return
        lassign [xsearch $child -get {@access_hash @admin @date @g_a}] hash admin date ga
        set hash [::tacky::xmpp::client::mtproto::int $hash]
        set admin [::tacky::xmpp::client::mtproto::int $admin]
        set date [::tacky::xmpp::client::mtproto::int $date]
        if {$hash eq "" || $ga eq "" || [catch {::tacky::xmpp::client::mtproto::unb64 $ga} gaBytes]
                || [string length $gaBytes] > 256} {
            Fail bad-request
        }
        if {$date eq ""} { set date [tacky::clock seconds] }
        dict unset Elsewhere $jid
        $self Bound $peer
        set c [dict merge [$self Fresh] [dict create chat_id $chatId peer $peer \
            access_hash $hash role recipient state offered created [tacky::clock seconds] \
            gw [jid domain $peer] date $date admin [expr {$admin eq "" ? 0 : $admin}] \
            g_a [binary encode base64 $gaBytes] asked [tacky::clock milliseconds]]]
        dict set Chats $jid $c
        $self Save $jid
        set name ""
        catch {set name [$client author ResolveBareName $peer]}
        if {$name eq $peer} { set name "" }
        $client emit mtproto <Request> -chat $jid -peer $peer -name $name -date $date \
            -direct 0 -device ""
        $self EmitState $jid
    }

    # Offers bounded: the oldest dropped (here only: nothing is sent) to
    # make room for one from $peer.
    method Bound {peer} {
        set all {}
        dict for {j c} $Chats {
            if {[dict get $c state] eq "offered"} { lappend all [list $j [dict get $c asked] [dict get $c peer]] }
        }
        set all [lsort -integer -index 1 $all]
        set mine [lsearch -all -inline -exact -index 2 $all $peer]
        while {[llength $mine] >= $::tacky::xmpp::client::mtproto::REQUESTS_PER_PEER} {
            set j [lindex $mine 0 0]
            set mine [lrange $mine 1 end]
            set all [lsearch -all -inline -exact -index 0 -not $all $j]
            $self Drop $j
        }
        while {[llength $all] >= $::tacky::xmpp::client::mtproto::REQUESTS_MAX} {
            $self Drop [lindex $all 0 0]
            set all [lrange $all 1 end]
        }
    }

    # An offer gone from this device (declined, taken elsewhere, withdrawn,
    # bounded): its state and its list row. An offer has no message rows;
    # a chat that had some is never dropped (rule 10).
    method Drop {jid} {
        $self CancelTtl $jid
        dict unset Chats $jid
        dict unset Outq $jid
        dict unset Busy $jid
        dict unset Accepting $jid
        foreach f [$store mtproto_files $accountId $jid] {
            catch {$client file uncache -url [dict get $f url]}
        }
        $store commit [list [::tacky::core::storage::op_mtproto_chat_delete $accountId $jid]]
        catch {$client chatlist forgetChat $jid}
        catch {$client chats ForgetShared $jid}
        catch {$client chatlist EmitEntry $jid}
    }

    method OnState {jid child} {
        set kind [xsearch $child -get @kind]
        switch -- $kind {
            waiting {
                $self Owned $jid
                if {[dict get $Chats $jid state] ne "requested"} {
                    dict set Chats $jid state requested
                    $self Save $jid
                    $self EmitState $jid
                }
            }
            ready     { $self OnReadyState $jid $child }
            discarded {
                if {![dict exists $Chats $jid]} {
                    dict unset Elsewhere $jid
                    return
                }
                set reason [xsearch $child -get @reason]
                if {$reason ni {peer owner queue gateway}} { set reason peer }
                set deleted [string is true -strict [xsearch $child -get @history_deleted]]
                if {[dict get $Chats $jid state] eq "offered"} {
                    $self Drop $jid
                    return
                }
                $self Ended $jid $reason $deleted
            }
            elsewhere {
                set owner [xsearch $child -get @owner]
                lassign [ParseChat $jid] peer chatId
                if {[dict exists $Chats $jid]} {
                    if {[dict get $Chats $jid state] ne "offered"} {
                        # A chat we hold is ours; the gateway is wrong.
                        Fail not-acceptable
                    }
                    $self Drop $jid
                }
                dict set Elsewhere $jid [dict create chat $chatId peer $peer owner $owner state ready]
                $self EmitState $jid
            }
            default { Fail bad-request }
        }
    }

    # <state kind='ready'>: our request accepted (we compute the key), or
    # our accept went through (nothing more to compute). A gateway that
    # lost the answer to our <accept/> queues one for a chat we accepted:
    # for a chat ready already it changes nothing, and for an offer whose
    # accept is still in flight it is taken (result) and left to that
    # accept's own answer, which holds the key, never answered <not-owner/>
    # (which would have the gateway end the chat on Telegram).
    method OnReadyState {jid child} {
        if {[dict exists $Chats $jid] && [dict get $Chats $jid state] eq "offered"
                && [dict exists $Accepting $jid]} {
            return
        }
        $self Owned $jid
        set c [dict get $Chats $jid]
        if {[dict get $c state] eq "ready"} return
        if {[dict get $c state] ne "requested" || [dict get $c role] ne "creator"} return
        lassign [xsearch $child -get {@g_a_or_b @key_fingerprint @date}] gb fp date
        set fp [::tacky::xmpp::client::mtproto::int $fp]
        if {$gb eq "" || $fp eq "" || [catch {::tacky::xmpp::client::mtproto::unb64 $gb} gbBytes]} {
            Fail bad-request
        }
        if {[catch {::tacky::xmpp::mtproto::established [dict get $c engine] $gbBytes $fp [tacky::clock seconds]} r]} {
            # The key does not match its fingerprint, or g_b is out of
            # range: the chat is aborted (§1.1).
            jlog warn "mtproto: $jid could not be established: $r"
            $self EmitError $jid "the key exchange failed: $r"
            $self Discard $jid 0
            $self Ended $jid key 0
            return
        }
        lassign $r engine bodies
        $self Established $jid $engine $date
        $self SendAll $jid $bodies
    }

    method Established {jid engine date} {
        dict set Chats $jid engine $engine
        dict set Chats $jid state ready
        dict set Chats $jid reason ""
        if {[string is entier -strict $date] && $date > 0} { dict set Chats $jid date $date }
        catch {dict set Chats $jid key_hash [dict get [::tacky::xmpp::mtproto::describe $engine] key_hash]}
        $self Save $jid
        $self EmitState $jid
    }

    # A chat that ended: its secrets go (the engine's state), its rows stay
    # (archived when the history was deleted, rule 10).
    method Ended {jid reason deleted} {
        if {![dict exists $Chats $jid]} return
        dict set Chats $jid key_hash [$self KeyHash $jid]
        dict set Chats $jid engine ""
        dict set Chats $jid pending {}
        dict set Chats $jid state ended
        dict set Chats $jid reason $reason
        dict unset Outq $jid
        if {$deleted} { $self ArchiveAll $jid }
        $self Save $jid
        if {$deleted} { $client emit message <Cleared> -jid $jid }
        $self EmitState $jid
    }

    # One gateway delivery: deduplicated by seq, opened by the engine, its
    # rows and the engine's state committed together before the result.
    method OnDelivery {jid tag child} {
        $self Owned $jid
        set seq [::tacky::xmpp::client::mtproto::int [xsearch $child -get @seq]]
        if {$seq eq ""} { Fail bad-request }
        if {[$self SeqTaken $jid $seq]} return
        set dataText [xsearch $child data -get body]
        if {[catch {::tacky::xmpp::client::mtproto::unb64 $dataText} data] || $data eq ""} {
            Fail bad-request
        }
        set date [::tacky::xmpp::client::mtproto::int [xsearch $child -get @date]]
        if {$date eq ""} { set date [tacky::clock seconds] }
        set fileRef ""
        set f [xsearch $child file -get node]
        if {$tag eq "message" && $f ne ""} {
            lassign [xsearch $f -get {@id @access_hash @size @dc_id @key_fingerprint}] id hash size dc kfp
            set fileRef [dict create id [::tacky::xmpp::client::mtproto::int $id] \
                access_hash [::tacky::xmpp::client::mtproto::int $hash] \
                size [::tacky::xmpp::client::mtproto::int $size] \
                dc_id [::tacky::xmpp::client::mtproto::int $dc] \
                key_fingerprint [::tacky::xmpp::client::mtproto::int $kfp]]
        }
        set db [$store db]
        # The chat in memory changes with the transaction or not at all: a
        # rolled-back delivery that left the new seq_in, random_id and
        # gw_seq here would ack the gateway's redelivery without its row.
        set was [dict get $Chats $jid]
        try {
            $db transaction {
                set r [::tacky::xmpp::client::mtproto::pair [::tacky::xmpp::mtproto::receive [dict get $Chats $jid engine] $data [tacky::clock seconds]]]
                $self TakeEngine $jid [dict get $r state]
                dict set Chats $jid gw_seq $seq
                set post [$self Items $jid [dict get $r items] $date $fileRef]
                $store commit [list [$self SaveOp $jid]]
            }
        } on error {msg opts} {
            dict set Chats $jid $was
            if {[lrange [dict get $opts -errorcode] 0 2] eq {TACKY XMPP FAIL}} {
                return -options $opts $msg
            }
            jlog error "mtproto: a delivery to $jid could not be stored: $msg"
            Fail internal-server-error
        }
        # On disk before anything it made is told or sent (rule 4).
        $self SettleOrFail
        $self AfterItems $jid $post
    }

    # The engine's items: rows stored (inside the caller's transaction),
    # and what to do once it committed, as a list of {what args}.
    method Items {jid items date fileRef} {
        set post {}
        foreach it $items {
            set kind [dict getdef $it kind ""]
            switch -- $kind {
                message {
                    set ins [$self StoreInbound $jid [dict get $it msg] $date $fileRef]
                    if {$ins ne ""} { lappend post [list insert $ins] }
                }
                service {
                    # Resend, NotifyLayer, the re-keying actions and Noop
                    # are the engine's own (internal).
                    if {![dict getdef $it internal 0]} {
                        lappend post {*}[$self OnAction $jid [dict get $it msg] $date]
                    }
                }
                abort {
                    lappend post [list abort [dict getdef $it reason ""]]
                }
                held - dropped {
                    jlog debug "mtproto: $jid: a message $kind ([dict getdef $it reason {}])"
                }
            }
            set send [dict getdef $it send {}]
            if {[llength $send]} { lappend post [list send $send] }
        }
        return $post
    }

    # The engine's state after a call: a new key in use (its fingerprint
    # changed: a re-key ended) is noted (rekeyed_at); the original key's
    # hash is kept.
    method TakeEngine {jid engine} {
        set before [dict getdef [$self Describe $jid] fp ""]
        dict set Chats $jid engine $engine
        set after [dict getdef [$self Describe $jid] fp ""]
        if {$before ne "" && $after ne "" && $before != 0 && $after != $before} {
            dict set Chats $jid rekeyed_at [tacky::clock seconds]
            jlog debug "mtproto: $jid re-keyed"
        }
    }

    method AfterItems {jid post} {
        foreach p $post {
            set args [lassign $p what]
            switch -- $what {
                insert  { $client message HandleInsertion $jid [lindex $args 0] }
                send    { $self SendAll $jid [lindex $args 0] }
                retracted { $self EmitRetracted $jid [lindex $args 0] }
                cleared { $client emit message <Cleared> -jid $jid }
                state   { $self EmitState $jid }
                notice  { $self EmitNotice $jid {*}$args }
                screenshot { $client emit mtproto <Screenshot> -chat $jid -ids [lindex $args 0] }
                typing  { $client emit mtproto <Typing> -chat $jid }
                abort {
                    set why [lindex $args 0]
                    $self EmitError $jid "the chat was aborted ($why)"
                    $self Discard $jid 0
                    $self Ended $jid $why 0
                }
            }
        }
    }

    method EmitNotice {jid ts} {
        set row [lindex [$client message messagestore get ids $jid [list $ts]] 0]
        if {$row eq ""} return
        $client emit message <New> -jid $jid -message $row
    }

    # A service action from the peer; answers post items.
    method OnAction {jid msg date} {
        set a [dict getdef $msg action {}]
        set post {}
        switch -- [dict getdef $a _ ""] {
            decryptedMessageActionSetMessageTTL {
                set ttl [dict getdef $a ttl_seconds 0]
                if {![string is entier -strict $ttl] || $ttl < 0} { return {} }
                dict set Chats $jid ttl $ttl
                set ts [$self StoreNotice $jid [dict create type mtproto_ttl seconds $ttl by peer]]
                lappend post [list notice $ts] [list state]
            }
            decryptedMessageActionDeleteMessages {
                set gone [$self RetractByRid $jid [dict getdef $a random_ids {}]]
                if {[llength $gone]} { lappend post [list retracted $gone] }
            }
            decryptedMessageActionFlushHistory {
                $self ArchiveAll $jid
                lappend post [list cleared]
            }
            decryptedMessageActionScreenshotMessages {
                set ids [dict getdef $a random_ids {}]
                set ts [$self StoreNotice $jid [dict create type mtproto_screenshot by peer]]
                lappend post [list notice $ts] [list screenshot $ids]
            }
            decryptedMessageActionReadMessages {
                $self PeerRead $jid [dict getdef $a random_ids {}] {}
            }
            decryptedMessageActionTyping {
                lappend post [list typing]
            }
        }
        return $post
    }

    method StoreNotice {jid notice} {
        set msg [dict create timestamp [tacky::clock microseconds] chat_jid $jid \
            from_jid "" body "" server_status "" notice $notice]
        lindex [dict get [$client message messagestore store [list $msg]] inserted] 0
    }

    # =====================================================================
    # Rows
    # =====================================================================

    # A decrypted decryptedMessage as a row; "" when nothing was stored (a
    # repeated random_id). The message's random_id is the row's origin_id,
    # which a reply, a deletion and a read name it by.
    method StoreInbound {jid msg date fileRef} {
        set rid [dict getdef $msg random_id ""]
        if {$rid eq "" || [dict exists $Chats $jid msgs $rid]} { return "" }
        set peer [dict get $Chats $jid peer]
        # A direct chat's rows name the peer's device, a gateway's the chat.
        set device [dict get $Chats $jid device]
        set fromRes [jid resource [expr {$device ne "" ? $device : $jid}]]
        set body [dict getdef $msg message ""]
        set media [dict getdef $msg media {}]
        set atts {}
        set sticker 0
        set ttl [dict getdef $msg ttl 0]
        if {![string is entier -strict $ttl] || $ttl < 0} { set ttl 0 }
        if {[llength $media]} {
            lassign [$self InboundMedia $jid $rid $media $fileRef] atts sticker extra duration
            if {$extra ne ""} {
                set body [expr {$body eq "" ? $extra : "$body\n$extra"}]
            }
            if {$duration > 0 && $ttl > 0} { set ttl [expr {max($duration + 1, $ttl)}] }
        }
        set reply ""
        set replyTo ""
        set rr [dict getdef $msg reply_to_random_id ""]
        if {$rr ne "" && $rr != 0} {
            set target ""
            catch {set target [$client message messagestore rowByTarget $jid $rr]}
            if {$target ne ""} {
                set reply $rr
                set replyTo [dict get $target from_jid]
            }
        }
        set ts [tacky::clock microseconds]
        set m [dict create timestamp $ts chat_jid $jid from_jid $peer \
            from_resource $fromRes body $body \
            server_id "" own_id "" origin_id $rid reply_id $reply reply_to $replyTo \
            raw_xml "" server_status "" encryption mtproto \
            sender_fp [dict getdef [$self Describe $jid] fp ""] fail_reason ""]
        if {[llength $atts]} { dict set m attachments $atts }
        if {$sticker} { dict set m sticker 1 }
        # Sent quietly: the sealed message's own flag (silent-0.md).
        if {[string is true -strict [dict getdef $msg silent 0]] && [dict get $msg silent]} {
            dict set m silent 1
        }
        set inserted [dict get [$client message messagestore store [list $m]] inserted]
        if {![llength $inserted]} { return "" }
        $self Track $jid $rid [dict create ts [lindex $inserted 0] dir in date $date ttl $ttl expires 0]
        return $inserted
    }

    method Track {jid rid rec} {
        dict set Chats $jid msgs $rid $rec
        set msgs [dict get $Chats $jid msgs]
        if {[dict size $msgs] > $::tacky::xmpp::client::mtproto::MSGS_MAX} {
            foreach k [lrange [dict keys $msgs] 0 [expr {[dict size $msgs] - $::tacky::xmpp::client::mtproto::MSGS_MAX - 1}]] {
                # A self-destructing message is kept whether or not its
                # timer has started: one not started yet (unread) still has
                # to start it (Displayed, PeerRead).
                if {[dict get $msgs $k ttl] == 0} { dict unset msgs $k }
            }
            dict set Chats $jid msgs $msgs
        }
    }

    # The attachment of a message's media, as {attachments sticker text
    # duration}: a file (photo, video, document, audio) by an mtproto: url
    # whose bytes the gateway fetches when it is opened (lazy, §2.5), its
    # key and reference kept in mtproto_file; an external document (a
    # Telegram sticker or GIF) likewise, with no key; what is not a file
    # (a point, a contact, a venue, a web page) as text; anything else
    # "unsupported attachment".
    method InboundMedia {jid rid media fileRef} {
        set kind [dict getdef $media _ ""]
        set mime [dict getdef $media mime_type ""]
        switch -- $kind {
            decryptedMessageMediaPhoto { set mime image/jpeg }
            decryptedMessageMediaEmpty { return [list {} 0 "" 0] }
            decryptedMessageMediaGeoPoint {
                return [list {} 0 "geo:[dict getdef $media lat 0],[dict getdef $media long 0]" 0]
            }
            decryptedMessageMediaContact {
                set n [string trim "[dict getdef $media first_name {}] [dict getdef $media last_name {}]"]
                return [list {} 0 "$n [dict getdef $media phone_number {}]" 0]
            }
            decryptedMessageMediaVenue {
                return [list {} 0 "[dict getdef $media title {}], [dict getdef $media address {}]" 0]
            }
            decryptedMessageMediaWebPage {
                return [list {} 0 [dict getdef $media url ""] 0]
            }
            decryptedMessageMediaDocument - decryptedMessageMediaVideo -
            decryptedMessageMediaAudio - decryptedMessageMediaExternalDocument {}
            default { return [list {} 0 "unsupported attachment" 0] }
        }
        set external [expr {$kind eq "decryptedMessageMediaExternalDocument"}]
        if {$external} {
            set ref [dict create id [dict getdef $media id ""] access_hash [dict getdef $media access_hash 0] \
                size [dict getdef $media size 0] dc_id [dict getdef $media dc_id 0] key_fingerprint 0]
        } else {
            set ref $fileRef
        }
        if {$ref eq "" || [dict get $ref id] eq ""} {
            return [list {} 0 "unsupported attachment" 0]
        }
        set source [dict getdef $ref source ""]
        if {$source ne ""} {
            # A direct chat's file: kept under the message's random_id, its
            # ciphertext at the peer's url, the key checked against the
            # fingerprint the peer named beside the seal.
            if {$external || [catch {::tacky::mtproto::file_fingerprint \
                    [dict getdef $media key ""] [dict getdef $media iv ""]} fp]
                    || $fp != [dict get $ref key_fingerprint]} {
                return [list {} 0 "unsupported attachment" 0]
            }
            dict set ref id $rid
        }
        if {$mime eq "" && $kind eq "decryptedMessageMediaVideo"} { set mime video/mp4 }
        if {$mime eq "" && $kind eq "decryptedMessageMediaAudio"} { set mime audio/ogg }
        set name [::tacky::xmpp::client::mtproto::media_name $media $mime]
        set url "mtproto:[dict get $ref id]/[::tacky::xmpp::client::mtproto::chat_tag $jid]/$name"
        set width [dict getdef $media w 0]
        set height [dict getdef $media h 0]
        set duration [dict getdef $media duration 0]
        set akind ""
        set sticker 0
        foreach a [dict getdef $media attributes {}] {
            switch -- [dict getdef $a _ ""] {
                documentAttributeImageSize - documentAttributeVideo {
                    set width [dict getdef $a w $width]
                    set height [dict getdef $a h $height]
                    if {[dict exists $a duration]} { set duration [dict get $a duration] }
                    if {[dict getdef $a round_message 0]} { set akind video_note }
                }
                documentAttributeAudio {
                    set duration [dict getdef $a duration $duration]
                    if {[dict getdef $a voice 0]} { set akind voice }
                }
                documentAttributeSticker { set sticker 1 }
                documentAttributeAnimated { set akind animation }
            }
        }
        foreach v {width height duration} {
            if {![string is entier -strict [set $v]] || [set $v] < 0} { set $v 0 }
        }
        set psize [dict getdef $media size 0]
        set thumb ""
        set tb [dict getdef $media thumb ""]
        if {!$external && $tb ne "" && [string length $tb] <= 65536} {
            set thumb "data:image/jpeg;base64,[binary encode base64 $tb]"
        }
        set att [dict create url $url path "" type [attachment_kind $name] name $name \
            size $psize mime $mime thumb $thumb \
            thumb_width [dict getdef $media thumb_w 0] thumb_height [dict getdef $media thumb_h 0] \
            kind $akind duration $duration date 0 desc "" width $width height $height]
        set key [dict getdef $media key ""]
        set iv [dict getdef $media iv ""]
        $store commit [list [::tacky::core::storage::op_mtproto_file_put $accountId [dict create \
            chat_jid $jid tg_id [dict get $ref id] random_id $rid \
            access_hash [dict get $ref access_hash] dc_id [dict get $ref dc_id] \
            size [dict get $ref size] key_fingerprint [dict get $ref key_fingerprint] \
            kind [expr {$external ? "document" : "encrypted"}] key $key iv $iv \
            plain_size $psize mime $mime name $name url $url source $source]]]
        list [list $att] $sticker "" $duration
    }

    # The rows of these random_ids retracted here (rule 10: never deleted;
    # what they said kept as their history), as message retract retracts
    # any row (message Retract): under preserve_history 0 nothing is kept
    # and the row's downloaded files go. Answers their stamps.
    method RetractByRid {jid rids} {
        set gone {}
        foreach rid $rids {
            set row ""
            catch {set row [$client message messagestore rowByTarget $jid $rid]}
            if {[dict exists $Chats $jid msgs $rid]} { dict unset Chats $jid msgs $rid }
            $self CancelTtlOf $jid $rid
            if {$row eq ""} continue
            set ts [$client message Retract $jid [dict get $row timestamp]]
            if {$ts ne ""} { lappend gone $ts }
        }
        return $gone
    }

    # The chat's history cleared as `message clear_history` clears any
    # chat's (a FlushHistory, a history deleted with the chat,
    # clear_history, forget): its rows moved to the message archive, none
    # deleted (rule 10); the caller emits message <Cleared>. Under
    # preserve_history 0 the rows are deleted instead (clearChat), and the
    # chat's files go with them: each downloaded plaintext uncached and
    # the references with their keys and IVs deleted.
    method ArchiveAll {jid} {
        set files {}
        if {![$client message messagestore preserving]} {
            set files [$store mtproto_files $accountId $jid]
        }
        $client message messagestore clearChat $jid
        if {[llength $files]} {
            $store commit [list [::tacky::core::storage::op_mtproto_files_delete $accountId $jid]]
            foreach f $files {
                if {[dict get $f url] eq ""} continue
                if {[catch {$client file uncache -url [dict get $f url]} err]} {
                    jlog warn "mtproto: a cleared chat's file was not dropped: $err"
                }
            }
        }
        if {[dict exists $Chats $jid]} { dict set Chats $jid msgs {} }
        $self CancelTtl $jid
    }

    method EmitRetracted {jid stamps} {
        foreach ts $stamps { $client message EmitRetracted $jid $ts }
    }

    # =====================================================================
    # Reads and TTL (§1.6, §1.7)
    # =====================================================================

    # <read max_date>: our messages up to it were read; their TTL starts.
    method OnRead {jid child} {
        $self Owned $jid
        set max [::tacky::xmpp::client::mtproto::int [xsearch $child -get @max_date]]
        if {$max eq ""} { Fail bad-request }
        $self PeerRead $jid {} $max
        $self Save $jid
    }

    # The peer read ours: by random_ids (the legacy action) or up to a date.
    method PeerRead {jid rids max} {
        set newest ""
        set newestTs 0
        dict for {rid m} [dict get $Chats $jid msgs] {
            if {[dict get $m dir] ne "out"} continue
            if {!(($max ne "" && [dict get $m date] > 0 && [dict get $m date] <= $max) || $rid in $rids)} continue
            if {[dict get $m ts] > $newestTs} {
                set newestTs [dict get $m ts]
                set newest $rid
            }
            if {[dict get $m ttl] > 0 && [dict get $m expires] == 0} {
                $self StartTtl $jid $rid
            }
        }
        if {$newest ne ""} {
            foreach r [$client message messagestore markRemoteStatus $jid $newest read] {
                $client emit message <Status> -jid $jid -timestamp [dict get $r timestamp] \
                    -remote_status [dict get $r remote_status]
            }
        }
    }

    method StartTtl {jid rid} {
        set m [dict get $Chats $jid msgs $rid]
        set at [expr {[tacky::clock milliseconds] + 1000 * [dict get $m ttl]}]
        dict set Chats $jid msgs $rid expires $at
        $self ArmTtl $jid $rid $at
        # The row's expires_at now runs (RowTimer): the host told.
        catch {$client message EmitMessagePatch $jid [dict get $m ts]}
    }

    # A row's self-destruct timer, for messagestore's rows (Message.ttl,
    # and Message.expires_at in microseconds once it runs): {} for none.
    method RowTimer {jid rid} {
        if {![dict exists $Chats $jid msgs $rid]} { return {} }
        set m [dict get $Chats $jid msgs $rid]
        set out {}
        if {[dict get $m ttl] > 0} { dict set out ttl [dict get $m ttl] }
        if {[dict get $m expires] > 0} { dict set out expires_at [expr {[dict get $m expires] * 1000}] }
        return $out
    }

    method ArmTtl {jid rid at} {
        set key [list $jid $rid]
        if {[dict exists $TtlTimers $key]} { tacky::clock after cancel [dict get $TtlTimers $key] }
        dict set TtlTimers $key [tacky::clock after [expr {max(0, $at - [tacky::clock milliseconds])}] \
            [mymethod Expire $jid $rid]]
    }

    method ArmAllTtl {} {
        dict for {jid c} $Chats {
            dict for {rid m} [dict get $c msgs] {
                if {[dict get $m expires] > 0} { $self ArmTtl $jid $rid [dict get $m expires] }
            }
        }
    }

    method CancelTtlOf {jid rid} {
        set key [list $jid $rid]
        if {[dict exists $TtlTimers $key]} {
            tacky::clock after cancel [dict get $TtlTimers $key]
            dict unset TtlTimers $key
        }
    }

    method CancelTtl {jid} {
        dict for {key id} $TtlTimers {
            if {[lindex $key 0] eq $jid} {
                tacky::clock after cancel $id
                dict unset TtlTimers $key
            }
        }
    }

    # A message's time is up: its row retracted here, what it said kept as
    # its history (rule 10); nothing is sent, each side does its own (§1.6).
    method Expire {jid rid} {
        dict unset TtlTimers [list $jid $rid]
        if {![dict exists $Chats $jid]} return
        set gone [$self RetractByRid $jid [list $rid]]
        $self Save $jid
        $self EmitRetracted $jid $gone
    }

    # message mark_displayed on a secret chat: the read point here, the
    # server-side read to the peer (once per newer date), the TTL of every
    # incoming message up to it started.
    method Displayed {jid ts} {
        $client message AdvanceOwnRead $jid $ts
        if {![dict exists $Chats $jid]} return
        set c [dict get $Chats $jid]
        set maxDate 0
        set changed 0
        dict for {rid m} [dict get $c msgs] {
            if {[dict get $m dir] ne "in" || [dict get $m ts] > $ts} continue
            if {[dict get $m date] > $maxDate} { set maxDate [dict get $m date] }
            if {[dict get $m ttl] > 0 && [dict get $m expires] == 0} {
                $self StartTtl $jid $rid
                set changed 1
            }
        }
        if {[dict get $c state] eq "ready" && $maxDate > [dict get $c read_sent]} {
            dict set Chats $jid read_sent $maxDate
            set changed 1
            if {[$self Direct $jid]} {
                $self DirectIq $jid read [list -max_date $maxDate]
            } else {
                $self Iq set $jid [j read -ns $::tacky::xmpp::client::mtproto::NS -max_date $maxDate] \
                    [list apply {{args} {}}]
            }
        }
        if {$changed} { $self Save $jid }
    }

    # message chat_state: composing is typing, anything else stops it;
    # sent only on a change and only to a ready chat of ours.
    method ChatState {jid state} {
        if {![dict exists $Chats $jid] || [dict get $Chats $jid state] ne "ready"} return
        set on [expr {$state eq "composing" ? "true" : "false"}]
        if {[dict getdef $TypingSent $jid false] eq $on} return
        dict set TypingSent $jid $on
        if {[$self Direct $jid]} {
            $self DirectIq $jid typing [list -on $on]
            return
        }
        $self Iq set $jid [j typing -ns $::tacky::xmpp::client::mtproto::NS -on $on] \
            [list apply {{args} {}}]
    }

    # =====================================================================
    # Outbound messages (routed here by message.tcl)
    # =====================================================================

    # message.tcl's words for what it refuses, as the errorcode's last word.
    method RefuseWrite {what} {
        set word [dict getdef {"a reaction" reaction "an album" album forwarding forward
            "a file" file} $what $what]
        return -code error -errorcode [list MTPROTO REFUSED $word] \
            "$what is not available in a Telegram secret chat"
    }

    # A write to a chat this device does not hold is refused before any row
    # is made: {MTPROTO NOT_OWNER} for one another device owns.
    method Held {jid} {
        if {[dict exists $Chats $jid]} return
        if {[dict exists $Elsewhere $jid]} {
            return -code error -errorcode {MTPROTO NOT_OWNER} \
                "the Telegram secret chat $jid is owned by another device ([dict get $Elsewhere $jid owner])"
        }
        return -code error -errorcode {MTPROTO NO_CHAT} "no Telegram secret chat $jid"
    }

    # Why nothing can go to the chat now, or "".
    method NotReady {jid} {
        if {![$self Enabled]} { return disabled }
        if {![dict exists $Chats $jid]} { return "no chat" }
        set st [dict get $Chats $jid state]
        if {$st ne "ready"} { return $st }
        if {[dict get $Chats $jid engine] eq ""} { return "no key" }
        return ""
    }

    # The chat's TTL for a message; a medium with a duration lives at
    # least that long (§1.6).
    method TtlFor {jid {duration 0}} {
        set ttl [dict get $Chats $jid ttl]
        if {$ttl > 0 && $duration > 0} { set ttl [expr {max($duration + 1, $ttl)}] }
        return $ttl
    }

    # The random_id of the row a reply names, or "".
    method ReplyRid {jid replyTs} {
        if {$replyTs eq "" || $replyTs == 0} { return "" }
        set row ""
        catch {set row [$client message messagestore rowAt $jid $replyTs]}
        if {$row eq ""} { return "" }
        set rid [dict get $row origin_id]
        expr {[string is entier -strict $rid] ? $rid : ""}
    }

    # message send on a secret chat: the row first, then the sealed <send>;
    # the result's date marks it sent, an error fails it (fail_reason
    # mtproto) and a retry sends the same random_id and data again.
    method Send {args} {
        array set opts {-body "" -reply_to_ts "" -location "" -sticker "" -silent 0}
        array set opts $args
        set jid $opts(-chat)
        # Sent quietly (silent-0.md): the sealed message's own silent flag
        # and the <send silent='true'/> the gateway maps to Telegram's.
        set silent [expr {[string is true -strict $opts(-silent)] && $opts(-silent) ? 1 : 0}]
        if {$opts(-location) ne ""} { $self RefuseWrite location }
        $self Held $jid
        if {$opts(-sticker) ne ""} {
            return [$self SendSticker $jid $opts(-sticker) $silent]
        }
        set ts [tacky::clock microseconds]
        set why [$self NotReady $jid]
        set rid [::tacky::xmpp::client::mtproto::rand64]
        set data ""
        set fp ""
        set replyRid [$self ReplyRid $jid $opts(-reply_to_ts)]
        if {$why eq ""} {
            set msg [dict create _ decryptedMessage random_id $rid ttl [$self TtlFor $jid] \
                message $opts(-body)]
            if {$replyRid ne ""} { dict set msg reply_to_random_id $replyRid }
            if {$silent} { dict set msg silent 1 }
            if {[catch {::tacky::xmpp::client::mtproto::flat [::tacky::xmpp::mtproto::send [dict get $Chats $jid engine] $msg]} r]} {
                set why "seal: $r"
            } else {
                dict set Chats $jid engine [dict get $r state]
                set data [dict get $r data]
                set rid [dict get $r random_id]
                set fp [dict getdef [$self Describe $jid] fp ""]
            }
        }
        set row [$self OwnRow $jid $ts $rid $opts(-body) $why $fp $replyRid]
        dict set row silent $silent
        $client message messagestore store [list $row]
        $client message HandleInsertion $jid [list $ts] 1
        if {$why ne ""} {
            return -code error -errorcode [expr {$why eq "disabled" ? {MTPROTO REFUSED disabled} : {MTPROTO NOT_READY}}] \
                "the Telegram secret chat is not ready: $why"
        }
        dict set Chats $jid pending $rid [dict create kind send data [binary encode base64 $data] ts $ts file "" \
            silent $silent]
        $self Save $jid
        $self Enqueue $jid [dict create kind send rid $rid data $data silent $silent \
            cmd [mymethod OnSent $jid $rid $ts]]
        return $ts
    }

    method OwnRow {jid ts rid body why fp replyRid} {
        set me [$client cget -jid]
        set row [dict create timestamp $ts chat_jid $jid \
            from_jid [jid norm [jid bare $me]] from_resource [jid resource $me] body $body \
            server_id "" own_id $ts origin_id $rid reply_id "" reply_to "" raw_xml "" \
            server_status [expr {$why eq "" ? "pending" : "failed"}] encryption mtproto \
            sender_fp $fp fail_reason [expr {$why eq "" ? "" : "mtproto"}]]
        if {$replyRid ne ""} {
            set target ""
            catch {set target [$client message messagestore rowByTarget $jid $replyRid]}
            dict set row reply_id $replyRid
            if {$target ne ""} { dict set row reply_to [dict get $target from_jid] }
        }
        return $row
    }

    method OnSent {jid rid ts verdict answer} {
        if {![dict exists $Chats $jid]} return
        if {$verdict ne "ok"} {
            jlog inform "mtproto: a message to $jid was refused: [ErrorText $answer]"
            $client message MarkOutgoingFailed $jid $ts mtproto 0 [ErrorText $answer]
            return
        }
        set ns [expr {[$self Direct $jid] ? $::tacky::xmpp::client::mtproto::NS_DIRECT
                      : $::tacky::xmpp::client::mtproto::NS}]
        set sent [xsearch $answer sent -ns $ns -get node]
        set date ""
        if {$sent ne ""} { set date [::tacky::xmpp::client::mtproto::int [xsearch $sent -get @date]] }
        if {$date eq ""} { set date [tacky::clock seconds] }
        set p [dict getdef [dict get $Chats $jid pending] $rid {}]
        dict unset Chats $jid pending $rid
        set ttl [$self TtlFor $jid [dict getdef $p duration 0]]
        $self Track $jid $rid [dict create ts $ts dir out date $date ttl $ttl expires 0 \
            file [dict getdef $p file ""]]
        set f [expr {$sent eq "" ? "" : [xsearch $sent file -get node]}]
        if {$f ne "" && [dict getdef $p file ""] ne ""} {
            $self SentFile $jid $rid $ts $p $f
        } elseif {[$self Direct $jid] && [dict getdef $p file ""] ne ""} {
            $self SentDirectFile $jid $rid $ts $p
        }
        $self Save $jid
        $client message ConfirmOwnIds [list $ts]
    }

    # message.tcl RetrySend: the same random_id and sealed data again (the
    # gateway answers a repeat with its first result); a row whose data is
    # gone (a chat ended since) fails.
    method Resend {msg} {
        set jid [dict get $msg chat_jid]
        set ts [dict get $msg own_id]
        set rid [dict getdef $msg origin_id ""]
        if {$rid eq ""} {
            set row ""
            catch {set row [$client message messagestore rowAt $jid [dict get $msg timestamp]]}
            if {$row ne ""} { set rid [dict get $row origin_id] }
        }
        if {[$self NotReady $jid] ne "" || ![dict exists $Chats $jid pending $rid]} {
            $client message MarkOutgoingFailed $jid $ts mtproto
            return
        }
        foreach e [dict getdef $Outq $jid {}] {
            if {[dict get $e rid] eq $rid} return
        }
        set p [dict get $Chats $jid pending $rid]
        catch {$client message messagestore retryPending $jid [dict get $msg timestamp]}
        $self Enqueue $jid [dict create kind send rid $rid \
            data [binary decode base64 [dict get $p data]] file [dict get $p file] \
            silent [dict getdef $p silent 0] cmd [mymethod OnSent $jid $rid $ts]]
    }

    # message retract on a secret chat: DeleteMessages for both sides (the
    # peer's app deletes it, as Telegram's do), the row retracted here with
    # its history kept (rule 10).
    method Retract {args} {
        array set opts $args
        set jid $opts(-chat)
        set why [$self NotReady $jid]
        if {$why ne ""} {
            return -code error -errorcode {MTPROTO NOT_READY} "the Telegram secret chat is not ready: $why"
        }
        set row [$client message messagestore rowAt $jid $opts(-timestamp)]
        if {$row eq "" || [dict get $row kind] ne "message"} return
        set rid [dict get $row origin_id]
        if {![string is entier -strict $rid]} return
        set r [::tacky::xmpp::client::mtproto::flat [::tacky::xmpp::mtproto::delete [dict get $Chats $jid engine] [list $rid]]]
        dict set Chats $jid engine [dict get $r state]
        set gone [$self RetractByRid $jid [list $rid]]
        dict unset Chats $jid pending $rid
        $self Save $jid
        $self SendAll $jid [list $r]
        $self EmitRetracted $jid $gone
    }

    # =====================================================================
    # Files (§1.9, §2.5)
    # =====================================================================

    # message send_file on a secret chat: the row first, the file AES-IGE
    # encrypted to a temporary file under a fresh key and iv, the ciphertext
    # uploaded through the account's own upload service, then the sealed
    # message with its media and <file url size key_fingerprint mime/>.
    method SendFile {args} {
        array set opts {-path "" -url "" -name "" -size "" -mime "" -thumb "" -thumb-width 0
            -thumb-height 0 -kind "" -duration 0 -width 0 -height 0 -desc "" -sticker 0 -caption "" \
            -silent 0}
        array set opts $args
        set jid $opts(-chat)
        set silent [expr {[string is true -strict $opts(-silent)] && $opts(-silent) ? 1 : 0}]
        $self Held $jid
        if {$opts(-path) eq ""} { $self RefuseWrite "a file without a path" }
        if {![file isfile $opts(-path)] || [file size $opts(-path)] == 0} {
            error "send_file: the file is empty or not readable: [file tail $opts(-path)]"
        }
        set ts [tacky::clock microseconds]
        set why [$self NotReady $jid]
        set att [ShareAttachment -path $opts(-path) -name $opts(-name) -mime $opts(-mime) \
            -thumb $opts(-thumb) -thumb-width $opts(-thumb-width) -thumb-height $opts(-thumb-height) \
            -kind $opts(-kind) -duration $opts(-duration) -width $opts(-width) \
            -height $opts(-height) -desc $opts(-desc)]
        if {$opts(-mime) ne ""} { dict set att mime $opts(-mime) }
        if {$opts(-name) ne ""} { dict set att name $opts(-name) }
        set rid [::tacky::xmpp::client::mtproto::rand64]
        set row [$self OwnRow $jid $ts $rid $opts(-caption) $why "" ""]
        dict set row server_status [expr {$why eq "" ? "uploading" : "failed"}]
        dict set row attachments [list [dict replace $att url ""]]
        if {$opts(-sticker)} { dict set row sticker 1 }
        dict set row silent $silent
        $client message messagestore store [list $row]
        $client message HandleInsertion $jid [list $ts] 1
        if {$why ne ""} {
            return -code error -errorcode {MTPROTO NOT_READY} "the Telegram secret chat is not ready: $why"
        }
        $self FileJob $jid $ts $rid $att $opts(-path) $opts(-sticker) $opts(-caption) $silent
        return $ts
    }

    # The file at PATH encrypted and uploaded for the row at TS, then sent
    # (OnFileUp) as the message RID.
    method FileJob {jid ts rid att path sticker caption {silent 0}} {
        if {[catch {$self EncryptFile $path} enc]} {
            $client message FailUpload $jid $ts $ts "encrypt: $enc"
            return
        }
        lassign $enc tmp key iv size
        set job [dict create rid $rid ts $ts att $att key $key iv $iv size $size tmp $tmp \
            sticker $sticker caption $caption silent $silent]
        $client file upload -id $ts -path $tmp -encrypt 0 \
            -command [mymethod OnFileUp $jid $job] -onerror [mymethod OnFileUpError $jid $job]
    }

    # message retry_upload on a secret chat's failed file: the same row
    # uploading again from its local copy, as message.tcl does for any
    # chat's (nothing is deleted, rule 10).
    method RetryUpload {jid ts} {
        set row [$client message messagestore rowAt $jid $ts]
        if {$row eq "" || [dict get $row server_status] ne "failed"} return
        set att [lindex [dict getdef $row attachments {}] 0]
        set path [dict getdef $att path ""]
        if {$path eq "" || ![file isfile $path]} {
            error "retry_upload: the file is no longer here"
        }
        set why [$self NotReady $jid]
        if {$why ne ""} {
            return -code error -errorcode {MTPROTO NOT_READY} "the Telegram secret chat is not ready: $why"
        }
        set rid [dict get $row origin_id]
        if {![string is entier -strict $rid]} { set rid [::tacky::xmpp::client::mtproto::rand64] }
        $client message messagestore markUploading $jid [dict get $row own_id]
        $client emit message <Status> -jid $jid -timestamp $ts -server_status uploading -fail_reason ""
        $self FileJob $jid $ts $rid $att $path [dict getdef $row sticker 0] [dict get $row body] \
            [dict getdef $row silent 0]
    }

    # A sticker (stickers send): its bytes fetched or found, then sent as a
    # document with documentAttributeSticker.
    method SendSticker {jid sticker {silent 0}} {
        set att [dict getdef $sticker attachment {}]
        set url [dict getdef $att url ""]
        if {$url eq ""} { $self RefuseWrite "a sticker with no source" }
        set why [$self NotReady $jid]
        if {$why ne ""} {
            return -code error -errorcode {MTPROTO NOT_READY} "the Telegram secret chat is not ready: $why"
        }
        set ts [tacky::clock microseconds]
        $client file download -url $url -command [mymethod OnStickerBytes $jid $att $silent]
        return $ts
    }

    method OnStickerBytes {jid att silent path} {
        if {$path eq "" || ![file isfile $path]} {
            $self EmitError $jid "the sticker could not be fetched"
            return
        }
        catch {$self SendFile -chat $jid -path $path -mime [dict getdef $att mime image/webp] \
            -name sticker[file extension $path] -width [dict getdef $att width 0] \
            -height [dict getdef $att height 0] -sticker 1 -silent $silent}
    }

    method OnFileUpError {jid job why} {
        file delete -- [dict get $job tmp]
        $client message FailUpload $jid [dict get $job ts] [dict get $job ts] $why
    }

    method OnFileUp {jid job url} {
        file delete -- [dict get $job tmp]
        set ts [dict get $job ts]
        if {$url eq ""} {
            $client message FailUpload $jid $ts $ts "upload failed"
            return
        }
        set why [$self NotReady $jid]
        if {$why ne ""} {
            $client message MarkOutgoingFailed $jid $ts mtproto 0 $why
            return
        }
        set att [dict get $job att]
        set media [$self OutboundMedia $att [dict get $job key] [dict get $job iv] [dict get $job sticker]]
        set duration [dict getdef $att duration 0]
        if {![string is entier -strict $duration]} { set duration 0 }
        set msg [dict create _ decryptedMessage random_id [dict get $job rid] \
            ttl [$self TtlFor $jid $duration] message [dict get $job caption] media $media]
        set silent [dict getdef $job silent 0]
        if {$silent} { dict set msg silent 1 }
        if {[catch {::tacky::xmpp::client::mtproto::flat [::tacky::xmpp::mtproto::send [dict get $Chats $jid engine] $msg]} r]} {
            $client message MarkOutgoingFailed $jid $ts mtproto 0 "seal: $r"
            return
        }
        dict set Chats $jid engine [dict get $r state]
        set rid [dict get $r random_id]
        set fp [::tacky::mtproto::file_fingerprint [dict get $job key] [dict get $job iv]]
        set fileEl [dict create url $url size [dict get $job size] key_fingerprint $fp \
            mime [dict get $att mime]]
        dict set Chats $jid pending $rid [dict create kind send data [binary encode base64 [dict get $r data]] \
            ts $ts file $fileEl duration $duration name [dict get $att name] mime [dict get $att mime] \
            key [binary encode base64 [dict get $job key]] iv [binary encode base64 [dict get $job iv]] \
            plain_size [dict get $att size] silent $silent]
        $self Save $jid
        $client message messagestore markUploaded $jid $ts [dict get $job caption] "" \
            [list [dict replace $att url ""]] mtproto
        $client emit message <Status> -jid $jid -timestamp $ts -server_status pending
        $self Enqueue $jid [dict create kind send rid $rid data [dict get $r data] file $fileEl \
            silent $silent cmd [mymethod OnSent $jid $rid $ts]]
    }

    # The media dict of a file we send (§3.3): a photo for a JPEG or PNG
    # with its size, else a document with its attributes.
    method OutboundMedia {att key iv sticker} {
        set mime [dict get $att mime]
        set thumb ""
        set tw 0
        set th 0
        if {[regexp {^data:image/jpeg;base64,(.*)$} [dict getdef $att thumb ""] -> b]
                && ![catch {binary decode base64 $b} bytes] && [string length $bytes] <= 65536} {
            set thumb $bytes
            set tw [dict getdef $att thumb_width 0]
            set th [dict getdef $att thumb_height 0]
        }
        set w [dict getdef $att width 0]
        set h [dict getdef $att height 0]
        set size [dict get $att size]
        if {!$sticker && $mime in {image/jpeg image/png} && $w > 0 && $h > 0} {
            return [dict create _ decryptedMessageMediaPhoto thumb $thumb thumb_w $tw thumb_h $th \
                w $w h $h size $size key $key iv $iv caption ""]
        }
        set attrs [list [dict create _ documentAttributeFilename file_name [dict get $att name]]]
        set kind [dict getdef $att kind ""]
        set duration [dict getdef $att duration 0]
        if {[string match video/* $mime]} {
            lappend attrs [dict create _ documentAttributeVideo round_message \
                [expr {$kind eq "video_note"}] duration $duration w $w h $h]
        } elseif {[string match audio/* $mime] || $kind eq "voice"} {
            lappend attrs [dict create _ documentAttributeAudio voice [expr {$kind eq "voice"}] \
                duration $duration]
        } elseif {$w > 0 && $h > 0} {
            lappend attrs [dict create _ documentAttributeImageSize w $w h $h]
        }
        if {$mime eq "image/gif" || $kind eq "animation"} {
            lappend attrs [dict create _ documentAttributeAnimated]
        }
        if {$sticker} {
            lappend attrs [dict create _ documentAttributeSticker alt "" \
                stickerset [dict create _ inputStickerSetEmpty]]
        }
        dict create _ decryptedMessageMediaDocument thumb $thumb thumb_w $tw thumb_h $th \
            mime_type $mime size $size key $key iv $iv attributes $attrs caption ""
    }

    # The <sent/>'s <file/>: our row's attachment takes the mtproto: url
    # and the reference is kept, so this device can fetch it again too.
    method SentFile {jid rid ts p f} {
        lassign [xsearch $f -get {@id @access_hash @size @dc_id @key_fingerprint}] id hash size dc kfp
        set id [::tacky::xmpp::client::mtproto::int $id]
        if {$id eq ""} return
        set url "mtproto:$id/[::tacky::xmpp::client::mtproto::chat_tag $jid]/[dict get $p name]"
        $store commit [list [::tacky::core::storage::op_mtproto_file_put $accountId [dict create \
            chat_jid $jid tg_id $id random_id $rid access_hash [::tacky::xmpp::client::mtproto::int $hash] \
            dc_id [::tacky::xmpp::client::mtproto::int $dc] size [::tacky::xmpp::client::mtproto::int $size] \
            key_fingerprint [::tacky::xmpp::client::mtproto::int $kfp] kind encrypted \
            key [binary decode base64 [dict get $p key]] iv [binary decode base64 [dict get $p iv]] \
            plain_size [dict get $p plain_size] mime [dict get $p mime] name [dict get $p name] url $url]]]
        set row [$client message messagestore rowAt $jid $ts]
        if {$row eq ""} return
        set atts [lmap a [dict getdef $row attachments {}] { dict replace $a url $url }]
        $client message messagestore setP2pRow $jid $ts -attachments $atts
        $client message EmitMessagePatch $jid $ts
    }

    # A direct chat's file of ours, taken by the peer's device: our row's
    # attachment takes an mtproto: url under the message's random_id and
    # the reference keeps the ciphertext's url, so this device can fetch
    # it again too (the local copy aside).
    method SentDirectFile {jid rid ts p} {
        set f [dict get $p file]
        set url "mtproto:$rid/[::tacky::xmpp::client::mtproto::chat_tag $jid]/[dict get $p name]"
        $store commit [list [::tacky::core::storage::op_mtproto_file_put $accountId [dict create \
            chat_jid $jid tg_id $rid random_id $rid size [dict get $f size] \
            key_fingerprint [dict get $f key_fingerprint] kind encrypted \
            key [binary decode base64 [dict get $p key]] iv [binary decode base64 [dict get $p iv]] \
            plain_size [dict get $p plain_size] mime [dict get $p mime] name [dict get $p name] \
            url $url source [dict get $f url]]]]
        set row [$client message messagestore rowAt $jid $ts]
        if {$row eq ""} return
        set atts [lmap a [dict getdef $row attachments {}] { dict replace $a url $url }]
        $client message messagestore setP2pRow $jid $ts -attachments $atts
        $client message EmitMessagePatch $jid $ts
    }

    # {tmp key iv size}: the file AES-256-IGE encrypted whole under a fresh
    # key and iv, padded with random bytes to a multiple of 16, streamed.
    method EncryptFile {path} {
        set key [::tacky::crypto::random 32]
        set iv [::tacky::crypto::random 32]
        set tmp [file join [$client cget -cache-dir] attachments upload \
            "[tacky::clock microseconds][::tacky::xmpp::client::mtproto::rand32].bin"]
        file mkdir [file dirname $tmp]
        set h [::tacky::mtproto::ige_new $key $iv encrypt]
        set in [open $path rb]
        set out [open $tmp wb]
        try {
            set size 0
            while 1 {
                set chunk [read $in $::tacky::xmpp::client::mtproto::CHUNK]
                set n [string length $chunk]
                incr size $n
                if {[eof $in]} {
                    set pad [expr {(16 - $n % 16) % 16}]
                    if {$pad} { append chunk [::tacky::crypto::random $pad] }
                    if {[string length $chunk]} {
                        puts -nonewline $out [::tacky::mtproto::ige_update $h $chunk]
                    }
                    break
                }
                puts -nonewline $out [::tacky::mtproto::ige_update $h $chunk]
            }
        } finally {
            close $in
            close $out
            ::tacky::mtproto::ige_free $h
        }
        list $tmp $key $iv [file size $tmp]
    }

    # file.tcl's download of an mtproto: url: the gateway asked for the
    # ciphertext's https url (<file/> get), the key's fingerprint checked
    # against the reference first. CMD hears {ok {url U key K iv I size N
    # kind encrypted|document}} or {error TEXT}.
    method FetchFile {url cmd} {
        set id [::tacky::xmpp::client::mtproto::url_id $url]
        set f ""
        if {$id ne ""} { catch {set f [$store mtproto_file $accountId $url]} }
        if {$f eq ""} {
            {*}$cmd error "no such file in a Telegram secret chat"
            return
        }
        set jid [dict get $f chat_jid]
        if {[$self NotReady $jid] ni {"" ended}} {
            {*}$cmd error "the Telegram secret chat is not ready"
            return
        }
        set encrypted [expr {[dict get $f kind] eq "encrypted"}]
        if {$encrypted && [catch {::tacky::mtproto::file_fingerprint \
                [dict get $f key] [dict get $f iv]} fp] || ($encrypted && $fp != [dict get $f key_fingerprint])} {
            {*}$cmd error "the file's key does not match its fingerprint"
            return
        }
        if {[dict getdef $f source ""] ne ""} {
            # A direct chat's file: the ciphertext is at the url the
            # sender's device named; no gateway to ask.
            {*}$cmd ok [dict create url [dict get $f source] key [dict get $f key] \
                iv [dict get $f iv] size [dict get $f plain_size] kind encrypted]
            return
        }
        set attrs [list -ns $::tacky::xmpp::client::mtproto::NS -id $id \
            -access_hash [dict get $f access_hash] -dc_id [dict get $f dc_id] -size [dict get $f size]]
        if {!$encrypted} { lappend attrs -kind document }
        $self Iq get $jid [j file {*}$attrs] [mymethod OnFileUrl $f $cmd]
    }

    method OnFileUrl {f cmd verdict answer} {
        if {$verdict ne "ok"} {
            {*}$cmd error "the gateway could not fetch the file: [ErrorText $answer]"
            return
        }
        # The url is a slot of the user's own upload service, which the
        # account's own files use too: https, or http where the service
        # gives that (a test rig's). It holds ciphertext only, or for a
        # document Telegram's own plaintext of it.
        set url [xsearch $answer file -ns $::tacky::xmpp::client::mtproto::NS -get @url]
        if {![string match -nocase https://* $url] && ![string match -nocase http://* $url]} {
            {*}$cmd error "the gateway answered no http(s) url"
            return
        }
        {*}$cmd ok [dict create url $url key [dict get $f key] iv [dict get $f iv] \
            size [dict get $f plain_size] kind [dict get $f kind]]
    }

    # The plaintext size the reference of an mtproto: url records, or "".
    method PlainSize {url} {
        set f ""
        catch {set f [$store mtproto_file $accountId $url]}
        if {$f eq ""} { return "" }
        dict get $f plain_size
    }

    # The plaintext of the downloaded ciphertext at PART, in memory (AES-256-
    # IGE, cut to the plaintext's size): file.tcl keeps it at rest as the
    # mode says, sealed under GCM by default, so nothing decrypted is
    # written here.
    method OpenFile {part key iv size} {
        set fh [open $part rb]
        try { set ct [read $fh] } finally { close $fh }
        if {[string length $ct] % 16} {
            error "the ciphertext is not a multiple of 16 bytes"
        }
        if {[string length $ct] < $size} { error "the file is shorter than its size" }
        set h [::tacky::mtproto::ige_new $key $iv decrypt]
        try {
            set plain [::tacky::mtproto::ige_update $h $ct]
        } finally {
            ::tacky::mtproto::ige_free $h
        }
        string range $plain 0 [expr {$size - 1}]
    }

    # =====================================================================
    # The nudge (§2.6)
    # =====================================================================

    # A <message> carrying <notice xmlns=NS chat=C/> from a gateway's user:
    # mtproto <Nudge>, no text row (client.tcl's message chain).
    method OnMessage {stanza} {
        if {[dict get $stanza tag] ne "message"} { return 0 }
        set jid [$self NoticeChat $stanza]
        if {$jid eq ""} { return 0 }
        $client emit mtproto <Nudge> -chat $jid -peer [$self PeerOf $jid]
        return 1
    }

    # An archived nudge is no row; it was told when it came (or the chat's
    # items have been delivered since), so it tells nothing now.
    method claimsArchived {node} {
        expr {[$self NoticeChat $node] ne ""}
    }

    # The secret chat a gateway's nudge names, or "" for a message that is
    # none: only a non-groupchat message from a transport's user carries
    # one, so a contact or a room occupant cannot hide a message others
    # see behind a <notice/>. A nudge of version 1 comes from the chat's
    # own JID (mtproto-e2e-1.md, "The nudge"); one of version 0 from the
    # contact, the chat its <notice chat='C'/> (an old one in the archive).
    method NoticeChat {stanza} {
        # The element first: the setting is a store read, and nearly no
        # message carries one (every archived result asks, message.tcl
        # SecretArchived).
        set n [xsearch $stanza notice -ns $::tacky::xmpp::client::mtproto::NS -get node]
        set v0 [expr {$n eq ""}]
        if {$v0} {
            set n [xsearch $stanza notice -ns $::tacky::xmpp::client::mtproto::NS0 -get node]
        }
        if {$n eq "" || [xsearch $stanza -get @type] eq "groupchat"} { return "" }
        if {![$self Enabled]} { return "" }
        set raw [xsearch $stanza -get @from]
        if {![jid valid $raw]} { return "" }
        set from [jid norm [jid bare $raw]]
        if {[string first @ $from] < 0
                || [catch {$client roster transportUser $from} t] || !$t} {
            return ""
        }
        if {$v0} {
            set chat [xsearch $n -get @chat]
            if {![regexp {^-?[0-9]{1,11}$} $chat]} { return "" }
            return [ChatJid $from $chat]
        }
        set p [ParseChat $from]
        if {![llength $p]} { return "" }
        ChatJid {*}$p
    }

    # =====================================================================
    # Connection
    # =====================================================================

    # Each gateway we have chats with hears <resume/> and answers this
    # device's chats: one of ours it no longer lists ended (gateway);
    # every gateway of the roster is asked its <chats/> (the ones owned
    # elsewhere) and its disco#info once. The engines' timers start.
    method OnReady {args} {
        set Live 1
        if {![$self Enabled]} return
        set gws {}
        dict for {jid c} $Chats {
            if {[dict get $c gw] eq ""} continue
            if {[dict get $c state] in {requested ready}} { dict set gws [dict get $c gw] 1 }
        }
        foreach gw [dict keys $gws] {
            $self Iq set $gw [j resume -ns $::tacky::xmpp::client::mtproto::NS] \
                [mymethod OnResumed $gw]
        }
        foreach gw [$self Gateways] {
            if {![dict exists $DomainFeat $gw]} { $self DiscoDomain $gw "" }
        }
        set Stalled [dict create]
        dict for {jid q} $Outq { $self Pump $jid }
        $self ScheduleTick
    }

    # A contact's presence changed: a direct chat's queue held for one of
    # its devices goes again once that device is online (rule 11).
    method OnPresence {args} {
        if {![dict exists $args -jid] || ![dict size $Stalled]} return
        set bare [jid norm [dict get $args -jid]]
        foreach jid [dict keys $Stalled] {
            if {![dict exists $Chats $jid] || [dict get $Chats $jid peer] ne $bare} continue
            if {[$self DeviceOnline [dict get $Chats $jid device]]} { $self Unstall $jid }
        }
    }

    method DeviceOnline {full} {
        set res [jid resource $full]
        if {[catch {$client presence resources -jid [jid bare $full]} rs] || ![dict exists $rs $res]} {
            return 0
        }
        expr {[dict getdef [dict get $rs $res] show available] ne "offline"}
    }

    method Unstall {jid} {
        dict unset Stalled $jid
        $self Pump $jid
    }

    method OnDisconnect {args} {
        set Live 0
        set Busy [dict create]
        set Accepting [dict create]
        set TypingSent [dict create]
        set Stalled [dict create]
        if {$TickTimer ne ""} { tacky::clock after cancel $TickTimer; set TickTimer "" }
    }

    # The transports of the roster (items with no @ we are subscribed to).
    method Gateways {} {
        set out {}
        if {[catch {$client roster get} items]} { return {} }
        foreach it $items {
            set j [dict getdef $it jid ""]
            if {$j eq "" || [string first @ $j] >= 0 || [string first / $j] >= 0} continue
            if {[dict getdef $it subscription ""] in {to both}} { lappend out $j }
        }
        return $out
    }

    # With a $cmd (the user starting a chat) the gateway is asked again,
    # not answered from what it said to another module this session.
    method DiscoDomain {gw cmd} {
        ::tacky::disco::ask $client $gw [mymethod OnDomainInfo $gw $cmd] -fresh [expr {$cmd ne ""}]
    }

    method OnDomainInfo {gw cmd stanza} {
        dict unset DomainAsking $gw
        set has 0
        if {[xsearch $stanza -get @type] eq "result"} {
            foreach f [xsearch $stanza query feature -gather @var] {
                if {$f eq $::tacky::xmpp::client::mtproto::NS} { set has 1 }
            }
            dict set DomainFeat $gw $has
            if {$has} {
                $self Iq get $gw [j chats -ns $::tacky::xmpp::client::mtproto::NS] [mymethod OnChats $gw]
            }
        }
        if {$cmd ne ""} { {*}$cmd $has }
    }

    method OnResumed {gw verdict answer} {
        if {$verdict ne "ok"} {
            jlog inform "mtproto: $gw would not resume: [ErrorText $answer]"
            return
        }
        set listed [$self ChatsOf $gw $answer]
        dict for {jid c} $Chats {
            if {[dict get $c gw] ne $gw || [dict get $c state] ni {requested ready}} continue
            if {![dict exists $listed $jid]} { $self Ended $jid gateway 0 }
        }
    }

    method OnChats {gw verdict answer} {
        if {$verdict ne "ok"} return
        dict for {jid o} $Elsewhere {
            lassign [ParseChat $jid] peer
            if {[jid domain $peer] eq $gw} { dict unset Elsewhere $jid }
        }
        dict for {jid o} [$self ChatsOf $gw $answer] {
            if {[dict exists $Chats $jid]} continue
            if {[dict get $o state] eq "discarded" || [dict get $o owner] eq ""} continue
            if {[dict get $o owner] eq [$self OwnResource]} continue
            dict set Elsewhere $jid $o
        }
    }

    # chat JID -> {chat peer owner state date} of a <chats/> answer.
    method ChatsOf {gw stanza} {
        set out [dict create]
        foreach ch [xsearch $stanza chats chat -gather node] {
            lassign [xsearch $ch -get {@id @peer @owner @state @date}] id peer owner state date
            if {![regexp {^-?[0-9]{1,11}$} $id] || $peer eq ""} continue
            set bare [expr {[string first @ $peer] >= 0 ? $peer : "$peer@$gw"}]
            if {[catch {jid norm $bare} bare]} continue
            dict set out [ChatJid $bare $id] [dict create chat $id peer $bare owner $owner \
                state $state date $date]
        }
        return $out
    }

    # A RequestKey of ours that no AcceptKey answered within REKEY_TIMEOUT
    # is given up: AbortKey to the peer and the exchange forgotten, the old
    # key kept (the engine starts another when one is due). Telegram for
    # Android has no such timer; without one, a peer that lost our request
    # would leave the chat on its first key for good. Only the requester's
    # exchange times out: an accepter has sent AcceptKey, after which the
    # protocol has no AbortKey, and waits for the requester's CommitKey.
    method RekeyTimeout {jid now} {
        set e [dict get $Chats $jid engine]
        set ex [dict getdef [$self Describe $jid] exchange 0]
        if {$ex == 0 || [dict getdef $e exchange_role ""] ne "requester"} {
            dict set Chats $jid rekey_seen {}
            return
        }
        set seen [dict getdef [dict get $Chats $jid] rekey_seen {}]
        if {[lindex $seen 0] ne $ex} {
            dict set Chats $jid rekey_seen [list $ex $now]
            $self Save $jid
            return
        }
        if {$now - [lindex $seen 1] < $::tacky::xmpp::client::mtproto::REKEY_TIMEOUT} return
        set msg [dict create _ decryptedMessageService \
            action [dict create _ decryptedMessageActionAbortKey exchange_id $ex]]
        if {[catch {::tacky::xmpp::client::mtproto::flat [::tacky::xmpp::mtproto::send $e $msg]} r]} {
            jlog warn "mtproto: $jid: the unanswered re-key could not be aborted: $r"
            return
        }
        set st [dict get $r state]
        foreach k {exchange_id future_fp} { dict set st $k 0 }
        foreach k {exchange_a exchange_g exchange_role future_key} { dict set st $k "" }
        dict set Chats $jid engine $st
        dict set Chats $jid rekey_seen {}
        $self Save $jid
        jlog inform "mtproto: $jid: a re-key unanswered for [expr {$now - [lindex $seen 1]}] s was aborted"
        $self SendAll $jid [list $r]
    }

    method ScheduleTick {} {
        if {$TickTimer ne ""} { tacky::clock after cancel $TickTimer }
        set TickTimer [tacky::clock after $::tacky::xmpp::client::mtproto::TICK_MS [mymethod Tick]]
    }

    # The engines' timers: a gap's 120 s, re-keying by age (§1.4, §1.5);
    # and a re-key of ours the peer never answers (RekeyTimeout).
    method Tick {{now ""}} {
        set TickTimer ""
        if {$now eq ""} { set now [tacky::clock seconds] }
        # A held direct queue tries again each tick: the presence that
        # would have woken it may have been missed (rule 11).
        foreach jid [dict keys $Stalled] { $self Unstall $jid }
        foreach jid [dict keys $Chats] {
            if {![dict exists $Chats $jid] || [dict get $Chats $jid state] ne "ready"} continue
            $self RekeyTimeout $jid $now
            set e [dict get $Chats $jid engine]
            if {$e eq "" || [catch {::tacky::xmpp::client::mtproto::pair [::tacky::xmpp::mtproto::tick $e $now]} r]} continue
            if {[dict get $r state] eq $e && ![llength [dict get $r items]]} continue
            $self TakeEngine $jid [dict get $r state]
            set db [$store db]
            $db transaction {
                set post [$self Items $jid [dict get $r items] $now ""]
                $store commit [list [$self SaveOp $jid]]
            }
            $self AfterItems $jid $post
        }
        if {$Live} { $self ScheduleTick }
    }

    # =====================================================================
    # The direct mode (rule 11, docs/protocol/mtproto-direct-0.md)
    # =====================================================================

    method IsTransportUser {bare} {
        expr {![catch {$client roster transportUser $bare} t] && $t}
    }

    # A contact of the roster with a subscription (none is no contact).
    method KnownContact {bare} {
        set sub ""
        catch {set sub [$client roster subscription -jid $bare]}
        expr {$sub ni {"" none}}
    }

    # A full JID with its bare part normalised, or "" for none.
    proc FullNorm {full} {
        if {[catch {jid resource $full} res] || $res eq ""} { return "" }
        if {[catch {jid norm [jid bare $full]} bare]} { return "" }
        return $bare/$res
    }

    # The contact's online devices whose caps carry the direct mode, best
    # first (show, then priority), each {jid resource show client}.
    method DirectDevices {bare} {
        set bare [jid norm [jid bare $bare]]
        if {[catch {$client presence resources -jid $bare} rs]} { return {} }
        set rank {chat 0 available 1 away 2 xa 3 dnd 4}
        set out {}
        dict for {r p} $rs {
            set show [dict getdef $p show available]
            if {$show eq "offline"} continue
            set info [dict getdef $p client {}]
            if {$info eq "" || $::tacky::xmpp::client::mtproto::NS_DIRECT ni [dict getdef $info features {}]} continue
            lappend out [list [dict create jid $bare/$r resource $r show $show \
                client [dict getdef $info name ""]] [dict getdef $rank $show 5] [dict getdef $p priority 0]]
        }
        set out [lsort -integer -decreasing -index 2 $out]
        set out [lsort -integer -index 1 $out]
        lmap e $out { lindex $e 0 }
    }

    # An ordinary contact with a device online that has the direct mode
    # (ChatEntry.mtproto_direct_capable).
    method DirectCapable {bare} {
        if {![$self Enabled]} { return 0 }
        set bare [jid norm [jid bare $bare]]
        if {[string first @ $bare] < 0 || [$self IsTransportUser $bare] || [$self IsRoom $bare]} { return 0 }
        if {![$self KnownContact $bare]} { return 0 }
        expr {[llength [$self DirectDevices $bare]] > 0}
    }

    # start on an ordinary contact: its device chosen (a full JID names
    # it; a bare JID takes its one capable device), our half sent as a
    # <request/>; the chat is kept once the device took it.
    method StartDirect {target cmd onerror} {
        set bare [jid norm [jid bare $target]]
        if {[$self IsRoom $bare] || ![$self KnownContact $bare]} {
            $self Refuse unsupported "$bare is no contact"
        }
        set devices [lmap d [$self DirectDevices $bare] { dict get $d jid }]
        set res ""
        catch {set res [jid resource $target]}
        if {$res ne ""} {
            set device $bare/$res
            if {$device ni $devices} {
                if {[$self DeviceOnline $device]} {
                    $self Refuse unsupported "$device has no Telegram-style secret chats"
                }
                $self Refuse offline "$device is offline"
            }
        } else {
            if {![llength $devices]} {
                if {![catch {$client presence is_online -jid $bare} on] && $on} {
                    $self Refuse unsupported "no device of $bare has Telegram-style secret chats"
                }
                $self Refuse offline "$bare is offline"
            }
            if {[llength $devices] > 1} {
                $self Refuse choose_device "$bare has [llength $devices] devices: choose one (mtproto devices)"
            }
            set device [lindex $devices 0]
        }
        if {[catch {
            set engine [::tacky::xmpp::mtproto::create -role creator \
                -p $::tacky::xmpp::client::mtproto::DIRECT_P -g $::tacky::xmpp::client::mtproto::DIRECT_G \
                -random [::tacky::crypto::random 256]]
        } err]} {
            $self StartFail $onerror {MTPROTO DH} "the key exchange could not start: $err"
            return
        }
        set chatId [::tacky::xmpp::client::mtproto::rand32]
        while {[dict exists $Chats [DirectJid $bare $chatId]]} {
            set chatId [::tacky::xmpp::client::mtproto::rand32]
        }
        $self Iq set $device [j request -ns $::tacky::xmpp::client::mtproto::NS_DIRECT -chat $chatId \
            -g_a [binary encode base64 [dict get $engine g_a]]] \
            [mymethod OnDirectRequested $bare $device $chatId $engine $cmd $onerror]
        return
    }

    method OnDirectRequested {bare device chatId engine cmd onerror verdict answer} {
        if {$verdict ne "ok"} {
            lassign $answer cond app
            set why [expr {$app ne "" ? [dict get $app tag] : $cond}]
            $self StartFail $onerror [list MTPROTO PEER $why] "request: [ErrorText $answer]"
            return
        }
        set jid [DirectJid $bare $chatId]
        dict set Chats $jid [dict merge [$self Fresh] [dict create chat_id $chatId peer $bare \
            role creator owner [$self OwnResource] state requested created [tacky::clock seconds] \
            engine $engine device $device date [tacky::clock seconds]]]
        $self Save $jid
        $self EmitState $jid
        if {$cmd ne ""} { {*}$cmd $jid }
    }

    # accept of a direct offer: the recipient's key from the creator's g_a,
    # <accept g_b key_fingerprint/> to the creator's device; ready on its
    # result, which says the creator has the key on disk.
    method AcceptDirect {jid cmd onerror} {
        if {[catch {
            set ga [binary decode base64 [dict get $Chats $jid g_a]]
            set e [::tacky::xmpp::mtproto::create -role recipient -peer_value $ga \
                -p $::tacky::xmpp::client::mtproto::DIRECT_P -g $::tacky::xmpp::client::mtproto::DIRECT_G \
                -random [::tacky::crypto::random 256]]
            lassign [::tacky::xmpp::mtproto::accept $e $ga [tacky::clock seconds]] engine bodies
            set fp [dict get [::tacky::xmpp::mtproto::describe $engine] fp]
            set gb [dict get $engine g_a]
        } err]} {
            dict unset Accepting $jid
            $self StartFail $onerror {MTPROTO DH} "accept: $err"
            return
        }
        $self DirectIq $jid accept [list -g_b [binary encode base64 $gb] -key_fingerprint $fp] \
            [mymethod OnDirectAccepted $jid $engine $bodies $cmd $onerror]
    }

    method OnDirectAccepted {jid engine bodies cmd onerror verdict answer} {
        if {![dict exists $Accepting $jid]} return
        dict unset Accepting $jid
        if {![dict exists $Chats $jid] || [dict get $Chats $jid state] ne "offered"} return
        if {$verdict ne "ok"} {
            lassign $answer cond app
            if {$cond eq "item-not-found"
                    || ($app ne "" && [dict get $app tag] eq "key-mismatch")} {
                # The request is gone, or the creator found no key in our
                # half (it ended the chat): the offer goes.
                $self Drop $jid
            }
            $self StartFail $onerror {MTPROTO PEER} "accept: [ErrorText $answer]"
            return
        }
        dict set Chats $jid owner [$self OwnResource]
        dict set Chats $jid g_a ""
        $self Established $jid $engine [tacky::clock seconds]
        $self SendAll $jid $bodies
        if {$cmd ne ""} { {*}$cmd $jid }
    }

    # A direct <message/>'s <file url size key_fingerprint/>
    # as the reference InboundMedia keeps, or "": an http(s) url only, the
    # id filled there with the message's random_id.
    proc DirectFileRef {child} {
        set f [xsearch $child file -get node]
        if {$f eq ""} { return "" }
        lassign [xsearch $f -get {@url @size @key_fingerprint}] url size kfp
        if {![regexp -nocase {^https?://[^\s]+$} $url] || [string length $url] > 2048} { return "" }
        set size [::tacky::xmpp::client::mtproto::int $size]
        set kfp [::tacky::xmpp::client::mtproto::int $kfp]
        if {$size eq "" || $kfp eq ""} { return "" }
        dict create id direct access_hash 0 dc_id 0 size $size key_fingerprint $kfp source $url
    }

    proc FailD {cond {app ""}} {
        if {$app ne ""} {
            ::tacky::xmpp::fail $cond -app [j $app -ns $::tacky::xmpp::client::mtproto::NS_DIRECT]
        }
        ::tacky::xmpp::fail $cond
    }

    # An iq of the direct mode from a contact's device. What it makes
    # rests on disk before the result (SettleOrFail); what it sends goes
    # after the result, so the peer hears the answer first (an accept's
    # result before the NotifyLayer the new key seals).
    method OnDirectIq {stanza} {
        if {![$self Enabled]} { FailD not-acceptable disabled }
        if {$LoadFailed} {
            if {[catch {$self LoadChats 1} err]} {
                jlog error "mtproto: the chats still cannot be read: $err"
                FailD service-unavailable
            }
            set LoadFailed 0
        }
        set from [FullNorm [xsearch $stanza -get @from]]
        if {$from eq ""} { FailD bad-request }
        set peer [jid bare $from]
        set child [lindex [dict getdef $stanza children {}] 0]
        set chatId [xsearch $child -get @chat]
        if {![regexp {^[0-9]{1,10}$} $chatId] || $chatId < 1 || $chatId > 2147483647} {
            FailD bad-request
        }
        set chatId [expr {$chatId + 0}]
        set jid [DirectJid $peer $chatId]
        set payload ""
        set post {}
        switch -- [dict get $child tag] {
            request { $self DirectRequest $jid $peer $from $chatId $child }
            accept  { set post [$self DirectAccept $jid $from $child] }
            message { lassign [$self OnDirectDelivery $jid $from $child] payload post }
            read {
                $self DirectHeld $jid $from
                set max [::tacky::xmpp::client::mtproto::int [xsearch $child -get @max_date]]
                if {$max eq ""} { FailD bad-request }
                $self PeerRead $jid {} $max
                $self Save $jid
            }
            typing {
                $self DirectHeld $jid $from
                if {[string is true -strict [xsearch $child -get @on]]} {
                    lappend post [list typing]
                }
            }
            end { $self DirectEnd $jid $from $child }
            default { FailD feature-not-implemented }
        }
        $self SettleOrFail
        $client iq respond -for $stanza -payload $payload
        $self AfterItems $jid $post
    }

    # The chat is a direct one of this device with FROM as its device.
    method DirectHeld {jid from} {
        if {![dict exists $Chats $jid] || [dict get $Chats $jid device] ne $from} {
            FailD item-not-found
        }
    }

    method DirectRequest {jid peer from chatId child} {
        if {[$self IsTransportUser $peer] || [$self IsRoom $peer] || ![$self KnownContact $peer]} {
            jlog inform "mtproto: a direct request from $from, no contact: refused"
            FailD forbidden
        }
        if {[dict exists $Chats $jid]} { FailD conflict }
        set ga [xsearch $child -get @g_a]
        if {$ga eq "" || [catch {::tacky::xmpp::client::mtproto::unb64 $ga} gaBytes]
                || [string length $gaBytes] != 256
                || [catch {::tacky::mtproto::dh_check $::tacky::xmpp::client::mtproto::DIRECT_P \
                    $::tacky::xmpp::client::mtproto::DIRECT_G $gaBytes}]} {
            FailD bad-request
        }
        $self Bound $peer
        set now [tacky::clock seconds]
        dict set Chats $jid [dict merge [$self Fresh] [dict create chat_id $chatId peer $peer \
            role recipient state offered created $now device $from date $now \
            g_a [binary encode base64 $gaBytes] asked [tacky::clock milliseconds]]]
        $self Save $jid
        set name ""
        catch {set name [$client author ResolveBareName $peer]}
        if {$name eq $peer} { set name "" }
        $client emit mtproto <Request> -chat $jid -peer $peer -name $name -date $now \
            -direct 1 -device $from
        $self EmitState $jid
    }

    # <accept/> of our request: the key from g_b, its fingerprint checked;
    # a mismatch ends the chat here (reason key) and answers key-mismatch.
    method DirectAccept {jid from child} {
        $self DirectHeld $jid $from
        set c [dict get $Chats $jid]
        if {[dict get $c role] ne "creator" || [dict get $c state] ne "requested"} {
            FailD item-not-found
        }
        lassign [xsearch $child -get {@g_b @key_fingerprint}] gb fp
        set fp [::tacky::xmpp::client::mtproto::int $fp]
        if {$gb eq "" || $fp eq "" || [catch {::tacky::xmpp::client::mtproto::unb64 $gb} gbBytes]} {
            FailD bad-request
        }
        if {[catch {::tacky::xmpp::mtproto::established [dict get $c engine] $gbBytes $fp [tacky::clock seconds]} r]} {
            jlog warn "mtproto: $jid could not be established: $r"
            $self EmitError $jid "the key exchange failed: $r"
            $self Ended $jid key 0
            $self SettleOrFail
            FailD not-acceptable key-mismatch
        }
        lassign $r engine bodies
        $self Established $jid $engine [tacky::clock seconds]
        list [list send $bodies]
    }

    # A sealed <message/>: opened by the engine, its rows and the engine's
    # state committed together before the result (rule 4). Answers {payload
    # post}: the <sent date/> and what to do after the result.
    method OnDirectDelivery {jid from child} {
        $self DirectHeld $jid $from
        set c [dict get $Chats $jid]
        if {[dict get $c state] eq "offered" && [dict exists $Accepting $jid]} {
            # Our accept's result is still on its way: asked again later.
            FailD service-unavailable
        }
        if {[dict get $c state] ne "ready" || [dict get $c engine] eq ""} { FailD item-not-found }
        set dataText [xsearch $child data -get body]
        if {[catch {::tacky::xmpp::client::mtproto::unb64 $dataText} data] || $data eq ""} {
            FailD bad-request
        }
        set now [tacky::clock seconds]
        set date [::tacky::xmpp::client::mtproto::int [xsearch $child -get @date]]
        if {$date eq "" || abs($date - $now) > $::tacky::xmpp::client::mtproto::DIRECT_SKEW} {
            set date $now
        }
        set db [$store db]
        set was $c
        try {
            $db transaction {
                set r [::tacky::xmpp::client::mtproto::pair [::tacky::xmpp::mtproto::receive [dict get $c engine] $data $now]]
                $self TakeEngine $jid [dict get $r state]
                set post [$self Items $jid [dict get $r items] $date [DirectFileRef $child]]
                $store commit [list [$self SaveOp $jid]]
            }
        } on error {msg opts} {
            dict set Chats $jid $was
            if {[lrange [dict get $opts -errorcode] 0 2] eq {TACKY XMPP FAIL}} {
                return -options $opts $msg
            }
            jlog error "mtproto: a direct delivery to $jid could not be stored: $msg"
            FailD internal-server-error
        }
        list [j sent -ns $::tacky::xmpp::client::mtproto::NS_DIRECT -date $date] $post
    }

    # <end/>: the peer ended the chat (a pending request: withdrawn, or our
    # offer declined); taken for a chat we do not hold too.
    method DirectEnd {jid from child} {
        if {![dict exists $Chats $jid] || [dict get $Chats $jid device] ne $from} return
        if {[dict get $Chats $jid state] eq "offered"} {
            $self Drop $jid
            return
        }
        if {[dict get $Chats $jid state] eq "ended"} return
        set deleted [string is true -strict [xsearch $child -get @delete_history]]
        $self Ended $jid peer $deleted
    }

    # =====================================================================
    # Public API
    # =====================================================================

    method Known {jid} {
        if {![dict exists $Chats $jid]} {
            return -code error -errorcode {MTPROTO NO_CHAT} "no Telegram secret chat $jid"
        }
    }

    method Refuse {why text} {
        return -code error -errorcode [list MTPROTO REFUSED $why] $text
    }

    # start -jid BARE: async (-command hears the chat JID, -onerror why).
    method start {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client mtproto start $opts(-command) $opts(-onerror)]
        set bare [jid norm [jid bare $opts(-jid)]]
        if {![$self Enabled]} { $self Refuse disabled "Telegram secret chats are turned off" }
        if {[string first @ $bare] >= 0 && ![$self IsTransportUser $bare]} {
            # An ordinary contact: the direct mode (rule 11).
            return [$self StartDirect $opts(-jid) $opts(-command) $opts(-onerror)]
        }
        if {[string first @ $bare] < 0 || ![$self IsTransportUser $bare]} {
            $self Refuse unsupported "$bare is no gateway's user"
        }
        set gw [jid domain $bare]
        set go [mymethod StartDh $bare $gw $opts(-command) $opts(-onerror)]
        if {[$self Capable $bare]} {
            {*}$go 1
        } else {
            $self DiscoDomain $gw $go
        }
        return
    }

    method StartFail {onerror code text} {
        if {$onerror ne ""} {
            {*}$onerror $text
        } else {
            jlog warn "mtproto start: $text"
        }
    }

    method StartDh {bare gw cmd onerror has} {
        if {!$has && ![$self Capable $bare]} {
            $self StartFail $onerror {MTPROTO REFUSED unsupported} \
                "$bare's gateway does not relay Telegram secret chats"
            return
        }
        set version [dict getdef $DhCache $gw version 0]
        $self Iq get $gw [j dh-config -ns $::tacky::xmpp::client::mtproto::NS -version $version] \
            [mymethod OnDhConfig $bare $gw $cmd $onerror]
    }

    method OnDhConfig {bare gw cmd onerror verdict answer} {
        if {$verdict ne "ok"} {
            $self StartFail $onerror {MTPROTO GATEWAY} "dh-config: [ErrorText $answer]"
            return
        }
        set d [xsearch $answer dh-config -ns $::tacky::xmpp::client::mtproto::NS -get node]
        lassign [xsearch $d -get {@version @g @p @random}] version g p random
        if {[catch {
            set random [::tacky::xmpp::client::mtproto::unb64 $random]
            if {$p ne ""} {
                dict set DhCache $gw [dict create version $version g $g \
                    p [::tacky::xmpp::client::mtproto::unb64 $p]]
            }
            if {![dict exists $DhCache $gw p]} { error "no prime" }
            set p [dict get $DhCache $gw p]
            set g [dict get $DhCache $gw g]
            set engine [::tacky::xmpp::mtproto::create -role creator -p $p -g $g -random $random]
        } err]} {
            $self StartFail $onerror {MTPROTO DH} "the gateway's DH parameters were refused: $err"
            return
        }
        set rid [::tacky::xmpp::client::mtproto::rand32]
        $self Iq set $bare [j request -ns $::tacky::xmpp::client::mtproto::NS -random_id $rid \
            -g_a [binary encode base64 [dict get $engine g_a]]] \
            [mymethod OnRequested $bare $engine $cmd $onerror]
    }

    method OnRequested {bare engine cmd onerror verdict answer} {
        if {$verdict ne "ok"} {
            lassign $answer cond app
            set why [expr {$app ne "" ? [dict get $app tag] : $cond}]
            $self StartFail $onerror [list MTPROTO GATEWAY $why] "request: [ErrorText $answer]"
            return
        }
        set ch [xsearch $answer chat -ns $::tacky::xmpp::client::mtproto::NS -get node]
        lassign [xsearch $ch -get {@id @access_hash @date}] id hash date
        if {![regexp {^-?[0-9]{1,11}$} $id] || [::tacky::xmpp::client::mtproto::int $hash] eq ""} {
            $self StartFail $onerror {MTPROTO GATEWAY} "request: the gateway's answer names no chat"
            return
        }
        set jid [ChatJid $bare $id]
        set date [::tacky::xmpp::client::mtproto::int $date]
        dict unset Elsewhere $jid
        dict set Chats $jid [dict merge [$self Fresh] [dict create chat_id $id peer $bare \
            access_hash $hash role creator owner [$self OwnResource] state requested \
            created [tacky::clock seconds] engine $engine gw [jid domain $bare] \
            date [expr {$date eq "" ? [tacky::clock seconds] : $date}]]]
        $self Save $jid
        $self EmitState $jid
        if {$cmd ne ""} { {*}$cmd $jid }
    }

    # accept -chat JID: the offer's g_a checked and answered with g_b (async).
    method accept {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client mtproto accept $opts(-command) $opts(-onerror)]
        set jid $opts(-chat)
        if {![dict exists $Chats $jid] || [dict get $Chats $jid state] ne "offered"} {
            return -code error -errorcode {MTPROTO NO_REQUEST} "no Telegram secret chat offer $jid is pending"
        }
        if {![$self Enabled]} { $self Refuse disabled "Telegram secret chats are turned off" }
        if {[dict exists $Accepting $jid]} {
            return -code error -errorcode {MTPROTO BUSY} "the Telegram secret chat offer $jid is being accepted already"
        }
        dict set Accepting $jid 1
        if {[$self Direct $jid]} {
            $self AcceptDirect $jid $opts(-command) $opts(-onerror)
            return
        }
        set gw [dict get $Chats $jid gw]
        set version [dict getdef $DhCache $gw version 0]
        $self Iq get $gw [j dh-config -ns $::tacky::xmpp::client::mtproto::NS -version $version] \
            [mymethod OnAcceptDh $jid $opts(-command) $opts(-onerror)]
        return
    }

    method OnAcceptDh {jid cmd onerror verdict answer} {
        if {![dict exists $Accepting $jid]} return
        if {![dict exists $Chats $jid] || [dict get $Chats $jid state] ne "offered"} {
            dict unset Accepting $jid
            return
        }
        set gw [dict get $Chats $jid gw]
        if {[catch {
            if {$verdict ne "ok"} { error "dh-config: [ErrorText $answer]" }
            set d [xsearch $answer dh-config -ns $::tacky::xmpp::client::mtproto::NS -get node]
            lassign [xsearch $d -get {@version @g @p @random}] version g p random
            set random [::tacky::xmpp::client::mtproto::unb64 $random]
            if {$p ne ""} {
                dict set DhCache $gw [dict create version $version g $g \
                    p [::tacky::xmpp::client::mtproto::unb64 $p]]
            }
            if {![dict exists $DhCache $gw p]} { error "no prime" }
            set ga [binary decode base64 [dict get $Chats $jid g_a]]
            set e [::tacky::xmpp::mtproto::create -role recipient -peer_value $ga \
                -p [dict get $DhCache $gw p] -g [dict get $DhCache $gw g] -random $random]
            lassign [::tacky::xmpp::mtproto::accept $e $ga [tacky::clock seconds]] engine bodies
            set d [::tacky::xmpp::mtproto::describe $engine]
            # Our own public value is the state's g_a for either role.
            set gb [dict get $engine g_a]
        } err]} {
            dict unset Accepting $jid
            $self StartFail $onerror {MTPROTO DH} "accept: $err"
            return
        }
        $self Iq set $jid [j accept -ns $::tacky::xmpp::client::mtproto::NS \
            -g_b [binary encode base64 $gb] -key_fingerprint [dict get $d fp]] \
            [mymethod OnAccepted $jid $engine $bodies $cmd $onerror]
    }

    method OnAccepted {jid engine bodies cmd onerror verdict answer} {
        # Only the accept in flight, of an offer still offered, acts: a
        # second answer never drops the chat nor replaces its key.
        if {![dict exists $Accepting $jid]} return
        dict unset Accepting $jid
        if {![dict exists $Chats $jid] || [dict get $Chats $jid state] ne "offered"} return
        if {$verdict ne "ok"} {
            lassign $answer cond app
            if {$app ne "" && [dict get $app tag] eq "accepted-elsewhere"
                    && [xsearch $app -get @owner] eq [$self OwnResource]} {
                # Taken by this very resource, by an accept whose answer
                # never came back (a session lost before it): the key that
                # went with it is not this engine's, so the chat cannot be
                # read here. It is ended at the gateway rather than shown as
                # another device's.
                $self Discard $jid 0
                $self Drop $jid
            } elseif {$app ne "" && [dict get $app tag] eq "accepted-elsewhere"} {
                set owner [xsearch $app -get @owner]
                lassign [ParseChat $jid] peer chatId
                $self Drop $jid
                dict set Elsewhere $jid [dict create chat $chatId peer $peer owner $owner state ready]
                $self EmitState $jid
            } elseif {$cond eq "item-not-found"} {
                $self Drop $jid
            }
            $self StartFail $onerror {MTPROTO GATEWAY} "accept: [ErrorText $answer]"
            return
        }
        dict set Chats $jid owner [$self OwnResource]
        dict set Chats $jid g_a ""
        set date [::tacky::xmpp::client::mtproto::int \
            [xsearch $answer chat -ns $::tacky::xmpp::client::mtproto::NS -get @date]]
        $self Established $jid $engine $date
        $self SendAll $jid $bodies
        if {$cmd ne ""} { {*}$cmd $jid }
    }

    method Discard {jid deleteHistory} {
        set dh [expr {$deleteHistory ? "true" : "false"}]
        if {[$self Direct $jid]} {
            $self DirectIq $jid end [list -delete_history $dh]
            return
        }
        $self Iq set $jid [j discard -ns $::tacky::xmpp::client::mtproto::NS \
            -delete_history $dh] [list apply {{args} {}}]
    }

    # A direct chat's iq other than a <message> (rule 11): to the peer's
    # device, its answer not waited for.
    method DirectIq {jid tag attrs {cmd ""}} {
        if {$cmd eq ""} { set cmd [list apply {{args} {}}] }
        $self Iq set [dict get $Chats $jid device] [j $tag -ns $::tacky::xmpp::client::mtproto::NS_DIRECT \
            -chat [dict get $Chats $jid chat_id] {*}$attrs] $cmd
    }

    tackymethod decline {args} {
        set jid [dict get $args -chat]
        if {![dict exists $Chats $jid] || [dict get $Chats $jid state] ne "offered"} {
            return -code error -errorcode {MTPROTO NO_REQUEST} "no Telegram secret chat offer $jid is pending"
        }
        $self Discard $jid 0
        $self Drop $jid
        return $jid
    }

    tackymethod end {args} {
        set jid [dict get $args -chat]
        if {[dict exists $Elsewhere $jid]} {
            # Any device of ours may end a chat another owns (§2.7).
            $self Discard $jid 0
            dict unset Elsewhere $jid
            return ended
        }
        $self Known $jid
        if {[dict get $Chats $jid state] eq "offered"} {
            $self Discard $jid 0
            $self Drop $jid
            return ended
        }
        if {[dict get $Chats $jid state] ne "ended"} { $self Discard $jid 0 }
        $self Ended $jid owner 0
        return ended
    }

    tackymethod forget {args} {
        set jid [dict get $args -chat]
        $self Known $jid
        if {[dict get $Chats $jid state] eq "offered"} {
            $self Discard $jid 1
            $self Drop $jid
            return $jid
        }
        if {[dict get $Chats $jid state] ne "ended"} { $self Discard $jid 1 }
        $self ArchiveAll $jid
        $self Ended $jid owner 0
        $client emit message <Cleared> -jid $jid
        return $jid
    }

    tackymethod clear_history {args} {
        set jid [dict get $args -chat]
        $self Known $jid
        set why [$self NotReady $jid]
        if {$why ne ""} {
            return -code error -errorcode {MTPROTO NOT_READY} "the Telegram secret chat is not ready: $why"
        }
        set r [::tacky::xmpp::client::mtproto::flat [::tacky::xmpp::mtproto::flush [dict get $Chats $jid engine]]]
        dict set Chats $jid engine [dict get $r state]
        $self ArchiveAll $jid
        $self Save $jid
        $self SendAll $jid [list $r]
        $client emit message <Cleared> -jid $jid
        catch {$client chatlist EmitEntry $jid}
        return cleared
    }

    tackymethod set_ttl {args} {
        set jid [dict get $args -chat]
        set seconds [dict get $args -seconds]
        $self Known $jid
        if {![string is entier -strict $seconds] || $seconds < 0 || $seconds > 2147483647} {
            error "mtproto set_ttl: -seconds must be 0 or more"
        }
        set why [$self NotReady $jid]
        if {$why ne ""} {
            return -code error -errorcode {MTPROTO NOT_READY} "the Telegram secret chat is not ready: $why"
        }
        set r [::tacky::xmpp::client::mtproto::flat [::tacky::xmpp::mtproto::set_ttl [dict get $Chats $jid engine] $seconds]]
        dict set Chats $jid engine [dict get $r state]
        dict set Chats $jid ttl $seconds
        set ts [$self StoreNotice $jid [dict create type mtproto_ttl seconds $seconds by me]]
        $self Save $jid
        $self SendAll $jid [list $r]
        $self EmitNotice $jid $ts
        $self EmitState $jid
        return $seconds
    }

    tackymethod state {args} {
        return [$self StateReply [dict get $args -chat]]
    }

    tackymethod fingerprint {args} {
        set jid [dict get $args -chat]
        $self Known $jid
        set kh [$self KeyHash $jid]
        if {$kh eq ""} {
            return -code error -errorcode {MTPROTO NO_KEY} "the Telegram secret chat $jid has no key yet"
        }
        dict create key_hash $kh hex [::tacky::xmpp::mtproto::hex $kh] \
            emoji [::tacky::xmpp::mtproto::emoji $kh] identicon $kh
    }

    tackymethod chats {args} {
        set out {}
        dict for {jid c} $Chats {
            lappend out [dict create chat $jid peer [dict get $c peer] owner [dict get $c owner] \
                state [dict get $c state] mine 1 direct [expr {[dict get $c device] ne ""}]]
        }
        dict for {jid o} $Elsewhere {
            lappend out [dict create chat $jid peer [dict get $o peer] owner [dict get $o owner] \
                state elsewhere mine 0 direct 0]
        }
        return $out
    }

    tackymethod rekey {args} {
        set jid [dict get $args -chat]
        $self Known $jid
        set why [$self NotReady $jid]
        if {$why ne ""} {
            return -code error -errorcode {MTPROTO NOT_READY} "the Telegram secret chat is not ready: $why"
        }
        set r [::tacky::xmpp::client::mtproto::flat [::tacky::xmpp::mtproto::rekey [dict get $Chats $jid engine]]]
        dict set Chats $jid engine [dict get $r state]
        $self Save $jid
        $self SendAll $jid [list $r]
        return rekeying
    }

    tackymethod devices {args} {
        return [$self DirectDevices [dict get $args -jid]]
    }

    # verify -chat JID -verified BOOL: the user compared the key's picture,
    # hex or emoji with the peer (rule 12); kept with the chat.
    tackymethod verify {args} {
        set jid [dict get $args -chat]
        $self Known $jid
        set v [dict get $args -verified]
        if {![string is boolean -strict $v]} { error "mtproto verify: -verified is a boolean" }
        set v [expr {$v ? 1 : 0}]
        if {$v && [$self KeyHash $jid] eq ""} {
            return -code error -errorcode {MTPROTO NO_KEY} "the Telegram secret chat $jid has no key yet"
        }
        dict set Chats $jid verified $v
        $self Save $jid
        $self EmitState $jid
        return $v
    }

    tackymethod pull {args} {
        set event [string trim [dict get $args -event] <>]
        if {$event ne "State"} {
            return -code error "mtproto pull: event $event is not pullable"
        }
        $self EmitState [dict get $args -chat]
        return ""
    }
}
