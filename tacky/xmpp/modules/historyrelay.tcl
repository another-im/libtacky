# tacky_historyrelay - messages a device cannot read, asked of another
# device of the account that the user verified, and handed over without a
# question (urn:tacky:history-relay:0, docs/protocol/history-relay-0.md).
# One per account.
#
# historytransfer.tcl hands a device everything at once, on the word of two
# people at two screens. This is the other half: once the user verified a
# device of theirs (OMEMO's own verification, on both sides), that device
# is answered when it asks for messages by their ids, a few at a time, and
# nobody is asked anything. A device nobody verified is told nothing.
#
# Every stanza is an iq between two full JIDs of the account; one from any
# other bare JID is refused.
#
#   asker -> holder   <info xmlns=NS/>                       (iq get)
#   holder -> asker   <info xmlns=NS device='D'/>
#
# which OMEMO device the holder is: the asker needs it to seal to, and
# takes it on no more than that -- the answer's signature is what counts.
#
#   asker -> holder   <request xmlns=NS id='R'><sealed xmlns='urn:tacky:sealed:1' .../></request>   (iq set)
#   holder -> asker   <relay xmlns=NS id='R'><sealed xmlns='urn:tacky:sealed:1' .../></relay>       (the result)
#
# R is the asker's, 32 hex digits. Both envelopes are pte_seal.tcl's under
# the context {NS R}, signed by the sender's OMEMO identity. The request
# is sealed to the holder's seal key alone (urn:tacky:drafts-keys:0,
# checked under the identity OMEMO pinned for it); the answer to `key`, a
# one-time X25519 key the asker drew for this request and forgets when it
# ends, so a kept answer cannot be opened later. The request's text:
#   <ask xmlns=NS id='R' key='B64'>
#     <msg chat='JID' id='STANZA-ID' origin='ORIGIN-ID' from='JID'/>...
#   </ask>
# at most ASK_MAX of them; the answer's:
#   <told xmlns=NS id='R'>
#     <result xmlns='urn:xmpp:mam:2' ...>...</result>...     (as a transfer's record)
#     <missing chat='JID' id='STANZA-ID' origin='ORIGIN-ID'/>...
#   </told>
# a <result/> for each message the holder read and may hand over
# (messagestore transferLookup: OMEMO, never a secret chat's), <missing/>
# for the rest. A holder that would write more than TOLD_BYTES leaves the
# rest out, named in neither list: they are asked for again.
#
# The holder answers only a device of ours that the user verified, whose
# request is signed under the key pinned for it and is no older than
# FRESH_MS; anything else is <forbidden/>, with nothing said of why. It
# answers at most REQUESTS_MAX requests and MESSAGES_MAX messages in
# WINDOW_MS per device. The setting `history_relay` "0" turns the answering
# off (the asking too).
#
# The asker asks after a catch-up stored something, and when told to
# (`ask`): the messages its runs count and its placeholders, newest first,
# of one device at a time -- an own device online that speaks this, that
# the user verified here. It keeps what comes as a transfer's rows are
# kept (messagestore adoptTransferred: in place of the run, marked
# `transferred_from` with the holder's device id, no sender_fp). What a device said it has not, or left
# out, is not asked of it again in this session.
#
# Tacky API (historyrelay):
#   ask                        ask now; -> how many messages are asked for
#   <Relayed>  -count N -chats L     messages kept from one answer

snit::type tacky_historyrelay {
    option -client -readonly yes

    typevariable NS urn:tacky:history-relay:0
    typevariable NS_SEALED1 urn:tacky:sealed:1
    typevariable SETTING history_relay
    # The most messages one request names, and the most an answer's text
    # holds before the rest is left for the next request.
    typevariable ASK_MAX 50
    typevariable TOLD_BYTES 131072
    # What the texts are padded to (XEP-0420's <rpad/>, last child): the
    # server learns their sizes in these steps, not the count.
    typevariable NS_SCE urn:xmpp:sce:1
    typevariable ASK_PAD 1024
    typevariable TOLD_PAD 16384
    # How old a request may be, and what one device is answered in a window.
    typevariable FRESH_MS 300000
    typevariable WINDOW_MS 3600000
    typevariable REQUESTS_MAX 120
    typevariable MESSAGES_MAX 5000
    typevariable INFO_TIMEOUT_MS 5000
    typevariable ANSWER_TIMEOUT_MS 60000
    # How long after a catch-up the asking starts, and between two requests.
    typevariable START_MS 3000
    typevariable NEXT_MS 500

    variable client
    # The asker: the request that is out, "" for none: {rid R jid J device D
    # asked {key ...}}.
    variable Out ""
    variable Timer ""
    # device JID -> {key 1 ...}: what was asked of it in this session.
    variable Asked {}
    # Devices that refused, or answered nothing usable, in this session.
    variable Deaf {}
    # The holder: device id -> {requests {ms ...} messages {{ms n} ...}}.
    variable Served {}
    # Request ids answered, the last few hundred: a request is answered once.
    variable Seen {}
    # 1 while this module tells a chat what it kept (message <CatchupDone>).
    variable Telling 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client iq handler set $NS [mymethod OnRequest]
        $client iq handler get $NS [mymethod OnInfo]
        $client caps addFeature $NS
        $client bus subscribe $self message:<CatchupDone> [mymethod OnCatchup]
    }

    destructor {
        catch {$client iq unhandler set $NS}
        catch {$client iq unhandler get $NS}
        catch {$client bus unsubscribe $self}
        catch {after cancel $Timer}
    }

    # -- what both sides need ------------------------------------------------

    method Handle {} {
        if {[catch {$client omemo handle} h]} { return "" }
        return $h
    }

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    method On {} {
        expr {[catch {$client setting get -key $SETTING} v] || $v ne "0"}
    }

    method IsOwnDevice {from} {
        if {$from eq "" || [catch {jid norm $from} full]} { return 0 }
        if {[string first / $full] < 0 || [jid bare $full] ne [$self Me]} { return 0 }
        if {![catch {jid norm [$client cget -jid]} mine] && $mine eq $full} { return 0 }
        return 1
    }

    # Whether the user verified our device $dev here.
    method Verified {h dev} {
        expr {[::xmpp::client::omemo::isDeviceId $dev] && $dev != [$h device_id]
            && [::tacky_pte_seal::OwnDeviceVerified $h [$h account_jid] $dev]}
    }

    # The text sealed to our device $dev under the request $rid: to its
    # seal key, "" when it has none that verifies, or to $pub when given
    # (the request's one-time key, for the answer).
    method Seal {h dev rid text {pub ""}} {
        if {$pub eq ""} { set pub [$client pte_seal VerifiedKey $h $dev] }
        if {$pub eq ""} { return "" }
        ::xmpp::client::pte_seal::seal [list $NS $rid] [clock microseconds] $text \
            [list [list $dev $pub]] $h $NS_SEALED1
    }

    # What a sealed envelope under $rid holds: {device text stamp}, an error
    # when it is not signed by a device of ours under its pinned key or not
    # sealed to this one: to its seal key, or to the one-time key whose
    # secret is $priv when given (an answer).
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

    proc Key {chat id origin} { list $chat $id $origin }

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

    # -- the holder ------------------------------------------------------------

    method OnInfo {stanza} {
        if {![$self IsOwnDevice [xsearch $stanza -get @from]]} { ::tacky::xmpp::fail forbidden }
        set h [$self Handle]
        if {$h eq "" || ![$self On]} { ::tacky::xmpp::fail service-unavailable }
        $client iq respond -for $stanza -payload [j info -ns $NS -device [$h device_id]]
    }

    # Whether device $dev may be answered $n more messages now; counted when so.
    method Allow {dev n} {
        set now [clock milliseconds]
        set since [expr {$now - $WINDOW_MS}]
        set s [dict getdef $Served $dev {requests {} messages {}}]
        set requests [lmap at [dict get $s requests] { if {$at <= $since} continue; set at }]
        set messages [lmap m [dict get $s messages] { if {[lindex $m 0] <= $since} continue; set m }]
        set told 0
        foreach m $messages { incr told [lindex $m 1] }
        if {[llength $requests] >= $REQUESTS_MAX || $told + $n > $MESSAGES_MAX} {
            dict set Served $dev [dict create requests $requests messages $messages]
            return 0
        }
        lappend requests $now
        lappend messages [list $now $n]
        dict set Served $dev [dict create requests $requests messages $messages]
        return 1
    }

    method OnRequest {stanza} {
        set from [xsearch $stanza -get @from]
        if {![$self IsOwnDevice $from]} { ::tacky::xmpp::fail forbidden }
        set node [lindex [xsearch $stanza request -ns $NS] 0]
        if {$node eq ""} { ::tacky::xmpp::fail bad-request }
        set rid [xsearch $node -get @id]
        set sealed [lindex [xsearch $node sealed -ns $NS_SEALED1] 0]
        if {![regexp {^[0-9a-f]{32}$} $rid] || $sealed eq ""} { ::tacky::xmpp::fail bad-request }
        set h [$self Handle]
        # One answer for everything that is not a verified device's fresh
        # request: what was wrong is nobody's to learn.
        if {$h eq "" || ![$self On] || [dict exists $Seen $rid]
                || [catch {$self Unseal $h $rid $sealed} opened]} { ::tacky::xmpp::fail forbidden }
        lassign $opened dev text ts
        if {![$self Verified $h $dev] || abs([clock microseconds] - $ts) > $FRESH_MS * 1000
                || [catch {::tacky::core::xml::parse $text} doc]
                || [dict get $doc tag] ne "ask" || [dict get $doc ns] ne $NS
                || [xsearch $doc -get @id] ne $rid
                || [catch {binary decode base64 -strict [xsearch $doc -get @key]} answerKey]
                || [string length $answerKey] != 32} { ::tacky::xmpp::fail forbidden }
        set asks {}
        xsearch $doc msg -script m {
            lassign [xsearch $m -get {@chat @id @origin @from}] chat id origin sender
            if {$chat eq "" || ($id eq "" && $origin eq "")} continue
            lappend asks [list $chat $id $origin $sender]
        }
        if {![llength $asks] || [llength $asks] > $ASK_MAX} { ::tacky::xmpp::fail forbidden }
        if {![$self Allow $dev [llength $asks]]} {
            ::tacky::xmpp::fail resource-constraint -text "asked too often"
        }
        dict set Seen $rid 1
        if {[dict size $Seen] > 512} { set Seen [dict remove $Seen [lindex [dict keys $Seen] 0]] }

        set me [$self Me]
        set store [list $client message messagestore]
        set bytes 0
        set results {}
        set missing {}
        foreach ask $asks {
            lassign $ask chat id origin sender
            set row [{*}$store transferLookup $chat $id $origin $sender]
            if {$row eq ""} {
                lappend missing $ask
                continue
            }
            set rid2 "local-[dict get $row timestamp]"
            foreach cand [list [dict get $row server_id] [dict get $row origin_id] [dict get $row own_id]] {
                if {$cand ne ""} { set rid2 $cand; break }
            }
            set el [::tacky_backup::Node result urn:xmpp:mam:2 [dict create id $rid2] "" [list \
                [::tacky_backup::Node forwarded urn:xmpp:forward:0 {} "" [list \
                    [::tacky_backup::Node delay urn:xmpp:delay \
                        [dict create stamp [::tacky_backup::Stamp [dict get $row timestamp]]]] \
                    [::tacky_backup::MessageElement $row $me]]] \
                [::tacky_backup::RowExtension $row]]]
            set n [string length [encoding convertto utf-8 [::tacky::core::xml::write $el]]]
            # The rest is asked for again; one message always goes.
            if {[llength $results] && $bytes + $n > $TOLD_BYTES} break
            incr bytes $n
            lappend results $el
        }
        set told [Padded $TOLD_PAD [list apply {{ns nsSce rid results missing fill} {
            ::tacky::core::xml::write [j told -ns $ns -id $rid {
                foreach el $results { j #as-is $el }
                foreach m $missing {
                    lassign $m chat id origin
                    j missing -chat $chat -id $id -origin $origin
                }
                j rpad -ns $nsSce -body $fill
            }]
        }} $NS $NS_SCE $rid $results $missing]]
        # To the request's one-time key, not to the asker's seal key: an
        # answer somebody kept is dead once the asker forgot the secret.
        set envelope [$self Seal $h $dev $rid $told $answerKey]
        jlog inform "historyrelay: [llength $results] messages to our device $dev, [llength $missing] it asked for are not here"
        $client iq respond -for $stanza -payload [j relay -ns $NS -id $rid { j #as-is $envelope }]
    }

    # -- the asker -------------------------------------------------------------

    method OnCatchup {args} {
        # Not what this module tells a chat itself (OnRelay).
        if {$Telling || ![dict getdef $args -count 0]} return
        $self Soon $START_MS
    }

    method Soon {ms} {
        if {$Timer ne ""} return
        set Timer [after $ms [mymethod Pump]]
    }

    tackymethod ask {args} {
        set h [$self Handle]
        if {$h eq ""} { error "This device has no OMEMO identity yet" }
        if {![$self On]} { error "Asking other devices for messages is turned off" }
        set n [llength [$self Wanted "" $ASK_MAX]]
        after cancel $Timer
        set Timer ""
        $self Pump
        return $n
    }

    # Up to $limit messages this device cannot read and has not asked $jid
    # for ("" for any device): {chat id origin from} each, newest first.
    method Wanted {jid limit} {
        set asked [dict getdef $Asked $jid {}]
        set out {}
        foreach m [$client message messagestore unreadableList [expr {$limit + [dict size $asked]}]] {
            lassign $m chat id origin sender
            if {[dict exists $asked [Key $chat $id $origin]]} continue
            lappend out $m
            if {[llength $out] >= $limit} break
        }
        return $out
    }

    # Our devices online that speak this and were not found deaf: full JIDs.
    method Candidates {} {
        set out {}
        set me [$self Me]
        set mine ""
        catch {set mine [jid resource [$client cget -jid]]}
        dict for {res entry} [$client presence resources -jid $me] {
            if {$res eq "" || $res eq $mine} continue
            set info [dict getdef $entry client {}]
            if {$info eq "" || $NS ni [dict getdef $info features {}]} continue
            if {[dict exists $Deaf $me/$res]} continue
            lappend out $me/$res
        }
        return $out
    }

    # One step: the next device that may have something, asked which device
    # it is; nothing while a request is out.
    method Pump {} {
        set Timer ""
        if {$Out ne "" || ![$self On] || [$self Handle] eq ""} return
        foreach jid [$self Candidates] {
            if {![llength [$self Wanted $jid 1]]} continue
            set Out [dict create rid "" jid $jid device "" asked {}]
            $client iq request -type get -to $jid -timeout $INFO_TIMEOUT_MS \
                -payload [j info -ns $NS] -command [mymethod OnInfoAnswer $jid]
            return
        }
    }

    method Drop {jid {deaf 1}} {
        if {$deaf} { dict set Deaf $jid 1 }
        set Out ""
        $self Soon $NEXT_MS
    }

    method OnInfoAnswer {jid stanza} {
        if {$Out eq "" || [dict get $Out jid] ne $jid || [dict get $Out rid] ne ""} return
        set h [$self Handle]
        set dev [xsearch $stanza info -ns $NS -get @device]
        if {$h eq "" || [xsearch $stanza -get @type] ne "result" || ![$self Verified $h $dev]} {
            $self Drop $jid
            return
        }
        set wanted [$self Wanted $jid $ASK_MAX]
        set rid [binary encode hex [tacky::crypto::random 16]]
        # The answer is sealed to this one-time key; its secret lives in
        # Out until the request ends.
        lassign [tacky::crypto::generate_keypair] secret pub
        set text [Padded $ASK_PAD [list apply {{ns nsSce rid key wanted fill} {
            ::tacky::core::xml::write [j ask -ns $ns -id $rid -key $key {
                foreach m $wanted {
                    lassign $m chat id origin sender
                    j msg -chat $chat -id $id -origin $origin -from $sender
                }
                j rpad -ns $nsSce -body $fill
            }]
        }} $NS $NS_SCE $rid [binary encode base64 $pub] $wanted]]
        set envelope [$self Seal $h $dev $rid $text]
        if {![llength $wanted] || $envelope eq ""} {
            $self Drop $jid
            return
        }
        set asked {}
        foreach m $wanted {
            lassign $m chat id origin
            dict set asked [Key $chat $id $origin] 1
        }
        set Out [dict create rid $rid jid $jid device $dev asked $asked secret $secret]
        # Asked now, whatever comes of it: the same question is not put to
        # this device twice in a session.
        dict set Asked $jid [dict merge [dict getdef $Asked $jid {}] $asked]
        $client iq request -type set -to $jid -timeout $ANSWER_TIMEOUT_MS \
            -payload [j request -ns $NS -id $rid { j #as-is $envelope }] \
            -command [mymethod OnRelay $rid]
    }

    method OnRelay {rid stanza} {
        if {$Out eq "" || [dict get $Out rid] ne $rid} return
        set jid [dict get $Out jid]
        set dev [dict get $Out device]
        set h [$self Handle]
        set secret [dict get $Out secret]
        set node [lindex [xsearch $stanza relay -ns $NS] 0]
        set sealed [expr {$node eq "" ? "" : [lindex [xsearch $node sealed -ns $NS_SEALED1] 0]}]
        if {$h eq "" || [xsearch $stanza -get @type] ne "result" || $sealed eq ""
                || [catch {jid norm [xsearch $stanza -get @from]} from] || $from ne $jid
                || [xsearch $node -get @id] ne $rid
                || [catch {$self Unseal $h $rid $sealed $secret} opened]
                || [lindex $opened 0] != $dev || ![$self Verified $h $dev]
                || [catch {::tacky::core::xml::parse [lindex $opened 1]} doc]
                || [dict get $doc tag] ne "told" || [dict get $doc ns] ne $NS
                || [xsearch $doc -get @id] ne $rid} {
            jlog inform "historyrelay: our device at $jid gave no answer to keep"
            $self Drop $jid
            return
        }
        set me [$self Me]
        set asked [dict get $Out asked]
        set rows {}
        xsearch $doc result -ns urn:xmpp:mam:2 -script el {
            set row ""
            catch {set row [::tacky_backup::RowFromResult $el $me]}
            if {$row eq ""} continue
            # Only what was asked for is kept: a device answers questions,
            # it does not get to add to the store what it likes.
            if {![dict exists $asked [Key [dict get $row chat_jid] [dict get $row server_id] [dict get $row origin_id]]]
                    && ![dict exists $asked [Key [dict get $row chat_jid] [dict get $row server_id] ""]]
                    && ![dict exists $asked [Key [dict get $row chat_jid] "" [dict get $row origin_id]]]} continue
            lappend rows $row
        }
        set Out ""
        set count 0
        set chats {}
        set kept {}
        if {[llength $rows] && ![catch {$client message messagestore adoptAllTransferred $rows $dev} stamps]} {
            foreach row $rows at $stamps {
                if {$at eq ""} continue
                incr count
                set chat [dict get $row chat_jid]
                if {$at > [dict getdef $chats $chat 0]} { dict set chats $chat $at }
                dict incr kept $chat
            }
        }
        dict for {chat ts} $chats {
            # T2: the history-transfer lane's read mark; without it the
            # mark stays (markOwnRead would read live unread messages).
            catch {$client message messagestore markTransferredRead $chat $ts}
            catch {$client chats OnMessage $chat $ts}
            catch {$client chatlist EmitEntry $chat}
            set Telling 1
            try {
                $client emit message <CatchupDone> -jid $chat -count [dict getdef $kept $chat 0]
            } finally {
                set Telling 0
            }
        }
        if {$count} {
            jlog inform "historyrelay: $count messages kept from our device $dev"
            $client emit historyrelay <Relayed> -count $count -chats [dict keys $chats]
        }
        $self Soon $NEXT_MS
    }
}
