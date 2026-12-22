# callinbox.tcl - the call tier's sealed inbox (the two-tier store,
# modules/storage.tcl's header; the main tier closes whenever the
# device locks).
#
# While storage is in `call` an account's client is a call-tier one
# (client.tcl, CALL_MODULES): it signs in, rings calls, and has nowhere to
# file anything else -- the account's <jid>.aps, its history, roster and
# OMEMO sessions, is shut. Acking and dropping every message calls do
# not take, for MAM to bring back once the person opens the main tier,
# would lose what the server's archive does not keep (receipts and
# markers on a server that archives bodies only, everything on one
# without MAM), and a host that closes the main tier at every screen
# lock keeps the call tier up for hours.
#
# So the call tier keeps what it cannot read, sealed to a key it cannot
# open:
#
# - Each account has an X25519 pair for it. The private half lives in the
#   account's .aps (module_state callinbox/priv, the main tier, under K2);
#   the public half in accounts.db (module_state callinbox/pub of the
#   account's row there, the call tier, under K1). A full client makes the
#   pair when it has none and writes the public half out (`ensure_key`):
#   the private half first, so a public key never exists without the
#   private one that opens what it seals.
# - A call-tier client seals every message stanza calls does not take --
#   as it came off the stream, a carbon in its wrapper -- with its arrival
#   time (`seal`: tacky::crypto box_seal, an ephemeral X25519 key per row,
#   label LABEL) and writes it to accounts.db as module_state
#   callinbox/q:<seq> before the stanza is acked: accounts.db is never held
#   in a burst, so the write is committed when `seal` returns, and the
#   client's Durable acks only after. K1 opens accounts.db, not the rows:
#   what a device holding K1 alone can read of them is how many there are,
#   how large, and when they came.
# - The next full client of the account opens the rows in order and feeds
#   each through its own OnStanza as if it had just come (client.tcl
#   CallInboxReplay), after its <Ready> has taken the archive walk's anchor,
#   so the walk still covers any gap from before the call tier. A row's
#   stanza gets a <delay/> of its arrival from our server's domain when it
#   carries none, which message.tcl's offline window believes, so the row
#   is filed when it came; the stamp is written on the server's clock
#   (message.tcl ToServerClock), as the window reads one back onto ours
#   (FromServerClock). The batch's .aps writes commit with a high-water
#   mark of the rows done (callinbox/done in the .aps) before the rows are
#   deleted from accounts.db, so a crash between the two re-reads nothing:
#   rows at or below the mark are only deleted.
# - `seq` is the arrival time in microseconds, never below the last one
#   written (callinbox/seq in accounts.db), so the order holds across
#   processes and a clock that steps back.
#
# - What the server archived while no call-tier client was there to take it
#   live (the process frozen or killed behind the lock screen, the phone
#   in Doze, a push being all that came) is fetched too: at each fresh session a
#   call-tier client walks the account archive forward from a cursor and
#   seals each page as it came, its <result/>s in a <page/> of PAGE_NS, one
#   row a page (client.tcl CallInboxWalk). The replay files a page as the
#   full client's own walk files one (message.tcl ReplaySealedPage), so at
#   the unlock what the archive held is in at once, and the full client's
#   walk finds it there. The cursor, `cursor` in accounts.db, is the
#   archive id and stamp of the newest message the account has filed or
#   sealed: a full client writes it at the end of each complete walk of
#   its own and as the main tier closes (`put_cursor`), a call-tier client
#   moves it on with each page it seals, in the same commit. It is what
#   K1 shows beyond the rows' times: one archive id and its stamp, never a
#   word or an address. With no cursor yet (no full client has run since
#   this came) nothing is walked, and MAM brings it after the unlock as
#   before.
#
# Where nothing is sealed the message is acked and dropped (counted and
# logged, client.tcl): an account with no public key in accounts.db (no
# full client of it has run yet), and an inbox
# past MAX_ROWS rows or MAX_BYTES bytes, which a call tier left up for weeks
# on a busy account could reach.

package require tacky::crypto

namespace eval ::tacky::callinbox {
    variable MODULE callinbox
    # box_seal's label: what the envelope is for, bound into its key.
    variable LABEL tacky-callinbox-v1
    variable MAX_ROWS 50000
    variable MAX_BYTES [expr {64 * 1024 * 1024}]
    # The element a sealed page of the account archive is kept in
    # (CallInboxWalk), the archive's <result/>s as they came, in order.
    variable PAGE_NS https://ns.another.im/callinbox/0
    # What `seal` knows of each accounts.db inbox: callStore,jid -> {rows
    # bytes seq}, read from the file once per process and kept up to date by
    # `seal` and `remove`.
    variable Known [dict create]
}

# The account's id in accounts.db, or "" when it has no row there (a test's
# client, an account removed meanwhile). Never creates one.
proc ::tacky::callinbox::call_account {callStore jid} {
    if {$callStore eq ""} { return "" }
    $callStore account_find [jid norm [jid bare $jid]]
}

# {callStore accountId} of CLIENT: accounts.db and the account's id in it,
# or {} where there is none (a one-tier host, a test's client, a component).
proc ::tacky::callinbox::client_store {client} {
    set cs ""
    catch {set cs [$client cget -call-store]}
    if {$cs eq ""} { return {} }
    set acc ""
    catch {set acc [call_account $cs [$client cget -jid]]}
    if {$acc eq ""} { return {} }
    list $cs $acc
}

# Make the account's pair if it has none, and write the public half to
# accounts.db where it differs. CLIENT is a full client (its store the
# account's .aps). Returns the public key, or "" when there is no accounts.db
# row to write it to.
proc ::tacky::callinbox::ensure_key {client callStore} {
    variable MODULE
    set acc [call_account $callStore [$client cget -jid]]
    if {$acc eq ""} { return "" }
    lassign [::xmpp::client::keypair::ensure $client $MODULE priv pub] priv pub
    if {[$callStore module_get $acc $MODULE pub] ne $pub} {
        $callStore commit [list [::tacky::core::storage::op_module_put $acc $MODULE pub $pub]]
    }
    return $pub
}

# The counters of an inbox, read once.
proc ::tacky::callinbox::Counters {callStore acc} {
    variable Known
    variable MODULE
    set k [list $callStore $acc]
    if {![dict exists $Known $k]} {
        lassign [[$callStore db] eval {
            SELECT count(*), total(length(value)) FROM module_state
            WHERE account_id = $acc AND module = $MODULE AND substr(key, 1, 2) = 'q:'
        }] rows bytes
        set seq [$callStore module_get_text $acc $MODULE seq]
        if {![string is wide -strict $seq]} { set seq 0 }
        dict set Known $k [dict create rows $rows bytes [expr {wide($bytes)}] seq $seq]
    }
    dict get $Known $k
}

# A stanza sealed into the account's inbox in accounts.db, committed when
# this returns, with EXTRA (more ops of accounts.db's, the walk's cursor) in
# the same commit. Returns "" when it was, else why not: `nokey` (no public
# key yet), `full` (past the caps), `noaccount`. A failed write raises: the
# caller acks nothing.
proc ::tacky::callinbox::seal {callStore jid stanza arrivalUs {extra {}}} {
    variable MODULE
    variable LABEL
    variable MAX_ROWS
    variable MAX_BYTES
    variable Known
    set acc [call_account $callStore $jid]
    if {$acc eq ""} { return noaccount }
    set pub [$callStore module_get $acc $MODULE pub]
    if {[string length $pub] != 32} { return nokey }
    set c [Counters $callStore $acc]
    if {[dict get $c rows] >= $MAX_ROWS || [dict get $c bytes] >= $MAX_BYTES} {
        return full
    }
    # The stream's stanzas are jabber:client; one built here (a test's)
    # may name none, which the writer and the parser both need.
    if {[dict getdef $stanza ns ""] eq ""} { dict set stanza ns jabber:client }
    set plain [encoding convertto utf-8 "v1\n$arrivalUs\n[::tacky::core::xml::write $stanza]"]
    set env [::tacky::crypto::box_seal $LABEL $pub $plain]
    set seq [expr {max(wide($arrivalUs), [dict get $c seq] + 1)}]
    set key [format q:%020lld $seq]
    $callStore commit [list \
        [::tacky::core::storage::op_module_put $acc $MODULE $key $env] \
        [::tacky::core::storage::op_module_put_text $acc $MODULE seq $seq] \
        {*}$extra]
    # Settled at once should the store ever be held: the row is the ack's.
    if {[$callStore holding]} { $callStore settle }
    dict set Known [list $callStore $acc] [dict create \
        rows [expr {[dict get $c rows] + 1}] \
        bytes [expr {[dict get $c bytes] + [string length $env]}] seq $seq]
    return ""
}

# Whether a call-tier client of JID can seal at all: an accounts.db row
# with the inbox's public key.
proc ::tacky::callinbox::can_seal {callStore jid} {
    variable MODULE
    set acc [call_account $callStore $jid]
    if {$acc eq ""} { return 0 }
    expr {[string length [$callStore module_get $acc $MODULE pub]] == 32}
}

# The archive cursor (the header): {id stamp}, the archive id ("" when the
# message had none) and the stamp in microseconds ("" when none is kept).
proc ::tacky::callinbox::cursor {callStore jid} {
    variable MODULE
    set acc [call_account $callStore $jid]
    if {$acc eq ""} { return [list "" ""] }
    set v [$callStore module_get_text $acc $MODULE cursor]
    if {[llength $v] != 2} { return [list "" ""] }
    lassign $v id ts
    if {$ts ne "" && ![string is wide -strict $ts]} { set ts "" }
    list $id $ts
}

# The op that writes the cursor, for a commit of the caller's; "" when the
# account has no row.
proc ::tacky::callinbox::cursor_op {callStore jid id ts} {
    variable MODULE
    set acc [call_account $callStore $jid]
    if {$acc eq ""} { return "" }
    ::tacky::core::storage::op_module_put_text $acc $MODULE cursor [list $id $ts]
}

# The cursor written now (a full client's, CLIENT's walk complete or its
# tier closing): the newest message it filed, never one older than the
# cursor kept, since a call-tier client may have sealed past it meanwhile.
# Nothing when it has neither an id nor a stamp.
proc ::tacky::callinbox::put_cursor {callStore jid id ts} {
    if {$id eq "" && $ts eq ""} return
    lassign [cursor $callStore $jid] _ kept
    if {$kept ne "" && $ts ne "" && $ts < $kept} return
    set op [cursor_op $callStore $jid $id $ts]
    if {$op eq ""} return
    $callStore commit [list $op]
}

# A page of the account archive, its <result/> nodes as they came, as the
# stanza `seal` keeps; and back.
proc ::tacky::callinbox::page_stanza {results} {
    variable PAGE_NS
    dict create body {} tail {} children $results ns $PAGE_NS attrs {} tag page
}

proc ::tacky::callinbox::page_results {stanza} {
    variable PAGE_NS
    if {[dict getdef $stanza tag ""] ne "page" || [dict getdef $stanza ns ""] ne $PAGE_NS} {
        return -code error "not a page"
    }
    lmap n [dict get $stanza children] {
        if {[dict getdef $n tag ""] ne "result"} continue
        set n
    }
}

proc ::tacky::callinbox::is_page {stanza} {
    variable PAGE_NS
    expr {[dict getdef $stanza tag ""] eq "page" && [dict getdef $stanza ns ""] eq $PAGE_NS}
}

# Up to LIMIT rows of the account's inbox after key AFTER, oldest first, as
# a flat list {key envelope ...}.
proc ::tacky::callinbox::rows {callStore jid {limit 200} {after ""}} {
    variable MODULE
    set acc [call_account $callStore $jid]
    if {$acc eq ""} { return {} }
    [$callStore db] eval {
        SELECT key, value FROM module_state
        WHERE account_id = $acc AND module = $MODULE AND substr(key, 1, 2) = 'q:'
          AND key > $after
        ORDER BY key LIMIT $limit
    }
}

# How many rows the account's inbox holds (the tests, the log).
proc ::tacky::callinbox::count {callStore jid} {
    variable MODULE
    set acc [call_account $callStore $jid]
    if {$acc eq ""} { return 0 }
    [$callStore db] onecolumn {
        SELECT count(*) FROM module_state
        WHERE account_id = $acc AND module = $MODULE AND substr(key, 1, 2) = 'q:'
    }
}

# A row opened with the account's private half (CLIENT is the full client):
# {arrivalUs stanza}. Raises when it does not open or parse.
proc ::tacky::callinbox::open_row {client envelope} {
    variable MODULE
    variable LABEL
    set store [$client store]
    set priv [$store module_get [$client account_id] $MODULE priv]
    if {[string length $priv] != 32} { error "no private key for the call inbox" }
    set text [encoding convertfrom utf-8 [::tacky::crypto::box_open $LABEL $priv $envelope]]
    if {![regexp {^v1\n([0-9]+)\n(.*)$} $text -> at xml]} {
        error "not a call inbox row"
    }
    list $at [::tacky::core::xml::parse $xml]
}

# Every counter dropped: accounts.db closed (storage CloseStore), and the
# next file opened under the same command may be another.
proc ::tacky::callinbox::forget {} {
    variable Known
    set Known [dict create]
}

# The rows KEYS gone from the account's inbox.
proc ::tacky::callinbox::remove {callStore jid keys} {
    variable MODULE
    variable Known
    set acc [call_account $callStore $jid]
    if {$acc eq "" || ![llength $keys]} return
    $callStore commit [lmap k $keys { ::tacky::core::storage::op_module_delete $acc $MODULE $k }]
    dict unset Known [list $callStore $acc]
}

# The stanza with a <delay/> of AT (microseconds, our arrival on the
# server's clock) from DOMAIN, first of its delays. A delay naming DOMAIN
# or OWNBARE already in it is dropped (the audit of 2026-12-07, F3): the
# sender writes the stanza, so one of those is anyone's to forge, and kept
# it filed the message at whatever time its sender chose; nothing on the
# stanza tells our server's offline mark from a forged one, so the call
# tier's own arrival is the time, the server held it or not. Our own
# account's delay on a stanza from our own account (another device of
# ours) stays and is the time. A delay anyone else wrote (a peer's, a
# bridge's backfill) stays beside ours: the replay would otherwise file
# that message at "now", as live, and close the offline window under
# every later row.
proc ::tacky::callinbox::stamped {stanza at domain {ownBare ""}} {
    set domain [string tolower $domain]
    set own [expr {$ownBare ne "" ? [jid norm [jid bare $ownBare]] : ""}]
    set from [xsearch $stanza -get @from]
    set fromOwn [expr {$own ne "" && [jid valid $from] && [jid norm [jid bare $from]] eq $own}]
    set kept {}
    foreach c [dict get $stanza children] {
        if {[dict get $c tag] eq "delay" && [dict getdef $c attrs xmlns ""] in {"" urn:xmpp:delay}} {
            set by [dict getdef [dict get $c attrs] from ""]
            set byBare [expr {$by ne "" && [jid valid $by] ? [jid norm [jid bare $by]] : ""}]
            if {$fromOwn && $byBare eq $own} { return $stanza }
            if {$byBare ne "" && ($byBare eq $domain || $byBare eq $own)} continue
        }
        lappend kept $c
    }
    set secs [expr {$at / 1000000}]
    set frac [format %06d [expr {$at % 1000000}]]
    set stamp "[clock format $secs -format %Y-%m-%dT%H:%M:%S -gmt 1].${frac}Z"
    dict set stanza children [linsert $kept 0 \
        [j delay -ns urn:xmpp:delay -from $domain -stamp $stamp]]
    return $stanza
}

# What a person would be told of a sealed message, from the stanza as the
# chain sees it (a carbon unwrapped; CARBON its kind): "" for nothing, else
# a dict {chat nick name kind encrypted silent} for notify <Sealed>. A message with a
# body, an OMEMO payload (under OMEMO 2 with a body beside it) or an OTR
# body from someone else: a 1:1 (`chat`),
# a room's private message (`pm`, the room's bare JID and the nick), a
# room's message (`groupchat`), an OTR body (`secret`, the sender's full
# JID: the secret chat's, since 1.2.0), a room's relayed invitation
# (`invite`, the room's chat room?join, since 1.2.8), a XEP-0249 direct
# invitation, bodied or not (`invite`, the inviter's bare JID, since 1.2.8). Never a copy of our own send, a receipt, a
# marker, a chat state, a pubsub event, an error, a headline or a CAPTCHA
# challenge (XEP-0158, since 1.2.15); nor what
# changes a message already there rather than bringing one -- a correction
# (XEP-0308), a retraction or a moderation (XEP-0424, XEP-0425, also the
# fastened form), a reaction (XEP-0444), whose bodies are only fallbacks --
# nor a room's discussion history (a <delay/> by the room), sent again at a
# join: the full tier alerts for none of these (notify.tcl takes only a new
# row), and each told here was one more "new message" on a locked host.
# `name` is the name a 1:1 message gives its sender (XEP-0172 §4.3, its
# <nick/>, trimmed, at most 256 characters, as message.tcl CarriedNick
# reads it), "" for any other kind or none: the roster's names are in the
# shut main tier, and without it a host could name the sender only by
# the address -- a gateway's contact by its number (since 1.4.3).
proc ::tacky::callinbox::notice {stanza ownJid carbon} {
    if {$carbon eq "sent"} { return "" }
    set type [xsearch $stanza -get @type]
    if {$type in {error headline}} { return "" }
    set from [xsearch $stanza -get @from]
    if {$from eq "" || ![jid valid $from]} { return "" }
    if {[jid norm [jid bare $from]] eq [jid norm [jid bare $ownJid]]} { return "" }
    # A XEP-0158 challenge (a room's on our join or MUC/Sub subscribe, a
    # server's) is no message from anyone: its body names the room as a
    # person's chat. The full client takes it (captcha.tcl).
    if {[xsearch $stanza captcha -ns urn:xmpp:captcha -get node] ne ""} { return "" }
    foreach {tag ns} {
        replace   urn:xmpp:message-correct:0
        retract   urn:xmpp:message-retract:1
        retract   urn:xmpp:message-retract:0
        apply-to  urn:xmpp:fasten:0
        reactions urn:xmpp:reactions:0
    } {
        if {[xsearch $stanza $tag -ns $ns -get node] ne ""} { return "" }
    }
    if {$type eq "groupchat"} {
        set room [jid norm [jid bare $from]]
        foreach d [xsearch $stanza delay -ns urn:xmpp:delay] {
            set by [xsearch $d -get @from]
            if {$by ne "" && [jid valid $by] && [jid norm $by] eq $room} { return "" }
        }
    }
    set body [xsearch $stanza body -get body]
    # An OMEMO payload is a message under OMEMO 0.3, which seals a body's
    # text alone. Under OMEMO 2 only one with a body beside it is: a
    # client's message carries XEP-0384's fallback body, while a receipt,
    # a marker, a reaction or a chat state sealed in the envelope
    # (docs/protocol/hints-0.md, Kaidan's) has none, as
    # mod_apush counts it. Each counted was one more "new message" from the
    # contact on a locked host when they only read ours (since 1.3.8).
    set encrypted 0
    set enc [xsearch $stanza encrypted -ns eu.siacs.conversations.axolotl -get node]
    if {$enc ne "" && [xsearch $enc payload -get node] ne ""} { set encrypted 1 }
    set enc [xsearch $stanza encrypted -ns urn:xmpp:omemo:2 -get node]
    if {$enc ne "" && [xsearch $enc payload -get node] ne ""
            && [string trim $body] ne ""} {
        set encrypted 1
    }
    set otr [string match ?OTR* $body]
    if {$otr} { set encrypted 1 }
    # A room's relayed invitation (XEP-0045 7.8.2: a normal message from the
    # room's bare JID with a muc#user <invite/>), which may come bodyless.
    set invite [expr {$type in {"" normal} && [jid resource $from] eq ""
        && [xsearch $stanza x -ns http://jabber.org/protocol/muc#user invite -get node] ne ""}]
    # A XEP-0249 direct invitation (a <x jabber:x:conference/> from the
    # inviter, not a room's traffic), which Conversations and Gajim send
    # bodyless: kind `invite` too, its chat the inviter's, where
    # the full client files it (muc OnDirectInvite).
    set direct [expr {!$invite && $type in {"" normal chat}
        && [xsearch $stanza x -ns jabber:x:conference -get @jid] ne ""}]
    if {!$encrypted && !$invite && !$direct && [string trim $body] eq ""} { return "" }
    set bare [jid norm [jid bare $from]]
    set res [jid resource $from]
    # Sent quietly (docs/protocol/hints-0.md, message.tcl IsSilent): the
    # marker beside everything, never inside the encryption.
    set silent [IsSilent $stanza]
    # The message's ids, as notify <Notify> names them (a host that also
    # shows pushes tells of one message once): its origin-id or id, and the
    # <stanza-id/> of the archive it is in, our account's or the room's.
    set id [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id]
    if {$id eq ""} { set id [xsearch $stanza -get @id] }
    set archive [expr {$type eq "groupchat" ? $bare : [jid norm [jid bare $ownJid]]}]
    set serverId ""
    foreach sid [xsearch $stanza stanza-id -ns urn:xmpp:sid:0] {
        set by [xsearch $sid -get @by]
        if {$by ne "" && [jid valid $by] && [jid norm [jid bare $by]] eq $archive} {
            set serverId [xsearch $sid -get @id]
            break
        }
    }
    set ids [list id $id server_id $serverId]
    # A room's relayed invitation is kind `invite`, its chat the room's
    # own (room?join), where the full client files it: told as a 1:1 from
    # the room's bare JID it would open a chat with the room itself, the
    # invitation never answered, and what the person wrote there would go
    # to the room as a 1:1 message, refused.
    if {$invite} {
        return [dict create chat $bare?join nick "" name "" kind invite encrypted 0 silent $silent {*}$ids]
    }
    if {$direct} {
        return [dict create chat $bare nick "" name "" kind invite encrypted 0 silent $silent {*}$ids]
    }
    if {$type eq "groupchat"} {
        return [dict create chat $bare nick $res name "" kind groupchat encrypted $encrypted silent $silent {*}$ids]
    }
    if {$res ne "" && [xsearch $stanza x -ns http://jabber.org/protocol/muc#user -get node] ne ""} {
        return [dict create chat $bare nick $res name "" kind pm encrypted $encrypted silent $silent {*}$ids]
    }
    # An OTR body (a Data Message or a query, otr.tcl) is a secret chat's,
    # keyed by the sender's full JID as the open tier keys it: kind `secret`,
    # so a host tells of it as the open tier's notice does ("Secret chat",
    # no one named, the contact's ordinary chat not opened) rather than as
    # a message of the contact's chat.
    if {$otr && $res ne ""} {
        return [dict create chat $bare/$res nick "" name "" kind secret encrypted 1 silent $silent {*}$ids]
    }
    set name [string range [string trim \
        [xsearch $stanza nick -ns http://jabber.org/protocol/nick -get body]] 0 255]
    dict create chat $bare nick "" name $name kind chat encrypted $encrypted silent $silent {*}$ids
}

# -- What the call tier is told of the shut main tier (since 1.4.3) --------
#
# A notice from `notice` alone is told of messages the full tier then drops
# or never alerts for: a stranger's 1:1 where messages_from_strangers is
# off, an OMEMO message not keyed for this device (filed as one of the
# day's unreadable run, no alert), and it cannot tell a room's message that
# names us from the rest, so a host dropped every room notice (the push
# review of 2026-12-22, M7 and M13). A full client therefore leaves its
# call tier a few hints as the main tier closes (`put_hints`, client.tcl
# CallInboxHints), in accounts.db beside the cursor, under the device key
# (K1) as the host's own mute lists are:
#
#   v 1
#   strangers 0|1   messages_from_strangers as the full tier applies it
#   known  {H ...}  who is no stranger: a roster item at to, from or both,
#                   or one asked to subscribe to; a 1:1 chat holding a
#                   message of ours
#   gateways {H ...}  a bare domain JID in the roster at to or both (a
#                   transport we are registered with, XEP-0100)
#   device N        this device's OMEMO id, 0 for none
#   rooms {H {nick N occupant_id O} ...}  each room we are in or
#                   subscribed to: our nick and our XEP-0421 occupant id
#   legacy 0|1      muc_legacy_mentions
#
# H is `hint_key` of a bare JID or domain: the first 128 bits of SHA-256,
# never the address itself. A K1 holder can still test an address it
# guesses; it learns no list. With no hints (no full client has closed the
# main tier since this came) everything is told, as before.

package require sha256

proc ::tacky::callinbox::hint_key {s} {
    string range [::sha2::sha256 -hex "tacky-callinbox-hint\n[string tolower $s]"] 0 31
}

# The hints dict from what a full client knows (the header's fields, each
# address list as plain bare JIDs: they are hashed here).
proc ::tacky::callinbox::make_hints {strangers known gateways device rooms legacy} {
    set r [dict create]
    dict for {room me} $rooms {
        dict set r [hint_key [jid norm $room]] [dict create \
            nick [dict getdef $me nick ""] occupant_id [dict getdef $me occupant_id ""]]
    }
    dict create v 1 strangers [expr {$strangers ? 1 : 0}] \
        known [lsort -unique [lmap b $known { hint_key [jid norm $b] }]] \
        gateways [lsort -unique [lmap d $gateways { hint_key [jid norm $d] }]] \
        device [expr {[string is entier -strict $device] ? $device + 0 : 0}] \
        rooms $r legacy [expr {$legacy ? 1 : 0}]
}

proc ::tacky::callinbox::put_hints {callStore jid hints} {
    variable MODULE
    set acc [call_account $callStore $jid]
    if {$acc eq ""} return
    $callStore commit [list [::tacky::core::storage::op_module_put_text $acc $MODULE hints $hints]]
}

# The hints kept for JID's call tier, {} for none or one of another version.
proc ::tacky::callinbox::hints {callStore jid} {
    variable MODULE
    set acc [call_account $callStore $jid]
    if {$acc eq ""} { return {} }
    set h [$callStore module_get_text $acc $MODULE hints]
    if {[catch {dict get $h v} v] || $v ne "1"} { return {} }
    return $h
}

# Whether BARE is a stranger by HINTS (WROTE: bare JIDs this call tier saw
# us write to since). A server or a component never is.
proc ::tacky::callinbox::stranger {hints bare {wrote {}}} {
    set at [string first @ $bare]
    if {$at < 0} { return 0 }
    set bare [jid norm $bare]
    if {$bare in $wrote} { return 0 }
    if {[hint_key $bare] in [dict getdef $hints known {}]} { return 0 }
    set domain [string range $bare [expr {$at + 1}] end]
    if {[hint_key $domain] in [dict getdef $hints gateways {}]} { return 0 }
    return 1
}

# Whether an OMEMO message carries a key for DEVICE: 1 for one that does,
# for any other message, and where DEVICE is 0 (none known).
proc ::tacky::callinbox::keyed_for {stanza device ownJid} {
    if {!$device} { return 1 }
    set enc [xsearch $stanza encrypted -ns eu.siacs.conversations.axolotl -get node]
    if {$enc ne ""} {
        foreach rid [xsearch $enc header key -gather @rid] {
            if {[string is entier -strict $rid] && $rid == $device} { return 1 }
        }
        return 0
    }
    set enc [xsearch $stanza encrypted -ns urn:xmpp:omemo:2 -get node]
    if {$enc ne ""} {
        set own [jid norm [jid bare $ownJid]]
        foreach keys [xsearch $enc header keys] {
            set kj [xsearch $keys -get @jid]
            if {$kj eq "" || ![jid valid $kj] || [jid norm $kj] ne $own} continue
            foreach rid [xsearch $keys key -gather @rid] {
                if {[string is entier -strict $rid] && $rid == $device} { return 1 }
            }
        }
        return 0
    }
    return 1
}

# Whether a room's message (from ROOM/SENDER) names us by ME ({nick N
# occupant_id O}), as message.tcl MentionsMe has a person named: a XEP-0372
# reference or a XEP-0513 mention of our bare JID, our room/nick or our
# occupant id (one with noping is no ping), a XEP-0461 reply to our
# room/nick, and with LEGACY our nick written as a word, caseless. A group
# mention (#channel, a role, an affiliation, a hat) needs the sender's role,
# which the call tier does not know: not counted.
proc ::tacky::callinbox::mentions_us {stanza ownJid room sender me legacy} {
    set nick [dict getdef $me nick ""]
    if {$nick eq "" || $sender eq $nick} { return 0 }
    set occ [dict getdef $me occupant_id ""]
    set myBare [jid norm [jid bare $ownJid]]
    set mine [list $myBare "$room/$nick"]
    set body [xsearch $stanza body -get body]
    set named 0
    set quiet 0
    set ms {}
    catch {set ms [ParseMentions $stanza $body {}]}
    catch {lappend ms {*}[ParseExplicitMentions $stanza $body {} $room]}
    foreach m $ms {
        if {[dict getdef $m kind user] ne "user"} continue
        set hit 0
        set mo [dict getdef $m occupant_id ""]
        set mj [dict getdef $m jid ""]
        if {$mo ne "" && $mo eq $occ} {
            set hit 1
        } elseif {$mj ne "" && [jid valid $mj] && [jid norm [jid bare $mj]] eq $myBare
                && [jid resource $mj] eq ""} {
            set hit 1
        } elseif {[dict get $m uri] ne ""} {
            set who ""
            catch {set who [MentionUriJid [dict get $m uri]]}
            if {$who ne "" && [jid valid $who]} {
                set res [jid resource $who]
                set b [jid norm [jid bare $who]]
                set hit [expr {($res eq "" && $b eq $myBare) || "$b/$res" in $mine}]
            }
        }
        if {!$hit} continue
        if {[dict getdef $m noping 0]} { set quiet 1; continue }
        set named 1
    }
    if {$named} { return 1 }
    if {$quiet} { return 0 }
    set to [xsearch $stanza reply -ns urn:xmpp:reply:0 -get @to]
    if {$to ne "" && [jid valid $to] && [jid norm [jid bare $to]] eq $room
            && [jid resource $to] eq $nick} { return 1 }
    if {$legacy && $body ne ""} {
        set n [string tolower $nick]
        set b [string tolower $body]
        set from 0
        while {[set i [string first $n $b $from]] >= 0} {
            set j [expr {$i + [string length $n]}]
            set before [expr {$i == 0 ? " " : [string index $b $i-1]}]
            set after [expr {$j >= [string length $b] ? " " : [string index $b $j]}]
            if {![string is wordchar $before] && ![string is wordchar $after]} { return 1 }
            set from [expr {$i + 1}]
        }
    }
    return 0
}

# What the call tier tells of a stanza (`notice`'s dict with `mention`
# added), "" for nothing, by HINTS (`hints`; {} tells as `notice` does) and
# WROTE (bare JIDs this call tier saw us write to since it began): nothing
# of a stranger's 1:1, direct invitation or secret chat where the full tier
# drops strangers', nothing of an OMEMO message with no key for this
# device, nothing of our own echo in a room; `mention` 1 for a room's
# message that names us (`mentions_us`). With hints, a room's message that
# comes wrapped (`room_inner`) is told as the room's message it carries.
proc ::tacky::callinbox::tell {stanza ownJid carbon hints {wrote {}}} {
    set n [notice $stanza $ownJid $carbon]
    set forced 0
    if {$n eq "" && $carbon eq "" && [llength $hints]} {
        lassign [room_inner $stanza $hints] inner forced
        if {$inner ne ""} {
            set stanza $inner
            set n [notice $inner $ownJid ""]
        }
    }
    if {$n eq ""} { return "" }
    dict set n mention $forced
    if {![llength $hints]} { return $n }
    set kind [dict get $n kind]
    if {[dict get $n encrypted] && $kind ne "secret"
            && ![keyed_for $stanza [dict getdef $hints device 0] $ownJid]} {
        return ""
    }
    if {![dict getdef $hints strangers 0] && $kind in {chat invite secret}
            && ![string match {*\?join} [dict get $n chat]]
            && [stranger $hints [jid bare [dict get $n chat]] $wrote]} {
        return ""
    }
    if {$kind eq "groupchat"} {
        set room [dict get $n chat]
        set me [dict getdef [dict getdef $hints rooms {}] [hint_key $room] {}]
        if {[llength $me]} {
            if {[dict get $n nick] eq [dict getdef $me nick ""]} { return "" }
            if {!$forced} {
                dict set n mention [mentions_us $stanza $ownJid $room [dict get $n nick] \
                    $me [dict getdef $hints legacy 0]]
            }
        }
    }
    return $n
}

# A room's message the call tier gets wrapped, as {MESSAGE MENTION}, {"" 0}
# for none: the call tier is in no room (the full client's rooms are left
# as the main tier closes), so a room's traffic comes only as a XEP-0452
# mention notification (a room forwarding a message that names us, to an
# affiliated user not in it: MENTION 1) or as a MUC/Sub event of the
# messages node from a room the hints name (one we are subscribed to).
proc ::tacky::callinbox::room_inner {stanza hints} {
    set m ""
    catch {set m [::tacky::mucmention::parse $stanza]}
    if {$m ne ""} { return [list [dict get $m message] 1] }
    if {[xsearch $stanza -get @type] ni {"" normal}} { return {"" 0} }
    set from [xsearch $stanza -get @from]
    if {$from eq "" || ![jid valid $from] || [jid resource $from] ne ""} { return {"" 0} }
    set room [jid norm $from]
    if {![dict exists [dict getdef $hints rooms {}] [hint_key $room]]} { return {"" 0} }
    foreach event [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event] {
        foreach items [xsearch $event items] {
            if {[xsearch $items -get @node] ne "urn:xmpp:mucsub:nodes:messages"} continue
            foreach msg [xsearch $items item message] {
                set f [xsearch $msg -get @from]
                if {[xsearch $msg -get @type] ne "groupchat" || $f eq "" || ![jid valid $f]
                        || [jid norm [jid bare $f]] ne $room || [jid resource $f] eq ""} continue
                return [list $msg 0]
            }
        }
    }
    return {"" 0}
}

# The chats a stanza says the person read or wrote in on another device of
# theirs, from the stanza as the chain sees it (a carbon unwrapped; CARBON
# its kind), for notify <SealedRead>: a host that told of sealed messages
# (notify <Sealed>) withdraws that chat's notice, as a full client's
# message <OwnRead> withdraws one. The call tier cannot move the read
# watermark (it is in the shut main tier, and so is the message the read
# names), only say that the person was there. A list of bare JIDs, often
# empty:
#
# - a copy of our own send (a `sent` carbon) to a chat, with a body, an
#   OMEMO 0.3 payload, an OMEMO 2 payload sent to be stored (a <store/>
#   hint beside it, as every message of ours and Conversations' has) or a
#   XEP-0333 <displayed/> marker: its `to`, bare (a room's private message
#   names the room, as notify <Sealed> does). An OMEMO 2 envelope with no
#   body and no <store/> beside it is a signal sealed inside it (XEP-0420):
#   a receipt or a <received/> marker the other device sends by itself the
#   moment a message lands (message.tcl AutoReceipt), a chat state -- none
#   of them says the person read anything, and taking one for a read
#   withdrew a phone's notice 70 ms after the message came (the owner's
#   phone, 2026-12-22). A real read there comes as the XEP-0490 position
#   that device publishes with it;
# - a XEP-0490 read position of ours (a PEP event of
#   urn:xmpp:mds:displayed:0 from our own account): the chats its items
#   name, rooms included.
#
# Never a receipt, a chat state, a room's echo (whose nick the call tier
# does not know) or a message from anyone else.
proc ::tacky::callinbox::read_by_us {stanza ownJid carbon} {
    set own [jid norm [jid bare $ownJid]]
    if {$carbon eq "sent"} {
        set type [xsearch $stanza -get @type]
        if {$type ni {chat normal ""}} { return {} }
        set to [xsearch $stanza -get @to]
        if {$to eq "" || ![jid valid $to]} { return {} }
        set chat [jid norm [jid bare $to]]
        if {$chat eq $own} { return {} }
        set wrote [expr {[string trim [xsearch $stanza body -get body]] ne ""}]
        set stored [expr {[xsearch $stanza store -ns urn:xmpp:hints -get node] ne ""}]
        foreach {ns sealed} {eu.siacs.conversations.axolotl 0 urn:xmpp:omemo:2 1} {
            set enc [xsearch $stanza encrypted -ns $ns -get node]
            if {$enc eq "" || [xsearch $enc payload -get node] eq ""} continue
            if {!$sealed || $stored} { set wrote 1 }
        }
        set read [expr {[xsearch $stanza displayed -ns urn:xmpp:chat-markers:0 -get node] ne ""}]
        return [expr {$wrote || $read ? [list $chat] : {}}]
    }
    set chats {}
    dict for {key point} [event_read_points $stanza $ownJid $carbon] {
        set chat [dict get $point chat]
        if {$chat ni $chats} { lappend chats $chat }
    }
    return $chats
}

# The XEP-0490 read points a PEP event from our own account carries (CARBON
# its kind: none for a carbon), as read_points gives them.
proc ::tacky::callinbox::event_read_points {stanza ownJid carbon} {
    if {$carbon ne ""} { return {} }
    set own [jid norm [jid bare $ownJid]]
    set from [xsearch $stanza -get @from]
    if {$from ne "" && (![jid valid $from] || [jid norm $from] ne $own)} { return {} }
    set items {}
    foreach event [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event] {
        foreach node [xsearch $event items] {
            if {[xsearch $node -get @node] ne "urn:xmpp:mds:displayed:0"} continue
            lappend items {*}[xsearch $node item]
        }
    }
    read_points $items $ownJid
}

# The read points ITEMS of the urn:xmpp:mds:displayed:0 node name, an event's
# or the node's own answer: a dict from the item's JID (prepared, a room
# private chat's resource kept) to {chat C sid S}, C the bare JID a host
# names the chat by (a room's private chat names the room, as notify
# <Sealed> does), S the stanza-id it holds, "" when it holds none. Never our
# own account's item.
proc ::tacky::callinbox::read_points {items ownJid} {
    set own [jid norm [jid bare $ownJid]]
    set out [dict create]
    foreach item $items {
        set id [xsearch $item -get @id]
        if {$id eq "" || ![jid valid $id]} continue
        set chat [jid norm [jid bare $id]]
        if {$chat eq $own} continue
        set sid [lindex [xsearch $item displayed -ns urn:xmpp:mds:displayed:0 \
            stanza-id -ns urn:xmpp:sid:0 -gather @id] 0]
        dict set out [jid norm $id] [dict create chat $chat sid $sid]
    }
    return $out
}
