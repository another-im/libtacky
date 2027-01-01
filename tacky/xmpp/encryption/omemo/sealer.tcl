if 0 {
    tacky_omemo_sealer - the sealer: the OMEMO module's part `sealer`.

    Each face plans, filters the plan where it must, and makes one element
    for each profile it needs (Element, Wrap): a chat's message
    (encrypt_message), one with no body (encrypt_bodiless), what only 0.3
    carries (encrypt, keyTransport), a file's or a call's content
    (encrypt_content, encrypt_envelope), a sealed pubsub item
    (encrypt_item). A session is keyed anew by an empty message
    (EmptyMessage, Rekey).

    The checks it keeps: the chat's mode is asked before anything is sealed;
    no key transport under 0.3 goes to a device on OMEMO 2; the envelope
    names whom it is for (SceSeal); a refused device is not keyed anew; what
    cannot be sealed raises, and nothing here ever answers with the clear.
}

tacky::type tacky_omemo_sealer {
    option -client -readonly yes
    option -omemo -readonly yes

    variable client
    # The facade (omemo.tcl): everything of the module this part does not own.
    variable omemo

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set omemo $options(-omemo)
    }

    # {jid device profile} -> 1 once a key went to the device since the last
    # key exchange read from it, which that exchange waits for (Unwrap's
    # ack_due). In memory: at worst a restart answers one exchange twice.
    variable Answered {}

    # The bare JIDs the last encrypt_message left out (last_left_out).
    variable LastLeftOut {}
    # Whether the last encrypt_bodiless left a device on 0.3 out
    # (last_bodiless_legacy).
    variable LastBodilessLegacy 0

    # $material (a payload's key material, or a key transport's key) wrapped
    # for a plan's targets under $p, each session saved: the <key/> dicts of
    # encFromNode.
    method Wrap {targets p material} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set keys {}
        set moved {}
        foreach t $targets {
            lassign $t jid dev q sess
            if {$q ne $p} continue
            set w [tacky::omemo::ratchet session encrypt_key $sess [$omemo RatchetStore] $material]
            dict set Answered [list $jid $dev $p] 1
            if {$jid eq $accountJid && $dev != $Device} {
                $omemo NoteOwnKex $dev $p [dict get $w prekey]
            }
            if {$jid ne $accountJid || $dev != $Device} { $omemo NoteWritten $jid $dev }
            lappend keys [dict create device $dev kex [dict get $w prekey] \
                jid [if {[prof $p byJid]} {string cat $jid}] data [dict get $w bytes]]
            lappend moved $jid $dev $p
        }
        if {[llength $moved]} { $omemo Commit [$omemo SessionOps {*}$moved] }
        return $keys
    }

    # An empty OMEMO message to one device over its session under $p: a heal,
    # a heartbeat, the answer to a key exchange. The empty key material is
    # PROFILE's; a 0.3 one carries a random <iv/> all the same, since some
    # readers refuse one without. No <payload/> is what marks it.
    method EmptyMessage {jid dev p} {
        set Device [$omemo DeviceId]
        set material [prof $p empty]
        set w [tacky::omemo::ratchet session encrypt_key [$omemo Session $jid $dev $p] [$omemo RatchetStore] $material]
        dict set Answered [list $jid $dev $p] 1
        $omemo Commit [$omemo SessionOps $jid $dev $p]
        dict create profile $p sender_device $Device payload "" \
            iv [expr {[prof $p envelope] ? "" : [tacky::crypto::random 12]}] \
            keys [list [dict create device $dev kex [dict get $w prekey] \
                jid [if {[prof $p byJid]} {string cat $jid}] data [dict get $w bytes]]]
    }

    # A heal's re-key: a session from a bundle fetched since the old one broke
    # (the bundle that made it is no evidence) and the empty message that has
    # the peer adopt it. {status ok enc E}, or why not (self, untrusted,
    # not_ready: no fresh bundle); a bundle the ratchet refuses raises.
    # A session there is starts over in place (RestartSession), its state
    # kept as the ratchet's previous one: what sets a heal off (crypto, and
    # the GAP and PREKEY Unwrap reads as crypto) is refused before anything
    # of it is checked, so anyone can send one, and a heal that threw the
    # session away would lose what the peer still sends under it until our
    # key exchange reaches them. One under another identity than the
    # bundle's is replaced (StartSession): the bundle is the device's word
    # now, and trust has had its say on it.
    method Rekey {jid dev p} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {$jid eq $accountJid && $dev == $Device} { return {status self} }
        if {[$omemo trustOf $jid $dev] in {untrusted compromised}} { return {status untrusted} }
        set slot [list $jid $dev $p]
        if {[$omemo BundleOf $jid $dev $p] eq "" || [$omemo BundleUsed $jid $dev $p]
                || [$omemo BundleStale $slot]} {
            return {status not_ready}
        }
        $omemo BundleUsed $jid $dev $p 1
        set bundle [$omemo BundleOf $jid $dev $p]
        set sess [$omemo Session $jid $dev $p]
        if {$sess eq "" || ![$omemo RestartSession $jid $dev $sess $bundle]} {
            $omemo StartSession $jid $dev $bundle
        }
        dict create status ok enc [$self EmptyMessage $jid $dev $p]
    }

    # The <encrypted/> nodes of a message to $chatJid, in wire order, or
    # raises TACKY_OMEMO_NOT_READY (keys being fetched: the caller keeps the
    # row pending and retries on omemo:<SessionReady>, <DevicelistResolved> or
    # <SelfReady>) or TACKY_OMEMO_TERMINAL (no fetch would help; a chat
    # whose peer no device reaches for its trust raises {TACKY_OMEMO_TERMINAL
    # UNDECIDED} when a key awaits the user's decision, {TACKY_OMEMO_TERMINAL
    # UNTRUSTED} when every one was distrusted, the message saying which, as
    # the row's fail_text). Each device
    # gets one key under the profile Plan chose; devices of both kinds get the
    # double envelope, the 0.3 element first, each under its own payload key.
    # 0.3 encrypts the body text alone, so `extra` (what an envelope carries
    # beside the body: a share, a <replace/>) goes beside its ciphertext,
    # which is message.tcl's (BuildMessageStanza); :2's envelope holds the
    # body and `extra` (SceSeal). A room's chat (room@service?join) is planned
    # by PlanRoom, and its envelope addressed to the room.
    method encrypt_message {chatJid plaintext {extra {}}} {
        set LastLeftOut {}
        if {![string match {*\?join} $chatJid]} {
            $omemo AwaitListRead [jid bare $chatJid] [$omemo ModeProfiles $chatJid]
        }
        lassign [$self ChatPlan $chatJid] to r
        set out {}
        set ps [lsort -unique [lmap t [dict get $r targets] { lindex $t 2 }]]
        foreach p {legacy v2} {
            if {$p ni $ps} continue
            lappend out [if {[prof $p envelope]} {
                $self Envelope $r [list [j body -ns $::xmpp::client::omemo::NS_CLIENT -body $plaintext] {*}$extra] $to
            } else {
                $self Element $r $p [tacky::omemo::ratchet payload seal [encoding convertto utf-8 $plaintext] {*}[popt $p]]
            }]
        }
        set LastLeftOut [dict getdef $r left_out {}]
        return $out
    }

    # The OMEMO 2 element of a message to $chatJid whose envelope holds
    # $content and no <body/> (the sealed form of a XEP-0466 negotiation,
    # which PlainOf reads), or "" when the plan reaches
    # a device under 0.3, which has no envelope to read it from. Planned as
    # encrypt_message plans; raises as it does. With $ownLegacyOk a device
    # of our own account under 0.3 does not count: it is left out of the
    # element and the peer side alone decides (a retraction, whose bare
    # clear <retract/> beside the element reaches such a device by carbon).
    # With $ownLegacyOk "all" every device under 0.3 is left out, and ""
    # comes only when no device under OMEMO 2 is reached (chats.tcl: a
    # shared pin sealed for the OMEMO 2 devices, its clear copy beside for
    # the rest; ephemeral.tcl's timer likewise); last_bodiless_legacy then says whether one was.
    method encrypt_bodiless {chatJid content {ownLegacyOk 0}} {
        set accountJid [$omemo AccountJid]
        set LastBodilessLegacy 0
        lassign [$self ChatPlan $chatJid] to r
        set all [expr {$ownLegacyOk eq "all"}]
        if {$all || [string is true -strict $ownLegacyOk]} {
            set own [jid norm $accountJid]
            set kept [lmap t [dict get $r targets] {
                if {[lindex $t 2] eq "legacy" && ($all || [jid norm [lindex $t 0]] eq $own)} continue
                set t
            }]
            if {[llength $kept] != [llength [dict get $r targets]]} {
                jlog debug "OMEMO bodiless -> $to: [expr {[llength [dict get $r targets]] - [llength $kept]}]\
                    [expr {$all ? "" : "own "}]device(s) on 0.3 left out"
                dict set r targets $kept
                set LastBodilessLegacy 1
            }
        }
        if {[lsort -unique [lmap t [dict get $r targets] { lindex $t 2 }]] ne "v2"} { return "" }
        $self Envelope $r $content $to
    }

    # The members the last encrypt_message to a room left out (PlanRoom), as
    # bare JIDs; empty after a chat's or one that reached every member.
    # message.tcl reads it right after building a stanza, for the row's
    # omemo_left_out.
    method last_left_out {} { return $LastLeftOut }
    method last_bodiless_legacy {} { return $LastBodilessLegacy }

    # {TO PLAN} of a message to a chat or a room, in the versions its mode
    # allows.
    method ChatPlan {chatJid} {
        if {[string match {*\?join} $chatJid]} {
            set to [roomOf $chatJid]
            return [list $to [$omemo PlanRoom $to [$omemo ModeProfiles $to]]]
        }
        list [jid bare $chatJid] [$omemo PlanWith $chatJid [$omemo ModeProfiles $chatJid]]
    }

    # What only OMEMO 2 carries is refused where the mode, whose versions PS
    # are, leaves it out.
    method RequireV2 {ps to} {
        if {"v2" in $ps} return
        return -code error -errorcode {TACKY_OMEMO_TERMINAL MODE} \
            "$to is set to OMEMO 0.3 alone, and this is sent under OMEMO 2"
    }

    # The OMEMO 2 element of $content for a plan's targets; a last argument
    # is SceSeal's $time.
    method Envelope {r content to args} {
        $self Element $r v2 [tacky::omemo::ratchet payload seal [$self SceSeal $content $to {*}$args] {*}[popt v2]]
    }

    # The <encrypted/> under $p of what `payload seal` made, its key wrapped
    # for the plan's targets.
    method Element {r p sealed} {
        set Device [$omemo DeviceId]
        encToNode [dict create profile $p sender_device $Device \
            keys [$self Wrap [dict get $r targets] $p [dict get $sealed key_material]] \
            iv [dict getdef $sealed iv ""] payload [dict get $sealed ciphertext]]
    }

    # One <encrypted/> under OMEMO 0.3, for what has no envelope: a call's
    # DTLS fingerprint (calls.tcl), opened by decryptElement. Raises as
    # encrypt_message does, and {TACKY_OMEMO_TERMINAL MODE} for a chat set to
    # OMEMO 2 alone -- unless $anyMode: a group-call leg's seal, which the
    # 1:1 chat's settings have no say over (calls/fingerprints.tcl WantsOmemo), and which
    # the draft seals under 0.3 alone. With $dev it is sealed for that device
    # of $chatJid's and no other (PlanDevice).
    method encrypt {chatJid plaintext {anyMode 0} {dev ""}} {
        set sealed [tacky::omemo::ratchet payload seal [encoding convertto utf-8 $plaintext]]
        $self Element [$self LegacyPlan $chatJid $anyMode $dev] legacy $sealed
    }
    # `encrypt` for device $dev, the text last: a call's seal.
    method encryptFor {dev anyMode chatJid plaintext} { $self encrypt $chatJid $plaintext $anyMode $dev }

    # The plan of a send only OMEMO 0.3 can carry: refused under mode
    # modern unless $anyMode; for device $dev alone when one is named.
    method LegacyPlan {chatJid {anyMode 0} {dev ""}} {
        set room [string match {*\?join} $chatJid]
        set bare [if {$room} {roomOf $chatJid} else {jid bare $chatJid}]
        if {!$anyMode && "legacy" ni [$omemo ModeProfiles $bare]} {
            return -code error -errorcode {TACKY_OMEMO_TERMINAL MODE} \
                "$bare is set to OMEMO 2 alone, and this is sent under OMEMO 0.3"
        }
        if {$dev ne ""} { return [$omemo PlanDevice $bare $dev legacy] }
        if {$room} { return [$omemo PlanRoom $bare legacy] }
        return [$omemo PlanWith $chatJid legacy]
    }

    # The XEP-0420 envelope of an OMEMO 2 payload, as bytes: $content in
    # <content/> with the affixes XEP-0384 asks for, <rpad/>, <from/> us,
    # <to/> $to (the peer or the room) and <time/> (Contract B,
    # tacky::xmpp::sce).
    method SceSeal {content to {time 1}} {
        set accountJid [$omemo AccountJid]
        set env [::tacky::xmpp::sce::wrap $content -to $to -from $accountJid -time $time -rpad 1]
        return [::tacky::xmpp::sce::serialize $env]
    }

    # A key transport for $peerBare's devices (XEP-0396, JET over OMEMO): an
    # <encrypted/> without payload wrapping a fresh $keyLen-byte file key, its
    # IV in the header's <iv/>, which only 0.3's element has. Returns {enc
    # NODE key K iv V}: the node goes in the Jingle <security/>, K and V seal
    # the file (tacky::omemo::media_encrypt_with). Under a mode that allows
    # :2, a device of the peer on its :2 list, or proven to speak :2 and
    # off it (Downgraded), is left out: it gets
    # JET-OMEMO 2 or no key (docs/proposals/jet-omemo-2.md, section 8),
    # and a peer with no other device fails {TACKY_OMEMO_TERMINAL
    # DOWNGRADE}.
    method keyTransport {peerBare {keyLen 16}} {
        set key [tacky::crypto::random $keyLen]
        set iv [tacky::crypto::random 12]
        set peer [jid bare $peerBare]
        set r [$self LegacyPlan $peer]
        if {"v2" in [$omemo ModeProfiles $peer]} {
            set v2 [$omemo ListOf $peer v2]
            set kept [lmap t [dict get $r targets] {
                if {[lindex $t 0] eq $peer && ([lindex $t 1] in $v2
                        || [$omemo Downgraded $peer [lindex $t 1]])} continue
                set t
            }]
            if {[lsearch -exact -index 0 $kept $peer] < 0} {
                return -code error -errorcode {TACKY_OMEMO_TERMINAL DOWNGRADE} \
                    "every device of $peer is on its OMEMO 2 list: no XEP-0396 key for it"
            }
            dict set r targets $kept
        }
        set enc [$self Element $r legacy [dict create key_material $key iv $iv ciphertext ""]]
        return [dict create enc $enc key $key iv $iv]
    }

    # An OMEMO 2 element for $peerBare's devices (and ours) whose XEP-0420
    # envelope holds $content, a list of nodes, as <content/>: what a 1:1
    # message under mode modern carries, with no body unless $content has
    # one. jinglefile seals two things in it: JET-OMEMO 2's transport secret
    # (https://ns.another.im/jingle/jet-omemo/2, docs/proposals/jet-omemo-2.md) and a
    # file session's DTLS fingerprint. Raises as encrypt_message does, and
    # {TACKY_OMEMO_TERMINAL MODE} for a chat set to OMEMO 0.3 alone.
    method encrypt_content {peerBare content} {
        set peer [jid bare $peerBare]
        $self RequireV2 [$omemo ModeProfiles $peer] $peer
        set r [$omemo PlanWith $peer v2]
        return [$self Envelope $r $content $peer]
    }

    # The OMEMO 2 element of a message to a chat ($chatJid, a
    # contact's bare JID or room@service?join) whose envelope holds $content
    # alone, no <body/>: groupcall.tcl's XEP-0482 call invites and
    # answers, which have nowhere to go under 0.3, whose element
    # seals a body's text and nothing else. Keyed for the devices on :2
    # lists alone, the chat's and ours; one on the 0.3 list alone is left
    # out (a room's member with no :2 device is left out as PlanRoom leaves
    # one out). Before a contact's plan every list the chat's mode allows
    # is fetched, so that a caller can tell a contact with no OMEMO at all
    # (DefaultPlaintext) from one whose devices speak 0.3 alone. Raises
    # TACKY_OMEMO_NOT_READY (keys being fetched), {TACKY_OMEMO_TERMINAL
    # MODE} for a chat set to 0.3 alone, or another TACKY_OMEMO_TERMINAL
    # when no :2 device of the chat's can be reached.
    method encrypt_envelope {chatJid content} {
        lassign [$self EnvelopePlan $chatJid] to r
        $self Envelope $r $content $to
    }

    # Whether encrypt_envelope would seal for $chatJid now: "" when it
    # would, else {errorcode message} of what it would raise. Plans, fetches
    # what is missing, encrypts nothing.
    method envelope_check {chatJid} {
        if {[catch {$self EnvelopePlan $chatJid} err opts]} {
            return [list [dict get $opts -errorcode] $err]
        }
        return ""
    }

    # {to plan} of encrypt_envelope.
    method EnvelopePlan {chatJid} {
        set room [string match {*\?join} $chatJid]
        set to [if {$room} {roomOf $chatJid} else {jid bare $chatJid}]
        set ps [$omemo ModeProfiles $to]
        $self RequireV2 $ps $to
        if {$room} { return [list $to [$omemo PlanRoom $to v2]] }
        if {![$omemo IdentityLoaded]} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY "OMEMO account not initialised yet"
        }
        $omemo RequirePeerDevices $to $ps
        return [list $to [$omemo PlanWith $to v2]]
    }

    # -- XEP-0477: OMEMO 2 as a PTE mechanism ---------------------------------
    #
    # A pubsub item encrypted for $targetJid (XEP-0477, pte.tcl): the OMEMO 2
    # element a 1:1 message would carry under mode modern, its envelope
    # holding $payloadNode as <content/>, wrapped in <encrypted
    # xmlns='urn:xmpp:pte:0' by='<our bare JID>' type='urn:xmpp:omemo:2'/>.
    # Raises as encrypt_message does; never under 0.3, which has no envelope
    # to hold it.
    method encrypt_item {targetJid payloadNode} {
        set accountJid [$omemo AccountJid]
        set target [jid bare $targetJid]
        set r [$omemo PlanWith $target v2]
        return [::xmpp::client::pte::wrap [jid bare $accountJid] $::xmpp::client::pte::OMEMO2 \
            [$self Envelope $r [list $payloadNode] $target]]
    }
    # Whether a key went to the device since the last key exchange read from
    # it; one was read, or it is forgotten (with no arguments: all).
    method HasAnswered {jid dev p} { dict exists $Answered [list $jid $dev $p] }
    method NotAnswered {args} {
        if {[llength $args]} { dict unset Answered $args } else { set Answered {} }
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_sealer { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
