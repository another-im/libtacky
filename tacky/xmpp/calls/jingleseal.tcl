# The OMEMO seal of a DTLS fingerprint in a Jingle description, both ways
# (Daniel Gultsch's draft, calls.tcl "OMEMO-verified DTLS"): a call's
# descriptions and a file transfer's (jinglefile.tcl). Procs that ask the
# client's omemo module, nothing kept. calls.tcl sources this file, before
# its type.

# Every DTLS fingerprint in a jingle node, sealed for $peer (a bare JID):
# the plaintext <fingerprint xmlns=dtls:0> becomes one in the draft's
# namespace with the same hash and setup, holding an OMEMO <encrypted/>
# whose payload is the fingerprint text. Raises TACKY_OMEMO_NOT_READY or
# TACKY_OMEMO_TERMINAL exactly as `omemo encrypt` does.
proc jingle_seal_fingerprints {client jingle peer {encrypt ""}} {
    jingle_map_contents $jingle content {
        set kids {}
        foreach k [dict get $content children] {
            if {[dict get $k tag] eq "transport"
                    && [dict get $k ns] eq $::tacky_jingle::NS_ICE_UDP} {
                set k [jingle_seal_transport $client $k $peer $encrypt]
            }
            lappend kids $k
        }
        dict set content children $kids
    }
}

# The OMEMO devices every sealed fingerprint in a jingle node was wrapped for
# (the <key rid/> of each <encrypted/>), with repeats.
proc jingle_sealed_rids {jingle} {
    xsearch $jingle content transport fingerprint -ns $::tacky_jingle::NS_OMEMO_DTLS \
        encrypted header key -gather @rid
}

# The devices a description's seals say they are from.
proc jingle_sealers {jingle} {
    lsearch -all -inline -not -exact [xsearch $jingle content transport fingerprint -ns $::tacky_jingle::NS_OMEMO_DTLS \
        encrypted header -gather @sid] ""
}

# Why $peer's device $dev, the one that announced itself in the call, was not
# sealed for: {reason-here text-for-the-peer}. $trust is omemo trustOf's.
proc calls_unsealed_reason {peer dev trust} {
    switch -- $trust {
        undecided {
            list "$peer is on a new device ($dev) whose OMEMO key you have not\
                    verified: verify it and call again" \
                "the other side has not verified this device's OMEMO key"
        }
        untrusted {
            list "$peer is on a device ($dev) whose OMEMO key you declined" \
                "the other side declined this device's OMEMO key"
        }
        compromised {
            list "$peer is on a device ($dev) whose OMEMO key changed: verify it\
                    and call again" \
                "the other side has not verified this device's new OMEMO key"
        }
        "" {
            list "the OMEMO key of $peer's device $dev did not arrive" \
                "the other side has no OMEMO key for this device"
        }
        default {
            list "no OMEMO session with $peer's device $dev" \
                "the other side has no OMEMO session with this device"
        }
    }
}

# $encrypt, a command prefix taking the fingerprint text and returning the
# <encrypted/>, is `omemo encrypt` for $peer by default (OMEMO 0.3, as the
# draft has it); jinglefile passes an OMEMO 2 one for a peer that reads it.
proc jingle_seal_transport {client transport peer {encrypt ""}} {
    if {$encrypt eq ""} { set encrypt [list $client omemo encrypt $peer] }
    set kids {}
    foreach k [dict get $transport children] {
        if {[dict get $k tag] eq "fingerprint"
                && [dict get $k ns] eq $::tacky_jingle::NS_DTLS} {
            set enc [{*}$encrypt [dict get $k body]]
            set attrs {}
            foreach a {hash setup} {
                if {[dict exists $k attrs $a]} {
                    lappend attrs -$a [dict get $k attrs $a]
                }
            }
            set k [j fingerprint -ns $::tacky_jingle::NS_OMEMO_DTLS {*}$attrs {
                j #as-is $enc
            }]
        }
        lappend kids $k
    }
    dict set transport children $kids
    return $transport
}

# {sealed plain} of every transport in a jingle node: whether it carries the
# draft's fingerprint, and whether it carries a plaintext one.
proc jingle_fingerprint_forms {jingle} {
    set out {}
    foreach {- content} [jingle_contents $jingle] {
        foreach k [dict getdef $content children {}] {
            if {[dict get $k tag] ne "transport"} continue
            lappend out [list \
                [expr {[xsearch $k fingerprint -ns $::tacky_jingle::NS_OMEMO_DTLS -get node] ne ""}] \
                [expr {[xsearch $k fingerprint -ns $::tacky_jingle::NS_DTLS -get node] ne ""}]]
        }
    }
    return $out
}

# Whether a transport carries a sealed (OMEMO-verified DTLS) fingerprint;
proc jingle_has_sealed_fingerprint {jingle} {
    set forms [jingle_fingerprint_forms $jingle]
    expr {{1 0} in $forms || {1 1} in $forms}
}
# one and no plaintext beside it: what only an OMEMO session opens;
proc jingle_has_sealed_only_fingerprint {jingle} {
    expr {{1 0} in [jingle_fingerprint_forms $jingle]}
}
# both a sealed and a plaintext one.
proc jingle_has_doubled_fingerprint {jingle} {
    expr {{1 1} in [jingle_fingerprint_forms $jingle]}
}

# The inverse, on a description from $peer (bare): a transport carrying the
# draft's <fingerprint/> and no plaintext one is opened with the peer's
# OMEMO session and the plaintext put back where jinglesdp reads it. One
# carrying both is taken as plaintext here; OpenFingerprints has already
# failed the call for it when the peer announced a device. Returns
# {ok $jingle {device fingerprint trust}} with the verification when one
# was opened, {ok $jingle ""} when nothing was sealed, or {failed $reason}.
#
# A description is verified only when every transport in it was sealed and
# opened: DTLS runs against one fingerprint (libdatachannel takes the first
# m-section's), so a sealed one on one content beside a plaintext one -- or
# none -- on another is a server keeping the badge while it replaces the key
# the handshake checks, and fails closed. So does one whose transports were
# sealed by two different devices: the badge names one device, and the
# other's key would go unnamed.
proc jingle_open_fingerprints {client jingle peer} {
    set verified ""
    set unsealed 0
    set out {}
    foreach content [dict get $jingle children] {
        if {[dict get $content tag] eq "content"} {
            set kids {}
            foreach k [dict get $content children] {
                if {[dict get $k tag] eq "transport"
                        && [dict get $k ns] eq $::tacky_jingle::NS_ICE_UDP} {
                    set r [jingle_open_transport $client $k $peer]
                    if {[lindex $r 0] eq "failed"} { return $r }
                    lassign $r - k v
                    if {$v eq ""} {
                        incr unsealed
                    } elseif {$verified ne "" && ([lindex $v 0] != [lindex $verified 0]
                            || [lindex $v 1] ne [lindex $verified 1])} {
                        return [list failed "fingerprints sealed by two devices"]
                    } else {
                        set verified $v
                    }
                }
                lappend kids $k
            }
            dict set content children $kids
        }
        lappend out $content
    }
    if {$verified ne "" && $unsealed} {
        return [list failed "a sealed fingerprint beside a transport not sealed"]
    }
    dict set jingle children $out
    return [list ok $jingle $verified]
}

# The digits a DTLS fingerprint of each hash we take from a sealed element
# has, in bytes (jingle_sealed_element).
namespace eval ::tacky_jingle {
    variable HASH_BYTES {sha-256 32 sha-384 48 sha-512 64}
}

# What a peer sealed in a transport's <fingerprint/>, $d as omemo
# decryptElement opened it: {ok {hash H setup S} digits} or {failed $reason}.
# Two forms, and nothing else:
#   - the digits as text, the draft's (OMEMO 0.3's payload, an OMEMO 2
#     envelope's <body/>): hash and setup are the outer element's $sealed,
#     which the draft leaves unprotected;
#   - under OMEMO 2, the whole XEP-0320 <fingerprint/> as the one element of
#     the envelope's <content/>, so that hash and setup are sealed too
#     (as Psi's iris has it):
#     both are taken from inside alone (jingle_sealed_element).
proc jingle_sealed_fingerprint {sealed d} {
    set content [dict getdef $d content {}]
    if {![llength $content]} {
        set body [string trim [dict get $d plaintext]]
        if {![regexp {^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2})+$} $body]} {
            return [list failed "sealed fingerprint is not a fingerprint"]
        }
        set attrs {}
        foreach a {hash setup} {
            if {[dict exists $sealed attrs $a]} { dict set attrs $a [dict get $sealed attrs $a] }
        }
        return [list ok $attrs $body]
    }
    if {[llength $content] != 1 || [dict getdef $d has_body 0]} {
        return [list failed "sealed fingerprint is not a fingerprint alone"]
    }
    return [jingle_sealed_element $sealed [lindex $content 0]]
}

# The sealed element $inner: a XEP-0320 <fingerprint/> naming a hash we take
# (RFC 8122 forbids md2 and md5; sha-1 no peer has a reason to use), a DTLS
# role and digits of that hash's length. The outer element's attributes are
# the server's to write: they stand in for nothing, and one that says
# something else than the seal is a description rewritten on the way.
proc jingle_sealed_element {sealed inner} {
    if {[dict get $inner tag] ne "fingerprint" || [dict get $inner ns] ne $::tacky_jingle::NS_DTLS
            || [llength [dict get $inner children]]} {
        return [list failed "sealed fingerprint is not a fingerprint"]
    }
    set hash [string tolower [dict getdef $inner attrs hash ""]]
    if {![dict exists $::tacky_jingle::HASH_BYTES $hash]} {
        return [list failed "sealed fingerprint's hash '$hash' is not supported"]
    }
    set setup [dict getdef $inner attrs setup ""]
    if {$setup ni {active passive actpass}} {
        return [list failed "sealed fingerprint names no DTLS role"]
    }
    set body [string trim [dict get $inner body]]
    if {![regexp {^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2})+$} $body]
            || [llength [split $body :]] != [dict get $::tacky_jingle::HASH_BYTES $hash]} {
        return [list failed "sealed fingerprint is not a $hash one"]
    }
    foreach {a v} [list hash $hash setup $setup] {
        if {[dict exists $sealed attrs $a] && [string tolower [dict get $sealed attrs $a]] ne $v} {
            return [list failed "sealed fingerprint's $a differs from the one beside the seal"]
        }
    }
    return [list ok [dict create hash $hash setup $setup] $body]
}

# {ok $transport {device fingerprint trust}} with the plaintext restored,
# {ok $transport ""} for one that was never sealed, or {failed $reason}
# ({failed $reason heal} when our OMEMO session could not open it).
proc jingle_open_transport {client transport peer} {
    set NS_DTLS $::tacky_jingle::NS_DTLS
    set NS_OMEMO_DTLS $::tacky_jingle::NS_OMEMO_DTLS
    set sealed [xsearch $transport fingerprint -ns $NS_OMEMO_DTLS -get node]
    if {$sealed eq ""
            || [xsearch $transport fingerprint -ns $NS_DTLS -get node] ne ""} {
        return [list ok $transport ""]
    }
    set enc ""
    foreach k [dict get $sealed children] {
        if {[dict get $k tag] ne "encrypted"} continue
        if {$enc ne ""} {
            return [list failed "sealed fingerprint carries two <encrypted/>"]
        }
        set enc $k
    }
    if {$enc eq ""} {
        return [list failed "sealed fingerprint carries no <encrypted/>"]
    }
    if {[llength [xsearch $transport fingerprint -ns $NS_OMEMO_DTLS -gather node]] > 1} {
        return [list failed "a transport carries two sealed fingerprints"]
    }
    set d [$client omemo decryptElement $enc $peer]
    if {[dict get $d status] ne "ok"} {
        set who [expr {[dict get $d device] ne "" ? " (device [dict get $d device])" : ""}]
        # A session of ours that is broken or missing (crypto, no_session:
        # the decrypt has set its heal off) or an account not ready yet is
        # no tampered seal: "heal", for a group-call leg that is dialled
        # again once the session is whole. A payload that failed its tag,
        # a seal not for us and the rest stay what they are.
        set heal [expr {[dict get $d status] eq "not_ready"
            || [dict getdef $d cause ""] in {crypto no_session} ? "heal" : ""}]
        return [list failed \
            "sealed fingerprint could not be opened$who: [dict get $d reason]" $heal]
    }
    # A device's trust does not stop its messages being read (omemo.tcl
    # Unwrap); a call sealed by a device the user refused is refused still,
    # as a JET transfer from one is (jinglefile.tcl).
    if {[dict getdef $d trust ""] in {untrusted compromised}} {
        return [list failed "sealed fingerprint from device [dict get $d device], marked [dict get $d trust]"]
    }
    set r [jingle_sealed_fingerprint $sealed $d]
    if {[lindex $r 0] eq "failed"} { return $r }
    lassign $r - opened body
    set attrs {}
    dict for {a v} $opened { lappend attrs -$a $v }
    set plain [j fingerprint -ns $NS_DTLS {*}$attrs -body $body]
    set kids {}
    foreach k [dict get $transport children] {
        if {[dict get $k tag] eq "fingerprint" && [dict get $k ns] eq $NS_OMEMO_DTLS} {
            lappend kids $plain
        } else {
            lappend kids $k
        }
    }
    dict set transport children $kids
    return [list ok $transport \
        [list [dict get $d device] [dict get $d fingerprint] [dict get $d trust]]]
}
