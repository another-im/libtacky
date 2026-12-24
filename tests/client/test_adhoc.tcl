# Tests for tacky_adhoc: XEP-0050 from the client's side, shaped after a
# gateway's register command.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set adhoc_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res]

set gw sip.test.example.com
set ns_cmd http://jabber.org/protocol/commands

test adhoc-list-reads-the-commands-node {list asks disco#items under the commands node and returns node/name pairs} \
    {*}$adhoc_common \
    -body {
        set ::cmds ""
        c.conn clear
        c adhoc list -jid $gw -command {apply {{l} { set ::cmds $l }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $gw {
            j query -ns http://jabber.org/protocol/disco#items -node $ns_cmd {
                j item -jid $gw -node register -name "Link an account (QR code)"
                j item -jid $gw -node unregister -name "Unlink the account"
            }
        }]
        update idletasks
        list [xsearch $iq -get @to] [xsearch $iq query -get @node] \
            [lmap c_ $::cmds {list [dict get $c_ node] [dict get $c_ name]}]
    } -result {sip.test.example.com http://jabber.org/protocol/commands {{register {Link an account (QR code)}} {unregister {Unlink the account}}}}

test adhoc-execute-first-stage {execute sends the bare command and reads a form stage back} \
    {*}$adhoc_common \
    -body {
        set ::stage ""
        c.conn clear
        c adhoc execute -jid $gw -node register -command {apply {{s} { set ::stage $s }}}
        set iq [lindex [c.conn get_written] end]
        set sent [list [xsearch $iq -get @type] [xsearch $iq command -get @node] \
            [xsearch $iq command -get @action] [llength [xsearch $iq command x]]]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $gw {
            j command -ns $ns_cmd -node register -sessionid gw1 -status executing {
                j actions -execute next { j next }
                j x -ns jabber:x:data -type form {
                    j title -body "Passphrase"
                    j field -var passphrase -type text-private -label "Passphrase" { j required }
                }
            }
        }]
        update idletasks
        list $sent [dict get $::stage status] [dict get $::stage sessionid] [dict get $::stage actions] \
            [dict get $::stage default] [lmap f [dict get $::stage form fields] {dict get $f var}]
    } -result {{set register {} 0} executing gw1 next next passphrase}

test adhoc-execute-answers-with-session-and-values {the next stage carries the session id, the action and the filled form} \
    {*}$adhoc_common \
    -body {
        set form [::tacky::forms::parse [j x -ns jabber:x:data -type form {
            j field -var passphrase -type text-private -label "Passphrase"
        }]]
        c.conn clear
        c adhoc execute -jid $gw -node register -sessionid gw1 -action next -form $form \
            -values {passphrase secret} -command {}
        set iq [lindex [c.conn get_written] end]
        list [xsearch $iq command -get @sessionid] [xsearch $iq command -get @action] \
            [xsearch $iq command x -get @type] [xsearch $iq command x field -get @var] \
            [xsearch $iq command x field value -get body]
    } -result {gw1 next submit passphrase secret}

test adhoc-execute-values-without-a-form {values alone become a submit form} \
    {*}$adhoc_common \
    -body {
        c.conn clear
        c adhoc execute -jid $gw -node register -sessionid gw1 -action complete -values {password pw} -command {}
        set iq [lindex [c.conn get_written] end]
        list [xsearch $iq command x -get @type] [xsearch $iq command x field -get @var]
    } -result {submit password}

test adhoc-stage-with-inline-image {a BOB image the form points at is decoded under media by field var} \
    {*}$adhoc_common \
    -body {
        set ::stage ""
        set png [binary encode base64 "\x89PNG-not-really"]
        set cid [::tacky::bob::cid "\x89PNG-not-really"]
        c.conn clear
        c adhoc execute -jid $gw -node register -sessionid gw1 -action next -command {apply {{s} { set ::stage $s }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $gw {
            j command -ns $ns_cmd -node register -sessionid gw1 -status executing {
                j actions -execute next { j next }
                j x -ns jabber:x:data -type form {
                    j title -body "Scan the code"
                    j field -type fixed -label "QR code" {
                        j value -body "Scan the code"
                        j media -ns urn:xmpp:media-element { j uri -type image/png -body cid:$cid }
                    }
                    j field -var url -type text-single -label "Login link" { j value -body https://example.com/login?token=x }
                }
                j data -ns urn:xmpp:bob -cid $cid -type image/png -max-age 60 -body $png
            }
        }]
        update idletasks
        set media [dict get $::stage media]
        set var [lindex [dict keys $media] 0]
        list [dict get $::stage form title] [dict get $media $var type] \
            [expr {[dict get $media $var data] eq $png}] \
            [lmap f [dict get $::stage form fields] {dict get $f var}]
    } -result {{Scan the code} image/png 1 {_fixed1 url}}

test adhoc-stage-completed-with-note {a completed stage has its note and no form} \
    {*}$adhoc_common \
    -body {
        set ::stage ""
        c.conn clear
        c adhoc execute -jid $gw -node register -sessionid gw1 -action complete -values {password pw} \
            -command {apply {{s} { set ::stage $s }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $gw {
            j command -ns $ns_cmd -node register -sessionid gw1 -status completed {
                j note -type info -body "Linked as Igor."
            }
        }]
        update idletasks
        list [dict get $::stage status] [dict get $::stage form] [dict get $::stage notes]
    } -result {completed {} {{type info text {Linked as Igor.} body {Linked as Igor.}}}}

test adhoc-cancel-sends-no-form {cancel carries the session and nothing else} \
    {*}$adhoc_common \
    -body {
        c.conn clear
        c adhoc execute -jid $gw -node register -sessionid gw1 -action cancel -values {x y} -command {}
        set iq [lindex [c.conn get_written] end]
        list [xsearch $iq command -get @action] [llength [xsearch $iq command x]]
    } -result {cancel 0}

test adhoc-error {a refused command reaches -onerror} \
    {*}$adhoc_common \
    -body {
        set ::err ""
        c.conn clear
        c adhoc execute -jid $gw -node nosuch -command {} -onerror {apply {{m} { set ::err $m }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from $gw {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update idletasks
        set ::err
    } -result {The command failed (item-not-found)}


# -- the audit of 2026-09-24 ------------------------------------------------------

test adhoc-list-carries-the-item-jid {each row names the item's own JID, the service's when the item has none} \
    {*}$adhoc_common \
    -body {
        set ::cmds ""
        c.conn clear
        c adhoc list -jid $gw -command {apply {{l} { set ::cmds $l }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $gw {
            j query -ns http://jabber.org/protocol/disco#items -node $ns_cmd {
                j item -jid $gw -node register -name "Link"
                j item -node lock -name "Lock"
                j item -jid SIP.Test.Example.com -node status -name "Status"
            }
        }]
        update idletasks
        lmap c_ $::cmds {list [dict get $c_ node] [dict get $c_ jid]}
    } -result {{register sip.test.example.com} {lock sip.test.example.com} {status SIP.Test.Example.com}}

test adhoc-list-leaves-out-another-entitys-commands {M2: a command reported under another entity's JID, or an invalid one, is suspicious and left out (XEP-0050 5)} \
    {*}$adhoc_common \
    -body {
        set ::cmds ""
        c.conn clear
        c adhoc list -jid $gw -command {apply {{l} { set ::cmds $l }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $gw {
            j query -ns http://jabber.org/protocol/disco#items -node $ns_cmd {
                j item -jid $gw -node register -name "Link"
                j item -jid admin.test.example.com -node reload -name "Reload"
                j item -jid user@test.example.com -node passwd -name "Password"
                j item -jid "bad@@jid" -node x -name "X"
            }
        }]
        update idletasks
        lmap c_ $::cmds {list [dict get $c_ node] [dict get $c_ jid]}
    } -result {{register sip.test.example.com}}

test adhoc-execute-goes-to-the-item-jid {execute is sent to the JID it is given, which is the row's} \
    {*}$adhoc_common \
    -body {
        c.conn clear
        c adhoc execute -jid admin.test.example.com -node reload -command {}
        xsearch [lindex [c.conn get_written] end] -get @to
    } -result admin.test.example.com

test adhoc-stage-without-actions-is-execute {an executing stage with no <actions> allows execute, and execute is the default (XEP-0050 3.4)} \
    {*}$adhoc_common \
    -body {
        set ::stage ""
        c.conn clear
        c adhoc execute -jid $gw -node unlock -command {apply {{s} { set ::stage $s }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $gw {
            j command -ns $ns_cmd -node unlock -sessionid gw2 -status executing {
                j x -ns jabber:x:data -type form {
                    j field -var passphrase -type text-private -label "Passphrase" { j required }
                }
            }
        }]
        update idletasks
        list [dict get $::stage status] [dict get $::stage actions] [dict get $::stage default]
    } -result {executing execute execute}

test adhoc-completed-stage-has-no-actions {a completed stage keeps actions empty: nothing is left to press} \
    {*}$adhoc_common \
    -body {
        set ::stage ""
        c.conn clear
        c adhoc execute -jid $gw -node lock -command {apply {{s} { set ::stage $s }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $gw {
            j command -ns $ns_cmd -node lock -sessionid gw3 -status completed {
                j note -type info -body "Locked."
            }
        }]
        update idletasks
        list [dict get $::stage actions] [dict get $::stage default] [lindex [dict get $::stage notes] 0 3]
    } -result {{} {} Locked.}

test adhoc-prev-sends-no-form {prev carries the session and the action only (XEP-0050 3.2)} \
    {*}$adhoc_common \
    -body {
        c.conn clear
        c adhoc execute -jid $gw -node register -sessionid gw1 -action prev -values {x y} -command {}
        set iq [lindex [c.conn get_written] end]
        list [xsearch $iq command -get @sessionid] [xsearch $iq command -get @action] [llength [xsearch $iq command x]]
    } -result {gw1 prev 0}

test adhoc-bob-data-beside-the-command {a <data/> that is the command's sibling in the iq (XEP-0231) is matched too} \
    {*}$adhoc_common \
    -body {
        set ::stage ""
        set png [binary encode base64 "PNG-BYTES"]
        set cid [::tacky::bob::cid PNG-BYTES]
        c.conn clear
        c adhoc execute -jid $gw -node register -sessionid gw1 -action next -command {apply {{s} { set ::stage $s }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $gw {
            j command -ns $ns_cmd -node register -sessionid gw1 -status executing {
                j actions -execute next { j next }
                j x -ns jabber:x:data -type form {
                    j field -var qr -type fixed -label "QR code" {
                        j media -ns urn:xmpp:media-element { j uri -type image/png -body cid:$cid }
                    }
                }
            }
            j data -ns urn:xmpp:bob -cid $cid -type image/png -body $png
        }]
        update idletasks
        list [dict get $::stage media qr type] [expr {[dict get $::stage media qr data] eq $png}]
    } -result {image/png 1}

test adhoc-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused command is an error <MethodError> naming the method and the account, never silence} \
    {*}$adhoc_common \
    -body {
        c.conn clear
        set ::got NONE
        set me [method_errors {
            c adhoc execute -jid $gw -node nosuch -command {apply {{r} { set ::got $r }}}
            set iq [lindex [c.conn get_written] end]
            c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from $gw {
                j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            update idletasks
        }]
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -message]
    } -result {NONE 1 adhoc execute {The command failed (item-not-found)}}

test adhoc-bob-data-not-its-cid-is-refused {a <data/> whose bytes do not hash to the cid it names is no media} \
    {*}$adhoc_common \
    -body {
        set ::stage ""
        set png [binary encode base64 "PNG-BYTES"]
        set cid [::tacky::bob::cid "OTHER-BYTES"]
        c.conn clear
        c adhoc execute -jid $gw -node register -sessionid gw1 -action next -command {apply {{s} { set ::stage $s }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $gw {
            j command -ns $ns_cmd -node register -sessionid gw1 -status executing {
                j actions -execute next { j next }
                j x -ns jabber:x:data -type form {
                    j field -var qr -type fixed -label "QR code" {
                        j media -ns urn:xmpp:media-element { j uri -type image/png -body cid:$cid }
                    }
                }
                j data -ns urn:xmpp:bob -cid $cid -type image/png -body $png
            }
        }]
        update idletasks
        dict get $::stage media
    } -result {}

test adhoc-media-with-an-https-uri-still-answers {a form whose media is an https: uri reaches the caller with that uri on the field and nothing inline} \
    {*}$adhoc_common \
    -body {
        set ::stage ""
        c.conn clear
        c adhoc execute -jid $gw -node register -command {apply {{s} { set ::stage $s }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $gw {
            j command -ns $ns_cmd -node register -sessionid gw4 -status executing {
                j actions -execute next { j next }
                j x -ns jabber:x:data -type form {
                    j field -var ocr -type text-single -label "Captcha" {
                        j media -ns urn:xmpp:media-element { j uri -type image/png -body https://example.org/ocr.png }
                    }
                }
            }
        }]
        update idletasks
        list [dict get $::stage status] [dict get [lindex [dict get $::stage form fields] 0] media uri] [dict get $::stage media]
    } -result {executing https://example.org/ocr.png {}}

test adhoc-error-names-the-command-condition {the stanza condition and the XEP-0050 one (4.4) are named beside the server's text, the XEP-0050 one last} \
    {*}$adhoc_common \
    -body {
        set ::err ""
        c.conn clear
        c adhoc execute -jid $gw -node register -sessionid stale -action next -command {} \
            -onerror {apply {{m} { set ::err $m }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from $gw {
            j error -type modify {
                j bad-request -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j bad-sessionid -ns $ns_cmd
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "That session is gone"
            }
        }]
        update idletasks
        set ::err
    } -result {That session is gone (bad-request) (bad-sessionid)}

test adhoc-error-command-condition-without-text {without text both conditions are named after our own words} \
    {*}$adhoc_common \
    -body {
        set ::err ""
        c.conn clear
        c adhoc execute -jid $gw -node register -sessionid stale -action next -command {} \
            -onerror {apply {{m} { set ::err $m }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from $gw {
            j error -type cancel {
                j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j session-expired -ns $ns_cmd
            }
        }]
        update idletasks
        set ::err
    } -result {The command failed (not-allowed) (session-expired)}

test adhoc-error-names-the-condition-beside-the-text {a stanza error with a text is the text and the condition after it, so a host need not know the server's words} \
    {*}$adhoc_common \
    -body {
        set ::err ""
        c.conn clear
        c adhoc execute -jid $gw -node register -command {} -onerror {apply {{m} { set ::err $m }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from $gw {
            j error -type cancel {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Not for you"
            }
        }]
        update idletasks
        set ::err
    } -result {Not for you (forbidden)}

test adhoc-a-refused-list-names-the-condition {what `list` is refused with says the condition with the server's text and without one; an error that names no condition is the text alone} \
    {*}$adhoc_common \
    -body {
        set out {}
        foreach {cond text} {
            item-not-found "Node does not exist"
            service-unavailable ""
            remote-server-timeout "No answer"
            "" "Go away"
        } {
            set ::err ""
            c.conn clear
            c adhoc list -jid $gw -command {} -onerror {apply {{m} { set ::err $m }}}
            set iq [lindex [c.conn get_written] end]
            c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from $gw {
                j error -type cancel {
                    if {$cond ne ""} { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                    if {$text ne ""} { j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text }
                }
            }]
            update idletasks
            lappend out $::err
        }
        join $out \n
    } -result {Node does not exist (item-not-found)
The service lists no commands (service-unavailable)
No answer (remote-server-timeout)
Go away}

# The discovery walk (search.tcl), answered so the search module knows
# $gw as a gateway and vjud as a directory.
proc adhoc_discover {} {
    set items ""
    foreach iq [c.conn get_written] {
        if {[xsearch $iq -get @to] eq "test.example.com" && [xsearch $iq query -ns http://jabber.org/protocol/disco#items] ne ""} {
            set items $iq
        }
    }
    c.conn feed [j iq -type result -id [xsearch $items -get @id] -from test.example.com {
        j query -ns http://jabber.org/protocol/disco#items {
            j item -jid vjud.test.example.com
            j item -jid $::gw -name Telephone
        }
    }]
    update idletasks
    foreach {ij category type_} [list vjud.test.example.com directory user $::gw gateway sip] {
        foreach iq [c.conn get_written] {
            if {[xsearch $iq -get @to] ne $ij || [xsearch $iq query -ns http://jabber.org/protocol/disco#info] eq ""} continue
            c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $ij {
                j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category $category -type $type_ -name $ij
                    j feature -var http://jabber.org/protocol/commands
                }
            }]
        }
        update idletasks
    }
}

# Run $node on $service to a completed stage; the roster iqs and presences
# written meanwhile, as {tag jid}.
proc adhoc_complete {service node} {
    c.conn clear
    c adhoc execute -jid $service -node $node -sessionid s1 -action complete -values {passphrase pw} -command {}
    set iq [lindex [c.conn get_written] end]
    c.conn clear
    c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $service {
        j command -ns $::ns_cmd -node $node -sessionid s1 -status completed {
            j note -type info -body "Done."
        }
    }]
    update idletasks
    set out {}
    foreach st [c.conn get_written] {
        switch -- [dict get $st tag] {
            iq { foreach it [xsearch $st query -ns jabber:iq:roster item] { lappend out [list roster [xsearch $it -get @jid] [xsearch $it -get @name]] } }
            presence { lappend out [list [xsearch $st -get @type] [xsearch $st -get @to]] }
        }
    }
    return $out
}

test adhoc-gateway-register-completed-adds-the-gateway-to-the-roster {a completed `register` on a discovered gateway adds it to the roster and asks for its presence (XEP-0100 4.1)} \
    {*}$adhoc_common \
    -body {
        adhoc_discover
        adhoc_complete $gw register
    } -result {{roster sip.test.example.com sip.test.example.com} {subscribe sip.test.example.com}}

test adhoc-register-elsewhere-touches-no-roster {the same command completed on a directory, or another node on the gateway, adds nothing} \
    {*}$adhoc_common \
    -body {
        adhoc_discover
        list [adhoc_complete vjud.test.example.com register] [adhoc_complete $gw unlock]
    } -result {{} {}}

# A completed `register` on $jid, which answers disco#info as a gateway when
# asked; the roster iqs and presences written, as adhoc_complete's.
proc adhoc_complete_claiming_gateway {jid} {
    set out [adhoc_complete $jid register]
    foreach iq [c.conn get_written] {
        if {[xsearch $iq -get @to] ne $jid || [xsearch $iq query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $jid {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category gateway -type legacy
            }
        }]
    }
    update idletasks
    foreach st [c.conn get_written] {
        switch -- [dict get $st tag] {
            iq { foreach it [xsearch $st query -ns jabber:iq:roster item] { lappend out [list roster [xsearch $it -get @jid]] } }
            presence { lappend out [list [xsearch $st -get @type] [xsearch $st -get @to]] }
        }
    }
    return $out
}

test adhoc-register-at-a-users-jid-claiming-a-gateway-touches-no-roster {a `register` completed at a user's JID, full or bare, or at a service's full JID, whose disco#info names a gateway adds nothing to the roster and asks no presence: a gateway's address is a hostname (XEP-0100 6.1)} \
    {*}$adhoc_common \
    -body {
        list [adhoc_complete_claiming_gateway mallory@test.example.com/gw] \
            [adhoc_complete_claiming_gateway mallory@evil.example] \
            [adhoc_complete_claiming_gateway gw.evil.example/res]
    } -result {{} {} {}}

# -- XEP-0050 3.4 defaults, bad media, and the form checked first ---------------

# Execute one stage and answer it with $body (a script building <command/>'s children).
proc adhoc_stage_with {body} {
    set ::stage ""
    c.conn clear
    c adhoc execute -jid $::gw -node register -sessionid gw1 -action next -command {apply {{s} { set ::stage $s }}}
    set iq [lindex [c.conn get_written] end]
    c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $::gw \
        [list j command -ns $::ns_cmd -node register -sessionid gw1 -status executing $body]]
    update idletasks
    return $::stage
}

test adhoc-actions-without-execute-default-to-next {<actions> with no execute attribute makes next the default (XEP-0050 3.4)} \
    {*}$adhoc_common \
    -body {
        set st [adhoc_stage_with { j actions { j prev; j next } }]
        list [dict get $st actions] [dict get $st default]
    } -result {{prev next} next}

test adhoc-media-that-is-not-base64-is-dropped {a <data/> whose body does not decode as base64 gives no media, and the stage still arrives} \
    {*}$adhoc_common \
    -body {
        set st [adhoc_stage_with {
            j x -ns jabber:x:data -type form {
                j field -type fixed -label QR {
                    j media -ns urn:xmpp:media-element { j uri -type image/png -body cid:bad@bob.xmpp.org }
                }
            }
            j data -ns urn:xmpp:bob -cid bad@bob.xmpp.org -type image/png -body "not*base64!"
        }]
        list [dict get $st status] [dict get $st media]
    } -result {executing {}}

test adhoc-execute-with-an-empty-required-field-sends-nothing {a form whose required field is empty reaches -onerror and no IQ goes out} \
    {*}$adhoc_common \
    -body {
        set form [::tacky::forms::parse [j x -ns jabber:x:data -type form {
            j field -var passphrase -type text-private -label "Passphrase" { j required }
        }]]
        set ::err ""
        c.conn clear
        c adhoc execute -jid $gw -node register -sessionid gw1 -action complete -form $form \
            -values {passphrase ""} -command {apply {{s} {}}} -onerror {apply {{m} { set ::err $m }}}
        list $::err [llength [c.conn get_written]]
    } -result {{Passphrase is required} 0}

# -- the client offering commands of its own (the shared responder, Tcl API) -----

test adhoc-a-client-offers-a-command {a client registers a command and answers an inbound <command/> set with the stage CMD returns, a session id minted and its timer running until the session completes} \
    {*}$adhoc_common \
    -body {
        set ::reqs {}
        c adhoc command hello -name Hello -command {apply {{req} {
            lappend ::reqs [dict get $req action]
            if {[dict get $req action] eq "execute"} {
                return {status executing actions {complete} notes {{type info text hi}}}
            }
            return {status completed}
        }}}
        c.conn clear
        c.conn feed [j iq -type set -id h1 -from friend@test.example.com/pc -to user@test.example.com/res {
            j command -ns $ns_cmd -node hello
        }]
        update idletasks
        # a new command changes our disco features, so our presence may go out beside the answer
        foreach w [c.conn get_written] { if {[xsearch $w -get @id] eq "h1"} { set r $w } }
        set sid [xsearch $r command -get @sessionid]
        set live [c adhoc sessions]
        c.conn clear
        c.conn feed [j iq -type set -id h2 -from friend@test.example.com/pc -to user@test.example.com/res {
            j command -ns $ns_cmd -node hello -sessionid $sid -action complete
        }]
        update idletasks
        foreach w [c.conn get_written] { if {[xsearch $w -get @id] eq "h2"} { set r2 $w } }
        list [xsearch $r -get @type] [xsearch $r -get @id] [xsearch $r command -get @status] \
            [xsearch $r command note -get body] $live [xsearch $r2 command -get @status] \
            [c adhoc sessions] $::reqs
    } -result {result h1 executing hi 1 completed 0 {execute complete}}
