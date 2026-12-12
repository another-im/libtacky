# sas - the short authentication string: seven emoji from one or more key
# fingerprints, for anything a user is asked to compare by eye.
#
# The callers: calls.tcl, a DTLS-SRTP call: our DTLS
# fingerprints and the peer's, every content's (calls_sas_from, since
# 1.2.13), so both ends of the call see the same seven
# and read them aloud over it (ROBOTS.md 10.83, "The SAS" in calls.tcl);
# and verify.tcl, two devices of one account comparing their OMEMO keys
# (verify_sas, eight emoji, since 1.3.11).
#
# The derivation: every fingerprint normalised to its hex digits, upper
# case; the set sorted (so a call's two ends agree whichever side is
# "local"); SHA-256 over the concatenation; the first 42 bits read six at a
# time are seven indices into the sixty-four SAS emoji Matrix standardised
# (its client-server API, "SAS method: emoji"), so a reader of either spec
# meets the same pictures. No XEP defines a SAS for Jingle: this
# is ours, recorded here.
#
# The procs keep their `calls_` names (test_calls_omemo.tcl and calls.tcl
# call them by those); `calls_sas` takes any number of fingerprints.

package require sha256

# index -> {emoji name}
namespace eval ::tacky_calls {}
set ::tacky_calls::SAS_EMOJI {
    {🐶 Dog} {🐱 Cat} {🦁 Lion} {🐎 Horse} {🦄 Unicorn} {🐷 Pig} {🐘 Elephant} {🐰 Rabbit}
    {🐼 Panda} {🐓 Rooster} {🐧 Penguin} {🐢 Turtle} {🐟 Fish} {🐙 Octopus} {🦋 Butterfly} {🌷 Flower}
    {🌳 Tree} {🌵 Cactus} {🍄 Mushroom} {🌏 Globe} {🌙 Moon} {☁️ Cloud} {🔥 Fire} {🍌 Banana}
    {🍎 Apple} {🍓 Strawberry} {🌽 Corn} {🍕 Pizza} {🎂 Cake} {❤️ Heart} {😀 Smiley} {🤖 Robot}
    {🎩 Hat} {👓 Glasses} {🔧 Spanner} {🎅 Santa} {👍 {Thumbs Up}} {☂️ Umbrella} {⌛ Hourglass} {⏰ Clock}
    {🎁 Gift} {💡 {Light Bulb}} {📕 Book} {✏️ Pencil} {📎 Paperclip} {✂️ Scissors} {🔒 Lock} {🔑 Key}
    {🔨 Hammer} {☎️ Telephone} {🏁 Flag} {🚂 Train} {🚲 Bicycle} {✈️ Aeroplane} {🚀 Rocket} {🏆 Trophy}
    {⚽ Ball} {🎸 Guitar} {🎺 Trumpet} {🔔 Bell} {⚓ Anchor} {🎧 Headphones} {📁 Folder} {📌 Pin}
}

# A fingerprint as the SAS hashes it: the hex digits alone, upper case
# (colons and spaces stripped).
proc calls_fp_normalise {fp} {
    return [string toupper [regsub -all {[^0-9A-Fa-f]} $fp ""]]
}

# Seven indices into SAS_EMOJI from one or more fingerprints: SHA-256 over
# the sorted normalised digit strings, the first 42 bits read six at a time.
# Order-free, so the two ends of a call agree.
proc calls_sas {args} {
    set fps [lsort [lmap fp $args { calls_fp_normalise $fp }]]
    set digest [::sha2::sha256 -bin [join $fps ""]]
    binary scan $digest B48 bits
    set out {}
    for {set i 0} {$i < 7} {incr i} {
        lappend out [scan [string range $bits [expr {$i * 6}] [expr {$i * 6 + 5}]] %b]
    }
    return $out
}

# The SAS of a call from each side's fingerprints, one per content that
# carries one (calls.tcl, "The SAS"; since 1.2.13): each side's list is
# deduplicated by its normalised digits first, so a side whose contents
# share one certificate -- libtacky's one peer connection, a browser's,
# Dino's -- counts once, and the SAS is the one calls_sas gives over the
# two first fingerprints, the one peers before 1.2.13 compute. A second
# certificate on a later content is in it: swapped in the signalling, it
# changes the seven where it used to pass unseen.
proc calls_sas_from {local remote} {
    set fps {}
    foreach side [list $local $remote] {
        set seen {}
        foreach fp $side {
            set n [calls_fp_normalise $fp]
            if {$n eq "" || [dict exists $seen $n]} continue
            dict set seen $n 1
            lappend fps $n
        }
    }
    return [calls_sas {*}$fps]
}

# The committed SAS (calls.tcl, "The SAS commitment", since 1.3.5): eight
# indices (48 bits) from SHA-256 over a label, each side's fingerprints as
# calls_sas_from takes them (deduplicated, then all sorted) and the two
# nonces (sorted, lower-case hex), one per line. Order-free as the older
# one is.
proc calls_sas_committed {nonces local remote} {
    set fps {}
    foreach side [list $local $remote] {
        set seen {}
        foreach fp $side {
            set n [calls_fp_normalise $fp]
            if {$n eq "" || [dict exists $seen $n]} continue
            dict set seen $n 1
            lappend fps $n
        }
    }
    set nonces [lsort [lmap n $nonces { string tolower $n }]]
    set input [join [concat [list tacky-sas-commit/0] [lsort $fps] $nonces] "\n"]
    set digest [::sha2::sha256 -bin $input]
    binary scan $digest B48 bits
    set out {}
    for {set i 0} {$i < 8} {incr i} {
        lappend out [scan [string range $bits [expr {$i * 6}] [expr {$i * 6 + 5}]] %b]
    }
    return $out
}

# A fresh SAS nonce: 32 random bytes, lower-case hex.
proc calls_sas_nonce {} {
    binary scan [tacky::omemo::random 32] H* hex
    return $hex
}

# The caller's commitment (calls.tcl, "The SAS commitment"): SHA-256 over
# its nonce (lower-case hex), a newline and its DTLS fingerprint as
# calls_fp_normalise has it, as lower-case hex.
proc calls_sas_commitment {nonce fp} {
    return [::sha2::sha256 -hex "[string tolower $nonce]\n[calls_fp_normalise $fp]"]
}

# A normalised fingerprint with its colons back: "AB:CD:...".
proc calls_fp_colons {fp} {
    return [join [regexp -all -inline {..} [calls_fp_normalise $fp]] :]
}

proc calls_sas_emoji {sas} {
    lmap i $sas { lindex $::tacky_calls::SAS_EMOJI $i 0 }
}

proc calls_sas_names {sas} {
    lmap i $sas { lindex $::tacky_calls::SAS_EMOJI $i 1 }
}

# The emoji of an own-device verification (verify.tcl,
# https://ns.another.im/verify/0, docs/protocol/verify-0.md §B.2): eight
# indices (48 bits) from SHA-256 over the namespace, the account's bare
# JID, the session id, the initiator's device id and fingerprint, the
# responder's, and the two nonces (lower-case hex), one per line. Not
# order-free: each side puts the initiator first, its own key where it is
# the one and the key it pinned for the other where the other is.
proc verify_sas {account sid devI fpI devR fpR nonceI nonceR} {
    set input [join [list https://ns.another.im/verify/0 $account $sid $devI \
        [string tolower $fpI] $devR [string tolower $fpR] \
        [string tolower $nonceI] [string tolower $nonceR]] "\n"]
    binary scan [::sha2::sha256 -bin $input] B48 bits
    set out {}
    for {set i 0} {$i < 8} {incr i} {
        lappend out [scan [string range $bits [expr {$i * 6}] [expr {$i * 6 + 5}]] %b]
    }
    return $out
}
