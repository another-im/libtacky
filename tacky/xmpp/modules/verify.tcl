# tacky_verify - interactive verification of another device of the account
# (https://ns.another.im/verify/0, docs/protocol/verify-0.md). One per
# account. No XEP covers comparing OMEMO keys interactively (XEP-0434/0450
# carry a decision already made; XEP-0116's SAS belonged to ESessions), so
# the namespace is ours.
#
# Every stanza is an iq set between two full JIDs of the account:
#
#   <verify xmlns=NS sid='S'><sealed xmlns='https://ns.another.im/sealed/1' .../></verify>
#
# S 32 lowercase hex digits, the initiator's. The envelope is pte_seal.tcl's
# under the context {NS S}, sealed to the other device's seal key (its
# drafts-keys/0 item, whose signature verifies under the identity OMEMO
# pinned for it: pte_seal VerifiedKey) and signed by the sender's OMEMO
# identity. Unlike history/0 the other device need not be trusted: the
# pinned key is what the comparison is about. Its text is one element of
# NS with the sid:
#
#   <request device='I' to='R' commit='HEX'/>   initiator: SHA-256 hex of
#                                               "NS commit\n" S "\n" I "\n" nonceI
#   <accept nonce='HEX'/>                       responder, at once, no user step
#   <reveal nonce='HEX'/>                       initiator; the commitment is checked
#   <confirm/>                                  this device's user said they match
#   <scanned mac='B64'/>                        this device scanned the other's code
#   <cancel reason='user|mismatch|timeout|error|conflict'/>
#
# An answer is an empty result or an error: forbidden (not an own full JID,
# or not the JID the session is bound to), bad-request (malformed),
# item-not-found (not sealed to this device, does not open or verify, an
# unknown sid), conflict (glare), resource-constraint (too many requests),
# not-acceptable (a stale stamp, a message out of order, a replayed sid).
#
# The emoji (sas.tcl verify_sas): SHA-256 over NS, the account, S, I, fpI,
# R, fpR, nonceI, nonceR, one per line, each side putting its own key for
# itself and the key it pinned for the other; 48 bits, eight emoji. A
# device marks the other verified (trusted, not blind)
# only with both its own user's confirm and the other's <confirm/>, and
# only while the key pinned for it is still the one the session began
# with. That trust is the only way an own device becomes trusted from the
# host (since 1.4.0: omemo trust and accept_identity refuse one with
# OWN_VERIFY), so it goes through omemo SetTrust, which the wire cannot
# reach. start on a device whose key changed first pins the key it claims
# (omemo AcceptOwnKey, undecided): pressing Verify is the user's word that
# it is the key to compare; the other device reads our request only once
# its user did the same there. The code (`uri`): xmpp:ACC?omemo-sid-OWN=FP;verify=S;vsec=SECRET,
# SECRET 32 random bytes of this session, shown on the screen only; a scan
# trusts the shown device and, with a ready session, sends <scanned/> with
# HMAC-SHA-256(SECRET, NS 0 ACC 0 S 0 shownDev 0 shownFp 0 scannerDev 0
# scannerFp), which the shown device checks in constant time and trusts
# the scanner on.
#
# Bounds: one session per other device, MAX_SESSIONS at once, each ended
# LIFE_MS after it began (timeout); REQUESTS_MAX requests taken from one
# device an hour; the sids seen kept (SEEN_MAX) for the process's life; an
# envelope's stamp within FRESH_MS. No nonce or secret is logged or put in
# an event (the code's secret travels only in `uri`).
#
# The reminder: `undecided` lists the account's other devices the user
# never decided about (trust `undecided`: blind trust's policy decides
# nothing) or whose key changed (compromised, or a new key claimed), and
# <Undecided> names those seen online, once per device per
# its coming online. Which device an own resource is: the resource OMEMO
# last saw the device send from (trust_list's `resource`), else the
# device it says it is (<info/>, iq get, answered to own full JIDs only:
# a hint for the reminder, it proves nothing).
#
# Tacky API (verify):
#   start -device D            -> VerifySession
#   confirm -sid S             -> VerifySession
#   cancel -sid S ?-reason R?  -> VerifySession
#   scan -sid S -uri U         -> VerifySession
#   sessions                   -> list of VerifySession
#   undecided                  -> list of OmemoTrust rows with `online`
#   <Session> ...              a session changed (VerifySession's fields)
#   <Undecided> -devices LIST  undecided own devices seen online

package require sha256

tacky::type tacky_verify {
    option -client -readonly yes

    typevariable NS https://ns.another.im/verify/0
    typevariable NS_SEALED1 https://ns.another.im/sealed/1
    # At most this many sessions at once; each ends this long after it
    # began; an ended one is listed this long.
    typevariable MAX_SESSIONS 4
    typevariable LIFE_MS 600000
    typevariable KEEP_MS 60000
    # A request goes out again this often while nobody answered it.
    typevariable RESEND_MS 20000
    # How old an envelope may be (either way).
    typevariable FRESH_MS 300000
    # Requests taken from one device in WINDOW_MS.
    typevariable REQUESTS_MAX 6
    typevariable WINDOW_MS 3600000
    # The sids remembered.
    typevariable SEEN_MAX 512
    # Devices seen online within this are told in one <Undecided>.
    typevariable GATHER_MS 2000
    typevariable ANSWER_TIMEOUT_MS 30000
    # An <info/> not answered with a device (one whose OMEMO is not up yet
    # says service-unavailable) is asked again this much later, this many
    # times in all.
    typevariable INFO_RETRY_MS 5000
    typevariable INFO_TRIES 4

    variable client
    # sid -> the session: {sid device role state jid targets started fp
    # own_fp own_device nonce peer_nonce commit vsec emoji confirmed
    # peer_confirmed mutual reason by scanning glare ended timer resend}
    variable Sessions {}
    # Sids seen, sent or taken: sid -> 1, the oldest dropped past SEEN_MAX.
    variable Seen {}
    # device -> {ms ...}: the requests taken from it in the window.
    variable Taken {}
    # The reminder: our full JIDs online (other than this one) as last seen,
    # what <info/> said of some (full JID -> device), those asked, the
    # devices told while online, the devices waiting to be told, its timer.
    variable Online {}
    variable InfoDev {}
    variable InfoAsked {}
    variable InfoTries {}
    variable InfoTimers {}
    variable Announced {}
    variable Due {}
    variable DueTimer ""
    variable LookToken ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client iq handler set $NS [mymethod OnSet]
        $client iq handler get $NS [mymethod OnInfo]
        $client caps addFeature $NS
        $client bus subscribe $self <Ready> [mymethod OnSession]
        $client bus subscribe $self presence:<Changed> [mymethod OnPresence]
        $client bus subscribe $self omemo:<TrustList> [mymethod OnTrustList]
        $client bus subscribe $self omemo:<TrustChanged> [mymethod OnTrustList]
    }

    destructor {
        catch {$client iq unhandler set $NS}
        catch {$client iq unhandler get $NS}
        catch {$client bus unsubscribe $self}
        catch {tacky::clock after cancel $DueTimer}
        catch {tacky::clock after cancel $LookToken}
        catch {foreach t [dict values $InfoTimers] { tacky::clock after cancel $t }}
        dict for {sid s} $Sessions { $self StopTimers $s }
    }

    # -- what both sides need ------------------------------------------------

    method Handle {} {
        if {[catch {$client omemo handle} h]} { return "" }
        return $h
    }

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    method MyJid {} {
        if {[catch {jid norm [$client cget -jid]} mine]} { return "" }
        return $mine
    }

    # Whether $from is another full JID of this account (not this one).
    method IsOwnDevice {from} {
        if {$from eq "" || [catch {jid norm $from} full]} { return 0 }
        if {[string first / $full] < 0 || [jid bare $full] ne [$self Me]} { return 0 }
        expr {$full ne [$self MyJid]}
    }

    proc Refuse {code text} {
        return -code error -errorcode [list VERIFY $code] "$code: $text"
    }

    proc IsSid {sid} { regexp {^[0-9a-f]{32}$} $sid }
    proc IsNonce {n} { regexp {^[0-9a-f]{64}$} $n }

    proc Commit {sid dev nonce} {
        ::sha2::sha256 -hex "https://ns.another.im/verify/0 commit\n$sid\n$dev\n$nonce"
    }

    proc Mac {vsec acc sid shownDev shownFp scannerDev scannerFp} {
        tacky::crypto::hmac sha-256 $vsec [join [list https://ns.another.im/verify/0 $acc $sid \
            $shownDev $shownFp $scannerDev $scannerFp] "\0"]
    }

    proc B64Url {bytes} {
        string map {+ - / _ = ""} [binary encode base64 $bytes]
    }

    proc UnB64Url {text} {
        if {![regexp {^[A-Za-z0-9_-]+$} $text]} { error "not base64url" }
        set t [string map {- + _ /} $text]
        while {[string length $t] % 4} { append t = }
        binary decode base64 -strict $t
    }

    # A percent-encoded piece of a URI, decoded (UTF-8); an error for a
    # broken escape.
    proc Unescape {s} {
        set out ""
        set i 0
        set n [string length $s]
        while {$i < $n} {
            set c [string index $s $i]
            if {$c eq "%"} {
                set hex [string range $s [expr {$i + 1}] [expr {$i + 2}]]
                if {![regexp {^[0-9A-Fa-f]{2}$} $hex]} { error "a broken escape" }
                append out [binary format H2 $hex]
                incr i 3
            } else {
                append out [encoding convertto utf-8 $c]
                incr i
            }
        }
        encoding convertfrom utf-8 $out
    }

    proc Hex {fp} { string tolower [regsub -all {[^0-9A-Fa-f]} $fp ""] }

    # The trust_list row of our device $dev, "" when none.
    method Row {h dev} {
        foreach row [$h trust_list -jid [$h account_jid]] {
            if {[dict get $row device] == $dev} { return $row }
        }
        return ""
    }

    method Fp {h dev} {
        set fp ""
        catch {set fp [$client omemo Fingerprint [$h account_jid] $dev]}
        Hex $fp
    }

    method Label {h dev} {
        set label ""
        catch {set label [$client omemo device_label -jid [$h account_jid] -device $dev]}
        return $label
    }

    # The text sealed to our device $dev under the session $sid; "" when it
    # has no seal key that verifies.
    method Seal {h dev sid text} {
        set pub [$client pte_seal VerifiedKey $h $dev]
        if {$pub eq ""} { return "" }
        ::xmpp::client::pte_seal::seal [list $NS $sid] [tacky::clock microseconds] $text \
            [list [list $dev $pub]] $h $NS_SEALED1
    }

    # {device text stamp} of an envelope under $sid; an error when it is not
    # signed by a device of ours under the key pinned for it or does not
    # open with this device's seal key.
    method Unseal {h sid sealed} {
        set acc [$h account_jid]
        set context [list $NS $sid]
        set ts [::xmpp::client::pte_seal::stampOf $sealed]
        lassign [::xmpp::client::pte_seal::signature $acc $context $ts $sealed] dev msg sig
        if {$dev == [$h device_id] || [$h verify $acc $dev $msg $sig] ne "ok"} {
            error "the signature does not verify"
        }
        set priv [lindex [$client pte_seal DraftKeypair] 0]
        set text [::xmpp::client::pte_seal::open $context $ts $sealed [$h device_id] $priv]
        list $dev $text $ts
    }

    method Remember {sid} {
        dict set Seen $sid 1
        while {[dict size $Seen] > $SEEN_MAX} {
            set Seen [dict remove $Seen [lindex [dict keys $Seen] 0]]
        }
    }

    # -- our resources online ----------------------------------------------------

    # Our other full JIDs online: {jid known features} each, known 0 while
    # its capabilities are not in.
    method Resources {} {
        set out {}
        set me [$self Me]
        set mine ""
        catch {set mine [jid resource [$client cget -jid]]}
        if {[catch {$client presence resources -jid $me} res]} { return {} }
        dict for {r entry} $res {
            if {$r eq "" || $r eq $mine} continue
            set info [dict getdef $entry client {}]
            lappend out [list $me/$r [expr {$info ne ""}] [dict getdef $info features {}]]
        }
        return $out
    }

    # The device a full JID of ours is: the one OMEMO last saw sending from
    # its resource, else the one it said it is (<info/>); "" for none.
    method DevOf {h jid} {
        set res [jid resource $jid]
        set best ""
        set seen -1
        foreach row [$h trust_list -jid [$h account_jid]] {
            if {[dict getdef $row resource ""] ne $res} continue
            if {[dict getdef $row resource_seen 0] > $seen} {
                set seen [dict getdef $row resource_seen 0]
                set best [dict get $row device]
            }
        }
        if {$best ne ""} { return $best }
        dict getdef $InfoDev $jid ""
    }

    # Where a request for our device $dev goes: {manual 0|1 targets LIST}.
    # The resource OMEMO last saw it send from, alone, when that is online
    # and speaks this; manual when it is online and its capabilities say it
    # does not; else every resource of ours online that speaks this.
    method Targets {h dev} {
        set row [$self Row $h $dev]
        set res [if {$row eq ""} {string cat ""} else {dict getdef $row resource ""}]
        set all {}
        foreach r [$self Resources] {
            lassign $r jid known features
            if {$res ne "" && [jid resource $jid] eq $res && $known} {
                if {$NS ni $features} { return [dict create manual 1 targets {}] }
                return [dict create manual 0 targets [list $jid]]
            }
            if {$known && $NS in $features} { lappend all $jid }
        }
        dict create manual 0 targets $all
    }

    # -- sessions ----------------------------------------------------------------

    method Live {s} { expr {[dict get $s state] ni {done cancelled}} }

    method LiveCount {} {
        set n 0
        dict for {sid s} $Sessions { if {[$self Live $s]} { incr n } }
        return $n
    }

    method LiveWith {dev} {
        dict for {sid s} $Sessions {
            if {[dict get $s device] == $dev && [$self Live $s]} { return $sid }
        }
        return ""
    }

    method New {h sid dev role fp} {
        set me [$h device_id]
        set ownFp [$self Fp $h $me]
        set vsec [tacky::crypto::random 32]
        binary scan [tacky::crypto::random 32] H* nonce
        set uri "xmpp:[::tacky::XmppUriPath [$h account_jid]]?omemo-sid-$me=$ownFp;verify=$sid;vsec=[B64Url $vsec]"
        set s [dict create sid $sid device $dev role $role state waiting jid "" targets {} \
            started [tacky::clock milliseconds] fp $fp own_fp $ownFp own_device $me \
            nonce $nonce peer_nonce "" commit "" vsec $vsec uri $uri emoji {} \
            confirmed 0 peer_confirmed 0 mutual 0 reason "" by "" scanning 0 glare 0 \
            ended 0 timer "" resend "" label [$self Label $h $dev]]
        dict set s timer [tacky::clock after $LIFE_MS [mymethod OnTimeout $sid]]
        $self Remember $sid
        return $s
    }

    method StopTimers {s} {
        catch {tacky::clock after cancel [dict get $s timer]}
        catch {tacky::clock after cancel [dict get $s resend]}
    }

    method Put {s} { dict set Sessions [dict get $s sid] $s }

    # The public face of a session.
    method Public {s} {
        set sas [dict get $s emoji]
        dict create sid [dict get $s sid] device [dict get $s device] label [dict get $s label] \
            resource [if {[dict get $s jid] eq ""} {string cat ""} else {jid resource [dict get $s jid]}] \
            role [dict get $s role] state [dict get $s state] \
            emoji [calls_sas_emoji $sas] names [calls_sas_names $sas] \
            fingerprint [dict get $s fp] own_fingerprint [dict get $s own_fp] \
            own_device [dict get $s own_device] \
            uri [expr {[$self Live $s] ? [dict get $s uri] : ""}] \
            confirmed [dict get $s confirmed] peer_confirmed [dict get $s peer_confirmed] \
            mutual [dict get $s mutual] reason [dict get $s reason] by [dict get $s by]
    }

    method Tell {s} {
        $self Put $s
        $self EmitSession [$self Public $s]
    }

    method EmitSession {s} {
        $client emit verify <Session> -sid [dict get $s sid] -device [dict get $s device] \
            -label [dict get $s label] -resource [dict get $s resource] -role [dict get $s role] \
            -state [dict get $s state] -emoji [dict get $s emoji] -names [dict get $s names] \
            -fingerprint [dict get $s fingerprint] -own_fingerprint [dict get $s own_fingerprint] \
            -own_device [dict get $s own_device] -uri [dict get $s uri] \
            -confirmed [dict get $s confirmed] -peer_confirmed [dict get $s peer_confirmed] \
            -mutual [dict get $s mutual] -reason [dict get $s reason] -by [dict get $s by]
    }

    # The session ends: $state done or cancelled, kept KEEP_MS for
    # `sessions`.
    method End {s state reason by} {
        $self StopTimers $s
        set sid [dict get $s sid]
        dict set s state $state
        dict set s reason $reason
        dict set s by $by
        dict set s ended [tacky::clock milliseconds]
        dict set s timer [tacky::clock after $KEEP_MS [mymethod Forget $sid]]
        dict set s resend ""
        $self Tell $s
        jlog inform "verify: the session with our device [dict get $s device] $state[expr {$reason eq "" ? "" : " ($reason)"}]"
        return $s
    }

    method Forget {sid} {
        if {[dict exists $Sessions $sid] && ![$self Live [dict get $Sessions $sid]]} {
            dict unset Sessions $sid
        }
    }

    # Cancel session $s here and tell the other device (when one is bound).
    method CancelOut {s reason} {
        set s [$self End $s cancelled $reason self]
        if {[dict get $s jid] ne ""} {
            $self Send $s [j cancel -ns $NS -sid [dict get $s sid] -reason $reason] ""
        }
        return $s
    }

    method OnTimeout {sid} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        if {![$self Live $s]} return
        dict set s timer ""
        $self CancelOut $s timeout
    }

    # $node sealed for session $s's device and sent to its bound JID (or
    # $to); $command gets the answer ("" for none wanted). 0 when it could
    # not be sealed.
    method Send {s node command {to ""}} {
        set h [$self Handle]
        if {$h eq ""} { return 0 }
        if {$to eq ""} { set to [dict get $s jid] }
        set sid [dict get $s sid]
        set envelope [$self Seal $h [dict get $s device] $sid [::tacky::core::xml::write $node]]
        if {$envelope eq "" || $to eq ""} { return 0 }
        if {$command eq ""} { set command [list apply {{args} {}}] }
        $client iq request -type set -to $to -timeout $ANSWER_TIMEOUT_MS \
            -payload [j verify -ns $NS -sid $sid { j #as-is $envelope }] -command $command
        return 1
    }

    # The key pinned for session $s's device is still the one it began
    # with, and that device's row is not waiting on a changed key.
    method PinHolds {h s} {
        set row [$self Row $h [dict get $s device]]
        expr {$row ne "" && [dict get $row trust] ne "compromised"
            && [dict get $row new_fingerprint] eq ""
            && [Hex [dict get $row fingerprint]] eq [dict get $s fp]}
    }

    # Mark session $s's device verified here; the session then ends done
    # ($mutual) or, when the pin moved, cancelled `error`.
    method Trust {h s mutual} {
        if {![$self PinHolds $h $s]} { return [$self CancelOut $s error] }
        if {[catch {$client omemo SetTrust -jid [$h account_jid] -device [dict get $s device] -state trusted} err]} {
            jlog warn "verify: our device [dict get $s device] not trusted: $err"
            return [$self CancelOut $s error]
        }
        dict set s mutual $mutual
        $self End $s done "" ""
    }

    # Both users confirmed: verified.
    method MaybeDone {h s} {
        if {[dict get $s confirmed] && [dict get $s peer_confirmed]} {
            return [$self Trust $h $s 1]
        }
        $self Tell $s
        return $s
    }

    method Sas {h s} {
        set acc [$h account_jid]
        if {[dict get $s role] eq "initiator"} {
            lassign [list [dict get $s own_device] [dict get $s own_fp] [dict get $s nonce] \
                [dict get $s device] [dict get $s fp] [dict get $s peer_nonce]] i fpI nI r fpR nR
        } else {
            lassign [list [dict get $s device] [dict get $s fp] [dict get $s peer_nonce] \
                [dict get $s own_device] [dict get $s own_fp] [dict get $s nonce]] i fpI nI r fpR nR
        }
        verify_sas $acc [dict get $s sid] $i $fpI $r $fpR $nI $nR
    }

    method Get {sid} {
        if {![dict exists $Sessions $sid]} { Refuse NO_SESSION "no verification $sid" }
        dict get $Sessions $sid
    }

    # -- the initiator -----------------------------------------------------------

    tackymethod start {args} {
        set dev [dict get $args -device]
        set h [$self Handle]
        if {$h eq ""} { Refuse NOT_READY "this device has no OMEMO identity yet" }
        if {![::xmpp::client::pte_seal::isDeviceId $dev] || $dev == [$h device_id]} {
            Refuse NO_DEVICE "$dev is not another device of this account"
        }
        set row [$self Row $h $dev]
        if {$row eq "" || ![dict get $row active] || [dict get $row fingerprint] eq ""} {
            Refuse NO_DEVICE "$dev is not a listed device of this account with its key in"
        }
        if {[dict get $row trust] eq "compromised" || [dict get $row new_fingerprint] ne ""} {
            # Its key changed: pressing Verify is the user's word that the
            # key it claims is the one to compare. Pinned now (undecided,
            # untrusted staying), and a session over the old key ends.
            set running [$self LiveWith $dev]
            if {$running ne ""} { $self CancelOut [dict get $Sessions $running] error }
            if {[catch {$client omemo AcceptOwnKey $dev} ok] || !$ok} {
                Refuse KEY_CHANGED "the key of device $dev changed and its new key is not in"
            }
            set row [$self Row $h $dev]
            if {$row eq "" || [dict get $row fingerprint] eq ""} {
                Refuse NO_DEVICE "$dev is not a listed device of this account with its key in"
            }
        }
        set running [$self LiveWith $dev]
        if {$running ne ""} { return [$self Public [dict get $Sessions $running]] }
        if {[$self LiveCount] >= $MAX_SESSIONS} { Refuse BUSY "$MAX_SESSIONS verifications run already" }
        set sid [binary encode hex [tacky::crypto::random 16]]
        set s [$self New $h $sid $dev initiator [Hex [dict get $row fingerprint]]]
        dict set s commit [Commit $sid [$h device_id] [dict get $s nonce]]
        if {[$client pte_seal VerifiedKey $h $dev] eq ""} {
            dict set s state manual
        } else {
            set t [$self Targets $h $dev]
            if {[dict get $t manual]} { dict set s state manual }
        }
        $self Tell $s
        if {[dict get $s state] eq "waiting"} { $self Ask $sid }
        return [$self Public [dict get $Sessions $sid]]
    }

    # The request of session $sid sent (again) to where its device may be,
    # and the next try armed.
    method Ask {sid} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        catch {tacky::clock after cancel [dict get $s resend]}
        dict set s resend ""
        if {[dict get $s role] ne "initiator" || [dict get $s state] ne "waiting"
                || [dict get $s jid] ne "" || [dict get $s glare]} {
            $self Put $s
            return
        }
        set h [$self Handle]
        if {$h eq ""} { $self Put $s; return }
        set t [$self Targets $h [dict get $s device]]
        if {[dict get $t manual]} {
            dict set s state manual
            $self Tell $s
            return
        }
        set node [j request -ns $NS -sid $sid -device [dict get $s own_device] \
            -to [dict get $s device] -commit [dict get $s commit]]
        foreach jid [dict get $t targets] {
            if {$jid ni [dict get $s targets]} { dict lappend s targets $jid }
            $self Send $s $node [mymethod OnRequestAnswer $sid $jid] $jid
        }
        dict set s resend [tacky::clock after $RESEND_MS [mymethod Ask $sid]]
        $self Put $s
    }

    method OnRequestAnswer {sid jid stanza} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        if {![$self Live $s] || [dict get $s role] ne "initiator" || [dict get $s jid] ne ""} return
        set type [xsearch $stanza -get @type]
        if {$type eq "result"} {
            if {[dict get $s state] ne "waiting"} return
            dict set s jid $jid
            catch {tacky::clock after cancel [dict get $s resend]}
            dict set s resend ""
            $self Tell $s
            return
        }
        set cond [dict get [::tacky::xmpp::stanza_error $stanza] condition]
        switch -- $cond {
            conflict {
                # The other device runs the session it asked for (glare):
                # its request replaces this one here as it arrives.
                dict set s glare 1
                $self Put $s
            }
            service-unavailable - feature-not-implemented {
                set h [$self Handle]
                set row [expr {$h eq "" ? "" : [$self Row $h [dict get $s device]]}]
                if {$row ne "" && [dict getdef $row resource ""] eq [jid resource $jid]
                        && [dict get $s state] eq "waiting"} {
                    dict set s state manual
                    $self Tell $s
                }
            }
            default {}
        }
    }

    # -- the iq handlers -------------------------------------------------------

    # <info/>: which device this is, to our own full JIDs only.
    method OnInfo {stanza} {
        if {![$self IsOwnDevice [xsearch $stanza -get @from]]} { ::tacky::xmpp::fail forbidden }
        if {[xsearch $stanza info -ns $NS] eq ""} { ::tacky::xmpp::fail bad-request }
        set h [$self Handle]
        if {$h eq ""} { ::tacky::xmpp::fail service-unavailable }
        $client iq respond -for $stanza -payload [j info -ns $NS -device [$h device_id]]
    }

    method OnSet {stanza} {
        set from [xsearch $stanza -get @from]
        if {![$self IsOwnDevice $from]} { ::tacky::xmpp::fail forbidden }
        set from [jid norm $from]
        set node [lindex [xsearch $stanza verify -ns $NS] 0]
        if {$node eq ""} { ::tacky::xmpp::fail bad-request }
        set sid [xsearch $node -get @sid]
        set sealed [lindex [xsearch $node sealed -ns $NS_SEALED1] 0]
        if {![IsSid $sid] || $sealed eq ""} { ::tacky::xmpp::fail bad-request }
        set h [$self Handle]
        if {$h eq "" || [catch {$self Unseal $h $sid $sealed} opened]} {
            ::tacky::xmpp::fail item-not-found
        }
        lassign $opened dev text ts
        if {[catch {::tacky::core::xml::parse $text} doc]
                || [dict get $doc ns] ne $NS || [xsearch $doc -get @sid] ne $sid} {
            ::tacky::xmpp::fail item-not-found
        }
        if {abs([tacky::clock microseconds] - $ts) > $FRESH_MS * 1000} {
            ::tacky::xmpp::fail not-acceptable -text "stale"
        }
        set tag [dict get $doc tag]
        if {$tag eq "request"} {
            $self OnRequest $stanza $h $from $dev $sid $doc
            return
        }
        if {![dict exists $Sessions $sid]} { ::tacky::xmpp::fail item-not-found }
        set s [dict get $Sessions $sid]
        if {[dict get $s device] != $dev} { ::tacky::xmpp::fail item-not-found }
        # Bound to the full JID that answered the request (the initiator),
        # or that sent it (the responder): from it alone.
        if {[dict get $s jid] eq ""} {
            if {[dict get $s role] ne "initiator" || $from ni [dict get $s targets]} {
                ::tacky::xmpp::fail forbidden
            }
            dict set s jid $from
            catch {tacky::clock after cancel [dict get $s resend]}
            dict set s resend ""
            $self Put $s
        } elseif {[dict get $s jid] ne $from} {
            ::tacky::xmpp::fail forbidden
        }
        if {$tag eq "cancel"} {
            $client iq respond -for $stanza
            if {[$self Live $s]} {
                set reason [xsearch $doc -get @reason]
                if {$reason ni {mismatch timeout error conflict}} { set reason peer }
                $self End $s cancelled $reason peer
            }
            return
        }
        if {![$self Live $s]} { ::tacky::xmpp::fail not-acceptable -text "ended" }
        switch -- $tag {
            accept { $self OnAccept $stanza $h $s $doc }
            reveal { $self OnReveal $stanza $h $s $doc }
            confirm { $self OnConfirm $stanza $h $s }
            scanned { $self OnScanned $stanza $h $s $doc }
            default { ::tacky::xmpp::fail bad-request }
        }
    }

    # A device of ours asks: a session is made, the iq answered and our
    # nonce sent at once.
    method OnRequest {stanza h from dev sid doc} {
        lassign [xsearch $doc -get {@device @to @commit}] idev to commit
        if {![regexp {^[0-9a-f]{64}$} $commit]} { ::tacky::xmpp::fail bad-request }
        if {$idev ne $dev || $to ne [$h device_id]} { ::tacky::xmpp::fail item-not-found }
        # The same request again (a resend that crossed the answer).
        if {[dict exists $Sessions $sid]} {
            set s [dict get $Sessions $sid]
            if {[dict get $s role] eq "responder" && [dict get $s device] == $dev
                    && [dict get $s jid] eq $from && [dict get $s commit] eq $commit} {
                $client iq respond -for $stanza
                return
            }
            ::tacky::xmpp::fail not-acceptable -text "seen"
        }
        if {[dict exists $Seen $sid]} { ::tacky::xmpp::fail not-acceptable -text "seen" }
        set row [$self Row $h $dev]
        if {$row eq "" || [dict get $row trust] eq "compromised" || [dict get $row new_fingerprint] ne ""} {
            ::tacky::xmpp::fail not-acceptable -text "key changed"
        }
        # Glare: both asked. The request of the lower device id stands.
        set running [$self LiveWith $dev]
        if {$running ne ""} {
            set old [dict get $Sessions $running]
            if {[dict get $old role] eq "initiator" && [dict get $old state] eq "manual"} {
                # Ours went manual (nothing sent: its seal key or its
                # capabilities not in when the user pressed Verify), yet
                # the device speaks this: its request replaces ours, so
                # the user compares the emoji in one window, not the
                # fingerprints first and the emoji after.
                $self End $old cancelled conflict self
            } elseif {[dict get $old role] eq "initiator" && [dict get $old state] eq "waiting"
                    && [dict get $old peer_nonce] eq ""} {
                if {[$h device_id] < $dev} { ::tacky::xmpp::fail conflict }
                $self End $old cancelled conflict self
            } elseif {[dict get $old role] eq "responder"} {
                # It asked again from scratch (restarted, say): the new
                # request replaces the old one.
                $self End $old cancelled peer peer
            } else {
                ::tacky::xmpp::fail conflict
            }
        }
        if {[$self LiveCount] >= $MAX_SESSIONS} { ::tacky::xmpp::fail resource-constraint }
        set now [tacky::clock milliseconds]
        set recent [lmap at [dict getdef $Taken $dev {}] { if {$at <= $now - $WINDOW_MS} continue; set at }]
        if {[llength $recent] >= $REQUESTS_MAX} {
            dict set Taken $dev $recent
            ::tacky::xmpp::fail resource-constraint -text "asked too often"
        }
        lappend recent $now
        dict set Taken $dev $recent
        set s [$self New $h $sid $dev responder [Hex [dict get $row fingerprint]]]
        dict set s jid $from
        dict set s commit $commit
        $self Tell $s
        $client iq respond -for $stanza
        $self Send $s [j accept -ns $NS -sid $sid -nonce [dict get $s nonce]] [mymethod OnAnswer $sid]
    }

    # The answer to a message of ours within a session: an error ends it.
    method OnAnswer {sid stanza} {
        if {[xsearch $stanza -get @type] ne "error" || ![dict exists $Sessions $sid]} return
        # No answer in time is no refusal: the session's own life bounds it.
        if {[dict get [::tacky::xmpp::stanza_error $stanza] condition] eq "remote-server-timeout"} return
        set s [dict get $Sessions $sid]
        if {![$self Live $s]} return
        $self End $s cancelled error peer
    }

    method OnAccept {stanza h s doc} {
        set nonce [xsearch $doc -get @nonce]
        if {[dict get $s role] ne "initiator" || [dict get $s state] ne "waiting"
                || [dict get $s peer_nonce] ne ""} {
            ::tacky::xmpp::fail not-acceptable -text "out of order"
        }
        if {![IsNonce $nonce]} { ::tacky::xmpp::fail bad-request }
        $client iq respond -for $stanza
        dict set s peer_nonce $nonce
        dict set s glare 0
        set sid [dict get $s sid]
        $self Send $s [j reveal -ns $NS -sid $sid -nonce [dict get $s nonce]] [mymethod OnAnswer $sid]
        dict set s emoji [$self Sas $h $s]
        dict set s state ready
        $self Tell $s
    }

    method OnReveal {stanza h s doc} {
        set nonce [xsearch $doc -get @nonce]
        if {[dict get $s role] ne "responder" || [dict get $s state] ne "waiting"} {
            ::tacky::xmpp::fail not-acceptable -text "out of order"
        }
        if {![IsNonce $nonce]} { ::tacky::xmpp::fail bad-request }
        $client iq respond -for $stanza
        set want [Commit [dict get $s sid] [dict get $s device] $nonce]
        if {![tacky::crypto::equal $want [dict get $s commit]]} {
            jlog warn "verify: our device [dict get $s device] revealed a nonce that is not the one it committed to"
            $self CancelOut $s error
            return
        }
        dict set s peer_nonce $nonce
        dict set s emoji [$self Sas $h $s]
        dict set s state ready
        $self Tell $s
    }

    method OnConfirm {stanza h s} {
        if {[dict get $s state] ne "ready" || [dict get $s peer_confirmed]} {
            ::tacky::xmpp::fail not-acceptable -text "out of order"
        }
        $client iq respond -for $stanza
        dict set s peer_confirmed 1
        $self MaybeDone $h $s
    }

    # The other device scanned our code: its MAC under our secret is its
    # word for its own key, which must be the one pinned for it here.
    method OnScanned {stanza h s doc} {
        if {[dict get $s state] ne "ready"} { ::tacky::xmpp::fail not-acceptable -text "out of order" }
        if {[catch {binary decode base64 -strict [xsearch $doc -get @mac]} mac] || [string length $mac] != 32} {
            ::tacky::xmpp::fail bad-request
        }
        set want [Mac [dict get $s vsec] [$h account_jid] [dict get $s sid] \
            [dict get $s own_device] [dict get $s own_fp] [dict get $s device] [dict get $s fp]]
        if {![tacky::crypto::equal $mac $want]} {
            jlog warn "verify: our device [dict get $s device] sent a MAC our code does not give"
            $self CancelOut $s error
            ::tacky::xmpp::fail not-acceptable -text "mac"
        }
        $client iq respond -for $stanza
        $self Trust $h $s 1
    }

    # -- what the user says ----------------------------------------------------

    tackymethod confirm {args} {
        set s [$self Get [dict get $args -sid]]
        set h [$self Handle]
        if {$h eq ""} { Refuse NOT_READY "this device has no OMEMO identity yet" }
        switch -- [dict get $s state] {
            waiting { Refuse NOT_READY "the other device has not shown the emoji yet" }
            manual {
                dict set s confirmed 1
                return [$self Public [$self Trust $h $s 0]]
            }
            ready {}
            default { Refuse NO_SESSION "the verification ended" }
        }
        if {[dict get $s confirmed]} { return [$self Public $s] }
        dict set s confirmed 1
        set sid [dict get $s sid]
        $self Send $s [j confirm -ns $NS -sid $sid] [mymethod OnAnswer $sid]
        $self Public [$self MaybeDone $h $s]
    }

    tackymethod cancel {args} {
        set s [$self Get [dict get $args -sid]]
        set reason [dict getdef $args -reason user]
        if {$reason ni {user mismatch}} { Refuse BAD_REASON "a reason is user or mismatch" }
        if {![$self Live $s]} { return [$self Public $s] }
        $self Public [$self CancelOut $s $reason]
    }

    # {jid keys {dev fp ...} verify S vsec V trust 0|1}: what a scanned code
    # says; an error naming BAD_URI for anything else.
    proc ParseCode {uri} {
        set uri [string trim $uri]
        if {![regexp -nocase {^xmpp:([^?]+)\?(.*)$} $uri -> address query]} {
            Refuse BAD_URI "not a code"
        }
        if {[catch {Unescape $address} address] || [catch {jid norm [jid bare $address]} bare]} {
            Refuse BAD_URI "the code names no JID"
        }
        set out [dict create jid $bare keys {} verify "" vsec "" trust 0]
        if {[regexp -nocase {^trust-message(;|$)} $query]} {
            dict set out trust 1
            return $out
        }
        foreach part [split $query ";"] {
            set eq [string first = $part]
            if {$eq < 0} continue
            if {[catch {Unescape [string range $part 0 [expr {$eq - 1}]]} k]
                    || [catch {Unescape [string range $part [expr {$eq + 1}] end]} v]} {
                Refuse BAD_URI "a broken escape"
            }
            if {[regexp -nocase {^omemo-sid-([0-9]+)$} $k -> dev]} {
                if {[regexp {^[0-9A-Fa-f\s:]+$} $v]} { dict set out keys [scan $dev %lld] [Hex $v] }
            } elseif {$k eq "verify"} {
                dict set out verify $v
            } elseif {$k eq "vsec"} {
                dict set out vsec $v
            }
        }
        if {![dict size [dict get $out keys]]} { Refuse BAD_URI "the code carries no key" }
        return $out
    }

    tackymethod scan {args} {
        set s [$self Get [dict get $args -sid]]
        set h [$self Handle]
        if {$h eq ""} { Refuse NOT_READY "this device has no OMEMO identity yet" }
        if {![$self Live $s]} { Refuse NO_SESSION "the verification ended" }
        set acc [$h account_jid]
        set dev [dict get $s device]
        set uri [dict get $args -uri]
        set code [ParseCode $uri]
        if {[dict get $code jid] ne $acc} { Refuse BAD_URI "the code is another account's" }
        if {[dict get $code trust]} {
            # A XEP-0434 trust message: read before anything is applied, it
            # must name this account and trust the key pinned for the
            # device, never distrust it; a code refused changes nothing
            # (issue #90). The device is then verified as by a plain code,
            # and the rest of the URI applied as the user's scan
            # (omemo apply_trust_uri: a device they declined stays so).
            if {[catch {$client omemo TrustUriPins $uri} u]} { Refuse BAD_URI $u }
            if {[dict get $u jid] ne $acc} { Refuse BAD_URI "the code is another account's" }
            set fp [dict get $s fp]
            set trusts [lmap p [dict get $u trust] { Hex $p }]
            set distrusts [lmap p [dict get $u distrust] { Hex $p }]
            if {$fp ni $trusts || $fp in $distrusts} {
                Refuse KEY_MISMATCH "the code does not trust the key pinned for device $dev"
            }
            if {![$self PinHolds $h $s]} {
                return [$self Public [$self CancelOut $s error]]
            }
            if {[catch {$client omemo SetTrust -jid $acc -device $dev -state trusted} err]} {
                jlog warn "verify: our device $dev not trusted: $err"
                return [$self Public [$self CancelOut $s error]]
            }
            if {[catch {$client omemo apply_trust_uri -uri $uri} err]} {
                jlog warn "verify: the rest of the trust message not applied: $err"
            }
            dict set s mutual 0
            return [$self Public [$self End $s done "" ""]]
        }
        set other [dict get $code verify]
        if {$other ne "" && $other ne [dict get $s sid]} { Refuse BAD_URI "the code is from another verification" }
        set keys [dict get $code keys]
        if {![dict exists $keys $dev] || [dict get $keys $dev] ne [dict get $s fp]} {
            Refuse KEY_MISMATCH "the code's key is not the one pinned for device $dev"
        }
        set vsec ""
        if {$other ne "" && [dict get $code vsec] ne ""} {
            if {[catch {UnB64Url [dict get $code vsec]} vsec] || [string length $vsec] != 32} {
                Refuse BAD_URI "the code's secret is malformed"
            }
        }
        if {![$self PinHolds $h $s]} {
            return [$self Public [$self CancelOut $s error]]
        }
        if {[catch {$client omemo SetTrust -jid $acc -device $dev -state trusted} err]} {
            jlog warn "verify: our device $dev not trusted: $err"
            return [$self Public [$self CancelOut $s error]]
        }
        if {$vsec eq "" || [dict get $s state] ne "ready" || [dict get $s jid] eq ""} {
            dict set s mutual 0
            return [$self Public [$self End $s done "" ""]]
        }
        # The other device checks our MAC under its secret and verifies us.
        set mac [Mac $vsec $acc [dict get $s sid] $dev [dict get $s fp] \
            [dict get $s own_device] [dict get $s own_fp]]
        dict set s scanning 1
        dict set s confirmed 1
        $self Put $s
        set sid [dict get $s sid]
        $self Send $s [j scanned -ns $NS -sid $sid -mac [binary encode base64 $mac]] \
            [mymethod OnScannedAnswer $sid]
        return [$self Public $s]
    }

    method OnScannedAnswer {sid stanza} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        if {![$self Live $s]} return
        dict set s mutual [expr {[xsearch $stanza -get @type] eq "result"}]
        $self End $s done "" ""
    }

    tackymethod sessions {args} {
        set out {}
        set now [tacky::clock milliseconds]
        dict for {sid s} $Sessions {
            if {![$self Live $s] && $now - [dict get $s ended] > $KEEP_MS} continue
            lappend out [$self Public $s]
        }
        return $out
    }

    # -- the reminder ------------------------------------------------------------

    # Our other devices, listed, their key in, never decided about here, or
    # whose key changed (compromised, or a new key claimed: the window again,
    # since 1.4.0): their trust_list rows with `online`.
    tackymethod undecided {args} {
        set h [$self Handle]
        if {$h eq ""} { return {} }
        set online {}
        foreach r [$self Resources] {
            set d [$self DevOf $h [lindex $r 0]]
            if {$d ne ""} { dict set online $d 1 }
        }
        set out {}
        foreach row [$h trust_list -jid [$h account_jid]] {
            set dev [dict get $row device]
            if {$dev == [$h device_id] || ![dict get $row active] || [dict get $row fingerprint] eq ""} continue
            if {[dict get $row trust] ne "undecided" && [dict get $row trust] ne "compromised"
                    && [dict get $row new_fingerprint] eq ""} continue
            dict set row online [dict exists $online $dev]
            lappend out $row
        }
        return $out
    }

    method EmitUndecided {rows} {
        $client emit verify <Undecided> -devices $rows
    }

    # A fresh session (not a resume): what was seen online is forgotten, so
    # the devices online are told again as their presence comes; a request
    # still waiting goes out again.
    method OnSession {args} {
        set Online {}
        set InfoDev {}
        set InfoAsked {}
        $self InfoForget
        set Announced {}
        set Due {}
        tacky::clock after cancel $DueTimer
        set DueTimer ""
        dict for {sid s} $Sessions {
            if {[dict get $s role] eq "initiator" && [dict get $s state] eq "waiting"} {
                tacky::clock after idle [mymethod Ask $sid]
            }
        }
    }

    method OnPresence {args} { $self Soon $args }
    method OnTrustList {args} { $self Soon $args }

    # A change of our own JID's presence or devices: looked at once the
    # burst is over.
    method Soon {ev} {
        if {[catch {$self Me} me] || [catch {jid norm [dict getdef $ev -jid ""]} jid]
                || $jid ne $me || $LookToken ne ""} return
        set LookToken [tacky::clock after idle [mymethod Look]]
    }

    # Our resources as they are now: those gone are forgotten (their device
    # may be told again when it comes back), those new may wake a waiting
    # request, and each one's device, when undecided, is due to be told.
    method Look {} {
        set LookToken ""
        set h [$self Handle]
        set now {}
        foreach r [$self Resources] { dict set now [lindex $r 0] [lrange $r 1 2] }
        set fresh 0
        foreach jid [dict keys $Online] {
            if {![dict exists $now $jid]} {
                dict unset InfoDev $jid
                dict unset InfoAsked $jid
                $self InfoForget $jid
            }
        }
        dict for {jid r} $now {
            lassign $r known features
            if {$known && $NS in $features
                    && (![dict exists $Online $jid] || ![lindex [dict get $Online $jid] 0])} { set fresh 1 }
        }
        set Online $now
        if {$h eq ""} return
        # Devices no longer online lose their mark.
        set onlineDevs {}
        dict for {jid r} $Online {
            set d [$self DevOf $h $jid]
            if {$d ne ""} { dict set onlineDevs $d 1 }
        }
        foreach d [dict keys $Announced] {
            if {![dict exists $onlineDevs $d]} { dict unset Announced $d }
        }
        if {$fresh} {
            dict for {sid s} $Sessions {
                if {[dict get $s role] eq "initiator" && [dict get $s state] eq "waiting"
                        && [dict get $s jid] eq ""} { $self Ask $sid }
            }
        }
        set undecided {}
        foreach row [$self undecided] { dict set undecided [dict get $row device] 1 }
        dict for {jid r} $Online {
            lassign $r known features
            set d [$self DevOf $h $jid]
            if {$d eq ""} {
                if {$known && $NS in $features && ![dict exists $InfoAsked $jid]} {
                    dict set InfoAsked $jid 1
                    $client iq request -type get -to $jid -timeout $ANSWER_TIMEOUT_MS \
                        -payload [j info -ns $NS] -command [mymethod OnInfoAnswer $jid]
                }
                continue
            }
            if {![dict exists $undecided $d] || [dict exists $Announced $d]
                    || [$self LiveWith $d] ne ""} continue
            dict set Due $d 1
        }
        if {[dict size $Due] && $DueTimer eq ""} {
            set DueTimer [tacky::clock after $GATHER_MS [mymethod Announce]]
        }
    }

    method OnInfoAnswer {jid stanza} {
        if {![dict exists $Online $jid]} return
        set dev ""
        if {[xsearch $stanza -get @type] eq "result"} { set dev [xsearch $stanza info -ns $NS -get @device] }
        if {![::xmpp::client::pte_seal::isDeviceId $dev]} {
            # Not answered with a device: a resource signed in moments ago
            # whose OMEMO is not up yet says service-unavailable; asked
            # again a little later, a few times.
            dict incr InfoTries $jid
            if {[dict get $InfoTries $jid] < $INFO_TRIES && ![dict exists $InfoTimers $jid]} {
                dict set InfoTimers $jid [tacky::clock after $INFO_RETRY_MS [mymethod InfoAgain $jid]]
            }
            return
        }
        dict set InfoDev $jid $dev
        $self Look
    }

    method InfoAgain {jid} {
        dict unset InfoTimers $jid
        if {![dict exists $Online $jid] || [dict exists $InfoDev $jid]} return
        dict unset InfoAsked $jid
        $self Look
    }

    # The <info/> retries of $jid (of every full JID with none) dropped.
    method InfoForget {{jid ""}} {
        foreach j [if {$jid eq ""} {dict keys $InfoTimers} else {list $jid}] {
            if {[dict exists $InfoTimers $j]} { tacky::clock after cancel [dict get $InfoTimers $j] }
            dict unset InfoTimers $j
        }
        if {$jid eq ""} { set InfoTries {} } else { dict unset InfoTries $jid }
    }

    # The devices due, still undecided, online and in no session, told.
    method Announce {} {
        set DueTimer ""
        set due $Due
        set Due {}
        set rows {}
        foreach row [$self undecided] {
            set d [dict get $row device]
            if {![dict exists $due $d] || ![dict get $row online] || [dict exists $Announced $d]
                    || [$self LiveWith $d] ne ""} continue
            dict set Announced $d 1
            lappend rows $row
        }
        if {[llength $rows]} { $self EmitUndecided $rows }
    }
}
