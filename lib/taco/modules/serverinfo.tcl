# taco_serverinfo - the account's server as a "server info" screen shows it
# (Conversations' Server info), and the XML console.
#
#   tacky account server_info -acc $acc -command $cb ?-onerror $ecb?
#       (account.tcl hands it here: `$client serverinfo fetch $cb`.) A
#       ServerInfo dict (api/tacky.schema.json):
#         domain
#         connection {transport host port direct_tls endpoint_source
#                     tls_version cipher channel_binding sasl_mechanism sasl2
#                     fast bind2 sm csi connected_since}
#                    -- the session's own account of the stream (conn status's
#                    `link`, tacky-xmpp's LinkInfo); what it could not know
#                    is "" / 0 / false
#         server_software {name version os}   only when the server answered
#                    jabber:iq:version in time
#         identities {{category type name} ...}  features {...}  forms
#                    {{form_type T fields {var {value ...} ...}} ...}
#                    -- the server's disco#info (caps' copy; asked afresh
#                    when caps has none)
#         xeps {{xep X name N supported 0|1 detail D} ...}  the checklist
#         http_upload {service J max_file_size N|""}
#         push {supported 0|1 targets N}
#         our_caps {node ver hash identities features}
#       Nothing is guessed: each checklist line reads what a module already
#       learned this session (the stream's post-auth features, the server's
#       and the account's disco#info, the domain's services as search.tcl
#       walked them, file.tcl's upload service), so a line is false until
#       the session has seen its evidence. While connected, what is still
#       missing (the software version, the server's disco#info, the upload
#       service, the domain walk) is asked for, and -command answers when it
#       is all in or after WAIT_MS, whichever comes first; disconnected, it
#       answers at once with what is known.
#
#   tacky account xml_console -acc $acc -enabled 0|1 -> {enabled 0|1}
#       (`$client serverinfo console 0|1`.) While on, every element the session writes or reads is
#         tacky listen account <XmlConsole> -acc $acc
#             -dir in|out -xml X -bytes N -ts MS
#       The session renders, redacts and bounds the text and measures the
#       size (tacky-xmpp's console.rs); this module only stamps and emits.
#       Per client, in memory: off when the client is made, never stored,
#       and never logged.

snit::type taco_serverinfo {
    option -client -readonly yes

    variable client
    variable Console 0
    # Requests in flight: id -> {command C onerror E waiting {part ...}
    # timer T version V query Q}
    variable Pending -array {}
    variable Seq 0

    # How long a server_info waits for what it asked, at most.
    typevariable WAIT_MS 5000

    typevariable NS_INFO http://jabber.org/protocol/disco#info
    typevariable NS_VERSION jabber:iq:version
    typevariable NS_DATA jabber:x:data

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client bus subscribe $self search:<Services> [mymethod OnServices]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        foreach id [array names Pending] {
            catch {after cancel [dict get $Pending($id) timer]}
        }
        if {$Console} {
            catch {$client conn console 0}
        }
    }

    # -- the XML console ---------------------------------------------------

    # `account xml_console`'s: on is a boolean; answers {enabled 0|1}.
    method console {on} {
        if {![string is boolean -strict $on]} {
            error "xml_console: -enabled expects a boolean, got \"$on\""
        }
        set on [expr {!!$on}]
        if {$on} {
            $client conn configure -onconsole [mymethod OnConsole]
            $client conn console 1
        } else {
            $client conn console 0
            $client conn configure -onconsole ""
        }
        set Console $on
        return [dict create enabled $Console]
    }

    method OnConsole {dir xml bytes} {
        if {!$Console} return
        $client emit account <XmlConsole> -dir $dir -xml $xml -bytes $bytes \
            -ts [clock milliseconds]
    }

    # -- server info --------------------------------------------------------

    # `account server_info`'s: {*}$command hears the answer (at once when
    # $command is "" -- the answer is then returned -- or when there is no
    # connection to ask on).
    method fetch {command} {
        if {$command eq "" || [$client conn state] ne "connected"} {
            set info [$self Snapshot "" ""]
            if {$command ne ""} { {*}$command $info }
            return $info
        }
        set id [incr Seq]
        set domain [jid domain [$client cget -jid]]
        set waiting {version}
        set query [$client caps server_query]
        if {$query eq ""} { lappend waiting disco }
        set files [$client file services]
        if {![dict get $files discovered]} { lappend waiting upload }
        if {[llength [$client search services]] == 0} { lappend waiting services }
        set Pending($id) [dict create command $command \
            waiting $waiting version "" query $query \
            timer [after $WAIT_MS [mymethod Finish $id]]]

        $client iq request -type get -to $domain -timeout $WAIT_MS \
            -payload [j query -ns $NS_VERSION] \
            -command [mymethod OnVersion $id]
        if {"disco" in $waiting} {
            $client iq request -type get -to $domain -timeout $WAIT_MS \
                -payload [j query -ns $NS_INFO] \
                -command [mymethod OnDisco $id]
        }
        if {"upload" in $waiting} {
            $client file DiscoverService [mymethod Part $id upload]
        }
        if {"services" in $waiting} {
            $client search services -refresh 1
        }
        return
    }

    method OnVersion {id stanza} {
        if {![info exists Pending($id)]} return
        if {[xsearch $stanza -get @type] eq "result"} {
            set q [xsearch $stanza query -ns $NS_VERSION -get node]
            if {$q ne ""} {
                set v {}
                foreach k {name version os} {
                    dict set v $k [string trim [xsearch $q $k -get body]]
                }
                if {[dict get $v name] ne "" || [dict get $v version] ne ""} {
                    dict set Pending($id) version $v
                }
            }
        }
        $self Part $id version
    }

    method OnDisco {id stanza} {
        if {![info exists Pending($id)]} return
        if {[xsearch $stanza -get @type] eq "result"} {
            dict set Pending($id) query [xsearch $stanza query -ns $NS_INFO -get node]
        }
        $self Part $id disco
    }

    # The domain walk finished: every request waiting for it has it.
    method OnServices {args} {
        foreach id [array names Pending] {
            $self Part $id services
        }
    }

    method Part {id part args} {
        if {![info exists Pending($id)]} return
        set waiting [dict get $Pending($id) waiting]
        set i [lsearch -exact $waiting $part]
        if {$i >= 0} {
            dict set Pending($id) waiting [lreplace $waiting $i $i]
        }
        if {[llength [dict get $Pending($id) waiting]] == 0} {
            $self Finish $id
        }
    }

    method Finish {id} {
        if {![info exists Pending($id)]} return
        set p $Pending($id)
        unset Pending($id)
        catch {after cancel [dict get $p timer]}
        {*}[dict get $p command] [$self Snapshot [dict get $p version] [dict get $p query]]
    }

    # The answer, from what is known now. `version` is the XEP-0092 dict or
    # ""; `query` the server's disco#info <query/>, "" for caps' copy.
    method Snapshot {version query} {
        if {$query eq ""} { set query [$client caps server_query] }

        set identities {}
        set features {}
        set forms {}
        if {$query ne ""} {
            xsearch $query identity -script i {
                lappend identities [dict create category [xsearch $i -get @category] \
                    type [xsearch $i -get @type] name [xsearch $i -get @name]]
            }
            set features [lsort -unique [xsearch $query feature -gather @var]]
            foreach x [xsearch $query x -ns $NS_DATA] {
                lappend forms [FormOf $x]
            }
        }

        set status {}
        catch {set status [$client conn status]}
        set link [expr {[dict exists $status link] ? [dict get $status link] : {}}]
        set ready [expr {[$client conn state] eq "connected"}]
        set connection [Connection $link $status $ready \
            [$client conn connected_since] [$client conn csi_supported]]

        set info [dict create domain [jid domain [$client cget -jid]] \
            connection $connection \
            identities $identities features $features forms $forms]
        if {$version ne ""} {
            dict set info server_software $version
        }

        set files [$client file services]
        set upload [dict get $files upload]
        set max [dict get $files upload_max]
        if {$upload eq "" || ![string is entier -strict $max] || $max <= 0} { set max "" }
        dict set info http_upload [dict create service $upload max_file_size $max]

        set pushSupported [expr {[$client push supported] eq "supported"}]
        dict set info push [dict create supported $pushSupported \
            targets [llength [$client push targets]]]

        dict set info our_caps [$client caps own]

        dict set info xeps [$self Checklist $features $forms $link $connection \
            [expr {$ready ? [$client conn features] : {}}] $upload $max $pushSupported]
        return $info
    }

    # A disco#info's XEP-0128 form as {form_type T fields {var {values}}}.
    proc FormOf {x} {
        set formType ""
        set fields {}
        foreach f [xsearch $x field] {
            set var [xsearch $f -get @var]
            set values [lmap v [xsearch $f value] { xsearch $v -get body }]
            if {$var eq "FORM_TYPE"} {
                set formType [string trim [lindex $values 0]]
            } elseif {$var ne ""} {
                dict set fields $var $values
            }
        }
        return [dict create form_type $formType fields $fields]
    }

    # ServerConnection from the session's status and its `link`.
    proc Connection {link status ready since csi} {
        set c [dict create transport "" host "" port 0 direct_tls 0 \
            endpoint_source "" tls_version "" cipher "" channel_binding "" \
            sasl_mechanism "" sasl2 0 fast 0 bind2 0 sm off csi 0 connected_since 0]
        if {!$ready} { return $c }
        foreach k {transport host port direct_tls endpoint_source tls_version
                   cipher channel_binding sasl_mechanism sasl2 fast bind2} {
            if {[dict exists $link $k]} {
                set v [dict get $link $k]
                if {$v eq "null"} { set v "" }
                dict set c $k $v
            }
        }
        foreach k {direct_tls sasl2 fast bind2} {
            dict set c $k [expr {[string is true -strict [dict get $c $k]] ? 1 : 0}]
        }
        set sm [expr {[dict exists $status sm_enabled] && [string is true -strict [dict get $status sm_enabled]]}]
        set resumed [expr {[dict exists $link resumed] && [string is true -strict [dict get $link resumed]]}]
        dict set c sm [expr {!$sm ? "off" : ($resumed ? "resumed" : "enabled")}]
        dict set c csi [expr {$csi ? 1 : 0}]
        dict set c connected_since $since
        return $c
    }

    # The checklist, in a fixed order. Every line reads evidence the
    # session already has; see the header.
    method Checklist {features forms link connection stream upload max pushSupported} {
        set own [$client pubsub ownFeatures]
        set pep [expr {[$client pubsub pep] eq "supported"}]
        set publishOptions [expr {"http://jabber.org/protocol/pubsub#publish-options" in $own}]
        set services [$client search services]
        set muc [MucService $services]
        set proxy ""
        foreach s $services {
            foreach i [dict get $s identities] {
                if {[dict get $i category] eq "proxy" && [dict get $i type] eq "bytestreams"} {
                    set proxy [dict get $s jid]
                    break
                }
            }
            if {$proxy ne ""} break
        }
        set contact 0
        foreach f $forms {
            if {[dict get $f form_type] eq "http://jabber.org/network/serverinfo"} { set contact 1 }
        }
        set uploadDetail ""
        if {$upload ne ""} {
            set uploadDetail $upload
            if {$max ne ""} { append uploadDetail ", max $max bytes" }
        }
        set mech [dict get $connection sasl_mechanism]
        set cb [dict get $connection channel_binding]

        set out {}
        foreach {xep name supported detail} [list \
            "RFC 6121" "Roster Versioning" [expr {"urn:xmpp:features:rosterver" in $stream}] "" \
            0198 "Stream Management" [expr {"urn:xmpp:sm:3" in $stream || [dict get $connection sm] ne "off"}] [dict get $connection sm] \
            0352 "Client State Indication" [expr {"urn:xmpp:csi:0" in $stream || [dict get $connection csi]}] "" \
            0388 "Extensible SASL Profile (SASL2)" [dict get $connection sasl2] $mech \
            0386 "Bind 2" [dict get $connection bind2] "" \
            0484 "Fast Authentication Streamlining Tokens" [dict get $connection fast] "" \
            0440 "SASL Channel-Binding Type Capability" [expr {$cb ne ""}] $cb \
            0368 "Direct TLS (this connection)" [expr {[dict get $connection direct_tls] && [dict get $connection transport] eq "tcp"}] "" \
            0156 "Connection endpoint from host-meta (this connection)" [expr {[dict get $connection endpoint_source] eq "host-meta"}] "" \
            0280 "Message Carbons" [expr {"urn:xmpp:carbons:2" in $features}] "" \
            0313 "Message Archive Management" [expr {"urn:xmpp:mam:2" in $own || "urn:xmpp:mam:2" in $features}] "" \
            0357 "Push Notifications" [expr {$pushSupported || "urn:xmpp:push:0" in $own}] "" \
            0191 "Blocking Command" [expr {"urn:xmpp:blocking" in $features}] "" \
            0363 "HTTP File Upload" [expr {$upload ne ""}] $uploadDetail \
            0163 "Personal Eventing Protocol" $pep "" \
            0223 "Persistent Storage of Private Data via PubSub (publish-options)" $publishOptions "" \
            0384 "OMEMO: PEP with publish-options" [expr {$pep && $publishOptions}] "" \
            0402 "PEP Native Bookmarks" [expr {$pep && $publishOptions}] "" \
            0402 "PEP Native Bookmarks compatibility (XEP-0048 kept in step)" [expr {"urn:xmpp:bookmarks:1#compat" in $own}] "" \
            0215 "External Service Discovery" [expr {"urn:xmpp:extdisco:2" in $features || "urn:xmpp:extdisco:1" in $features}] "" \
            0077 "In-Band Registration" [expr {"jabber:iq:register" in $features}] "" \
            0045 "Multi-User Chat" [expr {$muc ne ""}] [expr {$muc eq "" ? "" : [dict get $muc jid]}] \
            0410 "MUC Self-Ping Optimisation" [expr {$muc ne "" && "http://jabber.org/protocol/muc#self-ping-optimization" in [dict get $muc features]}] "" \
            0065 "SOCKS5 Bytestreams proxy" [expr {$proxy ne ""}] $proxy \
            0157 "Contact Addresses" $contact "" \
            0199 "XMPP Ping" [expr {"urn:xmpp:ping" in $features}] "" \
        ] {
            lappend out [dict create xep $xep name $name \
                supported [expr {$supported ? 1 : 0}] detail $detail]
        }
        return $out
    }

    # The domain's MUC service: a conference/text identity that speaks
    # XEP-0045 and is no gateway; "" when the walk found none.
    proc MucService {services} {
        foreach s $services {
            if {"http://jabber.org/protocol/muc" ni [dict get $s features]} continue
            set conference 0
            set gateway 0
            foreach i [dict get $s identities] {
                if {[dict get $i category] eq "conference" && [dict get $i type] eq "text"} { set conference 1 }
                if {[dict get $i category] eq "gateway"} { set gateway 1 }
            }
            if {$conference && !$gateway} { return $s }
        }
        return ""
    }
}
