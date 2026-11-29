# The fixture of the megolm/0 suites (test_megolm.tcl): three clients on
# mock connections -- juliet's devices c (balcony) and e (tomb), romeo's d
# (garden) -- and this file playing their servers as megolm-0.md needs
# them: a PEP service per account (publish, retract, items, the node's
# notification to whoever is up), iqs routed between full JIDs, an iq to a
# bare JID answered service-unavailable (no claim service) unless
# ::mgx::ClaimService is set, messages to a bare JID handed to every
# resource of that account with a carbon to the sender's other devices and
# kept in an archive, presence between the two accounts. No gateway.
package provide tacky::megolmfixture 0.1

package require tacky::testhelpers
package require tacky::matrixolmstandin
package require tacky::olm
package require tacky::xmpp::matrix
package require tacky::xmpp::megolm

namespace eval ::mgx {
    variable NS https://ns.another.im/megolm/0
    variable JULIET juliet@capulet.lit
    variable ROMEO romeo@montague.lit
    variable Dev {
        c juliet@capulet.lit/balcony
        e juliet@capulet.lit/tomb
        d romeo@montague.lit/garden
    }
}

proc ::mgx::M {cmd args} { tailcall ::tacky::xmpp::matrix::$cmd {*}$args }
proc ::mgx::G {cmd args} { tailcall ::tacky::xmpp::megolm::$cmd {*}$args }
proc ::mgx::full {cl} { dict get $::mgx::Dev $cl }
proc ::mgx::bare {cl} { lindex [split [full $cl] /] 0 }
proc ::mgx::clientOf {full} {
    dict for {cl f} $::mgx::Dev { if {$f eq $full} { return $cl } }
    return ""
}
proc ::mgx::clientsOf {bare} {
    set out {}
    dict for {cl f} $::mgx::Dev {
        if {[lindex [split $f /] 0] eq $bare && [info commands ::$cl] ne "" && $cl in $::mgx::Up} { lappend out $cl }
    }
    return $out
}

proc ::mgx::reset {} {
    set ::mgx::Pep [dict create]
    set ::mgx::Up {}
    set ::mgx::Wire {}
    set ::mgx::Archive [dict create]
    set ::mgx::ClaimService 0
    set ::mgx::Claims {}
    set ::mgx::Carbons 1
    set ::mgx::Handled {}
    array unset ::mgx::Blobs
    array set ::mgx::Blobs {}
    set ::mgx::NextBlob 0
}

proc ::mgx::answer {cl iq type {payload ""}} {
    $cl conn feed [j iq -type $type -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] -to [full $cl] {
        if {$payload ne ""} { j #as-is $payload }
    }]
}
proc ::mgx::refuse {cl iq cond} {
    answer $cl $iq error [j error -type cancel { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }]
}

proc ::mgx::pump {{rounds 120}} {
    set moved 1
    for {set i 0} {$i < $rounds && $moved} {incr i} {
        update
        set moved 0
        foreach cl {c e d} {
            if {[info commands ::$cl] eq ""} continue
            set written [$cl conn get_written]
            $cl conn clear
            foreach s $written {
                set moved 1
                lappend ::mgx::Wire [list $cl $s]
                switch -- [dict get $s tag] {
                    iq { ::mgx::iq $cl $s }
                    message { ::mgx::message $cl $s }
                }
            }
        }
        update
        if {[::mgx::transfers]} { set moved 1 }
    }
}

proc ::mgx::transfers {} {
    set moved 0
    foreach e $::_emitted {
        if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Transfer>"} continue
        set d [lrange $e 2 end]
        set tok [dict get $d -id]
        if {$tok in $::mgx::Handled} continue
        lappend ::mgx::Handled $tok
        set moved 1
        if {[dict get $d -method] eq "PUT"} {
            set f [open [dict get $d -path] rb]; set bytes [read $f]; close $f
            set ::mgx::Blobs([string map {/put/ /get/} [dict get $d -url]]) $bytes
            tacky file transfer_done -id $tok -status 201 -error ""
        } else {
            set url [dict get $d -url]
            if {![info exists ::mgx::Blobs($url)]} {
                tacky file transfer_done -id $tok -status 404 -error ""
                continue
            }
            set f [open [dict get $d -path] wb]; puts -nonewline $f $::mgx::Blobs($url); close $f
            tacky file transfer_done -id $tok -status 200 -error ""
        }
    }
    return $moved
}

# The node's items of an account, in the order published.
proc ::mgx::items {bare node} {
    expr {[dict exists $::mgx::Pep $bare $node] ? [dict values [dict get $::mgx::Pep $bare $node]] : {}}
}

proc ::mgx::iq {cl s} {
    set to [xsearch $s -get @to]
    set type [xsearch $s -get @type]
    set q [lindex [dict get $s children] 0]
    set me [bare $cl]
    # An answer, or a request, to another device: routed.
    if {[string first / $to] > 0} {
        set other [clientOf $to]
        if {$other eq "" || $other ni $::mgx::Up} {
            if {$type in {get set}} { refuse $cl $s service-unavailable }
            return
        }
        $other conn feed [dict replace $s attrs [dict merge [dict get $s attrs] [dict create from [full $cl]]]]
        return
    }
    if {$type ni {get set}} return
    set ns [dict getdef $q ns ""]
    set domain [lindex [split $me @] 1]
    if {$to eq "upload.$domain"} {
        switch -- $ns {
            http://jabber.org/protocol/disco#info {
                answer $cl $s result [j query -ns $ns { j feature -var urn:xmpp:http:upload:0 }]
            }
            urn:xmpp:http:upload:0 {
                set n [incr ::mgx::NextBlob]
                set name [xsearch $q -get @filename]
                answer $cl $s result [j slot -ns $ns {
                    j put -url https://upload.$domain/put/$n/$name
                    j get -url https://upload.$domain/get/$n/$name
                }]
            }
            default { refuse $cl $s service-unavailable }
        }
        return
    }
    set target [expr {$to in [list "" $domain] ? $me : $to}]
    switch -- $ns {
        http://jabber.org/protocol/disco#info {
            if {$target eq $me} {
                answer $cl $s result [j query -ns $ns {
                    j identity -category pubsub -type pep
                    j identity -category account -type registered
                    j feature -var http://jabber.org/protocol/pubsub#publish-options
                    if {$::mgx::ClaimService} { j feature -var $::mgx::NS#claim }
                }]
            } else {
                answer $cl $s result [j query -ns $ns]
            }
        }
        http://jabber.org/protocol/disco#items {
            answer $cl $s result [j query -ns $ns { j item -jid upload.$domain }]
        }
        http://jabber.org/protocol/pubsub {
            set pub [xsearch $q publish -get node]
            set ret [xsearch $q retract -get node]
            if {$pub ne ""} {
                set node [xsearch $pub -get @node]
                foreach item [xsearch $pub item] {
                    dict set ::mgx::Pep $me $node [xsearch $item -get @id] $item
                }
                answer $cl $s result
                ::mgx::notify $me $node [xsearch $pub item]
            } elseif {$ret ne ""} {
                set node [xsearch $ret -get @node]
                foreach item [xsearch $ret item] {
                    catch {dict unset ::mgx::Pep $me $node [xsearch $item -get @id]}
                }
                answer $cl $s result
                ::mgx::notify $me $node {} [lmap i [xsearch $ret item] { xsearch $i -get @id }]
            } else {
                set node [xsearch $q items -get @node]
                set items [items $target $node]
                if {![llength $items]} { refuse $cl $s item-not-found; return }
                answer $cl $s result [j pubsub -ns $ns {
                    j items -node $node { foreach item $items { j #as-is $item } }
                }]
            }
        }
        https://ns.another.im/megolm/0 {
            # An iq to a bare JID: the account's server. With no claim
            # service, RFC 6121's service-unavailable.
            lappend ::mgx::Claims [list $cl $to]
            if {!$::mgx::ClaimService} { refuse $cl $s service-unavailable; return }
            ::mgx::serverClaim $cl $s $q $target
        }
        default { answer $cl $s result }
    }
}

# megolm-0 §4.1 played by the server: one item of the device's pool taken
# and retracted, else the fallback key of its item.
proc ::mgx::serverClaim {cl s q target} {
    set kids {}
    foreach k [xsearch $q key] {
        set dev [xsearch $k -get @device]
        set pool [dict getdef [dict getdef $::mgx::Pep $target {}] $::mgx::NS#otk {}]
        set hit ""
        dict for {id item} $pool {
            if {[string match $dev.* $id]} { set hit $id; break }
        }
        if {$hit ne ""} {
            set kn [xsearch [dict get $pool $hit] key -get node]
            dict unset ::mgx::Pep $target $::mgx::NS#otk $hit
            lappend kids [j key -device $dev -id [xsearch $kn -get @id] -fallback 0 -body [xsearch $kn -get body]]
            continue
        }
        set item [dict getdef [dict getdef [dict getdef $::mgx::Pep $target {}] $::mgx::NS {}] $dev ""]
        if {$item eq ""} { lappend kids [j missing -device $dev]; continue }
        set fb [M jparse [xsearch $item device fallback -get body]]
        set id [lindex [M jkeys $fb] 0]
        lappend kids [j key -device $dev -id $id -fallback 1 -body [M jtext [M jget $fb $id]]]
    }
    answer $cl $s result [j claim -ns $::mgx::NS { foreach kid $kids { j #as-is $kid } }]
}

# A PEP node's event to every device that is up (the two accounts are each
# other's contacts, and both advertise +notify).
proc ::mgx::notify {bare node items {retracted {}}} {
    foreach cl $::mgx::Up {
        $cl conn feed [j message -from $bare -to [full $cl] -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $node {
                    foreach item $items { j #as-is $item }
                    foreach id $retracted { j retract -id $id }
                }
            }
        }]
    }
}

# A message: to a bare JID, every resource of that account that is up (but
# the sender), a carbon to the sender's other devices, and the archives of
# both accounts when it asks to be stored or has a body.
proc ::mgx::message {cl s} {
    set to [lindex [split [xsearch $s -get @to] /] 0]
    if {$to eq ""} return
    set from [full $cl]
    set stamped [dict replace $s attrs [dict merge [dict get $s attrs] [dict create from $from]]]
    foreach acct [lsort -unique [list $to [bare $cl]]] { dict lappend ::mgx::Archive $acct $stamped }
    foreach other [clientsOf $to] {
        if {$other eq $cl} continue
        $other conn feed $stamped
    }
    if {!$::mgx::Carbons || $to eq [bare $cl]} return
    foreach other [clientsOf [bare $cl]] {
        if {$other eq $cl} continue
        $other conn feed [j message -from [bare $cl] -to [full $other] -type chat {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 { j #as-is $stamped }
            }
        }]
    }
}

# Everything the account's archive kept since INDEX, fed to CL as it came
# (a device that was away reads it at its catch-up).
proc ::mgx::replay {cl {index 0}} {
    foreach s [lrange [dict getdef $::mgx::Archive [bare $cl] {}] $index end] {
        if {[xsearch $s -get @from] eq [full $cl]} continue
        $cl conn feed $s
    }
    pump
}

proc ::mgx::up {{clients {c e d}}} {
    foreach cl $clients {
        if {$cl in $::mgx::Up} continue
        lappend ::mgx::Up $cl
        $cl conn fire_ready 0
    }
    pump
    # Presence between the accounts' devices (FullJidOf reads resources).
    foreach cl $::mgx::Up {
        foreach other $::mgx::Up {
            if {$other eq $cl} continue
            $cl conn feed [j presence -from [full $other] -to [full $cl]]
        }
    }
    pump
}

proc ::mgx::down {cl} {
    set ::mgx::Up [lsearch -all -inline -not -exact $::mgx::Up $cl]
    foreach other $::mgx::Up {
        $other conn feed [j presence -from [full $cl] -to [full $other] -type unavailable]
    }
    pump
}

proc ::mgx::dev {cl} { $cl matrix OwnDevice }
proc ::mgx::mxid {cl} { $cl matrix OwnMxid }
# Our stanzas of TAG (a child of a message or iq) that CL wrote.
proc ::mgx::wrote {cl tag {ns ""}} {
    set out {}
    foreach w $::mgx::Wire {
        lassign $w who s
        if {$who ne $cl} continue
        set hit [expr {$ns eq "" ? [xsearch $s $tag -get node] : [xsearch $s $tag -ns $ns -get node]}]
        if {$hit ne ""} { lappend out $s }
    }
    return $out
}
proc ::mgx::events {module event} {
    lmap e $::_emitted {
        if {[lindex $e 0] ne $module || [lindex $e 1] ne $event} continue
        lrange $e 2 end
    }
}
proc ::mgx::rows {cl chat} {
    lmap r [$cl message messagestore rows $chat] {
        if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
        set r
    }
}
proc ::mgx::bodies {cl chat} { lmap r [rows $cl $chat] { dict get $r body } }
proc ::mgx::code {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return "no error: $msg" }
    return [lrange [dict get $opts -errorcode] 0 1]
}
proc ::mgx::owner {args} { [info object namespace ::tacky]::backend {*}$args }

# Megolm on between juliet and romeo, from CL's side.
proc ::mgx::on {{cl c}} {
    $cl matrix set_encrypted -jid [expr {$cl eq "d" ? $::mgx::JULIET : $::mgx::ROMEO}]
    pump
}

proc ::mgx::makeEnv {{setup {}}} {
    tacky_env -mock conn -capture-emit 1 -backend-args {-transfer host} \
        -backend-client {-host capulet.lit -port 5222 -username juliet -password pass -resource balcony \
            -owner ::mgx::owner} \
        -extra-setup [string cat {
        [c cget -owner] setting set -key matrix_e2e_enabled -value 1
        set ::mgx::dir [makeDirectory megolm]
        foreach cl {d e} { file mkdir [file join $::mgx::dir $cl data] [file join $::mgx::dir $cl cache] }
        tacky_client e -host capulet.lit -port 5222 -username juliet -password pass -resource tomb \
            -owner ::mgx::owner -data-dir [file join $::mgx::dir e data] -cache-dir [file join $::mgx::dir e cache]
        tacky_client d -host montague.lit -port 5222 -username romeo -password pass -resource garden \
            -owner ::mgx::owner -data-dir [file join $::mgx::dir d data] -cache-dir [file join $::mgx::dir d cache]
        foreach cl {c e d} {
            $cl conn configure -bound-jid [::mgx::full $cl]
            $cl matrix OnSetting matrix_e2e_enabled 1
        }
        foreach {cl contact} [list c $::mgx::ROMEO e $::mgx::ROMEO d $::mgx::JULIET] {
            [$cl store] commit [list [::tacky::core::storage::op_roster_put [$cl account_id] $contact \
                -subscription both -name [string totitle [lindex [split $contact @] 0]]]]
        }
        ::mgx::reset
        set ::_emitted {}
        } "\n" $setup] -extra-cleanup {
        catch {e destroy}
        catch {d destroy}
        catch {[c cget -owner] setting set -key matrix_e2e_enabled -value ""}
        removeDirectory megolm
    }
}
