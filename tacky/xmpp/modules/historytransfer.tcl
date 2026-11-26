# tacky_historytransfer - the end-to-end encrypted history of an account,
# handed from one of its devices to another (https://ns.another.im/history-transfer/0,
# docs/protocol/history-transfer-0.md). One per account.
#
# A device that signs in later cannot read what was encrypted before it had
# a key: the archive hands it the messages and OMEMO opens none of them
# (the runs of unreadable messages, messagestore absorbUnreadable). A device
# of ours that read them holds them in clear in its store, so it can hand
# them over, encrypted to the new device's key alone. Both people at the
# two screens are one person, and both screens must say yes.
#
# The device that wants the history is the receiver, the one that has it
# the sender. Every stanza is an iq of type set between two full JIDs of
# the account; one from any other bare JID is refused.
#
#   receiver -> sender   <request xmlns=NS sid='S' device='R' commit='B64'/>
#   sender   -> receiver <accepted xmlns=NS sid='S' device='D' key='B64'/>  (the result)
#   receiver -> sender   <reveal xmlns=NS sid='S' key='B64'/>
#
# S is the receiver's, 32 hex digits; R and D are the two OMEMO device ids.
# Each side draws an X25519 key for this transfer alone. The receiver
# commits to its key in <request/> (commit = SHA-256 of NS 0 "commit" 0 S 0
# R 0 key), learns the sender's in <accepted/>, and only then reveals its
# own, which the sender checks against the commitment: neither side's key
# can be chosen after seeing the other's, so whoever sits between them
# cannot steer the code, and every transfer's code is fresh (the review of
# PR #40, H1). Each side looks the other's identity key up among the keys
# OMEMO pinned for our own devices (a key the server serves under that
# device's own signature; a device without one is refused, its bundle
# asked for). Each side shows the same seven emoji: 42 bits of HKDF-SHA256
# over the two keys' X25519 secret, with the sid, both device ids, both
# identity fingerprints and both transfer keys in its info (Derive), read
# into the call SAS's table (sas.tcl). A key the server or a device signed
# in by somebody else put in the other's place shows as two different
# codes. <Requested> on the
# sender and <Accepted> on the receiver carry them; the person compares and
# calls `confirm` on each, or `cancel` on either. A confirmation is this
# transfer's alone: it never touches OMEMO trust (no `omemo trust`), so the
# account's other devices stay as blind trust or the user left them.
#
# Once the sender is confirmed it writes the rows (messagestore
# transferRows: the end-to-end encrypted messages it read; never a secret
# chat's) into parts of at most PART_BYTES: each row a record "<length>\n"
# and the XEP-0227 <result/> the backup writes for it (backup.tcl
# MessageElement, RowExtension), the part gzipped and sealed with
# AES-256-GCM under the part key, a fresh IV each, the
# associated data NS 0x00 S 0x00 <part index>. The parts are uploaded
# (XEP-0363) one after another and then
#
#   sender -> receiver   <ticket xmlns=NS sid='S'><sealed xmlns='https://ns.another.im/sealed/1' .../></ticket>
#
# the sealed envelope of pte_seal.tcl under the context {NS S}. The part
# key is HKDF-SHA256 of the exchange's binding key (Derive) under the
# ticket's random key as the salt, so the parts open only for the
# exchange whose code the person compared. The text
#   <transfer xmlns=NS sid='S' key='B64' rows='N'>
#     <part url='https://...' iv='B64' size='BYTES' rows='N'/>...
#   </transfer>
# sealed to the receiver's seal key alone (https://ns.another.im/drafts-keys/0, checked
# under the identity pinned for R) and signed by the sender's OMEMO
# identity. The receiver takes a ticket only for the transfer it asked for,
# from the JID it asked, signed by device D under the key it showed the
# code for; it opens it only once the person confirmed there too, fetches
# the parts and keeps every row it does not have (messagestore
# adoptTransferred), in place of the runs that counted them. What was
# handed over counts as read.
#
#   receiver -> sender   <done xmlns=NS sid='S'/>
#
# once every part is in and its rows are kept: only then does the sender
# say the history went (<Done>). The answer to the ticket says no more than
# that it arrived; until <done/> the sender waits (<Progress> -phase wait),
# and a cancel or the transfer's hour ends it as not handed over.
#
#   either -> the other  <cancel xmlns=NS sid='S'/>
#
# Before any of it a device may ask another which OMEMO device it is, an iq
# of type get, <info xmlns=NS/> answered <info xmlns=NS device='D'/>: for
# the list of devices to choose from, where D's own name (its OMEMO 2
# label, read under the key pinned for D) says more than a resource. It
# proves nothing; the code does.
#
# Nothing is asked twice at once: a device answers one request at a time
# (resource-constraint; one not revealed yet gives way to the next), and after a request that was cancelled or ran out
# unconfirmed the next one is refused for PROMPT_GAP_MS, and the next from
# the same requesting device for a gap that doubles with each such request
# (PROMPT_GAP_MS, then twice that, up to PROMPT_MAX_MS; forgotten when a
# transfer from it ends well, and with the session; kept for BACKOFF_MAX
# devices, the one whose wait ends first making room), so a device that
# keeps asking cannot keep putting the question to the person. Whoever
# asks, under whichever device id, this device answers at most
# EXCHANGES_MAX requests with its transfer key in EXCHANGES_WINDOW_MS:
# each is one blind guess at the code for a party in the middle, and one
# that is never revealed shows nobody anything. A request nobody confirmed
# ends after CONFIRM_TTL_MS, a transfer after TRANSFER_TTL_MS.
#
# The uploaded parts stay on the upload service until it expires them; the
# key is in the ticket alone.
#
# Tacky API (historytransfer):
#   devices                    -> {jid J resource R name N form F device D
#                                 label L} per own device online that speaks
#                                 this (D and L from its <info/> answer)
#   request -jid J             -> the transfer's id
#   confirm -id S              the person confirmed the code here
#   cancel -id S
#   <Accepted>  -id -jid -device -fingerprint -own_fingerprint -verified -sas
#               -sas_emoji -sas_names -label   (receiver; -sas the seven
#               indices, as calls <Security> has them)
#   <Requested> the same   (sender)
#   <Progress>  -id -role -phase export|upload|wait|download|import -done -total
#   Where the backend moves no files (the browser worker) the host moves the
#   parts: <Upload> -id -index -url -headers -data, <Download> -id -index
#   -url -max_bytes, answered part_uploaded -id -index, part_fetched -id
#   -index -data, or part_failed -id -index -reason.
#   <Done>      -id -role -count N -skipped N -chats L
#   <Failed>    -id -role -reason R

tacky::type tacky_historytransfer {
    option -client -readonly yes

    typevariable NS https://ns.another.im/history-transfer/0
    typevariable NS_SEALED1 https://ns.another.im/sealed/1
    # Who the transfer's code is for: sas.tcl's table, seven indices.
    typevariable SAS_BYTES 6
    typevariable CONFIRM_TTL_MS 300000
    typevariable TRANSFER_TTL_MS 3600000
    typevariable PROMPT_GAP_MS 30000
    typevariable PROMPT_MAX_MS 3600000
    # The most requests this device answers with a transfer key in the
    # window, each one a blind guess at the code for whoever stands in the
    # middle; and the most requesting devices it keeps a back-off for.
    typevariable EXCHANGES_MAX 5
    typevariable EXCHANGES_WINDOW_MS 600000
    typevariable BACKOFF_MAX 64
    # A part's plaintext before gzip, the rows read per turn of the event
    # loop, the most a part may be on the wire or inflate to, and the most
    # parts a ticket may name.
    typevariable PART_BYTES 4194304
    typevariable PAGE_ROWS 200
    typevariable PART_MAX 67108864
    typevariable PARTS_MAX 4096
    typevariable INFO_TIMEOUT_MS 5000

    variable client
    # The transfer this device asked for, "" for none: {sid S jid J state
    # requested|accepted|fetching device D fingerprint F confirmed 0|1
    # ticket NODE parts L key K index I count N skipped N chats DICT}.
    variable Out ""
    # The transfer this device was asked for, "" for none: {sid S jid J
    # state asked|exporting|uploading|sent device R fingerprint F ...}.
    variable In ""
    variable OutTimer ""
    variable InTimer ""
    # When the last request of another device ended unanswered or refused.
    variable Refused 0
    # Per requesting OMEMO device: {gap MS until MS}, the back-off after its
    # requests that ended unconfirmed.
    variable Backoff {}
    # When this device sent its transfer key in answer to a request, within
    # the last EXCHANGES_WINDOW_MS.
    variable Exchanged {}
    # `devices` calls waiting for the devices' answers: token -> {command
    # C rows L left N}.
    variable Info -array {}
    variable InfoSerial 0
    # The parts the host is moving (HostMoves): transfer id -> {command C
    # onerror E url GET-URL} for an upload, {... path P} for a download.
    variable Host -array {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client iq handler set $NS [mymethod OnIq]
        $client iq handler get $NS [mymethod OnInfo]
        $client caps addFeature $NS
    }

    destructor {
        catch {$client iq unhandler set $NS}
        catch {$client iq unhandler get $NS}
        catch {tacky::clock after cancel $OutTimer}
        catch {tacky::clock after cancel $InTimer}
        catch {$self Sweep $Out}
        catch {$self Sweep $In}
    }

    # -- what both sides need ------------------------------------------------

    method Handle {} {
        if {[catch {$client omemo handle} h]} { return "" }
        return $h
    }

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    # Whether $from is another device of this account: a full JID under our
    # bare JID that is not this session's.
    method IsOwnDevice {from} {
        if {$from eq "" || [catch {jid norm $from} full]} { return 0 }
        if {[string first / $full] < 0 || [jid bare $full] ne [$self Me]} { return 0 }
        if {![catch {jid norm [$client cget -jid]} mine] && $mine eq $full} { return 0 }
        return 1
    }

    # The fingerprint OMEMO pinned for our device $dev, "" for none, its
    # bundle then asked for.
    method Pinned {h dev} {
        set acc [$h account_jid]
        set fp [$client omemo Fingerprint $acc $dev]
        if {$fp eq ""} {
            foreach p [$client omemo ListedProfiles $acc $dev] {
                catch {$client omemo FetchBundle $acc $dev $p}
            }
        }
        return $fp
    }

    # The receiver's commitment to its transfer key $pub.
    proc Commit {sid rdev pub} {
        tacky::crypto::digest sha-256 [binary format a*ca*ca*ca*ca* $NS 0 commit 0 $sid 0 $rdev 0 $pub]
    }

    # The exchange of transfer $sid: $secret our transfer key's private
    # half, $theirs the other's public key, $role ours (receiver|sender),
    # $dev and $fp the other device's id and pinned fingerprint. Answers
    # {sas bind}: the seven SAS indices and the 32-byte key the parts' key
    # is bound to. The info names, in this order, the receiver's then the
    # sender's device id, identity fingerprint (hex, upper case) and
    # transfer key, so both sides derive the same bytes.
    method Derive {h sid role secret mine theirs dev fp} {
        set shared [tacky::crypto::x25519 $secret $theirs]
        set ownFp [calls_fp_normalise [$h own_fingerprint]]
        set fp [calls_fp_normalise $fp]
        if {$role eq "receiver"} {
            set ids [list [$h device_id] $dev $ownFp $fp $mine $theirs]
        } else {
            set ids [list $dev [$h device_id] $fp $ownFp $theirs $mine]
        }
        lassign $ids rdev ddev rfp dfp rpub dpub
        set info [binary format a*ca*ca*ca*ca*ca*ca*a* $NS 0 $sid 0 $rdev 0 $ddev 0 $rfp 0 $dfp 0 $rpub $dpub]
        set bits [tacky::crypto::hkdf "" $shared "sas\0$info" $SAS_BYTES]
        set bind [tacky::crypto::hkdf "" $shared "bind\0$info" 32]
        list [SasIndices $bits] $bind
    }

    # Seven indices into the SAS table from the first 42 bits of $bytes,
    # six at a time (calls_sas's reading).
    proc SasIndices {bytes} {
        binary scan $bytes B42 bits
        set out {}
        for {set i 0} {$i < 7} {incr i} {
            lappend out [scan [string range $bits [expr {$i * 6}] [expr {$i * 6 + 5}]] %b]
        }
        return $out
    }

    # The key the parts are sealed under: the binding key of the exchange
    # under the ticket's random key.
    proc PartKey {bind key sid} {
        tacky::crypto::hkdf $key $bind [binary format a*ca*ca* $NS 0 parts 0 $sid] 32
    }

    # What the screen of transfer $t shows, as event options.
    method Shown {h t} {
        set dev [dict get $t device]
        set sas [dict get $t sas]
        list -device $dev -fingerprint [dict get $t fingerprint] \
            -verified [expr {[::tacky_pte_seal::OwnDeviceVerified $h [$h account_jid] $dev] ? 1 : 0}] \
            -sas $sas -sas_emoji [calls_sas_emoji $sas] -sas_names [calls_sas_names $sas] \
            -label [$self Label $h $dev] -own_fingerprint [$h own_fingerprint]
    }

    # The name our device $dev gave itself (its OMEMO 2 label, taken only
    # under the key pinned for it), "" for none.
    method Label {h dev} {
        if {![::xmpp::client::omemo::isDeviceId $dev]} { return "" }
        if {[catch {$client omemo device_label -jid [$h account_jid] -device $dev} label]} { return "" }
        return $label
    }

    method Dir {} {
        set dir [file join [$client file Root -cache-dir] attachments transfer]
        file mkdir $dir
        return $dir
    }

    proc Aad {sid index} {
        binary format a*ca*ca* $NS 0 $sid 0 $index
    }

    # The files a transfer left in the cache.
    method Sweep {t} {
        if {$t eq ""} return
        foreach p [dict getdef $t files {}] { catch {file delete -- $p} }
    }

    method Tell {jid payload {command ""}} {
        if {$command eq ""} { set command [list apply {{stanza} {}}] }
        $client iq request -type set -to $jid -payload $payload -command $command
    }

    # End the transfer of $role (out|in) for $reason; $notify tells the
    # other device. $hold 0: a request that gives way to the next one, which
    # the gap after an unconfirmed request must not then refuse, and whose
    # device did nothing to be backed off for (review r13p2 M2).
    method Fail {role reason {notify 0} {hold 1}} {
        upvar 0 [expr {$role eq "out" ? "Out" : "In"}] t
        if {$t eq ""} return
        set sid [dict get $t sid]
        set jid [dict get $t jid]
        tacky::clock after cancel [expr {$role eq "out" ? $OutTimer : $InTimer}]
        foreach k {upload download} {
            if {[dict exists $t $k]} { unset -nocomplain Host([dict get $t $k]) }
        }
        if {[dict exists $t upload]} { catch {$client file cancel -id [dict get $t upload]} }
        if {[dict exists $t download]} {
            catch {[$client cget -owner] http cancel -id [dict get $t download]}
        }
        $self Sweep $t
        if {$hold && $role eq "in" && [dict get $t state] in {committed asked}} {
            set Refused [tacky::clock milliseconds]
            set dev [dict get $t device]
            set gap [expr {[dict exists $Backoff $dev]
                ? min(2 * [dict get $Backoff $dev gap], $PROMPT_MAX_MS) : $PROMPT_GAP_MS}]
            # Full: the device whose wait ends first makes room, never all
            # of them, so made-up device ids cannot wipe the waits there are.
            if {[dict size $Backoff] >= $BACKOFF_MAX && ![dict exists $Backoff $dev]} {
                set first ""
                dict for {d b} $Backoff {
                    if {$first eq "" || [dict get $b until] < [dict get $Backoff $first until]} { set first $d }
                }
                dict unset Backoff $first
            }
            dict set Backoff $dev [dict create gap $gap until [expr {[tacky::clock milliseconds] + $gap}]]
        }
        set t ""
        if {$notify} { catch {$self Tell $jid [j cancel -ns $NS -sid $sid]} }
        jlog inform "historytransfer: the transfer ended: $reason"
        $client emit historytransfer <Failed> -id $sid \
            -role [expr {$role eq "out" ? "receiver" : "sender"}] -reason $reason
    }

    method Arm {role ms} {
        if {$role eq "out"} {
            tacky::clock after cancel $OutTimer
            set OutTimer [tacky::clock after $ms [mymethod Fail out expired 1]]
        } else {
            tacky::clock after cancel $InTimer
            set InTimer [tacky::clock after $ms [mymethod Fail in expired 1]]
        }
    }

    method Progress {role t phase done total} {
        $client emit historytransfer <Progress> -id [dict get $t sid] \
            -role [expr {$role eq "out" ? "receiver" : "sender"}] -phase $phase \
            -done $done -total $total
    }

    # -- the API -------------------------------------------------------------

    # Whether a transfer is under way on this device, either side: one it
    # asked for or one it was asked for, from the request until <Done> or
    # <Failed>. A plain method for other modules (the relay holds back
    # while one runs), not on the wire contract.
    method active {} {
        expr {$Out ne "" || $In ne ""}
    }

    # A plain method, not tackymethod: the answer arrives with the other
    # devices' (clients.tcl list says why). Each device online that
    # speaks this is asked its OMEMO device id (<info/>), so the list can
    # carry the name it gave itself; one that does not answer in
    # INFO_TIMEOUT_MS is listed without. Without -command, the list as the
    # caps alone give it.
    method devices {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set out {}
        set me [$self Me]
        set mine ""
        catch {set mine [jid resource [$client cget -jid]]}
        dict for {res entry} [$client presence resources -jid $me] {
            if {$res eq "" || $res eq $mine} continue
            set info [dict getdef $entry client {}]
            if {$info eq "" || $NS ni [dict getdef $info features {}]} continue
            lappend out [dict create jid $me/$res resource $res \
                name [dict getdef $info name ""] form [dict getdef $entry client_form ""] \
                device 0 label ""]
        }
        if {$opts(-command) eq ""} { return $out }
        if {![llength $out]} {
            {*}$opts(-command) $out
            return
        }
        set token [incr InfoSerial]
        set Info($token) [dict create command $opts(-command) rows $out left [llength $out]]
        set i 0
        foreach row $out {
            $client iq request -type get -to [dict get $row jid] -timeout $INFO_TIMEOUT_MS \
                -payload [j info -ns $NS] -command [mymethod OnInfoAnswer $token $i]
            incr i
        }
        return
    }

    method OnInfoAnswer {token i stanza} {
        if {![info exists Info($token)]} return
        set rows [dict get $Info($token) rows]
        set row [lindex $rows $i]
        set h [$self Handle]
        if {$h ne "" && [xsearch $stanza -get @type] eq "result"
                && ![catch {jid norm [xsearch $stanza -get @from]} from] && $from eq [dict get $row jid]} {
            set dev [xsearch $stanza info -ns $NS -get @device]
            if {[::xmpp::client::omemo::isDeviceId $dev] && $dev != [$h device_id]} {
                dict set row device $dev
                dict set row label [$self Label $h $dev]
                lset rows $i $row
                dict set Info($token) rows $rows
            }
        }
        dict incr Info($token) left -1
        if {[dict get $Info($token) left] > 0} return
        set command [dict get $Info($token) command]
        unset Info($token)
        {*}$command $rows
    }

    # Another device of ours asks which OMEMO device this is, for its list.
    method OnInfo {stanza} {
        if {![$self IsOwnDevice [xsearch $stanza -get @from]]} { ::tacky::xmpp::fail forbidden }
        set h [$self Handle]
        if {$h eq ""} { ::tacky::xmpp::fail service-unavailable -text "no OMEMO identity" }
        $client iq respond -for $stanza -payload [j info -ns $NS -device [$h device_id]]
    }

    tackymethod request {args} {
        array set opts {-jid ""}
        array set opts $args
        set h [$self Handle]
        if {$h eq ""} { error "This device has no OMEMO identity yet" }
        if {$Out ne ""} { error "A history transfer is already under way" }
        if {![$self IsOwnDevice $opts(-jid)]} { error "Not another device of this account: $opts(-jid)" }
        set jid [jid norm $opts(-jid)]
        set sid [binary encode hex [tacky::crypto::random 16]]
        lassign [tacky::crypto::generate_keypair] secret pub
        set Out [dict create sid $sid jid $jid state requested device "" fingerprint "" \
            confirmed 0 ticket "" files {} secret $secret pub $pub]
        $self Arm out $CONFIRM_TTL_MS
        $self Tell $jid [j request -ns $NS -sid $sid -device [$h device_id] \
                -commit [binary encode base64 [Commit $sid [$h device_id] $pub]]] \
            [mymethod OnAccepted $sid]
        return $sid
    }

    tackymethod confirm {args} {
        array set opts {-id ""}
        array set opts $args
        set h [$self Handle]
        if {$h eq ""} { error "This device has no OMEMO identity" }
        if {$Out ne "" && [dict get $Out sid] eq $opts(-id)} {
            if {[dict get $Out state] ne "accepted" || [dict get $Out confirmed]} {
                error "Nothing to confirm"
            }
            if {[$self Pinned $h [dict get $Out device]] ne [dict get $Out fingerprint]} {
                $self Fail out key_changed 1
                return ""
            }
            dict set Out confirmed 1
            $self Arm out $TRANSFER_TTL_MS
            if {[dict get $Out ticket] ne ""} { $self Open }
            return ""
        }
        if {$In ne "" && [dict get $In sid] eq $opts(-id)} {
            if {[dict get $In state] ne "asked"} { error "Nothing to confirm" }
            set dev [dict get $In device]
            if {[$self Pinned $h $dev] ne [dict get $In fingerprint]} {
                $self Fail in key_changed 1
                return ""
            }
            set pub [$client pte_seal VerifiedKey $h $dev]
            if {$pub eq ""} {
                $self Fail in no_seal_key 1
                return ""
            }
            dict set In state exporting
            dict set In pub $pub
            dict set In key [tacky::crypto::random 32]
            dict set In partkey [PartKey [dict get $In bind] [dict get $In key] [dict get $In sid]]
            dict set In parts {}
            dict set In cursor ""
            dict set In buffer ""
            dict set In buffered 0
            dict set In rows 0
            dict set In total [$client message messagestore transferCount]
            $self Arm in $TRANSFER_TTL_MS
            $self Progress in $In export 0 [dict get $In total]
            tacky::clock after 0 [mymethod Export [dict get $In sid]]
            return ""
        }
        error "No such history transfer: $opts(-id)"
    }

    tackymethod cancel {args} {
        array set opts {-id ""}
        array set opts $args
        if {$Out ne "" && [dict get $Out sid] eq $opts(-id)} {
            $self Fail out cancelled 1
        } elseif {$In ne "" && [dict get $In sid] eq $opts(-id)} {
            $self Fail in cancelled 1
        }
        return ""
    }

    # -- inbound ---------------------------------------------------------------

    method OnIq {stanza} {
        set from [xsearch $stanza -get @from]
        if {![$self IsOwnDevice $from]} { ::tacky::xmpp::fail forbidden }
        set from [jid norm $from]
        foreach tag {request reveal ticket done cancel} {
            set node [lindex [xsearch $stanza $tag -ns $NS] 0]
            if {$node ne ""} {
                $self On[string totitle $tag] $stanza $from $node
                return
            }
        }
        ::tacky::xmpp::fail bad-request
    }

    # The sender: another device of ours asks for the history.
    method OnRequest {stanza from node} {
        set h [$self Handle]
        if {$h eq ""} { ::tacky::xmpp::fail service-unavailable -text "no OMEMO identity" }
        lassign [xsearch $node -get {@sid @device @commit}] sid dev commit
        if {![regexp {^[0-9a-f]{32}$} $sid] || ![::xmpp::client::omemo::isDeviceId $dev]
                || $dev == [$h device_id] || [catch {binary decode base64 -strict $commit} commit]
                || [string length $commit] != 32} { ::tacky::xmpp::fail bad-request }
        # A request not revealed yet was shown to nobody: it gives way to
        # this one, or asking again and never revealing would keep every
        # other device out, unseen. The count of exchanges bounds how often
        # that can be done, so every check comes first: a request that is
        # refused displaces nothing, and the displaced device is not backed
        # off (it did nothing; review r13p2 M2).
        if {$In ne "" && [dict get $In state] ne "committed"} {
            ::tacky::xmpp::fail resource-constraint -text "another transfer is under way"
        }
        set now [tacky::clock milliseconds]
        if {$now - $Refused < $PROMPT_GAP_MS
                || ([dict exists $Backoff $dev] && $now < [dict get $Backoff $dev until])} {
            ::tacky::xmpp::fail resource-constraint -text "asked too soon"
        }
        set fp [$self Pinned $h $dev]
        if {$fp eq ""} { ::tacky::xmpp::fail item-not-found -text "no key known for that device" }
        # Counted where our transfer key goes out, whatever then becomes of
        # the request: one that is never revealed is shown to nobody, so
        # without the count whoever sits in the middle could ask again and
        # again and reveal only for the exchange whose code it wants.
        set since [expr {$now - $EXCHANGES_WINDOW_MS}]
        set Exchanged [lmap at $Exchanged { if {$at <= $since} continue; set at }]
        if {[llength $Exchanged] >= $EXCHANGES_MAX} {
            ::tacky::xmpp::fail resource-constraint -text "asked too often"
        }
        lappend Exchanged $now
        if {$In ne ""} { $self Fail in cancelled 1 0 }
        lassign [tacky::crypto::generate_keypair] secret pub
        set In [dict create sid $sid jid $from state committed device $dev fingerprint $fp files {} \
            commit $commit secret $secret pub $pub]
        $self Arm in $CONFIRM_TTL_MS
        $client iq respond -for $stanza -payload [j accepted -ns $NS -sid $sid -device [$h device_id] \
            -key [binary encode base64 $pub]]
    }

    # The sender: the receiver reveals the key it committed to; the code
    # can be shown.
    method OnReveal {stanza from node} {
        set sid [xsearch $node -get @sid]
        if {$In eq "" || [dict get $In sid] ne $sid || [dict get $In jid] ne $from
                || [dict get $In state] ne "committed"} { ::tacky::xmpp::fail item-not-found }
        set h [$self Handle]
        if {$h eq "" || [catch {binary decode base64 -strict [xsearch $node -get @key]} theirs]
                || [string length $theirs] != 32
                || ![tacky::crypto::equal [Commit $sid [dict get $In device] $theirs] [dict get $In commit]]
                || [catch {$self Derive $h $sid sender [dict get $In secret] [dict get $In pub] $theirs \
                    [dict get $In device] [dict get $In fingerprint]} derived]} {
            $client iq respond -type error -for $stanza -payload [::tacky::xmpp::fail::error_node not-acceptable]
            $self Fail in bad_commit
            return
        }
        lassign $derived sas bind
        dict unset In secret
        dict unset In commit
        dict set In state asked
        dict set In sas $sas
        dict set In bind $bind
        $client iq respond -for $stanza
        $client emit historytransfer <Requested> -id $sid -jid $from {*}[$self Shown $h $In]
    }

    # The receiver: the sender's answer to our request.
    method OnAccepted {sid stanza} {
        if {$Out eq "" || [dict get $Out sid] ne $sid || [dict get $Out state] ne "requested"} return
        if {[xsearch $stanza -get @type] ne "result"} {
            set condition [dict get [stanza_error $stanza] condition]
            switch -- $condition {
                service-unavailable - feature-not-implemented { set reason unsupported }
                resource-constraint { set reason busy }
                item-not-found { set reason unknown_device }
                remote-server-timeout - recipient-unavailable { set reason offline }
                default { set reason refused }
            }
            $self Fail out $reason
            return
        }
        set h [$self Handle]
        set node [lindex [xsearch $stanza accepted -ns $NS] 0]
        if {$h eq "" || $node eq "" || [xsearch $node -get @sid] ne $sid
                || [catch {jid norm [xsearch $stanza -get @from]} from] || $from ne [dict get $Out jid]} {
            $self Fail out refused 1
            return
        }
        set dev [xsearch $node -get @device]
        if {![::xmpp::client::omemo::isDeviceId $dev] || $dev == [$h device_id]
                || [catch {binary decode base64 -strict [xsearch $node -get @key]} theirs]
                || [string length $theirs] != 32} {
            $self Fail out refused 1
            return
        }
        set fp [$self Pinned $h $dev]
        if {$fp eq ""} {
            $self Fail out unknown_device 1
            return
        }
        if {[catch {$self Derive $h $sid receiver [dict get $Out secret] [dict get $Out pub] \
                $theirs $dev $fp} derived]} {
            $self Fail out refused 1
            return
        }
        lassign $derived sas bind
        dict unset Out secret
        dict set Out state revealing
        dict set Out device $dev
        dict set Out fingerprint $fp
        dict set Out sas $sas
        dict set Out bind $bind
        $self Tell [dict get $Out jid] [j reveal -ns $NS -sid $sid -key [binary encode base64 [dict get $Out pub]]] \
            [mymethod OnRevealed $sid]
    }

    # The receiver: the sender took the key we revealed; the code can be
    # shown.
    method OnRevealed {sid stanza} {
        if {$Out eq "" || [dict get $Out sid] ne $sid || [dict get $Out state] ne "revealing"} return
        set h [$self Handle]
        if {$h eq "" || [xsearch $stanza -get @type] ne "result"} {
            $self Fail out refused
            return
        }
        dict set Out state accepted
        $client emit historytransfer <Accepted> -id $sid -jid [dict get $Out jid] {*}[$self Shown $h $Out]
    }

    method OnCancel {stanza from node} {
        set sid [xsearch $node -get @sid]
        $client iq respond -for $stanza
        if {$Out ne "" && [dict get $Out sid] eq $sid && [dict get $Out jid] eq $from} {
            $self Fail out cancelled
        } elseif {$In ne "" && [dict get $In sid] eq $sid && [dict get $In jid] eq $from} {
            $self Fail in cancelled
        }
    }

    # -- the sender ------------------------------------------------------------

    # One turn: a page of rows into the buffer, a part written when it is
    # full or the rows are out.
    method Export {sid} {
        if {$In eq "" || [dict get $In sid] ne $sid || [dict get $In state] ne "exporting"} return
        if {[catch {$self ExportStep} more opts]} {
            jlog warn "historytransfer: the export failed: $more" -errorinfo [dict get $opts -errorinfo]
            $self Fail in export 1
            return
        }
        if {$more} {
            tacky::clock after 0 [mymethod Export $sid]
            return
        }
        if {![llength [dict get $In parts]]} {
            $self SendTicket
            return
        }
        dict set In state uploading
        dict set In index 0
        $self UploadNext
    }

    method ExportStep {} {
        set me [$self Me]
        set page [$client message messagestore transferRows [dict get $In cursor] $PAGE_ROWS]
        set rows [dict get $page rows]
        set buffer [dict get $In buffer]
        set n [dict get $In buffered]
        foreach row $rows {
            set id "local-[dict get $row timestamp]"
            foreach cand [list [dict get $row server_id] [dict get $row origin_id] [dict get $row own_id]] {
                if {$cand ne ""} { set id $cand; break }
            }
            set el [::tacky_backup::Node result urn:xmpp:mam:2 [dict create id $id] "" [list \
                [::tacky_backup::Node forwarded urn:xmpp:forward:0 {} "" [list \
                    [::tacky_backup::Node delay urn:xmpp:delay \
                        [dict create stamp [::tacky_backup::Stamp [dict get $row timestamp]]]] \
                    [::tacky_backup::MessageElement $row $me]]] \
                [::tacky_backup::RowExtension $row]]]
            set bytes [encoding convertto utf-8 [::tacky::core::xml::write $el]]
            append buffer [string length $bytes] \n $bytes
            incr n
            # Written as soon as it is full, not once a page: a page of
            # long rows would pass the bound the receiver inflates to.
            if {[string length $buffer] >= $PART_BYTES} {
                $self WritePart $buffer $n
                set buffer ""
                set n 0
            }
        }
        dict set In cursor [dict get $page cursor]
        set more [dict get $page more]
        if {$n && !$more} {
            $self WritePart $buffer $n
            set buffer ""
            set n 0
        }
        dict set In buffer $buffer
        dict set In buffered $n
        dict incr In rows [llength $rows]
        $self Progress in $In export [dict get $In rows] [dict get $In total]
        return $more
    }

    method WritePart {plain rows} {
        set index [llength [dict get $In parts]]
        if {$index >= $PARTS_MAX} { error "more parts than a ticket names" }
        set iv [tacky::crypto::random 12]
        set ct [tacky::crypto::aead_seal [dict get $In partkey] $iv [Aad [dict get $In sid] $index] \
            [zlib gzip $plain]]
        set path [file join [$self Dir] "[dict get $In sid]-$index.bin"]
        set fh [open $path wb]
        try { puts -nonewline $fh $ct } finally { close $fh }
        dict lappend In files $path
        dict lappend In parts [dict create path $path iv $iv size [string length $ct] rows $rows url ""]
    }

    method UploadNext {} {
        set i [dict get $In index]
        set parts [dict get $In parts]
        $self Progress in $In upload $i [llength $parts]
        if {$i >= [llength $parts]} {
            $self SendTicket
            return
        }
        set sid [dict get $In sid]
        set id ht-$sid-$i
        dict set In upload $id
        $self Upload $id [dict get [lindex $parts $i] path] \
            [mymethod OnUploaded $sid $i] [mymethod OnUploadError $sid $i]
    }

    # The part at $path to the account's upload service (XEP-0363):
    # $command hears its URL, "" when it failed, $onerror why.
    method Upload {id path command onerror} {
        if {[$self HostMoves]} {
            $self HostUpload $id $path $command $onerror
            return
        }
        $self FileUpload $id $path $command $onerror
    }

    method FileUpload {id path command onerror} {
        $client file upload -id $id -path $path -command $command -onerror $onerror
    }

    # Whether the host moves the parts: a backend that moves no files (the
    # browser worker's `memory`, `none`), whose page keeps its own HTTP.
    method HostMoves {} {
        if {[catch {[$client cget -owner] transfer cget -backend} backend]} { return 0 }
        expr {$backend ni {builtin host}}
    }

    # The same through the host: a slot asked for here, then <Upload> with
    # the bytes and where to PUT them; the host says part_uploaded or
    # part_failed, by the transfer's id and the part's index.
    method HostUpload {id path command onerror} {
        if {[catch {
            set fh [open $path rb]
            try { set bytes [read $fh] } finally { close $fh }
        } err]} {
            {*}$onerror $err
            {*}$command ""
            return
        }
        $client file slot -name [file tail $path] -size [string length $bytes] \
            -mime application/octet-stream \
            -command [mymethod OnHostSlot $id $bytes $command $onerror] \
            -onerror [list apply {{command onerror why} {
                {*}$onerror $why
                {*}$command ""
            }} $command $onerror]
    }

    method OnHostSlot {id bytes command onerror slot} {
        # The transfer ended while the slot was asked for: nothing to move.
        if {$In eq "" || [dict getdef $In upload ""] ne $id} return
        set Host($id) [dict create command $command onerror $onerror url [dict get $slot get_url]]
        lassign [HostKey $id] sid index
        $client emit historytransfer <Upload> -id $sid -index $index \
            -url [dict get $slot put_url] -headers [dict get $slot headers] -data $bytes
    }

    # {sid index} of a part's transfer id (ht-<sid>-<index>).
    proc HostKey {id} {
        regexp {^ht-([0-9a-f]+)-([0-9]+)$} $id -> sid index
        list $sid $index
    }

    # The host moved a part it was handed, or could not.
    tackymethod part_uploaded {args} {
        array set opts {-id "" -index ""}
        array set opts $args
        set id ht-$opts(-id)-$opts(-index)
        if {![info exists Host($id)] || ![dict exists $Host($id) url]} { return "" }
        set h $Host($id)
        unset Host($id)
        {*}[dict get $h command] [dict get $h url]
        return ""
    }

    tackymethod part_fetched {args} {
        array set opts {-id "" -index "" -data ""}
        array set opts $args
        set id ht-$opts(-id)-$opts(-index)
        if {![info exists Host($id)] || ![dict exists $Host($id) path]} { return "" }
        set h $Host($id)
        unset Host($id)
        if {[string length $opts(-data)] > $PART_MAX || [catch {
            set fh [open [dict get $h path] wb]
            try { puts -nonewline $fh $opts(-data) } finally { close $fh }
        } err]} {
            {*}[dict get $h onerror] [expr {[info exists err] ? $err : "too large"}]
            return ""
        }
        {*}[dict get $h command] [dict create status 200 size [string length $opts(-data)]]
        return ""
    }

    tackymethod part_failed {args} {
        array set opts {-id "" -index "" -reason ""}
        array set opts $args
        set id ht-$opts(-id)-$opts(-index)
        if {![info exists Host($id)]} { return "" }
        set h $Host($id)
        unset Host($id)
        {*}[dict get $h onerror] $opts(-reason)
        if {[dict exists $h url]} { {*}[dict get $h command] "" }
        return ""
    }

    # A part that did not go up ends the transfer: with -onerror given,
    # file upload's -command hears nothing of a failure.
    method OnUploadError {sid i why} {
        if {$In eq "" || [dict get $In sid] ne $sid || [dict get $In state] ne "uploading"
                || [dict get $In index] != $i} return
        jlog inform "historytransfer: part $i was not uploaded: $why"
        dict unset In upload
        $self Fail in upload 1
    }

    method OnUploaded {sid i url} {
        if {$In eq "" || [dict get $In sid] ne $sid || [dict get $In state] ne "uploading"
                || [dict get $In index] != $i} return
        dict unset In upload
        if {$url eq ""} {
            $self Fail in upload 1
            return
        }
        set parts [dict get $In parts]
        set part [lindex $parts $i]
        catch {file delete -- [dict get $part path]}
        dict set part url $url
        lset parts $i $part
        dict set In parts $parts
        dict incr In index
        $self UploadNext
    }

    method SendTicket {} {
        set h [$self Handle]
        if {$h eq ""} {
            $self Fail in export 1
            return
        }
        set sid [dict get $In sid]
        set parts [dict get $In parts]
        set text [::tacky::core::xml::write [j transfer -ns $NS -sid $sid \
                -key [binary encode base64 [dict get $In key]] -rows [dict get $In rows] {
            foreach p $parts {
                j part -url [dict get $p url] -iv [binary encode base64 [dict get $p iv]] \
                    -size [dict get $p size] -rows [dict get $p rows]
            }
        }]]
        set sealed [::xmpp::client::pte_seal::seal [list $NS $sid] [tacky::clock microseconds] $text \
            [list [list [dict get $In device] [dict get $In pub]]] $h $NS_SEALED1]
        dict set In state sent
        dict unset In key
        dict unset In partkey
        dict unset In bind
        $self Tell [dict get $In jid] [j ticket -ns $NS -sid $sid { j #as-is $sealed }] \
            [mymethod OnTicketAnswer $sid]
    }

    method OnTicketAnswer {sid stanza} {
        if {$In eq "" || [dict get $In sid] ne $sid} return
        if {[xsearch $stanza -get @type] ne "result"} {
            $self Fail in refused
            return
        }
        # The ticket is there; whether it was taken is the other device's
        # to say, once its person confirmed and the rows are kept (<done/>).
        $self Progress in $In wait 0 0
    }

    # The sender: the asking device kept what the ticket named.
    method OnDone {stanza from node} {
        set sid [xsearch $node -get @sid]
        if {$In eq "" || [dict get $In sid] ne $sid || [dict get $In jid] ne $from
                || [dict get $In state] ne "sent"} { ::tacky::xmpp::fail item-not-found }
        $client iq respond -for $stanza
        set count [dict get $In rows]
        dict unset Backoff [dict get $In device]
        tacky::clock after cancel $InTimer
        $self Sweep $In
        set In ""
        $client emit historytransfer <Done> -id $sid -role sender -count $count -skipped 0 -chats {}
    }

    # -- the receiver ----------------------------------------------------------

    method OnTicket {stanza from node} {
        set sid [xsearch $node -get @sid]
        if {$Out eq "" || [dict get $Out sid] ne $sid || [dict get $Out jid] ne $from
                || [dict get $Out state] ne "accepted" || [dict get $Out ticket] ne ""} {
            ::tacky::xmpp::fail item-not-found
        }
        set sealed [lindex [xsearch $node sealed -ns $NS_SEALED1] 0]
        if {$sealed eq ""} { ::tacky::xmpp::fail bad-request }
        dict set Out ticket $sealed
        $client iq respond -for $stanza
        if {[dict get $Out confirmed]} { $self Open }
    }

    # The ticket, once the person confirmed here: signed by the device the
    # code was shown for, under the key it was shown for, and sealed to us.
    method Open {} {
        set h [$self Handle]
        set sid [dict get $Out sid]
        set sealed [dict get $Out ticket]
        if {$h eq "" || [catch {
            set acc [$h account_jid]
            set context [list $NS $sid]
            set ts [::xmpp::client::pte_seal::stampOf $sealed]
            lassign [::xmpp::client::pte_seal::signature $acc $context $ts $sealed] dev msg sig
            if {$dev != [dict get $Out device]} { error "signed by another device" }
            if {[$self Pinned $h $dev] ne [dict get $Out fingerprint]} { error "the device's key changed" }
            if {[$h verify $acc $dev $msg $sig] ne "ok"} { error "the signature does not verify" }
            set text [::xmpp::client::pte_seal::open $context $ts $sealed [$h device_id] \
                [lindex [$client pte_seal DraftKeypair] 0]]
            set doc [::tacky::core::xml::parse $text]
            if {[dict get $doc tag] ne "transfer" || [dict get $doc ns] ne $NS
                    || [xsearch $doc -get @sid] ne $sid} { error "not this transfer's ticket" }
            set key [binary decode base64 -strict [xsearch $doc -get @key]]
            if {[string length $key] != 32} { error "no key" }
            set parts {}
            xsearch $doc part -script p {
                lassign [xsearch $p -get {@url @iv @size @rows}] url iv size rows
                set iv [binary decode base64 -strict $iv]
                if {![string match https://* $url] || [string length $iv] != 12
                        || ![string is entier -strict $size] || $size <= 0 || $size > $PART_MAX
                        || ![string is entier -strict $rows] || $rows < 0} {
                    error "a malformed part"
                }
                lappend parts [dict create url $url iv $iv size $size rows $rows]
            }
            if {[llength $parts] > $PARTS_MAX} { error "too many parts" }
        } err]} {
            jlog warn "historytransfer: the ticket was refused: [expr {$h eq "" ? "no OMEMO identity" : $err}]"
            $self Fail out bad_ticket 1
            return
        }
        dict set Out state fetching
        dict set Out ticket ""
        dict set Out key [PartKey [dict get $Out bind] $key $sid]
        dict unset Out bind
        dict set Out parts $parts
        dict set Out index 0
        dict set Out count 0
        dict set Out skipped 0
        dict set Out chats {}
        dict set Out kept {}
        $self FetchNext
    }

    method FetchNext {} {
        set i [dict get $Out index]
        set parts [dict get $Out parts]
        $self Progress out $Out download $i [llength $parts]
        if {$i >= [llength $parts]} {
            $self Finish
            return
        }
        set sid [dict get $Out sid]
        set id ht-$sid-$i
        if {[catch {
            set path [file join [$self Dir] "$sid-$i.part"]
            dict lappend Out files $path
            dict set Out download $id
            $self Download $id [dict get [lindex $parts $i] url] $path \
                [mymethod OnPart $sid $i $path] [mymethod OnPartError $sid $i]
        } err]} {
            $self OnPartError $sid $i $err
        }
    }

    # The part at $url into $path, as this account's request: $command
    # hears {status N ...}, $onerror why it did not complete.
    method Download {id url path command onerror} {
        if {[$self HostMoves]} {
            set Host($id) [dict create command $command onerror $onerror path $path]
            lassign [HostKey $id] sid index
            $client emit historytransfer <Download> -id $sid -index $index -url $url -max_bytes $PART_MAX
            return
        }
        $self FileDownload $id $url $path $command $onerror
    }

    method FileDownload {id url path command onerror} {
        [$client cget -owner] http download -id $id -url $url -path $path \
            -max_bytes $PART_MAX -acc [$self Me] -command $command -onerror $onerror
    }

    method OnPartError {sid i why} {
        if {$Out eq "" || [dict get $Out sid] ne $sid || [dict get $Out state] ne "fetching"} return
        jlog inform "historytransfer: part $i was not fetched: $why"
        dict unset Out download
        $self Fail out download 1
    }

    method OnPart {sid i path result} {
        if {$Out eq "" || [dict get $Out sid] ne $sid || [dict get $Out state] ne "fetching"
                || [dict get $Out index] != $i} return
        dict unset Out download
        set status [dict getdef $result status 0]
        if {$status < 200 || $status > 299} {
            $self OnPartError $sid $i "status $status"
            return
        }
        if {[catch {
            set fh [open $path rb]
            try { set ct [read $fh] } finally { close $fh }
            file delete -- $path
            set part [lindex [dict get $Out parts] $i]
            # Held to what the signed ticket names: its size, then its rows.
            if {[string length $ct] != [dict get $part size]} { error "not the size the ticket names" }
            set gz [tacky::crypto::aead_open [dict get $Out key] [dict get $part iv] [Aad $sid $i] $ct]
            set records [Records [Gunzip $gz $PART_MAX]]
            if {[llength $records] != [dict get $part rows]} { error "not the rows the ticket names" }
        } err]} {
            jlog warn "historytransfer: part $i does not open: $err"
            $self Fail out bad_part 1
            return
        }
        $self Import $sid $records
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
                    if {[string length $out] > $max} { error "the part inflates past its bound" }
                }
            }
            if {![$s eof]} {
                $s finalize
                while {[set piece [$s get]] ne ""} {
                    append out $piece
                    if {[string length $out] > $max} { error "the part inflates past its bound" }
                }
            }
        } finally {
            $s close
        }
        return $out
    }

    # The records of a part: "<length>\n" and that many bytes, each.
    proc Records {bytes} {
        set out {}
        set pos 0
        set n [string length $bytes]
        while {$pos < $n} {
            set nl [string first \n $bytes $pos]
            if {$nl < 0 || $nl - $pos > 10} { error "a malformed record" }
            set len [string range $bytes $pos [expr {$nl - 1}]]
            if {![regexp {^[0-9]+$} $len] || $nl + 1 + $len > $n} { error "a malformed record" }
            lappend out [string range $bytes [expr {$nl + 1}] [expr {$nl + $len}]]
            set pos [expr {$nl + 1 + $len}]
        }
        return $out
    }

    # A page of a part's records into the store, the rest at the next turn.
    method Import {sid records} {
        if {$Out eq "" || [dict get $Out sid] ne $sid || [dict get $Out state] ne "fetching"} return
        set me [$self Me]
        set page [lrange $records 0 [expr {$PAGE_ROWS - 1}]]
        set records [lrange $records $PAGE_ROWS end]
        set count 0
        set skipped 0
        set chats [dict get $Out chats]
        set kept [dict get $Out kept]
        set rows {}
        foreach bytes $page {
            set row ""
            catch {
                set el [::tacky::core::xml::parse [encoding convertfrom utf-8 $bytes]]
                set row [::tacky_backup::RowFromResult $el $me]
            }
            if {$row eq ""} {
                incr skipped
                continue
            }
            lappend rows $row
        }
        if {[catch {$client message messagestore adoptAllTransferred $rows [dict get $Out device]} stamps opts]} {
            jlog warn "historytransfer: the rows were not stored: $stamps" -errorinfo [dict get $opts -errorinfo]
            $self Fail out import 1
            return
        }
        foreach row $rows at $stamps {
            if {$at eq ""} {
                incr skipped
                continue
            }
            incr count
            set chat [dict get $row chat_jid]
            if {$at > [dict getdef $chats $chat 0]} { dict set chats $chat $at }
            dict set kept $chat [expr {[dict getdef $kept $chat 0] + 1}]
        }
        dict incr Out count $count
        dict incr Out skipped $skipped
        dict set Out chats $chats
        dict set Out kept $kept
        $self Progress out $Out import [dict get $Out count] \
            [expr {[dict get $Out count] + [dict get $Out skipped] + [llength $records]}]
        if {[llength $records]} {
            tacky::clock after 0 [mymethod Import $sid $records]
            return
        }
        dict incr Out index
        $self FetchNext
    }

    method Finish {} {
        set sid [dict get $Out sid]
        set count [dict get $Out count]
        set skipped [dict get $Out skipped]
        set chats [dict get $Out chats]
        set kept [dict get $Out kept]
        set jid [dict get $Out jid]
        tacky::clock after cancel $OutTimer
        $self Sweep $Out
        set Out ""
        # The sender says the history went only now.
        catch {$self Tell $jid [j done -ns $NS -sid $sid]}
        # What was handed over was read on the device that had it; a
        # message that reached this device itself and is unread stays so.
        # Each chat is then told as a catch-up tells it (message
        # <CatchupDone> with the count): the rows were stored beneath the
        # ones an open chat shows, in place of the runs it shows, and a
        # host reads that chat's page again on it (HANDBOOK).
        dict for {chat ts} $chats {
            catch {$client message messagestore markTransferredRead $chat $ts}
            catch {$client chats OnMessage $chat $ts}
            catch {$client chatlist EmitEntry $chat}
            $client emit message <CatchupDone> -jid $chat -count [dict getdef $kept $chat 0]
        }
        jlog inform "historytransfer: $count messages kept, $skipped here already"
        $client emit historytransfer <Done> -id $sid -role receiver -count $count \
            -skipped $skipped -chats [dict keys $chats]
    }
}
