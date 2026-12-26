# What a device can take, by its caps and ours, and which of a contact's devices a
# file goes to straight; why none, in words.

tacky::type tacky_jinglefile_peers {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes

    variable client
    variable facade

    # AES-128-GCM as XEP-0396's legacy offers spell it: its Example 1 has no
    # ":0" (its text names XEP-0391's registered URN, with one), and the
    # clients that speak it -- Dino (AES_128_GCM_URI in its jet_omemo
    # plugin) and Conversations (Content.setSecurity, getSecurity) --
    # write and accept only this spelling: Dino answers ":0"
    # feature-not-implemented, Conversations does not see the key at all.
    # So a XEP-0396 offer is sent with it; on receipt
    # either spelling is taken (CipherKeyLen). JET-OMEMO 2 keeps ":0".
    typevariable JET_CIPHER_LEGACY urn:xmpp:ciphers:aes-128-gcm-nopadding
    # The transports a transfer may use, best first, as `set_transports`
    # orders them when the account has said nothing.
    typevariable TRANSPORT_ORDER {datachannel socks5 ibb}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
    }

    destructor { cancel_instance_timers $selfns }

    # A data channel is ICE over UDP, which a SOCKS5 proxy cannot carry:
    # an account whose connections go through one (account.tcl's proxy,
    # tor and i2p) has none, and its direct transfers ride IBB, inside the stream
    # and so inside the proxy.
    method HaveDataChannel {} {
        if {![catch {$client cget -proxy} route] && $route ne ""} { return 0 }
        return [expr {![catch {::tacky::media capability dataChannel} v] && $v}]
    }

    # The data-channel transport is advertised while there is one: at
    # construction, and again when the account's route moves (account.tcl
    # RouteChanged), so a peer is not offered a transport a proxy took away
    # nor kept from one the proxy's removal gave back.
    method AdvertiseDataChannel {} {
        if {[$self HaveDataChannel]} {
            $client caps addFeature $::tacky_jinglefile::NS_DC
        } else {
            $client caps removeFeature $::tacky_jinglefile::NS_DC
        }
    }

    # JET needs the omemo module's key-transport pair and its keyed
    # cipher; a build without either sends no
    # direct file in an OMEMO chat.
    method HaveJet {} {
        if {![::xmpp::client::omemo::extension_present]} { return 0 }
        if {[llength [info commands ::tacky::omemo::media_encrypt_with]] == 0} { return 0 }
        return 1
    }

    # Whether a file to $full can go under JET: this build has it, and the
    # device advertises JET and a key-transport profile we both speak
    # (JetProfile; XEP-0391 §3: a peer without it would take the
    # ciphertext for the file). The policy's question (message.tcl
    # DirectTarget, through `target`); `send` asks JetProfile itself.
    method CanJet {full} {
        if {![$self HaveJet]} { return 0 }
        return [expr {[llength [$self JetProfile $full]] > 0}]
    }

    # JET-OMEMO 2 needs JET, OMEMO 2 among the profiles the omemo module
    # speaks, and XEP-0420's envelope (tacky::xmpp::sce) to carry the secret.
    method HaveJet2 {} {
        if {![$self HaveJet]} { return 0 }
        if {"v2" ni $::xmpp::client::omemo::PROFILES} { return 0 }
        if {[llength [info commands ::tacky::xmpp::sce::wrap]] == 0} { return 0 }
        return 1
    }

    # Sealing a DTLS fingerprint needs a ratchet (calls.tcl's rule for its
    # draft) and the omemo module in this client (not the call tier's).
    method HaveSeal {} {
        if {[catch {$client has omemo} has] || !$has} { return 0 }
        return [::xmpp::client::omemo::extension_present]
    }

    # Whether a data-channel session with $full seals its DTLS fingerprints
    # both ways: the device advertises the seal and we can make one. Not the
    # chat's OMEMO switch: a fingerprint sealed in a plaintext chat costs
    # nothing and keeps the server out of the DTLS handshake.
    method SealWanted {full} {
        if {![$self HaveSeal]} { return 0 }
        return [expr {$::tacky_jinglefile::NS_DTLS_SEAL in [$self PeerFeatures $full]}]
    }

    # The JET profile and cipher a send to $full under OMEMO uses, or "": the
    # OMEMO 2 profile (ours) when the device advertises it and the chat
    # writes OMEMO 2 (omemo ChatProfiles), with AES-256-GCM when the device
    # advertises that cipher; else XEP-0396 under OMEMO 0.3, with
    # AES-128-GCM, when the device advertises XEP-0396 -- but never to a
    # device that advertises JET-OMEMO 2 in a chat that writes OMEMO 2 (or
    # whose profiles cannot be told): JET-OMEMO 2 or nothing there (the
    # proposal's downgrade rule), so a file that cannot go under it is
    # uploaded instead. XEP-0396 stays for a chat set to OMEMO 0.3, and for
    # a device that advertises it alone while the peer has a usable device
    # off its OMEMO 2 list: a device on that list gets JET-OMEMO 2 or
    # nothing (the proposal's section 8), as the advertisement is the
    # server's to strip; omemo keyTransport leaves such devices out of the
    # key, so one that is the target cannot open it and the file is
    # uploaded.
    method JetProfile {full} {
        set feats [$self PeerFeatures $full]
        if {$::tacky_jinglefile::NS_JET ni $feats} { return "" }
        set told [expr {![catch {$client omemo ChatProfiles [jid bare $full]} cp]}]
        if {$::tacky_jinglefile::NS_JET_OMEMO2 in $feats && (!$told || "v2" in [dict get $cp profiles])} {
            if {![$self HaveJet2]} { return "" }
            set cipher [expr {$::tacky_jinglefile::JET_CIPHER_256 in $feats ? $::tacky_jinglefile::JET_CIPHER_256 : $::tacky_jinglefile::JET_CIPHER}]
            return [list v2 $cipher]
        }
        if {$::tacky_jinglefile::NS_JET_OMEMO in $feats && $told && ("v2" ni [dict get $cp profiles]
                || [jid bare $full] in [dict get $cp legacy_jids])} {
            return [list legacy $JET_CIPHER_LEGACY]
        }
        return ""
    }

    # The features one resource of a bare JID advertises, {} when unknown.
    method PeerFeatures {full} {
        set bare [jid bare $full]
        set res [jid resource $full]
        set entries [$client presence resources -jid $bare]
        if {![dict exists $entries $res]} { return {} }
        set info [dict get $entries $res client]
        if {$info eq "" || ![dict exists $info features]} { return {} }
        return [dict get $info features]
    }

    # Which transports a transfer of $size bytes to $full may use, best
    # first in the account's order (`set_transports`, by default
    # TRANSPORT_ORDER): `datachannel` when both ends have it, `socks5`
    # (XEP-0260) when both ends have it, `ibb` when the peer speaks it and
    # the file is small enough. {} means no direct transfer.
    method Transports {full size} {
        set feats [$self PeerFeatures $full]
        if {$::tacky_jinglefile::NS_FT ni $feats} { return {} }
        set out {}
        foreach t [$self TransportOrder] {
            switch -- $t {
                datachannel {
                    if {[$self HaveDataChannel] && $::tacky_jinglefile::NS_DC in $feats} { lappend out datachannel }
                }
                socks5 {
                    if {[[$facade way socks5] here] && $::tacky_jinglefile::NS_S5B in $feats} { lappend out socks5 }
                }
                ibb {
                    if {$::tacky_jinglefile::NS_IBB in $feats && $size <= $::tacky_jinglefile::IBB_MAX} { lappend out ibb }
                }
            }
        }
        return $out
    }

    # The full JID a direct transfer of $size bytes to $bare would go to, or
    # "": the highest-priority resource whose caps hold XEP-0234 and a
    # transport we can use -- and, with $encrypt (an OMEMO chat), JET with
    # a profile we both speak (CanJet) for a file no larger than JET_MAX,
    # since an encrypted chat never sends a file in the clear. Among those of
    # one priority, the device someone is
    # likeliest to be at, whose Accept is seen (TargetRank): available or
    # free for chat before away, dnd and xa; not idle before idle (XEP-0319),
    # and the more lately idle first; then the one that came online last
    # (presence order: a session left running somewhere came first).
    method target {bare size {encrypt 0}} {
        set best ""
        set bestRank ""
        dict for {res entry} [$client presence resources -jid $bare] {
            set full $bare/$res
            if {[llength [$self Transports $full $size]] == 0} continue
            if {$encrypt && ($size > $::tacky_jinglefile::JET_MAX || ![$self CanJet $full])} continue
            set rank [TargetRank $entry]
            if {$best eq "" || [TargetBetter $rank $bestRank]} {
                set best $full
                set bestRank $rank
            }
        }
        return $best
    }

    # Why `target` names no device for the same arguments, as {WORD ?LIMIT?}:
    #   offline      no device of theirs is online
    #   unknown      one is whose features are not known yet (its caps are
    #                still asked): it may be able to
    #   unsupported  none online takes a file directly (in an OMEMO chat,
    #                encrypted)
    #   too-large    one would take a file of at most LIMIT bytes: IBB_MAX
    #                where only IBB is left, JET_MAX in an OMEMO chat, which
    #                holds for every device and so is said of one offline or
    #                unknown too (waiting for it would not help)
    method refusal {bare size {encrypt 0}} {
        set entries [$client presence resources -jid $bare]
        set unknown 0
        set limit 0
        dict for {res entry} $entries {
            set full $bare/$res
            if {[dict get $entry client] eq ""} {
                if {[$client presence capsVer $full] ne ""} { set unknown 1 }
                continue
            }
            if {![llength [$self Transports $full 0]] || ($encrypt && ![$self CanJet $full])} continue
            set max [expr {[llength [$self Transports $full [expr {$::tacky_jinglefile::IBB_MAX + 1}]]] ? $::tacky_jinglefile::JET_MAX : $::tacky_jinglefile::IBB_MAX}]
            if {$encrypt} { set max [expr {min($max, $::tacky_jinglefile::JET_MAX)}] }
            set limit [expr {max($limit, $max)}]
        }
        if {$limit && !$unknown} { return [list too-large $limit] }
        if {$encrypt && $size > $::tacky_jinglefile::JET_MAX && [$self HaveJet]
                && ($limit || $unknown || ![dict size $entries])} {
            return [list too-large $::tacky_jinglefile::JET_MAX]
        }
        if {$unknown} { return unknown }
        return [expr {[dict size $entries] ? "unsupported" : "offline"}]
    }

    # {priority show idle} of a resource's presence entry, each larger for a
    # device likelier to see an offer: the priority as given (0 if none),
    # the show (available and chat 3, away 2, dnd 1, xa 0), and not idle
    # as the latest idle_since there can be.
    proc TargetRank {entry} {
        set pri [dict getdef $entry priority 0]
        if {![::tacky::xmpp::isint $pri]} { set pri 0 }
        switch -- [dict getdef $entry show available] {
            away    { set show 2 }
            dnd     { set show 1 }
            xa      { set show 0 }
            default { set show 3 }
        }
        set idle [dict getdef $entry idle_since 0]
        if {![::tacky::xmpp::isint $idle] || $idle <= 0} { set idle 0x7fffffffffffffff }
        return [list $pri $show $idle]
    }

    # Whether rank $a is at least as good as $b, a tie going to $a: the
    # later resource in presence order, which came online last.
    proc TargetBetter {a b} {
        foreach x $a y $b {
            if {$x > $y} { return 1 }
            if {$x < $y} { return 0 }
        }
        return 1
    }

    method TransportOrder {} {
        set v [$facade StateGet jinglefile_prefs transports]
        if {$v eq "" || [catch {llength $v}]} { return $TRANSPORT_ORDER }
        return $v
    }
}
namespace eval ::tacky_jinglefile_peers { namespace path [list ::tacky_jinglefile {*}[namespace path]] }

# Asked by other parts too, by their bare names.
namespace eval ::tacky_jinglefile {
    # The key length of a JET cipher, "" for one we do not know; AES-GCM
    # with and without the ":0" (JET_CIPHER_LEGACY).
    proc CipherKeyLen {cipher} {
        switch -- $cipher {
            urn:xmpp:ciphers:aes-128-gcm-nopadding:0 -
            urn:xmpp:ciphers:aes-128-gcm-nopadding { return 16 }
            urn:xmpp:ciphers:aes-256-gcm-nopadding:0 -
            urn:xmpp:ciphers:aes-256-gcm-nopadding { return 32 }
        }
        return ""
    }
}
