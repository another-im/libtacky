# peers.tcl -- the in-process OMEMO peers (omemo_test_peer of the running
# tree's harness), kept across the two runs: their ratchet store and
# sessions as tacky-omemo's own bytes, their lists and bundles as Tcl.
# The bytes are the ratchet's persistent format, which a store of the
# library itself keeps across versions too.

# name -> handle
array set ::PEERS {}

proc peer_new {name jid dev} {
    set ::PEERS($name) [omemo_peer $jid $dev]
    return $::PEERS($name)
}
proc peer {name} { return $::PEERS($name) }

proc peer_save {dir {name peers.tcl}} {
    set out {}
    foreach pname [array names ::PEERS] {
        set h $::PEERS($pname)
        set ns [info object namespace $h]
        set sess {}
        dict for {k s} [set ${ns}::Sessions] {
            dict set sess $k [binary encode base64 [tacky::omemo::ratchet session to_bytes $s]]
        }
        dict set out $pname [dict create jid [$h account_jid] dev [$h device_id] \
            store [binary encode base64 [tacky::omemo::ratchet store to_bytes [set ${ns}::Store]]] \
            sessions $sess lists [set ${ns}::Lists] bundles [set ${ns}::Bundles]]
    }
    set fh [open [file join $dir $name] w]
    fconfigure $fh -encoding utf-8
    puts $fh [list set peers64 [binary encode base64 [encoding convertto utf-8 $out]]]
    close $fh
}

proc peer_load {dir {name peers.tcl}} {
    set f [file join $dir $name]
    if {![file exists $f]} { return 0 }
    source -encoding utf-8 $f
    set peers [encoding convertfrom utf-8 [binary decode base64 $peers64]]
    dict for {name p} $peers {
        set h [peer_new $name [dict get $p jid] [dict get $p dev]]
        set ns [info object namespace $h]
        catch {tacky::omemo::ratchet store free [set ${ns}::Store]}
        set ${ns}::Store [tacky::omemo::ratchet store from_bytes \
            [binary decode base64 [dict get $p store]]]
        set sess {}
        dict for {k b} [dict get $p sessions] {
            dict set sess $k [tacky::omemo::ratchet session from_bytes [binary decode base64 $b]]
        }
        set ${ns}::Sessions $sess
        set ${ns}::Lists [dict get $p lists]
        set ${ns}::Bundles [dict get $p bundles]
    }
    return 1
}

# Peer $name's device lists and bundles on the server, under $profiles.
proc peer_publish {name profiles} {
    set h [peer $name]
    set jid [$h account_jid]
    set dev [$h device_id]
    foreach p $profiles {
        set node [::xmpp::client::omemo::devicesNode $p]
        # Keep the other devices already listed for $jid.
        set have {}
        set cur [::srv item $jid $node current]
        if {$cur ne ""} { catch {set have [::xmpp::client::omemo::deviceListFromNode $cur]} }
        set devs [lsort -unique -integer [concat $have [list $dev]]]
        ::srv put $jid $node current [::xmpp::client::omemo::deviceListToNode $p $devs]
        ::srv put $jid [::xmpp::client::omemo::bundlesNode $p $dev] \
            [expr {$p eq "v2" ? $dev : "current"}] \
            [::xmpp::client::omemo::bundleToNode [$h bundle $p]]
    }
}

# Peer $name learns every device $acc lists under $p, with their bundles.
proc peer_learn {name acc p} {
    set h [peer $name]
    set node [::xmpp::client::omemo::devicesNode $p]
    set cur [::srv item $acc $node current]
    if {$cur eq ""} { error "$acc published no $p device list" }
    set devs [::xmpp::client::omemo::deviceListFromNode $cur]
    set mine [expr {[$h account_jid] eq $acc ? [$h device_id] : ""}]
    $h set_device_list $acc $p $devs
    foreach dev $devs {
        if {$dev eq $mine} continue
        set b [::srv item $acc [::xmpp::client::omemo::bundlesNode $p $dev] \
                   [expr {$p eq "v2" ? $dev : "current"}]]
        if {$b eq ""} continue
        $h set_bundle $acc $dev [::xmpp::client::omemo::bundleFromNode $b $p]
    }
}

proc sce_envelope {text from to {inner {}}} {
    ::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
        j content {
            j body -ns jabber:client -body $text
            foreach n $inner { j #as-is $n }
        }
        j rpad -body xyz
        j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        j to -jid $to
        j from -jid $from
    }]
}

set ::SEQ 0
# A live OMEMO <message/> from peer $name to $acc under $p. $outer go beside
# the ciphertext, $inner inside the :2 envelope.
proc peer_message {name acc p text {outer {}} {inner {}} {id ""}} {
    set h [peer $name]
    set from [$h account_jid]
    if {$p eq "v2"} {
        set pt [sce_envelope $text $from $acc $inner]
    } else {
        set pt $text
    }
    set r [$h encrypt $p [list $acc] [encoding convertto utf-8 $pt]]
    if {[dict get $r status] ne "ok"} { error "$name cannot encrypt: $r" }
    set enc [::xmpp::client::omemo::encToNode [dict get $r enc]]
    if {$id eq ""} { set id om[incr ::SEQ] }
    set to $acc/$::RES($acc)
    return [j message -from $from/dev[$h device_id] -to $to -type chat -id $id {
        j #as-is $enc
        j encryption -ns urn:xmpp:eme:0 -namespace [::xmpp::client::omemo::ns $p] -name OMEMO
        j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$id -by $acc
        j origin-id -ns urn:xmpp:sid:0 -id $id
        foreach n $outer { j #as-is $n }
    }]
}

# What peer $name reads of stanza $s (its element of profile $p): the body,
# or the status.
proc peer_reads {name s p acc} {
    set h [peer $name]
    foreach e [xsearch $s encrypted] {
        if {[::xmpp::client::omemo::profileOf $e] ne $p} continue
        set d [$h decrypt $acc [::xmpp::client::omemo::encFromNode $e]]
        if {[dict get $d status] ne "ok"} { return [dict get $d status] }
        set text [encoding convertfrom utf-8 [dict get $d plaintext]]
        if {$p eq "v2"} { return [xsearch [::tacky::core::xml::parse $text] content body -get body] }
        return $text
    }
    return "no-$p-element"
}
