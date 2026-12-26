# What of a message of ours is sealed and what is not: the envelopes we make, whether
# a stanza says anything beside one, whether a stored row carries a file's key or the
# link of a file that went up without encryption, and why a row failed for good.

namespace eval ::tacky::envelopes {}

# The encryptions that seal a whole message in one envelope or more.
proc Encrypts {encMode} { expr {$encMode in {omemo openpgp}} }

# The XEP-0380 namespace of $enc, one ciphertext of ours: an <openpgp/>,
# or OMEMO 2's <encrypted/>.
proc SealedNs {enc} {
    if {[dict get $enc tag] eq "openpgp"} { return $::tacky::xmpp::client::ox::NS }
    ::xmpp::client::omemo::ns v2
}

# What an OMEMO channel lets pass without encryption (mux-0 §6.1 item
# 6), by namespace: who reads and types, reactions, a retraction, the
# message timer, what rings, and what says nothing by itself. Anything
# else in a groupchat without <encrypted/> is content.
set ::tacky::envelopes::PASS_CLEAR {
    http://jabber.org/protocol/chatstates urn:xmpp:receipts urn:xmpp:chat-markers:0
    urn:xmpp:reactions:0 urn:xmpp:message-retract:1 urn:xmpp:message-retract:0
    urn:xmpp:fasten:0 urn:xmpp:ephemeral:0
    urn:xmpp:call-invites:0 urn:xmpp:call-message:1 urn:xmpp:jingle-message:0
    http://telepathy.freedesktop.org/muji urn:xmpp:jingle:muji:0
    urn:xmpp:hints https://ns.another.im/hints/0 urn:xmpp:carbons:2
    urn:xmpp:sid:0 urn:xmpp:occupant-id:0 http://jabber.org/protocol/nick
    urn:xmpp:delay urn:xmpp:reply:0 urn:xmpp:fallback:0
    urn:xmpp:message-correct:0 urn:xmpp:eme:0
}

# The envelope STANZA, a <message/> of ours, carries its content in, "" for
# none: the one list of those we make. omemo (0.3's and 2's), openpgp
# (XEP-0373), event (a Megolm event, by itself or through a gateway), otr (a
# data message, or a piece of one).
set ::tacky::envelopes::OURS {
    encrypted   {omemo   {eu.siacs.conversations.axolotl urn:xmpp:omemo:2}}
    openpgp     {openpgp urn:xmpp:openpgp:0}
    event       {megolm  https://ns.another.im/megolm/0}
}
proc EnvelopeOf {stanza} {
    foreach n [dict get $stanza children] {
        set tag [dict get $n tag]
        if {[dict exists $::tacky::envelopes::OURS $tag]} {
            lassign [dict get $::tacky::envelopes::OURS $tag] name spaces
            if {[dict getdef $n ns ""] in $spaces
                    && ($name ne "megolm" || [xsearch $n -get @type] eq "m.room.encrypted")} { return $name }
        } elseif {$tag eq "body" && [regexp {^\?OTR(:[A-Za-z0-9+/=]+\.|\|[0-9A-Fa-f]{1,8}\|[0-9A-Fa-f]{1,8},[0-9]+,[0-9]+,[^,]*,)$} \
                [string trim [dict getdef $n body ""]]]} { return otr }
    }
    return ""
}

# Whether the message STANZA says something in the clear, which a channel
# that takes none would refuse: under no envelope (EnvelopeOf), and words in
# its body (a retraction's fallback is none) or an element not on the list.
proc ClearContent {stanza} {
    if {[EnvelopeOf $stanza] ne ""} { return 0 }
    set words 0
    set retract 0
    set other 0
    foreach n [dict get $stanza children] {
        set tag [dict get $n tag]
        set ns [dict getdef $n ns ""]
        if {$ns in {"" jabber:client}} {
            switch -- $tag {
                body { if {[dict getdef $n body ""] ne ""} { set words 1 } }
                thread {}
                subject { set other 1 }
                default { set other 1 }
            }
        } elseif {$ns ni $::tacky::envelopes::PASS_CLEAR} {
            set other 1
        } elseif {$tag in {retract apply-to}} {
            set retract 1
        }
    }
    expr {$other || ($words && !$retract)}
}

# Whether a stored row names an aesgcm:// url anywhere it could go out:
# its body, an attachment, or a forward's header and share.
proc RowCarriesAesgcm {row} {
    foreach k {body attachments forward} {
        set v [dict getdef $row $k ""]
        if {[string match -nocase *aesgcm://* $v] || [string match -nocase *aescbc://* $v]} { return 1 }
    }
    return 0
}

# Whether a file of the row's own went up without encryption: an
# attachment with an http(s) url. A sticker's picture and a forwarded
# message's file are somebody else's upload, public before.
proc RowCarriesClearFile {row} {
    if {[dict getdef $row sticker_pack ""] ne "" || [dict getdef $row forward ""] ne ""} { return 0 }
    set atts [dict getdef $row attachments {}]
    if {[catch {llength $atts}]} { return 0 }
    foreach att $atts {
        if {![catch {dict getdef $att url ""} url] && [regexp -nocase {^https?://} $url]} { return 1 }
    }
    return 0
}

# A row's fail_reason for a send omemo gave up on ($eopts, the error's
# options): room_unknown when the room did not say within the wait
# whether it is encrypted (omemo ModeWait: {TACKY_OMEMO_TERMINAL ROOM
# UNKNOWN}; since 1.5.0-rc1), so a host can offer the chat's switch;
# encrypt for every other.
proc TerminalReason {eopts} {
    expr {[lindex [dict getdef $eopts -errorcode {}] 2] eq "UNKNOWN" ? "room_unknown" : "encrypt"}
}

# The OMEMO versions a wire stanza of compose wire went out in, for
# the row's omemo_profiles: the profile of each <encrypted/> it carries
# (codec.tcl profileOf), best first -- `v2`, `legacy`, both for a double
# envelope, or nothing for a stanza in the clear or none at all.
proc StanzaProfiles {stanza} {
    if {$stanza eq ""} { return {} }
    set ps [lmap n [xsearch $stanza encrypted] {::xmpp::client::omemo::profileOf $n}]
    lmap p {v2 legacy} { if {$p ni $ps} continue; set p }
}
