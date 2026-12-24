# The fixture of the OpenPGP suite (test_ox.tcl): two accounts on mock
# connections -- ann@example.net (client c) and bob@example.org (client e),
# each its domain's user -- and this file playing both servers (PEP, disco,
# the upload service); a message either writes is kept in ::oxf::Dropped for
# the test to hand on. The OpenPGP is tacky::openpgp's, the binding
# (ext/openpgp).
package provide tacky::oxfixture 0.1

package require tacky::testhelpers
package require tacky::openpgp

namespace eval ::oxf {
    variable Dev {
        c ann@example.net/phone
        e bob@example.org/laptop
    }
}

proc ::oxf::full {cl} { dict get $::oxf::Dev $cl }
proc ::oxf::bare {cl} { lindex [split [full $cl] /] 0 }
proc ::oxf::domainOf {cl} { lindex [split [bare $cl] @] 1 }
proc ::oxf::reset {} {
    # account -> node -> {id payload-node ...}
    set ::oxf::Pep [dict create]
    set ::oxf::Dropped {}
    # The upload services' blobs (GET url -> bytes), the transfers answered.
    array unset ::oxf::Blobs
    array set ::oxf::Blobs {}
    set ::oxf::Handled {}
    set ::oxf::NextBlob 0
    # What each client asked of a pubsub service, {VERB NODE} each, its own
    # and its contacts'; the nodes deleted; the contacts whose PEP is silent.
    array unset ::oxf::Asked
    array set ::oxf::Asked {c {} e {}}
    set ::oxf::Deleted {}
    set ::oxf::Mute {}
}

proc ::oxf::answer {cl iq type {payload ""}} {
    set from [xsearch $iq -get @to]
    set st [j iq -type $type -id [xsearch $iq -get @id] -to [full $cl] {
        if {$payload ne ""} { j #as-is $payload }
    }]
    if {$from ne ""} { dict set st attrs from $from }
    $cl conn feed $st
}
proc ::oxf::refuse {cl iq cond} {
    answer $cl $iq error [j error -type cancel { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }]
}

proc ::oxf::pump {{rounds 60}} {
    set moved 1
    for {set i 0} {$i < $rounds && $moved} {incr i} {
        update
        set moved 0
        foreach cl {c e} {
            if {[info commands ::$cl] eq ""} continue
            set written [$cl conn get_written]
            $cl conn clear
            foreach s $written {
                set moved 1
                switch -- [dict get $s tag] {
                    iq { ::oxf::iq $cl $s }
                    message { ::oxf::message $cl $s }
                }
            }
        }
        update
        if {[::oxf::transfers]} { set moved 1 }
    }
}

# The host's transfers (-transfer host): a PUT lands its bytes under the
# slot's GET url, a GET of a blob writes it to the transfer's file.
proc ::oxf::transfers {} {
    set moved 0
    foreach e $::_emitted {
        if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Transfer>"} continue
        set d [lrange $e 2 end]
        set tok [dict get $d -id]
        if {$tok in $::oxf::Handled} continue
        lappend ::oxf::Handled $tok
        set moved 1
        if {[dict get $d -method] eq "PUT"} {
            set f [open [dict get $d -path] rb]; set bytes [read $f]; close $f
            set ::oxf::Blobs([string map {/put/ /get/} [dict get $d -url]]) $bytes
            tacky file transfer_done -id $tok -status 201 -error ""
        } else {
            set url [dict get $d -url]
            set max [dict getdef $d -max_bytes 0]
            if {[info exists ::oxf::Blobs($url)] && $max > 0 && [string length $::oxf::Blobs($url)] > $max} {
                tacky file transfer_done -id $tok -status 0 -error "too large"
                continue
            }
            if {![info exists ::oxf::Blobs($url)]} {
                tacky file transfer_done -id $tok -status 404 -error ""
                continue
            }
            set f [open [dict get $d -path] wb]; puts -nonewline $f $::oxf::Blobs($url); close $f
            tacky file transfer_done -id $tok -status 200 -error ""
        }
    }
    return $moved
}

proc ::oxf::iq {cl s} {
    set type [xsearch $s -get @type]
    if {$type in {result error}} return
    set to [xsearch $s -get @to]
    set q [lindex [dict get $s children] 0]
    set ns [dict getdef $q ns ""]
    # The account's upload service (XEP-0363): a slot per request.
    if {$to eq "upload.[domainOf $cl]"} {
        switch -- $ns {
            http://jabber.org/protocol/disco#info {
                answer $cl $s result [j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category store -type file
                    j feature -var urn:xmpp:http:upload:0
                }]
            }
            urn:xmpp:http:upload:0 {
                set name [xsearch $q -get @filename]
                set n [incr ::oxf::NextBlob]
                answer $cl $s result [j slot -ns urn:xmpp:http:upload:0 {
                    j put -url https://$to/put/$n/$name
                    j get -url https://$to/get/$n/$name
                }]
            }
            default { refuse $cl $s service-unavailable }
        }
        return
    }
    if {$to eq "" || $to eq [bare $cl] || $to eq [domainOf $cl]} {
        ::oxf::server $cl $s $q $ns
        return
    }
    # A contact's PEP (another account's): what it published.
    if {$ns eq "http://jabber.org/protocol/pubsub" && [string first @ $to] > 0} {
        lappend ::oxf::Asked($cl) [list $to [xsearch $q items -get @node]]
        if {[lindex [split $to /] 0] in $::oxf::Mute} return
        ::oxf::pepGet $cl $s $q [lindex [split $to /] 0]
        return
    }
    refuse $cl $s service-unavailable
}

proc ::oxf::server {cl s q ns} {
    switch -- $ns {
        http://jabber.org/protocol/disco#items {
            answer $cl $s result [j query -ns http://jabber.org/protocol/disco#items {
                j item -jid upload.[::oxf::domainOf $cl]
            }]
        }
        http://jabber.org/protocol/disco#info {
            if {[xsearch $s -get @to] eq [bare $cl]} {
                answer $cl $s result [j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category account -type registered
                    j identity -category pubsub -type pep
                    j feature -var http://jabber.org/protocol/pubsub#publish-options
                    j feature -var http://jabber.org/protocol/pubsub#publish
                }]
            } else {
                answer $cl $s result [j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category server -type im
                }]
            }
        }
        http://jabber.org/protocol/pubsub {
            lappend ::oxf::Asked($cl) [lindex [lmap n [dict get $q children] {
                list [dict get $n tag] [xsearch $n -get @node]}] 0]
            set pub [xsearch $q publish -get node]
            if {$pub ne ""} {
                set node [xsearch $pub -get @node]
                set item [xsearch $pub item -get node]
                dict set ::oxf::Pep [bare $cl] $node [list [xsearch $item -get @id] $item]
                answer $cl $s result
                return
            }
            ::oxf::pepGet $cl $s $q [bare $cl]
        }
        http://jabber.org/protocol/pubsub#owner {
            set node [xsearch $q delete -get @node]
            if {![dict exists $::oxf::Pep [bare $cl] $node]} { refuse $cl $s item-not-found; return }
            dict unset ::oxf::Pep [bare $cl] $node
            lappend ::oxf::Deleted $node
            answer $cl $s result
        }
        default { answer $cl $s result }
    }
}

proc ::oxf::pepGet {cl s q owner} {
    set node [xsearch $q items -get @node]
    if {$node eq "" || ![dict exists $::oxf::Pep $owner $node]} {
        refuse $cl $s item-not-found
        return
    }
    lassign [dict get $::oxf::Pep $owner $node] id item
    answer $cl $s result [j pubsub -ns http://jabber.org/protocol/pubsub {
        j items -node $node { j #as-is $item }
    }]
}

# The public key ACCOUNT published (XEP-0373), "" for none.
proc ::oxf::pubkeyOf {account} {
    if {![dict exists $::oxf::Pep $account urn:xmpp:openpgp:0:public-keys]} { return "" }
    set list [lindex [dict get $::oxf::Pep $account urn:xmpp:openpgp:0:public-keys] 1]
    set fpr [xsearch $list public-keys-list pubkey-metadata -get @v4-fingerprint]
    if {![dict exists $::oxf::Pep $account urn:xmpp:openpgp:0:public-keys:$fpr]} { return "" }
    set item [lindex [dict get $::oxf::Pep $account urn:xmpp:openpgp:0:public-keys:$fpr] 1]
    binary decode base64 [xsearch $item pubkey data -get body]
}

# A message client CL wrote: kept for the test.
proc ::oxf::message {cl s} {
    lappend ::oxf::Dropped [list $cl $s]
}

proc ::oxf::rows {cl chat} {
    set out {}
    foreach r [$cl message messagestore get latest $chat 50] { lappend out $r }
    return $out
}

proc ::oxf::events {module event} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq $module && [lindex $e 1] eq $event} { lappend out [lrange $e 2 end] }
    }
    return $out
}

# Both accounts signed in, OpenPGP on for ON, each the other's contact.
proc ::oxf::up {{clients {c e}} {on {c e}}} {
    foreach cl $on { $cl setting set -key openpgp_enabled -value 1 }
    foreach cl $clients {
        $cl conn fire_ready 0
    }
    pump
    foreach {cl peer} {c bob@example.org e ann@example.net} {
        if {$cl in $clients} { ::oxf::contact $cl $peer }
    }
}

# PEER on CL's roster, subscribed both ways.
proc ::oxf::contact {cl peer {sub both}} {
    $cl conn feed [j iq -type set -id [incr ::oxf::Push]push {
        j query -ns jabber:iq:roster { j item -jid $peer -subscription $sub }
    }]
    pump
}
namespace eval ::oxf { variable Push 0 }

# What CL wrote last to its contact, as the other side gets it, fed to TO.
proc ::oxf::lastSent {cl} {
    foreach d [lreverse $::oxf::Dropped] { if {[lindex $d 0] eq $cl} { return [lindex $d 1] } }
    return ""
}
proc ::oxf::hand {from to {stanza ""}} {
    if {$stanza eq ""} { set stanza [lastSent $from] }
    dict set stanza attrs from [full $from]
    dict set stanza attrs to [bare $to]
    $to conn feed $stanza
    pump
    return $stanza
}

# Both accounts with a key, published.
proc ::oxf::keys {} {
    foreach cl {c e} {
        set ::oxf::got($cl) ""
        $cl ox ensure [list set ::oxf::got($cl)] [list set ::oxf::err($cl)]
    }
    pump
}

proc ::oxf::owner {args} { [info object namespace ::tacky]::backend {*}$args }

proc ::oxf::makeEnv {{setup {}}} {
    set cdir [file join [::tcltest::temporaryDirectory] ox-c]
    file mkdir [file join $cdir data] [file join $cdir cache]
    tacky_env -mock conn -capture-emit 1 -backend-args {-transfer host} \
        -backend-client [list -host example.net -port 5222 -username ann -password pass -resource phone \
            -owner ::oxf::owner -data-dir [file join $cdir data] -cache-dir [file join $cdir cache]] \
        -extra-setup [string cat {
        set ::oxf::dir [makeDirectory ox]
        file mkdir [file join $::oxf::dir e data] [file join $::oxf::dir e cache]
        tacky_client e -host example.org -port 5222 -username bob -password pass -resource laptop \
            -owner ::oxf::owner -data-dir [file join $::oxf::dir e data] -cache-dir [file join $::oxf::dir e cache]
        foreach cl {c e} {
            $cl conn configure -bound-jid [::oxf::full $cl]
        }
        ::oxf::reset
        set ::_emitted {}
        } "\n" $setup] -extra-cleanup {
        catch {e destroy}
        removeDirectory ox
        # Client c's files go with the test: the next starts empty.
        set cdir [file join [::tcltest::temporaryDirectory] ox-c]
        catch {file delete -force -- $cdir}
        file mkdir [file join $cdir data] [file join $cdir cache]
    }
}
