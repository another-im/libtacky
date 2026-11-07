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
            sessions push last_ip}
        tacky clients supported -acc $acc ?-command $cb?
            Callback: {*}$cb 1|0
        tacky clients revoke -acc $acc -id $id ?-command $cb? ?-onerror $ecb?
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
    <client/>, in urn:tacky:client-access:0 (docs/protocol/
    client-access-0.md): <session resource ip state since conn/> per live
    or hibernated session, <push service/> per push registration and
    <last-address ip/>. They become the row's sessions ({resource ip state
    since conn} dicts), push (the services' JIDs) and last_ip; absent, {}
    and "". That server also lists urn:xmpp:cam:0 in the account's
    disco#info, which `supported` reads; any other server is asked for its
    list (in either namespace), and an answer is a yes.
}

snit::type tacky_clients {
    typevariable NS urn:xmpp:cam:0
    typevariable ProsodyNS xmpp:prosody.im/protocol/manage-clients
    typevariable TackyNS urn:tacky:client-access:0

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
        array set opts {-id "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client clients revoke $opts(-command) $opts(-onerror)]
        if {$opts(-id) eq ""} { error "clients revoke: -id names no client" }
        $self Request set revoke [list -id $opts(-id)] $NS \
            [mymethod OnRevoke $opts(-command) $opts(-onerror)]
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
            if {$onerror ne ""} {
                {*}$onerror [ErrorText $stanza "Listing the clients failed"]
            }
            return
        }
        set clients {}
        xsearch $stanza clients -ns $ns client -script c {
            # 3.1: the <auth/> children name how the client signs in;
            # Prosody's <bearer-token/> is the XEP's <grant/>.
            set auth {}
            foreach a [xsearch $c auth * -gather tag] {
                lappend auth [expr {$a eq "bearer-token" ? "grant" : $a}]
            }
            lappend clients [dict create \
                id [xsearch $c -get @id] \
                type [xsearch $c -get @type] \
                connected [expr {[xsearch $c -get @connected] in {true 1}}] \
                first_seen [xsearch $c first-seen -get body] \
                last_seen [xsearch $c last-seen -get body] \
                software [xsearch $c user-agent software -get body] \
                uri [xsearch $c user-agent uri -get body] \
                device [xsearch $c user-agent device -get body] \
                auth $auth \
                permission [xsearch $c permission -get @status] \
                sessions [lmap s [xsearch $c session -ns $TackyNS] {
                    dict create resource [xsearch $s -get @resource] \
                        ip [xsearch $s -get @ip] \
                        state [xsearch $s -get @state] \
                        since [xsearch $s -get @since] \
                        conn [xsearch $s -get @conn]
                }] \
                push [xsearch $c push -ns $TackyNS -gather @service] \
                last_ip [xsearch $c last-address -ns $TackyNS -get @ip]]
        }
        if {$command ne ""} { {*}$command $clients }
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
                {*}$onerror [ErrorText $stanza "Revoking the client failed"]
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

    # The server's <text>, or $fallback when it sent none.
    proc ErrorText {stanza fallback} {
        set text [dict get [stanza_error $stanza] text]
        if {$text eq ""} { return $fallback }
        return $text
    }
}
