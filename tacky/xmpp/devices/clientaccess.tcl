if 0 {
    tacky_clients - XEP-0494 Client Access Management.

    Lists the clients that have signed in to our account, or hold a grant
    to, and revokes one. Both are IQs to our own account with no 'to', so
    iq.tcl takes a reply only from our server (no from, our bare JID or our
    domain); a reply from anyone else never reaches us.

    Tacky API:
        tacky clients list -acc $acc ?-command $cb? ?-onerror $ecb?
            Callback: {*}$cb $clients, a list of dicts {id type connected
            first_seen last_seen software uri device auth permission
            sessions push last_ip self}
        tacky clients supported -acc $acc ?-command $cb?
            Callback: {*}$cb 1|0
        tacky clients revoke -acc $acc -id $id ?-force 0|1? ?-command $cb?
                ?-onerror $ecb?
            Callback: {*}$cb "" | {*}$ecb $message

    Two namespaces. The XEP's is urn:xmpp:cam:0, and neither it nor
    Prosody's mod_client_management (the only implementation we know of,
    and what the integration tests run against) advertises a disco
    feature, so there is nothing to look up first. mod_client_management
    still speaks its pre-XEP namespace, xmpp:prosody.im/protocol/
    manage-clients, with the same elements save <permission/> (it has
    none) and <bearer-token/> for the XEP's <grant/>. So a request goes out
    in the XEP's namespace, and when the server answers that it has no such
    service (service-unavailable or feature-not-implemented, without the
    XEP's own <password-reset-required/>), once more in Prosody's.

    anotherim-server's mod_client_access adds children of its own to each
    <client/>, in https://ns.another.im/client-access/0 (docs/protocol/
    client-access-0.md): <session resource ip state since conn/> per live
    or hibernated session, <push service/> per push registration and
    <last-address ip/>. They become the row's sessions ({resource ip state
    since conn} dicts), push (the services' JIDs) and last_ip; absent, {}
    and "". That server also lists urn:xmpp:cam:0 in the account's
    disco#info, which `supported` reads; any other server is asked for its
    list (in either namespace), and an answer is a yes.

    Checked against XEP-0494 0.1.0 (2024-09-17). Its §3.1 <client
    connected id type/> with <first-seen/>, <last-seen/>, <auth/> (its
    children's local names, any namespace: the XEP keeps it extensible),
    <permission status/> and <user-agent/>'s <software/>, <uri/> and
    <device/>; its §3.2 <revoke id/> and the <password-reset-required/>
    beside service-unavailable. The XEP defines no disco feature and no
    notification of a change (so there is no event: a host lists again).
    What the <grant/> and a restricted <permission/> may carry inside them
    is not read. A reply is bounded (ROBOTS.md Rule 6): MAX_CLIENTS rows, a
    row without an id, with one over MAX_ID characters, or with an id seen
    before in the same reply skipped; texts cut at MAX_TEXT characters,
    MAX_AUTH auth names, MAX_PER_CLIENT sessions and push services; a type
    or permission status the XEP does not name is "".

    Each row's `self` says whether it is this device, and how sure that
    is: 2 when one of its https://ns.another.im/client-access/0 <session/>s has the
    resource the server bound for this session; else 1 for the one row,
    when exactly one, that is connected and names our software (the SASL2
    <user-agent/> this session sent) and, where it names one, our device;
    0 otherwise. A revoke of a row this judges 1 or 2 is refused in words
    unless -force 1: the list is asked first, then the revoke. A forced
    revoke of this device has the server end this session's stream and
    drop its grant and FAST tokens; what follows (a password sign-in that
    gets straight back in, a token sign-in refused) is the server's.
}

tacky::type tacky_clients {
    typevariable NS urn:xmpp:cam:0
    typevariable ProsodyNS xmpp:prosody.im/protocol/manage-clients
    typevariable TackyNS https://ns.another.im/client-access/0
    # The bounds on one <clients/> reply (see the header).
    typevariable MAX_CLIENTS 500
    typevariable MAX_ID 1024
    typevariable MAX_TEXT 1024
    typevariable MAX_AUTH 16
    typevariable MAX_PER_CLIENT 64

    variable client

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
    }

    # Plain methods, not tackymethod: the answer arrives with the IQ result
    # (blocking.tcl says why).
    method list {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client clients list $opts(-command) $opts(-onerror)]
        $self Request get list {} $NS \
            [mymethod OnList $opts(-command) $opts(-onerror)]
    }

    # The account's clients as `list` answers them, to {*}$done with ok
    # and the rows, or error and the words.
    method Fetch {done} {
        $self Request get list {} $NS [mymethod OnFetch $done]
    }

    method OnFetch {done ns stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            {*}$done error [ErrorText $stanza list]
            return
        }
        {*}$done ok [$self Rows $ns $stanza]
    }

    # Whether the server manages clients: urn:xmpp:cam:0 in the account's
    # (or its server's) disco#info, else a list request answered in either
    # namespace. Never an error: a failure is 0.
    method supported {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client clients supported $opts(-command) $opts(-onerror)]
        set feats {}
        catch {lappend feats {*}[$client pubsub ownFeatures]}
        catch {lappend feats {*}[$client caps server_features]}
        if {$NS in $feats} {
            if {$opts(-command) ne ""} { {*}$opts(-command) 1 }
            return
        }
        $self Request get list {} $NS [mymethod OnSupported $opts(-command)]
    }

    method OnSupported {command ns stanza} {
        if {$command eq ""} return
        {*}$command [expr {[xsearch $stanza -get @type] eq "result"
            && [llength [xsearch $stanza clients -ns $ns]] > 0}]
    }

    method revoke {args} {
        array set opts {-id "" -force 0 -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client clients revoke $opts(-command) $opts(-onerror)]
        if {$opts(-id) eq ""} { error "clients revoke: -id names no client" }
        if {![string is boolean -strict $opts(-force)]} {
            error "clients revoke: -force must be 0 or 1, got \"$opts(-force)\""
        }
        if {$opts(-force)} {
            $self Revoke $opts(-id) $opts(-command) $opts(-onerror)
            return
        }
        # This device is not revoked by mistake: the list first (the
        # header's `self`).
        $self Fetch [mymethod RevokeChecked $opts(-id) $opts(-command) $opts(-onerror)]
    }

    method RevokeChecked {id command onerror status rows} {
        if {$status eq "ok"} {
            foreach r $rows {
                if {[dict get $r id] eq $id && [dict get $r self] > 0} {
                    if {$onerror ne ""} {
                        {*}$onerror "This is the device you are using now: revoking it\
                            ends this session and signs this device out. Pass\
                            -force 1 to revoke it all the same"
                    }
                    return
                }
            }
        }
        # A list refused says nothing about this device: the revoke goes,
        # and the server's answer to it is what the host hears.
        $self Revoke $id $command $onerror
    }

    method Revoke {id command onerror} {
        $self Request set revoke [list -id $id] $NS \
            [mymethod OnRevoke $command $onerror]
    }

    # Sends <$tag/> in $ns; $done gets the namespace and the reply. An
    # answer that the XEP's namespace is unknown here is asked again in
    # Prosody's (see the header).
    method Request {type_ tag attrs ns done} {
        $client iq request -type $type_ \
            -payload [j $tag -ns $ns {*}$attrs] \
            -command [mymethod OnReply $type_ $tag $attrs $ns $done]
    }

    method OnReply {type_ tag attrs ns done stanza} {
        if {$ns eq $NS && [xsearch $stanza -get @type] eq "error"
                && [dict get [stanza_error $stanza] condition] in
                    {service-unavailable feature-not-implemented}
                && ![PasswordResetRequired $stanza]} {
            jlog debug "clients: no $NS here, asking in $ProsodyNS"
            $self Request $type_ $tag $attrs $ProsodyNS $done
            return
        }
        {*}$done $ns $stanza
    }

    method OnList {command onerror ns stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            if {$onerror ne ""} { {*}$onerror [ErrorText $stanza list] }
            return
        }
        set clients [$self Rows $ns $stanza]
        if {$command ne ""} { {*}$command $clients }
    }

    # The rows of a <clients/> reply in $ns, bounded and each with `self`.
    method Rows {ns stanza} {
        set clients {}
        set seen {}
        foreach c [xsearch $stanza clients -ns $ns client] {
            if {[llength $clients] >= $MAX_CLIENTS} {
                jlog inform "clients: the server listed more than $MAX_CLIENTS clients; the rest are left out"
                break
            }
            set id [xsearch $c -get @id]
            # A row without a usable id cannot be revoked, and a second row
            # with the same id is a stale or forged list's: neither is shown.
            if {$id eq "" || [string length $id] > $MAX_ID || [dict exists $seen $id]} continue
            dict set seen $id 1
            # 3.1: the <auth/> children name how the client signs in;
            # Prosody's <bearer-token/> is the XEP's <grant/>.
            set auth {}
            foreach a [xsearch $c auth * -gather tag] {
                set a [expr {$a eq "bearer-token" ? "grant" : $a}]
                if {$a ni $auth && [llength $auth] < $MAX_AUTH} { lappend auth [Cut $a] }
            }
            set type [xsearch $c -get @type]
            if {$type ni {session access}} { set type "" }
            set permission [xsearch $c permission -get @status]
            if {$permission ni {unrestricted normal restricted}} { set permission "" }
            set sessions {}
            foreach sn [lrange [xsearch $c session -ns $TackyNS] 0 [expr {$MAX_PER_CLIENT - 1}]] {
                lappend sessions [dict create resource [Cut [xsearch $sn -get @resource]] \
                    ip [Cut [xsearch $sn -get @ip]] \
                    state [Cut [xsearch $sn -get @state]] \
                    since [Cut [xsearch $sn -get @since]] \
                    conn [Cut [xsearch $sn -get @conn]]]
            }
            lappend clients [dict create \
                id $id \
                type $type \
                connected [expr {[xsearch $c -get @connected] in {true 1}}] \
                first_seen [Cut [xsearch $c first-seen -get body]] \
                last_seen [Cut [xsearch $c last-seen -get body]] \
                software [Cut [xsearch $c user-agent software -get body]] \
                uri [Cut [xsearch $c user-agent uri -get body]] \
                device [Cut [xsearch $c user-agent device -get body]] \
                auth $auth \
                permission $permission \
                sessions $sessions \
                push [lmap p [lrange [xsearch $c push -ns $TackyNS -gather @service] 0 \
                    [expr {$MAX_PER_CLIENT - 1}]] { Cut $p }] \
                last_ip [Cut [xsearch $c last-address -ns $TackyNS -get @ip]]]
        }
        return [$self MarkSelf $clients]
    }

    # Each row's `self` (the header): 2 by the bound resource among a row's
    # sessions, else 1 for the one connected row naming our software (and
    # our device where it names one), else 0.
    method MarkSelf {clients} {
        set bound ""
        catch {set bound [$client conn cget -bound-jid]}
        set resource [if {[string first / $bound] >= 0} {
            string range $bound [string first / $bound]+1 end
        }]
        set sure ""
        if {$resource ne ""} {
            foreach r $clients {
                foreach sn [dict get $r sessions] {
                    if {[dict get $sn resource] eq $resource} { set sure [dict get $r id] }
                }
                if {$sure ne ""} break
            }
        }
        set likely ""
        if {$sure eq ""} {
            lassign [$self UserAgent] software device
            set found {}
            foreach r $clients {
                if {![dict get $r connected] || [dict get $r type] eq "access"} continue
                if {![string equal -nocase [string trim [dict get $r software]] $software]} continue
                set d [string trim [dict get $r device]]
                if {$d ne "" && $device ne "" && $d ne $device} continue
                lappend found [dict get $r id]
            }
            if {[llength $found] == 1} { set likely [lindex $found 0] }
        }
        lmap r $clients {
            set id [dict get $r id]
            dict set r self [expr {$id eq $sure ? 2 : ($id eq $likely ? 1 : 0)}]
        }
    }

    # The <software/> and <device/> this session's SASL2 <user-agent/> named
    # (sasl.tcl, bind.tcl's Software, connection.tcl's device_name).
    method UserAgent {} {
        set software ""
        set device ""
        catch {set software [$client conn cget -software]}
        if {$software eq ""} {
            set software libtacky
            catch {set software $::tacky::xmpp::session::bind::DEFAULT_SOFTWARE}
        }
        catch {
            set hidden [device_hidden [$client conn cget -proxy] [$client conn cget -host] \
                [$client conn cget -connect-host] [$client conn cget -url]]
            set device [device_name [$client conn cget -device-name] $hidden]
        }
        list [string trim $software] [string trim $device]
    }

    proc Cut {text} {
        if {[string length $text] <= $MAX_TEXT} { return $text }
        return [string range $text 0 [expr {$MAX_TEXT - 1}]]
    }

    method OnRevoke {command onerror ns stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            if {$onerror eq ""} return
            # 3.2: a client that signed in with the password keeps it, so
            # revoking its access cannot shut it out; the server refuses.
            if {[PasswordResetRequired $stanza]} {
                {*}$onerror "This client signed in with the account's\
                    password, so revoking it cannot keep it out: only a\
                    password change (account change_password) removes it"
            } else {
                {*}$onerror [ErrorText $stanza revoke]
            }
            return
        }
        if {$command ne ""} { {*}$command {} }
    }

    # <password-reset-required/> beside the error condition, in either
    # namespace (Prosody's error carries it in its own).
    proc PasswordResetRequired {stanza} {
        foreach ns [list $NS $ProsodyNS] {
            if {[llength [xsearch $stanza error password-reset-required -ns $ns]]} {
                return 1
            }
        }
        return 0
    }

    # The words for a refused list or revoke ($what): the condition said
    # plainly, with the server's own <text/> after it when it sent one.
    proc ErrorText {stanza what} {
        set err [stanza_error $stanza]
        set cond [dict get $err condition]
        switch -- $cond {
            forbidden - not-authorized - not-allowed {
                set words "The server does not let this session manage the account's clients"
            }
            service-unavailable - feature-not-implemented {
                set words "The server does not manage clients (XEP-0494)"
            }
            item-not-found {
                set words [expr {$what eq "revoke"
                    ? "The server knows no client with that id (revoked already?): list the clients again"
                    : "The server has no client list for this account"}]
            }
            bad-request {
                set words "The server took the request for a malformed one"
            }
            remote-server-timeout - recipient-unavailable {
                set words "The server did not answer in time"
            }
            default {
                set words [expr {$what eq "revoke" ? "Revoking the client failed" : "Listing the clients failed"}]
                append words " ($cond)"
            }
        }
        set text [string trim [dict get $err text]]
        if {$text ne ""} { append words ": the server says \"[Cut $text]\"" }
        return $words
    }
}
