# The portable backup: the whole installation as one XEP-0227 document,
# plain or sealed under a passphrase (docs/using.md, Backup and restore), in the formats
# tacky-storage's `pie` module wrote, so a file made by either opens with
# the other.
#
# XEP-0227 (Portable Import/Export Format for XMPP-IM Servers) is the format
# the ModernXMPP portability project settled on for moving an account between
# servers: <server-data xmlns='urn:xmpp:pie:0'> holding one <host> per domain
# and one <user> per account, and under each user the roster
# (jabber:iq:roster), the PEP nodes (pubsub and pubsub#owner), and the message
# archive as XEP-0313 <result> elements under <archive xmlns='urn:xmpp:pie:0#mam'>.
# Servers and migration tools read it; so does this module. A client's data is
# a superset of a server's, so what the specification has no element for
# travels in a namespace of ours, https://ns.another.im/pie/0, placed where the
# specification allows extensions and shaped so that a reader that ignores it
# still gets a complete, meaningful account.
#
# The document:
#
#   <?xml version='1.0' encoding='UTF-8'?>
#   <server-data xmlns='urn:xmpp:pie:0'>
#     <installation xmlns='https://ns.another.im/pie/0' created='…' generator='…'>
#       <app-state module='…' key='…'>base64</app-state>*      installation settings
#     </installation>
#     <host jid='example.org'>
#       <user name='alice' password='…'>
#         <query xmlns='jabber:iq:roster'>…</query>            RFC 6121 roster
#         <vCard xmlns='vcard-temp'>…</vCard>                   XEP-0054, §4.7
#         <pubsub xmlns='…/pubsub#owner'><configure node=…/></pubsub>
#         <pubsub xmlns='…/pubsub'><items node=…><item id=…>payload</item></items></pubsub>
#         <archive xmlns='urn:xmpp:pie:0#mam'>
#           <result xmlns='urn:xmpp:mam:2' id='…'>
#             <forwarded xmlns='urn:xmpp:forward:0'>
#               <delay xmlns='urn:xmpp:delay' stamp='…'/>
#               <message xmlns='jabber:client' …/>
#             </forwarded>
#             <row xmlns='https://ns.another.im/pie/0' chat='…' ts='…' …/>   the row's own facets
#           </result>*
#           <call xmlns='https://ns.another.im/pie/0' …/>*  <hole …/>*     what has no stanza
#         </archive>
#         <client xmlns='https://ns.another.im/pie/0'>
#           <account …/>   how the account connects: resource, chosen-resource,
#                          websocket-url, host, port, tls, proxy, tor, i2p, sasl2, sasl-pin
#           <read …/>* <notify …/>*
#           <reaction …>…</reaction>*  (a 1.1.x <vote …/> is read and dropped)
#           <deleted …/>*   ids of messages deleted on the device (message delete)
#           <module-state …>base64</module-state>*
#           <pep-item …>base64</pep-item>*
#         </client>
#       </user>
#     </host>
#   </server-data>
#
# The PEP nodes are the account's own: bookmarks (XEP-0402, kept as a Tcl
# dict in the store and written as the <conference/> the node carries on the
# wire), the nickname (XEP-0172) and the vCard4 item (XEP-0292); our
# vcard-temp, which the store keeps beside them, is the <vCard/> above. OMEMO's nodes are left out on purpose, as
# is everything that belongs to *this device* rather than to the account: the
# OMEMO identity, pre-keys and ratchet sessions, the XEP-0198 resume state,
# the XEP-0484 token and its user-agent id, push registrations, and the
# caches. A restored installation is a new device; what is kept of OMEMO is
# the peers' identities and the trust decisions the user made about them.
# The password goes into the <user> element's `password` attribute, as the
# specification provides, unless the caller asks for a document without
# credentials. An <otr-key/> or <otr-fingerprint/> an older document
# carries is ignored on import, as any element this reader does not
# know is.
#
# The two files. A plain export (.xml) is the document as above, mode 0600.
# A sealed export (.aimbak) is the same document under a passphrase:
#
#   AIMBAK2\n
#   {"v":2,"created":<unix>,"accounts":N,"format":"urn:xmpp:pie:0",
#    "compression":"gzip",
#    "kdf":{"alg":"argon2id","m":..,"t":..,"p":..,"salt":b64},
#    "dek":{"nonce":b64,"ct":b64},"stream":b64}\n
#   <chunk>*
#
# The backup's random DEK is wrapped with XChaCha20-Poly1305 under
# Argon2id(passphrase) with associated data `aimbak/dek`, the same parameters
# a keyring slot uses, so a sealed document costs an attacker exactly what a
# store passphrase does. The document is gzipped -- compressing before
# sealing is the only order that compresses at all -- and follows as chunks
# of at most 64 KiB of plaintext, each `flag(1) len(4, BE) ciphertext`,
# sealed under the DEK with nonce `stream(16) ‖ counter(8, BE)` and associated
# data `aimbak/stream` ‖ flag; the flag is 1 on the last chunk and 0 before
# it, so a file cut short fails as truncated rather than as a shorter
# document, and a chunk moved or repeated fails its tag. The primitives are
# the keyring crate's (tacky::core::keyring argon2id / seal / open / random).
#
# Reading. `inspect` tells a sealed document from a plain one (gzipped or
# not: a .xml.gz is read as the document it holds) without a passphrase, and
# `import` restores either onto a fresh installation: nothing of the target
# is touched until every table has been written into a staging directory
# beside the accounts database, and a failure leaves the target as it was.
# The v1 `.aimbak` (the 0.3.x SQLCipher-page backup, magic AIMBAK1) is
# not read: the file is named for what it is and refused.
#
# How the document is parsed. The XML boundary is tacky::core::xml::parse, the
# same minidom the wire uses, under the wire's caps: one element of at most
# 1 MiB, 65,536 elements and 100 levels. An archive of years is far past all
# three as one document, so the document is never parsed whole. A scanner
# here (Walk) reads the text tag by tag, tracks the nesting and the namespace
# declarations in scope, and hands each element the caller wants -- one
# roster item, one PEP item, one archived message with its <row/>, one
# <client/> child -- to the parser on its own, wrapped in the declarations
# its ancestors made, so every namespace resolves as it would in the whole.
# The caps therefore bound one element of ours, not the document; the
# document's own bounds are the ones pie.rs set, 256 MiB inflated and 64
# levels deep, checked before anything is parsed. The export writes the
# same way: containers by hand, leaves through tacky::core::xml::write.
#
# Divergences from pie.rs, on purpose: <archive-sync/> is neither written nor
# read, since the archive_sync table it mirrored was never written by anything
# and went with the schema reset; a stored stanza under jabber:server
# (or no namespace) is moved to jabber:client together with its descendants,
# where pie.rs moved only the <message/> and lost the body on restore (the
# ignored test in tacky-storage/tests/portable_documents.rs); an element
# written on its own carries its xmlns where pie.rs's children inherited it,
# which reads the same.

package require tacky::core::keyring
package require tacky::core
package require tacky::xmpp
package require sqlite3

namespace eval ::tacky_backup {
    namespace export export inspect import
    namespace ensemble create

    variable Magic    "AIMBAK2"
    variable MagicV1  "AIMBAK1"
    variable Version  2
    # Plaintext bytes per sealed chunk, and the tag a chunk grows by.
    variable Chunk    65536
    variable Tag      16
    variable AadDek    "aimbak/dek"
    variable AadStream "aimbak/stream"
    variable StreamLen 16
    variable SaltLen   16
    variable NonceLen  24
    # A header line is at most this long.
    variable MaxLine [expr {1 << 20}]
    # The most a document may be, inflated, before it is read: 256 MiB. A
    # gzip member inflates a thousandfold, so the 1 MiB file a user was sent
    # could otherwise claim a gigabyte before anything had looked at it. A
    # variable so the suite can prove the bound without writing 256 MiB.
    variable MaxDocument [expr {256 * 1024 * 1024}]
    # The deepest element nesting a document may have. XEP-0227's own tree is
    # a dozen deep at most, with the stanzas inside <forwarded/> a few more.
    variable MaxDepth 64
    # Argon2id for the sealed DEK: the keyring slot's parameters (64 MiB,
    # three passes, one lane -- tacky-keyring's ARGON2_FULL).
    variable Argon2 {m 65536 t 3 p 1}
    # What a *file* may ask for: 1 GiB, 32 passes, 16 lanes at most, and
    # what argon2 itself accepts at least (t >= 1, p >= 1, 8 KiB per lane).
    variable Argon2Max {m 1048576 t 32 p 16}
    variable Argon2MinMPerLane 8

    variable NS_PIE       "urn:xmpp:pie:0"
    variable NS_PIE_MAM   "urn:xmpp:pie:0#mam"
    variable NS_AIM       "https://ns.another.im/pie/0"
    variable NS_MAM       "urn:xmpp:mam:2"
    variable NS_FORWARD   "urn:xmpp:forward:0"
    variable NS_DELAY     "urn:xmpp:delay"
    variable NS_CLIENT    "jabber:client"
    variable NS_SERVER    "jabber:server"
    variable NS_ROSTER    "jabber:iq:roster"
    variable NS_PUBSUB    "http://jabber.org/protocol/pubsub"
    variable NS_PUBSUB_OWNER "http://jabber.org/protocol/pubsub#owner"
    variable NS_DATA      "jabber:x:data"
    variable NS_NODE_CONFIG "http://jabber.org/protocol/pubsub#node_config"
    variable NS_BOOKMARKS "urn:xmpp:bookmarks:1"
    variable NS_NICK      "http://jabber.org/protocol/nick"
    variable NS_VCARD4    "urn:xmpp:vcard4"
    variable NS_VCARD_TEMP "vcard-temp"
    variable NS_SID       "urn:xmpp:sid:0"
    variable NS_OCCUPANT  "urn:xmpp:occupant-id:0"
    variable NS_XINCLUDE  "http://www.w3.org/2001/XInclude"

    # Which per-account state, beyond the tables the specification covers,
    # travels in <module-state/>: the user's own decisions, never a cache and
    # never this device's keys. OMEMO is listed by key prefix.
    # A MUX channel's or lobby's mode (mux.tcl ModeOf) only where it is
    # encrypted (ModuleValueKept): a clear one is learnt again from its
    # service. The domains known as MUX services too, so that a room there
    # takes nothing in the clear before it has said its mode again, and what
    # the user answered of an unencrypted lobby (mux.tcl LobbyChoice). The
    # chats a module carried encrypted (message.tcl "Carriers") too: they take
    # no cleartext after a restore either. And the lines that are to go
    # encrypted or not at all (sealedonly.tcl): one that waits goes from here.
    variable ModulesKept   {setting roster bookmarks mux_mode mux_domain mux_lobby_choice carried message_sealed_only}
    # The sync store (sync.tcl): its buckets' entries (b:<bid>), what the
    # hosts keep there since 1.3 (drafts, pins, workspaces, chat styles:
    # docs/protocol/sync-0.md 7.1), the account settings of 1.2's place.
    # The server's copy is sealed to the account's devices of then, which a
    # restored installation is not one of: the entries go in as written
    # here and not yet published (SyncBucketIn), so they go up from it and
    # merge with the account's by the newer stamp. A secret chat's entry
    # stays out (SyncBucketOut).
    variable SyncKeysKept  {b:}
    variable OmemoKeysKept {device/ pending/}
    # Matrix (matrix.tcl): the devices and users seen and the master keys
    # we verified, never the Olm account, the sessions or the seeds.
    variable MatrixKeysKept {device/ user/ xsign_verified/}
    # Delta Chat (deltachat.tcl): the contacts' public keys with what was
    # verified, the groups and the gateway; no invite, no join.
    variable MailKeysKept {peer/ group/ gw/}
    # OpenPGP (openpgp.tcl): the contacts' keys with the user's trust in them,
    # never the account's own key, which has its own backup (XEP-0373 5).
    variable OxKeysKept {peer.}
    # PEP nodes that are device state and stay out (the Matrix seeds, and
    # the sync store's secret tier since 1.4.0, are sealed to the devices
    # that hold them).
    variable PepNodesSkipped {eu.siacs.conversations.axolotl urn:xmpp:omemo https://ns.another.im/matrix-secrets/0
        https://ns.another.im/sync/0#secret}
    # What of a vcard-temp card is not restored: the binary properties,
    # which vcard.tcl never stores either (the avatar module keeps the
    # picture).
    variable BulkyVCard {PHOTO LOGO SOUND KEY}

    # A row of chat_message, every column the document carries.
    variable RowColumns {
        chat_jid timestamp from_jid from_resource body server_id own_id origin_id
        occupant_id edited_ts retracted reply_id reply_to raw_xml kind server_status
        remote_status encryption sender_fp fail_reason mentions_me attachments call
        forward thread thread_parent media mentions invite invite_room invite_id
        invite_state sticker sticker_pack sticker_pack_uri
        attach_to attached_ts poll contact spans notice location silent
        quick link_metadata eph_ttl eph_expires wire_id moderated_by retract_reason
        reply_fallback spoiler spoiler_hint
    }
    # The entry name of the installation-wide store.
    variable AccountsEntry "accounts.db"

    # The state of the walk an import or inspect is running (one at a time).
    variable st
    array set st {}
}

# ---------------------------------------------------------------------------
# errors
# ---------------------------------------------------------------------------

# Every refusal is -errorcode {TACKY BACKUP <NAME>}: FORMAT (not a backup,
# or a document this build does not read), TRUNCATED, TAMPERED, WRONG_KEY
# (the passphrase does not open a sealed file), TARGET_NOT_EMPTY, IO.
proc ::tacky_backup::Fail {name msg} {
    return -code error -errorcode [list TACKY BACKUP $name] $msg
}

proc ::tacky_backup::Format {msg} { Fail FORMAT $msg }

proc ::tacky_backup::Tampered {what} { Fail TAMPERED "backup tampered with: $what" }

proc ::tacky_backup::Truncated {} { Fail TRUNCATED "backup truncated: the file ends before its last chunk" }

proc ::tacky_backup::IoErr {what path msg} { Fail IO "cannot $what $path: $msg" }

# ---------------------------------------------------------------------------
# small codecs: bytes, stamps, nodes
# ---------------------------------------------------------------------------

proc ::tacky_backup::B64 {bytes} { binary encode base64 $bytes }

proc ::tacky_backup::UnB64 {text} {
    if {[catch {binary decode base64 -strict [string trim $text]} bytes]} {
        Format "a base64 value that does not decode"
    }
    return $bytes
}

proc ::tacky_backup::Utf8 {text} { encoding convertto utf-8 $text }
proc ::tacky_backup::FromUtf8 {bytes} { encoding convertfrom utf-8 $bytes }

proc ::tacky_backup::EscAttr {s} {
    string map {& &amp; < &lt; > &gt; ' &apos; \" &quot;} $s
}

# Days since 1970-01-01 to a civil date and back (Howard Hinnant's
# algorithms), so a stamp never depends on the clock's locale or range.
proc ::tacky_backup::CivilFromDays {z} {
    set z [expr {$z + 719468}]
    set era [expr {$z >= 0 ? $z / 146097 : ($z - 146096) / 146097}]
    set doe [expr {$z - $era * 146097}]
    set yoe [expr {($doe - $doe/1460 + $doe/36524 - $doe/146096) / 365}]
    set y [expr {$yoe + $era * 400}]
    set doy [expr {$doe - (365*$yoe + $yoe/4 - $yoe/100)}]
    set mp [expr {(5*$doy + 2) / 153}]
    set d [expr {$doy - (153*$mp + 2)/5 + 1}]
    set m [expr {$mp < 10 ? $mp + 3 : $mp - 9}]
    return [list [expr {$m <= 2 ? $y + 1 : $y}] $m $d]
}

proc ::tacky_backup::DaysFromCivil {y m d} {
    if {$m <= 2} { incr y -1 }
    set era [expr {$y >= 0 ? $y / 400 : ($y - 399) / 400}]
    set yoe [expr {$y - $era * 400}]
    set mp [expr {$m > 2 ? $m - 3 : $m + 9}]
    set doy [expr {(153*$mp + 2)/5 + $d - 1}]
    set doe [expr {$yoe*365 + $yoe/4 - $yoe/100 + $doy}]
    return [expr {$era * 146097 + $doe - 719468}]
}

proc ::tacky_backup::FloorDiv {a b} { expr {$a >= 0 ? $a / $b : -((-$a + $b - 1) / $b)} }

# Microseconds since the epoch as an XEP-0082 stamp with six fractional
# digits: 2026-09-23T12:00:00.000000Z.
proc ::tacky_backup::Stamp {micros} {
    set secs [FloorDiv $micros 1000000]
    set frac [expr {$micros - $secs * 1000000}]
    set days [FloorDiv $secs 86400]
    set sod [expr {$secs - $days * 86400}]
    lassign [CivilFromDays $days] y m d
    format "%04d-%02d-%02dT%02d:%02d:%02d.%06dZ" $y $m $d \
        [expr {$sod / 3600}] [expr {($sod % 3600) / 60}] [expr {$sod % 60}] $frac
}

# An XEP-0082 stamp (YYYY-MM-DDThh:mm:ss[.fff…](Z|±hh:mm)) to microseconds
# since the epoch, or "" for anything else.
proc ::tacky_backup::ParseStamp {s} {
    set s [string trim $s]
    if {![regexp {^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.(\d+))?(Z|[+-]\d\d:\d\d)$} \
              $s -> y mo d h mi sec fracDigits zone]} {
        return ""
    }
    scan "$y $mo $d $h $mi $sec" "%d %d %d %d %d %d" y mo d h mi sec
    if {$mo < 1 || $mo > 12 || $d < 1 || $d > 31 || $h > 23 || $mi > 59 || $sec > 60} {
        return ""
    }
    set frac 0
    if {$fracDigits ne ""} {
        set frac [scan [string range "${fracDigits}000000" 0 5] %d]
    }
    set offset 0
    if {$zone ne "Z"} {
        scan [string range $zone 1 2] %d oh
        scan [string range $zone 4 5] %d om
        set offset [expr {$oh * 3600 + $om * 60}]
        if {[string index $zone 0] eq "-"} { set offset [expr {-$offset}] }
    }
    set days [DaysFromCivil $y $mo $d]
    set secs [expr {$days * 86400 + $h * 3600 + $mi * 60 + $sec - $offset}]
    return [expr {$secs * 1000000 + $frac}]
}

proc ::tacky_backup::NowSecs {} { tacky::clock seconds }

# -- the node dict (tacky/xmpp) ---------------------------------------------

proc ::tacky_backup::Node {tag ns {attrs {}} {body ""} {children {}}} {
    dict create tag $tag body $body tail {} children $children ns $ns attrs $attrs
}

proc ::tacky_backup::Is {node ns tag} {
    expr {[dict get $node tag] eq $tag && [dict get $node ns] eq $ns}
}

proc ::tacky_backup::Attr {node name {default ""}} {
    set attrs [dict get $node attrs]
    if {[dict exists $attrs $name]} { return [dict get $attrs $name] }
    return $default
}

proc ::tacky_backup::HasAttr {node name} { dict exists [dict get $node attrs] $name }

# Every text node at this level, as minidom's Element::text(): the body and
# each child's tail.
proc ::tacky_backup::Text {node} {
    set out [dict get $node body]
    foreach c [dict get $node children] { append out [dict get $c tail] }
    return $out
}

proc ::tacky_backup::Children {node ns tag} {
    lmap c [dict get $node children] {
        if {![Is $c $ns $tag]} continue
        set c
    }
}

proc ::tacky_backup::Child {node ns tag} {
    foreach c [dict get $node children] {
        if {[Is $c $ns $tag]} { return $c }
    }
    return ""
}

proc ::tacky_backup::BoolAttr {node name} {
    expr {[Attr $node $name] in {true 1}}
}

proc ::tacky_backup::IntAttr {node name {default 0}} {
    set v [Attr $node $name]
    expr {[string is entier -strict $v] ? entier($v) : $default}
}

# One leaf element as text: `indent`, the element, a newline.
proc ::tacky_backup::El {node indent} {
    return "$indent[::tacky::core::xml::write $node]\n"
}

# The `<tag attr='v' …>` a container opens with, written by hand so the
# children can be streamed one by one; `attrs` is a dict.
proc ::tacky_backup::OpenTag {tag ns attrs} {
    set s "<$tag xmlns='[EscAttr $ns]'"
    dict for {k v} $attrs { append s " $k='[EscAttr $v]'" }
    return "$s>"
}

# ---------------------------------------------------------------------------
# the store side of the export
# ---------------------------------------------------------------------------

# A MUC conversation's chat key is room?join; a MUC private chat's is room/nick.
proc ::tacky_backup::IsRoomChat {chat} { string match "*?join" $chat }
proc ::tacky_backup::RoomOf {chat} {
    if {[IsRoomChat $chat]} {string range $chat 0 end-5} else {string cat $chat}
}

proc ::tacky_backup::IsOwn {row me} {
    if {[dict get $row own_id] ne ""} { return 1 }
    if {[IsRoomChat [dict get $row chat_jid]]} { return 0 }
    expr {[dict get $row from_jid] eq $me}
}

# Move a node and every descendant that shares its namespace (or has none)
# onto `ns`: what a stanza stored under jabber:server, or without a stream
# namespace, needs before it goes into a jabber:client archive.
proc ::tacky_backup::Rehome {node from ns} {
    if {[dict get $node ns] in [list $from ""]} { dict set node ns $ns }
    dict set node children [lmap c [dict get $node children] { Rehome $c $from $ns }]
    return $node
}

# The <message/> for a row: the stored stanza where there is one that parses,
# with the addressing a reader needs filled in; otherwise one built from the
# columns.
proc ::tacky_backup::MessageElement {row me} {
    variable NS_CLIENT
    variable NS_SID
    set own [IsOwn $row $me]
    set chat [dict get $row chat_jid]
    set room [IsRoomChat $chat]
    set el ""
    set raw [dict get $row raw_xml]
    if {$raw ne "" && ![catch {::tacky::core::xml::parse $raw} parsed]
            && [dict get $parsed tag] eq "message"} {
        set el $parsed
        if {[dict get $el ns] ne $NS_CLIENT} {
            set el [Rehome $el [dict get $el ns] $NS_CLIENT]
        }
    }
    if {$el eq ""} {
        set children {}
        if {[dict get $row body] ne ""} {
            lappend children [Node body $NS_CLIENT {} [dict get $row body]]
        }
        if {[dict get $row thread] ne ""} {
            set tattrs {}
            if {[dict get $row thread_parent] ne ""} {
                dict set tattrs parent [dict get $row thread_parent]
            }
            lappend children [Node thread $NS_CLIENT $tattrs [dict get $row thread]]
        }
        set el [Node message $NS_CLIENT {} "" $children]
    }
    if {![HasAttr $el type]} {
        dict set el attrs type [expr {$room ? "groupchat" : "chat"}]
    }
    if {$own && !$room} {
        set from $me
    } elseif {[dict get $row from_resource] eq ""} {
        set from [dict get $row from_jid]
    } else {
        set from "[dict get $row from_jid]/[dict get $row from_resource]"
    }
    if {$room} {
        set to [RoomOf $chat]
    } elseif {$own} {
        set to $chat
    } else {
        set to $me
    }
    if {![HasAttr $el from] && $from ne ""} { dict set el attrs from $from }
    if {![HasAttr $el to] && $to ne ""} { dict set el attrs to $to }
    set id [dict get $row own_id]
    if {$id eq ""} { set id [dict get $row origin_id] }
    if {![HasAttr $el id] && $id ne ""} { dict set el attrs id $id }
    if {[dict get $row origin_id] ne "" && [Child $el $NS_SID origin-id] eq ""} {
        dict lappend el children [Node origin-id $NS_SID [dict create id [dict get $row origin_id]]]
    }
    if {[dict get $row server_id] ne "" && [Child $el $NS_SID stanza-id] eq ""} {
        set by [if {$room} {RoomOf $chat} else {string cat $me}]
        dict lappend el children [Node stanza-id $NS_SID \
            [dict create id [dict get $row server_id] by $by]]
    }
    return $el
}

# A row's facets that no stanza carries, as our <row/>.
proc ::tacky_backup::RowExtension {row} {
    variable NS_AIM
    set attrs [dict create chat [dict get $row chat_jid] ts [dict get $row timestamp] \
        from [dict get $row from_jid]]
    foreach {attr col} {
        resource from_resource server-id server_id own-id own_id origin-id origin_id
        wire-id wire_id occupant-id occupant_id reply-id reply_id reply-to reply_to thread thread
        thread-parent thread_parent server-status server_status encryption encryption
        sender-fp sender_fp fail-reason fail_reason media media
        invite-room invite_room invite-id invite_id invite-state invite_state
    } {
        if {[dict get $row $col] ne ""} { dict set attrs $attr [dict get $row $col] }
    }
    set remote [dict get $row remote_status]
    if {$remote ne "none" && $remote ne ""} { dict set attrs remote-status $remote }
    if {[dict get $row edited_ts] != 0} { dict set attrs edited-ts [dict get $row edited_ts] }
    if {[dict get $row retracted] != 0} {
        dict set attrs retracted 1
        # A room's moderation of it (XEP-0425): who and why.
        foreach {col attr} {moderated_by moderated-by retract_reason retract-reason} {
            if {[dict get $row $col] ne ""} { dict set attrs $attr [dict get $row $col] }
        }
    }
    if {[dict get $row mentions_me] != 0} { dict set attrs mentions-me 1 }
    # A XEP-0449 sticker (1.0.6): drawn inline, with the pack it named.
    if {[dict get $row sticker] != 0} {
        dict set attrs sticker 1
        if {[dict get $row sticker_pack] ne ""} { dict set attrs sticker-pack [dict get $row sticker_pack] }
        # And (1.0.8) where the pack is.
        if {[dict get $row sticker_pack_uri] ne ""} {
            dict set attrs sticker-pack-uri [dict get $row sticker_pack_uri]
        }
    }
    set children {}
    if {[dict get $row attachments] ne ""} {
        lappend children [Node attachments $NS_AIM {} [dict get $row attachments]]
    }
    if {[dict get $row forward] ne ""} {
        lappend children [Node forward $NS_AIM {} [dict get $row forward]]
    }
    # XEP-0372 mentions and an invitation (message.tcl "Invites"), Tcl
    # values as the store keeps them.
    if {[dict get $row mentions] ne ""} {
        lappend children [Node mentions $NS_AIM {} [dict get $row mentions]]
    }
    if {[dict get $row invite] ne ""} {
        lappend children [Node invite $NS_AIM {} [dict get $row invite]]
    }
    # An attached caption's id and the row it is folded into,
    # and a poll, a card and spans, Tcl values as the store keeps them.
    if {[dict get $row attach_to] ne ""} { dict set attrs attach-to [dict get $row attach_to] }
    if {[dict get $row attached_ts] ne "" && [dict get $row attached_ts] != 0} {
        dict set attrs attached-ts [dict get $row attached_ts]
    }
    # And a notice (an OMEMO session's, a gateway's service message), a
    # shared place, and the silent mark.
    if {[dict get $row silent] ne "" && [dict get $row silent] != 0} { dict set attrs silent 1 }
    # A reply whose quote is not in the body.
    if {[dict get $row reply_fallback] ne "" && [dict get $row reply_fallback] != 0} {
        dict set attrs reply-fallback 1
    }
    # A XEP-0382 spoiler and its hint.
    if {[dict get $row spoiler] ne "" && [dict get $row spoiler] != 0} {
        dict set attrs spoiler 1
        if {[dict get $row spoiler_hint] ne ""} { dict set attrs spoiler-hint [dict get $row spoiler_hint] }
    }
    foreach col {poll contact spans notice location} {
        if {[dict get $row $col] ne ""} {
            lappend children [Node $col $NS_AIM {} [dict get $row $col]]
        }
    }
    # The quick responses and link
    # previews the sender attached, Tcl values as the store keeps them, and
    # a XEP-0466 row's timer and end, so a restore deletes it on time.
    foreach {col el} {quick quick link_metadata link-metadata} {
        if {[dict get $row $col] ne ""} {
            lappend children [Node $el $NS_AIM {} [dict get $row $col]]
        }
    }
    foreach {col attr} {eph_ttl eph-ttl eph_expires eph-expires} {
        if {[dict get $row $col] ne "" && [dict get $row $col] != 0} {
            dict set attrs $attr [dict get $row $col]
        }
    }
    return [Node row $NS_AIM $attrs "" $children]
}

proc ::tacky_backup::DictGet {d k {default ""}} {
    dict getdef $d $k $default
}

# A bookmark as the client stores it (jid name autojoin nick password
# extensions) to the XEP-0402 <conference/>; an error for a value that is not
# such a dict.
proc ::tacky_backup::BookmarkToElement {payload} {
    variable NS_BOOKMARKS
    set d [FromUtf8 $payload]
    if {[catch {dict size $d}]} { error "a bookmark that is not a dict" }
    set attrs [dict create autojoin [expr {[DictGet $d autojoin] in {1 true} ? "true" : "false"}]]
    if {[DictGet $d name] ne ""} { dict set attrs name [DictGet $d name] }
    set children {}
    if {[DictGet $d nick] ne ""} { lappend children [Node nick $NS_BOOKMARKS {} [DictGet $d nick]] }
    if {[DictGet $d password] ne ""} {
        lappend children [Node password $NS_BOOKMARKS {} [DictGet $d password]]
    }
    set ext [DictGet $d extensions]
    if {$ext ne ""} {
        if {![dict exists $ext tag]} { error "a bookmark extension that is not a node" }
        if {[dict get $ext ns] eq ""} { dict set ext ns $NS_BOOKMARKS }
        lappend children $ext
    }
    return [Node conference $NS_BOOKMARKS $attrs "" $children]
}

# The inverse: a <conference/> for room `jid` to the client's value.
proc ::tacky_backup::ElementToBookmark {jid el} {
    variable NS_BOOKMARKS
    set nick [Child $el $NS_BOOKMARKS nick]
    set password [Child $el $NS_BOOKMARKS password]
    set ext [Child $el $NS_BOOKMARKS extensions]
    Utf8 [dict create jid $jid name [Attr $el name] \
        autojoin [expr {[Attr $el autojoin] in {true 1} ? 1 : 0}] \
        nick [if {$nick ne ""} {Text $nick}] \
        password [if {$password ne ""} {Text $password}] \
        extensions $ext]
}

# The node configuration form XEP-0227 wants beside each exported node, at
# the access model the node has: a server importing the document creates
# the node so, and a wider one would show it to more people than the user
# chose. Bookmarks are a whitelist, the vCard4 item open or presence as the
# profile's access says ($vcardAccess, public or contacts), and every other
# node of ours is published at the server's default, presence.
proc ::tacky_backup::NodeConfig {node {vcardAccess ""}} {
    variable NS_PUBSUB_OWNER
    variable NS_DATA
    variable NS_NODE_CONFIG
    variable NS_BOOKMARKS
    variable NS_VCARD4
    if {$node in [list $NS_BOOKMARKS storage:bookmarks]} {
        set access whitelist
    } elseif {$node eq $NS_VCARD4 && $vcardAccess eq "public"} {
        set access open
    } else {
        set access presence
    }
    set field [list {var value {type ""}} {
        set attrs [dict create var $var]
        if {$type ne ""} { dict set attrs type $type }
        ::tacky_backup::Node field $::tacky_backup::NS_DATA $attrs "" \
            [list [::tacky_backup::Node value $::tacky_backup::NS_DATA {} $value]]
    }]
    set x [Node x $NS_DATA [dict create type submit] "" [list \
        [apply $field FORM_TYPE $NS_NODE_CONFIG hidden] \
        [apply $field pubsub#access_model $access] \
        [apply $field pubsub#persist_items true] \
        [apply $field pubsub#max_items max]]]
    Node configure $NS_PUBSUB_OWNER [dict create node $node] "" [list $x]
}

# How the account connects, as attributes of its <account/>: `proxy`, `tor`
# and `i2p`, and `sasl2` where the user chose one (account.tcl's header). The
# proxy's password goes only into a sealed document that holds the account's
# too (`login`); without it the restored account is refused by its proxy
# until the user gives it again, and never dials around it (Tor takes the
# login with an empty password: a circuit of its own all the same).
proc ::tacky_backup::RouteOut {settings login} {
    set out {}
    set proxy [dict getdef $settings proxy ""]
    if {!$login} { set proxy [::tacky::xmpp::proxy::without_password $proxy] }
    if {$proxy ne ""} { dict set out proxy $proxy }
    foreach key {tor i2p} {
        if {[dict getdef $settings $key 0]} { dict set out $key true }
    }
    set sasl2 [dict getdef $settings sasl2 ""]
    if {$sasl2 ne ""} { dict set out sasl2 [expr {$sasl2 ? "true" : "false"}] }
    return $out
}

# The same read back: {proxy tor i2p sasl2 sasl_pin}, "" for what the
# document does not say (one written before 1.5.0 says nothing of any). A
# route this build cannot take as it is written fails the restore, since the
# account would sign in directly without it. So does an attribute `route-*`,
# the names kept for ways to connect a later version adds: it is to write
# them so, for this one to refuse what it cannot do.
proc ::tacky_backup::RouteIn {jid accountNode} {
    if {$accountNode eq ""} { return {"" "" "" "" ""} }
    foreach name [dict keys [dict get $accountNode attrs]] {
        if {[string match route-* $name]} { Format "$jid connects in a way this version does not know" }
    }
    set proxy [Attr $accountNode proxy]
    foreach key {tor i2p} {
        set $key [expr {[BoolAttr $accountNode $key] ? 1 : ""}]
        if {[Attr $accountNode $key] ni {"" true false 1 0}} { Format "the $key of $jid is not true or false" }
    }
    if {[catch {::tacky::xmpp::proxy::parse $proxy}]} { Format "the proxy of $jid does not read" }
    if {$tor ne "" && $i2p ne ""} { Format "$jid goes through both Tor and I2P" }
    set sasl2 ""
    if {[Attr $accountNode sasl2] ne ""} { set sasl2 [expr {[BoolAttr $accountNode sasl2] ? 1 : 0}] }
    set pin [Attr $accountNode sasl-pin]
    # A pin of words this build does not know is recorded afresh, and RFC
    # 6120 SASL chosen leaves none of SASL2 (account.tcl SaslDowngrade).
    if {$sasl2 eq "0"} { set pin "" }
    if {$pin ne "" && [catch {::tacky::xmpp::session::sasl::PinMerge {} $pin} pin]} { set pin "" }
    return [list $proxy $tor $i2p $sasl2 $pin]
}

# The resource the user chose, as account.tcl's `set -resource` would have
# kept it, or "" for one it would have refused.
proc ::tacky_backup::ChosenIn {jid name} {
    if {$name eq "" || [string length [encoding convertto utf-8 $name]] > 256 || ![jid valid "$jid/$name"]} {
        return ""
    }
    return [jid resource [jid norm "$jid/$name"]]
}

# One account's <user> element as text, streamed leaf by leaf. `store` is
# the account's tacky_store or "" for an account that never connected.
# With `emit`, a command prefix, the text is handed to it a piece at a time
# as the archive is written (the export's stream), and what is answered is
# the rest. `proxyLogin` 1 writes the proxy's password too (RouteOut).
proc ::tacky_backup::WriteUser {store settings passwords {emit ""} {proxyLogin 0}} {
    variable NS_AIM
    variable NS_ROSTER
    variable NS_PUBSUB
    variable NS_PUBSUB_OWNER
    variable NS_PIE_MAM
    variable NS_MAM
    variable NS_FORWARD
    variable NS_DELAY
    variable NS_BOOKMARKS
    variable NS_NICK
    variable NS_VCARD4
    variable NS_VCARD_TEMP
    variable RowColumns
    variable PepNodesSkipped
    variable ModulesKept
    variable OmemoKeysKept
    set me [dict get $settings jid]
    jid explode $me e
    set open "    <user name='[EscAttr $e(username)]'"
    if {$passwords && [dict get $settings password] ne ""} {
        append open " password='[EscAttr [dict get $settings password]]'"
    }
    append open ">\n"
    set out $open

    # Our own facets of the account, and the per-account state that has no
    # element in the specification, gathered while the tables are read and
    # written as the last child.
    set acct [dict create enabled [expr {[dict get $settings enabled] ? "true" : "false"}]]
    foreach {attr key} {resource resource websocket-url websocket_url host host port port tls tls
                        sasl-pin sasl_pin chosen-resource chosen_resource} {
        if {[dict getdef $settings $key ""] ne ""} { dict set acct $attr [dict get $settings $key] }
    }
    set acct [dict merge $acct [RouteOut $settings $proxyLogin]]
    set client [list [Node account $NS_AIM $acct]]

    set acc ""
    if {$store ne ""} { set acc [$store account_find $me] }
    if {$acc eq ""} {
        append out [ClientText $client] "    </user>\n"
        return $out
    }
    set db [$store db]
    # The secret chats (otr.tcl): off the record, so nothing of them -- a
    # row, a read point, a mute, a draft, a pin -- goes into a backup.
    set secret [SecretChats $db $acc]

    # The roster.
    set items {}
    $db eval {SELECT bare_jid, name, subscription, ask, groups, approved FROM roster
              WHERE account_id = $acc ORDER BY bare_jid} r {
        set attrs [dict create jid $r(bare_jid) subscription $r(subscription)]
        if {$r(name) ne ""} { dict set attrs name $r(name) }
        if {$r(ask) ne ""} { dict set attrs ask $r(ask) }
        if {$r(approved) != 0} { dict set attrs approved true }
        set groups [lmap g [split $r(groups) \n] { if {$g eq ""} continue; Node group $NS_ROSTER {} $g }]
        lappend items [Node item $NS_ROSTER $attrs "" $groups]
    }
    if {[llength $items]} {
        set qattrs {}
        set version [$db onecolumn {SELECT version FROM roster_meta WHERE account_id = $acc}]
        if {$version ne ""} { dict set qattrs ver $version }
        append out "      [OpenTag query $NS_ROSTER $qattrs]\n"
        foreach item $items { append out [El $item "        "] }
        append out "      </query>\n"
    }

    # The account's own PEP nodes, grouped by node (the query orders them).
    # Our vcard-temp, which vcard.tcl keeps beside them under the node name
    # "vcard-temp", is no PEP node: XEP-0227 §4.7 has it as the <vCard/>
    # child of <user/>. The vCard4 node's `access` item is the profile's
    # choice, not an item of the node.
    set nodes {}
    set vcardTemp ""
    set vcardAccess ""
    $db eval {SELECT node, item_id, payload, at FROM pep_items
              WHERE account_id = $acc AND publisher = $me ORDER BY node, item_id} r {
        set skip 0
        foreach p $PepNodesSkipped { if {[string match "$p*" $r(node)]} { set skip 1 } }
        if {$skip} continue
        if {$r(node) eq $NS_VCARD_TEMP && $r(item_id) eq "current"} {
            catch {set vcardTemp [::tacky::core::xml::parse [FromUtf8 $r(payload)]]}
            if {$vcardTemp ne "" && [dict get $vcardTemp tag] eq "vCard"} continue
            set vcardTemp ""
        }
        if {$r(node) eq $NS_VCARD4 && $r(item_id) eq "access"} {
            set vcardAccess [FromUtf8 $r(payload)]
            lappend client [Node pep-item $NS_AIM \
                [dict create node $r(node) id $r(item_id) at $r(at)] [B64 $r(payload)]]
            continue
        }
        set converted ""
        if {$r(node) eq $NS_BOOKMARKS} {
            catch {set converted [BookmarkToElement $r(payload)]}
        } elseif {$r(node) eq $NS_NICK} {
            set converted [Node nick $NS_NICK {} [FromUtf8 $r(payload)]]
        } else {
            catch {set converted [::tacky::core::xml::parse [FromUtf8 $r(payload)]]}
        }
        if {$converted ne ""} {
            dict lappend nodes $r(node) [Node item $NS_PUBSUB [dict create id $r(item_id)] "" [list $converted]]
        } else {
            lappend client [Node pep-item $NS_AIM \
                [dict create node $r(node) id $r(item_id) at $r(at)] [B64 $r(payload)]]
        }
    }
    if {$vcardTemp ne ""} {
        append out [El [dict replace $vcardTemp ns $NS_VCARD_TEMP] "      "]
    }
    if {[dict size $nodes]} {
        append out "      [OpenTag pubsub $NS_PUBSUB_OWNER {}]\n"
        foreach node [dict keys $nodes] { append out [El [NodeConfig $node $vcardAccess] "        "] }
        append out "      </pubsub>\n"
        append out "      [OpenTag pubsub $NS_PUBSUB {}]\n"
        dict for {node list} $nodes {
            append out "        [OpenTag items $NS_PUBSUB [dict create node $node]]\n"
            foreach item $list { append out [El $item "          "] }
            append out "        </items>\n"
        }
        append out "      </pubsub>\n"
    }

    # The archive: every row, oldest first, across the account's chats. A
    # chat's run of OMEMO messages this device cannot read is a count of
    # this device's, not a message (messagestore absorbUnreadable); a
    # notice is about this device's own sessions, which a restored install,
    # a new device, does not have -- except a gateway's service
    # message, which is the chat's own history.
    #
    # The order is the rows' keys alone, sorted off the primary key's index
    # (the subquery), each row then read by its rowid in that order (CROSS
    # JOIN keeps the sorted keys the outer loop; LIMIT -1 keeps the
    # subquery's ORDER BY, which the planner may drop from a joined one
    # without a limit): sorted whole, every row with its stanza would go
    # through a sorter held in memory (SQLITE_TEMP_STORE=2), the archive's
    # size again.
    set opened 0
    set pending 0
    set now [tacky::clock microseconds]
    $db eval "SELECT [join [lmap c $RowColumns { string cat m. $c }] {, }]
              FROM (SELECT rowid AS k FROM chat_message WHERE account_id = \$acc
                    ORDER BY timestamp, chat_jid LIMIT -1) s
                CROSS JOIN chat_message m ON m.rowid = s.k
              WHERE m.unreadable != 'run' AND (m.notice = '' OR m.notice LIKE 'type service %')
                AND m.encryption NOT IN ('otr', 'mtproto')" r {
        if {$r(chat_jid) in $secret} continue
        if {!$opened} {
            append out "      [OpenTag archive $NS_PIE_MAM {}]\n"
            set opened 1
        }
        set row [dict create]
        foreach c $RowColumns { dict set row $c $r($c) }
        # An ephemeral row whose end has passed and the sweep has not taken
        # yet is gone already. One the sweep retracted (with preserve_history
        # on) is history like any retraction and goes, a tombstone with nothing
        # of what it said.
        if {$r(eph_expires) != 0 && $r(eph_expires) <= $now && !$r(retracted)} continue
        if {$r(kind) eq "hole"} {
            set el [Node hole $NS_AIM [dict create chat $r(chat_jid) ts $r(timestamp)]]
        } elseif {$r(call) ne ""} {
            set el [Node call $NS_AIM [dict create chat $r(chat_jid) ts $r(timestamp) from $r(from_jid)] $r(call)]
        } else {
            set id "local-$r(timestamp)"
            foreach cand [list $r(server_id) $r(origin_id) $r(own_id)] {
                if {$cand ne ""} { set id $cand; break }
            }
            set forwarded [Node forwarded $NS_FORWARD {} "" [list \
                [Node delay $NS_DELAY [dict create stamp [Stamp $r(timestamp)]]] \
                [MessageElement $row $me]]]
            set el [Node result $NS_MAM [dict create id $id] "" [list $forwarded [RowExtension $row]]]
        }
        append out [El $el "        "]
        # Handed on every 500 rows (a few hundred kB): `string length` of
        # the growing text would count its characters at each row.
        if {$emit ne "" && [incr pending] >= 500} {
            {*}$emit $out
            set out ""
            set pending 0
        }
    }
    if {$opened} { append out "      </archive>\n" }

    # What else the client keeps per account. (<archive-sync/>, which pie.rs
    # wrote from the archive_sync table, is gone with that table: nothing
    # ever wrote it; a document carrying one is read past.)
    $db eval {SELECT chat_jid, read_ts, read_id FROM chat_own_read WHERE account_id = $acc ORDER BY chat_jid} r {
        if {$r(chat_jid) in $secret} continue
        set attrs [dict create chat $r(chat_jid) ts $r(read_ts)]
        if {$r(read_id) ne ""} { dict set attrs id $r(read_id) }
        lappend client [Node read $NS_AIM $attrs]
    }
    $db eval {SELECT chat_jid, muted, mentions FROM chat_notify WHERE account_id = $acc ORDER BY chat_jid} r {
        if {$r(chat_jid) in $secret} continue
        lappend client [Node notify $NS_AIM [dict create chat $r(chat_jid) \
            muted [expr {$r(muted) ? "true" : "false"}] mentions [expr {$r(mentions) ? "true" : "false"}]]]
    }
    $db eval {SELECT chat_jid, target_id, sender_id, sender_label, is_own, emojis, ts, seal FROM message_reaction
              WHERE account_id = $acc ORDER BY chat_jid, target_id, sender_id} r {
        if {$r(chat_jid) in $secret} continue
        set attrs [dict create chat $r(chat_jid) target $r(target_id) sender $r(sender_id) ts $r(ts)]
        if {$r(sender_label) ne ""} { dict set attrs label $r(sender_label) }
        if {$r(is_own)} { dict set attrs own true }
        if {$r(seal) ne ""} { dict set attrs seal $r(seal) }
        lappend client [Node reaction $NS_AIM $attrs $r(emojis)]
    }
    # The ids of the messages the user deleted (message_deleted, since
    # 1.2.0), so a restored installation's catch-up does not bring them
    # back. A store from before the table has none to give.
    if {[$db exists {SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'message_deleted'}]} {
        $db eval {SELECT chat_jid, wire_id, kind, from_jid, from_resource, deleted_at, body_hash FROM message_deleted
                  WHERE account_id = $acc ORDER BY chat_jid, wire_id, kind} r {
            if {$r(chat_jid) in $secret} continue
            set attrs [dict create chat $r(chat_jid) id $r(wire_id) kind $r(kind) ts $r(deleted_at)]
            if {$r(from_jid) ne ""} { dict set attrs from $r(from_jid) }
            if {$r(from_resource) ne ""} { dict set attrs resource $r(from_resource) }
            if {$r(body_hash) ne ""} { dict set attrs hash $r(body_hash) }
            lappend client [Node deleted $NS_AIM $attrs]
        }
    }
    $db eval {SELECT module, key, value FROM module_state WHERE account_id = $acc ORDER BY module, key} r {
        if {![ModuleStateKept $r(module) $r(key)]} continue
        if {![ModuleValueKept $r(module) $r(value)]} continue
        set value [WithoutSecret $r(module) $r(key) $r(value) $secret]
        if {$r(module) eq "sync"} { set value [SyncBucketOut $value $secret] }
        if {$value eq "-"} continue
        lappend client [Node module-state $NS_AIM [dict create module $r(module) key $r(key)] [B64 $value]]
    }
    # The XEP-0449 packs (1.0.6), restricted ones included, which are on no
    # node: each as its <pack/> as kept, with its id, hash and place, and
    # (1.1.0-beta1) whether the server took it on the account's node and the pack
    # it is to replace there (stickers.tcl OnOwnItems).
    $db eval {SELECT id, hash, restricted, position, xml, published, replaces FROM sticker_pack
              WHERE account_id = $acc ORDER BY position} r {
        set attrs [dict create id $r(id) hash $r(hash) restricted $r(restricted) \
            position $r(position) published $r(published)]
        if {$r(replaces) ne ""} { dict set attrs replaces $r(replaces) }
        lappend client [Node sticker-pack $NS_AIM $attrs $r(xml)]
    }
    append out [ClientText $client] "    </user>\n"
    return $out
}

# The secret chats' JIDs: OTR's (otr.tcl's module_state `otr` `chats`) and
# MTProto's (mtproto.tcl's mtproto_chat, whose rows and files are never in
# a backup either: the key lives on this device only).
proc ::tacky_backup::SecretChats {db acc} {
    set out {}
    catch {set out [$db eval {SELECT chat_jid FROM mtproto_chat WHERE account_id = $acc}]}
    set raw [$db onecolumn {SELECT value FROM module_state
                            WHERE account_id = $acc AND module = 'otr' AND key = 'chats'}]
    if {$raw eq "" || [catch {FromUtf8 $raw} text] || [catch {llength $text}]} { return $out }
    return [concat $out $text]
}

# A setting with every secret chat taken out of it, or "-" for one that is
# a secret chat's alone (its draft): the chat list's pins and closed chats
# (lists of chat JIDs), chatsync's mutes and pinned messages (dicts keyed by
# chat JID); "-" for the mark of a line in one (sealedonly.tcl). Anything else, or a value that does not parse, as it is.
proc ::tacky_backup::WithoutSecret {module key value secret} {
    if {$module eq "message_sealed_only" && ![catch {FromUtf8 $value} chat] && $chat in $secret} { return "-" }
    if {$module ne "setting" || ![llength $secret]} { return $value }
    if {[regexp {^draft(?:_cleared)?:(.*)$} $key -> jid]} {
        return [if {$jid in $secret} {string cat -} else {string cat $value}]
    }
    if {[catch {FromUtf8 $value} text]} { return $value }
    switch -- $key {
        chatlist_pinned - chatlist_closed {
            if {[catch {lmap jid $text { if {$jid in $secret} continue; string cat $jid }} kept]} { return $value }
            return [Utf8 $kept]
        }
        chatsync_mutes - chatsync_pins {
            if {[catch {dict size $text}]} { return $value }
            foreach jid $secret { dict unset text $jid }
            return [Utf8 $text]
        }
    }
    return $value
}

# A sync store bucket (module state sync b:<bid>, a dict {entries {NS\0KEY
# {value V ts T dev D del 0|1 u 0|1}} gc G seen S dirty 0|1}) as a backup
# carries it: what this device last read of the node (seen, dirty) left
# out, and every entry whose key names a secret chat ($secret: draft/J,
# pins/J, chatstyle/J); "-" for a bucket left with nothing, the value as
# it is when it does not parse.
proc ::tacky_backup::SyncBucketOut {value secret} {
    if {[catch {FromUtf8 $value} text] || [catch {dict get $text entries} entries]} { return $value }
    set kept {}
    dict for {k e} $entries {
        set key [lindex [split $k \x00] 1]
        if {[regexp {^[^/]+/(.+)$} $key -> jid] && $jid in $secret} continue
        dict set kept $k $e
    }
    if {![dict size $kept]} { return "-" }
    return [Utf8 [dict create entries $kept gc [dict getdef $text gc 0]]]
}

# A sync store bucket from a backup as the store keeps it on this new
# device: every entry written here and not yet published (u 1), the bucket
# dirty, nothing of the node read (no seen), so the store sends them up at
# its first session and merges them with the account's by the newer stamp.
proc ::tacky_backup::SyncBucketIn {value} {
    if {[catch {FromUtf8 $value} text] || [catch {dict get $text entries} entries]
            || [catch {dict size $entries}]} {
        return ""
    }
    set out {}
    dict for {k e} $entries {
        if {[catch {dict size $e}]} continue
        dict set out $k [dict replace $e u 1]
    }
    if {![dict size $out]} { return "" }
    return [Utf8 [dict create entries $out gc [dict getdef $text gc 0] seen "" dirty 1]]
}

proc ::tacky_backup::ModuleValueKept {module value} {
    switch -- $module {
        mux_mode { return [expr {$value in {encrypted sealed unsupported}}] }
        mux_domain { return [expr {$value eq "1"}] }
        mux_lobby_choice { return [expr {$value in {ask encrypt clear}}] }
    }
    return 1
}

proc ::tacky_backup::ModuleStateKept {module key} {
    variable ModulesKept
    variable OmemoKeysKept
    variable MatrixKeysKept
    variable SyncKeysKept
    variable MailKeysKept
    variable OxKeysKept
    if {$module in $ModulesKept} { return 1 }
    if {$module eq "chatmail"} {
        foreach p $MailKeysKept { if {[string match "$p*" $key]} { return 1 } }
    }
    if {$module eq "sync"} {
        foreach p $SyncKeysKept { if {[string match "$p*" $key]} { return 1 } }
    }
    if {$module eq "omemo"} {
        foreach p $OmemoKeysKept { if {[string match "$p*" $key]} { return 1 } }
    }
    if {$module eq "matrix"} {
        foreach p $MatrixKeysKept { if {[string match "$p*" $key]} { return 1 } }
    }
    if {$module eq "ox"} {
        foreach p $OxKeysKept { if {[string match "$p*" $key]} { return 1 } }
    }
    return 0
}

# An installation certificate record (setting.tcl, certificates.tcl) as an
# import may restore it: the pin as given, an ignore_certificate_errors
# exception for the certificate it names ending at most the seven days the
# method gives from now (rule 6's
# bound; a document is anyone's text, and an exception years ahead would
# accept any certificate on the host until then). A record that is no record
# is left out ("").
proc ::tacky_backup::CertOnImport {value} {
    if {[catch {encoding convertfrom utf-8 $value} text]
            || [catch {dict size $text}]} {
        return ""
    }
    set rec [dict merge [::tacky_cert::blank] [dict filter $text key \
        sha256 trusted_at ignore_until ignored_at ignore_sha256 pin_use \
        other_sha256 other_trusted_at ignore_use]]
    set until [dict get $rec ignore_until]
    if {$until ne ""} {
        set now [tacky::clock seconds]
        set limit [expr {$now + [::tacky_cert::ignore_seconds]}]
        if {![string is entier -strict $until]} {
            dict set rec ignore_until ""
            dict set rec ignored_at ""
        } elseif {$until > $limit} {
            dict set rec ignore_until $limit
            dict set rec ignored_at $now
        }
    }
    # An exception names the one certificate it accepts; one that names
    # none (or a document's garbage) has ended.
    set rec [::tacky_cert::complete $rec]
    if {[dict get $rec sha256] eq "" && [dict get $rec ignore_until] eq ""} { return "" }
    return [encoding convertto utf-8 $rec]
}

proc ::tacky_backup::ClientText {children} {
    variable NS_AIM
    set out "      [OpenTag client $NS_AIM {}]\n"
    foreach c $children { append out [El $c "        "] }
    append out "      </client>\n"
}

# The document, from <?xml to </server-data>, handed to the command prefix
# `emit` as it is written: first `begin N`, N the accounts it holds, then
# `put NAME TEXT` for each piece in order, NAME the entry the text belongs
# to -- the installation's part under the accounts entry's name, then each
# account's under its file's, in file order -- or "" for the containers
# between them. An account's text comes in pieces (WriteUser), so no
# account, nor the document, is ever held whole. `files` is the dict entry
# name -> live path; `rawkey` opens the live per-account files and
# `accountsRawkey` accounts.db ("" for a plaintext installation; the same
# DEK unless the store is split into two tiers, storage.tcl's header).
proc ::tacky_backup::WriteDocument {files rawkey accountsRawkey passwords generator emit {proxyLogin 0}} {
    variable NS_PIE
    variable NS_AIM
    variable AccountsEntry
    if {![dict exists $files $AccountsEntry]} { Format "no accounts.db among the entries" }
    set keyopts [expr {$rawkey ne "" ? [list -rawkey $rawkey] : {}}]
    set accountsKeyopts [expr {$accountsRawkey ne "" ? [list -rawkey $accountsRawkey] : {}}]
    set accounts [tacky_store %AUTO% -path [dict get $files $AccountsEntry] {*}$accountsKeyopts]
    try {
        # The resource the user chose lies beside the row (account.tcl
        # ChosenResource).
        set settings [lmap s [$accounts account_list] {
            dict set s chosen_resource [$accounts module_get_text [dict get $s account] account resource]
        }]
        set head "<?xml version='1.0' encoding='UTF-8'?>\n<server-data xmlns='$NS_PIE'>\n"
        append head "  [OpenTag installation $NS_AIM [dict create \
            created [Stamp [expr {[NowSecs] * 1000000}]] generator $generator]]\n"
        set db [$accounts db]
        # Not the store's line mark (storage LINE_MARK): it says which line
        # wrote that file, not anything of the installation's, and a store a
        # backup is restored into is marked by the build that restores it.
        lassign $::tacky::core::storage::LINE_MARK lineModule lineKey
        $db eval {SELECT module, key, value FROM app_state ORDER BY module, key} r {
            if {$r(module) eq $lineModule && $r(key) eq $lineKey} continue
            append head [El [Node app-state $NS_AIM [dict create module $r(module) key $r(key)] [B64 $r(value)]] "    "]
        }
        append head "  </installation>\n"
    } finally {
        $accounts destroy
    }
    {*}$emit begin [llength $settings]
    {*}$emit put $AccountsEntry $head

    # Accounts grouped by domain, each domain one <host/>.
    set byHost [dict create]
    foreach s $settings {
        jid explode [dict get $s jid] e
        dict lappend byHost $e(domain) $s
    }
    foreach host [lsort [dict keys $byHost]] {
        {*}$emit put "" "  <host jid='[EscAttr $host]'>\n"
        foreach s [dict get $byHost $host] {
            set name "[dict get $s jid].aps"
            set store ""
            if {[dict exists $files $name]} {
                set store [tacky_store %AUTO% -path [dict get $files $name] {*}$keyopts]
            }
            try {
                {*}$emit put $name [WriteUser $store $s $passwords [list {*}$emit put $name] $proxyLogin]
            } finally {
                if {$store ne ""} { $store destroy }
            }
        }
        {*}$emit put "" "  </host>\n"
    }
    {*}$emit put "" "</server-data>\n"
    return
}

# ---------------------------------------------------------------------------
# export
# ---------------------------------------------------------------------------

proc ::tacky_backup::CreatePrivate {path} {
    if {[catch {open $path {WRONLY CREAT EXCL} 0o600} fh]} {
        IoErr create $path $fh
    }
    fconfigure $fh -translation binary
    return $fh
}

# Write the installation -- `files` a dict of entry name -> live path, the
# names being accounts.db and <jid>.aps -- as a XEP-0227 document to `out`.
#
#   tacky_backup export OUT PASSPHRASE FILES ?-format sealed|plain?
#       ?-passwords 0|1? ?-generator TEXT? ?-rawkey DEK? ?-accounts-rawkey DEK?
#
# -rawkey opens the live files (the DEK of an encrypted installation; none
# for a plaintext one); they are read through connections of their own and
# never written to. -accounts-rawkey, when given, opens accounts.db instead
# of -rawkey, which then opens the per-account files alone: a store split
# into two tiers (storage.tcl) has accounts.db under one DEK and
# the per-account files under another. The document is the same either way. The passphrase is required for a sealed export and
# ignored for a plain one. Returns {entries {{name N size N sha256 {}} …}
# bytes N accounts {jid …}}, the entry sizes being each part's bytes in the
# document; on any error `out` is removed.
proc ::tacky_backup::export {out passphrase files args} {
    set format sealed; set passwords 1; set generator ""; set rawkey ""
    set accountsRawkey ""; set accountsKeyGiven 0
    foreach {k v} $args {
        switch -- $k {
            -format    { set format $v }
            -passwords { set passwords $v }
            -generator { set generator $v }
            -rawkey    { set rawkey $v }
            -accounts-rawkey { set accountsRawkey $v; set accountsKeyGiven 1 }
            default    { error "tacky_backup export: unknown option $k" }
        }
    }
    if {!$accountsKeyGiven} { set accountsRawkey $rawkey }
    if {$format ni {sealed plain}} { error "format must be sealed or plain" }
    if {![dict size $files]} { Format "nothing to back up" }
    if {[file exists $out]} { Fail IO "$out already exists" }
    if {$format eq "sealed" && $passphrase eq ""} { Format "a sealed backup needs a passphrase" }
    set fh [CreatePrivate $out]
    # The document goes to the file as it is written (ExportPut): plain, or
    # gzipped through a stream into the sealed chunks, so neither the
    # document nor its gzip is ever held whole. The export's state is the
    # namespace's Export while it runs.
    variable Export
    set Export [dict create fh $fh format $format entries {} gz "" buf "" counter 0 \
        passphrase $passphrase]
    try {
        WriteDocument $files $rawkey $accountsRawkey $passwords $generator \
            ::tacky_backup::ExportPut [expr {$passwords && $format eq "sealed"}]
        if {$format eq "sealed"} {
            set gz [dict get $Export gz]
            $gz put -finalize ""
            ExportChunks 1
            $gz close
            dict set Export gz ""
        }
        close $fh
        set fh ""
        set entries {}
        set accounts {}
        set total 0
        dict for {name size} [dict get $Export entries] {
            lappend entries [dict create name $name size $size sha256 ""]
            if {$name ne "accounts.db"} { lappend accounts [file rootname $name] }
            incr total $size
        }
        return [dict create entries $entries bytes $total accounts $accounts]
    } on error {msg opts} {
        if {[dict get $Export gz] ne ""} { catch {[dict get $Export gz] close} }
        if {$fh ne ""} { catch {close $fh} }
        catch {file delete -force -- $out}
        return -options $opts $msg
    } finally {
        set Export ""
    }
}

# WriteDocument's `emit` for export, its state in Export: `begin N` writes
# a sealed file's header (N, the accounts, is in it) and opens the gzip
# stream; `put NAME TEXT` counts the text's bytes to its entry and writes
# them, plain or through the gzip into the chunks.
proc ::tacky_backup::ExportPut {what args} {
    variable Magic
    variable Version
    variable SaltLen
    variable NonceLen
    variable StreamLen
    variable AadDek
    variable Argon2
    variable NS_PIE
    variable Export
    set fh [dict get $Export fh]
    if {$what eq "begin"} {
        if {[dict get $Export format] ne "sealed"} return
        set dek [::tacky::core::keyring::random 32]
        set salt [::tacky::core::keyring::random $SaltLen]
        set kek [::tacky::core::keyring::argon2id [dict get $Export passphrase] $salt \
            [dict get $Argon2 m] [dict get $Argon2 t] [dict get $Argon2 p]]
        set nonce [::tacky::core::keyring::random $NonceLen]
        set ct [::tacky::core::keyring::seal $kek $nonce [Utf8 $AadDek] $dek]
        set stream [::tacky::core::keyring::random $StreamLen]
        set header [HeaderJson [dict create v $Version created [NowSecs] \
            accounts [lindex $args 0] format $NS_PIE compression gzip \
            kdf [dict create alg argon2id m [dict get $Argon2 m] t [dict get $Argon2 t] \
                p [dict get $Argon2 p] salt $salt] \
            dek [dict create nonce $nonce ct $ct] stream $stream]]
        puts -nonewline $fh "$Magic\n"
        puts -nonewline $fh [Utf8 $header]
        puts -nonewline $fh "\n"
        dict set Export dek $dek
        dict set Export stream $stream
        dict set Export gz [zlib stream gzip]
        return
    }
    lassign $args name text
    set bytes [Utf8 $text]
    unset text
    if {$name ne ""} { dict update Export entries e { dict incr e $name [string length $bytes] } }
    if {[dict get $Export format] eq "plain"} {
        puts -nonewline $fh $bytes
        return
    }
    [dict get $Export gz] put $bytes
    unset bytes
    ExportChunks 0
}

# The gzip stream's output so far into the export's chunks (Export): whole
# chunks with flag 0 as they fill; with $last, what is left -- nothing,
# when the length was a multiple of the chunk -- with flag 1, as pie's
# SealedWriter emitted them.
proc ::tacky_backup::ExportChunks {last} {
    variable Chunk
    variable Export
    dict append Export buf [[dict get $Export gz] get]
    set buf [dict get $Export buf]
    dict set Export buf ""
    set n [string length $buf]
    set pos 0
    set counter [dict get $Export counter]
    while {$pos + $Chunk <= $n} {
        WriteChunk [dict get $Export fh] [dict get $Export dek] [dict get $Export stream] $counter 0 \
            [string range $buf $pos [expr {$pos + $Chunk - 1}]]
        incr counter
        incr pos $Chunk
    }
    if {$last} {
        WriteChunk [dict get $Export fh] [dict get $Export dek] [dict get $Export stream] $counter 1 \
            [string range $buf $pos end]
        incr counter
        set pos $n
    }
    dict set Export counter $counter
    dict set Export buf [string range $buf $pos end]
}

proc ::tacky_backup::WriteChunk {fh dek stream counter flag plain} {
    variable AadStream
    set nonce "$stream[binary format W $counter]"
    set aad "[Utf8 $AadStream][binary format c $flag]"
    set ct [::tacky::core::keyring::seal $dek $nonce $aad $plain]
    puts -nonewline $fh [binary format cI $flag [string length $ct]]
    puts -nonewline $fh $ct
}

# Line 2 of a sealed file, as one line of JSON.
proc ::tacky_backup::HeaderJson {h} {
    set kdf [dict get $h kdf]
    set dek [dict get $h dek]
    return [::tacky::core::json::object \
        v [dict get $h v] created [dict get $h created] accounts [dict get $h accounts] \
        format [::tacky::core::json::string [dict get $h format]] \
        compression [::tacky::core::json::string [dict get $h compression]] \
        kdf [::tacky::core::json::object alg [::tacky::core::json::string [dict get $kdf alg]] \
            m [dict get $kdf m] t [dict get $kdf t] p [dict get $kdf p] \
            salt [::tacky::core::json::string [B64 [dict get $kdf salt]]]] \
        dek [::tacky::core::json::object nonce [::tacky::core::json::string [B64 [dict get $dek nonce]]] \
            ct [::tacky::core::json::string [B64 [dict get $dek ct]]]] \
        stream [::tacky::core::json::string [B64 [dict get $h stream]]]]
}

# ---------------------------------------------------------------------------
# the sealed file, read
# ---------------------------------------------------------------------------

proc ::tacky_backup::ReadFile {path} {
    if {[catch {open $path rb} fh]} { IoErr open $path $fh }
    try { return [read $fh] } finally { close $fh }
}

# Which kind of file `bytes` are, from their first 64 bytes: v1 (refused by
# the caller), sealed, or plain.
proc ::tacky_backup::Sniff {bytes} {
    variable Magic
    variable MagicV1
    set head [string range $bytes 0 63]
    if {[string range $head 0 [string length $MagicV1]] eq "$MagicV1\n"} { return v1 }
    if {[string range $head 0 [string length $Magic]] eq "$Magic\n"} { return sealed }
    if {[string range $head 0 1] eq "\x1f\x8b"} { return plain }
    if {[string range $head 0 2] eq "\xef\xbb\xbf"} { set head [string range $head 3 end] }
    set text [string trimleft [FromUtf8 $head]]
    if {[string match "<?xml*" $text] || [string match "<server-data*" $text]} { return plain }
    Format "not a backup: neither a sealed file nor an XML document"
}

# One \n-terminated line from `pos`, without the terminator, capped at
# MaxLine; returns {line nextPos}.
proc ::tacky_backup::ReadLine {bytes pos} {
    variable MaxLine
    set nl [string first "\n" $bytes $pos]
    if {$nl < 0} {
        if {[string length $bytes] - $pos >= $MaxLine} { Format "a header line is too long" }
        Truncated
    }
    if {$nl - $pos >= $MaxLine} { Format "a header line is too long" }
    return [list [string range $bytes $pos [expr {$nl - 1}]] [expr {$nl + 1}]]
}

# The magic and the header line of a sealed file: {header nextPos}, the
# header a dict with the bytes fields decoded.
proc ::tacky_backup::ReadSealedHeader {bytes} {
    variable Magic
    variable Version
    variable NS_PIE
    lassign [ReadLine $bytes 0] magic pos
    if {$magic ne $Magic} { Format "the file does not start with the backup magic" }
    lassign [ReadLine $bytes $pos] line pos
    if {[catch {
        set h [::tacky::core::json::parse [FromUtf8 $line]]
        if {![string is entier -strict [dict get $h v]]} { error "v is not a number" }
        set kdf [dict get $h kdf]
        set dek [dict get $h dek]
        set header [dict create v [dict get $h v] created [dict get $h created] \
            accounts [dict get $h accounts] format [dict get $h format] \
            compression [dict getdef $h compression ""] \
            kdf [dict create alg [dict get $kdf alg] m [dict get $kdf m] t [dict get $kdf t] \
                p [dict get $kdf p] salt [UnB64 [dict get $kdf salt]]] \
            dek [dict create nonce [UnB64 [dict get $dek nonce]] ct [UnB64 [dict get $dek ct]]] \
            stream [UnB64 [dict get $h stream]]]
    } err]} {
        Format "header: $err"
    }
    if {[dict get $header v] != $Version} {
        Format "backup format v[dict get $header v], this build reads v$Version"
    }
    if {[dict get $header kdf alg] ne "argon2id"} {
        Format "unknown key derivation `[dict get $header kdf alg]`"
    }
    if {[dict get $header format] ne $NS_PIE} {
        Format "sealed content `[dict get $header format]` is not a XEP-0227 document"
    }
    set c [dict get $header compression]
    if {$c ne "" && $c ne "gzip"} { Format "unknown compression `$c`" }
    return [list $header $pos]
}

# Refuse Argon2 parameters a file asks for that no build of ours ever wrote:
# read unbounded, they are an allocation the file chooses.
proc ::tacky_backup::CheckArgon2 {kdf} {
    variable Argon2Max
    variable Argon2MinMPerLane
    set m [dict get $kdf m]; set t [dict get $kdf t]; set p [dict get $kdf p]
    foreach v [list $m $t $p] {
        if {![string is entier -strict $v] || $v < 0} { Format "argon2 parameters are not numbers" }
    }
    if {$m > [dict get $Argon2Max m] || $t > [dict get $Argon2Max t] || $p > [dict get $Argon2Max p]} {
        Format "argon2 parameters m=$m KiB t=$t p=$p are beyond what this build derives with\
                (at most m=[dict get $Argon2Max m] KiB t=[dict get $Argon2Max t] p=[dict get $Argon2Max p])"
    }
    if {$t < 1 || $p < 1 || $m < $Argon2MinMPerLane * $p} {
        Format "argon2 parameters m=$m KiB t=$t p=$p are below what argon2 derives with\
                (at least t=1, p=1 and m=$Argon2MinMPerLane KiB per lane)"
    }
}

# The sealed stream from `pos` to the end of `bytes`, opened chunk by chunk
# under `dek`; the plaintext.
proc ::tacky_backup::OpenStream {bytes pos dek stream} {
    variable Chunk
    variable Tag
    variable StreamLen
    variable AadStream
    if {[string length $stream] != $StreamLen} { Format "the stream nonce is not 16 bytes" }
    set n [string length $bytes]
    set out ""
    set counter 0
    while {1} {
        if {$n - $pos < 5} { Truncated }
        binary scan $bytes "@${pos}cuIu" flag len
        if {$flag > 1} { Tampered "a chunk flag" }
        if {$len > $Chunk + $Tag} { Tampered "a chunk length" }
        incr pos 5
        if {$n - $pos < $len} { Truncated }
        set ct [string range $bytes $pos [expr {$pos + $len - 1}]]
        incr pos $len
        set nonce "$stream[binary format W $counter]"
        set aad "[Utf8 $AadStream][binary format c $flag]"
        if {[catch {::tacky::core::keyring::open $dek $nonce $aad $ct} plain]} {
            Tampered "chunk $counter"
        }
        append out $plain
        incr counter
        if {$flag == 1} {
            if {$pos < $n} { Tampered "bytes after the last chunk" }
            return $out
        }
    }
}

# `bytes` gunzipped if they are a gzip member, as they are otherwise; never
# more than MaxDocument of either. The member is inflated in pieces so a
# bomb is stopped at the bound rather than at the end.
proc ::tacky_backup::GunzipIfNeeded {bytes} {
    variable MaxDocument
    if {[string range $bytes 0 1] ne "\x1f\x8b"} { return [WithinSize $bytes] }
    set out ""
    set s ""
    if {[catch {
        set s [zlib stream gunzip]
        set n [string length $bytes]
        # `get` hands out one buffer (64 KiB) at a time, so it is drained
        # after every piece put in, the bound checked as it fills.
        for {set pos 0} {$pos < $n && ![$s eof] && [string length $out] <= $MaxDocument} {incr pos 65536} {
            $s put [string range $bytes $pos [expr {$pos + 65535}]]
            while {[set piece [$s get]] ne "" && [string length $out] <= $MaxDocument} {
                append out $piece
            }
        }
        if {![$s eof] && [string length $out] <= $MaxDocument} {
            $s finalize
            while {[set piece [$s get]] ne "" && [string length $out] <= $MaxDocument} {
                append out $piece
            }
        }
        $s close
    } err]} {
        if {$s ne ""} { catch {$s close} }
        Format "gzip: $err"
    }
    return [WithinSize $out]
}

proc ::tacky_backup::WithinSize {bytes} {
    variable MaxDocument
    if {[string length $bytes] > $MaxDocument} {
        Format "the document is larger than [expr {$MaxDocument >> 20}] MiB, the most this build reads"
    }
    return $bytes
}

# ---------------------------------------------------------------------------
# the document, walked
# ---------------------------------------------------------------------------

# Read the XML text tag by tag and hand the caller's elements to the parser
# one at a time (see the file header).
#
#   Walk TEXT MODECMD NODECMD
#
# For each start tag not inside an element already being captured or
# skipped, `{*}$MODECMD path ns local` decides: `descend` (its children are
# walked; NODECMD gets `start path attrsNode` now and `end path` at its close),
# `capture` (the whole element goes to the parser at its close; NODECMD gets
# `node path node`), or `skip`. `path` is the list of {ns local} pairs from
# the root to the element. Nesting past MaxDepth, a DTD, a prefix nobody
# declared, a second root, text outside the root and anything else that is
# not one well-formed element are FORMAT refusals.
proc ::tacky_backup::Walk {text modeCmd nodeCmd} {
    variable MaxDepth
    set n [string length $text]
    set pos 0
    # Each open element: {raw R ns N local L start S decls D mode M}.
    set stack {}
    set path {}
    # The stack index of the innermost captured or skipped element, or -1.
    set held -1
    set rootDone 0
    while {1} {
        set lt [string first "<" $text $pos]
        if {$lt < 0} {
            if {[llength $stack]} {
                Format "not an XML document: <[dict get [lindex $stack end] raw]> is never closed"
            }
            if {![string is space [string range $text $pos end]]} {
                Format "not an XML document: text outside the root element"
            }
            if {!$rootDone} { Format "not an XML document: no element" }
            return
        }
        if {![llength $stack] && ![string is space [string range $text $pos [expr {$lt - 1}]]]} {
            Format "not an XML document: text outside the root element"
        }
        set c [string index $text [expr {$lt + 1}]]
        if {$c eq "?"} {
            set end [string first "?>" $text $lt]
            if {$end < 0} { Format "not an XML document: an unterminated processing instruction" }
            set pos [expr {$end + 2}]
            continue
        }
        if {$c eq "!"} {
            if {[string range $text $lt [expr {$lt + 3}]] eq "<!--"} {
                set end [string first "-->" $text [expr {$lt + 4}]]
                if {$end < 0} { Format "not an XML document: an unterminated comment" }
                set pos [expr {$end + 3}]
                continue
            }
            if {[string range $text $lt [expr {$lt + 8}]] eq "<!\[CDATA\["} {
                set end [string first "\]\]>" $text [expr {$lt + 9}]]
                if {$end < 0} { Format "not an XML document: an unterminated CDATA section" }
                set pos [expr {$end + 3}]
                continue
            }
            Format "not an XML document: a DTD or an unknown <! construct"
        }
        if {$c eq "/"} {
            set gt [string first ">" $text $lt]
            if {$gt < 0} { Format "not an XML document: an unterminated end tag" }
            set name [string trim [string range $text [expr {$lt + 2}] [expr {$gt - 1}]]]
            if {![llength $stack]} { Format "not an XML document: </$name> with nothing open" }
            set top [lindex $stack end]
            if {[dict get $top raw] ne $name} {
                Format "not an XML document: </$name> closes <[dict get $top raw]>"
            }
            set pos [expr {$gt + 1}]
            WalkClose $gt
            continue
        }
        # A start tag; attribute values may hold '>' so they are units.
        if {![regexp -indices -start $lt {<([^\s/>]+)((?:[^>"']|"[^"]*"|'[^']*')*)>} $text all nameIdx attrIdx]
                || [lindex $all 0] != $lt} {
            Format "not an XML document: a malformed tag at byte $lt"
        }
        set gt [lindex $all 1]
        set raw [string range $text {*}$nameIdx]
        set attrText [string range $text {*}$attrIdx]
        set selfClosing 0
        if {[string index [string trimright $attrText] end] eq "/"} {
            set selfClosing 1
            set attrText [string range [string trimright $attrText] 0 end-1]
        }
        if {$rootDone} { Format "not an XML document: content after the root element" }
        if {[llength $stack] + 1 > $MaxDepth} {
            Format "elements nested more than $MaxDepth deep; no XEP-0227 document is"
        }
        # The declarations this tag makes, and the element's own namespace.
        set decls [dict create]
        foreach {whole prefix dq sq} [regexp -all -inline \
                {\sxmlns(?::([^\s=]+))?\s*=\s*(?:"([^"]*)"|'([^']*)')} " $attrText"] {
            dict set decls $prefix [if {$dq ne ""} {string cat $dq} else {string cat $sq}]
        }
        set prefix ""
        set local $raw
        if {[set colon [string first ":" $raw]] >= 0} {
            set prefix [string range $raw 0 [expr {$colon - 1}]]
            set local [string range $raw [expr {$colon + 1}] end]
        }
        set ns [WalkResolve $stack $decls $prefix]
        if {$ns eq "?"} { Format "not an XML document: the prefix `$prefix` is not declared" }
        lappend path [list $ns $local]
        if {$held >= 0} {
            set mode inner
        } else {
            set mode [{*}$modeCmd $path $ns $local]
            if {$mode in {capture skip}} { set held [llength $stack] }
        }
        lappend stack [dict create raw $raw ns $ns local $local start $lt decls $decls mode $mode]
        if {$mode eq "descend"} {
            set attrsNode [WalkParse $stack "<$raw$attrText/>"]
            {*}$nodeCmd $path start $attrsNode
        }
        set pos [expr {$gt + 1}]
        if {$selfClosing} { WalkClose $gt }
    }
}

# The namespace of `prefix` ("" for the default) from the declarations on
# this tag and the open elements, innermost first; "?" when undeclared.
proc ::tacky_backup::WalkResolve {stack decls prefix} {
    if {[dict exists $decls $prefix]} { return [dict get $decls $prefix] }
    for {set i [expr {[llength $stack] - 1}]} {$i >= 0} {incr i -1} {
        set d [dict get [lindex $stack $i] decls]
        if {[dict exists $d $prefix]} { return [dict get $d $prefix] }
    }
    if {$prefix eq ""} { return "" }
    if {$prefix eq "xml"} { return "http://www.w3.org/XML/1998/namespace" }
    return "?"
}

# Close the innermost open element at text index `gt` (its '>'), running the
# capture or the end event it was opened for. Runs in Walk's frame.
proc ::tacky_backup::WalkClose {gt} {
    upvar 1 stack stack path path held held rootDone rootDone text text nodeCmd nodeCmd
    set el [lindex $stack end]
    set stack [lrange $stack 0 end-1]
    switch -- [dict get $el mode] {
        capture {
            set held -1
            set node [WalkParse $stack [string range $text [dict get $el start] $gt]]
            {*}$nodeCmd $path node $node
        }
        skip { set held -1 }
        descend { {*}$nodeCmd $path end }
    }
    set path [lrange $path 0 end-1]
    if {![llength $stack]} { set rootDone 1 }
}

# One element's text through tacky::core::xml::parse, wrapped in the namespace
# declarations the open elements made so every name resolves as it would in
# the whole document; the parsed node.
proc ::tacky_backup::WalkParse {stack fragment} {
    set seen [dict create]
    set wrap "<w"
    for {set i [expr {[llength $stack] - 1}]} {$i >= 0} {incr i -1} {
        dict for {prefix uri} [dict get [lindex $stack $i] decls] {
            if {[dict exists $seen $prefix]} continue
            dict set seen $prefix 1
            set attr [expr {$prefix eq "" ? "xmlns" : "xmlns:$prefix"}]
            # The URI as it stood in the text, quotes chosen to fit it.
            if {[string first "'" $uri] < 0} {
                append wrap " $attr='$uri'"
            } else {
                append wrap " $attr=\"$uri\""
            }
        }
    }
    append wrap ">" $fragment "</w>"
    if {[catch {::tacky::core::xml::parse $wrap} node]} {
        Format "not an XML document: $node"
    }
    set children [dict get $node children]
    if {[llength $children] != 1} { Format "not an XML document: a fragment that is not one element" }
    return [lindex $children 0]
}

# -- the modes of a XEP-0227 document -----------------------------------------

# The mode of every element an import reads. Shared with inspect, which
# captures less (its own mode filters further).
proc ::tacky_backup::ImportMode {path ns local} {
    variable NS_PIE
    variable NS_AIM
    variable NS_XINCLUDE
    variable NS_ROSTER
    variable NS_PUBSUB
    variable NS_PUBSUB_OWNER
    variable NS_PIE_MAM
    variable NS_MAM
    variable NS_VCARD_TEMP
    variable BulkyVCard
    set depth [llength $path]
    if {$depth == 1} {
        if {$ns ne $NS_PIE || $local ne "server-data"} {
            Format "the document's root is <$local xmlns='$ns'>, not XEP-0227's <server-data xmlns='$NS_PIE'>"
        }
        return descend
    }
    if {$ns eq $NS_XINCLUDE && $local eq "include" && $depth <= 3} {
        Format "a document split with XInclude; export it as one file"
    }
    set parent [lindex $path end-1]
    switch -- $depth {
        2 {
            if {$ns eq $NS_AIM && $local eq "installation"} { return descend }
            if {$ns eq $NS_PIE && $local eq "host"} { return descend }
        }
        3 {
            if {$parent eq [list $NS_AIM installation]} {
                if {$ns eq $NS_AIM && $local eq "app-state"} { return capture }
            } elseif {$parent eq [list $NS_PIE host]} {
                if {$ns eq $NS_PIE && $local eq "user"} { return descend }
            }
        }
        4 {
            if {$parent ne [list $NS_PIE user]} { return skip }
            if {$ns eq $NS_ROSTER && $local eq "query"} { return descend }
            if {$ns eq $NS_PUBSUB && $local eq "pubsub"} { return descend }
            if {$ns eq $NS_PIE_MAM && $local eq "archive"} { return descend }
            if {$ns eq $NS_AIM && $local eq "client"} { return descend }
            # The vcard-temp card (§4.7), walked so that a photo past the
            # element bound is read past rather than failing the restore.
            if {$ns eq $NS_VCARD_TEMP && $local eq "vCard"} { return descend }
        }
        5 {
            if {$parent eq [list $NS_ROSTER query]} {
                if {$ns eq $NS_ROSTER && $local eq "item"} { return capture }
            } elseif {$parent eq [list $NS_PUBSUB pubsub]} {
                if {$ns eq $NS_PUBSUB && $local eq "items"} { return descend }
            } elseif {$parent eq [list $NS_PIE_MAM archive]} {
                if {($ns eq $NS_MAM && $local eq "result") || ($ns eq $NS_AIM && $local in {hole call})} {
                    return capture
                }
            } elseif {$parent eq [list $NS_AIM client]} {
                if {$ns eq $NS_AIM} { return capture }
            } elseif {$parent eq [list $NS_VCARD_TEMP vCard]} {
                if {$local ni $BulkyVCard} { return capture }
            }
        }
        6 {
            if {$parent eq [list $NS_PUBSUB items] && $ns eq $NS_PUBSUB && $local eq "item"} {
                return capture
            }
        }
    }
    return skip
}

# What inspect and the import's first pass need: the users, their passwords
# and <account/> facets, the installation's stamp and app-state.
proc ::tacky_backup::SurveyMode {path ns local} {
    variable NS_AIM
    variable NS_PIE
    set mode [ImportMode $path $ns $local]
    if {$mode ne "capture"} { return $mode }
    set depth [llength $path]
    if {$depth == 3} { return capture }
    if {$depth == 5 && [lindex $path end-1] eq [list $NS_AIM client] && $local eq "account"} {
        return capture
    }
    return skip
}

# The survey's events: st(users) is the list of {jid userNode accountNode}
# in document order, st(created) the installation's stamp (micros) or "",
# st(appstate) the list of app-state nodes.
proc ::tacky_backup::SurveyNode {path event {node ""}} {
    variable st
    variable NS_PIE
    variable NS_AIM
    set depth [llength $path]
    switch -- $event {
        start {
            if {$depth == 2 && [lindex $path end] eq [list $NS_AIM installation]} {
                set created [ParseStamp [Attr $node created]]
                if {$created ne ""} { set st(created) $created }
            } elseif {$depth == 2 && [lindex $path end] eq [list $NS_PIE host]} {
                if {![HasAttr $node jid]} { Format "a <host/> without a jid" }
                set st(host) [Attr $node jid]
            } elseif {$depth == 3 && [lindex $path end] eq [list $NS_PIE user]} {
                if {![HasAttr $node name]} { Format "a <user/> without a name" }
                set full "[Attr $node name]@$st(host)"
                # The JID names the user's store, <jid>.aps in the data
                # directory, so it has to be one account add would take and
                # one file name on this platform: on Windows `:` makes a
                # drive-relative path and `\` a separator, and either puts
                # the store outside the data directory. Judged prepared
                # (jid norm), the form the file is named after: the width
                # mapping turns a fullwidth ／ into `/`, so `..／..／x` as
                # written was one file name and, prepared, a path out of
                # the data directory.
                if {[catch {jid norm $full} normed] || ![jid valid-account $normed]
                        || [StoreName $normed] eq ""} {
                    Format "`$full` is not a JID"
                }
                # Keyed as account add keys it, whatever spelling the
                # exporting server or an older build wrote.
                set st(user) [list $normed $node ""]
            }
        }
        node {
            if {$depth == 3} {
                lappend st(appstate) $node
            } elseif {$depth == 5} {
                lset st(user) 2 $node
            }
        }
        end {
            if {$depth == 3 && [lindex $path end] eq [list $NS_PIE user]} {
                lappend st(users) $st(user)
            }
        }
    }
}

proc ::tacky_backup::Survey {text} {
    variable st
    array unset st
    array set st {users {} created "" appstate {} host "" user ""}
    Walk $text ::tacky_backup::SurveyMode ::tacky_backup::SurveyNode
    return [array get st]
}

# ---------------------------------------------------------------------------
# inspect
# ---------------------------------------------------------------------------

# What the file at `path` is and holds, without a passphrase:
# {version 2 created <unix> entries N encrypted 1 format pie-sealed} for a
# sealed document, {version 0 … encrypted 0 format pie} for a plain one,
# `entries` the accounts it lists and `created` the installation's stamp
# (the file's modification time failing that).
proc ::tacky_backup::inspect {path} {
    variable Version
    set bytes [ReadFile $path]
    switch -- [Sniff $bytes] {
        v1 { Format "a 0.3.x backup (AIMBAK1), which this build no longer reads" }
        sealed {
            lassign [ReadSealedHeader $bytes] h _
            return [dict create version $Version created [dict get $h created] \
                entries [dict get $h accounts] encrypted 1 format pie-sealed]
        }
    }
    set text [DocumentText [GunzipIfNeeded $bytes]]
    set survey [Survey $text]
    set created [dict get $survey created]
    if {$created ne ""} {
        set created [FloorDiv $created 1000000]
    } elseif {[catch {file mtime $path} created]} {
        set created 0
    }
    dict create version 0 created $created entries [llength [dict get $survey users]] \
        encrypted 0 format pie
}

# The document's text from its bytes: UTF-8, a byte-order mark dropped.
proc ::tacky_backup::DocumentText {bytes} {
    if {[string range $bytes 0 2] eq "\xef\xbb\xbf"} { set bytes [string range $bytes 3 end] }
    FromUtf8 $bytes
}

# ---------------------------------------------------------------------------
# import
# ---------------------------------------------------------------------------

# Restore the file at `path` -- a sealed document or a plain one -- onto a
# fresh installation: `accounts` is where accounts.db goes, `accountDir`
# where the <jid>.aps files go. `passphrase` opens a sealed file and is
# ignored for a plain one. `slots` lists the secrets (tacky::core::keyring's
# dicts) the restored installation's keyring wraps its fresh DEK under,
# the first of them written first; empty means one passphrase slot with
# `passphrase`, which a plain document does not otherwise need and which is
# therefore simply the restored install's.
#
# The target is checked to be fresh -- no keyring, no per-account file the
# backup would land on, an accounts database that is absent, empty, or a
# plaintext one with no account rows -- before anything is written; every
# table is written into `.aimbak-import` beside the accounts database; only
# then do the files move into place, keyring first, then accounts.db, then
# the per-account stores (a crash between two renames leaves either a
# keyring beside a plaintext store, which the next launch drops, or a store
# whose missing per-account file is an empty archive). Returns the export's
# summary shape: {entries … bytes N accounts {jid …}}, sizes being the
# staged files', and `enabled`, the accounts the document has enabled.
# With ENABLE 0 their rows are written disabled all the same.
proc ::tacky_backup::import {path passphrase accounts accountDir {slots {}} {enable 1}} {
    variable AadDek
    if {![llength $slots]} {
        set slots [list [dict create kind passphrase secret $passphrase]]
    }
    set bytes [ReadFile $path]
    switch -- [Sniff $bytes] {
        v1 { Format "a 0.3.x backup (AIMBAK1), which this build no longer reads" }
        sealed {
            lassign [ReadSealedHeader $bytes] h pos
            CheckArgon2 [dict get $h kdf]
            set kek [::tacky::core::keyring::argon2id $passphrase [dict get $h kdf salt] \
                [dict get $h kdf m] [dict get $h kdf t] [dict get $h kdf p]]
            if {[catch {::tacky::core::keyring::open $kek [dict get $h dek nonce] [Utf8 $AadDek] [dict get $h dek ct]} dek]} {
                Fail WRONG_KEY "the passphrase does not open this backup"
            }
            if {[string length $dek] != 32} { Format "the wrapped key is not 32 bytes" }
            set doc [OpenStream $bytes $pos $dek [dict get $h stream]]
            if {[dict get $h compression] ne ""} { set doc [GunzipIfNeeded $doc] }
            set text [DocumentText [WithinSize $doc]]
        }
        plain {
            set text [DocumentText [GunzipIfNeeded $bytes]]
        }
    }
    return [ImportDocument $text $slots $accounts $accountDir $enable]
}

# Fresh means: no keyring, no per-account file the backup would land on,
# and an accounts database that is absent, empty, or a plaintext one with
# no account rows -- the last being what a host that opened its store once
# and showed a welcome screen has left behind.
proc ::tacky_backup::CheckFresh {accounts accountDir names} {
    variable AccountsEntry
    set keyring [KeyringPath $accounts]
    if {[::tacky::core::keyring::exists $keyring]} { Fail TARGET_NOT_EMPTY "$keyring exists" }
    if {[file exists $accounts] && [file size $accounts] > 0} {
        sqlite3 ::tacky_backup::probe $accounts
        try {
            if {[catch {::tacky_backup::probe eval {SELECT count(*) FROM sqlite_master}} msg]} {
                if {[string match "*file is not a database*" $msg]} {
                    Fail TARGET_NOT_EMPTY "$accounts is encrypted"
                }
                Fail IO "cannot read $accounts: $msg"
            }
            if {[catch {::tacky_backup::probe onecolumn {SELECT count(*) FROM accounts}} count]} {
                set count -1
            }
            if {$count != 0} { Fail TARGET_NOT_EMPTY "$accounts has accounts" }
        } finally {
            catch {::tacky_backup::probe close}
        }
    }
    foreach name $names {
        if {$name eq $AccountsEntry} continue
        set dest [Destination $accounts $accountDir $name]
        if {[file exists $dest]} { Fail TARGET_NOT_EMPTY "$dest exists" }
    }
}

proc ::tacky_backup::KeyringPath {db} { return "$db.keys" }

proc ::tacky_backup::Destination {accounts accountDir name} {
    variable AccountsEntry
    if {$name eq $AccountsEntry} { return $accounts }
    if {[file tail $name] ne $name || [llength [file split $name]] != 1} {
        Format "`$name` is not a file name"
    }
    file join $accountDir $name
}

# The file an account's store is kept in, `<jid>.aps`, when that is one file
# name on every platform (no `/`, `\` or `:`, which Windows reads as a
# separator or a drive, nothing a path would read into here), else "". A
# document made on one system is restored on another, so the rule is not
# this platform's alone. Asked of the prepared JID, which is what names the
# file; SurveyNode refuses a user whose name is none.
proc ::tacky_backup::StoreName {jid} {
    set name "$jid.aps"
    if {[regexp {[/\\:]} $name] || [llength [file split $name]] != 1
            || [file tail $name] ne $name || [file pathtype $name] ne "relative"} { return "" }
    return $name
}

proc ::tacky_backup::StoreNameOrFail {jid} {
    set name [StoreName $jid]
    if {$name eq ""} { Format "`$jid` is not a file name" }
    return $name
}

proc ::tacky_backup::ImportDocument {text slots accounts accountDir {enable 1}} {
    variable AccountsEntry
    set survey [Survey $text]
    set users [dict get $survey users]
    if {![llength $users]} { Format "the document lists no user" }
    set names [list $AccountsEntry]
    set seen [dict create]
    foreach u $users {
        set jid [lindex $u 0]
        if {[dict exists $seen $jid]} { Format "`$jid` is listed twice" }
        dict set seen $jid 1
        lappend names "$jid.aps"
    }
    CheckFresh $accounts $accountDir $names
    set parent [file dirname $accounts]
    set stage [file join $parent .aimbak-import]
    file delete -force -- $stage
    file mkdir $stage
    catch {file attributes $stage -permissions 0o700}
    try {
        return [ImportInto $text $survey $slots $accounts $accountDir $stage $names $enable]
    } finally {
        file delete -force -- $stage
    }
}

proc ::tacky_backup::ImportInto {text survey slots accounts accountDir stage names enable} {
    variable AccountsEntry
    variable st
    # This device's keyring and key.
    set stagedKeyring [file join $stage [file tail [KeyringPath $accounts]]]
    set dek [::tacky::core::keyring::new $stagedKeyring [lindex $slots 0]]
    foreach s [lrange $slots 1 end] { ::tacky::core::keyring::set_slot $stagedKeyring $s $dek }

    # The accounts store: every user's row and settings, and the
    # installation's own state.
    set stagedAccounts [file join $stage $AccountsEntry]
    set store [tacky_store %AUTO% -path $stagedAccounts -rawkey $dek]
    set wasEnabled {}
    try {
        set db [$store db]
        $db transaction {
            foreach u [dict get $survey users] {
                lassign $u jid userNode accountNode
                set acc [$store account_id $jid]
                set password [Attr $userNode password]
                set enabled [expr {$accountNode eq "" || [BoolAttr $accountNode enabled] ? 1 : 0}]
                if {$enabled} { lappend wasEnabled $jid }
                if {!$enable} { set enabled 0 }
                set resource ""; set websocket ""; set host ""; set port ""; set tls ""
                if {$accountNode ne ""} {
                    set resource [Attr $accountNode resource]
                    set websocket [Attr $accountNode websocket-url]
                    set host [Attr $accountNode host]
                    set port [Attr $accountNode port]
                    set tls [Attr $accountNode tls]
                }
                set havePort [expr {[string is integer -strict $port] && $port >= 1 && $port <= 65535}]
                set port [expr {$havePort ? int($port) : 0}]
                if {$tls ni {starttls direct}} { set tls "" }
                lassign [RouteIn $jid $accountNode] proxy tor i2p sasl2 pin
                $db eval {UPDATE accounts SET resource = NULLIF($resource, ''), enabled = $enabled,
                    password = NULLIF($password, ''), websocket_url = NULLIF($websocket, ''),
                    host = NULLIF($host, ''), port = CASE WHEN $havePort THEN $port ELSE NULL END,
                    tls = NULLIF($tls, ''), proxy = NULLIF($proxy, ''), tor = NULLIF($tor, ''),
                    i2p = NULLIF($i2p, ''), sasl2 = NULLIF($sasl2, ''), sasl_pin = NULLIF($pin, '')
                    WHERE id = $acc}
                set chosen [if {$accountNode ne ""} {ChosenIn $jid [Attr $accountNode chosen-resource]}]
                if {$chosen ne ""} {
                    $store commit [list [::tacky::core::storage::op_module_put_text $acc account resource $chosen]]
                }
            }
            foreach el [dict get $survey appstate] {
                set module [Attr $el module]
                set key [Attr $el key]
                if {$module eq "" || $key eq ""} continue
                # A line mark a document carries (one exported by 1.3.0-rc2's
                # development builds) is not taken: the restored store is
                # this build's, whichever line wrote the document.
                if {[list $module $key] eq $::tacky::core::storage::LINE_MARK} continue
                set value [UnB64 [Text $el]]
                if {$module eq "certificate"} {
                    set value [CertOnImport $value]
                    if {$value eq ""} continue
                }
                $db eval {INSERT OR REPLACE INTO app_state(module, key, value) VALUES ($module, $key, @value)}
            }
        }
    } finally {
        $store destroy
    }
    set entries [list [dict create name $AccountsEntry size [file size $stagedAccounts] sha256 ""]]

    # The per-account stores, one user at a time as the document is walked
    # again, each element landing as it is read.
    array unset st
    array set st [list stage $stage dek $dek store "" db "" acc "" me "" host "" jids {}]
    try {
        Walk $text ::tacky_backup::ImportMode ::tacky_backup::ImportNode
    } finally {
        if {$st(store) ne ""} { catch {$st(store) destroy} }
    }
    set accounts_ {}
    foreach jid $st(jids) {
        set name [StoreNameOrFail $jid]
        lappend entries [dict create name $name size [file size [file join $stage $name]] sha256 ""]
        lappend accounts_ $jid
    }

    # The swap: the keyring first, then accounts.db, then the per-account
    # stores; a sidecar left at a destination would be replayed against the
    # new file's pages. A failure part way undoes what was moved, so the
    # target is as it was (the header's promise): CheckFresh found nothing
    # at any destination but, at most, the
    # welcome screen's empty accounts.db, which is set aside in the staging
    # directory and put back.
    set keyringPath [KeyringPath $accounts]
    set moved {}
    set prior ""
    try {
        if {[catch {file rename -force -- $stagedKeyring $keyringPath} err]} { IoErr move $keyringPath $err }
        lappend moved $keyringPath
        foreach name $names {
            set dest [Destination $accounts $accountDir $name]
            file mkdir [file dirname $dest]
            if {$name eq $AccountsEntry && [file exists $dest]} {
                set prior [file join $stage .prior-accounts]
                if {[catch {file rename -force -- $dest $prior} err]} {
                    set prior ""
                    IoErr move $dest $err
                }
            }
            foreach suffix {-wal -shm -journal} { file delete -force -- $dest$suffix }
            if {[catch {file rename -force -- [file join $stage $name] $dest} err]} { IoErr move $dest $err }
            lappend moved $dest
        }
    } on error {err opts} {
        foreach dest [lreverse $moved] {
            foreach suffix {"" -wal -shm -journal} { catch {file delete -force -- $dest$suffix} }
        }
        if {$prior ne ""} {
            catch {file rename -force -- $prior $accounts}
        }
        return -options $opts $err
    }
    set total 0
    foreach e $entries { incr total [dict get $e size] }
    return [dict create entries $entries bytes $total accounts $accounts_ enabled $wasEnabled]
}

# The import's events: a user opens its staged store, each captured element
# lands in it, the user's end closes it.
proc ::tacky_backup::ImportNode {path event {node ""}} {
    variable st
    variable NS_PIE
    variable NS_VCARD_TEMP
    variable NS_AIM
    variable NS_ROSTER
    variable NS_PUBSUB
    variable NS_MAM
    set depth [llength $path]
    set here [lindex $path end]
    switch -- $event {
        start {
            if {$depth == 2 && $here eq [list $NS_PIE host]} {
                set st(host) [Attr $node jid]
            } elseif {$depth == 3 && $here eq [list $NS_PIE user]} {
                set jid [jid norm "[Attr $node name]@$st(host)"]
                set st(me) $jid
                set st(store) [tacky_store %AUTO% -path [file join $st(stage) [StoreNameOrFail $jid]] -rawkey $st(dek)]
                set st(db) [$st(store) db]
                set st(acc) [$st(store) account_id $jid]
                $st(db) eval {BEGIN}
            } elseif {$depth == 5 && $here eq [list $NS_PUBSUB items]} {
                set st(pepnode) [Attr $node node]
            } elseif {$depth == 4 && $here eq [list $NS_VCARD_TEMP vCard]} {
                set st(vcard) {}
            }
        }
        end {
            if {$depth == 4 && $here eq [list $NS_VCARD_TEMP vCard]} {
                ImportVCard $st(vcard)
            }
            if {$depth == 3 && $here eq [list $NS_PIE user]} {
                # The chats, senders, roster and PEP items as written, in
                # the one spelling this build keys them by.
                ::tacky::core::storage::prepare_jids $st(db)
                $st(db) eval {COMMIT}
                $st(store) destroy
                set st(store) ""
                lappend st(jids) $st(me)
            }
        }
        node {
            if {$depth == 3} return
            set parent [lindex $path end-1]
            if {$parent eq [list $NS_ROSTER query]} {
                ImportRosterItem $node
            } elseif {$parent eq [list $NS_PUBSUB items]} {
                ImportPepItem $st(pepnode) $node
            } elseif {$parent eq [list $NS_AIM client]} {
                ImportClientChild $node
            } elseif {$parent eq [list $NS_VCARD_TEMP vCard]} {
                lappend st(vcard) $node
            } else {
                ImportArchived $node
            }
        }
    }
}

proc ::tacky_backup::ImportRosterItem {item} {
    variable st
    variable NS_ROSTER
    set bare [Attr $item jid]
    if {[catch {jid explode $bare e}] || $e(resource) ne "" || $e(query) ne "" || [jid bare $bare] ne $bare} return
    set name [Attr $item name]
    set subscription [Attr $item subscription none]
    if {$subscription eq ""} { set subscription none }
    set ask [Attr $item ask]
    set groups [join [lmap g [Children $item $NS_ROSTER group] {
        set t [Text $g]
        if {$t eq ""} continue
        set t
    }] \n]
    set approved [BoolAttr $item approved]
    set acc $st(acc)
    $st(db) eval {INSERT OR REPLACE INTO roster(account_id, bare_jid, name, subscription, ask, groups, approved)
        VALUES ($acc, $bare, NULLIF($name, ''), $subscription, NULLIF($ask, ''), $groups, $approved)}
}

# The account's vcard-temp, its children as read (the binary ones left out,
# as vcard.tcl stores it), kept where vcard.tcl keeps it: pep_items under
# the node name "vcard-temp", item `current`. An empty card is none.
proc ::tacky_backup::ImportVCard {children} {
    variable st
    variable NS_VCARD_TEMP
    if {![llength $children]} return
    set card [Node vCard $NS_VCARD_TEMP {} "" $children]
    if {[catch {::tacky::core::xml::write $card} xml]} { Format "cannot serialise a vCard: $xml" }
    set payload [Utf8 $xml]
    set acc $st(acc); set me $st(me)
    set at [tacky::clock milliseconds]
    $st(db) eval {INSERT OR REPLACE INTO pep_items(account_id, publisher, node, item_id, payload, at)
        VALUES ($acc, $me, $NS_VCARD_TEMP, 'current', @payload, $at)}
}

proc ::tacky_backup::ImportPepItem {node item} {
    variable st
    variable NS_BOOKMARKS
    variable NS_NICK
    variable PepNodesSkipped
    if {$node eq ""} return
    foreach p $PepNodesSkipped { if {[string match "$p*" $node]} return }
    set children [dict get $item children]
    if {![llength $children]} return
    set payloadNode [lindex $children 0]
    set itemId [Attr $item id current]
    if {$itemId eq ""} { set itemId current }
    if {$node eq $NS_BOOKMARKS && [Is $payloadNode $NS_BOOKMARKS conference]} {
        set payload [ElementToBookmark $itemId $payloadNode]
    } elseif {$node eq $NS_NICK && [Is $payloadNode $NS_NICK nick]} {
        set payload [Utf8 [Text $payloadNode]]
    } else {
        if {[catch {::tacky::core::xml::write $payloadNode} xml]} { Format "cannot serialise a PEP item: $xml" }
        set payload [Utf8 $xml]
    }
    set acc $st(acc); set me $st(me)
    set at [tacky::clock milliseconds]
    $st(db) eval {INSERT OR REPLACE INTO pep_items(account_id, publisher, node, item_id, payload, at)
        VALUES ($acc, $me, $node, $itemId, @payload, $at)}
}

proc ::tacky_backup::ImportClientChild {el} {
    variable st
    variable NS_AIM
    variable PepNodesSkipped
    set acc $st(acc); set me $st(me)
    set db $st(db)
    set now [tacky::clock milliseconds]
    switch -- [dict get $el tag] {
        pep-item {
            set node [Attr $el node]
            if {$node eq ""} return
            foreach p $PepNodesSkipped { if {[string match "$p*" $node]} return }
            set itemId [Attr $el id]
            set payload [UnB64 [Text $el]]
            set at [IntAttr $el at $now]
            $db eval {INSERT OR REPLACE INTO pep_items(account_id, publisher, node, item_id, payload, at)
                VALUES ($acc, $me, $node, $itemId, @payload, $at)}
        }
        sticker-pack {
            # The pack's stickers are read again from its <pack/>, under
            # the id and hash the document gives (stickers.tcl ParsePack).
            set id [Attr $el id]
            set xml [Text $el]
            if {$id eq "" || [catch {::tacky_stickers::ParsePack [::tacky::core::xml::parse $xml]} info]
                    || [dict get $info id] ne $id} return
            set hash [dict get $info hash]
            set name [dict get $info name]
            set summary [dict get $info summary]
            set restricted [expr {[Attr $el restricted] eq "1" || [dict get $info restricted] ? 1 : 0}]
            set position [IntAttr $el position 0]
            # A document from an older build says nothing of the node: the pack
            # counts as not published, so the next login publishes it again
            # rather than forgetting it when the node lacks it.
            set published [expr {[Attr $el published] eq "1" ? 1 : 0}]
            set replaces [Attr $el replaces]
            $db eval {INSERT OR REPLACE INTO sticker_pack(account_id, id, hash, name, summary,
                          restricted, position, xml, published, replaces)
                      VALUES ($acc, $id, $hash, $name, $summary, $restricted, $position, $xml,
                          $published, $replaces)}
            $db eval {DELETE FROM sticker WHERE account_id = $acc AND pack_id = $id}
            set n 0
            foreach stk [dict get $info stickers] {
                incr n
                lassign [lmap k {id hash mime name size width height urls suggest} {
                    dict get $stk $k }] sid shash smime sname ssize swidth sheight surls ssuggest
                $db eval {INSERT INTO sticker(account_id, pack_id, position, id, hash, mime, name,
                              size, width, height, urls, suggest)
                          VALUES ($acc, $id, $n, $sid, $shash, $smime, $sname, $ssize, $swidth,
                              $sheight, $surls, $ssuggest)}
            }
        }
        module-state {
            set module [Attr $el module]
            set key [Attr $el key]
            if {$key eq "" || ![ModuleStateKept $module $key]} return
            set value [UnB64 [Text $el]]
            if {![ModuleValueKept $module $value]} return
            if {$module eq "sync"} {
                set value [SyncBucketIn $value]
                if {$value eq ""} return
            }
            $db eval {INSERT OR REPLACE INTO module_state(account_id, module, key, value)
                VALUES ($acc, $module, $key, @value)}
        }
        read {
            set chat [Attr $el chat]
            set ts [IntAttr $el ts 0]
            set id [Attr $el id]
            $db eval {INSERT OR REPLACE INTO chat_own_read(account_id, chat_jid, read_ts, read_id) VALUES ($acc, $chat, $ts, $id)}
        }
        notify {
            set chat [Attr $el chat]
            set muted [BoolAttr $el muted]
            set mentions [expr {![HasAttr $el mentions] || [BoolAttr $el mentions] ? 1 : 0}]
            $db eval {INSERT OR REPLACE INTO chat_notify(account_id, chat_jid, muted, mentions) VALUES ($acc, $chat, $muted, $mentions)}
        }
        deleted {
            set chat [Attr $el chat]; set wid [Attr $el id]; set kind [Attr $el kind]
            if {$chat eq "" || $wid eq "" || $kind ni {server own origin}} return
            set from [Attr $el from]; set res [Attr $el resource]; set hash [Attr $el hash]
            if {$kind ne "origin"} { set from ""; set res ""; set hash "" }
            if {![regexp {^[0-9a-f]{64}$} $hash]} { set hash "" }
            set ts [IntAttr $el ts 0]
            $db eval {INSERT OR IGNORE INTO message_deleted(account_id, chat_jid, wire_id, kind,
                          from_jid, from_resource, deleted_at, body_hash)
                VALUES ($acc, $chat, $wid, $kind, $from, $res, $ts, $hash)}
        }
        reaction {
            set chat [Attr $el chat]; set target [Attr $el target]; set sender [Attr $el sender]
            set label [Attr $el label]; set own [BoolAttr $el own]; set emojis [Text $el]
            set ts [IntAttr $el ts 0]
            set seal [Attr $el seal]
            $db eval {INSERT OR REPLACE INTO message_reaction(account_id, chat_jid, target_id, sender_id, sender_label, is_own, emojis, ts, seal)
                VALUES ($acc, $chat, $target, $sender, $label, $own, $emojis, $ts, $seal)}
        }
        vote {
            # A https://ns.another.im/poll/0 vote of an older backup: these are not
            # kept, a vote being a reaction (urn:fluux:poll:0).
        }
    }
}

# A blank row of chat_message, to fill.
proc ::tacky_backup::EmptyRow {} {
    variable RowColumns
    set row [dict create]
    foreach c $RowColumns { dict set row $c "" }
    dict set row timestamp 0; dict set row edited_ts 0; dict set row retracted 0
    dict set row mentions_me 0; dict set row kind message; dict set row remote_status none
    dict set row sticker 0
    dict set row attached_ts 0
    dict set row silent 0
    dict set row reply_fallback 0
    dict set row spoiler 0
    dict set row eph_ttl 0
    dict set row eph_expires 0
    return $row
}

# A JID as `me` is kept (jid norm), to tell our own address in another
# program's spelling; anything that is no JID as it is.
proc ::tacky_backup::Prepared {jid} {
    if {$jid eq "" || [catch {jid norm $jid} n]} { return $jid }
    return $n
}
proc ::tacky_backup::BareOf {jid} { lindex [split $jid /] 0 }
proc ::tacky_backup::ResourceOf {jid} {
    set i [string first / $jid]
    if {$i >= 0} {string range $jid $i+1 end}
}

# One archived element -- a <result/>, a <hole/> or a <call/> -- into the
# current user's store.
proc ::tacky_backup::ImportArchived {el} {
    variable st
    variable NS_MAM
    variable NS_AIM
    set acc $st(acc)
    if {[Is $el $NS_MAM result]} {
        set row [RowFromResult $el $st(me)]
        if {$row ne ""} { InsertRow $row }
    } elseif {[Is $el $NS_AIM hole]} {
        set ts [IntAttr $el ts 0]
        set chat [Attr $el chat]
        if {$ts != 0 && $chat ne ""} {
            $st(db) eval {INSERT OR IGNORE INTO chat_message(account_id, timestamp, chat_jid, kind) VALUES ($acc, $ts, $chat, 'hole')}
        }
    } elseif {[Is $el $NS_AIM call]} {
        set ts [IntAttr $el ts 0]
        set chat [Attr $el chat]
        if {$ts != 0 && $chat ne ""} {
            set row [EmptyRow]
            dict set row chat_jid $chat
            dict set row timestamp $ts
            dict set row from_jid [Attr $el from]
            dict set row call [Text $el]
            InsertRow $row
        }
    }
}

# Insert a row, bumping its stamp by a microsecond past any row already at
# it: one row per (chat, microsecond) is the table's invariant.
proc ::tacky_backup::InsertRow {row} {
    variable st
    variable RowColumns
    set acc $st(acc)
    set db $st(db)
    # An ephemeral row whose end has passed is not restored,
    # unless it is the tombstone the end left (preserve_history on).
    set expires [dict getdef $row eph_expires 0]
    if {[string is entier -strict $expires] && $expires != 0 && $expires <= [tacky::clock microseconds]
            && ![string is true -strict [dict getdef $row retracted 0]]} return
    foreach c {eph_ttl eph_expires} {
        if {![string is entier -strict [dict getdef $row $c 0]]} { dict set row $c 0 }
    }
    dict with row {
        # A taken (chat, timestamp) moves the row to the next free
        # microsecond. The walk starts past the last row moved off the same
        # stamp, not at the stamp: N rows at one stamp would otherwise cost
        # N²/2 queries, and a crafted document fits about a million. Rows are
        # only added during an import,
        # so every stamp below that one is still taken.
        set bumpKey [list bump $acc $chat_jid $timestamp]
        set base $timestamp
        if {[info exists st($bumpKey)]} { set timestamp [expr {$st($bumpKey) + 1}] }
        while {[$db exists {SELECT 1 FROM chat_message WHERE account_id = $acc AND chat_jid = $chat_jid AND timestamp = $timestamp}]} {
            incr timestamp
        }
        if {$timestamp != $base} { set st($bumpKey) $timestamp }
        # A message's id is this store's own (chat_message.id): not in the
        # document, made afresh.
        set id [if {$kind eq "message"} {::tacky::core::storage::new_message_id $db}]
        set media [::tacky_messagestore::MediaOf $media $attachments $body]
        $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, from_resource, body,
            server_id, own_id, origin_id, occupant_id, edited_ts, retracted, reply_id, reply_to, raw_xml, kind,
            server_status, remote_status, encryption, sender_fp, fail_reason, mentions_me, attachments, call,
            forward, thread, thread_parent, media, mentions, invite, invite_room,
            invite_id, invite_state, sticker, sticker_pack, sticker_pack_uri,
            attach_to, attached_ts, poll, contact, spans, notice, location, silent,
            quick, link_metadata, eph_ttl, eph_expires, wire_id, moderated_by, retract_reason,
            reply_fallback, spoiler, spoiler_hint, id)
            VALUES ($acc, $chat_jid, $timestamp, $from_jid, $from_resource, $body, $server_id, $own_id,
            $origin_id, $occupant_id, $edited_ts, $retracted, $reply_id, $reply_to, $raw_xml, $kind,
            $server_status, $remote_status, $encryption, $sender_fp, $fail_reason, $mentions_me, $attachments,
            $call, $forward, $thread, $thread_parent, $media, $mentions, $invite,
            $invite_room, $invite_id, $invite_state, $sticker, $sticker_pack, $sticker_pack_uri,
            $attach_to, $attached_ts, $poll, $contact, $spans, $notice, $location, $silent,
            $quick, $link_metadata, $eph_ttl, $eph_expires, $wire_id, $moderated_by, $retract_reason,
            $reply_fallback, $spoiler, $spoiler_hint, $id)}
    }
}

# The row for one archived message. With our <row/> beside the <forwarded/>
# every column is what it was; without it, the row is what the client would
# have stored on receiving the stanza: the conversation from the addressing,
# the stamp from <delay/>, the ids from the stanza. "" for a result with no
# jabber:client message in it.
proc ::tacky_backup::RowFromResult {result me} {
    variable NS_FORWARD
    variable NS_CLIENT
    variable NS_DELAY
    variable NS_SID
    variable NS_AIM
    variable NS_OCCUPANT
    set forwarded [Child $result $NS_FORWARD forwarded]
    if {$forwarded eq ""} { return "" }
    set message [Child $forwarded $NS_CLIENT message]
    if {$message eq ""} { return "" }
    set delay [Child $forwarded $NS_DELAY delay]
    set delayUs [expr {$delay eq "" ? "" : [ParseStamp [Attr $delay stamp]]}]
    if {[catch {::tacky::core::xml::write $message} rawXml]} { Format "cannot serialise a message: $rawXml" }
    set bodyEl [Child $message $NS_CLIENT body]
    set body [if {$bodyEl ne ""} {Text $bodyEl}]
    # XEP-0201: the stanza's own thread, for any export; our <row/> repeats
    # it and wins where present.
    set threadEl [Child $message $NS_CLIENT thread]
    set stanzaThread ""; set stanzaParent ""
    if {$threadEl ne ""} {
        set stanzaThread [string trim [Text $threadEl]]
        set stanzaParent [Attr $threadEl parent]
    }
    set originEl [Child $message $NS_SID origin-id]
    set originId [if {$originEl ne ""} {Attr $originEl id}]
    set stanzaIds [lmap c [Children $message $NS_SID stanza-id] { list [Attr $c by] [Attr $c id] }]
    set resultId [Attr $result id]

    set row [EmptyRow]
    dict set row body $body
    dict set row raw_xml $rawXml
    set ext [Child $result $NS_AIM row]
    if {$ext ne ""} {
        # A ts our export wrote, 0 included: a row an older build stored at
        # the epoch (an own <delay stamp='0000-...'/>) is written so and
        # restored where it was.
        # or not a count is no stamp, and refuses the restore.
        set ts [IntAttr $ext ts -1]
        if {$ts < 0} { Format "a <row/> without a stamp" }
        foreach {col attr} {
            chat_jid chat from_jid from from_resource resource server_id server-id own_id own-id
            origin_id origin-id wire_id wire-id occupant_id occupant-id reply_id reply-id reply_to reply-to
            server_status server-status encryption encryption sender_fp sender-fp fail_reason fail-reason
            media media invite_room invite-room invite_id invite-id invite_state invite-state
        } {
            dict set row $col [Attr $ext $attr]
        }
        dict set row timestamp $ts
        dict set row edited_ts [IntAttr $ext edited-ts 0]
        dict set row retracted [expr {[Attr $ext retracted] eq "1" ? 1 : 0}]
        foreach {col attr} {moderated_by moderated-by retract_reason retract-reason} {
            dict set row $col [if {[dict get $row retracted]} {Attr $ext $attr}]
        }
        dict set row mentions_me [expr {[Attr $ext mentions-me] eq "1" ? 1 : 0}]
        dict set row sticker [expr {[Attr $ext sticker] eq "1" ? 1 : 0}]
        dict set row sticker_pack [if {[dict get $row sticker]} {Attr $ext sticker-pack}]
        dict set row sticker_pack_uri [if {[dict get $row sticker]} {Attr $ext sticker-pack-uri}]
        set remote [Attr $ext remote-status]
        dict set row remote_status [if {$remote eq ""} {string cat none} else {string cat $remote}]
        set atts [Child $ext $NS_AIM attachments]
        dict set row attachments [if {$atts ne ""} {Text $atts}]
        set fwd [Child $ext $NS_AIM forward]
        dict set row forward [if {$fwd ne ""} {Text $fwd}]
        dict set row silent [expr {[Attr $ext silent] eq "1" ? 1 : 0}]
        dict set row reply_fallback [expr {[Attr $ext reply-fallback] eq "1" ? 1 : 0}]
        dict set row spoiler [expr {[Attr $ext spoiler] eq "1" ? 1 : 0}]
        dict set row spoiler_hint [if {[dict get $row spoiler]} {Attr $ext spoiler-hint}]
        foreach col {mentions invite poll contact spans notice location} {
            set el [Child $ext $NS_AIM $col]
            dict set row $col [if {$el ne ""} {Text $el}]
        }
        dict set row attach_to [Attr $ext attach-to]
        dict set row attached_ts [IntAttr $ext attached-ts 0]
        dict set row thread [if {[HasAttr $ext thread]} {Attr $ext thread} else {string cat $stanzaThread}]
        dict set row thread_parent [if {[HasAttr $ext thread-parent]} {Attr $ext thread-parent} else {string cat $stanzaParent}]
        foreach {col el} {quick quick link_metadata link-metadata} {
            set c [Child $ext $NS_AIM $el]
            dict set row $col [if {$c ne ""} {Text $c}]
        }
        dict set row eph_ttl [expr {max(0, [IntAttr $ext eph-ttl 0])}]
        dict set row eph_expires [expr {max(0, [IntAttr $ext eph-expires 0])}]
        return $row
    }

    # Somebody else's export: derive what the client would have stored.
    set from [Attr $message from]
    set to [Attr $message to]
    set groupchat [expr {[Attr $message type] eq "groupchat"}]
    set own [expr {[Prepared [BareOf $from]] eq $me || $from eq ""}]
    if {$groupchat} {
        set room [BareOf $from]
        set chat "$room?join"; set fromJid $from; set fromResource ""
    } elseif {$own} {
        set chat [BareOf $to]; set fromJid $me; set fromResource ""
    } else {
        set chat [BareOf $from]; set fromJid [BareOf $from]; set fromResource [ResourceOf $from]
    }
    if {$chat eq "" || $chat eq "?join"} { return "" }
    set serverId $resultId
    foreach pair $stanzaIds {
        lassign $pair by id
        if {($groupchat && $by eq [RoomOf $chat]) || (!$groupchat && [Prepared $by] eq $me)} {
            set serverId $id
            break
        }
    }
    set messageId [Attr $message id]
    set ownId ""
    if {$own && !$groupchat} {
        set ownId [if {$originId eq ""} {string cat $messageId} else {string cat $originId}]
    }
    if {$delayUs eq "" || $delayUs == 0} {
        Format "archived message `$resultId` has no <delay/> stamp"
    }
    set occupant [Child $message $NS_OCCUPANT occupant-id]
    dict set row chat_jid $chat
    dict set row timestamp $delayUs
    dict set row from_jid $fromJid
    dict set row from_resource $fromResource
    dict set row server_id $serverId
    dict set row own_id $ownId
    dict set row origin_id [if {$originId eq "" && $own} {string cat $messageId} else {string cat $originId}]
    # The id attribute of someone else's one-to-one message beside a
    # different origin-id, which a correction, retraction, reaction or
    # reply may name it by (wire_id, message ParseMessage).
    if {!$own && !$groupchat && $messageId ne "" && $messageId ne $originId} {
        dict set row wire_id $messageId
    }
    dict set row occupant_id [if {$occupant ne ""} {Attr $occupant id}]
    dict set row thread $stanzaThread
    dict set row thread_parent $stanzaParent
    # A XEP-0466 timer on a foreign export's message: its end counted from
    # the stamp (the sooner of the two countdowns), so one long gone is not
    # restored (InsertRow) and a live one is deleted on time.
    set eph [Child $message urn:xmpp:ephemeral:0 ephemeral]
    if {$eph ne ""} {
        set t [Attr $eph timer]
        if {[regexp {^[0-9]{1,10}$} $t] && $t > 0 && $t <= 4294967295} {
            dict set row eph_ttl [expr {$t}]
            dict set row eph_expires [expr {$delayUs + $t * 1000000}]
        }
    }
    return $row
}
