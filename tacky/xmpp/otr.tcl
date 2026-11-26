# tacky::xmpp::otr: Off-the-Record Messaging, protocol version 3, with the
# Socialist Millionaires' Protocol -- the protocol only, in Tcl, over
# tacky::otr's objects, which hold every key and secret (the private
# exponents, the session keys, the commitment's r, SMP's exponents and the
# hashed secret: the crate tacky-otr, tacky-crypto's src/otr until 1.3). No XMPP, no I/O, no clock but the
# heartbeat's, no persistence: a caller feeds received bodies in and sends
# the bodies it gets back. The client's module (modules/otr.tcl) puts them in
# <message/> stanzas as XEP-0364 says. Section names in quotes are the OTR v3
# specification's ("Off-the-Record Messaging Protocol version 3").
#
#   ::tacky::xmpp::otr::new -key DSAHANDLE ?-tag N? ?-max N? ?-accept 0|1?
#       -> a session (otrsN). -key is a tacky::otr::dsa_* handle, the
#          caller's: the session uses it and never frees it. -tag our instance
#          tag (0x100 or more; 0, the default, draws one). -max the longest
#          body handed back (0: never fragment; else at least 64). -accept 0
#          holds an offer (a query, a v3 whitespace tag, a D-H Commit) without
#          answering it: `receive` reports it (offer 1) and `accept` answers
#          it later; 1 (the default) answers at once, as libotr's
#          OTRL_POLICY_ALLOW_V3 with WHITESPACE_START_AKE does.
#   ::tacky::xmpp::otr::close S         every handle the session made is freed
#                                        and wiped
#   ::tacky::xmpp::otr::query S         -> "?OTRv3?", the query a user's "start"
#                                        sends (a stale AKE is forgotten)
#   ::tacky::xmpp::otr::start S         -> bodies: a D-H Commit, to begin the AKE
#                                        without a query
#   ::tacky::xmpp::otr::accept S        -> bodies: the held offer answered (a
#                                        D-H Key for a held commit, else a D-H
#                                        Commit); from then on offers are answered
#   ::tacky::xmpp::otr::receive S BODY ?NOW?
#       -> a dict, BODY anything that arrived (NOW the clock in seconds, for
#          the heartbeat; default [clock seconds]):
#          status   none (consumed: an AKE step, a heartbeat, a TLV-only
#                   message, a dropped one), plaintext (`text` is for the
#                   user), error (`text` says what: the peer's error
#                   message, or ours, already in `send`), fragment (more are
#                   expected)
#          text     the plaintext, UTF-8 decoded (invalid sequences replaced)
#          encrypted 1 when `text` came out of a Data Message
#          send     the bodies to transmit, in order
#          state    plaintext | encrypted | finished, after this body
#          changed  1 when the state or the session's keys changed (a new AKE)
#          ended    1 when the peer ended the session (TLV 1)
#          offer    1 when an offer arrived that -accept 0 held
#          smp      {} or a dict {event asked|progress|succeeded|failed|aborted
#                   question Q}: asked wants `smp_respond`
#          tlvs     the Data Message's TLVs, a list of {type value}
#   ::tacky::xmpp::otr::send S TEXT ?TLVS?  -> bodies: one Data Message (or
#          its fragments) with TEXT (UTF-8 encoded) and TLVS ({type value}
#          pairs); an error unless encrypted -- this engine never puts a
#          secret chat's text on the wire in clear
#   ::tacky::xmpp::otr::heartbeat S     -> bodies: an empty Data Message
#   ::tacky::xmpp::otr::disconnect S    -> bodies: TLV 1 when encrypted; the
#          keys are forgotten and the state is plaintext
#   ::tacky::xmpp::otr::smp_start S SECRET ?QUESTION? -> bodies: SMP message 1
#          (TLV 2, or 7 with the question); a run under way is aborted first
#   ::tacky::xmpp::otr::smp_respond S SECRET -> bodies: message 2, answering
#          an `asked`; an error when nothing was asked
#   ::tacky::xmpp::otr::smp_abort S     -> bodies: TLV 6
#   ::tacky::xmpp::otr::state S         -> plaintext | encrypted | finished
#   ::tacky::xmpp::otr::describe S      -> dict: state, auth (none |
#          awaiting_dhkey | awaiting_revealsig | awaiting_sig), tag, their_tag,
#          fingerprint (the peer's, 40 upper-case hex; "" before an AKE),
#          ssid (16 hex; "" before), ssid_bold (first | second | ""), smp
#          (expect1..expect4 | asked), smp_question (the peer's question
#          while asked, "" otherwise), held (1 while an offer is held)
#   ::tacky::xmpp::otr::hex BYTES       -> upper-case hex, a fingerprint's form
#   ::tacky::xmpp::otr::is_otr BODY     -> 1 for a body the protocol owns: an
#          encoded message, a fragment, a query, an error message
#   ::tacky::xmpp::otr::whitespace_tag BODY -> {} or {offers3 0|1 text T}:
#          a tagged plaintext's offer and the text with the tag taken out
#
# Policy, fixed: only version 3. A query or tag that offers 2 without 3 gets
# no answer, an encoded message of another version is dropped, and no
# version-2 D-H Commit is answered ("?OTRv3?" is the only query sent). An
# error message is reported, never answered with a query. The instance tags
# ("Instance Tags"): a message whose receiver tag is neither 0 nor ours, or
# whose sender tag is below 0x100, is dropped; receiver 0 only for a D-H
# Commit. Fragments ("Fragmentation") are always reassembled, within 256 KiB
# and 4096 pieces; a non-fragment forgets what was gathered. MPIs of the
# AKE and the Data Messages must be in the minimum-length encoding. Old MAC
# keys are revealed in the next Data Message ("Revealing MAC Keys"). A
# heartbeat (an empty Data Message, IGNORE_UNREADABLE) goes out when a
# message arrives and nothing was sent for 60 seconds, as libotr does, so the
# keys rotate. TLV 8 (the extra symmetric key) is ignored.
#
# Errors raise with -errorcode {OTR STATE ...} (not allowed now), {OTR ARG
# ...}; `receive` never raises on what the peer sent.

package require tacky::crypto
package require tacky::otr
package require tacky::core::clock
package provide tacky::xmpp::otr 0.1

namespace eval ::tacky::xmpp::otr {
    variable Seq 0
    # session id -> the session's dict (below)
    variable S
    array set S {}

    variable VERSION 3
    variable T_COMMIT 0x02
    variable T_DATA 0x03
    variable T_DHKEY 0x0a
    variable T_REVEAL 0x11
    variable T_SIG 0x12
    variable FLAG_IGNORE 0x01
    variable MIN_TAG 0x100
    variable REASSEMBLY_MAX [expr {256 * 1024}]
    variable FRAGMENTS_MAX 4096
    variable MPI_MAX 196
    variable HEARTBEAT 60

    variable WS_BASE " \t  \t\t\t\t \t \t \t  "
    variable WS_V1 " \t \t  \t "
    variable WS_V2 "  \t\t  \t "
    variable WS_V3 "  \t\t  \t\t"

    namespace path ::tacky::otr
}

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

proc ::tacky::xmpp::otr::hex {bytes} {
    return [string toupper [binary encode hex $bytes]]
}

proc ::tacky::xmpp::otr::Fail {code msg} {
    return -code error -errorcode [list OTR $code] $msg
}

proc ::tacky::xmpp::otr::U16 {n} { binary format S $n }
proc ::tacky::xmpp::otr::U32 {n} { binary format I $n }
proc ::tacky::xmpp::otr::Data {bytes} { return [binary format I [string length $bytes]]$bytes }

# An MPI of a big-endian magnitude.
proc ::tacky::xmpp::otr::Mpi {magnitude} {
    set m [string trimleft $magnitude \x00]
    return [binary format I [string length $m]]$m
}

# A reader over bytes: a dict {b BYTES at N}. Each Read* returns the value
# and advances, or raises {OTR PARSE} which the receive path catches.
proc ::tacky::xmpp::otr::Take {rdVar n} {
    upvar 1 $rdVar rd
    set at [dict get $rd at]
    set b [dict get $rd b]
    if {$n < 0 || $at + $n > [string length $b]} {
        return -code error -errorcode {OTR PARSE} "short message"
    }
    dict set rd at [expr {$at + $n}]
    return [string range $b $at [expr {$at + $n - 1}]]
}
proc ::tacky::xmpp::otr::ReadU8 {rdVar} {
    upvar 1 $rdVar rd
    binary scan [Take rd 1] cu v
    return $v
}
proc ::tacky::xmpp::otr::ReadU16 {rdVar} {
    upvar 1 $rdVar rd
    binary scan [Take rd 2] Su v
    return $v
}
proc ::tacky::xmpp::otr::ReadU32 {rdVar} {
    upvar 1 $rdVar rd
    binary scan [Take rd 4] Iu v
    return $v
}
proc ::tacky::xmpp::otr::ReadData {rdVar} {
    upvar 1 $rdVar rd
    set n [ReadU32 rd]
    return [Take rd $n]
}
# An MPI, length included, in the minimum-length encoding and at most
# MPI_MAX bytes: as received, for the MACs and the crypto objects.
proc ::tacky::xmpp::otr::ReadMpi {rdVar {max 196}} {
    upvar 1 $rdVar rd
    set n [ReadU32 rd]
    if {$n > $max} { return -code error -errorcode {OTR PARSE} "MPI too long" }
    set m [Take rd $n]
    if {$n > 0 && [string index $m 0] eq "\x00"} {
        return -code error -errorcode {OTR PARSE} "MPI with a leading zero"
    }
    return [binary format I $n]$m
}
proc ::tacky::xmpp::otr::Done {rd} {
    expr {[dict get $rd at] == [string length [dict get $rd b]]}
}
proc ::tacky::xmpp::otr::Reader {bytes} {
    dict create b $bytes at 0
}

# Numeric comparison of two MPIs (length included, minimum-length), as the
# spec compares public values: the longer is the greater.
proc ::tacky::xmpp::otr::MpiCompare {a b} {
    set la [string length $a]
    set lb [string length $b]
    if {$la != $lb} { return [expr {$la < $lb ? -1 : 1}] }
    return [string compare $a $b]
}

# ---------------------------------------------------------------------------
# Sessions
# ---------------------------------------------------------------------------

proc ::tacky::xmpp::otr::new {args} {
    variable S
    variable Seq
    variable MIN_TAG
    set opts [dict merge {-key "" -tag 0 -max 0 -accept 1} $args]
    foreach k [dict keys $opts] {
        if {$k ni {-key -tag -max -accept}} { Fail ARG "unknown option $k" }
    }
    set key [dict get $opts -key]
    if {$key eq ""} { Fail ARG "new: -key is required" }
    set tag [dict get $opts -tag]
    if {![string is entier -strict $tag] || $tag < 0 || $tag > 0xffffffff
            || ($tag != 0 && $tag < $MIN_TAG)} {
        Fail ARG "an instance tag is 0 or 0x100 to 0xffffffff"
    }
    while {$tag < $MIN_TAG} {
        binary scan [::tacky::crypto::random 4] Iu tag
    }
    set max [dict get $opts -max]
    if {![string is entier -strict $max] || $max < 0 || ($max > 0 && $max < 64)} {
        Fail ARG "-max is 0 or at least 64"
    }
    set id otrs[incr Seq]
    set S($id) [dict create \
        key $key \
        our_pub [dsa_public $key] \
        our_fp [dsa_fingerprint $key] \
        tag $tag their_tag 0 max $max \
        accept [expr {!![dict get $opts -accept]}] \
        held "" \
        msgstate plaintext \
        auth none ake_dh "" \
        commit_msg "" dhkey_msg "" revealsig_msg "" \
        our_hashgx "" their_encgx "" their_hashgx "" their_pub_mpi "" \
        ssid "" ssid_bold 0 their_fp "" \
        our {} our_keyid 0 their {} their_keyid 0 sk {} saved_macs "" \
        smp "" smpstate expect1 smp_asked 0 smp_question "" \
        frag "" frag_k 0 frag_n 0 \
        lastsent 0]
    return $id
}

proc ::tacky::xmpp::otr::Get {s} {
    variable S
    if {![info exists S($s)]} { Fail ARG "no such OTR session: $s" }
    return $S($s)
}

proc ::tacky::xmpp::otr::close {s} {
    variable S
    if {![info exists S($s)]} return
    set st $S($s)
    ClearKeys st
    ClearAke st
    ClearSmp st
    unset S($s)
    return
}

proc ::tacky::xmpp::otr::state {s} {
    return [dict get [Get $s] msgstate]
}

# The strings here are chosen with if, never expr: expr's result is a value
# Tcl reads as a number when it can, so hex of digits and one e came out
# as Inf, and leading zeros or 0x were lost (an ssid, a fingerprint, the
# peer's SMP question).
proc ::tacky::xmpp::otr::describe {s} {
    set st [Get $s]
    set bold [dict get {0 "" 1 first 2 second} [dict get $st ssid_bold]]
    set smp [expr {[dict get $st smp_asked] ? "asked" : [dict get $st smpstate]}]
    set fp ""
    if {[dict get $st their_fp] ne ""} { set fp [hex [dict get $st their_fp]] }
    set ssid ""
    if {[dict get $st ssid] ne ""} { set ssid [string tolower [binary encode hex [dict get $st ssid]]] }
    set question ""
    if {[dict get $st smp_asked]} { set question [dict get $st smp_question] }
    return [dict create \
        state [dict get $st msgstate] \
        auth [dict get $st auth] \
        tag [dict get $st tag] \
        their_tag [dict get $st their_tag] \
        fingerprint $fp \
        ssid $ssid \
        ssid_bold $bold \
        smp $smp \
        smp_question $question \
        held [expr {[dict get $st held] ne ""}]]
}

# Forget the data phase's keys ("forget all encryption keys"): every pair
# and pairing handle freed, nothing revealed.
proc ::tacky::xmpp::otr::ClearKeys {stVar} {
    upvar 1 $stVar st
    foreach {id h} [dict get $st our] { catch {dh_free $h} }
    dict for {ij k} [dict get $st sk] { catch {keys_free [dict get $k h]} }
    dict set st our {}
    dict set st their {}
    dict set st sk {}
    dict set st our_keyid 0
    dict set st their_keyid 0
    dict set st saved_macs ""
    dict set st ssid ""
    dict set st ssid_bold 0
}

proc ::tacky::xmpp::otr::ClearAke {stVar} {
    upvar 1 $stVar st
    if {[dict get $st ake_dh] ne ""} { catch {dh_free [dict get $st ake_dh]} }
    foreach k {ake_dh commit_msg dhkey_msg revealsig_msg our_hashgx their_encgx their_hashgx their_pub_mpi} {
        dict set st $k ""
    }
    dict set st auth none
}

proc ::tacky::xmpp::otr::ClearSmp {stVar} {
    upvar 1 $stVar st
    if {[dict get $st smp] ne ""} { catch {smp_free [dict get $st smp]} }
    dict set st smp ""
    dict set st smpstate expect1
    dict set st smp_asked 0
    dict set st smp_question ""
}

proc ::tacky::xmpp::otr::ClearFrag {stVar} {
    upvar 1 $stVar st
    dict set st frag ""
    dict set st frag_k 0
    dict set st frag_n 0
}

# Runs BODY on the session's dict as `st`, writing it back however BODY
# ends: an error inside leaves every change made before it.
proc ::tacky::xmpp::otr::With {s body} {
    variable S
    Get $s
    upvar 1 st st
    set st $S($s)
    set code [catch {uplevel 1 $body} result opts]
    set S($s) $st
    dict incr opts -level
    return -options $opts $result
}

# ---------------------------------------------------------------------------
# Wire encoding and fragments
# ---------------------------------------------------------------------------

# The header proper: SHORT version, BYTE type, INT sender, INT receiver.
proc ::tacky::xmpp::otr::Head {stVar type {receiver ""}} {
    upvar 1 $stVar st
    variable VERSION
    if {$receiver eq ""} { set receiver [dict get $st their_tag] }
    return [binary format ScII $VERSION $type [dict get $st tag] $receiver]
}

proc ::tacky::xmpp::otr::Encode {bin} {
    return "?OTR:[binary encode base64 $bin]."
}

# A body as it goes out: whole, or as the spec's fragments
# ("?OTR|%x|%x,%hu,%hu,%s," with libotr's zero-padded fields).
proc ::tacky::xmpp::otr::Emit {stVar body {receiver ""}} {
    upvar 1 $stVar st
    variable FRAGMENTS_MAX
    if {$receiver eq ""} { set receiver [dict get $st their_tag] }
    set max [dict get $st max]
    set len [string length $body]
    if {$max == 0 || $len <= $max} { return [list $body] }
    # "?OTR|" 8 "|" 8 "," 5 "," 5 "," piece ","
    set piece [expr {$max - 36}]
    set n [expr {($len + $piece - 1) / $piece}]
    if {$n > $FRAGMENTS_MAX} { Fail ARG "message too long to fragment" }
    set out {}
    for {set k 1} {$k <= $n} {incr k} {
        set from [expr {($k - 1) * $piece}]
        lappend out [format "?OTR|%08x|%08x,%05u,%05u,%s," [dict get $st tag] $receiver \
            $k $n [string range $body $from [expr {$from + $piece - 1}]]]
    }
    return $out
}

# ---------------------------------------------------------------------------
# The AKE ("The protocol state machine", "Authenticated Key Exchange")
# ---------------------------------------------------------------------------

# Bob: a fresh pair and its D-H Commit; AWAITING_DHKEY.
proc ::tacky::xmpp::otr::SendCommit {stVar} {
    upvar 1 $stVar st
    variable T_COMMIT
    ClearAke st
    # The receiver tag of a commit is 0: a query has none, and a peer that
    # restarted since an earlier session has a new one ("Instance Tags").
    # The session's own their_tag stays: while the AKE runs on an
    # encrypted session its Data Messages still go to the instance we
    # have, and a receiver tag of 0 on one of those is dropped by the
    # peer (ReceiveEncoded here does the same; AUDIT-2026-10-22 item 8).
    # The D-H Key that answers sets their_tag from its sender.
    set dh [dh_new]
    dict set st ake_dh $dh
    lassign [dh_commit $dh] encgx hashgx
    dict set st our_hashgx $hashgx
    set msg [Encode [Head st $T_COMMIT 0][Data $encgx][Data $hashgx]]
    dict set st commit_msg $msg
    dict set st auth awaiting_dhkey
    return [Emit st $msg 0]
}

# Alice: the commit's fields kept, a fresh pair, the D-H Key; AWAITING_REVEALSIG.
proc ::tacky::xmpp::otr::SendDhKey {stVar encgx hashgx} {
    upvar 1 $stVar st
    variable T_DHKEY
    ClearAke st
    dict set st their_encgx $encgx
    dict set st their_hashgx $hashgx
    set dh [dh_new]
    dict set st ake_dh $dh
    set msg [Encode [Head st $T_DHKEY][dh_public $dh]]
    dict set st dhkey_msg $msg
    dict set st auth awaiting_revealsig
    return [Emit st $msg]
}

# The encrypted signature both signature messages carry: X = PUBKEY ||
# keyid || sig(M), M = MAC_m1(first || second || PUBKEY || keyid),
# encrypted under c, then DATA(it) and the first 160 bits of its MAC under
# m2, "including the four-byte length". first and second are the two D-H
# MPIs in the order the signer uses: its own first.
proc ::tacky::xmpp::otr::EncSig {stVar first second c m1 m2} {
    upvar 1 $stVar st
    set dh [dict get $st ake_dh]
    set pub [dict get $st our_pub]
    set keyid [U32 1]
    set mac [dh_mac $dh $m1 $first$second$pub$keyid]
    set x $pub$keyid[dsa_sign [dict get $st key] $mac]
    set enc [Data [dh_crypt $dh $c $x]]
    return $enc[string range [dh_mac $dh $m2 $enc] 0 19]
}

# The counterpart: the MAC checked, X decrypted and parsed, the signature
# checked over M built as the sender built it. -> {fingerprint keyid}, or
# raises {OTR PARSE} / {OTR AUTH}.
proc ::tacky::xmpp::otr::CheckEncSig {stVar rdVar first second c m1 m2} {
    upvar 1 $stVar st $rdVar rd
    set dh [dict get $st ake_dh]
    set start [dict get $rd at]
    set enc [ReadData rd]
    set mac [Take rd 20]
    set signed [string range [dict get $rd b] $start [expr {$start + 4 + [string length $enc] - 1}]]
    if {![dh_verify $dh $m2 $signed $mac]} {
        return -code error -errorcode {OTR AUTH} "the signature's MAC does not verify"
    }
    set x [Reader [dh_crypt $dh $c $enc]]
    if {[ReadU16 x] != 0} { return -code error -errorcode {OTR PARSE} "not a DSA key" }
    foreach i {1 2 3 4} { ReadMpi x 513 }
    set pub [string range [dict get $x b] 0 [expr {[dict get $x at] - 1}]]
    set keyid [ReadU32 x]
    set sig [Take x 40]
    if {![Done $x] || $keyid == 0} { return -code error -errorcode {OTR PARSE} "malformed signature" }
    set m [dh_mac $dh $m1 $first$second$pub[U32 $keyid]]
    if {![dsa_verify $pub $m $sig]} {
        return -code error -errorcode {OTR AUTH} "the signature does not verify"
    }
    return [list [fingerprint $pub] $keyid]
}

# "Upon completing the AKE": the AKE's pair is our keyid 1, a fresh one
# keyid 2; their key from the AKE is their_keyid; every earlier key is
# forgotten (unrevealed, as libotr does on a new AKE) and so is SMP.
proc ::tacky::xmpp::otr::GoEncrypted {stVar their_fp their_keyid bold} {
    upvar 1 $stVar st
    set ssid [dict get $st ssid]
    ClearKeys st
    dict set st ssid $ssid
    ClearSmp st
    set ake [dict get $st ake_dh]
    dh_forget $ake
    dict set st ake_dh ""
    dict set st our [dict create 1 $ake 2 [dh_new]]
    dict set st our_keyid 2
    dict set st their [dict create $their_keyid [dict get $st their_pub_mpi]]
    dict set st their_keyid $their_keyid
    RefreshKeys st
    dict set st their_fp $their_fp
    dict set st ssid_bold $bold
    dict set st msgstate encrypted
    # The AKE's messages count as sent: no heartbeat for the first message.
    dict set st lastsent [tacky::clock seconds]
    ClearAke st
}

proc ::tacky::xmpp::otr::ReceiveAke {stVar type sender rdVar resVar} {
    upvar 1 $stVar st $rdVar rd $resVar res
    variable T_COMMIT
    variable T_DHKEY
    variable T_REVEAL
    variable T_SIG
    set auth [dict get $st auth]
    if {$type == $T_COMMIT} {
        set encgx [ReadData rd]
        set hashgx [ReadData rd]
        if {[string length $hashgx] != 32 || ![Done $rd]} return
        if {![dict get $st accept]} {
            # Held until `accept`: answered then as it would be now.
            dict set st held [list commit $sender $encgx $hashgx]
            dict set res offer 1
            return
        }
        AnswerCommit st $sender $encgx $hashgx res
        return
    }
    if {$type == $T_DHKEY} {
        set start [dict get $rd at]
        set gy [ReadMpi rd]
        if {![Done $rd]} return
        if {$auth eq "awaiting_sig"} {
            # The same key again: the Reveal Signature again.
            if {$gy eq [dict get $st their_pub_mpi] && $sender == [dict get $st their_tag]} {
                dict lappend res send {*}[Emit st [dict get $st revealsig_msg]]
            }
            return
        }
        if {$auth ne "awaiting_dhkey" || ![dh_check $gy]} return
        set dh [dict get $st ake_dh]
        dict set st their_tag $sender
        dict set st ssid [dh_agree $dh $gy]
        dict set st their_pub_mpi $gy
        set gx [dh_public $dh]
        set msg [Encode [Head st $T_REVEAL][Data [dh_reveal $dh]][EncSig st $gx $gy c m1 m2]]
        dict set st revealsig_msg $msg
        dict set st auth awaiting_sig
        dict lappend res send {*}[Emit st $msg]
        return
    }
    if {$type == $T_REVEAL} {
        if {$auth ne "awaiting_revealsig" || $sender != [dict get $st their_tag]} return
        set r [ReadData rd]
        if {[string length $r] != 16} return
        # "Use r to decrypt the value of gx ... verify that HASH(gx) matches"
        if {[catch {open_commit $r [dict get $st their_encgx] [dict get $st their_hashgx]} gx]} return
        set g [Reader $gx]
        if {[catch {ReadMpi g}] || ![Done $g] || ![dh_check $gx]} return
        set dh [dict get $st ake_dh]
        set ssid [dh_agree $dh $gx]
        set gy [dh_public $dh]
        # Bob's signature is over gx, gy: his first.
        if {[catch {CheckEncSig st rd $gx $gy c m1 m2} who] || ![Done $rd]} return
        lassign $who fp keyid
        dict set st ssid $ssid
        dict set st their_pub_mpi $gx
        set msg [Encode [Head st $T_SIG][EncSig st $gy $gx cp m1p m2p]]
        dict lappend res send {*}[Emit st $msg]
        # "display ... the second 32 bits in bold" for the Signature's sender
        GoEncrypted st $fp $keyid 2
        dict set res changed 1
        return
    }
    if {$type == $T_SIG} {
        if {$auth ne "awaiting_sig" || $sender != [dict get $st their_tag]} return
        set dh [dict get $st ake_dh]
        set gx [dh_public $dh]
        set gy [dict get $st their_pub_mpi]
        # Alice's signature is over gy, gx: hers first.
        if {[catch {CheckEncSig st rd $gy $gx cp m1p m2p} who] || ![Done $rd]} return
        lassign $who fp keyid
        GoEncrypted st $fp $keyid 1
        dict set res changed 1
        return
    }
}

# A D-H Commit arrived (or a held one is answered): "the trickiest
# transition" first, then the D-H Key.
proc ::tacky::xmpp::otr::AnswerCommit {stVar sender encgx hashgx resVar} {
    upvar 1 $stVar st $resVar res
    set auth [dict get $st auth]
    if {$auth eq "awaiting_dhkey"} {
        # Both sent a commit: the one with the greater hash stands.
        if {[string compare [dict get $st our_hashgx] $hashgx] > 0} {
            dict set st their_tag $sender
            dict lappend res send {*}[Emit st [dict get $st commit_msg] 0]
            return
        }
    }
    if {$auth eq "awaiting_revealsig"} {
        # "Retransmit your D-H Key Message ... use this new commit"
        dict set st their_encgx $encgx
        dict set st their_hashgx $hashgx
        dict set st their_tag $sender
        dict lappend res send {*}[Emit st [dict get $st dhkey_msg]]
        return
    }
    dict set st their_tag $sender
    dict lappend res send {*}[SendDhKey st $encgx $hashgx]
}

# ---------------------------------------------------------------------------
# The data phase ("Data Exchange", "Key Management")
# ---------------------------------------------------------------------------

# Every pairing of a pair we have with a key they have, made where missing:
# sk is keyed "OURID,THEIRID" -> {h HANDLE sendctr N rcvctr N used 0|1}.
proc ::tacky::xmpp::otr::RefreshKeys {stVar} {
    upvar 1 $stVar st
    set sk [dict get $st sk]
    dict for {oid dh} [dict get $st our] {
        dict for {tid y} [dict get $st their] {
            if {[dict exists $sk $oid,$tid]} continue
            dict set sk $oid,$tid [dict create h [keys_new $dh $y] sendctr 0 rcvctr 0 used 0]
        }
    }
    dict set st sk $sk
}

# A pairing forgotten: its receiving MAC key revealed in the next message
# when it verified something ("Revealing MAC Keys").
proc ::tacky::xmpp::otr::ForgetPairing {stVar ij} {
    upvar 1 $stVar st
    if {![dict exists $st sk $ij]} return
    set k [dict get $st sk $ij]
    if {[dict get $k used]} {
        dict append st saved_macs [keys_reveal [dict get $k h]]
    }
    keys_free [dict get $k h]
    dict unset st sk $ij
}

# "If the recipient keyid equals our_keyid ... forget our_dh[our_keyid-1],
# increment our_keyid, generate a new pair".
proc ::tacky::xmpp::otr::RotateOurs {stVar} {
    upvar 1 $stVar st
    set keyid [dict get $st our_keyid]
    set old [expr {$keyid - 1}]
    foreach ij [dict keys [dict get $st sk] "$old,*"] { ForgetPairing st $ij }
    if {[dict exists $st our $old]} {
        dh_free [dict get $st our $old]
        dict unset st our $old
    }
    incr keyid
    dict set st our $keyid [dh_new]
    dict set st our_keyid $keyid
    RefreshKeys st
}

# "If the sender keyid equals their_keyid, increment their_keyid and set
# their_y[their_keyid] to the new DH pubkey".
proc ::tacky::xmpp::otr::RotateTheirs {stVar next} {
    upvar 1 $stVar st
    set keyid [dict get $st their_keyid]
    set old [expr {$keyid - 1}]
    foreach ij [dict keys [dict get $st sk] "*,$old"] { ForgetPairing st $ij }
    dict unset st their $old
    incr keyid
    dict set st their $keyid $next
    dict set st their_keyid $keyid
    RefreshKeys st
}

# text || 0x00 || TLV* ("Data Message").
proc ::tacky::xmpp::otr::Plaintext {text tlvs} {
    set out $text\x00
    foreach tlv $tlvs {
        lassign $tlv type value
        if {[string length $value] > 65535} { Fail ARG "a TLV of more than 65535 bytes" }
        append out [binary format SS $type [string length $value]]$value
    }
    return $out
}

# A Data Message under the current sending keys: sender keyid
# our_keyid-1, recipient keyid their_keyid, next key our_dh[our_keyid], a
# counter above the last used with this pairing, the saved MAC keys revealed.
proc ::tacky::xmpp::otr::DataMessage {stVar text tlvs flags} {
    upvar 1 $stVar st
    variable T_DATA
    if {[dict get $st msgstate] ne "encrypted"} { Fail STATE "the session is [dict get $st msgstate], not encrypted" }
    set sender [expr {[dict get $st our_keyid] - 1}]
    set recipient [dict get $st their_keyid]
    set ij $sender,$recipient
    set k [dict get $st sk $ij]
    set ctr [expr {[dict get $k sendctr] + 1}]
    dict set st sk $ij sendctr $ctr
    set ctrb [binary format W $ctr]
    set pt [Plaintext $text $tlvs]
    set enc [keys_encrypt [dict get $k h] $ctrb $pt]
    set next [dh_public [dict get $st our [dict get $st our_keyid]]]
    set signed [Head st $T_DATA][binary format cII $flags $sender $recipient]$next$ctrb[Data $enc]
    set mac [keys_mac [dict get $k h] $signed]
    set msg [Encode $signed$mac[Data [dict get $st saved_macs]]]
    dict set st saved_macs ""
    dict set st lastsent [tacky::clock seconds]
    return [Emit st $msg]
}

# text, then the TLVs, of a decrypted plaintext; TLVs that do not parse are
# dropped and the text kept.
proc ::tacky::xmpp::otr::SplitPlaintext {pt} {
    set nul [string first \x00 $pt]
    if {$nul < 0} { return [list $pt {}] }
    set text [string range $pt 0 [expr {$nul - 1}]]
    set rd [Reader [string range $pt [expr {$nul + 1}] end]]
    set tlvs {}
    if {[catch {
        while {![Done $rd]} {
            set type [ReadU16 rd]
            set len [ReadU16 rd]
            lappend tlvs [list $type [Take rd $len]]
        }
    }]} {
        set tlvs {}
    }
    return [list $text $tlvs]
}

proc ::tacky::xmpp::otr::Unreadable {stVar resVar flags text} {
    upvar 1 $stVar st $resVar res
    variable FLAG_IGNORE
    if {$flags & $FLAG_IGNORE} {
        dict set res status none
        return
    }
    dict set res status error
    dict set res text $text
    dict lappend res send "?OTR Error: $text"
}

proc ::tacky::xmpp::otr::ReceiveData {stVar rdVar resVar now} {
    upvar 1 $stVar st $rdVar rd $resVar res
    variable HEARTBEAT
    set flags [ReadU8 rd]
    if {[dict get $st msgstate] ne "encrypted"} {
        Unreadable st res $flags "You sent an encrypted message, but there is no private conversation to read it in."
        return
    }
    if {[catch {
        set sender [ReadU32 rd]
        set recipient [ReadU32 rd]
        set next [ReadMpi rd]
        set ctrb [Take rd 8]
        set enc [ReadData rd]
        set macAt [dict get $rd at]
        set mac [Take rd 20]
        ReadData rd
        if {![Done $rd]} { error trailing }
    }]} {
        Unreadable st res $flags "You sent an encrypted message that is malformed."
        return
    }
    # "If the keyids do not represent either the most recent key or the
    # previous key (for either the sender or receiver), reject"
    set ij $recipient,$sender
    if {![dict exists $st sk $ij] || ![dh_check $next]} {
        Unreadable st res $flags "You sent an encrypted message using keys we do not have."
        return
    }
    set k [dict get $st sk $ij]
    set signed [string range [dict get $rd b] 0 [expr {$macAt - 1}]]
    if {![keys_verify [dict get $k h] $signed $mac]} {
        Unreadable st res $flags "You sent an encrypted message we could not authenticate."
        return
    }
    binary scan $ctrb Wu ctr
    # "strictly larger than the last counter you saw using this pair of keys"
    if {$ctr == 0 || $ctr <= [dict get $k rcvctr]} {
        Unreadable st res $flags "You sent an encrypted message with a counter we have already seen."
        return
    }
    set pt [keys_decrypt [dict get $k h] $ctrb $enc]
    dict set st sk $ij rcvctr $ctr
    dict set st sk $ij used 1
    dict set res encrypted 1
    # "Finally, check if keys need rotation"
    if {$recipient == [dict get $st our_keyid]} { RotateOurs st }
    if {$sender == [dict get $st their_keyid]} { RotateTheirs st $next }
    lassign [SplitPlaintext $pt] text tlvs
    dict set res tlvs $tlvs
    dict set res text [encoding convertfrom -profile replace utf-8 $text]
    # An empty human-readable part is a heartbeat: nothing to show.
    dict set res status [expr {$text eq "" ? "none" : "plaintext"}]
    # One SMP TLV of each type per message, as libotr takes them
    # (otrl_tlv_find): a message repeating one would cost an exponentiation
    # or an answer each (a TLV 6 back per out-of-order one).
    set smpSeen {}
    foreach tlv $tlvs {
        lassign $tlv type value
        if {$type == 1} {
            # "forget all encryption keys ... transition to MSGSTATE_FINISHED"
            ClearKeys st
            ClearSmp st
            dict set st msgstate finished
            dict set res ended 1
            break
        }
        if {$type >= 2 && $type <= 7 && $type ni $smpSeen} {
            lappend smpSeen $type
            ReceiveSmp st $type $value res
        }
    }
    # libotr's heartbeat: a message came and we sent nothing for a while.
    if {$text ne "" && [dict get $st msgstate] eq "encrypted"
            && $now - [dict get $st lastsent] >= $HEARTBEAT} {
        dict lappend res send {*}[DataMessage st "" {} 1]
    }
}

# ---------------------------------------------------------------------------
# SMP ("The SMP state machine")
# ---------------------------------------------------------------------------

proc ::tacky::xmpp::otr::SendTlv {stVar type value} {
    upvar 1 $stVar st
    variable FLAG_IGNORE
    return [DataMessage st "" [list [list $type $value]] $FLAG_IGNORE]
}

proc ::tacky::xmpp::otr::SmpAbort {stVar resVar} {
    upvar 1 $stVar st $resVar res
    ClearSmp st
    dict set res smp [dict create event aborted question ""]
    dict lappend res send {*}[SendTlv st 6 ""]
}

proc ::tacky::xmpp::otr::ReceiveSmp {stVar type value resVar} {
    upvar 1 $stVar st $resVar res
    set state [dict get $st smpstate]
    if {$type == 6} {
        ClearSmp st
        dict set res smp [dict create event aborted question ""]
        return
    }
    if {$type == 2 || $type == 7} {
        # A new question while one waits for its answer starts over, as
        # libotr does (it still expects message 1 then).
        if {$state ne "expect1"} { SmpAbort st res; return }
        set question ""
        if {$type == 7} {
            set nul [string first \x00 $value]
            if {$nul < 0} { SmpAbort st res; return }
            set question [encoding convertfrom -profile replace utf-8 [string range $value 0 [expr {$nul - 1}]]]
            set value [string range $value [expr {$nul + 1}] end]
        }
        ClearSmp st
        set smp [smp_new]
        dict set st smp $smp
        if {[catch {smp_step2a $smp $value}]} { SmpAbort st res; return }
        dict set st smp_asked 1
        dict set st smp_question $question
        dict set res smp [dict create event asked question $question]
        return
    }
    set smp [dict get $st smp]
    if {$type == 3} {
        if {$state ne "expect2"} { SmpAbort st res; return }
        if {[catch {smp_step3 $smp $value} out]} { SmpAbort st res; return }
        dict set st smpstate expect4
        dict lappend res send {*}[SendTlv st 4 $out]
        dict set res smp [dict create event progress question ""]
        return
    }
    if {$type == 4} {
        if {$state ne "expect3"} { SmpAbort st res; return }
        if {[catch {smp_step4 $smp $value} out]} { SmpAbort st res; return }
        lassign $out msg match
        dict lappend res send {*}[SendTlv st 5 $msg]
        ClearSmp st
        dict set res smp [dict create event [expr {$match ? "succeeded" : "failed"}] question ""]
        return
    }
    if {$type == 5} {
        if {$state ne "expect4"} { SmpAbort st res; return }
        if {[catch {smp_step5 $smp $value} match]} { SmpAbort st res; return }
        ClearSmp st
        dict set res smp [dict create event [expr {$match ? "succeeded" : "failed"}] question ""]
        return
    }
}

# The SMP secret's inputs: the initiator's fingerprint first.
proc ::tacky::xmpp::otr::SmpArgs {stVar} {
    upvar 1 $stVar st
    if {[dict get $st msgstate] ne "encrypted"} { Fail STATE "the session is [dict get $st msgstate], not encrypted" }
    return [list [dict get $st our_fp] [dict get $st their_fp] [dict get $st ssid]]
}

proc ::tacky::xmpp::otr::smp_start {s secret {question ""}} {
    With $s {
        lassign [SmpArgs st] ours theirs ssid
        set out {}
        # "If smpstate is not SMPSTATE_EXPECT1 ... send a type 6 TLV and then
        # proceed as if smpstate was SMPSTATE_EXPECT1"
        if {[dict get $st smpstate] ne "expect1" || [dict get $st smp_asked]} {
            lappend out {*}[SendTlv st 6 ""]
        }
        ClearSmp st
        set smp [smp_new]
        dict set st smp $smp
        set payload [smp_step1 $smp $ours $theirs $ssid [encoding convertto utf-8 $secret]]
        if {$question ne ""} {
            set q [encoding convertto utf-8 $question]
            if {[string first \x00 $q] >= 0} { Fail ARG "a question has no NUL" }
            lappend out {*}[SendTlv st 7 $q\x00$payload]
        } else {
            lappend out {*}[SendTlv st 2 $payload]
        }
        dict set st smpstate expect2
        set out
    }
}

proc ::tacky::xmpp::otr::smp_respond {s secret} {
    With $s {
        lassign [SmpArgs st] ours theirs ssid
        if {![dict get $st smp_asked]} { Fail STATE "no SMP question is waiting" }
        set payload [smp_step2b [dict get $st smp] $ours $theirs $ssid [encoding convertto utf-8 $secret]]
        dict set st smp_asked 0
        dict set st smpstate expect3
        SendTlv st 3 $payload
    }
}

proc ::tacky::xmpp::otr::smp_abort {s} {
    With $s {
        ClearSmp st
        if {[dict get $st msgstate] ne "encrypted"} {
            set out {}
        } else {
            set out [SendTlv st 6 ""]
        }
        set out
    }
}

# ---------------------------------------------------------------------------
# Receiving
# ---------------------------------------------------------------------------

proc ::tacky::xmpp::otr::is_otr {body} {
    return [string equal -length 4 $body "?OTR"]
}

# 1 when the query offers version 3, 0 when it offers others only, -1
# when BODY is no query.
proc ::tacky::xmpp::otr::QueryOffer {body} {
    if {[string equal -length 5 $body "?OTR?"]} {
        set rest [string range $body 5 end]
        if {![string match v* $rest]} { return 0 }
    } elseif {[string equal -length 5 $body "?OTRv"]} {
        set rest [string range $body 4 end]
    } else {
        return -1
    }
    set end [string first ? $rest]
    if {$end < 0} { return -1 }
    return [expr {[string first 3 [string range $rest 1 [expr {$end - 1}]]] >= 0}]
}

proc ::tacky::xmpp::otr::whitespace_tag {body} {
    variable WS_BASE
    variable WS_V1
    variable WS_V2
    variable WS_V3
    set at [string first $WS_BASE $body]
    if {$at < 0} { return {} }
    set i [expr {$at + 16}]
    set v3 0
    while {1} {
        set chunk [string range $body $i [expr {$i + 7}]]
        if {$chunk eq $WS_V3} {
            set v3 1
        } elseif {$chunk ne $WS_V1 && $chunk ne $WS_V2} {
            break
        }
        incr i 8
    }
    set text [string range $body 0 [expr {$at - 1}]][string range $body $i end]
    return [dict create offers3 $v3 text $text]
}

# "Receiving Fragments". -> the whole message when this piece completes
# one, else "" (stored, or dropped).
proc ::tacky::xmpp::otr::Fragment {stVar body resVar} {
    upvar 1 $stVar st $resVar res
    variable REASSEMBLY_MAX
    variable FRAGMENTS_MAX
    if {![regexp {^\?OTR\|([0-9a-fA-F]{1,8})\|([0-9a-fA-F]{1,8}),([0-9]{1,5}),([0-9]{1,5}),([^,]*),$} $body \
            -> sender receiver k n piece]} {
        return ""
    }
    scan $receiver %llx receiver
    scan $k %d k
    scan $n %d n
    # "If the recipient's own instance tag does not match ... discard"
    if {$receiver != 0 && $receiver != [dict get $st tag]} { return "" }
    if {$k == 0 || $n == 0 || $k > $n || $n > $FRAGMENTS_MAX} { ClearFrag st; return "" }
    set have [string length [dict get $st frag]]
    if {[string length $piece] > $REASSEMBLY_MAX
            || ($k != 1 && $have + [string length $piece] > $REASSEMBLY_MAX)} {
        ClearFrag st
        return ""
    }
    if {$k == 1} {
        dict set st frag $piece
        dict set st frag_k 1
        dict set st frag_n $n
    } elseif {$n == [dict get $st frag_n] && $k == [dict get $st frag_k] + 1} {
        dict append st frag $piece
        dict set st frag_k $k
    } else {
        ClearFrag st
        return ""
    }
    if {[dict get $st frag_k] == [dict get $st frag_n]} {
        set whole [dict get $st frag]
        ClearFrag st
        return $whole
    }
    dict set res status fragment
    return ""
}

proc ::tacky::xmpp::otr::ReceiveEncoded {stVar body resVar now} {
    upvar 1 $stVar st $resVar res
    variable VERSION
    variable MIN_TAG
    variable T_DATA
    set dot [string first . $body 5]
    if {$dot < 0} return
    if {[catch {binary decode base64 -strict [string range $body 5 [expr {$dot - 1}]]} bin]} return
    set rd [Reader $bin]
    if {[catch {
        set version [ReadU16 rd]
        set type [ReadU8 rd]
        set sender [ReadU32 rd]
        set receiver [ReadU32 rd]
    }]} return
    # Version 3 only; then "Instance Tags".
    if {$version != $VERSION} return
    if {$sender < $MIN_TAG} return
    if {$receiver != 0 && ($receiver < $MIN_TAG || $receiver != [dict get $st tag])} return
    if {$receiver == 0 && $type != 0x02} return
    if {$type == $T_DATA} {
        if {[dict get $st their_tag] != 0 && $sender != [dict get $st their_tag]} return
        if {[catch {ReceiveData st rd res $now} err opts]} {
            if {[lindex [dict get $opts -errorcode] 0] eq "OTR"} return
            return -options $opts $err
        }
        return
    }
    if {$type in {2 10 17 18}} {
        if {[catch {ReceiveAke st $type $sender rd res} err opts]} {
            if {[lindex [dict get $opts -errorcode] 0] eq "OTR"} return
            return -options $opts $err
        }
    }
}

proc ::tacky::xmpp::otr::ReceiveOne {stVar body resVar now} {
    upvar 1 $stVar st $resVar res
    if {[string equal -length 5 $body "?OTR:"]} {
        ReceiveEncoded st $body res $now
        return
    }
    if {[string equal -length 11 $body "?OTR Error:"]} {
        dict set res status error
        dict set res text [string trimleft [string range $body 11 end]]
        return
    }
    set offer [QueryOffer $body]
    if {$offer >= 0} {
        if {$offer} { Offer st res }
        return
    }
    set tag [whitespace_tag $body]
    dict set res status plaintext
    if {$tag ne ""} {
        dict set res text [dict get $tag text]
        if {[dict get $tag offers3]} { Offer st res }
    } else {
        dict set res text $body
    }
}

# A query or a v3 tag: a D-H Commit, or held (-accept 0).
proc ::tacky::xmpp::otr::Offer {stVar resVar} {
    upvar 1 $stVar st $resVar res
    if {![dict get $st accept]} {
        if {[dict get $st held] eq ""} { dict set st held [list query] }
        dict set res offer 1
        return
    }
    dict lappend res send {*}[SendCommit st]
}

proc ::tacky::xmpp::otr::receive {s body {now ""}} {
    if {$now eq ""} { set now [tacky::clock seconds] }
    With $s {
        set res [dict create status none text "" encrypted 0 send {} state "" changed 0 \
            ended 0 offer 0 smp {} tlvs {}]
        set before [dict get $st msgstate]
        if {[string equal -length 5 $body "?OTR|"]} {
            set whole [Fragment st $body res]
            if {$whole ne ""} { ReceiveOne st $whole res $now }
        } else {
            # "If you receive a non-OTR message, or an unfragmented message,
            # forget any stored fragment"
            ClearFrag st
            ReceiveOne st $body res $now
        }
        dict set res state [dict get $st msgstate]
        if {$before ne [dict get $st msgstate]} { dict set res changed 1 }
        set res
    }
}

# ---------------------------------------------------------------------------
# The user's actions
# ---------------------------------------------------------------------------

proc ::tacky::xmpp::otr::query {s} {
    With $s {
        ClearAke st
        return "?OTRv3?"
    }
}

proc ::tacky::xmpp::otr::start {s} {
    With $s { SendCommit st }
}

proc ::tacky::xmpp::otr::accept {s} {
    With $s {
        dict set st accept 1
        set held [dict get $st held]
        dict set st held ""
        set res [dict create send {}]
        switch -- [lindex $held 0] {
            commit {
                lassign $held - sender encgx hashgx
                AnswerCommit st $sender $encgx $hashgx res
            }
            default {
                dict lappend res send {*}[SendCommit st]
            }
        }
        dict get $res send
    }
}

proc ::tacky::xmpp::otr::send {s text {tlvs {}}} {
    With $s {
        DataMessage st [encoding convertto utf-8 $text] $tlvs 0
    }
}

proc ::tacky::xmpp::otr::heartbeat {s} {
    variable FLAG_IGNORE
    With $s {
        DataMessage st "" {} $FLAG_IGNORE
    }
}

proc ::tacky::xmpp::otr::disconnect {s} {
    With $s {
        set out {}
        if {[dict get $st msgstate] eq "encrypted"} {
            set out [SendTlv st 1 ""]
        }
        ClearKeys st
        ClearSmp st
        ClearAke st
        ClearFrag st
        dict set st msgstate plaintext
        dict set st their_fp ""
        set out
    }
}
