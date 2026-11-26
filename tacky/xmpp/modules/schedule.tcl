# tacky_schedule - scheduled messages, https://ns.another.im/schedule/0
# (docs/protocol/schedule-0.md).
#
# A message written now and sent later by a scheduler: the chat's own domain
# when it is a gateway the account is registered with (in the roster at
# subscription to or both, as roster transportUser has it) whose disco#info
# says it is one (identity category gateway) and lists the feature (it hands
# the message to its network's own scheduled messages), else the account's
# server. Never any other domain, whatever it advertises (the audit of
# 2026-10-26, #1): a <changed/> or a list from anyone else is ignored before
# anything is asked or read. libtacky names neither: "the entity that serves
# the chat", found by disco.
#
# tacky schedule supported -acc $acc -chat $chat     (async: -command)
#                                  -> {supported B max_at US reason R}
#     Whether the chat can be scheduled: R `secret` (an OTR or MTProto
#     secret chat), `pm` (a room's private message), `not_subscribed` (a
#     room we are not a MUC/Sub subscriber of: the server releases a room's
#     message from our bare JID, which the room takes only from one),
#     `matrix` (an encrypted Matrix chat, whose Megolm events this device
#     makes at the send), `mls` (a room or MUX channel MLS seals: a
#     scheduler would send what it holds in the clear there; mls-0 §5),
#     `unsupported` (no scheduler), `offline` (signed out, and its
#     scheduler not known yet); max_at the latest `at` (now plus the
#     scheduler's max-horizon).
# tacky schedule list -acc $acc ?-chat $chat?        -> list of Message
#     The scheduled messages kept here, by `at`: each a Message with
#     scheduled_at, schedule_id and server_status `uploading` (its files
#     going up), `pending` (on its way to the scheduler), `scheduled` or
#     `failed` (with `error`). What is stored: the module lists from the
#     schedulers on every <Ready> and on each <changed/> headline.
# tacky schedule edit -acc $acc -chat $chat -timestamp $ts ?-body T? ?-at US?
#                                                    (async: -command)
#     A new text (a message with no file; encrypted afresh, mentions
#     dropped) or time, or both; a failed one goes back to scheduled.
# tacky schedule cancel -acc $acc -chat $chat -timestamp $ts   (async)
# tacky schedule send_now -acc $acc -chat $chat -timestamp $ts (async)
#
# tacky listen schedule <Changed>  ;# -chat $chat -count N: re-read the chat's list
#
# The sends: message send, send_file, send_album and stickers send take
# -at US (message.tcl): the message is built as any send (encrypted, its
# files uploaded first) and handed here (Hold, HoldFiles) instead of the
# stream; its row lives in scheduled_message, never in the history, until
# the release. At the release the scheduler's copy (a carbon, the archive)
# comes through message.tcl's Classify, which asks Released before it
# decrypts anything: the row this device holds becomes the history's with
# its plaintext, and the copy is never decrypted, so no OMEMO key is used
# twice.
#
# MLS (mls-0 §5, since 1.3.0): a scheduler sends the stanza it was handed,
# outside the room's group, so nothing is scheduled to a room or MUX
# channel MLS seals (Refusal `mls`), and what waits for a scheduler there
# when MLS comes on (mls <Status>, <ChannelStatus>, a list read, a submit
# about to go) is cancelled -- at its scheduler, or dropped here before it
# reaches one -- and the chat gets a notice, type `schedule_cancelled`
# with `count` (SealedSweep). Nothing of it goes out in the clear.

tacky::type tacky_schedule {
    typevariable NS https://ns.another.im/schedule/0
    typevariable NS_FWD urn:xmpp:forward:0
    typevariable NS_INFO http://jabber.org/protocol/disco#info
    typevariable NS_STANZAS urn:ietf:params:xml:ns:xmpp-stanzas
    # max-horizon when a scheduler does not tell it, seconds: a year.
    typevariable DefaultHorizon 31536000
    # A minute of grace on the horizon, for clocks a little apart.
    typevariable HorizonSlackUs 60000000
    # An `at` closer than this is sent at once (schedule-0.md §4.1).
    typevariable NowWindowUs 10000000
    # A released row waits this long for its copy before it is dropped.
    typevariable WaitUs [expr {30 * 86400 * 1000000}]
    # Errors after which a submit is tried again on the next <Ready>.
    typevariable Transient {remote-server-timeout service-unavailable
        recipient-unavailable remote-server-not-found internal-server-error}

    variable client
    option -client -readonly yes

    # entity -> {scheduler 0|1 gateway 0|1 limits {max-horizon S ...}}: this
    # session's disco#info answers.
    variable Info {}
    # entity -> the commands waiting for its answer.
    variable Asking {}
    # "chat oid" -> 1 while its submit is out.
    variable Inflight {}
    # {chat oid} -> 1 while a <replace/> of this device's (PutChange) is
    # unanswered: a list read meanwhile shows the item as it was.
    variable PutPending {}
    # {chat oid} -> 1 while a row is being cancelled because MLS seals its
    # chat (SealedSweep): counted in a notice once, cancelled once.
    variable Sealing {}
    # {chat oid} -> 1 once a notice counted it: a cancel the scheduler
    # refused and tried again later is not told twice.
    variable Told {}
    # Whether the account has a row in scheduled_message: 1, 0, or "" not
    # known (read on demand). Put sets it, Delete forgets it; Released asks
    # it first, so the archive's results (a catch-up reads hundreds a page)
    # skip the per-id reads when nothing is scheduled.
    variable HasRows ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Resumed> [mymethod OnResumed]
        # The account's server's disco#info is caps' (asked once a session):
        # read from its answer, never asked again here.
        $client bus subscribe $self caps:<ServerFeatures> [mymethod OnServerFeatures]
        # MLS coming on in a room or a MUX channel (SealedSweep).
        $client bus subscribe $self mls:<Status> [mymethod OnMlsStatus]
        $client bus subscribe $self mls:<ChannelStatus> [mymethod OnMlsStatus]
    }

    destructor {
        catch {$client bus unsubscribe $self}
    }

    method Db {} { [$client store] db }
    method Acc {} { $client account_id }
    method OwnBare {} { jid norm [jid bare [$client cget -jid]] }
    method OwnDomain {} { jid domain [$client cget -jid] }

    # -- discovery -----------------------------------------------------------

    # The bare JID a chat key is on the wire: a room's without ?join.
    # A <message/> as the store keeps it: written with its namespace, so
    # that it parses back (tacky::core::xml::parse wants one on the root).
    proc Serialize {stanza} {
        if {[dict get $stanza ns] eq ""} { dict set stanza ns jabber:client }
        ::tacky::core::xml::write $stanza
    }

    proc WireJid {chatJid} {
        regsub {\?join$} $chatJid {} bare
        return $bare
    }

    # Whether the account is registered with $domain as a gateway's user is:
    # the domain in the roster at subscription to or both (XEP-0100 4.1
    # steps 10 and 11; roster transportUser's rule). Only such a domain, or
    # the account's own, is ever asked whether it schedules.
    method Registered {domain} {
        if {$domain eq "" || [catch {$client roster subscription -jid $domain} sub]} { return 0 }
        expr {$sub in {to both}}
    }

    # Whether $entity may schedule for this account at all: the account's
    # own server, or a registered gateway that says it is one and schedules.
    # Unasked yet: 0.
    method Trusted {entity} {
        if {$entity eq [$self OwnDomain]} { return 1 }
        if {![$self Registered $entity] || ![dict exists $Info $entity]} { return 0 }
        expr {[dict get $Info $entity scheduler] && [dict get $Info $entity gateway]}
    }

    # The scheduler of a chat as far as this session knows: its entity, ""
    # for none, or "?" while a disco#info it depends on is unanswered.
    method SchedulerOf {chatJid} {
        set domain [jid domain [WireJid $chatJid]]
        set own [$self OwnDomain]
        if {$domain ne $own && [$self Registered $domain]} {
            if {![dict exists $Info $domain]} { return ? }
            if {[$self Trusted $domain]} { return $domain }
        }
        if {![dict exists $Info $own]} { return ? }
        expr {[dict get $Info $own scheduler] ? $own : ""}
    }

    # The scheduler of a chat, asking whatever is not known yet; then
    # {*}$cmd ENTITY ("" for none).
    method Resolve {chatJid cmd} {
        set s [$self SchedulerOf $chatJid]
        if {$s ne "?"} { {*}$cmd $s; return }
        set domain [jid domain [WireJid $chatJid]]
        set own [$self OwnDomain]
        if {$domain ne $own && [$self Registered $domain] && ![dict exists $Info $domain]} {
            $self Ask $domain [mymethod Resolved $chatJid $cmd]
        } else {
            $self Ask $own [mymethod Resolved $chatJid $cmd]
        }
    }

    method Resolved {chatJid cmd args} { $self Resolve $chatJid $cmd }

    # disco#info of an entity, once at a time; {*}$cmd when it is known.
    # The account's server's is caps' answer (OnServerFeatures).
    # $fresh: asked of the entity again, not answered from what another
    # module had it say this session (disco ask).
    method Ask {entity cmd {fresh 0}} {
        if {[dict exists $Info $entity]} { {*}$cmd; return }
        set first [expr {![dict exists $Asking $entity]}]
        dict lappend Asking $entity $cmd
        if {$entity eq [$self OwnDomain]} {
            set q [$client caps server_query]
            if {$q ne ""} { $self OnInfo $entity [j iq -type result { j #as-is $q }] }
            return
        }
        if {!$first} return
        ::tacky::disco::ask $client $entity [mymethod OnInfo $entity] -fresh $fresh
    }

    method OnInfo {entity stanza} {
        set has 0
        set gateway 0
        set limits {}
        if {[xsearch $stanza -get @type] eq "result"} {
            set has [expr {$NS in [xsearch $stanza query feature -gather @var]}]
            set gateway [expr {"gateway" in [xsearch $stanza query identity -gather @category]}]
            foreach x [xsearch $stanza query x -ns jabber:x:data] {
                set form [::tacky::forms::parse $x]
                set ft ""
                foreach f [dict get $form fields] {
                    if {[dict get $f var] eq "FORM_TYPE"} { set ft [lindex [dict get $f value] 0] }
                }
                if {$ft ne $NS} continue
                foreach f [dict get $form fields] {
                    set v [lindex [dict get $f value] 0]
                    if {[dict get $f var] in {max-horizon max-per-chat max-total max-bytes}
                            && [string is entier -strict $v] && $v > 0} {
                        dict set limits [dict get $f var] $v
                    }
                }
            }
        }
        dict set Info $entity [dict create scheduler $has gateway $gateway limits $limits]
        set cmds [dict getdef $Asking $entity {}]
        dict unset Asking $entity
        foreach cmd $cmds { {*}$cmd }
    }

    method OnServerFeatures {args} {
        set q [$client caps server_query]
        if {$q eq ""} return
        $self OnInfo [$self OwnDomain] [j iq -type result { j #as-is $q }]
    }

    method Limit {entity name {default ""}} {
        if {![dict exists $Info $entity]} { return $default }
        dict getdef [dict get $Info $entity limits] $name $default
    }

    # Why a chat cannot be scheduled whatever the schedulers say, or "".
    method Refusal {chatJid} {
        if {![catch {$client message PrivateChat $chatJid} p] && $p ne ""} { return secret }
        if {[$self MlsSeals $chatJid]} { return mls }
        # An encrypted Matrix chat: a Megolm event is made at its send, by
        # this device, and no scheduler can hold one (it went at once,
        # the Matrix audit of 2026-11-02, B15).
        if {[$client has matrix] && ![catch {$client matrix Routes $chatJid} m] && $m} { return matrix }
        if {[string match {*\?join} $chatJid]} {
            set room [WireJid $chatJid]
            if {[catch {$client muc Subscribed $room} sub] || !$sub} { return not_subscribed }
            return ""
        }
        if {[jid resource $chatJid] ne ""} { return pm }
        return ""
    }

    # Whether what is sent to $chatJid (room?join, channel?join) is sealed
    # by MLS (mls.tcl seals: a room's group, mls/0, or a MUX channel's,
    # mls/1), including a room whose group is still on its way.
    method MlsSeals {chatJid} {
        expr {[string match {*\?join} $chatJid] && [$client has mls]
            && ![catch {$client mls seals $chatJid} sealed] && $sealed}
    }

    typevariable MlsRefused "a message to a room or channel MLS seals cannot be scheduled: the scheduler would send it unencrypted"

    # -- the sends (message.tcl) ----------------------------------------------

    # Refuse a send with -at now, when it cannot be held: the chat's kind,
    # an `at` past the scheduler's horizon, a chat or an account at its
    # limit. A chat whose scheduler is not known yet is let through: it is
    # asked at the submit, and the row fails `unsupported` if none.
    method Check {chatJid at} {
        if {![string is wide -strict $at] || $at <= 0} {
            return -code error -errorcode {SCHEDULE BAD_AT} \
                "schedule: -at must be a time in microseconds since the epoch"
        }
        set why [$self Refusal $chatJid]
        if {$why eq "not_subscribed"} {
            return -code error -errorcode {SCHEDULE NOT_SUBSCRIBED} \
                "a message to a room is scheduled only while we are its MUC/Sub subscriber"
        }
        if {$why eq "mls"} {
            return -code error -errorcode {SCHEDULE MLS} $MlsRefused
        }
        if {$why ne ""} {
            return -code error -errorcode {SCHEDULE UNSUPPORTED} \
                "this chat cannot be scheduled ($why)"
        }
        set s [$self SchedulerOf $chatJid]
        if {$s eq ""} {
            return -code error -errorcode {SCHEDULE UNSUPPORTED} \
                "no scheduler serves this chat"
        }
        set horizon [expr {$s eq "?" ? $DefaultHorizon : [$self Limit $s max-horizon $DefaultHorizon]}]
        if {$at > [tacky::clock microseconds] + $horizon * 1000000 + $HorizonSlackUs} {
            return -code error -errorcode {SCHEDULE TOO_FAR} \
                "the time is past what the scheduler takes ($horizon seconds ahead)"
        }
        if {$s ne "?"} {
            set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
            set perChat [$self Limit $s max-per-chat]
            if {$perChat ne "" && [$db onecolumn {SELECT COUNT(*) FROM scheduled_message
                    WHERE account_id = $acc AND chat_jid = $chatJid AND state != 'released'}] >= $perChat} {
                return -code error -errorcode {SCHEDULE TOO_MANY} \
                    "the chat has as many scheduled messages as the scheduler takes ($perChat)"
            }
            set total [$self Limit $s max-total]
            if {$total ne "" && [$db onecolumn {SELECT COUNT(*) FROM scheduled_message
                    WHERE account_id = $acc AND state != 'released'}] >= $total} {
                return -code error -errorcode {SCHEDULE TOO_MANY} \
                    "the account has as many scheduled messages as the scheduler takes ($total)"
            }
        }
    }

    # A message built by `message send` (its row dict and its wire stanza):
    # kept, then submitted. Answers its key, the row's timestamp.
    method Hold {chatJid msg stanza at} {
        set oid [dict get $msg own_id]
        dict set msg server_status ""
        set stanza [ScheduledStanza $stanza [dict getdef $msg silent 0]]
        $self Put $chatJid $oid $at submitting $msg [Serialize $stanza]
        $self Changed $chatJid
        $self Submit $chatJid $oid
        return [dict get $msg timestamp]
    }

    # A file or an album (send_file, send_album): kept as `preparing`, its
    # files uploaded one after another (each att with no url, from the path
    # beside it), then built and submitted (Prepared). Answers the key.
    method HoldFiles {chatJid msg atts paths encMode at} {
        set oid [dict get $msg own_id]
        dict set msg attachments $atts
        dict set msg encryption $encMode
        dict set msg server_status ""
        dict set msg _paths $paths
        $self Put $chatJid $oid $at preparing $msg ""
        $self Changed $chatJid
        $self UploadNext $chatJid $oid
        return [dict get $msg timestamp]
    }

    # The files of scheduled messages still only on this device (message
    # pending_uploads): every attachment with no url yet of a row whose
    # files are going up (`uploading`), or that failed before they were
    # all up (`failed`: send_now or an edit uploads them again).
    method PendingUploads {} {
        set out {}
        set acc [$self Acc]
        foreach chat [[$self Db] eval {SELECT DISTINCT chat_jid FROM scheduled_message
                WHERE account_id = $acc}] {
            foreach r [$self RowsOf [list $chat] {preparing failed}] {
                if {[dict get $r state] eq "failed" && [dict get $r stanza] ne ""} continue
                set row [dict get $r msg]
                set paths [dict getdef $row _paths {}]
                set i 0
                foreach att [dict getdef $row attachments {}] {
                    set path [dict getdef $att path ""]
                    if {$path eq ""} { set path [lindex $paths $i] }
                    incr i
                    if {$path eq "" || [dict getdef $att url ""] ne ""} continue
                    lappend out [dict create chat $chat timestamp [dict get $row timestamp] \
                        path $path server_status [expr {[dict get $r state] eq "failed"
                            ? "failed" : "uploading"}]]
                }
            }
        }
        return $out
    }

    method UploadNext {chatJid oid} {
        set r [$self Get $chatJid $oid]
        if {$r eq "" || [dict get $r state] ne "preparing"} return
        set row [dict get $r msg]
        set atts [dict get $row attachments]
        set paths [dict getdef $row _paths {}]
        set i 0
        foreach att $atts {
            if {[dict getdef $att url ""] eq ""} {
                set path [lindex $paths $i]
                $client file upload -id [dict get $row timestamp] -path $path \
                    -encrypt [$client message UploadEncrypt [dict get $row encryption] $chatJid] \
                    -hide [$client message UploadHide [dict get $row encryption] $chatJid] \
                    -personal [$client message IsSelfChat $chatJid] \
                    -command [mymethod OnUploaded $chatJid $oid $i] \
                    -onerror [mymethod OnUploadFailed $chatJid $oid]
                return
            }
            incr i
        }
        $self Prepared $chatJid $oid
    }

    method OnUploadFailed {chatJid oid err} {
        $self Fail $chatJid $oid upload $err
    }

    method OnUploaded {chatJid oid i url {text ""}} {
        if {$url eq ""} {
            $self Fail $chatJid $oid upload $text
            return
        }
        set r [$self Get $chatJid $oid]
        if {$r eq "" || [dict get $r state] ne "preparing"} return
        set row [dict get $r msg]
        set atts [dict get $row attachments]
        lset atts $i [dict replace [lindex $atts $i] url $url]
        dict set row attachments $atts
        $self SetRow $chatJid $oid $row
        $self UploadNext $chatJid $oid
    }

    # Every file is up: the row as the history would keep it (one file's
    # body is its url, as message.tcl OnUploaded makes it; an album keeps
    # its caption), its stanza built, and submitted.
    method Prepared {chatJid oid} {
        if {[$self MlsSeals $chatJid]} { $self SealedSweep [list $chatJid]; return }
        set r [$self Get $chatJid $oid]
        set row [dict get $r msg]
        dict unset row _paths
        set atts [dict get $row attachments]
        if {[llength $atts] == 1} {
            dict set row body [dict get [lindex $atts 0] url]
        }
        try {
            set stanza [$client message ScheduledWire $chatJid $row]
            # Whom a room send leaves out goes with the row into the
            # history (Message omemo_left_out).
            dict set row omemo_left_out [$client message lastLeftOut]
        } trap TACKY_OMEMO_NOT_READY {} {
            $self SetRow $chatJid $oid $row
            $self Fail $chatJid $oid encrypt "the chat's encryption was not ready"
            return
        } trap TACKY_OMEMO_TERMINAL {emsg} {
            $self SetRow $chatJid $oid $row
            $self Fail $chatJid $oid encrypt $emsg
            return
        }
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        set xml [Serialize $stanza]
        $db eval {UPDATE scheduled_message SET msg = $row, stanza = $xml, state = 'submitting',
                  error = '' WHERE account_id = $acc AND chat_jid = $chatJid AND origin_id = $oid}
        $self Changed $chatJid
        $self Submit $chatJid $oid
    }

    # -- the store --------------------------------------------------------------

    method Put {chatJid oid at state row stanza} {
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        set silent [expr {[dict getdef $row silent 0] == 1 ? 1 : 0}]
        set now [tacky::clock microseconds]
        $db eval {INSERT OR REPLACE INTO scheduled_message(account_id, chat_jid, origin_id,
                    at_us, state, silent, msg, stanza, created, changed)
                  VALUES ($acc, $chatJid, $oid, $at, $state, $silent, $row, $stanza, $now, $now)}
        set HasRows 1
    }

    # HasRows, read from the store when not known.
    method AnyRows {} {
        if {$HasRows eq ""} {
            set db [$self Db]; set acc [$self Acc]
            set HasRows [expr {[llength [$db eval {SELECT 1 FROM scheduled_message
                WHERE account_id = $acc LIMIT 1}]] > 0}]
        }
        return $HasRows
    }

    # A row as a dict of its columns, or "".
    method Get {chatJid oid} {
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        set out ""
        $db eval {SELECT * FROM scheduled_message WHERE account_id = $acc
                  AND chat_jid = $chatJid AND origin_id = $oid} r {
            set out [array get r]
            dict unset out *
        }
        return $out
    }

    method SetRow {chatJid oid row} {
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        $db eval {UPDATE scheduled_message SET msg = $row WHERE account_id = $acc
                  AND chat_jid = $chatJid AND origin_id = $oid}
    }

    # Every row of the chats in $chats (a list of chat keys), as dicts.
    method RowsOf {chats {states {preparing submitting scheduled failed released}}} {
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        set out {}
        foreach c $chats {
            $db eval {SELECT * FROM scheduled_message WHERE account_id = $acc AND chat_jid = $c
                      ORDER BY at_us, created} r {
                set d [array get r]
                dict unset d *
                if {[dict get $d state] in $states} { lappend out $d }
            }
        }
        return $out
    }

    method Delete {chatJid oid} {
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        $db eval {DELETE FROM scheduled_message WHERE account_id = $acc
                  AND chat_jid = $chatJid AND origin_id = $oid}
        set HasRows ""
    }

    method Fail {chatJid oid reason {text ""}} {
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        set error [if {$text ne ""} {string cat $text} else {string cat $reason}]
        $db eval {UPDATE scheduled_message SET state = 'failed', error = $error,
                  changed = $now
                  WHERE account_id = $acc AND chat_jid = $chatJid AND origin_id = $oid
                  AND state != 'released'}
        $self Changed $chatJid
    }

    # How many of a chat's messages the list shows.
    method Count {chatJid} {
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        $db onecolumn {SELECT COUNT(*) FROM scheduled_message WHERE account_id = $acc
                       AND chat_jid = $chatJid AND state != 'released'}
    }

    method Changed {chatJid} {
        $client emit schedule <Changed> -chat $chatJid -count [$self Count $chatJid]
    }

    # -- submitting -------------------------------------------------------------

    method Submit {chatJid oid {to ""}} {
        set r [$self Get $chatJid $oid]
        if {$r eq "" || [dict get $r state] ne "submitting"} return
        if {[dict exists $Inflight [list $chatJid $oid]]} return
        if {[$self MlsSeals $chatJid]} { $self SealedSweep [list $chatJid]; return }
        if {$to eq ""} { set to [dict get $r scheduler] }
        if {$to eq ""} {
            set s [$self SchedulerOf $chatJid]
            if {$s eq "?"} {
                $self Resolve $chatJid [mymethod Resolved2 $chatJid $oid]
                return
            }
            if {$s eq ""} {
                $self Fail $chatJid $oid unsupported "no scheduler serves this chat"
                return
            }
            set to $s
        }
        set at [dict get $r at_us]
        set msg [::tacky::core::xml::parse [dict get $r stanza]]
        dict set msg ns jabber:client
        dict set msg attrs [dict remove [dict get $msg attrs] from]
        dict set Inflight [list $chatJid $oid] 1
        $client iq request -type set -to $to \
            -payload [j schedule -ns $NS -at [FormatTimestampISO [expr {max($at, 0)}]] {
                j forwarded -ns $::tacky_schedule::NS_FWD { j #as-is $msg }
            }] \
            -command [mymethod OnSubmitted $chatJid $oid $to [WireKey $msg] $at]
    }

    method Resolved2 {chatJid oid s} {
        if {$s eq ""} {
            $self Fail $chatJid $oid unsupported "no scheduler serves this chat"
            return
        }
        $self Submit $chatJid $oid $s
    }

    # $sentKey and $sentAt: what the iq carried (WireKey of its message, its
    # time). An edit made while the iq was in flight (Resubmit keeps the
    # row `submitting`) changed the row under it: the item the scheduler
    # made holds the old text or time, so the row's is put to it at once
    # (PutChange), as ListedBy does for a submit whose answer was lost
    # (the audit of 2026-10-27 N4, after 2026-10-26 #4).
    method OnSubmitted {chatJid oid to sentKey sentAt stanza} {
        dict unset Inflight [list $chatJid $oid]
        set r [$self Get $chatJid $oid]
        if {$r eq "" || [dict get $r state] ne "submitting"} return
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        set sealing [dict exists $Sealing [list $chatJid $oid]]
        if {$sealing && [xsearch $stanza -get @type] ne "result"} {
            # MLS came on while it was out, and the scheduler did not take
            # it: dropped, as SealedSweep drops one never handed over.
            dict unset Sealing [list $chatJid $oid]
            $self Delete $chatJid $oid
            $self Changed $chatJid
            return
        }
        if {[xsearch $stanza -get @type] eq "result"} {
            # A result with no <scheduled/> in it: before 2026-11-02 the
            # id was asked of an empty node, which threw out of the IQ
            # dispatcher (a bgerror) and left the row `submitting` for
            # good; it is the scheduler's bad answer, as an id-less one is.
            set el [lindex [xsearch $stanza scheduled -ns $NS] 0]
            set id [expr {$el eq "" ? "" : [xsearch $el -get @id]}]
            if {$id eq "" || [string length $id] > 256} {
                $self Fail $chatJid $oid bad-answer "the scheduler answered no id"
                return
            }
            set at [ParseTimestamp [xsearch $el -get @at]]
            if {$at eq ""} { set at [dict get $r at_us] }
            set wantAt [dict get $r at_us]
            set edited [expr {$sentKey ne [WireKey [$self StoredStanza $chatJid $oid]]
                || $sentAt / 1000000 != $wantAt / 1000000}]
            if {$edited} { set at $wantAt }
            $db eval {UPDATE scheduled_message SET state = 'scheduled', schedule_id = $id,
                      scheduler = $to, at_us = $at, error = '', changed = $now
                      WHERE account_id = $acc AND chat_jid = $chatJid AND origin_id = $oid}
            if {$sealing} {
                # MLS came on while it was out: cancelled at once.
                $self CancelSealed $chatJid $oid $to $id
                return
            }
            if {$edited} { $self PutChange $chatJid $oid }
            $self Changed $chatJid
            # MLS came on and nobody looked yet (SealedSweep counts it).
            $self SealedSweep [list $chatJid]
            return
        }
        set err [stanza_error $stanza]
        set cond [dict get $err condition]
        # Asked of the wrong entity: the one the redirect names, once, and
        # only a gateway the account is registered with that says it is one
        # and schedules (schedule-0.md §4.4; Trusted).
        if {$cond eq "redirect" && [dict get $r scheduler] eq ""} {
            set target [string trim [xsearch $stanza error redirect -ns $NS_STANZAS -get body]]
            regsub {^xmpp:} $target {} target
            if {[jid valid $target] && [jid username $target] eq "" && [jid resource $target] eq ""
                    && $target ne $to} {
                set target [jid norm $target]
                if {![$self Registered $target]} {
                    $self Fail $chatJid $oid redirect "$target, where the scheduler sends it, is no gateway this account is registered with"
                    return
                }
                $db eval {UPDATE scheduled_message SET scheduler = $target
                          WHERE account_id = $acc AND chat_jid = $chatJid AND origin_id = $oid}
                # Asked afresh: what the server names is the authority now.
                dict unset Info $target
                $self Ask $target [mymethod Redirected $chatJid $oid $target] 1
                return
            }
        }
        if {$cond in $Transient} {
            jlog inform "schedule: $to did not take a message for $chatJid now ($cond): tried again at the next sign-in"
            return
        }
        $self Fail $chatJid $oid $cond [ErrorText $stanza $err]
    }

    method Redirected {chatJid oid target} {
        if {![$self Trusted $target]} {
            $self Fail $chatJid $oid redirect "$target is no gateway that schedules messages"
            return
        }
        $self Submit $chatJid $oid $target
    }

    # A refusal in words: the scheduler's text, else its condition or the
    # extension's own (too-far, too-many, too-large).
    proc ErrorText {stanza err} {
        foreach c {too-far too-many too-large} {
            if {[xsearch $stanza error $c -ns https://ns.another.im/schedule/0 -get node] ne ""} {
                set own $c
                break
            }
        }
        set text [dict get $err text]
        if {$text ne ""} { return $text }
        if {[info exists own]} { return $own }
        return [dict get $err condition]
    }

    # -- listing ----------------------------------------------------------------

    method OnReady {args} {
        set Info {}
        set Asking {}
        set Inflight {}
        set Sealing {}
        # Every scheduler this account has rows at, and its own server.
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        set entities [list [$self OwnDomain]]
        foreach e [$db eval {SELECT DISTINCT scheduler FROM scheduled_message
                             WHERE account_id = $acc AND scheduler != ''}] {
            # Only a gateway the account is registered with is asked (Trusted).
            if {$e ni $entities && [$self Registered $e]} { lappend entities $e }
        }
        foreach e $entities {
            $self Ask $e [mymethod ListAll $e]
        }
        # What waits for a scheduler in a chat MLS seals now (SealedSweep).
        $self SealedSweep [$db eval {SELECT DISTINCT chat_jid FROM scheduled_message
                WHERE account_id = $acc AND state != 'released' AND chat_jid LIKE '%?join'}]
        # Rows never submitted, with no scheduler yet.
        $self SubmitWaiting ""
        set stale [expr {$now - $WaitUs}]
        $db eval {DELETE FROM scheduled_message WHERE account_id = $acc AND state = 'released'
                  AND changed < $stale}
    }

    method OnResumed {args} {
        foreach e [dict keys $Info] { $self SubmitWaiting $e }
        $self SubmitWaiting ""
    }

    # The rows still to be submitted to $entity ("" for those with none).
    # Such a row may have reached its scheduler already, its answer lost (the
    # link dropped, the iq timed out): it is submitted again only once its
    # chat's list has answered, which takes an item of ours back by its
    # origin-id (ListedBy), so it never goes out twice (the audit of
    # 2026-10-26, #4).
    method SubmitWaiting {entity} {
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        set chats [$db eval {SELECT DISTINCT chat_jid FROM scheduled_message
                WHERE account_id = $acc AND state = 'submitting' AND scheduler = $entity}]
        foreach chat $chats {
            $self Resolve $chat [mymethod RecheckThenSubmit $chat]
        }
    }

    method RecheckThenSubmit {chat s} {
        if {$s eq ""} { $self SubmitChat $chat; return }
        $self ListChat $s [WireJid $chat] [mymethod SubmitChat $chat]
    }

    # What of a chat is still to be submitted, after its list answered.
    method SubmitChat {chat args} {
        set db [$self Db]; set acc [$self Acc]
        foreach oid [$db eval {SELECT origin_id FROM scheduled_message WHERE account_id = $acc
                AND chat_jid = $chat AND state = 'submitting'}] {
            $self Submit $chat $oid
        }
    }

    # The whole account's list at $entity: then each chat that has items
    # there, or rows here, is listed with its payloads; then what waits to
    # be submitted there goes.
    method ListAll {entity} {
        if {![dict get $Info $entity scheduler] || ![$self Trusted $entity]} {
            $self SubmitWaiting $entity
            return
        }
        $client iq request -type get -to $entity -payload [j list -ns $NS] \
            -command [mymethod OnListAll $entity]
    }

    method OnListAll {entity stanza} {
        set withs {}
        if {[xsearch $stanza -get @type] eq "result"} {
            foreach item [xsearch $stanza list -ns $NS item] {
                set to [xsearch $item -get @to]
                if {![jid valid $to]} continue
                set to [jid norm [jid bare $to]]
                if {$to ni $withs} { lappend withs $to }
            }
        }
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        foreach c [$db eval {SELECT DISTINCT chat_jid FROM scheduled_message WHERE account_id = $acc
                             AND scheduler = $entity AND state IN ('scheduled', 'failed')}] {
            set w [WireJid $c]
            if {$w ni $withs} { lappend withs $w }
        }
        foreach w $withs { $self ListChat $entity $w }
        $self SubmitWaiting $entity
    }

    # $then, when given, is run once the answer is taken (or refused).
    method ListChat {entity with {then ""}} {
        $client iq request -type get -to $entity -payload [j list -ns $NS -with $with] \
            -command [mymethod OnListChat $entity $with $then]
    }

    # A chat's items at its scheduler, made the truth here
    # (schedule-0.md §6, §7).
    method OnListChat {entity with then stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            jlog inform "schedule: $entity would not list $with: [dict get [stanza_error $stanza] condition]"
            if {$then ne ""} { {*}$then }
            return
        }
        # The chat's scheduler only, once it is known.
        if {[$self SchedulerOf $with] eq "?"} {
            $self Resolve $with [mymethod ListedThen $entity $with $stanza $then]
            return
        }
        $self ListedThen $entity $with $stanza $then
    }

    method ListedThen {entity with stanza then args} {
        $self ListedBy $entity $with $stanza
        if {$then ne ""} { {*}$then }
    }

    method ListedBy {entity with stanza args} {
        if {[$self SchedulerOf $with] ne $entity} {
            jlog warn "schedule: a list for $with from $entity, not its scheduler, ignored"
            return
        }
        set keys [list $with $with?join]
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        set seen {}
        set touched {}
        foreach item [xsearch $stanza list -ns $NS item] {
            set id [xsearch $item -get @id]
            set to [xsearch $item -get @to]
            if {$id eq "" || [string length $id] > 256 || ![jid valid $to]
                    || [jid norm [jid bare $to]] ne $with} continue
            set type [xsearch $item -get @type]
            set chat [expr {$type eq "groupchat" ? "$with?join" : $with}]
            set at [ParseTimestamp [xsearch $item -get @at]]
            if {$at eq ""} continue
            set failed [expr {[xsearch $item -get @status] eq "failed"}]
            set error [expr {$failed ? [string trim "[xsearch $item -get @error] [xsearch $item -get @text]"] : ""}]
            set state [expr {$failed ? "failed" : "scheduled"}]
            set silentAttr [expr {[xsearch $item -get @silent] in {true 1}}]
            set originId [xsearch $item -get @origin-id]
            set fwd [lindex [xsearch $item forwarded -ns $NS_FWD message] 0]
            if {$originId eq "" && $fwd ne ""} {
                set originId [xsearch $fwd origin-id -ns urn:xmpp:sid:0 -get @id]
            }
            lappend seen $id
            # This device's row: by the scheduler's id, else by origin-id.
            set local ""
            $db eval {SELECT chat_jid, origin_id FROM scheduled_message WHERE account_id = $acc
                      AND schedule_id = $id AND scheduler = $entity} r {
                if {$r(chat_jid) in $keys} { set local [list $r(chat_jid) $r(origin_id)] }
            }
            if {$local eq "" && $originId ne ""} {
                foreach k $keys {
                    if {[$db exists {SELECT 1 FROM scheduled_message WHERE account_id = $acc
                                     AND chat_jid = $k AND origin_id = $originId}]} {
                        set local [list $k $originId]
                    }
                }
            }
            if {$local ne ""} {
                lassign $local lchat loid
                if {[dict exists $PutPending [list $lchat $loid]]} {
                    # This device's <replace/> of the item is unanswered:
                    # the list shows the item as it was, not what another
                    # device made of it.
                    dict set touched $lchat 1
                    continue
                }
                set lr [$self Get $lchat $loid]
                set row [dict get $lr msg]
                if {[dict get $lr state] eq "submitting"} {
                    # A submit whose answer was lost, taken back by its
                    # origin-id (SubmitWaiting): the item is this row's, and
                    # what this device changed since (an edit) is put to it.
                    $db eval {UPDATE scheduled_message SET schedule_id = $id, scheduler = $entity,
                              state = 'scheduled', error = '', changed = $now
                              WHERE account_id = $acc AND chat_jid = $lchat AND origin_id = $loid}
                    if {[WireKey $fwd] ne [WireKey [$self StoredStanza $lchat $loid]]
                            || $at / 1000000 != [dict get $lr at_us] / 1000000} {
                        $self PutChange $lchat $loid
                    }
                    dict set touched $lchat 1
                    continue
                }
                set key [WireKey $fwd]
                if {$fwd ne "" && $key ne "" && $key ne [dict getdef $row _wirekey ""]
                        && $key ne [WireKey [$self StoredStanza $lchat $loid]]} {
                    # Changed by another device: its new payload, under
                    # the timestamp the host knows the row by (RowFromWire
                    # makes one afresh for an origin-id that is no number).
                    set fresh [$self RowFromWire $lchat $loid $fwd]
                    if {$fresh ne ""} {
                        dict set fresh timestamp [dict get $row timestamp]
                        set row $fresh
                    }
                }
                $db eval {UPDATE scheduled_message SET schedule_id = $id, scheduler = $entity,
                          at_us = $at, state = $state, error = $error, msg = $row,
                          silent = $silentAttr,
                          changed = $now
                          WHERE account_id = $acc AND chat_jid = $lchat AND origin_id = $loid}
                dict set touched $lchat 1
                continue
            }
            # Another device's, or one made in the network's own apps.
            set oid [expr {$originId ne "" ? $originId : "s:$id"}]
            set row [expr {$fwd eq "" ? "" : [$self RowFromWire $chat $oid $fwd]}]
            if {$row eq ""} continue
            set xml [Serialize $fwd]
            $self Put $chat $oid $at $state $row $xml
            $db eval {UPDATE scheduled_message SET schedule_id = $id, scheduler = $entity,
                      error = $error WHERE account_id = $acc AND chat_jid = $chat AND origin_id = $oid}
            dict set touched $chat 1
        }
        # This device's rows the list no longer has: released (send_now on
        # another device, a release racing a cancel, a clock behind the
        # scheduler's) or cancelled elsewhere, which the list cannot tell
        # apart: each waits, hidden, for its copy, and is dropped after
        # WaitUs if none comes (the audit of 2026-10-26, #5: deleting one
        # whose time was ahead lost a released OMEMO message from this
        # device's history). A cancel told by its headline goes at once
        # (OnChanged).
        set now [tacky::clock microseconds]
        foreach k $keys {
            foreach {oid sid} [$db eval {SELECT origin_id, schedule_id FROM scheduled_message
                    WHERE account_id = $acc AND chat_jid = $k AND scheduler = $entity
                    AND schedule_id != '' AND state IN ('scheduled', 'failed')}] {
                if {$sid in $seen} continue
                $db eval {UPDATE scheduled_message SET state = 'released', changed = $now
                          WHERE account_id = $acc AND chat_jid = $k AND origin_id = $oid}
                dict set touched $k 1
            }
        }
        foreach k [dict keys $touched] { $self Changed $k }
        # Another device's item, or one this device lost track of, in a
        # chat MLS seals by now.
        $self SealedSweep [dict keys $touched]
    }

    method StoredStanza {chatJid oid} {
        set r [$self Get $chatJid $oid]
        if {$r eq "" || [dict get $r stanza] eq ""} { return "" }
        if {[catch {::tacky::core::xml::parse [dict get $r stanza]} n]} { return "" }
        return $n
    }

    # What tells two copies of a message apart: its ciphertext, or its body
    # and attachment url. "" for none.
    proc WireKey {msg} {
        if {$msg eq ""} { return "" }
        set p [xsearch $msg encrypted payload -get body]
        set b [xsearch $msg body -get body]
        set u [xsearch $msg x -ns jabber:x:oob url -get body]
        if {$p eq "" && $b eq "" && $u eq ""} { return "" }
        list $p $b $u
    }

    # A row made of a listed <message/> (another device's, or a gateway's
    # rendering): read here as our own message to the chat, and parsed as any
    # message is. "" when it is nothing to show. No server delivered it, so
    # its OMEMO is read with no side effect at all (omemo decryptListed: only
    # a device on our own list, under the key we pin, nothing moved or
    # saved), never as a message from one of our devices would be (the audit
    # of 2026-10-26, #1).
    method RowFromWire {chatJid oid msg} {
        set own [$self OwnBare]
        dict set msg ns jabber:client
        dict set msg attrs from $own
        set ts [expr {[string is wide -strict $oid] ? $oid : [tacky::clock microseconds]}]
        set plain $msg
        if {[catch {$client omemo decryptListed $msg} plain] || $plain eq ""} {
            jlog debug "schedule: a listed message not read: $plain"
            set plain $msg
        }
        set row [$client message ParseMessage $plain -chat_jid $chatJid -timestamp $ts \
            -server_id "" -own_id $oid -origin_id $oid]
        if {$row eq ""} { return "" }
        lassign [$client message DeriveAddressing $chatJid] _ _ fromJid fromRes
        dict set row from_jid $fromJid
        dict set row from_resource $fromRes
        dict set row own_id $oid
        dict set row origin_id $oid
        dict set row timestamp $ts
        dict set row server_status ""
        if {[IsSilent $msg]} { dict set row silent 1 }
        dict set row _wirekey [WireKey $msg]
        return $row
    }

    # -- headlines ----------------------------------------------------------------

    # From client.tcl's message chain: 1 for a <changed/> headline (claimed,
    # whoever sent it), after acting on it when it comes from the chat's
    # scheduler to this account.
    method OnMessage {stanza} {
        set ch [lindex [xsearch $stanza changed -ns $NS] 0]
        if {$ch eq ""} { return 0 }
        set from [xsearch $stanza -get @from]
        set with [xsearch $ch -get @with]
        set to [xsearch $stanza -get @to]
        if {![jid valid $from] || ![jid valid $with] || [jid username $from] ne ""
                || [jid resource $from] ne ""
                || ($to ne "" && [jid norm [jid bare $to]] ne [$self OwnBare])} {
            jlog warn "schedule: a <changed/> from $from refused"
            return 1
        }
        set with [jid norm [jid bare $with]]
        set from [jid norm $from]
        # Before anything is asked or read: only the account's own server, or
        # a gateway the account is registered with about a chat at itself,
        # may tell (the stranger rule; the audit of 2026-10-26, #1 and S5).
        if {$from ne [$self OwnDomain]
                && (![$self Registered $from] || [jid domain $with] ne $from)} {
            jlog warn "schedule: a <changed/> from $from, neither our server nor a gateway we are registered with, ignored"
            return 1
        }
        set what [xsearch $ch -get @what]
        set id [xsearch $ch -get @id]
        $self Resolve $with [mymethod OnChanged $from $with $what $id]
        return 1
    }

    method OnChanged {from with what id scheduler} {
        if {$scheduler ne $from} {
            jlog warn "schedule: a <changed/> for $with from $from, not its scheduler ($scheduler), ignored"
            return
        }
        # A cancel the scheduler tells is the one sure "gone, never sent":
        # the row goes (the audit of 2026-10-26, #5). Any other item gone
        # from the list waits, hidden, for its copy (ListedBy).
        if {$what eq "cancelled" && $id ne "" && [string length $id] <= 256} {
            set db [$self Db]; set acc [$self Acc]
            foreach k [list $with $with?join] {
                foreach oid [$db eval {SELECT origin_id FROM scheduled_message WHERE account_id = $acc
                        AND chat_jid = $k AND scheduler = $from AND schedule_id = $id}] {
                    $self Delete $k $oid
                    $self Changed $k
                }
            }
        }
        $self ListChat $from $with
    }

    # -- the release (message.tcl Classify) -----------------------------------

    # Whether a stanza names a scheduled row of this account by its
    # origin-id or id (omemo.tcl, before it would decrypt our own copy).
    method Holds {stanza} {
        set db [$self Db]; set acc [$self Acc]
        foreach id [list [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id] \
                [xsearch $stanza -get @id]] {
            if {$id ne "" && [$db exists {SELECT 1 FROM scheduled_message
                    WHERE account_id = $acc AND origin_id = $id}]} { return 1 }
        }
        return 0
    }

    # The scheduled row a copy of ours names by its origin-id (or id),
    # moved into the history: the message dict Classify stores, or "".
    method Released {chatJid msgNode ts serverId ownId originId} {
        if {![$self AnyRows]} { return "" }
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        set hit ""
        foreach id [list $originId $ownId] {
            if {$id eq ""} continue
            set r [$self Get $chatJid $id]
            if {$r ne ""} { set hit $r; break }
        }
        if {$hit eq ""} { return "" }
        if {![dict get [$client message resolveSender $chatJid $msgNode] is_own]} {
            jlog warn "schedule: a message naming a scheduled id of ours in $chatJid, not from us, ignored"
            return ""
        }
        set row [dict get $hit msg]
        foreach k {_paths _wirekey} { dict unset row $k }
        dict set row timestamp $ts
        dict set row chat_jid $chatJid
        dict set row server_id $serverId
        dict set row server_status ""
        dict set row origin_id [dict get $hit origin_id]
        if {[dict getdef $row own_id ""] eq ""} { dict set row own_id [dict get $hit origin_id] }
        $self Delete $chatJid [dict get $hit origin_id]
        $self Changed $chatJid
        return $row
    }

    # -- the host's calls -------------------------------------------------------

    method supported {args} {
        set chat [dict get $args -chat]
        set cmd [dict getdef $args -command ""]
        set why [$self Refusal $chat]
        if {$why ne ""} {
            Answer $cmd [dict create supported 0 max_at 0 reason $why]
            return
        }
        # Signed out, what is not known yet cannot be asked: not now.
        if {[$self SchedulerOf $chat] eq "?"
                && ([catch {$client conn connected_since} since] || $since == 0)} {
            Answer $cmd [dict create supported 0 max_at 0 reason offline]
            return
        }
        $self Resolve $chat [mymethod OnSupported $cmd]
    }

    method OnSupported {cmd s} {
        if {$s eq ""} {
            Answer $cmd [dict create supported 0 max_at 0 reason unsupported]
            return
        }
        set horizon [$self Limit $s max-horizon $DefaultHorizon]
        Answer $cmd [dict create supported 1 \
            max_at [expr {[tacky::clock microseconds] + $horizon * 1000000}] reason ""]
    }

    proc Answer {cmd value} {
        if {$cmd ne ""} { {*}$cmd $value }
    }
    proc Refuse {onerror text} {
        if {$onerror ne ""} { {*}$onerror $text; return }
        error $text
    }

    tackymethod list {args} {
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        set chat [dict getdef $args -chat ""]
        set chats [expr {$chat eq "" ? [$db eval {SELECT DISTINCT chat_jid FROM scheduled_message
                WHERE account_id = $acc}] : [list $chat]}]
        set out {}
        foreach r [$self RowsOf $chats {preparing submitting scheduled failed}] {
            lappend out [$self View $r]
        }
        lsort -command [list apply {{a b} {
            expr {[dict get $a scheduled_at] < [dict get $b scheduled_at] ? -1
                : [dict get $a scheduled_at] > [dict get $b scheduled_at]}
        }}] $out
    }

    # A row as the host sees it: a Message (messagestore RowToDict) with
    # scheduled_at, schedule_id, server_status and error.
    method View {r} {
        set row [dict get $r msg]
        foreach k {_paths _wirekey} { dict unset row $k }
        set full [::tacky_messagestore::MessageRow $row]
        set full [dict merge [dict create kind message edited_ts 0 retracted 0 remote_status "" \
            unreadable "" unreadable_run "" notice ""] $full]
        set d [$client message messagestore RowToDict $full]
        dict set d is_outgoing 1
        dict set d scheduled_at [dict get $r at_us]
        dict set d schedule_id [dict get $r schedule_id]
        dict set d server_status [dict get {preparing uploading submitting pending
            scheduled scheduled failed failed released scheduled} [dict get $r state]]
        dict unset d error
        if {[dict get $r state] eq "failed" && [dict get $r error] ne ""} {
            dict set d error [dict get $r error]
        }
        if {[dict get $r silent]} { dict set d silent 1 }
        return $d
    }

    # The row the host names by chat and timestamp, or the error.
    method Named {args} {
        set chat [dict get $args -chat]
        set ts [dict get $args -timestamp]
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        set out ""
        foreach r [$self RowsOf [list $chat] {preparing submitting scheduled failed}] {
            if {[dict get [dict get $r msg] timestamp] == $ts} { set out $r; break }
        }
        if {$out eq ""} {
            return -code error -errorcode {SCHEDULE NOT_FOUND} "no scheduled message at $ts in $chat"
        }
        return $out
    }

    method edit {args} {
        set cmd [dict getdef $args -command ""]
        set onerror [dict getdef $args -onerror ""]
        if {[catch {$self Named {*}$args} r]} { Refuse $onerror $r; return }
        set chat [dict get $r chat_jid]
        set oid [dict get $r origin_id]
        if {[$self MlsSeals $chat]} {
            $self SealedSweep [list $chat]
            Refuse $onerror $MlsRefused
            return
        }
        set row [dict get $r msg]
        set at [dict getdef $args -at ""]
        set body [dict getdef $args -body ""]
        set hasBody [dict exists $args -body]
        if {$at ne "" && [catch {$self CheckAt $chat $at} e]} { Refuse $onerror $e; return }
        if {$at eq ""} { set at [dict get $r at_us] }
        set stanza ""
        if {$hasBody} {
            if {[llength [dict getdef $row attachments {}]] > 0 || [dict getdef $row location ""] ne ""
                    || [string is true -strict [dict getdef $row sticker 0]] && [dict getdef $row sticker 0]} {
                Refuse $onerror "only a scheduled text can be edited; change its time, or delete it"
                return
            }
            if {[string trim $body] eq ""} { Refuse $onerror "the text is empty"; return }
            dict set row body [XmlText $body]
            dict set row mentions ""
            try {
                set stanza [$client message ScheduledWire $chat $row]
                dict set row omemo_left_out [$client message lastLeftOut]
            } on error {emsg} {
                Refuse $onerror "the message could not be built: $emsg"
                return
            }
        }
        if {[dict get $r schedule_id] eq "" || [dict get $r state] in {preparing submitting}} {
            # Nothing at a scheduler yet: changed here and submitted again.
            if {[dict get $r state] eq "preparing" && $stanza eq ""} {
                set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
                $db eval {UPDATE scheduled_message SET at_us = $at WHERE account_id = $acc
                          AND chat_jid = $chat AND origin_id = $oid}
                $self Changed $chat
                Answer $cmd ""
                return
            }
            $self Resubmit $r $row $stanza $at
            Answer $cmd ""
            return
        }
        set payload [j replace -ns $NS -id [dict get $r schedule_id] -at [FormatTimestampISO $at] {
            if {$stanza ne ""} {
                set m [dict replace $stanza ns jabber:client]
                j forwarded -ns $::tacky_schedule::NS_FWD { j #as-is $m }
            }
        }]
        $client iq request -type set -to [dict get $r scheduler] -payload $payload \
            -command [mymethod OnEdited $chat $oid $row $stanza $at $cmd $onerror]
    }

    # A row's stanza and time put to its item at the scheduler (a <replace/>),
    # for a change made while its submit's answer was lost (ListedBy).
    method PutChange {chat oid} {
        set r [$self Get $chat $oid]
        set m [$self StoredStanza $chat $oid]
        if {$r eq "" || $m eq ""} return
        set m [dict replace $m ns jabber:client]
        dict set m attrs [dict remove [dict get $m attrs] from]
        dict set PutPending [list $chat $oid] 1
        $client iq request -type set -to [dict get $r scheduler] \
            -payload [j replace -ns $NS -id [dict get $r schedule_id] \
                -at [FormatTimestampISO [dict get $r at_us]] {
                j forwarded -ns $::tacky_schedule::NS_FWD { j #as-is $m }
            }] -command [mymethod OnPutChange $chat $oid]
    }

    method OnPutChange {chat oid answer} {
        dict unset PutPending [list $chat $oid]
        if {[xsearch $answer -get @type] eq "result"} {
            # The item now holds the row's stanza: a later list's copy of it
            # is this device's own, not another's change (ListedBy).
            set r [$self Get $chat $oid]
            if {$r eq ""} return
            set db [$self Db]; set acc [$self Acc]
            set row [dict get $r msg]
            dict set row _wirekey [WireKey [$self StoredStanza $chat $oid]]
            $db eval {UPDATE scheduled_message SET msg = $row WHERE account_id = $acc
                      AND chat_jid = $chat AND origin_id = $oid}
            return
        }
        $self Fail $chat $oid [dict get [stanza_error $answer] condition] \
            [ErrorText $answer [stanza_error $answer]]
    }

    method OnEdited {chat oid row stanza at cmd onerror answer} {
        if {[xsearch $answer -get @type] ne "result"} {
            Refuse $onerror [ErrorText $answer [stanza_error $answer]]
            return
        }
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        if {$stanza ne ""} {
            set xml [Serialize $stanza]
            dict set row _wirekey [WireKey $stanza]
            $db eval {UPDATE scheduled_message SET msg = $row, stanza = $xml WHERE account_id = $acc
                      AND chat_jid = $chat AND origin_id = $oid}
        }
        $db eval {UPDATE scheduled_message SET at_us = $at, state = 'scheduled', error = '',
                  changed = $now
                  WHERE account_id = $acc AND chat_jid = $chat AND origin_id = $oid}
        $self Changed $chat
        Answer $cmd ""
    }

    # A row never taken by a scheduler, submitted again (a failed submit's
    # retry, an edit of one).
    method Resubmit {r row stanza at} {
        set chat [dict get $r chat_jid]
        set oid [dict get $r origin_id]
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        if {$stanza eq ""} {
            set xml [dict get $r stanza]
        } else {
            set xml [Serialize $stanza]
        }
        if {$xml eq ""} {
            # Its files never went up: from the start.
            $db eval {UPDATE scheduled_message SET at_us = $at, state = 'preparing', error = '', msg = $row
                      WHERE account_id = $acc AND chat_jid = $chat AND origin_id = $oid}
            $self Changed $chat
            $self UploadNext $chat $oid
            return
        }
        $db eval {UPDATE scheduled_message SET at_us = $at, state = 'submitting', error = '',
                  msg = $row, stanza = $xml, schedule_id = ''
                  WHERE account_id = $acc AND chat_jid = $chat AND origin_id = $oid}
        $self Changed $chat
        if {[dict get $r state] eq "submitting"} {
            # Its first submit may have reached the scheduler, its answer
            # lost: the chat's list first (SubmitWaiting), which takes the
            # item back and puts this change to it (ListedBy).
            $self Resolve $chat [mymethod RecheckThenSubmit $chat]
            return
        }
        $self Submit $chat $oid
    }

    method CheckAt {chat at} {
        if {![string is wide -strict $at] || $at <= 0} {
            error "-at must be a time in microseconds since the epoch"
        }
        set s [$self SchedulerOf $chat]
        set horizon [expr {$s in {? ""} ? $DefaultHorizon : [$self Limit $s max-horizon $DefaultHorizon]}]
        if {$at > [tacky::clock microseconds] + $horizon * 1000000 + $HorizonSlackUs} {
            return -code error -errorcode {SCHEDULE TOO_FAR} \
                "the time is past what the scheduler takes ($horizon seconds ahead)"
        }
    }

    method cancel {args} {
        set cmd [dict getdef $args -command ""]
        set onerror [dict getdef $args -onerror ""]
        if {[catch {$self Named {*}$args} r]} { Refuse $onerror $r; return }
        set chat [dict get $r chat_jid]
        set oid [dict get $r origin_id]
        if {[dict get $r schedule_id] eq ""} {
            $self Delete $chat $oid
            $self Changed $chat
            Answer $cmd ""
            return
        }
        $client iq request -type set -to [dict get $r scheduler] \
            -payload [j cancel -ns $NS -id [dict get $r schedule_id]] \
            -command [mymethod OnCancelled $chat $oid $cmd $onerror]
    }

    method OnCancelled {chat oid cmd onerror answer} {
        if {[xsearch $answer -get @type] eq "result"} {
            $self Delete $chat $oid
        } elseif {[dict get [stanza_error $answer] condition] eq "item-not-found"} {
            # Gone already: released (a release racing this cancel, send_now
            # elsewhere) or cancelled elsewhere. It waits, hidden, for its
            # copy, as ListedBy keeps an item gone from the list.
            set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
            $db eval {UPDATE scheduled_message SET state = 'released', changed = $now
                      WHERE account_id = $acc AND chat_jid = $chat AND origin_id = $oid}
        } else {
            Refuse $onerror [ErrorText $answer [stanza_error $answer]]
            return
        }
        $self Changed $chat
        Answer $cmd ""
    }

    method send_now {args} {
        set cmd [dict getdef $args -command ""]
        set onerror [dict getdef $args -onerror ""]
        if {[catch {$self Named {*}$args} r]} { Refuse $onerror $r; return }
        set chat [dict get $r chat_jid]
        set oid [dict get $r origin_id]
        if {[$self MlsSeals $chat]} {
            # Its release would go through the scheduler, in the clear.
            $self SealedSweep [list $chat]
            Refuse $onerror $MlsRefused
            return
        }
        if {[dict get $r schedule_id] eq ""} {
            $self Resubmit $r [dict get $r msg] "" [tacky::clock microseconds]
            Answer $cmd ""
            return
        }
        $client iq request -type set -to [dict get $r scheduler] \
            -payload [j release -ns $NS -id [dict get $r schedule_id]] \
            -command [mymethod OnReleased $chat $oid $cmd $onerror]
    }

    method OnReleased {chat oid cmd onerror answer} {
        if {[xsearch $answer -get @type] ne "result"} {
            Refuse $onerror [ErrorText $answer [stanza_error $answer]]
            return
        }
        set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
        $db eval {UPDATE scheduled_message SET state = 'released', changed = $now
                  WHERE account_id = $acc AND chat_jid = $chat AND origin_id = $oid
                  AND state != 'released'}
        $self Changed $chat
        Answer $cmd ""
    }

    # -- MLS (mls-0 §5) ---------------------------------------------------------

    # mls <Status> -jid ROOM, <ChannelStatus> -jid CHANNEL: what waits for a
    # scheduler in it, if MLS seals it now.
    method OnMlsStatus {args} {
        set jid [dict getdef $args -jid ""]
        if {$jid eq "" || ![$self AnyRows]} return
        $self SealedSweep [list "[regsub {\?join$} $jid ""]?join"]
    }

    # What waits for a scheduler in each of $chats that MLS seals now: a row
    # at its scheduler cancelled there (<cancel/>), one never handed over
    # dropped here, one whose submit is out cancelled once it is answered
    # (OnSubmitted); then one notice in the chat, how many. A row is counted
    # once (Sealing), however often MLS says its status meanwhile.
    method SealedSweep {chats} {
        foreach chat $chats {
            if {![$self MlsSeals $chat]} continue
            set n 0
            set touched 0
            foreach r [$self RowsOf [list $chat] {preparing submitting scheduled failed}] {
                set oid [dict get $r origin_id]
                set k [list $chat $oid]
                if {[dict exists $Sealing $k]} continue
                if {![dict exists $Told $k]} { incr n; dict set Told $k 1 }
                set touched 1
                if {[dict get $r schedule_id] ne ""} {
                    dict set Sealing $k 1
                    $self CancelSealed $chat $oid [dict get $r scheduler] [dict get $r schedule_id]
                } elseif {[dict exists $Inflight $k]} {
                    dict set Sealing $k 1
                } else {
                    $self Delete $chat $oid
                }
            }
            if {$n} {
                jlog inform "schedule: MLS seals $chat: $n scheduled message(s) cancelled"
                $self SealedNotice $chat $n
            }
            if {$touched} { $self Changed $chat }
        }
    }

    method CancelSealed {chat oid scheduler id} {
        dict set Sealing [list $chat $oid] 1
        $client iq request -type set -to $scheduler -payload [j cancel -ns $NS -id $id] \
            -command [mymethod OnSealedCancel $chat $oid]
    }

    method OnSealedCancel {chat oid answer} {
        dict unset Sealing [list $chat $oid]
        if {[xsearch $answer -get @type] eq "result"} {
            $self Delete $chat $oid
        } elseif {[dict get [stanza_error $answer] condition] eq "item-not-found"} {
            # Gone already (released, or cancelled elsewhere): it waits,
            # hidden, for a copy, as OnCancelled keeps one.
            set db [$self Db]; set acc [$self Acc]; set now [tacky::clock microseconds]
            $db eval {UPDATE scheduled_message SET state = 'released', changed = $now
                      WHERE account_id = $acc AND chat_jid = $chat AND origin_id = $oid}
        } else {
            # Still at the scheduler: shown failed, and cancelled again at
            # the next sweep (a status, a sign-in).
            set text [ErrorText $answer [stanza_error $answer]]
            jlog warn "schedule: $chat: a scheduled message MLS seals would not cancel: $text"
            $self Fail $chat $oid mls "MLS is on here and the scheduler would not cancel it ($text); delete it"
            return
        }
        $self Changed $chat
    }

    # The chat's notice (Message type schedule_cancelled, `count`): never
    # unread or notified, as every notice tacky writes.
    method SealedNotice {chat n} {
        set notice [dict create type schedule_cancelled count $n reason mls]
        set msg [dict create timestamp [tacky::clock microseconds] chat_jid $chat from_jid "" \
            body "" server_status "" notice $notice]
        if {[catch {dict get [$client message messagestore store [list $msg]] inserted} inserted]} {
            jlog warn "schedule: $chat: a notice could not be filed: $inserted"
            return
        }
        if {![llength $inserted]} return
        $client emit message <New> -jid $chat \
            -message [lindex [$client message messagestore get ids $chat $inserted] 0]
    }
}
