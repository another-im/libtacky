# callinbox.tcl - the call tier's sealed inbox (the two-tier store,
# modules/storage.tcl's header; the user's ruling of 2026-10-25 that the
# main tier closes whenever the device locks).
#
# While storage is in `call` an account's client is a call-tier one
# (client.tcl, CALL_MODULES): it signs in, rings calls, and has nowhere to
# file anything else -- the account's <jid>.aps, its history, roster and
# OMEMO sessions, is shut. Until 2026-10-25 it acked every message calls did
# not take and dropped it, for MAM to bring back once the person opened the
# main tier; what the server's archive does not keep (receipts and markers
# on a server that archives bodies only, everything on one without MAM) was
# lost. A host that closes the main tier at every screen lock keeps the call
# tier up for hours, so that is no longer a corner.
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
#   is filed when it came. The batch's .aps writes commit with a high-water
#   mark of the rows done (callinbox/done in the .aps) before the rows are
#   deleted from accounts.db, so a crash between the two re-reads nothing:
#   rows at or below the mark are only deleted.
# - `seq` is the arrival time in microseconds, never below the last one
#   written (callinbox/seq in accounts.db), so the order holds across
#   processes and a clock that steps back.
#
# Where nothing is sealed and today's ack-and-drop stays (counted and
# logged as before, client.tcl): an account with no public key in
# accounts.db (no full client has run since this code came), and an inbox
# past MAX_ROWS rows or MAX_BYTES bytes, which a call tier left up for weeks
# on a busy account could reach.

package require tacky::crypto

namespace eval ::tacky::callinbox {
    variable MODULE callinbox
    # box_seal's label: what the envelope is for, bound into its key.
    variable LABEL tacky-callinbox-v1
    variable MAX_ROWS 50000
    variable MAX_BYTES [expr {64 * 1024 * 1024}]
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
# this returns. Returns "" when it was, else why not: `nokey` (no public key
# yet), `full` (past the caps), `noaccount`. A failed write raises: the
# caller acks nothing.
proc ::tacky::callinbox::seal {callStore jid stanza arrivalUs} {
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
        [::tacky::core::storage::op_module_put_text $acc $MODULE seq $seq]]
    # Settled at once should the store ever be held: the row is the ack's.
    if {[$callStore holding]} { $callStore settle }
    dict set Known [list $callStore $acc] [dict create \
        rows [expr {[dict get $c rows] + 1}] \
        bytes [expr {[dict get $c bytes] + [string length $env]}] seq $seq]
    return ""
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

# The stanza with a <delay/> of AT (microseconds) from DOMAIN, first of its
# delays, unless it carries one from DOMAIN or OWNBARE already (the server's,
# on an offline or resumed copy). A delay anyone else wrote (a peer's, a
# bridge's backfill) is no reason to leave ours out: the replay would file
# that message at "now", as live, and close the offline window under every
# later row (AUDIT 2026-10-25 #6).
proc ::tacky::callinbox::stamped {stanza at domain {ownBare ""}} {
    set ours [list [string tolower $domain]]
    if {$ownBare ne ""} { lappend ours [jid norm [jid bare $ownBare]] }
    foreach d [xsearch $stanza delay -ns urn:xmpp:delay] {
        set by [xsearch $d -get @from]
        if {$by ne "" && [jid valid $by] && [jid norm [jid bare $by]] in $ours} { return $stanza }
    }
    set secs [expr {$at / 1000000}]
    set frac [format %06d [expr {$at % 1000000}]]
    set stamp "[clock format $secs -format %Y-%m-%dT%H:%M:%S -gmt 1].${frac}Z"
    dict set stanza children [linsert [dict get $stanza children] 0 \
        [j delay -ns urn:xmpp:delay -from $domain -stamp $stamp]]
    return $stanza
}

# What a person would be told of a sealed message, from the stanza as the
# chain sees it (a carbon unwrapped; CARBON its kind): "" for nothing, else
# a dict {chat nick kind encrypted silent} for notify <Sealed>. A message with a
# body, an OMEMO payload or an OTR body from someone else: a 1:1 (`chat`),
# a room's private message (`pm`, the room's bare JID and the nick), a
# room's message (`groupchat`). Never a copy of our own send, a receipt, a
# marker, a chat state, a pubsub event, an error or a headline.
proc ::tacky::callinbox::notice {stanza ownJid carbon} {
    if {$carbon eq "sent"} { return "" }
    set type [xsearch $stanza -get @type]
    if {$type in {error headline}} { return "" }
    set from [xsearch $stanza -get @from]
    if {$from eq "" || ![jid valid $from]} { return "" }
    if {[jid norm [jid bare $from]] eq [jid norm [jid bare $ownJid]]} { return "" }
    set body [xsearch $stanza body -get body]
    set encrypted 0
    foreach ns {eu.siacs.conversations.axolotl urn:xmpp:omemo:2} {
        set enc [xsearch $stanza encrypted -ns $ns -get node]
        if {$enc ne "" && [xsearch $enc payload -get node] ne ""} { set encrypted 1 }
    }
    if {[string match ?OTR* $body]} { set encrypted 1 }
    if {!$encrypted && [string trim $body] eq ""} { return "" }
    set bare [jid norm [jid bare $from]]
    set res [jid resource $from]
    # Sent quietly (docs/protocol/silent-0.md): the marker beside everything,
    # never inside the encryption.
    set silent [expr {[xsearch $stanza silent -ns urn:tacky:silent:0 -get node] ne ""
        || [xsearch $stanza no-notify -ns urn:xmpp:hints -get node] ne ""}]
    if {$type eq "groupchat"} {
        return [dict create chat $bare nick $res kind groupchat encrypted $encrypted silent $silent]
    }
    if {$res ne "" && [xsearch $stanza x -ns http://jabber.org/protocol/muc#user -get node] ne ""} {
        return [dict create chat $bare nick $res kind pm encrypted $encrypted silent $silent]
    }
    dict create chat $bare nick "" kind chat encrypted $encrypted silent $silent
}
