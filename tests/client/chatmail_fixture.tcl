# The fixture of the chatmail suites (test_chatmail*.tcl): two
# accounts on mock connections -- ann@example.net (client c) and
# bob@example.org (client e), each its domain's user -- and this file
# playing both servers (PEP, disco, the upload service) and both domains'
# Delta Chat gateways (delta.example.net, delta.example.org) as couriers of
# https://ns.another.im/mail/0 (docs/protocol/mail-0.md): a <mail/> c writes to a
# contact of delta.example.net is the mail the other gateway hands e, with
# the envelope, the sender's Autocrypt header from its PEP and the
# ciphertext or the cleartext MIME, and the other way round.
package provide tacky::chatmailfixture 0.1

package require tacky::testhelpers
package require tacky::crypto
package require tacky::openpgp
package require tacky::xmpp::chatmail

namespace eval ::mf {
    variable NS https://ns.another.im/mail/0
    variable Dev {
        c ann@example.net/phone
        e bob@example.org/laptop
    }
    variable Gw {example.net delta.example.net example.org delta.example.org}
}

proc ::mf::full {cl} { dict get $::mf::Dev $cl }
proc ::mf::bare {cl} { lindex [split [full $cl] /] 0 }
proc ::mf::domainOf {cl} { lindex [split [bare $cl] @] 1 }
proc ::mf::gwOf {cl} { dict get $::mf::Gw [domainOf $cl] }
proc ::mf::clientOfAddr {addr} {
    dict for {cl f} $::mf::Dev { if {[string match $addr/* $f]} { return $cl } }
    return ""
}
proc ::mf::esc {addr} { string map {@ \\40} $addr }
# The JID client CL writes to for the address ADDR.
proc ::mf::contact {cl addr} { return "[esc $addr]@[gwOf $cl]" }

proc ::mf::reset {} {
    # account -> node -> {id payload-node ...}
    set ::mf::Pep [dict create]
    set ::mf::Hints {}
    set ::mf::Mails {}
    set ::mf::Dropped {}
    set ::mf::Features 1
    set ::mf::Receipts 1
    set ::mf::Deaf {}
    set ::mf::OldMembers 0
    # The upload services' blobs (GET url -> bytes), the transfers answered.
    array unset ::mf::Blobs
    array set ::mf::Blobs {}
    # GET url -> the status its server answers instead.
    array unset ::mf::Status
    array set ::mf::Status {}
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
            if {[info exists ::mf::Status($url)]} {
                tacky file transfer_done -id $tok -status $::mf::Status($url) -error ""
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
    set domain [lindex [split [lindex [split $to /] 0] @] end]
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
    if {$domain eq [gwOf $cl]} {
        if {$ns eq "http://jabber.org/protocol/disco#info"} {
            answer $cl $s result [j query -ns http://jabber.org/protocol/disco#info {
                j identity -category gateway -type smtp -name "Delta Chat"
                if {$::mf::Features} { j feature -var $::mf::NS }
            }]
            return
        }
        if {$ns eq $::mf::NS} {
            lappend ::mf::Hints [list $cl $to $q]
            # A gateway that knows members by their address alone.
            if {$::mf::OldMembers && [llength [xsearch $q member addr]]} { refuse $cl $s bad-request; return }
            if {[dict get $q tag] eq "prefs" && $type eq "get"} {
                answer $cl $s result [j prefs -ns $::mf::NS -classic contacts -strangers true -mdn true]
                return
            }
            answer $cl $s result
            return
        }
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
                j item -jid [::mf::gwOf $cl]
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

# A message client CL wrote: a mail to a gateway's contact goes to the
# recipient's device through the other gateway.
proc ::mf::message {cl s} {
    set to [xsearch $s -get @to]
    set mail [xsearch $s mail -ns $::mf::NS -get node]
    if {$mail eq ""} { lappend ::mf::Dropped [list $cl $s]; return }
    lappend ::mf::Mails [list $cl $s]
    set from [bare $cl]
    set rcpts [xsearch $mail to -gather body]
    if {![llength $rcpts]} {
        set node [lindex [split $to @] 0]
        set rcpts [list [string map {\\40 @} $node]]
    }
    foreach addr $rcpts {
        set dest [clientOfAddr $addr]
        if {$dest eq "" || $dest in $::mf::Deaf} continue
        set msgid [xsearch $mail -get @id]
        set key [pubkeyOf $from]
        set out [j message -type chat -from [contact $dest $from] -to [bare $dest] -id $msgid {
            j mail -ns $::mf::NS -id $msgid -from $from -date [clock format [clock seconds] \
                    -format "%Y-%m-%dT%H:%M:%SZ" -timezone :UTC] -size 100 {
                foreach a $rcpts { j to -body $a }
                if {$key ne ""} {
                    j header -name Autocrypt -body [::tacky::xmpp::chatmail::autocrypt header $from $key]
                }
                foreach h [xsearch $mail header -gather node] {
                    j header -name [xsearch $h -get @name] -body [xsearch $h -get body]
                }
                j auth -spf pass -dkim pass -domain [lindex [split $from @] 1]
                set enc [xsearch $mail encrypted -get node]
                if {$enc ne "" && [xsearch $enc -get @url] ne ""} {
                    # The gateway hands the device's url on as is: both
                    # upload services' blobs are this fixture's.
                    j encrypted -url [xsearch $enc -get @url] -size [xsearch $enc -get @size]
                } elseif {$enc ne ""} {
                    j encrypted -body [xsearch $enc -get body]
                }
            }
            if {[xsearch $mail encrypted -get node] ne ""} {
                j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0 -name OpenPGP
                j body -body "Encrypted message from Delta Chat"
            } else {
                set mime [xsearch $mail mime -get body]
                set text [xsearch $s body -get body]
                if {$text eq ""} { set text "(mail)" }
                # No <mime/>: the gateway makes the mail of the plain XMPP
                # form, fetching its files; the other side gets them as
                # the gateway's own upload (here: the same url).
                foreach u [xsearch $s x -ns jabber:x:oob url -gather body] {
                    j x -ns jabber:x:oob { j url -body $u }
                }
                if {$mime ne ""} {
                    set e [::tacky::xmpp::chatmail::mime parse [binary decode base64 $mime]]
                    foreach l [::tacky::xmpp::chatmail::mime leaves $e] {
                        if {[dict get $l type] eq "text/plain"} { set text [::tacky::xmpp::chatmail::mime text $l]; break }
                    }
                }
                j body -body $text
            }
            j origin-id -ns urn:xmpp:sid:0 -id $msgid
        }]
        $dest conn feed $out
    }
    if {$::mf::Receipts && [xsearch $s request -ns urn:xmpp:receipts -get node] ne ""} {
        $cl conn feed [j message -from $to -to [full $cl] -id r[clock microseconds] {
            j received -ns urn:xmpp:receipts -id [xsearch $s -get @id]
        }]
    }
}

# An invite's CODE as an app that knows no SecureJoin v3 wrote it: the
# exchange that begins with a request in the clear.
proc ::mf::classic {code} { string map {v=3& ""} $code }

# The mails client CL wrote, as stanzas.
proc ::mf::mails {cl} {
    set out {}
    foreach m $::mf::Mails { if {[lindex $m 0] eq $cl} { lappend out [lindex $m 1] } }
    return $out
}
proc ::mf::hints {cl tag} {
    set out {}
    foreach h $::mf::Hints {
        if {[lindex $h 0] eq $cl && [dict get [lindex $h 2] tag] eq $tag} { lappend out [lrange $h 1 2] }
    }
    return $out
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

# BACKEND the backend's transfer options: the host's, or the browser worker's
# shape ({-transfer memory -transfer-sealed 1}); `transfers` is the host's part
# of either.
proc ::mf::makeEnv {{setup {}} {backend {-transfer host}}} {
    set cdir [file join [::tcltest::temporaryDirectory] chatmail-c]
    file mkdir [file join $cdir data] [file join $cdir cache]
    tacky_env -mock conn -capture-emit 1 -backend-args $backend \
        -backend-client [list -host example.net -port 5222 -username ann -password pass -resource phone \
            -owner ::mf::owner -data-dir [file join $cdir data] -cache-dir [file join $cdir cache]] \
        -extra-setup [string cat {
        set ::mf::dir [makeDirectory chatmail]
        file mkdir [file join $::mf::dir e data] [file join $::mf::dir e cache]
        tacky_client e -host example.org -port 5222 -username bob -password pass -resource laptop \
            -owner ::mf::owner -data-dir [file join $::mf::dir e data] -cache-dir [file join $::mf::dir e cache]
        foreach cl {c e} {
            $cl conn configure -bound-jid [::mf::full $cl]
            $cl setting set -key chatmail_enabled -value 1
            $cl setting set -key messages_from_strangers -value 1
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

# A first word from FROM's address to client TO as an ordinary mailer would
# send it, which no device of ours composes any more (deltachat.tcl rule 2):
# the gateway hands TO the cleartext mail with the sender's Autocrypt header,
# and FROM's device hears of it as a message its user wrote elsewhere (a sent
# carbon). TO then knows FROM's key, and FROM has written to TO.
proc ::mf::firstWord {from to text} {
    set fromAddr [bare $from]
    set msgid Mr.first[clock microseconds]@[domainOf $from]
    set key [pubkeyOf $fromAddr]
    $to conn feed [j message -type chat -from [contact $to $fromAddr] -to [bare $to] -id $msgid {
        j mail -ns $::mf::NS -id $msgid -from $fromAddr -date [clock format [clock seconds] \
                -format "%Y-%m-%dT%H:%M:%SZ" -timezone :UTC] -size 100 {
            j to -body [bare $to]
            if {$key ne ""} {
                j header -name Autocrypt -body [::tacky::xmpp::chatmail::autocrypt header $fromAddr $key]
            }
            j auth -spf pass -dkim pass -domain [domainOf $from]
        }
        j body -body $text
        j origin-id -ns urn:xmpp:sid:0 -id $msgid
    }]
    $from conn feed [j message -from $fromAddr -to [full $from] -type chat {
        j sent -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j message -ns jabber:client -type chat -from $fromAddr/elsewhere \
                        -to [contact $from [bare $to]] -id $msgid {
                    j body -body $text
                    j origin-id -ns urn:xmpp:sid:0 -id $msgid
                }
            }
        }
    }]
    pump
}
