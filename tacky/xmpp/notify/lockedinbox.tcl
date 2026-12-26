# lockedinbox.tcl - the call tier's sealed inbox (the two-tier store,
# store/storage.tcl's header; the main tier closes whenever the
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
#   sealed: a full client writes it as it changes and as the main tier
#   closes (client.tcl CallCursorNext), a call-tier client moves it on with
#   each page it seals, in the same commit. With no cursor yet (no full
#   client has run since this came) nothing is walked, and MAM brings it
#   after the unlock as before.
# - Beside the rows lie the cursor, the hints of the shut main tier and
#   the record of what was told ("What the call tier is told" below), all
#   under K1. They hold: one archive id and its stamp; an entry for each
#   contact, transport and room and for each message lately told of; the
#   stranger rules' and muc_legacy_mentions' settings and this device's
#   OMEMO id; and, only while muc_legacy_mentions is on, our nick in each
#   room as it is written. No word of a message is kept there, and an
#   address, an occupant id or a message id only as a short keyed hash
#   ("never the address itself", below).
#
# - A call the stranger rule turned away while the call tier could not know
#   everything the account knows (client.tcl CallersSure) is kept too, a
#   `c:` row sealed as the messages are (`keep_call`), beside the inbox and
#   not counted in its caps: the unlock judges it by its own rule.
#
# Where nothing is sealed the message is acked and dropped (counted and
# logged, client.tcl): an account with no public key in accounts.db (no
# full client of it has run yet), and an inbox
# past MAX_ROWS rows or MAX_BYTES bytes, which a call tier left up for weeks
# on a busy account could reach. What such a message says of whom the account
# knows is still taken into the hints (client.tcl CallInboxKeep), and with a
# full inbox the host is still told of it: a notice needs no row. The walk
# then reads and tells its pages too and keeps none, `walked` beside the
# cursor saying how far, so that the next one does not begin with them again.
#
# Who may fill it: what comes from somebody the account does not know by the
# hints (`outsider`), whatever it is, has a share of the inbox alone,
# STRANGERS_ROWS and STRANGERS_BYTES, and one sender of them STRANGER_ROWS and
# STRANGER_BYTES of it, so one who floods leaves room for the first message of
# another. Past it his are dropped as in a full inbox, and a walked page is
# sealed without them. `s:<hash>` counts one's, {ROWS BYTES}; they go as the
# inbox is emptied. Without hints nobody is told apart.

package require tacky::crypto

namespace eval ::tacky::callinbox {
    variable MODULE callinbox
    # box_seal's label: what the envelope is for, bound into its key.
    variable LABEL tacky-callinbox-v1
    variable MAX_ROWS 50000
    variable MAX_BYTES [expr {64 * 1024 * 1024}]
    # The share of all strangers together, and of one of them.
    variable STRANGERS_ROWS 10000
    variable STRANGERS_BYTES [expr {16 * 1024 * 1024}]
    variable STRANGER_ROWS 200
    variable STRANGER_BYTES [expr {1024 * 1024}]
    # The callers whose turned-away call is kept (`keep_call`), at most.
    variable CALLS_MAX 100
    # How far into a body `mentions_us` looks for our nick.
    variable NICK_SCAN 16384
    # The element a sealed page of the account archive is kept in
    # (CallInboxWalk), the archive's <result/>s as they came, in order.
    variable PAGE_NS https://ns.another.im/callinbox/0
    # What `seal` knows of each accounts.db inbox: callStore,jid -> {rows
    # bytes seq srows sbytes} (the last two the strangers'), read from the
    # file once per process and kept up to date by `seal` and `remove`.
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
    catch {set acc [call_account $cs [$client AccountKey]]}
    if {$acc eq ""} { return {} }
    list $cs $acc
}

# Make the account's pair if it has none, and write the public half to
# accounts.db where it differs. CLIENT is a full client (its store the
# account's .aps). Returns the public key, or "" when there is no accounts.db
# row to write it to.
proc ::tacky::callinbox::ensure_key {client callStore} {
    variable MODULE
    set acc [call_account $callStore [$client AccountKey]]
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
        set srows 0
        set sbytes 0
        foreach {key value} [$callStore module_prefix $acc $MODULE s:] {
            lassign [Tally $value] n b
            incr srows $n
            incr sbytes $b
        }
        dict set Known $k [dict create rows $rows bytes [expr {wide($bytes)}] seq $seq \
            srows $srows sbytes $sbytes]
    }
    dict get $Known $k
}

# A stanza sealed into the account's inbox in accounts.db, committed when
# this returns, with EXTRA (more ops of accounts.db's, the walk's cursor) in
# the same commit. FROM, {HASH {ROWS BYTES} ...}, is what of it is strangers'
# (`outsider`), BYTES "" for all of the row. Returns "" when it was, else why
# not: `nokey` (no public key yet), `full` (past the caps), `noaccount`. A
# failed write raises: the caller acks nothing.
proc ::tacky::callinbox::seal {callStore jid stanza arrivalUs {extra {}} {from {}}} {
    variable MODULE
    variable LABEL
    variable Known
    set why [refuses $callStore $jid]
    if {$why ne ""} { return $why }
    set acc [call_account $callStore $jid]
    set pub [$callStore module_get $acc $MODULE pub]
    set c [Counters $callStore $acc]
    # The stream's stanzas are jabber:client; one built here (a test's)
    # may name none, which the writer and the parser both need.
    if {[dict getdef $stanza ns ""] eq ""} { dict set stanza ns jabber:client }
    set plain [encoding convertto utf-8 "v1\n$arrivalUs\n[::tacky::core::xml::write $stanza]"]
    set env [::tacky::crypto::box_seal $LABEL $pub $plain]
    set seq [expr {max(wide($arrivalUs), [dict get $c seq] + 1)}]
    set key [format q:%020lld $seq]
    set srows [dict get $c srows]
    set sbytes [dict get $c sbytes]
    dict for {who tally} $from {
        lassign $tally n b
        if {$b eq ""} { set b [string length $env] }
        incr srows $n
        incr sbytes $b
        lassign [Tally [$callStore module_get_text $acc $MODULE s:$who]] n0 b0
        lappend extra [::tacky::core::storage::op_module_put_text $acc $MODULE s:$who \
            [list [expr {$n0 + $n}] [expr {$b0 + $b}]]]
    }
    $callStore commit [list \
        [::tacky::core::storage::op_module_put $acc $MODULE $key $env] \
        [::tacky::core::storage::op_module_put_text $acc $MODULE seq $seq] \
        {*}$extra]
    # Settled at once should the store ever be held: the row is the ack's.
    if {[$callStore holding]} { $callStore settle }
    dict set Known [list $callStore $acc] [dict create \
        rows [expr {[dict get $c rows] + 1}] \
        bytes [expr {[dict get $c bytes] + [string length $env]}] seq $seq \
        srows $srows sbytes $sbytes]
    return ""
}

# A tally as kept, {ROWS BYTES}.
proc ::tacky::callinbox::Tally {value} {
    lassign $value n b
    if {![string is entier -strict $n] || ![string is entier -strict $b]} { return {0 0} }
    list $n $b
}

# The hash of who sent STANZA (as `notice` sees it) where the account does not
# know him by HINTS, "" where it does, it is our own or a carbon, or nobody can
# be told apart (no hints, or a sender that may be a room of ours).
proc ::tacky::callinbox::outsider {stanza ownJid carbon hints} {
    if {$carbon ne "" || ![llength $hints] || [dict getdef $hints anyroom 0]} { return "" }
    set from [xsearch $stanza -get @from]
    if {$from eq "" || ![jid valid $from]} { return "" }
    set bare [jid norm [jid bare $from]]
    if {$bare eq [jid norm [jid bare $ownJid]] || ![stranger $hints $bare $ownJid]} { return "" }
    hint_key [dict getdef $hints salt ""] $bare
}

# Whether the stranger WHO has his share used up, HERE ({HASH {ROWS BYTES}
# ...}) counted in, which is not kept yet.
proc ::tacky::callinbox::StrangerPast {callStore acc who {here {}}} {
    variable MODULE
    variable STRANGERS_ROWS
    variable STRANGERS_BYTES
    variable STRANGER_ROWS
    variable STRANGER_BYTES
    set c [Counters $callStore $acc]
    set rows [dict get $c srows]
    set bytes [dict get $c sbytes]
    dict for {_ tally} $here {
        incr rows [lindex $tally 0]
        incr bytes [lindex $tally 1]
    }
    lassign [Tally [$callStore module_get_text $acc $MODULE s:$who]] n b
    lassign [dict getdef $here $who {0 0}] hn hb
    expr {$rows >= $STRANGERS_ROWS || $bytes >= $STRANGERS_BYTES
        || $n + $hn >= $STRANGER_ROWS || $b + $hb >= $STRANGER_BYTES}
}

# RESULTS, an archive page's, without what strangers sent past their share:
# {RESULTS FROM}, FROM as `seal` takes it.
proc ::tacky::callinbox::within_share {callStore jid results ownJid hints} {
    set acc [call_account $callStore $jid]
    set from {}
    if {$acc eq ""} { return [list $results $from] }
    set kept [lmap r $results {
        set msg [lindex [xsearch $r forwarded -ns urn:xmpp:forward:0 message] 0]
        set who [if {$msg ne ""} { outsider $msg $ownJid "" $hints }]
        if {$who ne ""} {
            if {[StrangerPast $callStore $acc $who $from]} continue
            lassign [dict getdef $from $who {0 0}] n b
            dict set from $who [list [incr n] [incr b [string length [::tacky::core::xml::write $r]]]]
        }
        set r
    }]
    list $kept $from
}

# Why `seal` would not keep a stanza of JID's now, "" where it would: asked
# before the host is told of one. With WHO, a stranger's hash (`outsider`),
# also `strangers`: his share is used up.
proc ::tacky::callinbox::refuses {callStore jid {who ""}} {
    variable MODULE
    variable MAX_ROWS
    variable MAX_BYTES
    set acc [call_account $callStore $jid]
    if {$acc eq ""} { return noaccount }
    if {[string length [$callStore module_get $acc $MODULE pub]] != 32} { return nokey }
    set c [Counters $callStore $acc]
    if {[dict get $c rows] >= $MAX_ROWS || [dict get $c bytes] >= $MAX_BYTES} { return full }
    if {$who ne "" && [StrangerPast $callStore $acc $who]} { return strangers }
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
# message had none) and the stamp in microseconds ("" when none is kept). KEY
# `walked`: how far a walk told what a full inbox did not keep.
proc ::tacky::callinbox::cursor {callStore jid {key cursor}} {
    variable MODULE
    set acc [call_account $callStore $jid]
    if {$acc eq ""} { return [list "" ""] }
    set v [$callStore module_get_text $acc $MODULE $key]
    if {[llength $v] != 2} { return [list "" ""] }
    lassign $v id ts
    if {$ts ne "" && ![string is wide -strict $ts]} { set ts "" }
    list $id $ts
}

# The op that writes the cursor, for a commit of the caller's; "" when the
# account has no row.
proc ::tacky::callinbox::cursor_op {callStore jid id ts {key cursor}} {
    variable MODULE
    set acc [call_account $callStore $jid]
    if {$acc eq ""} { return "" }
    ::tacky::core::storage::op_module_put_text $acc $MODULE $key [list $id $ts]
}

# Whether a full client writes ID and TS, the newest message it filed, for
# the cursor (client.tcl CallCursorNext): never one older than the cursor
# kept, since a call-tier client may have sealed past it meanwhile, and
# nothing when it has neither an id nor a stamp.
proc ::tacky::callinbox::newer_cursor {callStore jid id ts} {
    if {$id eq "" && $ts eq ""} { return 0 }
    set was [cursor $callStore $jid]
    set kept [lindex $was 1]
    expr {!($kept ne "" && $ts ne "" && $ts < $kept) && $was ne [list $id $ts]}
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

# A call from BARE turned away with a doubt (the header), kept for the
# unlock: SID, whether it was a VIDEO call, when it came (AT, microseconds).
# One a caller, the last; a new caller past CALLS_MAX is not kept. Its key
# has hashes of the caller (short, as in the hints) and of the sid, so that
# `drop_call` finds it. Returns 1 when it was kept.
proc ::tacky::callinbox::keep_call {callStore jid salt bare sid video at} {
    variable MODULE
    variable LABEL
    variable CALLS_MAX
    set acc [call_account $callStore $jid]
    if {$acc eq ""} { return 0 }
    set pub [$callStore module_get $acc $MODULE pub]
    if {[string length $pub] != 32} { return 0 }
    set caller c:[hint_key $salt [jid norm $bare]]:
    set old {}
    set others 0
    foreach k [CallKeys $callStore $acc] {
        if {[string first $caller $k] == 0} { lappend old $k } else { incr others }
    }
    if {$others >= $CALLS_MAX} { return 0 }
    set call [dict create body {} tail {} children {} ns $::tacky::callinbox::PAGE_NS \
        attrs [dict create jid [jid norm $bare] sid $sid video $video] tag call]
    set plain [encoding convertto utf-8 "v1\n$at\n[::tacky::core::xml::write $call]"]
    $callStore commit [list \
        {*}[lmap k $old { ::tacky::core::storage::op_module_delete $acc $MODULE $k }] \
        [::tacky::core::storage::op_module_put $acc $MODULE $caller[KeyedHash $salt call $sid 8] \
            [::tacky::crypto::box_seal $LABEL $pub $plain]]]
    return 1
}

proc ::tacky::callinbox::CallKeys {callStore acc} {
    variable MODULE
    [$callStore db] eval {
        SELECT key FROM module_state
        WHERE account_id = $acc AND module = $MODULE AND substr(key, 1, 2) = 'c:'
    }
}

# The call SID is kept no more: it rang after all, or another device of
# ours answered it.
proc ::tacky::callinbox::drop_call {callStore jid salt sid} {
    variable MODULE
    set acc [call_account $callStore $jid]
    if {$acc eq ""} return
    set h [KeyedHash $salt call $sid 8]
    set ops [lmap k [CallKeys $callStore $acc] {
        if {[lindex [split $k :] 2] ne $h} continue
        ::tacky::core::storage::op_module_delete $acc $MODULE $k
    }]
    if {[llength $ops]} { $callStore commit $ops }
}

# The kept calls, as `rows` gives the messages: {key envelope ...}.
proc ::tacky::callinbox::calls {callStore jid} {
    variable MODULE
    set acc [call_account $callStore $jid]
    if {$acc eq ""} { return {} }
    [$callStore db] eval {
        SELECT key, value FROM module_state
        WHERE account_id = $acc AND module = $MODULE AND substr(key, 1, 2) = 'c:'
    }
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
    # Emptied: every stranger has his share again.
    set tallies [dict keys [$callStore module_prefix $acc $MODULE s:]]
    if {[llength $tallies] && [count $callStore $jid] == 0} {
        $callStore commit [lmap k $tallies { ::tacky::core::storage::op_module_delete $acc $MODULE $k }]
        dict unset Known [list $callStore $acc]
    }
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
    set own [if {$ownBare ne ""} {jid norm [jid bare $ownBare]}]
    set from [xsearch $stanza -get @from]
    set fromOwn [expr {$own ne "" && [jid valid $from] && [jid norm [jid bare $from]] eq $own}]
    set kept {}
    foreach c [dict get $stanza children] {
        if {[dict get $c tag] eq "delay" && [dict getdef $c attrs xmlns ""] in {"" urn:xmpp:delay}} {
            set by [dict getdef [dict get $c attrs] from ""]
            set byBare [if {$by ne "" && [jid valid $by]} {jid norm [jid bare $by]}]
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
# the address -- a gateway's contact by its number (since 1.5.0). `file`,
# of a clear message alone: its first file's -file_kind and -file_duration
# (attachments.tcl notice_file), absent for none.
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
    # Sent quietly (docs/protocol/hints-0.md, silent.tcl IsSilent): the
    # marker beside everything, never inside the encryption.
    set silent [IsSilent $stanza]
    # The message's ids, as notify <Notify> names them (a host that also
    # shows pushes tells of one message once): its origin-id or id, and the
    # <stanza-id/> of the archive it is in, our account's or the room's.
    set id [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id]
    if {$id eq ""} { set id [xsearch $stanza -get @id] }
    set archive [if {$type eq "groupchat"} {string cat $bare} else {jid norm [jid bare $ownJid]}]
    set serverId ""
    foreach sid [xsearch $stanza stanza-id -ns urn:xmpp:sid:0] {
        set by [xsearch $sid -get @by]
        if {$by ne "" && [jid valid $by] && [jid norm [jid bare $by]] eq $archive} {
            set serverId [xsearch $sid -get @id]
            break
        }
    }
    set ids [list id $id server_id $serverId]
    # What kind of file a clear message brings, as notify <Notify> says it
    # (since 1.5.0): never of an encrypted one, whatever stands beside the
    # ciphertext, nor of a spoiler's.
    if {!$encrypted && !$invite && !$direct
            && [xsearch $stanza spoiler -ns urn:xmpp:spoiler:0 -get node] eq ""} {
        set file [notice_file [ExtractAttachments $stanza $body]]
        if {[llength $file]} { lappend ids file $file }
    }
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

# -- What the call tier is told of the shut main tier (since 1.5.0) --------
#
# A notice from `notice` alone is told of messages the full tier then drops
# or never alerts for: a stranger's 1:1 where messages_from_strangers is
# off, a room's OMEMO message not keyed for this device (filed as one of the
# day's unreadable run, no alert), and it cannot tell a room's message that
# names us from the rest, so a host dropped every room notice (the push
# review of 2026-12-22, M7 and M13). A full client therefore leaves its
# call tier a few hints, as they change and as the main tier closes
# (client.tcl CallKeepSoon, CallInboxHints), in accounts.db beside the cursor, under the device key
# (K1) as the host's own mute lists are. One process at a time has a
# profile: a locked one beside an open one is not provided for, and each
# would write the hints and the record of what was told whole over the
# other's. The hints:
#
#   v 2
#   salt S          the hashes' key, random, the account's own
#   strangers 0|1   messages_from_strangers as the full tier applies it; 1
#                   too where who passes the rule could not be read
#   calls 0|1       calls_from_strangers in the same way, for the ring
#                   (`stranger_caller`); left out by 1.5.0-beta1, which
#                   had no such rule here: everyone rings then
#   known  {H ...}  who is no stranger: a roster item at to, from or both,
#                   or one asked to subscribe to; a 1:1 chat holding a
#                   message of ours. The call tier adds whom it sees us
#                   write to from another device and whom a roster push
#                   admits (`admit`), so the next call-tier client knows
#                   them too
#   gateways {H ...}  a bare domain JID in the roster at to or both (a
#                   transport we are registered with, XEP-0100); their
#                   users are no strangers, but a mail gateway's (`sealed`)
#   domains {H ...}  the bare domains that are no strangers (issue #141):
#                   message.tcl KnownDomains, our own domain and its
#                   subdomains needing no entry. Left out where they were
#                   never known (message.tcl DomainsTold) or could not be
#                   read: every sender without a node passes then
#   device N        this device's OMEMO id, 0 for none
#   rooms {H {me M occupant O nick N} ...}  each room we know (in it,
#                   bookmarked or subscribed to): the hashes of our nick
#                   and of our XEP-0421 occupant id in it, "" where not
#                   known, and with legacy 1 our nick itself. The call
#                   tier adds the rooms our other devices bookmark
#                   (`bookmarked`, `admit_rooms`)
#   anyroom 0|1     1 where the rooms could not be read, or the bookmarks
#                   never were (a new account): any may be ours
#   legacy 0|1      muc_legacy_mentions
#
# H is `hint_key` of a bare JID or domain, a keyed hash cut to 24 bits,
# never the address itself. Several addresses may share an entry, and
# a match by chance tells of one message too many, never of one too few.
# Our nick and occupant id are `me_key`, 40 bits, so that another
# occupant's message is not taken for our own echo. With
# no hints (no full client has closed the main tier since this came)
# everything is told, as before.

proc ::tacky::callinbox::KeyedHash {salt what s digits} {
    binary encode hex [string range [::tacky::crypto::hmac sha-256 \
        [encoding convertto utf-8 "tacky-callinbox-hint$salt"] \
        [encoding convertto utf-8 "$what\n$s"]] 0 [expr {$digits / 2 - 1}]]
}

proc ::tacky::callinbox::hint_key {salt s} {
    KeyedHash $salt address [string tolower $s] 6
}

# WHAT is `nick` or `occupant`, ROOM the room's bare JID (prepared). A nick
# is compared as written (XEP-0045 nicks are case-sensitive).
proc ::tacky::callinbox::me_key {salt what room value} {
    if {$value eq ""} { return "" }
    KeyedHash $salt $what "$room\n$value" 10
}

# The hints dict from what a full client knows (the header's fields, each
# address list as plain bare JIDs: they are hashed here), ROOMS a dict of
# room -> {nick N occupant_id O}. SALT "" makes a new one. DOMAINS "-" is
# not known. A source with a value that cannot be read (no JID, no list)
# counts as not known, by itself: it opens the door it guards and takes no
# other with it.
proc ::tacky::callinbox::make_hints {strangers known gateways device rooms legacy {salt ""} {anyroom 0} {domains -} {calls -} {sealed -}} {
    if {$salt eq ""} { set salt [binary encode hex [::tacky::crypto::random 16]] }
    set legacy [expr {$legacy ? 1 : 0}]
    set r [dict create]
    if {[catch {
        dict for {room me} $rooms {
            dict set r [hint_key $salt [jid norm $room]] [RoomEntry $salt $legacy $room $me]
        }
    } err]} {
        jlog warn "call inbox: the rooms hint not made, any room may be ours: $err"
        set anyroom 1
    }
    # SEALED: the domains whose users' calls are not the stream's to bring
    # (sealed_caller), "-" where nobody said.
    set h(sealed) {}
    if {$sealed ne "-" && [catch {lsort -unique [lmap j $sealed { hint_key $salt [jid norm $j] }]} h(sealed)]} {
        jlog warn "call inbox: the sealed domains' hint not made: $h(sealed)"
        set h(sealed) {}
    }
    foreach field {known gateways domains} {
        set h($field) {}
        if {[set $field] eq "-"} continue
        if {![catch {lsort -unique [lmap j [set $field] { hint_key $salt [jid norm $j] }]} v]} {
            set h($field) $v
            continue
        }
        jlog warn "call inbox: the $field hint not made, told as without it: $v"
        if {$field eq "domains"} { set domains - } else { set strangers 1; set calls 1 }
    }
    dict create v 2 salt $salt strangers [expr {$strangers ? 1 : 0}] \
        known $h(known) gateways $h(gateways) \
        device [expr {[::tacky::xmpp::isint $device] ? $device + 0 : 0}] \
        rooms $r anyroom [expr {$anyroom ? 1 : 0}] legacy $legacy \
        {*}[if {$domains ne "-"} { list domains $h(domains) }] \
        {*}[if {$calls ne "-"} { list calls [expr {$calls ? 1 : 0}] }] \
        {*}[if {[llength $h(sealed)]} { list sealed $h(sealed) }]
}

# A rooms entry of the hints for ROOM, ME {nick N occupant_id O}.
proc ::tacky::callinbox::RoomEntry {salt legacy room me} {
    set room [jid norm $room]
    set nick [dict getdef $me nick ""]
    dict create me [me_key $salt nick $room $nick] \
        occupant [me_key $salt occupant $room [dict getdef $me occupant_id ""]] \
        nick [if {$legacy} {string cat $nick}]
}

# HINTS with ROOMS (a dict of room -> nick, "" for none) ours too; what they
# have of a room already stays.
proc ::tacky::callinbox::admit_rooms {hints rooms} {
    if {![llength $hints]} { return $hints }
    set salt [dict get $hints salt]
    dict for {room nick} $rooms {
        set h [hint_key $salt [jid norm $room]]
        if {[dict getdef $hints rooms $h me ""] ne ""} continue
        set entry [RoomEntry $salt [dict get $hints legacy] $room [dict create nick $nick]]
        dict set entry occupant [dict getdef $hints rooms $h occupant ""]
        dict set hints rooms $h $entry
        set hints [admit $hints {} {} [list [jid domain $room]]]
    }
    return $hints
}

# The rooms STANZA says another device of ours bookmarked, a dict of room ->
# nick: a PEP event of urn:xmpp:bookmarks:1 (XEP-0402) from our own bare
# JID (CARBON its kind: none for a carbon). Anyone else's names none. A
# bookmark taken back leaves the room known until the unlock.
proc ::tacky::callinbox::bookmarked {stanza ownJid carbon} {
    set out [dict create]
    if {$carbon ne ""} { return $out }
    set from [xsearch $stanza -get @from]
    if {$from ne "" && (![jid valid $from]
            || [jid norm $from] ne [jid norm [jid bare $ownJid]])} { return $out }
    foreach event [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event] {
        foreach node [xsearch $event items] {
            if {[xsearch $node -get @node] ne "urn:xmpp:bookmarks:1"} continue
            foreach item [xsearch $node item] {
                set room [xsearch $item -get @id]
                if {![jid valid $room] || [jid resource $room] ne ""} continue
                dict set out [jid norm $room] [xsearch $item conference nick -get body]
            }
        }
    }
    return $out
}

# HINTS, just made, with what the earlier ones OLD (of the same salt) still
# say: our nick and occupant id in a room where the new have none (the main
# tier was open too shortly to join it), and, with UNFILED (the call tier's
# rows not filed yet: no full client came online), whom the call tier
# admitted, whose rows the store does not have.
proc ::tacky::callinbox::carry_hints {hints old unfiled} {
    if {![llength $old] || [dict get $old salt] ne [dict get $hints salt]} { return $hints }
    dict for {h me} [dict get $hints rooms] {
        foreach f {me occupant nick} {
            if {$f eq "nick" && ![dict get $hints legacy]} continue
            if {[dict get $me $f] eq "" && [dict exists $old rooms $h $f]} {
                dict set hints rooms $h $f [dict get $old rooms $h $f]
            }
        }
    }
    if {$unfiled} {
        foreach f {known gateways domains} {
            if {![dict exists $hints $f] || ![dict exists $old $f]} continue
            dict set hints $f [lsort -unique [concat [dict get $hints $f] [dict get $old $f]]]
        }
        dict set hints rooms [dict merge [dict get $old rooms] [dict get $hints rooms]]
    }
    return $hints
}

proc ::tacky::callinbox::put_hints {callStore jid hints} {
    set op [hints_op $callStore $jid $hints]
    if {$op ne ""} { $callStore commit [list $op] }
}

# The op that writes HINTS, for a commit of the caller's; "" when the
# account has no row.
proc ::tacky::callinbox::hints_op {callStore jid hints} {
    variable MODULE
    set acc [call_account $callStore $jid]
    if {$acc eq ""} { return "" }
    ::tacky::core::storage::op_module_put_text $acc $MODULE hints $hints
}

# The hints kept for JID's call tier, {} for none or one of another version.
proc ::tacky::callinbox::hints {callStore jid} {
    variable MODULE
    set acc [call_account $callStore $jid]
    if {$acc eq ""} { return {} }
    set h [$callStore module_get_text $acc $MODULE hints]
    if {[catch {dict get $h v} v] || $v ne "2"} { return {} }
    return $h
}

# HINTS with the bare JIDs KNOWN, the domains GATEWAYS (their users too) and
# DOMAINS (themselves alone, where the hints keep them) no strangers any
# more; as it was when they were none. {} stays {}: it tells of everyone.
proc ::tacky::callinbox::admit {hints known {gateways {}} {domains {}}} {
    if {![llength $hints]} { return $hints }
    foreach {field jids} [list known $known gateways $gateways domains $domains] {
        if {![dict exists $hints $field] || ![llength $jids]} continue
        # A whole roster may be asked about at once (client.tcl CallRosterAsk).
        set have [dict create]
        foreach h [dict get $hints $field] { dict set have $h 1 }
        foreach j $jids {
            set h [hint_key [dict get $hints salt] [jid norm $j]]
            if {[dict exists $have $h]} continue
            dict set have $h 1
            dict lappend hints $field $h
        }
    }
    return $hints
}

# What HINTS know of ROOM (a bare JID): its rooms entry, {} for a room not
# ours.
proc ::tacky::callinbox::room_hint {hints room} {
    dict getdef [dict getdef $hints rooms {}] \
        [hint_key [dict getdef $hints salt ""] [jid norm $room]] {}
}

# Whether BARE is a stranger by HINTS, as message.tcl IsStranger has it. A
# room of ours never is, nor our own domain (OWNJID's) or one under it, a
# bare domain among the hints' or one we wrote to; where they name none, no
# bare domain is (issue #141). It differs from the rule in one thing, on
# purpose, since 1.5.0-beta1: where a full client could not read who is known
# (client.tcl CallInboxHints), its hints let everybody in, messages and
# calls, while the rule itself keeps out whom it cannot judge
# (message/strangers.tcl verdict). A locked phone that cannot read its roster
# cannot tell its owner's contacts, and a contact's call unheard is worse
# than a stranger's ring.
proc ::tacky::callinbox::stranger {hints bare ownJid} {
    set at [string first @ $bare]
    if {$at < 0 && ![dict exists $hints domains]} { return 0 }
    set bare [jid norm $bare]
    set salt [dict getdef $hints salt ""]
    if {[hint_key $salt $bare] in [dict getdef $hints known {}]} { return 0 }
    if {$at < 0} {
        if {[::tacky_message::own_domain $bare $ownJid]} { return 0 }
        return [expr {[hint_key $salt $bare] ni [dict get $hints domains]}]
    }
    set domain [string range $bare [expr {$at + 1}] end]
    # A mail gateway (`sealed`) vouches for nobody (message.tcl IsStranger).
    set h [hint_key $salt $domain]
    if {$h in [dict getdef $hints gateways {}] && $h ni [dict getdef $hints sealed {}]} { return 0 }
    expr {![llength [room_hint $hints $bare]]}
}

# Whether DOMAIN is a service HINTS do not know: not our own server's, no
# gateway of ours, and not among the domains; where they name none, no
# domain is.
proc ::tacky::callinbox::unknown_service {hints domain ownJid} {
    if {[hint_key [dict getdef $hints salt ""] [jid norm $domain]] in [dict getdef $hints gateways {}]} {
        return 0
    }
    stranger $hints $domain $ownJid
}

# Whether HINTS would have a call from FROM (its full JID) turned away as a
# stranger's: message.tcl CallStrangerBlocked's rule. With no hints, or
# none of the calls setting, nobody's. A room admits its messages and not
# its occupants' calls, as calls.tcl HandleJmiPropose has it.
proc ::tacky::callinbox::stranger_caller {hints from ownJid} {
    if {[dict getdef $hints calls 1]} { return 0 }
    if {[jid resource $from] ne ""} { dict set hints rooms {} }
    stranger $hints [jid norm [jid bare $from]] $ownJid
}

# Whether a call from FROM is not the stream's to bring: FROM is a user of
# a domain the full client's call drivers named sealed (calls.tcl
# SealedDomains: a mail gateway's, whose contacts' calls are encrypted
# mails the call tier cannot open; a call in the clear from one is the
# gateway's own). With no hints, or none of it, nobody's.
proc ::tacky::callinbox::sealed_caller {hints from} {
    set sealed [dict getdef $hints sealed {}]
    if {![llength $sealed] || [catch {jid norm [jid domain $from]} domain]} { return 0 }
    expr {[hint_key [dict getdef $hints salt ""] $domain] in $sealed}
}

# The bare JIDs STANZA, a message of ours (a sent carbon, an archived one),
# shows we wrote to: message.tcl OwnRecipients' rule, the rows the stranger
# rule admits a sender for (hasOwn).
proc ::tacky::callinbox::wrote_to {stanza ownJid} {
    if {[xsearch $stanza -get @type] in {groupchat error}} { return {} }
    set to [xsearch $stanza -get @to]
    if {$to eq "" || ![jid valid $to]} { return {} }
    if {[xsearch $stanza body] eq "" && [xsearch $stanza encrypted] eq ""} { return {} }
    set bare [jid norm [jid bare $to]]
    if {$bare eq [jid norm [jid bare $ownJid]]} { return {} }
    list $bare
}

# -- What was told (since 1.5.0) --------------------------------------------
#
# A message comes to the call tier more than once: live and again on the
# next session's archive walk, on a page asked for by a stamp (the cursor's
# id unknown to the archive), as a room's event and as its mention notice.
# And a server that gives a live 1:1 message no <stanza-id/> (Openfire)
# leaves the walk's cursor at the last message the archive gave, so it
# brings what the open main tier had filed and told. So accounts.db keeps
# the keys of the messages told, `told` = {floor F keys {K M ...}}, M 1
# where it was told as a mention: written in the commit that seals the
# message, after the host was told (client.tcl CallKeptOps), and by the
# full client, as it files and as it closes, with
# the 1:1 messages it filed since the cursor (client.tcl CallInboxHints).
# K is `told_key`, the chat
# with the archive id, or with the message's own id where it came with no
# archive id: that one is good for one message of a walk (`told_archived`),
# as a sender may use an id again. TOLD_MAX keys at most, the oldest going
# first; F is the stamp below which a walk tells nothing, where the full
# client had more and had read the archive through.
# `unreadable` in it, where there is one, names the chats told of a message
# this device cannot read and not read since (`unreadable_mark`); the
# full client writes the record without it.
# `rung` in it, {K M ...}, is the part of them the call tier told of itself.
# `read` in it, where there is one, lists those of the keys that a XEP-0490
# read point known here named (`read_mark`): a new process knows no read
# point, and took one naming a message told and read before for a read made
# on another device just now, which withdrew a newer message's notice.

#
# A host that confirms (`notify confirms`, since 1.5-rc3) has told the person
# of a message only once it says so (`notify told`): until then the message is
# not in `rung` but in `given`, {K {C AT M} ...}, C the keyed hash of its chat
# (`given_chat`), AT its time in whole seconds, the server's where it said
# one, M as above. The next locked process gives those again (client.tcl
# CallAgain), read once more from the archive, since who wrote must not lie
# here in the clear. GIVEN_US old, or past TOLD_MAX, or not in the archive,
# it is forgotten, and the unlock tells of it as of any message; at the
# unlock all of `given` goes. `named`, {K M ...}, are those the host said it
# showed without their words: the full client's <Notify> says so. `said` is
# under said_add. An older version reads none of them, and tells once too
# often, never too seldom.
#
# What whoever holds the device key reads in this record, the salt of its
# hashes lying beside it (the hints): whether an address he guesses, or an id
# he knows, is among the last TOLD_MAX told; and of what a host has not
# confirmed, how many messages of one chat there are and the second each was
# sent. No name, no address and no word of a message.

namespace eval ::tacky::callinbox {
    variable TOLD_MAX 300
    variable GIVEN_US [expr {7 * 86400 * 1000000}]
}

proc ::tacky::callinbox::given_chat {salt chat} { KeyedHash $salt given $chat 16 }

# TOLD with KEY given at AT (microseconds) to a host that has yet to say it
# showed it.
proc ::tacky::callinbox::given_add {told key chatKey at mention} {
    variable TOLD_MAX
    if {$key eq ""} { return $told }
    set given [given_live $told]
    dict unset given $key
    dict set given $key [list $chatKey [expr {$at / 1000000 * 1000000}] $mention]
    dict set told given [lrange $given end-[expr {2 * $TOLD_MAX - 1}] end]
}

# The given ones of TOLD that are not too old, their times whole seconds in
# microseconds, as every time here.
proc ::tacky::callinbox::given_live {told} {
    variable GIVEN_US
    set oldest [expr {[tacky::clock microseconds] - $GIVEN_US}]
    dict filter [dict getdef $told given {}] script {k v} { expr {[lindex $v 1] >= $oldest} }
}

proc ::tacky::callinbox::given_drop {told key} {
    if {[dict exists $told given $key]} { dict unset told given $key }
    return $told
}

# TOLD without the given ones of the chat CHATKEY that were read elsewhere:
# all, or, up to the message UPTO (a key of `keys`, which stand in the order
# they were told; one not there tells nothing) and those from before BEFORE.
proc ::tacky::callinbox::given_read {told chatKey {upto ""} {before ""}} {
    if {![dict size [dict getdef $told given {}]]} { return $told }
    set all [expr {$upto eq "" && $before eq ""}]
    set order [dict keys [dict get $told keys]]
    set to [expr {$upto eq "" ? -1 : [lsearch -exact $order $upto]}]
    dict for {k v} [dict get $told given] {
        lassign $v ck at
        if {$ck ne $chatKey} continue
        set i [lsearch -exact $order $k]
        if {$all || $k eq $upto || ($i >= 0 && $i <= $to)
                || ($before ne "" && $at < $before / 1000000 * 1000000)} {
            dict unset told given $k
        }
    }
    return $told
}

# TOLD with the given KEY settled as the host says it showed it: `words`,
# `name` or `nothing`.
proc ::tacky::callinbox::given_shown {told key mention shown} {
    variable TOLD_MAX
    if {[dict exists $told given $key]} { dict unset told given $key }
    if {[dict exists $told named $key]} { dict unset told named $key }
    switch $shown {
        words { return [rung_add $told $key $mention] }
        name {
            set named [dict getdef $told named {}]
            dict unset named $key
            dict set named $key $mention
            dict set told named [lrange $named end-[expr {2 * $TOLD_MAX - 1}] end]
        }
    }
    return $told
}

# TOLD with the host's word for a message not come yet kept under KEY, its
# sender's id (`said`, {K 1 ...}): a live message is not taken for told by
# that id otherwise, as its sender may use one twice.
proc ::tacky::callinbox::said_add {told key} {
    variable TOLD_MAX
    set said [dict getdef $told said {}]
    dict unset said $key
    dict set said $key 1
    dict set told said [lrange $said end-[expr {2 * $TOLD_MAX - 1}] end]
}

# TOLD as the message KEY was said for has come, of the archive's key SIDKEY
# ("" for none): known by that from now on.
proc ::tacky::callinbox::said_met {told key sidKey} {
    dict unset told said $key
    if {$sidKey eq "" || $sidKey eq $key} { return $told }
    foreach part {keys rung named} {
        if {![dict exists $told $part $key]} continue
        dict set told $part $sidKey [dict get $told $part $key]
        dict unset told $part $key
    }
    return $told
}

proc ::tacky::callinbox::told_key {salt chat serverId id} {
    if {$serverId ne ""} { return [KeyedHash $salt archived "$chat\n$serverId" 16] }
    if {$id ne ""} { return [KeyedHash $salt sent "$chat\n$id" 16] }
    return ""
}

# The key of the missed call SID from CHAT, in the same record.
proc ::tacky::callinbox::told_call {salt chat sid} {
    if {$sid eq ""} { return "" }
    KeyedHash $salt missed "$chat\n$sid" 16
}

proc ::tacky::callinbox::told {callStore jid} {
    variable MODULE
    set none [dict create floor "" keys {}]
    set acc [call_account $callStore $jid]
    if {$acc eq ""} { return $none }
    set t [$callStore module_get_text $acc $MODULE told]
    if {[catch {dict size [dict get $t keys]}] || ![dict exists $t floor]} { return $none }
    return $t
}

proc ::tacky::callinbox::told_op {callStore jid told} {
    variable MODULE
    set acc [call_account $callStore $jid]
    if {$acc eq ""} { return "" }
    ::tacky::core::storage::op_module_put_text $acc $MODULE told $told
}

# TOLD with the message known there by its own id, OWNKEY, known by its
# archive id, KEY, instead: the walk brought it, and what else comes under
# that id is another message.
proc ::tacky::callinbox::told_archived {told ownKey key} {
    set mention [dict get $told keys $ownKey]
    dict unset told keys $ownKey
    told_add $told $key $mention
}

# TOLD with KEY in it as the newest, its MENTION never taken back.
proc ::tacky::callinbox::told_add {told key mention} {
    variable TOLD_MAX
    if {$key eq ""} { return $told }
    set keys [dict get $told keys]
    if {[dict getdef $keys $key 0]} { set mention 1 }
    dict unset keys $key
    dict set keys $key $mention
    if {[dict size $keys] > $TOLD_MAX} {
        set keys [lrange $keys end-[expr {2 * $TOLD_MAX - 1}] end]
    }
    dict set told keys $keys
}

# TOLD with KEY among those a host was told of by the call tier itself, the
# `rung`: `keys` holds beside them what the full client had filed, told or
# not. For the full client, whose alerts pass over them (notify.tcl
# ToldBefore): the lock's record keeps it (client.tcl CallFiledAsTold). KEY
# is `told_key` with a room by its bare JID.
proc ::tacky::callinbox::rung_add {told key mention} {
    variable TOLD_MAX
    if {$key eq ""} { return $told }
    set rung [dict getdef $told rung {}]
    if {[dict getdef $rung $key 0]} { set mention 1 }
    dict unset rung $key
    dict set rung $key $mention
    dict set told rung [lrange $rung end-[expr {2 * $TOLD_MAX - 1}] end]
}

# KEY, made of the sender's own id, was told now: `sent_at`, {KEY SECOND ...},
# of keys in `rung` and `named`. A sender may use its id again; by the time
# the open client knows the message told from a later one (notify.tcl
# SealedIs). A key without one is of an older record.
proc ::tacky::callinbox::sent_add {told key} {
    if {$key eq ""} { return $told }
    set at [dict create]
    foreach {k second} [dict getdef $told sent_at {}] {
        if {[dict exists $told rung $k] || [dict exists $told named $k]} { dict set at $k $second }
    }
    dict set at $key [expr {[tacky::clock microseconds] / 1000000}]
    dict set told sent_at $at
}

# Whether an OMEMO message carries a key for DEVICE, in either element where
# it has both (a chat of mixed devices): 1 for one that does, for any other
# message, and where DEVICE is 0 (none known).
proc ::tacky::callinbox::keyed_for {stanza device ownJid} {
    if {!$device} { return 1 }
    set rids {}
    set legacy [xsearch $stanza encrypted -ns eu.siacs.conversations.axolotl -get node]
    if {$legacy ne ""} { lappend rids {*}[xsearch $legacy header key -gather @rid] }
    set v2 [xsearch $stanza encrypted -ns urn:xmpp:omemo:2 -get node]
    if {$v2 ne ""} {
        set own [jid norm [jid bare $ownJid]]
        foreach keys [xsearch $v2 header keys] {
            set kj [xsearch $keys -get @jid]
            if {$kj eq "" || ![jid valid $kj] || [jid norm $kj] ne $own} continue
            lappend rids {*}[xsearch $keys key -gather @rid]
        }
    }
    if {$legacy eq "" && $v2 eq ""} { return 1 }
    foreach rid $rids {
        if {[::tacky::xmpp::isint $rid] && $rid == $device} { return 1 }
    }
    return 0
}

# Whether the server marked STANZA as held for us (a <delay/> from our
# domain: its offline store, a resumed queue): no live message. A sender can
# forge one, which quiets only its own.
proc ::tacky::callinbox::server_held {stanza ownJid} {
    set domain [string tolower [jid domain $ownJid]]
    foreach by [xsearch $stanza delay -ns urn:xmpp:delay -gather @from] {
        if {[string tolower $by] eq $domain} { return 1 }
    }
    return 0
}

# TOLD with CHAT's notice of a message this device cannot read (`tell`'s
# `unreadable`) told, or with $on 0 read since: one alerts a chat until it
# is read, as notify.tcl Unreadable has it, and the rest are told `quiet`,
# to be counted. `unreadable` in TOLD, keyed
# hashes, TOLD_MAX at most.
proc ::tacky::callinbox::unreadable_told {told salt chat} {
    expr {[KeyedHash $salt unreadable $chat 16] in [dict getdef $told unreadable {}]}
}
proc ::tacky::callinbox::unreadable_mark {told salt chat on} {
    variable TOLD_MAX
    set was [dict getdef $told unreadable {}]
    set h [KeyedHash $salt unreadable $chat 16]
    set now [lsearch -all -inline -not -exact $was $h]
    if {$on} { set now [lrange [linsert $now end $h] end-[expr {$TOLD_MAX - 1}] end] }
    if {$now ne $was} { dict set told unreadable $now }
    return $told
}

# TOLD with KEY, a `told_key`, marked as one a read point known here names;
# as it was for a message not in it. `read` holds no key TOLD has let go.
proc ::tacky::callinbox::read_mark {told key} {
    if {$key eq "" || ![dict exists $told keys $key]} { return $told }
    set was [dict getdef $told read {}]
    if {$key in $was} { return $told }
    set now {}
    foreach k $was { if {[dict exists $told keys $k]} { lappend now $k } }
    dict set told read [lappend now $key]
}

# Whether the read point naming the message under KEY is news to a client
# that knows no read point yet: a message told of, that none named before.
proc ::tacky::callinbox::read_news {told key} {
    expr {[dict exists $told keys $key] && $key ni [dict getdef $told read {}]}
}

# Whether the room's message from ROOM/SENDER is our own (ME what the hints
# have of the room): by the occupant id where we have ours (only of a room
# that vouches for them, which stamps every message and strips what an
# occupant wrote) and the message has one, else by the nick. So our other
# device under another nick is us, and whoever takes our nick is not.
proc ::tacky::callinbox::from_us {stanza salt room sender me} {
    set mine [dict getdef $me occupant ""]
    set occ [xsearch $stanza occupant-id -ns urn:xmpp:occupant-id:0 -get @id]
    if {$mine ne "" && $occ ne ""} {
        return [expr {[me_key $salt occupant $room $occ] eq $mine}]
    }
    set mine [dict getdef $me me ""]
    expr {$mine ne "" && [me_key $salt nick $room $sender] eq $mine}
}

# Whether a room's message (from ROOM/SENDER, not our own) names us by ME
# (`room_hint`), as message.tcl MentionsMe has a person named: a XEP-0372
# reference or a XEP-0513 mention of our bare JID, our room/nick or our
# occupant id (one with noping is no ping), a XEP-0461 reply to our
# room/nick, and with LEGACY our nick written as a word, caseless. A group
# mention (#channel, a role, an affiliation, a hat) needs the sender's role,
# which the call tier does not know, and a mention inside an OMEMO
# envelope cannot be read here: neither is counted. The nick is looked for
# in the body's first NICK_SCAN characters alone.
proc ::tacky::callinbox::mentions_us {stanza ownJid room salt me legacy} {
    variable NICK_SCAN
    set myNick [dict getdef $me me ""]
    set myOcc [dict getdef $me occupant ""]
    set myBare [jid norm [jid bare $ownJid]]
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
        if {$mo ne "" && $myOcc ne "" && [me_key $salt occupant $room $mo] eq $myOcc} {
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
                set hit [expr {$res eq "" ? $b eq $myBare
                    : $myNick ne "" && $b eq $room && [me_key $salt nick $room $res] eq $myNick}]
            }
        }
        if {!$hit} continue
        if {[dict getdef $m noping 0]} { set quiet 1; continue }
        set named 1
    }
    if {$named} { return 1 }
    if {$quiet} { return 0 }
    set to [xsearch $stanza reply -ns urn:xmpp:reply:0 -get @to]
    if {$myNick ne "" && $to ne "" && [jid valid $to] && [jid norm [jid bare $to]] eq $room
            && [me_key $salt nick $room [jid resource $to]] eq $myNick} { return 1 }
    set nick [dict getdef $me nick ""]
    if {$legacy && $nick ne "" && $body ne ""} {
        set n [string tolower $nick]
        set b [string tolower [string range $body 0 [expr {$NICK_SCAN - 1}]]]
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
# added), "" for nothing, by HINTS (`hints`; {} tells as `notice` does):
# nothing of a stranger's message where the full tier drops strangers' (a
# 1:1, a direct invitation, a secret chat; a private or a groupchat message
# of a room not ours; a relayed invitation of such a room whose inviter is
# a stranger too, muc.tcl OnMessage, or an occupant of a room on a service
# we do not know), of an OMEMO message with no key for
# this device only what the full tier alerts for (message.tcl
# CountsUnreadable): a 1:1 one with a <body/> beside it, empty or not (with
# none it is a sealed signal, omemo.tcl Unshown), that came live, with
# `unreadable` not_for_us, so not one the server held (`server_held`), nor,
# by client.tcl CallNotice, one of the archive; nothing of our own echo in a room; `mention` 1 for a
# room's message that names us (`mentions_us`). With hints, a room's
# message that comes wrapped (`room_inner`) is told as the room's message
# it carries.
proc ::tacky::callinbox::tell {stanza ownJid carbon hints} {
    set forced 0
    set inner ""
    if {$carbon eq "" && [llength $hints]} {
        lassign [room_inner $stanza $hints] inner forced claimed
        # A mention notice is nothing else, whatever stands beside it: from
        # a room not ours the full tier drops it whole.
        if {$claimed && $inner eq ""} { return "" }
    }
    if {$inner ne ""} { set stanza $inner }
    set n [notice $stanza $ownJid $carbon]
    if {$n eq ""} { return "" }
    dict set n mention $forced
    if {![llength $hints]} { return $n }
    set kind [dict get $n kind]
    if {[dict get $n encrypted] && $kind ne "secret"
            && ![keyed_for $stanza [dict getdef $hints device 0] $ownJid]} {
        if {$kind ne "chat" || ![llength [xsearch $stanza body]]
                || [server_held $stanza $ownJid]} { return "" }
        dict set n unreadable not_for_us
    }
    set from [jid norm [jid bare [xsearch $stanza -get @from]]]
    if {![dict getdef $hints strangers 0] && [stranger $hints $from $ownJid]
            && !([sealed_caller $hints $from]
                && [xsearch $stanza mail -ns https://ns.another.im/mail/0 -get @contact] in {true 1})
            && !($kind in {pm groupchat invite} && [dict getdef $hints anyroom 0])} {
        if {$kind ne "invite" || ![string match {*\?join} [dict get $n chat]]} { return "" }
        # The full tier asks an unknown room what it is where the inviter
        # is a contact or named by the room's own occupant JID. Nothing can
        # be asked here, and an occupant is anyone's to name whose address
        # says it is a room: one is told only from a service we know, any
        # other's left to the unlock.
        set by [xsearch $stanza x -ns http://jabber.org/protocol/muc#user invite -get @from]
        if {$by eq "" || ![jid valid $by]} { return "" }
        set byBare [jid norm [jid bare $by]]
        if {[stranger $hints $byBare $ownJid] && ($byBare ne $from || [jid resource $by] eq ""
                || [unknown_service $hints [jid domain $from] $ownJid])} { return "" }
    }
    if {$kind eq "groupchat"} {
        set me [room_hint $hints $from]
        set salt [dict getdef $hints salt ""]
        if {[llength $me] && [from_us $stanza $salt $from [dict get $n nick] $me]} { return "" }
        if {[llength $me] && !$forced} {
            dict set n mention [mentions_us $stanza $ownJid $from $salt $me \
                [dict getdef $hints legacy 0]]
        }
    }
    return $n
}

# A room's message the call tier gets wrapped, as {MESSAGE MENTION CLAIMED},
# MESSAGE "" for none: the call tier is in no room (the full client's rooms
# are left as the main tier closes), so a room's traffic comes only as a
# XEP-0452 mention notification (a room forwarding a message that names us,
# to an affiliated user not in it: MENTION 1, CLAIMED 1 for any such stanza,
# told or not) or as a MUC/Sub event of the messages node. Only from a room
# the hints name, as the full tier takes neither from another (muc.tcl
# OnMentionNotification): the forwarded message is the outer sender's word,
# so any address could ring with it.
proc ::tacky::callinbox::room_inner {stanza hints} {
    if {[xsearch $stanza -get @type] ni {"" normal}} { return {"" 0 0} }
    set claimed [expr {[xsearch $stanza mentions -ns urn:xmpp:mmn:0 -get node] ne ""}]
    set none [list "" 0 $claimed]
    set from [xsearch $stanza -get @from]
    if {$from eq "" || ![jid valid $from] || [jid resource $from] ne ""} { return $none }
    set room [jid norm $from]
    if {![dict getdef $hints anyroom 0] && ![llength [room_hint $hints $room]]} { return $none }
    if {$claimed} {
        set m ""
        catch {set m [::tacky::mucmention::parse $stanza]}
        if {$m eq ""} { return $none }
        return [list [dict get $m message] 1 1]
    }
    foreach event [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event] {
        foreach items [xsearch $event items] {
            if {[xsearch $items -get @node] ne "urn:xmpp:mucsub:nodes:messages"} continue
            foreach msg [xsearch $items item message] {
                set f [xsearch $msg -get @from]
                if {[xsearch $msg -get @type] ne "groupchat" || $f eq "" || ![jid valid $f]
                        || [jid norm [jid bare $f]] ne $room || [jid resource $f] eq ""} continue
                return [list $msg 0 0]
            }
        }
    }
    return $none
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
#   OMEMO 0.3 payload or a XEP-0333 <displayed/> marker: its `to`, bare (a
#   room's private message names the room, as notify <Sealed> does). An
#   OMEMO 2 envelope with no body beside it may be a signal sealed inside
#   it (XEP-0420): a receipt or a <received/> marker the other device sends
#   by itself the moment a message lands (message.tcl AutoReceipt), a chat
#   state -- none of them says the person read anything, and taking one for
#   a read withdrew a phone's notice 70 ms after the message came (the
#   owner's phone, 2026-12-22). A <store/> hint beside it tells nothing: a
#   sealed receipt carries one too since 1.3.4 (WriteMarker), while a
#   message has XEP-0384's fallback body, as `notice` counts it. A real
#   read there comes as the XEP-0490 position that device publishes;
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
        set enc [xsearch $stanza encrypted -ns eu.siacs.conversations.axolotl -get node]
        if {$enc ne "" && [xsearch $enc payload -get node] ne ""} { set wrote 1 }
        set read [expr {[xsearch $stanza displayed -ns urn:xmpp:chat-markers:0 -get node] ne ""}]
        return [if {$wrote || $read} {list $chat}]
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
