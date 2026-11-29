# The fixture of the OX suite (test_ox374.tcl): two accounts on mock
# connections -- ann@example.net (client c) and bob@example.org (client e),
# each its domain's user -- and this file playing both servers (PEP, disco,
# the upload service); a message either writes is kept in ::mf::Dropped for
# the test to hand on. The OpenPGP is tacky::crypto::openpgp's (the binding
# when built, else openpgp_standin.tcl).
package provide tacky::mailfixture 0.1

package require tacky::testhelpers
package require tacky::crypto
package require tacky::openpgpstandin

namespace eval ::mf {
    variable Dev {
        c ann@example.net/phone
        e bob@example.org/laptop
    }
}

proc ::mf::full {cl} { dict get $::mf::Dev $cl }
proc ::mf::bare {cl} { lindex [split [full $cl] /] 0 }
proc ::mf::domainOf {cl} { lindex [split [bare $cl] @] 1 }
proc ::mf::reset {} {
    # account -> node -> {id payload-node ...}
    set ::mf::Pep [dict create]
    set ::mf::Dropped {}
    # The upload services' blobs (GET url -> bytes), the transfers answered.
    array unset ::mf::Blobs
    array set ::mf::Blobs {}
    set ::mf::Handled {}
    set ::mf::NextBlob 0
}

proc ::mf::answer {cl iq type {payload ""}} {
    set from [xsearch $iq -get @to]
    set st [j iq -type $type -id [xsearch $iq -get @id] -to [full $cl] {
        if {$payload ne ""} { j #as-is $payload }
    }]
    if {$from ne ""} { dict set st attrs from $from }
    $cl conn feed $st
}
proc ::mf::refuse {cl iq cond} {
    answer $cl $iq error [j error -type cancel { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }]
}

proc ::mf::pump {{rounds 60}} {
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
                    iq { ::mf::iq $cl $s }
                    message { ::mf::message $cl $s }
                }
            }
        }
        update
        if {[::mf::transfers]} { set moved 1 }
    }
}

# The host's transfers (-transfer host): a PUT lands its bytes under the
# slot's GET url, a GET of a blob writes it to the transfer's file.
proc ::mf::transfers {} {
    set moved 0
    foreach e $::_emitted {
        if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Transfer>"} continue
        set d [lrange $e 2 end]
        set tok [dict get $d -id]
        if {$tok in $::mf::Handled} continue
        lappend ::mf::Handled $tok
        set moved 1
        if {[dict get $d -method] eq "PUT"} {
            set f [open [dict get $d -path] rb]; set bytes [read $f]; close $f
            set ::mf::Blobs([string map {/put/ /get/} [dict get $d -url]]) $bytes
            tacky file transfer_done -id $tok -status 201 -error ""
        } else {
            set url [dict get $d -url]
            set max [dict getdef $d -max_bytes 0]
            if {[info exists ::mf::Blobs($url)] && $max > 0 && [string length $::mf::Blobs($url)] > $max} {
                tacky file transfer_done -id $tok -status 0 -error "too large"
                continue
            }
            if {![info exists ::mf::Blobs($url)]} {
                tacky file transfer_done -id $tok -status 404 -error ""
                continue
            }
            set f [open [dict get $d -path] wb]; puts -nonewline $f $::mf::Blobs($url); close $f
            tacky file transfer_done -id $tok -status 200 -error ""
        }
    }
    return $moved
}

proc ::mf::iq {cl s} {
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
                set n [incr ::mf::NextBlob]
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
        ::mf::server $cl $s $q $ns
        return
    }
    # A contact's PEP (another account's): what it published.
    if {$ns eq "http://jabber.org/protocol/pubsub" && [string first @ $to] > 0} {
        ::mf::pepGet $cl $s $q [lindex [split $to /] 0]
        return
    }
    refuse $cl $s service-unavailable
}

proc ::mf::server {cl s q ns} {
    switch -- $ns {
        http://jabber.org/protocol/disco#items {
            answer $cl $s result [j query -ns http://jabber.org/protocol/disco#items {
                j item -jid upload.[::mf::domainOf $cl]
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
            set pub [xsearch $q publish -get node]
            if {$pub ne ""} {
                set node [xsearch $pub -get @node]
                set item [xsearch $pub item -get node]
                dict set ::mf::Pep [bare $cl] $node [list [xsearch $item -get @id] $item]
                answer $cl $s result
                return
            }
            ::mf::pepGet $cl $s $q [bare $cl]
        }
        default { answer $cl $s result }
    }
}

proc ::mf::pepGet {cl s q owner} {
    set node [xsearch $q items -get @node]
    if {$node eq "" || ![dict exists $::mf::Pep $owner $node]} {
        refuse $cl $s item-not-found
        return
    }
    lassign [dict get $::mf::Pep $owner $node] id item
    answer $cl $s result [j pubsub -ns http://jabber.org/protocol/pubsub {
        j items -node $node { j #as-is $item }
    }]
}

# The public key ACCOUNT published (XEP-0373), "" for none.
proc ::mf::pubkeyOf {account} {
    if {![dict exists $::mf::Pep $account urn:xmpp:openpgp:0:public-keys]} { return "" }
    set list [lindex [dict get $::mf::Pep $account urn:xmpp:openpgp:0:public-keys] 1]
    set fpr [xsearch $list public-keys-list pubkey-metadata -get @v4-fingerprint]
    if {![dict exists $::mf::Pep $account urn:xmpp:openpgp:0:public-keys:$fpr]} { return "" }
    set item [lindex [dict get $::mf::Pep $account urn:xmpp:openpgp:0:public-keys:$fpr] 1]
    binary decode base64 [xsearch $item pubkey data -get body]
}

# A message client CL wrote: kept for the test.
proc ::mf::message {cl s} {
    lappend ::mf::Dropped [list $cl $s]
}

proc ::mf::rows {cl chat} {
    set out {}
    foreach r [$cl message messagestore get latest $chat 50] { lappend out $r }
    return $out
}

proc ::mf::events {module event} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq $module && [lindex $e 1] eq $event} { lappend out [lrange $e 2 end] }
    }
    return $out
}

proc ::mf::up {{clients {c e}}} {
    foreach cl $clients {
        $cl conn fire_ready 0
    }
    pump
}

# Both accounts with a key, published.
proc ::mf::keys {} {
    foreach cl {c e} {
        set ::mf::got($cl) ""
        $cl ox ensure [list set ::mf::got($cl)] [list set ::mf::err($cl)]
    }
    pump
}

proc ::mf::owner {args} { [info object namespace ::tacky]::backend {*}$args }

proc ::mf::makeEnv {{setup {}}} {
    set cdir [file join [::tcltest::temporaryDirectory] chatmail-c]
    file mkdir [file join $cdir data] [file join $cdir cache]
    tacky_env -mock conn -capture-emit 1 -backend-args {-transfer host} \
        -backend-client [list -host example.net -port 5222 -username ann -password pass -resource phone \
            -owner ::mf::owner -data-dir [file join $cdir data] -cache-dir [file join $cdir cache]] \
        -extra-setup [string cat {
        set ::mf::dir [makeDirectory chatmail]
        file mkdir [file join $::mf::dir e data] [file join $::mf::dir e cache]
        tacky_client e -host example.org -port 5222 -username bob -password pass -resource laptop \
            -owner ::mf::owner -data-dir [file join $::mf::dir e data] -cache-dir [file join $::mf::dir e cache]
        foreach cl {c e} {
            $cl conn configure -bound-jid [::mf::full $cl]
        }
        ::mf::reset
        set ::_emitted {}
        } "\n" $setup] -extra-cleanup {
        catch {e destroy}
        removeDirectory chatmail
        # Client c's files go with the test: the next starts empty.
        set cdir [file join [::tcltest::temporaryDirectory] chatmail-c]
        catch {file delete -force -- $cdir}
        file mkdir [file join $cdir data] [file join $cdir cache]
    }
}
