# tacky_history - the archive of one's own devices: a device asks another
# device of the account, as the server's archive is asked, for the
# end-to-end encrypted messages it cannot read itself
# (https://ns.another.im/history/0, docs/protocol/history-0.md). One per
# account. It took the place of historytransfer.tcl (everything at once,
# after a code compared on two screens) and historyrelay.tcl (by ids, to a
# verified device) in 1.3.0.
#
# Every stanza is an iq between two full JIDs of the account; one from any
# other bare JID is refused. The device that asks is the asker, the other
# the holder.
#
#   asker -> holder   <info xmlns=NS/>                       (iq get)
#   holder -> asker   <info xmlns=NS device='D'/>
#
# which OMEMO device the holder is: the asker needs it to seal to, and
# takes it on no more than that -- the answer's signature is what counts.
#
#   asker -> holder   <query xmlns=NS id='Q'><sealed xmlns='https://ns.another.im/sealed/1' .../></query>   (iq set)
#   holder -> asker   <page xmlns=NS id='Q'><sealed xmlns='https://ns.another.im/sealed/1' .../></page>     (the result)
#
# Q is the asker's, 32 hex digits. Both envelopes are pte_seal.tcl's under
# the context {NS Q}, signed by the sender's OMEMO identity. The query is
# sealed to the holder's seal key alone; the page to `key`, a one-time
# X25519 key the asker drew for this query and forgets when it ends, so a
# kept page cannot be opened later. The query's text is
#   <ask xmlns=NS id='Q' key='B64'> ONE QUESTION <rpad/></ask>
# the question one of
#   <query xmlns='urn:xmpp:mam:2'>    XEP-0313's, for a range of one chat:
#       the form's with (required), start, end; RSM max, before, after
#   <msg chat id origin from/>...     1 to ASK_MAX messages by their ids
#   <chats end after max/>            the chats the holder has something of
# and the page's text
#   <told xmlns=NS id='Q'><gz>BASE64</gz><rpad/></told>
# <gz/> the gzip of
#   <answer xmlns=NS>
#     <result xmlns='urn:xmpp:mam:2' ...>...</result>...   (the backup's record of a row)
#     <missing chat id origin/>...                         (by ids)
#     <chat jid count first last/>...                      (chats)
#     <fin xmlns='urn:xmpp:mam:2' complete='true'><set xmlns=RSM><first/><last/></set></fin>
#   </answer>
# What a holder hands over is messagestore's allow-list (TransferWhere:
# OMEMO rows it read, never a secret chat's). An answer holds at most
# RECORDS_BYTES before the gzip and GZ_BYTES after; one that would be
# larger ends earlier (Answer).
#
# The holder answers a device of ours that the user verified -- one
# trusted here (pte_seal OwnDeviceVerified, since 1.4.0: only a
# comparison trusts an own device; one trusted before by a bare tap still
# counts), never one the blind-trust setting alone covers -- whose query is signed under the key
# pinned for it and is no older than FRESH_MS, with no question to anyone:
# the verification is the gate (since 1.4.0; before, the user's `allow`
# was asked for each device too). Anything else is <forbidden/>, with
# nothing said of why. At most REQUESTS_MAX queries and MESSAGES_MAX
# messages in WINDOW_MS per device. The answered query ids (Seen) and
# those bounds (Served) live in memory only: a restart lets a fresh query
# be answered again, its page sealed to the asker's one-time key all the
# same (history-0 §5). The setting "0" turns the answering and the asking
# off; any other value, or none, is on.
#
# A holder before 1.4.0 still answers a verified device nobody allowed
# there <pending xmlns=NS/> beside the <forbidden/>, and <ready xmlns=NS/>
# (iq set) once its user said yes: the asker waits PENDING_MS (<Waiting>)
# and asks again, at once on <ready/>.
#
# The asker asks START_MS after a session starts and after the last
# catch-up that stored something, when an own device that speaks this
# comes online or is verified, and when told to (`ask`, `pull`): one
# device at a time (Candidates), one query at a time (Next). First the
# messages its runs count and its placeholders, by ids, newest first; then
# the whole history, once per holder: the chats, then each chat from its
# newest page back, up to the moment the pull began (Pull, kept in the
# module store so it goes on in the next session). It keeps what comes as
# the other device's word (messagestore adoptTransferred: in place of the
# run, `transferred_from` the holder's device id, no sender_fp) and tells
# the chats as a catch-up does.
#
# Tacky API (history):
#   ask ?-jid CHAT?            ask now; -> how many messages are asked for
#   pull                       the whole history again, of every verified device
#   status                     -> HistoryStatus
#   devices                    -> list of HistoryDevice
#   <Received> -count N -chats L -device D     messages kept from one page of our device D
#   <Progress> -device D -done N -total N -kept N   a pull, per chat finished
#   <Pulled>   -device D -kept N               a pull ended
#   <Waiting>  -device D                       our device D, on a version before 1.4.0,
#                                              waits for its user's yes
#   <DeviceOutdated> -device D -jid J -label L our device D runs a version before
#                                              1.4.0 (CheckVersions), once until it changes

tacky::type tacky_history {
    option -client -readonly yes

    typevariable NS https://ns.another.im/history/0
    typevariable NS_SEALED1 https://ns.another.im/sealed/1
    typevariable NS_MAM urn:xmpp:mam:2
    typevariable NS_RSM http://jabber.org/protocol/rsm
    typevariable NS_FORM jabber:x:data
    typevariable NS_SCE urn:xmpp:sce:1
    # What tells a libtacky before 1.4.0 from a later one in its caps: the
    # first asks for the trust list's node of its own (omemo-trust/0), which
    # 1.4.0 writes no more; the second for the sync store's verified tier,
    # where trust decisions are now (sync.tcl).
    typevariable OLD_FEATURE https://ns.another.im/omemo-trust/0+notify
    typevariable NEW_FEATURE https://ns.another.im/sync/0#verified+notify
    # The most devices <DeviceOutdated> is remembered for.
    typevariable OUTDATED_MAX 64
    typevariable SETTING history_sync
    # The setting of history-relay/0, read where SETTING was never set.
    typevariable SETTING_OLD history_relay
    typevariable STORE history
    # The most messages one query names by id, a range's page holds, and
    # chats one page lists.
    typevariable ASK_MAX 50
    typevariable PAGE_MAX 250
    typevariable CHATS_MAX 500
    # An answer's records before the gzip, the gzip, and what an asker
    # lets a <gz/> inflate to.
    typevariable RECORDS_BYTES 1048576
    typevariable GZ_BYTES 98304
    typevariable INFLATE_BYTES 4194304
    # What the texts are padded to (XEP-0420's <rpad/>, last child).
    typevariable ASK_PAD 1024
    typevariable TOLD_PAD 8192
    # How old a query may be, and what one device is answered in a window.
    typevariable FRESH_MS 300000
    typevariable WINDOW_MS 3600000
    typevariable REQUESTS_MAX 600
    typevariable MESSAGES_MAX 60000
    # Long enough for an answer queued behind a large one on a shaped
    # stream (ejabberd's c2s shaper took 15-22 s over a 70 KiB answer).
    typevariable INFO_TIMEOUT_MS 30000
    typevariable ANSWER_TIMEOUT_MS 60000
    # How long after the last catch-up the asking starts, and between two
    # queries.
    typevariable START_MS 3000
    typevariable NEXT_MS 500
    # How often, and how many times in a row, it looks again for a device
    # to ask while there is something to ask for and nobody to ask.
    typevariable RETRY_MS 15000
    typevariable RETRY_MAX 20
    # How long a device that answered nothing usable is not asked again,
    # one that said it answered us enough this hour, one whose answer did
    # not come in time, and one whose user has not said yes yet (a holder
    # before 1.4.0).
    typevariable DEAF_MS 600000
    typevariable BOUND_MS 3600000
    typevariable LATE_MS 60000
    typevariable PENDING_MS 60000
    # The most chats with something to hand over a pull walks of one
    # holder, and the most chats of any count its list may name (200
    # pages): a holder that names ever more chats of count 0 does not
    # keep the list going for ever.
    typevariable PULL_CHATS_MAX 20000
    typevariable PULL_LISTED_MAX 100000
    # A pull a version from 1.4.0-rc3 to 1.4.0-rc6 listed may have ended
    # its list at a page of chats of count 0 (issue #89): one that began
    # after 2026-12-13 and listed its chats (done, or walking the cut
    # queue) is begun again, once per store (module store `relisted`).
    typevariable PULL_RELIST_SINCE 1797120000000000

    variable client
    # The asker: the query that is out, "" for none: {rid R jid J device D
    # kind ids|range|chats secret S ...}.
    variable Out ""
    variable Timer ""
    # device JID -> {key 1 ...}: what was asked of it by ids in this session.
    variable Asked {}
    # Full JID -> the clock (Now) until which it is not asked.
    variable Deaf {}
    # Full JID -> the OMEMO device it said it is (<info/>), while online.
    variable Devs {}
    # Our full JIDs online that speak this, as last seen (presence).
    variable Online {}
    # Full JID -> 1: online with a version before 1.4.0, asked which device it
    # is (CheckVersions).
    variable OldAsked {}
    # 1 while this module tells a chat what it kept (message <CatchupDone>),
    # which is not a catch-up to ask after.
    variable Telling 0
    # How many times in a row Pump found nobody to ask.
    variable Idle 0
    # The chat `ask -jid` named: its messages are asked for first.
    variable Prefer ""
    # device -> the pull of that holder (module store `pull`), "" until read:
    # {end US state list|chats|done after CHAT listed N queue {{jid cursor} ...}
    # found {{jid count last} ...} total N done N kept N}.
    variable Pull ""
    variable PullRead 0
    # Our devices that wait for their user's yes (a holder before 1.4.0):
    # device -> 1.
    variable WaitingFor {}
    # The holder: device id -> {requests {ms ...} messages {{ms n} ...}}.
    variable Served {}
    # Query ids answered, the last few hundred: a query is answered once.
    variable Seen {}
    # 1 once the module store's `allowed` (the yes and no of the versions
    # before 1.4.0) was looked for and deleted.
    variable AllowedGone 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client iq handler set $NS [mymethod OnSet]
        $client iq handler get $NS [mymethod OnInfo]
        $client caps addFeature $NS
        $client bus subscribe $self message:<CatchupDone> [mymethod OnCatchup]
        # And at every session's start: a device that still holds messages
        # it cannot read asks, though no catch-up stored anything this time.
        $client bus subscribe $self <Ready> [mymethod OnSession]
        $client bus subscribe $self presence:<Changed> [mymethod OnPresence]
        $client bus subscribe $self omemo:<TrustChanged> [mymethod OnTrust]
        $client bus subscribe $self omemo:<IdentityReady> [mymethod CheckVersions]
    }

    destructor {
        catch {$client iq unhandler set $NS}
        catch {$client iq unhandler get $NS}
        catch {$client bus unsubscribe $self}
        catch {tacky::clock after cancel $Timer}
    }

    # -- what both sides need ------------------------------------------------

    method Handle {} {
        if {[catch {$client omemo handle} h]} { return "" }
        return $h
    }

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    # off, or auto: every verified device is answered (the setting's "0"
    # is the one way off; "auto", "1" and none are all on).
    method Mode {} {
        foreach key [list $SETTING $SETTING_OLD] {
            if {[catch {$client setting get -key $key} v] || $v eq ""} continue
            if {$v eq "0"} { return off }
            return auto
        }
        return auto
    }

    method On {} { expr {[$self Mode] ne "off"} }

    method IsOwnDevice {from} {
        if {$from eq "" || [catch {jid norm $from} full]} { return 0 }
        if {[string first / $full] < 0 || [jid bare $full] ne [$self Me]} { return 0 }
        if {![catch {jid norm [$client cget -jid]} mine] && $mine eq $full} { return 0 }
        return 1
    }

    # Whether the user verified our device $dev here: it is trusted here
    # (pte_seal OwnDeviceVerified).
    method Verified {h dev} {
        expr {[::xmpp::client::omemo::isDeviceId $dev] && $dev != [$h device_id]
            && [::tacky_pte_seal::OwnDeviceVerified $h [$h account_jid] $dev]}
    }

    # The text sealed to our device $dev under the query $rid: to its seal
    # key, "" when it has none that verifies, or to $pub when given (the
    # query's one-time key, for the page).
    method Seal {h dev rid text {pub ""}} {
        if {$pub eq ""} { set pub [$client pte_seal VerifiedKey $h $dev] }
        if {$pub eq ""} { return "" }
        ::xmpp::client::pte_seal::seal [list $NS $rid] [tacky::clock microseconds] $text \
            [list [list $dev $pub]] $h $NS_SEALED1
    }

    # What a sealed envelope under $rid holds: {device text stamp}, an error
    # when it is not signed by a device of ours under its pinned key or not
    # sealed to this one: to its seal key, or to the one-time key whose
    # secret is $priv when given (a page).
    method Unseal {h rid sealed {priv ""}} {
        set acc [$h account_jid]
        set context [list $NS $rid]
        set ts [::xmpp::client::pte_seal::stampOf $sealed]
        lassign [::xmpp::client::pte_seal::signature $acc $context $ts $sealed] dev msg sig
        if {[$h verify $acc $dev $msg $sig] ne "ok"} { error "the signature does not verify" }
        if {$priv eq ""} { set priv [lindex [$client pte_seal DraftKeypair] 0] }
        set text [::xmpp::client::pte_seal::open $context $ts $sealed [$h device_id] $priv]
        list $dev $text $ts
    }

    method StoreGet {key} {
        if {[catch {[$client store] module_get_text [$client account_id] $STORE $key} v]} { return "" }
        return $v
    }

    method StorePut {key value} {
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] $STORE $key $value]]}
    }

    proc Key {chat id origin} { list $chat $id $origin }

    # 1 for the answer the iq module gives a query nobody answered in time
    # (remote-server-timeout), as a server also says of a resource that did
    # not answer.
    proc TimedOut {stanza} {
        expr {[xsearch $stanza -get @type] eq "error"
            && [xsearch $stanza error remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas] ne ""}
    }

    # The text {*}$build $fill writes, with $fill (the <rpad/>'s text)
    # long enough that its UTF-8 bytes are a multiple of $step.
    proc Padded {step build} {
        set one [string length [encoding convertto utf-8 [{*}$build x]]]
        set n [expr {$step - (($one - 1) % $step)}]
        set alphabet ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789
        set fill ""
        foreach b [split [tacky::crypto::random $n] ""] {
            append fill [string index $alphabet [expr {[scan $b %c] % 62}]]
        }
        {*}$build $fill
    }

    # The bytes of a gzip stream, an error past $max of them.
    proc Gunzip {bytes max} {
        set s [zlib stream gunzip]
        set out ""
        try {
            set n [string length $bytes]
            for {set pos 0} {$pos < $n && ![$s eof]} {incr pos 65536} {
                $s put [string range $bytes $pos [expr {$pos + 65535}]]
                while {[set piece [$s get]] ne ""} {
                    append out $piece
                    if {[string length $out] > $max} { error "the answer inflates past its bound" }
                }
            }
            if {![$s eof]} {
                $s finalize
                while {[set piece [$s get]] ne ""} {
                    append out $piece
                    if {[string length $out] > $max} { error "the answer inflates past its bound" }
                }
            }
        } finally {
            $s close
        }
        return $out
    }

    # The yes and no of the versions before 1.4.0 (module store
    # `allowed`) are deleted the first time a session starts: verified
    # both ways is the one gate now, and an old no is not kept.
    method ForgetAllowed {} {
        if {$AllowedGone} return
        set AllowedGone 1
        if {[catch {[$client store] module_get_text [$client account_id] $STORE allowed} v] || $v eq ""} return
        catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
            [$client account_id] $STORE allowed]]}
    }

    # The account's devices the user verified, for a settings screen.
    tackymethod devices {args} {
        set h [$self Handle]
        if {$h eq ""} { return {} }
        set online {}
        dict for {jid dev} $Devs { dict set online $dev $jid }
        set pulls [$self Pulls]
        set out {}
        foreach row [$h trust_list -jid [$h account_jid]] {
            set dev [dict get $row device]
            if {![$self Verified $h $dev]} continue
            set p [dict getdef $pulls $dev {}]
            lappend out [dict create device $dev label [dict getdef $row label ""] \
                fingerprint [dict getdef $row fingerprint ""] \
                jid [dict getdef $online $dev ""] \
                waiting [expr {[dict exists $WaitingFor $dev] ? 1 : 0}] \
                pull [dict getdef $p state none] \
                kept [dict getdef $p kept 0]]
        }
        return $out
    }

    tackymethod status {args} {
        set h [$self Handle]
        set verified 0
        if {$h ne ""} {
            foreach row [$h trust_list -jid [$h account_jid]] {
                if {[$self Verified $h [dict get $row device]]} { incr verified }
            }
        }
        set pulling 0
        dict for {dev p} [$self Pulls] {
            if {[dict getdef $p state done] ne "done"} { set pulling 1 }
        }
        dict create mode [$self Mode] \
            unreadable [llength [$client message messagestore unreadableList 1000]] \
            verified $verified \
            online [llength [$self OnlineDevices]] \
            pulling $pulling \
            waiting [dict keys $WaitingFor]
    }

    # -- the holder ------------------------------------------------------------

    method OnInfo {stanza} {
        if {![$self IsOwnDevice [xsearch $stanza -get @from]]} { ::tacky::xmpp::fail forbidden }
        set h [$self Handle]
        if {$h eq "" || ![$self On]} { ::tacky::xmpp::fail service-unavailable }
        $client iq respond -for $stanza -payload [j info -ns $NS -device [$h device_id]]
    }

    # Whether device $dev may be answered now; a query counted when so.
    method Allow {dev} {
        set now [tacky::clock milliseconds]
        set since [expr {$now - $WINDOW_MS}]
        set s [dict getdef $Served $dev {requests {} messages {}}]
        set requests [lmap at [dict get $s requests] { if {$at <= $since} continue; set at }]
        set messages [lmap m [dict get $s messages] { if {[lindex $m 0] <= $since} continue; set m }]
        set told 0
        foreach m $messages { incr told [lindex $m 1] }
        set ok [expr {[llength $requests] < $REQUESTS_MAX && $told < $MESSAGES_MAX}]
        if {$ok} { lappend requests $now }
        dict set Served $dev [dict create requests $requests messages $messages]
        return $ok
    }

    # $n messages handed to device $dev now.
    method Count {dev n} {
        if {$n <= 0 || ![dict exists $Served $dev]} return
        set s [dict get $Served $dev]
        dict lappend s messages [list [tacky::clock milliseconds] $n]
        dict set Served $dev $s
    }

    method OnSet {stanza} {
        if {[xsearch $stanza ready -ns $NS] ne ""} {
            $self OnReady $stanza
            return
        }
        $self OnQuery $stanza
    }

    # The question of an <ask/>: {ids ASKS}, {range {with start end dir
    # cursor max}} or {chats {end after max}}; "" when it holds none, more
    # than one, or one that is malformed.
    method Question {doc} {
        set asks {}
        set bad 0
        xsearch $doc msg -ns $NS -script m {
            lassign [xsearch $m -get {@chat @id @origin @from}] chat id origin sender
            if {$chat eq "" || ($id eq "" && $origin eq "")} { set bad 1; continue }
            lappend asks [list $chat $id $origin $sender]
        }
        set queries [xsearch $doc query -ns $NS_MAM]
        set chats [xsearch $doc chats -ns $NS]
        if {$bad || ([llength $asks] > 0) + [llength $queries] + [llength $chats] != 1} { return "" }
        if {[llength $asks]} {
            if {[llength $asks] > $ASK_MAX} { return "" }
            return [list ids $asks]
        }
        if {[llength $chats]} {
            set c [lindex $chats 0]
            lassign [xsearch $c -get {@end @after @max @all}] end after max all
            set endUs ""
            if {$end ne "" && [set endUs [::tacky_backup::ParseStamp $end]] eq ""} { return "" }
            if {$max eq ""} { set max $CHATS_MAX }
            if {![string is entier -strict $max] || $max < 1} { return "" }
            return [list chats [list $endUs $after [expr {min($max, $CHATS_MAX)}] \
                [expr {$all in {true 1}}]]]
        }
        set q [lindex $queries 0]
        set f [dict create with "" start "" end ""]
        set form [lindex [xsearch $q x -ns $NS_FORM] 0]
        if {$form eq ""} { return "" }
        xsearch $form field -script field {
            set var [xsearch $field -get @var]
            if {![dict exists $f $var]} continue
            dict set f $var [xsearch $field value -get body]
        }
        if {[dict get $f with] eq ""} { return "" }
        foreach k {start end} {
            if {[dict get $f $k] eq ""} continue
            set us [::tacky_backup::ParseStamp [dict get $f $k]]
            if {$us eq ""} { return "" }
            dict set f $k $us
        }
        set rsm [lindex [xsearch $q set -ns $NS_RSM] 0]
        set max $PAGE_MAX
        set dir after
        set cursor ""
        if {$rsm ne ""} {
            set m [xsearch $rsm max -get body]
            if {$m ne ""} {
                if {![string is entier -strict $m] || $m < 1} { return "" }
                set max [expr {min($m, $PAGE_MAX)}]
            }
            set before [xsearch $rsm before]
            set after [xsearch $rsm after]
            if {[llength $before] && [llength $after]} { return "" }
            if {[llength $before]} {
                set dir before
                set cursor [xsearch [lindex $before 0] -get body]
            } elseif {[llength $after]} {
                set cursor [xsearch [lindex $after 0] -get body]
            }
        }
        if {$cursor ne "" && ![regexp {^[0-9]{1,19}$} $cursor]} { return "" }
        list range [list [dict get $f with] [dict get $f start] [dict get $f end] $dir $cursor $max]
    }

    method OnQuery {stanza} {
        set from [xsearch $stanza -get @from]
        if {![$self IsOwnDevice $from]} { ::tacky::xmpp::fail forbidden }
        set node [lindex [xsearch $stanza query -ns $NS] 0]
        if {$node eq ""} { ::tacky::xmpp::fail bad-request }
        set rid [xsearch $node -get @id]
        set sealed [lindex [xsearch $node sealed -ns $NS_SEALED1] 0]
        if {![regexp {^[0-9a-f]{32}$} $rid] || $sealed eq ""} { ::tacky::xmpp::fail bad-request }
        set h [$self Handle]
        # One answer for everything that is not a verified device's fresh
        # query: what was wrong is nobody's to learn.
        if {$h eq "" || ![$self On] || [dict exists $Seen $rid]
                || [catch {$self Unseal $h $rid $sealed} opened]} { ::tacky::xmpp::fail forbidden }
        lassign $opened dev text ts
        if {![$self Verified $h $dev] || abs([tacky::clock microseconds] - $ts) > $FRESH_MS * 1000
                || [catch {::tacky::core::xml::parse $text} doc]
                || [dict get $doc tag] ne "ask" || [dict get $doc ns] ne $NS
                || [xsearch $doc -get @id] ne $rid
                || [catch {binary decode base64 -strict [xsearch $doc -get @key]} answerKey]
                || [string length $answerKey] != 32
                || [catch {$self Question $doc} question] || $question eq ""} {
            ::tacky::xmpp::fail forbidden
        }
        if {![$self Allow $dev]} {
            ::tacky::xmpp::fail resource-constraint -text "asked too often"
        }
        dict set Seen $rid 1
        if {[dict size $Seen] > 512} { set Seen [dict remove $Seen [lindex [dict keys $Seen] 0]] }
        $self Answer $stanza $h $dev $rid $answerKey {*}$question
    }

    # The record of $row as the backup writes it, a XEP-0313 result of
    # query $rid: its id the stanza-id the server's archive gave the
    # message where it has one.
    method Record {row rid me} {
        set id "local-[dict get $row timestamp]"
        foreach cand [list [dict get $row server_id] [dict get $row origin_id] [dict get $row own_id]] {
            if {$cand ne ""} { set id $cand; break }
        }
        ::tacky_backup::Node result urn:xmpp:mam:2 [dict create queryid $rid id $id] "" [list \
            [::tacky_backup::Node forwarded urn:xmpp:forward:0 {} "" [list \
                [::tacky_backup::Node delay urn:xmpp:delay \
                    [dict create stamp [::tacky_backup::Stamp [dict get $row timestamp]]]] \
                [::tacky_backup::MessageElement $row $me]]] \
            [::tacky_backup::RowExtension $row]]
    }

    # The page for query $rid of device $dev. The answer's units are taken
    # in the order the walk goes (a range asked `before`: newest first)
    # while the records stay under RECORDS_BYTES, then halved until the
    # gzip is under GZ_BYTES: what did not fit is left for the next query
    # (a range's <fin/> names where this page ended and is not complete;
    # by ids the rest is named in neither list). A unit too large to go
    # alone is skipped: by ids it is missing, a range's page is then empty
    # and ends past it.
    method Answer {stanza h dev rid answerKey kind q} {
        set me [$self Me]
        set store [list $client message messagestore]
        # units: {xml cursor} each, in walk order; `tail` what follows them
        # whatever is cut.
        set units {}
        set complete 1
        set dir after
        switch -- $kind {
            ids {
                foreach ask $q {
                    lassign $ask chat id origin sender
                    set row [{*}$store transferLookup $chat $id $origin $sender]
                    if {$row eq ""} {
                        lappend units [list "" $ask]
                    } else {
                        lappend units [list [::tacky::core::xml::write [$self Record $row $rid $me]] $ask]
                    }
                }
            }
            range {
                lassign $q with start end dir cursor max
                set page [{*}$store transferQuery $with $start $end $dir $cursor $max]
                set complete [dict get $page complete]
                set rows [dict get $page rows]
                if {$dir eq "before"} { set rows [lreverse $rows] }
                foreach row $rows {
                    lappend units [list [::tacky::core::xml::write [$self Record $row $rid $me]] \
                        [dict get $row timestamp]]
                }
            }
            chats {
                lassign $q end after max all
                set page [{*}$store transferChats $end $after $max [expr {$all eq "1"}]]
                set complete [dict get $page complete]
                foreach c [dict get $page chats] {
                    lassign $c jid count first last
                    lappend units [list [::tacky::core::xml::write [j chat -ns $NS -jid $jid -count $count \
                        -first [::tacky_backup::Stamp $first] -last [::tacky_backup::Stamp $last]]] $jid]
                }
            }
        }
        # Under RECORDS_BYTES first (one always goes), then under GZ_BYTES.
        set take 0
        set bytes 0
        foreach u $units {
            set n [string length [encoding convertto utf-8 [lindex $u 0]]]
            if {$take && $bytes + $n > $RECORDS_BYTES} break
            incr bytes $n
            incr take
        }
        set skipped 0
        while 1 {
            set taken [lrange $units 0 [expr {$take - 1}]]
            set whole [expr {$take == [llength $units]}]
            set body ""
            set results 0
            switch -- $kind {
                ids {
                    set missing ""
                    foreach u $taken {
                        lassign $u xml ask
                        if {$xml ne "" && !$skipped} {
                            append body $xml
                            incr results
                        } else {
                            lassign $ask chat id origin
                            append missing [::tacky::core::xml::write \
                                [j missing -ns $NS -chat $chat -id $id -origin $origin]]
                        }
                    }
                    append body $missing
                }
                range {
                    set xmls [lmap u $taken { lindex $u 0 }]
                    if {$dir eq "before"} { set xmls [lreverse $xmls] }
                    if {!$skipped} {
                        append body [join $xmls ""]
                        set results [llength $xmls]
                    }
                    set cursors [lsort -integer [lmap u $taken { lindex $u 1 }]]
                    append body [::tacky::core::xml::write [j fin -ns $NS_MAM \
                        {*}[expr {$complete && $whole ? {-complete true} : {}}] {
                            j set -ns $NS_RSM {
                                if {[llength $cursors]} {
                                    j first -body [lindex $cursors 0]
                                    j last -body [lindex $cursors end]
                                }
                            }
                        }]]
                }
                chats {
                    foreach u $taken { append body [lindex $u 0] }
                    append body [::tacky::core::xml::write [j fin -ns $NS_MAM \
                        {*}[expr {$complete && $whole ? {-complete true} : {}}]]]
                }
            }
            set gz [zlib gzip [encoding convertto utf-8 "<answer xmlns='$NS'>$body</answer>"]]
            if {[string length $gz] <= $GZ_BYTES || $skipped} break
            if {$take > 1} {
                set take [expr {$take / 2}]
            } else {
                set skipped 1
            }
        }
        $self Count $dev $results
        set told [Padded $TOLD_PAD [list apply {{ns nsSce rid gz fill} {
            ::tacky::core::xml::write [j told -ns $ns -id $rid {
                j gz -body $gz
                j rpad -ns $nsSce -body $fill
            }]
        }} $NS $NS_SCE $rid [binary encode base64 $gz]]]
        # To the query's one-time key, not to the asker's seal key: a page
        # somebody kept is dead once the asker forgot the secret.
        set envelope [$self Seal $h $dev $rid $told $answerKey]
        jlog inform "history: a page of $results messages ($kind) to our device $dev"
        $client iq respond -for $stanza -payload [j page -ns $NS -id $rid { j #as-is $envelope }]
    }

    # -- the asker -------------------------------------------------------------

    # Now, in ms, on the process's clock (tacky::clock, which a suite moves).
    method Now {} { tacky::clock milliseconds }

    # A catch-up that stored something: asked START_MS after the last one,
    # when the walk has settled (a catch-up of many chats tells many).
    method OnCatchup {args} {
        if {$Telling} return
        if {![string is entier -strict [dict getdef $args -count 0]]
                || [dict getdef $args -count 0] <= 0} return
        set Idle 0
        tacky::clock after cancel $Timer
        set Timer [tacky::clock after $START_MS [mymethod Pump]]
    }

    # A session started: asked START_MS later, as after a catch-up. Runs
    # an earlier build left at their old stamps are put where they belong
    # first (messagestore settleRuns), and their chats' rows told. What was
    # learned of the other devices in the session before is forgotten.
    method OnSession {args} {
        $self ForgetAllowed
        if {![catch {$client message messagestore settleRuns} moved]} {
            foreach chat $moved { catch {$client chatlist EmitEntry $chat} }
        }
        set Out ""
        set Devs {}
        set OldAsked {}
        set Deaf {}
        set WaitingFor {}
        set Idle 0
        tacky::clock after cancel $Timer
        set Timer [tacky::clock after $START_MS [mymethod Pump]]
    }

    # A device of ours that speaks this coming online is asked.
    method OnPresence {args} {
        if {[catch {$self Me} me] || [dict getdef $args -jid ""] ne $me} return
        $self CheckVersions
        set now [lmap o [$self OnlineDevices] { lindex $o 0 }]
        set fresh 0
        foreach jid $now { if {$jid ni $Online} { set fresh 1 } }
        foreach jid $Online {
            if {$jid ni $now} {
                dict unset Devs $jid
                dict unset Deaf $jid
            }
        }
        set Online $now
        if {$fresh} { $self Kick }
    }

    # -- our devices on a version before 1.4.0 -------------------------------
    #
    # Such a device reads trust decisions from a node this one no longer
    # writes, and answers history under other rules, so the two do not share
    # either (issue #81). The host is told which device it is, once: the ids
    # told are kept (module store `outdated`, {device resource}) until the
    # device is seen with a later version. Told by the features it announces
    # alone (OLD_FEATURE, NEW_FEATURE); any other client of the account has
    # neither and is not spoken of. It names its OMEMO device itself
    # (<info/>, which 1.3 answers for any device of the account), else the
    # device last seen sending from that resource is meant; one that cannot be
    # named is not told.
    method CheckVersions {args} {
        set h [$self Handle]
        if {$h eq "" || [catch {$self Me} me]} return
        set mine ""
        catch {set mine [jid resource [$client cget -jid]]}
        set old {}
        dict for {res entry} [$client presence resources -jid $me] {
            if {$res eq "" || $res eq $mine} continue
            set features [dict getdef [dict getdef $entry client {}] features {}]
            if {$NEW_FEATURE in $features} {
                $self NoteCurrent $me/$res
            } elseif {$OLD_FEATURE in $features} {
                dict set old $me/$res 1
            }
        }
        set asked $OldAsked
        set OldAsked $old
        dict for {jid _} $old {
            if {[dict exists $asked $jid]} continue
            $client iq request -type get -to $jid -timeout $INFO_TIMEOUT_MS \
                -payload [j info -ns $NS] -command [mymethod OnOldInfo $jid]
        }
    }

    method OnOldInfo {jid stanza} {
        set h [$self Handle]
        # Gone, or on another version, since it was asked.
        if {$h eq "" || ![dict exists $OldAsked $jid]} return
        set dev ""
        if {[xsearch $stanza -get @type] eq "result"} {
            set dev [xsearch $stanza info -ns $NS -get @device]
        }
        if {$dev eq ""} { set dev [$h deviceAt [jid resource $jid]] }
        if {![::xmpp::client::omemo::isDeviceId $dev] || $dev == [$h device_id]
                || ![$h mayBeOwn $dev]} return
        set dev [expr {$dev + 0}]
        set told [$self Outdated]
        if {[dict exists $told $dev]} return
        dict set told $dev [jid resource $jid]
        $self StorePut outdated [lrange $told end-[expr {2 * $OUTDATED_MAX - 1}] end]
        jlog inform "history: our device $dev runs a version before 1.4.0"
        $client emit history <DeviceOutdated> -device $dev -jid $jid \
            -label [$h device_label -jid [$h account_jid] -device $dev]
    }

    # Our device at $jid is on a later version: told again should it go back.
    method NoteCurrent {jid} {
        set told [$self Outdated]
        if {![dict size $told]} return
        set res [jid resource $jid]
        set dev [dict getdef $Devs $jid ""]
        set kept [dict filter $told script {d r} { expr {$r ne $res && $d ne $dev} }]
        if {[dict size $kept] != [dict size $told]} { $self StorePut outdated $kept }
    }

    method Outdated {} {
        set told [$self StoreGet outdated]
        if {[catch {dict size $told}]} { return {} }
        return $told
    }

    # A device of ours the user just verified is asked.
    method OnTrust {args} {
        if {[catch {$self Me} me] || [dict getdef $args -jid ""] ne $me
                || [dict getdef $args -state ""] ne "trusted"} return
        $self Kick
    }

    # The holder's user said yes (a holder before 1.4.0): its JID is asked
    # again now. From any other full JID of ours this does no more than
    # that.
    method OnReady {stanza} {
        set from [xsearch $stanza -get @from]
        if {![$self IsOwnDevice $from]} { ::tacky::xmpp::fail forbidden }
        $client iq respond -for $stanza
        set full [jid norm $from]
        dict unset Deaf $full
        $self Kick
    }

    method Soon {ms} {
        if {$Timer ne ""} return
        set Timer [tacky::clock after $ms [mymethod Pump]]
    }

    # Something changed that may have brought a device to ask: the next
    # look is NEXT_MS away, not the rest of a wait for nobody.
    method Kick {} {
        set Idle 0
        tacky::clock after cancel $Timer
        set Timer [tacky::clock after $NEXT_MS [mymethod Pump]]
    }

    tackymethod ask {args} {
        set h [$self Handle]
        if {$h eq ""} { error "This device has no OMEMO identity yet" }
        if {![$self On]} { error "Asking other devices for messages is turned off" }
        set Prefer [dict getdef $args -jid ""]
        set n [llength [$self Wanted "" $ASK_MAX $Prefer]]
        tacky::clock after cancel $Timer
        set Timer ""
        set Idle 0
        # A device let be for a while is asked all the same.
        set Deaf {}
        $self Pump
        return $n
    }

    tackymethod pull {args} {
        set h [$self Handle]
        if {$h eq ""} { error "This device has no OMEMO identity yet" }
        if {![$self On]} { error "Asking other devices for messages is turned off" }
        $self Pulls
        set Pull {}
        $self StorePut pull $Pull
        tacky::clock after cancel $Timer
        set Timer ""
        set Idle 0
        set Deaf {}
        $self Pump
        return ""
    }

    # Up to $limit messages this device cannot read and has not asked $jid
    # for ("" for any device): {chat id origin from resource occupant}
    # each, newest first; only $chatOnly's when given.
    method Wanted {jid limit {chatOnly ""}} {
        set asked [dict getdef $Asked $jid {}]
        set out {}
        set wide [expr {$chatOnly eq "" ? $limit + [dict size $asked] : 2000}]
        foreach m [$client message messagestore unreadableList $wide] {
            lassign $m chat id origin sender
            if {$chatOnly ne "" && $chat ne $chatOnly} continue
            if {[dict exists $asked [Key $chat $id $origin]]} continue
            lappend out $m
            if {[llength $out] >= $limit} break
        }
        return $out
    }

    # The pulls, read from the module store once.
    method Pulls {} {
        if {!$PullRead} {
            set PullRead 1
            set raw [$self StoreGet pull]
            set Pull {}
            if {![catch {dict size $raw}]} {
                dict for {dev p} $raw {
                    if {![::xmpp::client::omemo::isDeviceId $dev] || [catch {dict get $p state} st]
                            || $st ni {list chats done} || [catch {dict get $p end} end]
                            || ![string is entier -strict $end]} continue
                    dict set Pull $dev $p
                }
            }
            if {[$self StoreGet relisted] ne "1"} {
                set again 0
                dict for {dev p} $Pull {
                    # A pull still walking its queue (chats) began it from
                    # a list that may have been cut as well; walked again,
                    # the chats it holds already are passed over (OnChats,
                    # transferHeld) and a row twice is not kept twice.
                    if {[dict get $p state] in {done chats} && [dict get $p end] >= $PULL_RELIST_SINCE} {
                        dict unset Pull $dev
                        set again 1
                        jlog inform "history: the pull of our device $dev is begun again (its list may have ended early)"
                    }
                }
                if {$again} { $self StorePut pull $Pull }
                $self StorePut relisted 1
            }
        }
        return $Pull
    }

    method SavePull {dev p} {
        $self Pulls
        dict set Pull $dev $p
        $self StorePut pull $Pull
    }

    # Whether there is a pull to go on with for device $dev ("" for a
    # device not known yet: whether any verified device has one).
    method PullWaits {h dev} {
        set pulls [$self Pulls]
        if {$dev ne ""} {
            return [expr {[dict getdef [dict getdef $pulls $dev {}] state new] ne "done"}]
        }
        foreach row [$h trust_list -jid [$h account_jid]] {
            set d [dict get $row device]
            if {![$self Verified $h $d]} continue
            if {[dict getdef [dict getdef $pulls $d {}] state new] ne "done"} { return 1 }
        }
        return 0
    }

    # Our devices online that speak this: {full-JID show} each.
    method OnlineDevices {} {
        set out {}
        set me [$self Me]
        set mine ""
        catch {set mine [jid resource [$client cget -jid]]}
        dict for {res entry} [$client presence resources -jid $me] {
            if {$res eq "" || $res eq $mine} continue
            set info [dict getdef $entry client {}]
            if {$info eq "" || $NS ni [dict getdef $info features {}]} continue
            lappend out [list $me/$res [dict getdef $entry show ""]]
        }
        return $out
    }

    # The devices to ask, in order: our devices online that speak this,
    # not deaf, and the user verified here -- one whose device is not
    # known yet (it says so in <info/>) only while a verified device of
    # ours is not matched to any askable one; none at all while none is
    # verified. A deaf resource matches nothing: one that claimed a
    # device and was dropped does not keep that device's own resource
    # from being asked. Present ones first (away, xa, dnd after), then
    # the one that was active last.
    method Candidates {} {
        set h [$self Handle]
        if {$h eq ""} { return {} }
        set verified {}
        foreach row [$h trust_list -jid [$h account_jid]] {
            if {[$self Verified $h [dict get $row device]]} {
                dict set verified [dict get $row device] [dict get $row last_active]
            }
        }
        if {![dict size $verified]} { return {} }
        set online [$self OnlineDevices]
        set now [$self Now]
        set unmatched [dict keys $verified]
        foreach o $online {
            set jid [lindex $o 0]
            if {[dict getdef $Deaf $jid 0] > $now} continue
            set dev [dict getdef $Devs $jid ""]
            set unmatched [lsearch -all -inline -not -exact $unmatched $dev]
        }
        set out {}
        foreach o $online {
            lassign $o jid show
            if {[dict getdef $Deaf $jid 0] > $now} continue
            set dev [dict getdef $Devs $jid ""]
            if {$dev eq ""} {
                if {![llength $unmatched]} continue
                set last -1
            } elseif {![dict exists $verified $dev]} {
                continue
            } else {
                set last [dict get $verified $dev]
            }
            lappend out [list $jid [expr {$show in {away xa dnd}}] $last]
        }
        lmap o [lsort -integer -index 1 [lsort -integer -decreasing -index 2 $out]] { lindex $o 0 }
    }

    # One step: the next device that may have something is asked; nothing
    # while a query is out.
    method Pump {} {
        set Timer ""
        set h [$self Handle]
        if {$Out ne "" || ![$self On] || $h eq ""} return
        foreach jid [$self Candidates] {
            set dev [dict getdef $Devs $jid ""]
            if {![llength [$self Wanted $jid 1]] && ![$self PullWaits $h $dev]} continue
            set Idle 0
            if {$dev eq ""} {
                set Out [dict create rid "" jid $jid device "" kind info]
                $client iq request -type get -to $jid -timeout $INFO_TIMEOUT_MS \
                    -payload [j info -ns $NS] -command [mymethod OnInfoAnswer $jid]
                return
            }
            if {[$self Next $h $jid $dev]} return
        }
        # Nobody to ask now. While there is something to ask for, look
        # again: a device of ours may come online, its caps arrive or its
        # deafness end. RETRY_MAX times, counted from the last catch-up,
        # session start, `ask` or query.
        if {$Idle < $RETRY_MAX && ([llength [$self Wanted "" 1]] || [$self PullWaits $h ""])} {
            incr Idle
            $self Soon $RETRY_MS
        }
    }

    # The query to $jid ends; $ms (DEAF_MS by default, 0 for none) it is
    # not asked again.
    method Drop {jid {ms ""}} {
        if {$ms eq ""} { set ms $DEAF_MS }
        if {$ms > 0} { dict set Deaf $jid [expr {[$self Now] + $ms}] }
        set Out ""
        $self Soon $NEXT_MS
    }

    method OnInfoAnswer {jid stanza} {
        if {$Out eq "" || [dict get $Out jid] ne $jid || [dict get $Out kind] ne "info"} return
        set h [$self Handle]
        set dev [xsearch $stanza info -ns $NS -get @device]
        if {$h eq "" || [xsearch $stanza -get @type] ne "result" || ![$self Verified $h $dev]} {
            $self Drop $jid [expr {[TimedOut $stanza] ? $LATE_MS : $DEAF_MS}]
            return
        }
        dict set Devs $jid $dev
        set Out ""
        if {![$self Next $h $jid $dev]} { $self Soon $NEXT_MS }
    }

    # The next question for our device $dev at $jid, sent: 1, or 0 when
    # there is none. First the messages this device cannot read, by ids;
    # then the pull of that holder.
    method Next {h jid dev} {
        if {![$self Verified $h $dev]} {
            dict unset Devs $jid
            return 0
        }
        set wanted {}
        if {$Prefer ne ""} {
            set wanted [$self Wanted $jid $ASK_MAX $Prefer]
            if {![llength $wanted]} { set Prefer "" }
        }
        if {![llength $wanted]} { set wanted [$self Wanted $jid $ASK_MAX] }
        if {[llength $wanted]} {
            # Each key names the sender its message came from: {from_jid
            # from_resource occupant_id}.
            set asked {}
            set body ""
            foreach m $wanted {
                lassign $m chat id origin sender
                dict set asked [Key $chat $id $origin] [lrange $m 3 5]
                append body [::tacky::core::xml::write \
                    [j msg -ns $NS -chat $chat -id $id -origin $origin -from $sender]]
            }
            if {![$self Send $h $jid $dev $body [dict create kind ids asked $asked]]} { return 0 }
            # Asked now, whatever comes of it: the same question is not
            # put to this device twice in a session.
            dict set Asked $jid [dict merge [dict getdef $Asked $jid {}] $asked]
            return 1
        }
        set p [dict getdef [$self Pulls] $dev ""]
        if {$p eq ""} {
            set p [dict create end [tacky::clock microseconds] state list after "" \
                queue {} found {} total 0 done 0 kept 0]
            $self SavePull $dev $p
        }
        set end [dict get $p end]
        switch -- [dict get $p state] {
            list {
                set body [::tacky::core::xml::write [j chats -ns $NS \
                    -end [::tacky_backup::Stamp $end] -after [dict getdef $p after ""] -max $CHATS_MAX \
                    -all true]]
                return [$self Send $h $jid $dev $body [dict create kind chats]]
            }
            chats {
                set queue [dict getdef $p queue {}]
                if {![llength $queue]} {
                    $self PullDone $dev $p
                    return 0
                }
                lassign [lindex $queue 0] chat cursor
                set rid [binary encode hex [tacky::crypto::random 16]]
                set body [::tacky::core::xml::write [j query -ns $NS_MAM -queryid $rid {
                    j x -ns $NS_FORM -type submit {
                        j field -var FORM_TYPE -type hidden { j value -body $NS_MAM }
                        j field -var with { j value -body $chat }
                        j field -var end { j value -body [::tacky_backup::Stamp $end] }
                    }
                    j set -ns $NS_RSM {
                        j max -body $PAGE_MAX
                        j before -body $cursor
                    }
                }]]
                return [$self Send $h $jid $dev $body \
                    [dict create kind range chat $chat end $end cursor $cursor] $rid]
            }
        }
        return 0
    }

    # The <ask/> around $body sealed to our device $dev and sent to $jid;
    # Out is $out with the query's own fields. 0 when it cannot be sealed
    # (no seal key of the device's that verifies).
    method Send {h jid dev body out {rid ""}} {
        if {$rid eq ""} { set rid [binary encode hex [tacky::crypto::random 16]] }
        # The page is sealed to this one-time key; its secret lives in Out
        # until the query ends.
        lassign [tacky::crypto::generate_keypair] secret pub
        set text [Padded $ASK_PAD [list apply {{ns nsSce rid key body fill} {
            set pad [::tacky::core::xml::write [j rpad -ns $nsSce -body $fill]]
            string cat "<ask xmlns='$ns' id='$rid' key='$key'>" $body $pad "</ask>"
        }} $NS $NS_SCE $rid [binary encode base64 $pub] $body]]
        set envelope [$self Seal $h $dev $rid $text]
        if {$envelope eq ""} {
            $self Drop $jid
            return 0
        }
        set Out [dict merge $out [dict create rid $rid jid $jid device $dev secret $secret]]
        $client iq request -type set -to $jid -timeout $ANSWER_TIMEOUT_MS \
            -payload [j query -ns $NS -id $rid { j #as-is $envelope }] \
            -command [mymethod OnPage $rid]
        return 1
    }

    # What was asked by ids in the query that is out is asked again later.
    method Unask {} {
        if {[dict getdef $Out kind ""] ne "ids"} return
        set jid [dict get $Out jid]
        set mine [dict getdef $Asked $jid {}]
        dict for {key -} [dict get $Out asked] { dict unset mine $key }
        dict set Asked $jid $mine
    }

    method OnPage {rid stanza} {
        if {$Out eq "" || [dict get $Out rid] ne $rid} return
        set jid [dict get $Out jid]
        set dev [dict get $Out device]
        set h [$self Handle]
        set secret [dict get $Out secret]
        set node [lindex [xsearch $stanza page -ns $NS] 0]
        set sealed [expr {$node eq "" ? "" : [lindex [xsearch $node sealed -ns $NS_SEALED1] 0]}]
        if {$h eq "" || [xsearch $stanza -get @type] ne "result" || $sealed eq ""
                || [catch {jid norm [xsearch $stanza -get @from]} from] || $from ne $jid
                || [xsearch $node -get @id] ne $rid
                || [catch {$self Unseal $h $rid $sealed $secret} opened]
                || [lindex $opened 0] != $dev
                || ![$self Verified $h $dev]
                || [catch {::tacky::core::xml::parse [lindex $opened 1]} told]
                || [dict get $told tag] ne "told" || [dict get $told ns] ne $NS
                || [xsearch $told -get @id] ne $rid
                || [catch {
                    set gz [binary decode base64 -strict [xsearch $told gz -get body]]
                    ::tacky::core::xml::parse [encoding convertfrom -profile strict utf-8 \
                        [Gunzip $gz $INFLATE_BYTES]]
                } doc]
                || [dict get $doc tag] ne "answer" || [dict get $doc ns] ne $NS} {
            # Its user has not said yes yet (a holder before 1.4.0): it is
            # asked again in a while, or when it says <ready/>.
            if {[xsearch $stanza -get @type] eq "error" && [xsearch $stanza error pending -ns $NS] ne ""} {
                $self Unask
                if {![dict exists $WaitingFor $dev]} {
                    dict set WaitingFor $dev 1
                    $client emit history <Waiting> -device $dev
                }
                $self Drop $jid $PENDING_MS
                return
            }
            jlog inform "history: our device at $jid gave no answer to keep"
            # Its <info/> claim did not hold (or cannot be told from one
            # that did not): forgotten, it is asked which device it is again.
            dict unset Devs $jid
            # An answer that did not come in time: what it was asked is
            # asked of it again a minute later.
            if {[TimedOut $stanza]} {
                $self Unask
                $self Drop $jid $LATE_MS
                return
            }
            # One that answered us enough this hour is let be for the hour.
            if {[xsearch $stanza error resource-constraint] ne ""} {
                $self Unask
                $self Drop $jid $BOUND_MS
                return
            }
            $self Drop $jid
            return
        }
        dict unset WaitingFor $dev
        set out $Out
        set Out ""
        switch -- [dict get $out kind] {
            ids { $self OnIds $out $doc }
            range { $self OnRange $out $doc }
            chats { $self OnChats $out $doc }
        }
    }

    # The rows of an answer's results, as the backup reads a record.
    method Rows {doc} {
        set me [$self Me]
        set rows {}
        xsearch $doc result -ns $NS_MAM -script el {
            set row ""
            catch {set row [::tacky_backup::RowFromResult $el $me]}
            if {$row ne ""} { lappend rows $row }
        }
        return $rows
    }

    # $rows from our device $dev kept (messagestore adoptAllTransferred)
    # and their chats told as a catch-up tells them: the read mark no
    # further than markTransferredRead moves it, the chat list, and
    # message <CatchupDone> with the count, on which a host reads an open
    # chat's page again. How many were kept; an error is the store's.
    method Keep {rows dev jid} {
        if {![llength $rows]} { return 0 }
        set stamps [$client message messagestore adoptAllTransferred $rows $dev]
        set count 0
        set chats {}
        set kept {}
        foreach row $rows at $stamps {
            if {$at eq ""} continue
            incr count
            set chat [dict get $row chat_jid]
            if {$at > [dict getdef $chats $chat 0]} { dict set chats $chat $at }
            dict incr kept $chat
        }
        dict for {chat ts} $chats {
            catch {$client message messagestore markTransferredRead $chat $ts}
            catch {$client chats OnMessage $chat $ts}
            catch {$client chatlist EmitEntry $chat}
            set Telling 1
            try {
                $client emit message <CatchupDone> -jid $chat -count [dict get $kept $chat]
            } finally {
                set Telling 0
            }
        }
        if {$count} {
            jlog inform "history: $count messages kept from our device $dev"
            $client emit history <Received> -count $count -chats [dict keys $chats] -device $dev \
                -jid [jid bare $jid]
        }
        return $count
    }

    method OnIds {out doc} {
        set jid [dict get $out jid]
        set dev [dict get $out device]
        set asked [dict get $out asked]
        set rows {}
        # What the answer named, as a result or as missing.
        set answered {}
        foreach row [$self Rows $doc] {
            # Only what was asked for is kept: a device answers questions,
            # it does not get to add to the store what it likes.
            set hit ""
            set chat [dict get $row chat_jid]
            set origin [dict get $row origin_id]
            foreach key [list [Key $chat [dict get $row server_id] $origin] \
                    [Key $chat [dict get $row server_id] ""] [Key $chat "" $origin]] {
                if {[dict exists $asked $key]} { set hit $key; break }
            }
            # A row the holder has no stanza-id for (its own send before a
            # catch-up filled it) is matched by its origin-id alone, and
            # takes the stanza-id we asked by.
            if {$hit eq "" && [dict get $row server_id] eq "" && $origin ne ""} {
                dict for {key -} $asked {
                    lassign $key kc ks ko
                    if {$kc eq $chat && $ko eq $origin} {
                        set hit $key
                        dict set row server_id $ks
                        break
                    }
                }
            }
            if {$hit eq ""} continue
            dict set answered $hit 1
            lappend rows $row
        }
        xsearch $doc missing -ns $NS -script m {
            set key [Key {*}[xsearch $m -get {@chat @id @origin}]]
            if {[dict exists $asked $key]} { dict set answered $key 1 }
        }
        # What the holder named in neither list it left out for the size of
        # its answer: asked of it again in a later query. An answer that
        # names nothing it was asked would have the same asked forever: the
        # device is let be a while instead.
        if {![dict size $answered]} {
            jlog inform "history: our device at $jid answered nothing it was asked"
            $self Drop $jid
            return
        }
        set mine [dict getdef $Asked $jid {}]
        dict for {key -} $asked {
            if {![dict exists $answered $key]} { dict unset mine $key }
        }
        dict set Asked $jid $mine
        if {[catch {$self Keep $rows $dev $jid} count]} {
            # The store's fault, not the device's: it stays askable.
            jlog warn "history: the messages from our device $dev were not kept: $count"
        }
        $self Soon $NEXT_MS
    }

    method OnChats {out doc} {
        set jid [dict get $out jid]
        set dev [dict get $out device]
        set p [dict getdef [$self Pulls] $dev ""]
        if {$p eq "" || [dict get $p state] ne "list"} {
            $self Soon $NEXT_MS
            return
        }
        set found [dict getdef $p found {}]
        set after [dict getdef $p after ""]
        set listed [dict getdef $p listed 0]
        set last $after
        # Every chat the holder told, the ones it hands nothing of among
        # them (count 0, a holder since 1.4.0 asked with `all`): the
        # message module asks the server's archive for those of them it
        # has no row of (message.tcl KnownChats), so a chat no roster and
        # no read point names is listed too.
        set known {}
        xsearch $doc chat -ns $NS -script c {
            lassign [xsearch $c -get {@jid @count @last}] chat count stamp
            set us [::tacky_backup::ParseStamp $stamp]
            if {$chat eq "" || [string length $chat] > 3071 || ![string is entier -strict $count]
                    || $us eq ""} continue
            if {[llength $known] < 2 * $CHATS_MAX} { lappend known $chat $us }
            incr listed
            # The list goes on after the last name told, in its order, one
            # of count 0 too: a page of nothing but those is not the end
            # (issue #89).
            if {[string compare $chat $last] > 0} { set last $chat }
            if {$count < 1 || [llength $found] >= $PULL_CHATS_MAX} continue
            lappend found [list $chat $count $us]
        }
        if {[llength $known] && [catch {$client message KnownChats $known} err]} {
            jlog warn "history: the chats our device $dev told were not looked at: $err"
        }
        set complete [expr {[xsearch $doc fin -ns $NS_MAM -get @complete] eq "true"}]
        if {!$complete && $last ne $after && [llength $found] < $PULL_CHATS_MAX
                && $listed < $PULL_LISTED_MAX} {
            dict set p found $found
            dict set p after $last
            dict set p listed $listed
            $self SavePull $dev $p
            $self Soon $NEXT_MS
            return
        }
        # The chats to walk: those the holder has more of than this device
        # holds, the ones with the newest messages first.
        set end [dict get $p end]
        set queue {}
        set store [list $client message messagestore]
        foreach f [lsort -integer -decreasing -index 2 $found] {
            lassign $f chat count
            if {[catch {{*}$store transferHeld $chat $end} held] || $held >= $count} continue
            lappend queue [list $chat ""]
        }
        set p [dict create end $end state chats queue $queue total [llength $queue] done 0 \
            kept [dict getdef $p kept 0]]
        $self SavePull $dev $p
        if {![llength $queue]} {
            $self PullDone $dev $p
        } else {
            $client emit history <Progress> -device $dev -done 0 -total [llength $queue] -kept [dict get $p kept]
        }
        $self Soon $NEXT_MS
    }

    method PullDone {dev p} {
        dict set p state done
        dict set p queue {}
        $self SavePull $dev $p
        jlog inform "history: the history of our device $dev is in, [dict getdef $p kept 0] messages kept"
        $client emit history <Pulled> -device $dev -kept [dict getdef $p kept 0]
    }

    method OnRange {out doc} {
        set jid [dict get $out jid]
        set dev [dict get $out device]
        set chat [dict get $out chat]
        set end [dict get $out end]
        # Only the chat asked for, and nothing after the pull began: what
        # came since is this device's own to read.
        set rows {}
        foreach row [$self Rows $doc] {
            if {[dict get $row chat_jid] ne $chat || [dict get $row timestamp] > $end} continue
            lappend rows $row
        }
        if {[catch {$self Keep $rows $dev $jid} count]} {
            jlog warn "history: the messages from our device $dev were not kept: $count"
            $self Soon $NEXT_MS
            return
        }
        set p [dict getdef [$self Pulls] $dev ""]
        if {$p eq "" || [dict get $p state] ne "chats"
                || [lindex [dict getdef $p queue {}] 0 0] ne $chat} {
            $self Soon $NEXT_MS
            return
        }
        set fin [lindex [xsearch $doc fin -ns $NS_MAM] 0]
        set complete [expr {$fin eq "" || [xsearch $fin -get @complete] eq "true"}]
        set first [if {$fin ne ""} {xsearch $fin set first -get body}]
        set cursor [dict get $out cursor]
        dict incr p kept $count
        set queue [dict get $p queue]
        # The walk goes on from the page's older end; a page that does not
        # move it (or names no end) ends the chat, so no holder keeps this
        # device asking in place.
        if {!$complete && [regexp {^[0-9]{1,19}$} $first] && ($cursor eq "" || $first < $cursor)} {
            lset queue 0 [list $chat $first]
            dict set p queue $queue
            $self SavePull $dev $p
        } else {
            dict set p queue [lrange $queue 1 end]
            dict incr p done
            $self SavePull $dev $p
            $client emit history <Progress> -device $dev -done [dict get $p done] \
                -total [dict get $p total] -kept [dict get $p kept]
            if {![llength [dict get $p queue]]} { $self PullDone $dev $p }
        }
        $self Soon $NEXT_MS
    }
}
