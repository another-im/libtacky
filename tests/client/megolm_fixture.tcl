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
    # A members-only, non-anonymous room both accounts may be members of,
    # and one that is semi-anonymous.
    variable ROOM orchard@rooms.capulet.lit
    variable LOBBY lobby@rooms.capulet.lit
    variable PRIVATE {http://jabber.org/protocol/muc muc_membersonly muc_nonanonymous
        muc_persistent urn:xmpp:occupant-id:0}
    variable OPEN {http://jabber.org/protocol/muc muc_open muc_semianonymous muc_persistent}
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
    # The claim services beside the servers (megolm-0 §4.1), played by
    # listedIq. Listed: domain -> the JIDs its server's disco#items names
    # (beside its upload service), in that order; Services: JID -> its
    # features (one not here does not exist). Record: {service bare} ->
    # {device.keyid ...} it handed out; Notices 0: its <claimed/> messages
    # are lost; ListedLog: {service client stanza} of every iq it got;
    # DomainClaim: domains whose own disco#info has the feature (the
    # accounts' not); Mute: JIDs that answer nothing; Refuse: services that
    # refuse the <claimed device/> question; Retracts: how a retraction
    # from a pool node is answered: ok, refuse, or hold (kept in
    # HeldRetracts until releaseRetracts).
    # RoomsAway 1: the rooms' service is not there (after a server restart).
    set ::mgx::RoomsAway 0
    set ::mgx::Listed [dict create]
    set ::mgx::Services [dict create]
    set ::mgx::Record [dict create]
    set ::mgx::Notices 1
    set ::mgx::ListedLog {}
    set ::mgx::DomainClaim {}
    set ::mgx::Mute {}
    set ::mgx::Refuse {}
    set ::mgx::Retracts ok
    set ::mgx::HeldRetracts {}
    set ::mgx::Carbons 1
    set ::mgx::Handled {}
    array unset ::mgx::Blobs
    array set ::mgx::Blobs {}
    set ::mgx::NextBlob 0
    # room -> {members {bareJid affiliation} occupants {client nick} log {stanza ...}}
    set ::mgx::Rooms [dict create]
    set ::mgx::StanzaSeq 0
    set ::mgx::HoldAdmin 0
    set ::mgx::HeldAdmin {}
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
                    presence { ::mgx::presence $cl $s }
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
        if {$to in $::mgx::Mute} return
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
    if {[string match *@rooms.capulet.lit $to] || $to eq "rooms.capulet.lit"} {
        ::mgx::roomIq $cl $s $q $to $ns
        return
    }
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
    if {$to in $::mgx::Mute} return
    if {[dict exists $::mgx::Services $to]} {
        ::mgx::listedIq $cl $s $q $to $ns
        return
    }
    set target [expr {$to in [list "" $domain] ? $me : $to}]
    if {$to in $::mgx::DomainClaim && $ns eq "http://jabber.org/protocol/disco#info"} {
        answer $cl $s result [j query -ns $ns { j feature -var $::mgx::NS#claim }]
        return
    }
    switch -- $ns {
        http://jabber.org/protocol/disco#info {
            if {$target eq $me} {
                answer $cl $s result [j query -ns $ns {
                    j identity -category pubsub -type pep
                    j identity -category account -type registered
                    j feature -var http://jabber.org/protocol/pubsub#publish-options
                    j feature -var http://jabber.org/protocol/pubsub#config-node-max
                    if {$::mgx::ClaimService} { j feature -var $::mgx::NS#claim }
                }]
            } else {
                answer $cl $s result [j query -ns $ns]
            }
        }
        http://jabber.org/protocol/disco#items {
            answer $cl $s result [j query -ns $ns {
                j item -jid upload.$domain
                foreach jid [dict getdef $::mgx::Listed [expr {$to eq "" ? $domain : $to}] {}] { j item -jid $jid }
            }]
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
                if {$node eq "$::mgx::NS#otk" && $::mgx::Retracts ne "ok"} {
                    if {$::mgx::Retracts eq "refuse"} {
                        refuse $cl $s internal-server-error
                    } else {
                        lappend ::mgx::HeldRetracts [list $cl $s]
                    }
                    return
                }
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

# A claim service that is a listed entity and no server (megolm-0 §4.1): it
# reads the pool, never retracts, hands an item out once and says so.
proc ::mgx::listedIq {cl s q svc ns} {
    lappend ::mgx::ListedLog [list $svc $cl $s]
    if {$ns eq "http://jabber.org/protocol/disco#info"} {
        answer $cl $s result [j query -ns $ns {
            foreach f [dict get $::mgx::Services $svc] { j feature -var $f }
        }]
        return
    }
    if {$ns ne $::mgx::NS || "$::mgx::NS#claim" ni [dict get $::mgx::Services $svc]} {
        refuse $cl $s service-unavailable
        return
    }
    if {[dict get $q tag] eq "claimed"} {
        if {$svc in $::mgx::Refuse} { refuse $cl $s service-unavailable; return }
        set dev [xsearch $q -get @device]
        # The question makes the record when there is none: everything then
        # in the pool counts as handed out.
        if {![dict exists $::mgx::Record [list $svc [bare $cl]]]} {
            dict set ::mgx::Record [list $svc [bare $cl]] [pool [bare $cl]]
        }
        answer $cl $s result [j claimed -ns $ns {
            foreach id [dict getdef $::mgx::Record [list $svc [bare $cl]] {}] {
                if {[string match $dev.* $id] && $id in [pool [bare $cl]]} {
                    j key -id signed_curve25519:[string range $id [string length $dev.] end]
                }
            }
        }]
        return
    }
    set bare [xsearch $q -get @jid]
    set dev [xsearch $q key -get @device]
    answer $cl $s result [j claim -ns $ns { j #as-is [listedClaim $svc $bare $dev] }]
}

# The service's claim of one key: the <key/> it answers. No record of the
# account: everything in the pool counts as handed out.
proc ::mgx::listedClaim {svc bare dev} {
    set rk [list $svc $bare]
    set hit ""
    set gone {}
    if {![dict exists $::mgx::Record $rk]} {
        dict set ::mgx::Record $rk [pool $bare]
        set gone [pool $bare]
    } else {
        foreach id [pool $bare] {
            if {[string match $dev.* $id] && $id ni [dict get $::mgx::Record $rk]} { set hit $id; break }
        }
        if {$hit ne ""} {
            dict set ::mgx::Record $rk [concat [dict get $::mgx::Record $rk] [list $hit]]
            set gone [list $hit]
        }
    }
    if {$hit ne ""} {
        set kn [xsearch [dict get $::mgx::Pep $bare $::mgx::NS#otk $hit] key -get node]
        set out [j key -device $dev -id [xsearch $kn -get @id] -fallback 0 -body [xsearch $kn -get body]]
    } else {
        set item [dict get $::mgx::Pep $bare $::mgx::NS $dev]
        set fb [M jparse [xsearch $item device fallback -get body]]
        set id [lindex [M jkeys $fb] 0]
        set out [j key -device $dev -id $id -fallback 1 -body [M jtext [M jget $fb $id]]]
    }
    if {$::mgx::Notices && [llength $gone]} { claimedNotice $svc $bare $gone }
    return $out
}

proc ::mgx::claimedNotice {from bare ids {type ""}} {
    foreach cl [clientsOf $bare] { $cl conn feed [claimedStanza $from $bare $ids $type] }
}
proc ::mgx::claimedStanza {from bare ids {type ""}} {
    j message -from $from -to $bare {*}[expr {$type ne "" ? [list -type $type] : {}}] {
        j claimed -ns $::mgx::NS {
            foreach id $ids {
                set dot [string first . $id]
                j key -device [string range $id 0 $dot-1] -id signed_curve25519:[string range $id $dot+1 end]
            }
        }
        j no-store -ns urn:xmpp:hints
    }
}
# The ids of an account's pool items (of one device with DEV).
proc ::mgx::pool {bare {dev ""}} {
    lmap id [dict keys [dict getdef [dict getdef $::mgx::Pep $bare {}] $::mgx::NS#otk {}]] {
        if {$dev ne "" && ![string match $dev.* $id]} continue
        set id
    }
}
# SVC exists with the claim feature and DOMAIN's server lists it.
proc ::mgx::list_service {domain svc {features ""}} {
    dict set ::mgx::Services $svc [expr {$features eq "" ? "$::mgx::NS#claim" : $features}]
    dict lappend ::mgx::Listed $domain $svc
}
# The ids of the pool items CL published, and of those it retracted.
proc ::mgx::published {cl} {
    lmap s [wrote $cl pubsub] {
        if {[xsearch $s pubsub publish -get @node] ne "$::mgx::NS#otk"} continue
        xsearch $s pubsub publish item -get @id
    }
}
proc ::mgx::retracted {cl} {
    lmap s [wrote $cl pubsub] {
        if {[xsearch $s pubsub retract -get @node] ne "$::mgx::NS#otk"} continue
        xsearch $s pubsub retract item -get @id
    }
}
# The pool retractions held (Retracts hold) done and answered now.
proc ::mgx::releaseRetracts {} {
    set ::mgx::Retracts ok
    set held $::mgx::HeldRetracts
    set ::mgx::HeldRetracts {}
    foreach h $held { iq {*}$h }
    pump
}
# CL's link lost and a new session made by the reconnect loop, which says
# <Interrupted> and never <Disconnect>.
proc ::mgx::relink {cl} {
    $cl conn fire_interrupted "link lost"
    pump
    $cl conn fire_ready 0
    pump
}
# CL's stream ended and up again, a new session.
proc ::mgx::reconnect {cl} {
    down $cl
    $cl conn fire_disconnect "gone"
    pump
    up $cl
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
    if {[string match *@rooms.capulet.lit $to]} {
        ::mgx::roomMessage $cl $s $to
        return
    }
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

# BACKEND the backend's transfer options: the host backend, or the browser
# worker's shape ({-transfer memory -transfer-sealed 1}); the fixture plays
# the host for either (::mgx::transfers).
proc ::mgx::makeEnv {{setup {}} {backend {-transfer host}}} {
    tacky_env -mock conn -capture-emit 1 -backend-args $backend \
        -backend-client {-host capulet.lit -port 5222 -username juliet -password pass -resource balcony \
            -owner ::mgx::owner} \
        -extra-setup [string cat {
        [c cget -owner] setting set -key olm_enabled -value 1
        set ::mgx::dir [makeDirectory megolm]
        foreach cl {d e} { file mkdir [file join $::mgx::dir $cl data] [file join $::mgx::dir $cl cache] }
        tacky_client e -host capulet.lit -port 5222 -username juliet -password pass -resource tomb \
            -owner ::mgx::owner -data-dir [file join $::mgx::dir e data] -cache-dir [file join $::mgx::dir e cache]
        tacky_client d -host montague.lit -port 5222 -username romeo -password pass -resource garden \
            -owner ::mgx::owner -data-dir [file join $::mgx::dir d data] -cache-dir [file join $::mgx::dir d cache]
        foreach cl {c e d} {
            $cl conn configure -bound-jid [::mgx::full $cl]
            $cl matrix OnSetting olm_enabled 1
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
        catch {[c cget -owner] setting set -key olm_enabled -value ""}
        removeDirectory megolm
    }
}

# ---- rooms ---------------------------------------------------------------------------

proc ::mgx::room {jid members {features ""}} {
    dict set ::mgx::Rooms $jid [dict create members $members occupants {} log {} \
        features [expr {$features eq "" ? $::mgx::PRIVATE : $features}]]
}

proc ::mgx::roomIq {cl s q to ns} {
    if {$::mgx::RoomsAway} { refuse $cl $s remote-server-not-found; return }
    if {$to eq "rooms.capulet.lit"} {
        if {$ns eq "http://jabber.org/protocol/disco#info"} {
            answer $cl $s result [j query -ns $ns { j identity -category conference -type text }]
        } else {
            answer $cl $s result
        }
        return
    }
    if {![dict exists $::mgx::Rooms $to]} { refuse $cl $s item-not-found; return }
    set r [dict get $::mgx::Rooms $to]
    switch -- $ns {
        http://jabber.org/protocol/disco#info {
            answer $cl $s result [j query -ns $ns {
                j identity -category conference -type text -name Orchard
                foreach f [dict get $r features] { j feature -var $f }
            }]
        }
        http://jabber.org/protocol/muc#admin {
            # ::mgx::HoldAdmin 1: the lists are not answered until
            # ::mgx::releaseAdmin (a room slow to say who its members are).
            if {$::mgx::HoldAdmin} {
                lappend ::mgx::HeldAdmin [list $cl $s $q $to $ns]
                return
            }
            set want [xsearch $q item -get @affiliation]
            answer $cl $s result [j query -ns $ns {
                dict for {jid affil} [dict get $r members] {
                    if {$affil eq $want} { j item -affiliation $affil -jid $jid }
                }
            }]
        }
        default { answer $cl $s result }
    }
}

# The member-list iqs held under ::mgx::HoldAdmin answered now.
proc ::mgx::releaseAdmin {} {
    set ::mgx::HoldAdmin 0
    set held $::mgx::HeldAdmin
    set ::mgx::HeldAdmin {}
    foreach h $held { roomIq {*}$h }
}

proc ::mgx::occPresence {room nick real affil {self 0} {type ""}} {
    set attrs [list -from $room/$nick]
    if {$type ne ""} { lappend attrs -type $type }
    set nonanon [expr {"muc_nonanonymous" in [dict get $::mgx::Rooms $room features]}]
    j presence {*}$attrs {
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-$nick
        j x -ns http://jabber.org/protocol/muc#user {
            if {$nonanon || $self} {
                j item -role [expr {$type eq "" ? "participant" : "none"}] -affiliation $affil -jid $real
            } else {
                j item -role [expr {$type eq "" ? "participant" : "none"}] -affiliation $affil
            }
            if {$self} { j status -code 110 }
            if {$self && $nonanon} { j status -code 100 }
        }
    }
}

# A presence to a room: a join (the occupants, then ours) or a leave.
proc ::mgx::presence {cl s} {
    set to [xsearch $s -get @to]
    set room [lindex [split $to /] 0]
    if {$::mgx::RoomsAway} {
        if {[xsearch $s -get @type] ne "unavailable"} {
            $cl conn feed [j presence -type error -from $to -id [xsearch $s -get @id] {
                j error -type cancel { j remote-server-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        }
        return
    }
    if {![dict exists $::mgx::Rooms $room]} return
    set nick [lindex [split $to /] 1]
    set r [dict get $::mgx::Rooms $room]
    set affil [dict getdef [dict get $r members] [bare $cl] none]
    if {[xsearch $s -get @type] eq "unavailable"} {
        dict unset ::mgx::Rooms $room occupants $cl
        $cl conn feed [occPresence $room $nick [full $cl] $affil 1 unavailable]
        dict for {o on} [dict get $::mgx::Rooms $room occupants] {
            $o conn feed [occPresence $room $nick [full $cl] $affil 0 unavailable]
        }
        return
    }
    if {[dict exists $r occupants $cl]} return
    dict for {o on} [dict get $r occupants] {
        $cl conn feed [occPresence $room $on [full $o] [dict getdef [dict get $r members] [bare $o] none]]
        $o conn feed [occPresence $room $nick [full $cl] $affil]
    }
    dict set ::mgx::Rooms $room occupants $cl $nick
    $cl conn feed [occPresence $room $nick [full $cl] $affil 1]
    $cl conn feed [j message -from $room -to [full $cl] -type groupchat { j subject }]
}

# A groupchat to a room: reflected to every occupant from the sender's
# nick with a stanza-id, and kept in the room's log.
proc ::mgx::roomMessage {cl s room} {
    if {![dict exists $::mgx::Rooms $room occupants $cl]} return
    set nick [dict get $::mgx::Rooms $room occupants $cl]
    set kids [dict get $s children]
    lappend kids [j stanza-id -ns urn:xmpp:sid:0 -id srv[incr ::mgx::StanzaSeq] -by $room]
    lappend kids [j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-$nick]
    set out [dict replace $s children $kids attrs [dict merge [dict get $s attrs] [dict create from $room/$nick]]]
    dict set ::mgx::Rooms $room log [concat [dict get $::mgx::Rooms $room log] [list $out]]
    dict for {o on} [dict get $::mgx::Rooms $room occupants] {
        $o conn feed [dict replace $out attrs [dict merge [dict get $out attrs] [dict create to [full $o]]]]
    }
}

# CL joins ROOM as its localpart.
proc ::mgx::join {cl room} {
    $cl muc join -jid $room -nick [lindex [split [bare $cl] @] 0]-$cl
    pump
}

# BARE gets AFFIL in ROOM ("none" removes it): the room tells its
# occupants (XEP-0045 §9), and one removed is put out.
proc ::mgx::affiliate {room bare affil} {
    if {$affil eq "none"} {
        dict unset ::mgx::Rooms $room members $bare
    } else {
        dict set ::mgx::Rooms $room members $bare $affil
    }
    dict for {o on} [dict get $::mgx::Rooms $room occupants] {
        if {[bare $o] eq $bare && $affil eq "none"} {
            dict unset ::mgx::Rooms $room occupants $o
            $o conn feed [j presence -from $room/$on -to [full $o] -type unavailable {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -role none -affiliation none -jid [full $o]
                    j status -code 110
                    j status -code 321
                }
            }]
            dict for {p pn} [dict get $::mgx::Rooms $room occupants] {
                $p conn feed [j presence -from $room/$on -to [full $p] -type unavailable {
                    j x -ns http://jabber.org/protocol/muc#user {
                        j item -role none -affiliation none -jid [full $o]
                        j status -code 321
                    }
                }]
            }
        }
    }
    dict for {o on} [dict get $::mgx::Rooms $room occupants] {
        $o conn feed [j message -from $room -to [full $o] {
            j x -ns http://jabber.org/protocol/muc#user { j item -affiliation $affil -jid $bare }
        }]
    }
    pump
}

# The room's log fed to CL as its backlog would be.
proc ::mgx::backlog {cl room} {
    foreach s [dict get $::mgx::Rooms $room log] {
        $cl conn feed [dict replace $s attrs [dict merge [dict get $s attrs] [dict create to [full $cl]]]]
    }
    pump
}

proc ::mgx::mkfile {name bytes} {
    set path [file join $::mgx::dir $name]
    set f [open $path wb]; puts -nonewline $f $bytes; close $f
    return $path
}
# CL's download of URL read back: its bytes, or the words it failed with.
proc ::mgx::fetchBytes {cl url} {
    set ::mgx::got NONE
    set ::mgx::why ""
    $cl file download -url $url -auto 0 -from "" -command {set ::mgx::got} -onerror {set ::mgx::why}
    pump
    if {$::mgx::got eq "NONE"} { return "failed: $::mgx::why" }
    $cl file read -url $url
}
