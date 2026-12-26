if 0 {
    tacky_omemo_find - which <encrypted/> of a stanza is read, and what we
    cannot read: the OMEMO module's part `find`.

    The checks it keeps: two elements of one profile are refused; an OMEMO 2
    element is read before a 0.3 one, and the 0.3 one only when the other
    holds no key for us, never because the other is broken (a downgrade
    whoever broke it would choose); a key is ours in our own JID's group
    alone (OurKey).
}

tacky::type tacky_omemo_find {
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

    # The <encrypted/> of a stanza to read, "" for none. A dual-stack sender
    # puts one of each profile in a message, legacy first, so document order
    # is the wrong rule:
    #   - two of one namespace: refused;
    #   - the :2 one when it holds a key for this device, else the legacy one
    #     when that does, else the :2 one, whose answer is "not for this
    #     device";
    #   - a :2 one that does not parse is returned as it is, to fail as
    #     malformed: stepping around it to the legacy one would let whoever
    #     broke it choose the downgrade.
    # Only the element returned is decrypted. A refused one is returned marked
    # `refused` (never serialised): the message is OMEMO, and DoDecrypt
    # answers it as malformed.
    method FindEncrypted {stanza} {
        set Device [$omemo DeviceId]
        set byProfile [dict create]
        foreach n [xsearch $stanza encrypted] {
            set p [profileOf $n]
            if {$p ne ""} { dict lappend byProfile $p $n }
        }
        dict for {p nodes} $byProfile {
            if {[llength $nodes] > 1} {
                set n [lindex $nodes 0]
                dict set n refused "[llength $nodes] <encrypted/> elements under $p"
                return $n
            }
        }
        set v2 [lindex [dict getdef $byProfile v2 {}] 0]
        set legacy [lindex [dict getdef $byProfile legacy {}] 0]
        if {$v2 eq ""} { return $legacy }
        if {$legacy eq ""} { return $v2 }
        if {[catch {encFromNode $v2 $Device} enc]
                || ![isWireId [dict get $enc sender_device]]
                || [$self KeyedForUs $enc]} {
            return $v2
        }
        if {![catch {encFromNode $legacy $Device} enc] && [$self KeyedForUs $enc]} {
            return $legacy
        }
        return $v2
    }

    # Whether a parsed <encrypted/> carries a key for this device.
    method KeyedForUs {enc} {
        expr {[$omemo IdentityLoaded] && [$self OurKey $enc] ne ""}
    }

    # The <key/> of a parsed <encrypted/> that is this device's, "" for
    # none: where keys are grouped by JID (byJid), in our bare JID's group.
    method OurKey {enc} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set byJid [prof [dict get $enc profile] byJid]
        foreach k [dict get $enc keys] {
            if {[dict get $k device] ne $Device} continue
            if {!$byJid || (![catch {jid norm [dict get $k jid]} to]
                    && $to eq [jid norm $accountJid])} {
                return $k
            }
        }
        return ""
    }

    # The encryption a message uses that this client cannot read (XEP-0380),
    # as {namespace name}, or "": an <encryption/> hint naming it, a payload
    # element that is one (OpenPGP, legacy PGP, OMEMO 1), or for OTR, which
    # has no element, a body that is an OTR data message or a fragment of one
    # (a query like "?OTRv3?" stays text). A node this module built is never
    # one. A server could add a hint, but all it can make of a cleartext
    # message is a notice in place of its text, the safe direction.
    method ForeignEncryption {stanza} {
        # Opened already: by OMEMO, or by the Matrix module (matrix.tcl),
        # whose plaintext carries its EME marker.
        if {[dict exists $stanza decrypted] || [dict exists $stanza unreadable]
                || [dict exists $stanza matrix_decrypted]
                || [dict exists $stanza openpgp_decrypted]} { return "" }
        set ns ""
        set name ""
        foreach e [xsearch $stanza encryption -ns $::xmpp::client::omemo::NS_EME] {
            set ns [xsearch $e -get @namespace]
            set name [xsearch $e -get @name]
            if {$ns ne ""} break
        }
        if {$ns eq ""} {
            dict for {pns tag} $::xmpp::client::omemo::ENCRYPTED_PAYLOADS {
                if {[llength [xsearch $stanza $tag -ns $pns]]} { set ns $pns; break }
            }
            if {$ns eq ""} {
                set body [xsearch $stanza body -get body]
                if {[string match {\?OTR:*} $body] || [string match {\?OTR,*} $body]} {
                    set ns urn:xmpp:otr:0
                }
            }
            if {$ns eq ""} { return "" }
        } elseif {![llength [xsearch $stanza body]]} {
            # A hint on a message with nothing to read (a chat state, a
            # marker) hides nothing.
            set payload 0
            dict for {pns tag} $::xmpp::client::omemo::ENCRYPTED_PAYLOADS {
                if {[llength [xsearch $stanza $tag -ns $pns]]} { set payload 1 }
            }
            if {!$payload} { return "" }
        }
        if {[dict exists $::xmpp::client::omemo::EME_NAMES $ns]} {
            set name [dict get $::xmpp::client::omemo::EME_NAMES $ns]
        } elseif {$name eq ""} {
            set name $ns
        }
        return [list $ns $name]
    }

    # Whether the OMEMO in $stanza carries keys for devices of our own
    # account alone: every OMEMO 2 <keys/> is ours, every OMEMO 0.3 key is
    # for a device of ours. 0 for a stanza without OMEMO, or with no key.
    method SealedForUsAlone {stanza} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set any 0
        set own [list $Device {*}[dict keys [$omemo RowsOf $accountJid]]]
        foreach enc [xsearch $stanza encrypted] {
            switch -- [::xmpp::client::omemo::profileOf $enc] {
                v2 {
                    foreach j [xsearch $enc header keys -gather @jid] {
                        set any 1
                        if {[catch {jid norm [jid bare $j]} n] || $n ne $accountJid} { return 0 }
                    }
                }
                legacy {
                    foreach rid [xsearch $enc header key -gather @rid] {
                        set any 1
                        if {$rid ni $own} { return 0 }
                    }
                }
            }
        }
        return $any
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_find { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
