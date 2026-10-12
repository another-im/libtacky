# tacky_serverinfo - the account's server as a "server info" screen shows it
# (Conversations' Server info), and the XML console.
#
#   tacky account server_info -acc $acc -command $cb ?-onerror $ecb?
#       (account.tcl hands it here: `$client serverinfo fetch $cb`.) A
#       ServerInfo dict (schema/tacky.schema.json):
#         domain
#         connection {transport host port direct_tls endpoint_source
#                     tls_version cipher channel_binding sasl_mechanism sasl2
#                     fast bind2 sm csi connected_since}
#                    -- the session's own account of the stream (conn status's
#                    `link`, the stream core's link facts and the
#                    session's negotiation); what it could not know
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
#   tacky account xml_console -acc $acc -enabled 0|1
#           -> {enabled 0|1 backlog {{dir D xml X bytes N ts MS} ...}}
#       (`$client serverinfo console 0|1`.) While on, every element the session writes or reads is
#         tacky listen account <XmlConsole> -acc $acc
#             -dir in|out -xml X -bytes N -ts MS
#       The session renders, redacts and bounds the text and measures the
#       size (tacky/xmpp/session/console.tcl); this module only stamps and emits.
#       Per client, in memory: off when the client is made, never stored,
#       and never logged.
#       The backlog: with the installation setting `xml_console_backlog` at
#       N > 0 the session keeps the last N elements it rendered (and 2 MiB
#       of their text at most) while the console is off too, so a console
#       opened after something went wrong shows what led to it. Turning the
#       console on answers them, oldest first, with the same fields as the
#       event (`ts` when the session wrote or read the element), taken in the
#       same step as the console went on: every element after them is an
#       event. The ring is not emptied by that and keeps filling, so a
#       console closed and opened again has its history; `-enabled 0`
#       answers an empty backlog. 0 or unset keeps nothing (and renders
#       nothing while the console is off). Read when the client is made and
#       applied at once when the setting changes (tacky/xmpp/client/client.tcl SettingChanged);
#       held in memory only, like the console's lines, never stored or logged.
#
#   tacky account outage_status -acc $acc -> OutageStatus
#       (`$client serverinfo outage`.) XEP-0455 Service Outage Status. The
#       server's disco#info may carry a urn:xmpp:sos:0 form whose
#       external-status-addresses field lists where a status document lives
#       outside the server. Every answer to caps' disco#info of the domain
#       (each fresh session) records those addresses in the account's store
#       (module state `outage`, key `addresses`): replaced when they change,
#       dropped when an answer comes without the form. They are kept while
#       disconnected -- that is when they are needed. When the session fails
#       to connect with a transport error (conn <ConnError> or
#       <Disconnected>; an auth refusal is not an outage) and addresses are
#       known, the status is fetched once per failure burst (until the
#       session is ready again), and never twice within OUTAGE_EVERY_MS:
#       over the library's own HTTPS (`http request` as the account, so its
#       certificate answers apply and the body is capped as any request's),
#       https addresses only, each in turn until one answers 2xx with a JSON
#       object. The document {planned, beginning, expected_end, message:
#       {default|<BCP 47 tag>: text}} is read tolerantly -- a field missing
#       or of the wrong kind is false, 0 or empty, unknown fields are
#       ignored, and an empty object is the outage over -- stored (key
#       `status`) and announced:
#         tacky listen account <ServiceOutage> -acc $acc -active 0|1
#             -planned 0|1 -beginning S -expected_end S -message T -url U
#       on every fetch that read a document, a cleared one (`active` 0)
#       included. The message is the one in the user's language (the
#       installation's `language` setting, else the environment's locale),
#       its primary subtag, `default`, `en`, else any. A fetch that read
#       nothing (refused, not https, an HTTP error, not JSON) keeps the
#       last status and says why in `error`.

snit::type tacky_serverinfo {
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
    typevariable NS_SOS urn:xmpp:sos:0

    # XEP-0455: at most one status fetch in this long, however often the
    # connect fails (the header).
    typevariable OUTAGE_EVERY_MS [expr {5 * 60 * 1000}]
    # How long one status request may take.
    typevariable OUTAGE_TIMEOUT_MS 15000
    # A status fetch made in the failure burst under way (reset on ready),
    # when the last one started (clock milliseconds), the request in
    # flight's id ("" when none) and why the last fetch read nothing.
    variable OutageBurst 0
    variable OutageLast ""
    variable OutageReq ""
    variable OutageError ""
    variable OutageSeq 0

    # The most elements `xml_console_backlog` may ask the session to keep;
    # the session's 2 MiB of text bounds the memory whatever the count.
    typevariable BACKLOG_MAX 100000

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $self backlog [tacky_setting_get $client xml_console_backlog 0]
        $client bus subscribe $self search:<Services> [mymethod OnServices]
        $client bus subscribe $self caps:<ServerFeatures> [mymethod OnServerFeatures]
        $client bus subscribe $self conn:<ConnError> [mymethod OnConnFailed]
        $client bus subscribe $self conn:<Disconnected> [mymethod OnConnFailed]
        $client bus subscribe $self <Ready> [mymethod OnUp]
        $client bus subscribe $self <Resumed> [mymethod OnUp]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        foreach id [array names Pending] {
            catch {after cancel [dict get $Pending($id) timer]}
        }
        if {$Console} {
            catch {$client conn console 0}
        }
        if {$OutageReq ne ""} {
            catch {[$client cget -owner] http cancel -id $OutageReq}
        }
    }

    # -- the XML console ---------------------------------------------------

    # `account xml_console`'s: on is a boolean; answers {enabled 0|1
    # backlog {...}}, the backlog the session kept before (the header).
    method console {on} {
        if {![string is boolean -strict $on]} {
            error "xml_console: -enabled expects a boolean, got \"$on\""
        }
        set on [expr {!!$on}]
        set backlog {}
        if {$on} {
            $client conn configure -onconsole [mymethod OnConsole]
            foreach l [$client conn console 1] {
                lappend backlog [dict create dir [dict get $l dir] xml [dict get $l xml] \
                    bytes [dict get $l bytes] ts [dict get $l ts]]
            }
            set Console 1
        } else {
            $client conn console 0
            $client conn configure -onconsole ""
            set Console 0
        }
        return [dict create enabled $Console backlog $backlog]
    }

    # The `xml_console_backlog` setting's value, handed to the session: a
    # count, 0 for none. What is not a count is 0 (and said in the log);
    # past BACKLOG_MAX is BACKLOG_MAX. Answers the count applied.
    method backlog {value} {
        set value [string trim $value]
        if {$value eq ""} { set value 0 }
        if {![string is entier -strict $value] || $value < 0} {
            jlog warn "xml_console_backlog is not a count; no backlog" -acc [$self Acc]
            set value 0
        }
        set n [expr {min($value, $BACKLOG_MAX)}]
        if {[catch {$client conn console_backlog $n} err]} {
            jlog warn "xml_console_backlog: $err" -acc [$self Acc]
        }
        return $n
    }

    method OnConsole {dir xml bytes} {
        if {!$Console} return
        $client emit account <XmlConsole> -dir $dir -xml $xml -bytes $bytes \
            -ts [clock milliseconds]
    }

    # -- XEP-0455 service outage status (the header) -------------------------

    # `account outage_status`'s: the addresses known and the last status.
    method outage {} {
        set out [dict create addresses [$self OutageStored addresses] url "" \
            fetched_at 0 active 0 planned 0 beginning 0 expected_end 0 \
            message "" messages {} error $OutageError]
        set st [$self OutageStored status]
        if {$st ne ""} {
            foreach k {url fetched_at active planned beginning expected_end messages} {
                if {[dict exists $st $k]} { dict set out $k [dict get $st $k] }
            }
            dict set out message [PickMessage [dict get $out messages] [$self Language]]
        }
        return $out
    }

    method OutageStored {key} {
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] outage $key]}
        return $v
    }

    method OutagePut {key value} {
        set id [$client account_id]
        if {$value eq ""} {
            set op [::tacky::core::storage::op_module_delete $id outage $key]
        } else {
            set op [::tacky::core::storage::op_module_put_text $id outage $key $value]
        }
        [$client store] commit [list $op]
    }

    # caps asked the domain's disco#info afresh: its urn:xmpp:sos:0 form's
    # addresses replace the stored ones, and no form drops them. The empty
    # announcement a disconnect makes is no answer and changes nothing.
    method OnServerFeatures {args} {
        set query [$client caps server_query]
        if {$query eq ""} return
        set addresses [SosAddresses $query]
        if {$addresses eq [$self OutageStored addresses]} return
        $self OutagePut addresses $addresses
        if {[llength $addresses]} {
            jlog inform "XEP-0455 status addresses: [join $addresses {, }]" -acc [$self Acc]
        } else {
            jlog inform "XEP-0455 status addresses dropped: the server lists none" -acc [$self Acc]
        }
    }

    # The urn:xmpp:sos:0 form's external-status-addresses, in the server's
    # order, each once; {} when there is no such form.
    proc SosAddresses {query} {
        set out {}
        foreach x [xsearch $query x -ns $NS_DATA] {
            set form [FormOf $x]
            if {[dict get $form form_type] ne $NS_SOS} continue
            set fields [dict get $form fields]
            if {![dict exists $fields external-status-addresses]} continue
            foreach v [dict get $fields external-status-addresses] {
                set v [string trim $v]
                if {$v ne "" && $v ni $out} { lappend out $v }
            }
        }
        return $out
    }

    method Acc {} { return [jid bare [$client cget -jid]] }

    # Ready again: the burst is over.
    method OnUp {args} {
        set OutageBurst 0
    }

    # A transport failure (an auth refusal is conn <AuthError>, never
    # here): fetch the status once per burst, never twice within
    # OUTAGE_EVERY_MS.
    method OnConnFailed {args} {
        if {$OutageBurst || $OutageReq ne ""} return
        set addresses [$self OutageStored addresses]
        if {![llength $addresses]} return
        set now [clock milliseconds]
        if {$OutageLast ne "" && $now - $OutageLast < $OUTAGE_EVERY_MS} return
        set OutageBurst 1
        set OutageLast $now
        $self OutageFetch $addresses {}
    }

    # Ask the first of $addresses; the rest are tried in turn when it reads
    # nothing. `why` gathers the reasons for `error`.
    method OutageFetch {addresses why} {
        if {![llength $addresses]} {
            set OutageReq ""
            set OutageError [join $why "; "]
            jlog warn "XEP-0455 status not read: $OutageError" -acc [$self Acc]
            return
        }
        set rest [lassign $addresses url]
        if {![regexp -nocase {^https://[^/?#]+} $url]} {
            $self OutageFetch $rest [linsert $why end "only https URLs: $url"]
            return
        }
        set backend [$client cget -owner]
        set acc [$self Acc]
        set as {}
        if {![catch {$backend account exists -acc $acc} yes] && $yes} { set as [list -acc $acc] }
        set OutageReq "xep0455:$acc:[incr OutageSeq]"
        set relay [list tacky_serverinfo_relay $self]
        if {[catch {
            $backend http request -id $OutageReq -method GET -url $url {*}$as \
                -headers {Accept application/json} -timeout_ms $OUTAGE_TIMEOUT_MS \
                -command [list {*}$relay OutageAnswer $url $rest $why] \
                -onerror [list {*}$relay OutageFailed $url $rest $why]
        } err]} {
            $self OutageFailed $url $rest $why $err
        }
    }

    method OutageFailed {url rest why err} {
        $self OutageFetch $rest [linsert $why end "$url: $err"]
    }

    method OutageAnswer {url rest why r} {
        set code [dict get $r status]
        if {$code < 200 || $code >= 300} {
            $self OutageFetch $rest [linsert $why end "$url: HTTP $code"]
            return
        }
        if {[catch {ParseStatus [dict get $r body]} st]} {
            $self OutageFetch $rest [linsert $why end "$url: $st"]
            return
        }
        set OutageReq ""
        set OutageError ""
        dict set st url $url
        dict set st fetched_at [clock seconds]
        $self OutagePut status $st
        set message [PickMessage [dict get $st messages] [$self Language]]
        jlog inform "XEP-0455 status from $url: [expr {[dict get $st active] ? "an outage" : "no outage"}]" \
            -acc [$self Acc]
        $client emit account <ServiceOutage> -active [dict get $st active] \
            -planned [dict get $st planned] -beginning [dict get $st beginning] \
            -expected_end [dict get $st expected_end] -message $message -url $url
    }

    # The status document as {active planned beginning expected_end
    # messages}, an error when it is no JSON object. Read tolerantly (the
    # header): the stamps are XEP-0082 date-times, kept as seconds.
    proc ParseStatus {body} {
        set body [string trim $body]
        if {[string index $body 0] ne "\{"
                || [catch {::tacky::core::json::parse $body} doc]
                || [catch {dict size $doc}]} {
            error "not a JSON object"
        }
        set planned [expr {[dict exists $doc planned]
            && [string is true -strict [dict get $doc planned]]}]
        set stamps {}
        foreach k {beginning expected_end} {
            set s 0
            if {[dict exists $doc $k]} {
                set us [ParseTimestamp [string trim [dict get $doc $k]]]
                if {$us ne ""} { set s [expr {$us / 1000000}] }
            }
            dict set stamps $k $s
        }
        # An object of texts by language; a bare string is the default.
        set messages {}
        if {[dict exists $doc message]} {
            set m [dict get $doc message]
            if {![catch {dict size $m} n] && $n > 0} {
                dict for {lang text} $m {
                    if {$lang ne "" && $text ne ""} { dict set messages $lang $text }
                }
            } elseif {[string trim $m] ne "" && $m ne "null"} {
                dict set messages default $m
            }
        }
        set active [expr {[dict exists $doc planned] || [dict exists $doc beginning]
            || [dict exists $doc expected_end] || [dict size $messages] > 0}]
        return [dict create active $active planned $planned \
            beginning [dict get $stamps beginning] \
            expected_end [dict get $stamps expected_end] messages $messages]
    }

    # The user's language as a BCP 47 tag: the installation's `language`
    # setting, else the locale the environment names; "" when neither says.
    method Language {} {
        set lang ""
        catch {set lang [[$client cget -owner] setting get -key language]}
        if {$lang eq ""} {
            foreach var {LC_ALL LC_MESSAGES LANG} {
                if {[info exists ::env($var)] && $::env($var) ne ""} {
                    set lang $::env($var)
                    break
                }
            }
            set lang [lindex [split $lang .@] 0]
            if {$lang in {C POSIX}} { set lang "" }
        }
        return [string map {_ -} $lang]
    }

    # The text for $lang among {tag text ...}: the tag itself (any case),
    # then one of its primary subtag, then `default`, then `en`, then the
    # first.
    proc PickMessage {messages lang} {
        if {![dict size $messages]} { return "" }
        set lang [string tolower $lang]
        set primary [lindex [split $lang -] 0]
        if {$lang ne ""} {
            dict for {k v} $messages {
                if {[string tolower $k] eq $lang} { return $v }
            }
            dict for {k v} $messages {
                if {[lindex [split [string tolower $k] -] 0] eq $primary} { return $v }
            }
        }
        foreach k {default en} {
            if {[dict exists $messages $k]} { return [dict get $messages $k] }
        }
        return [lindex [dict values $messages] 0]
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
    # Whether the server versions this account's roster as far as it has
    # shown: a roster version it handed us is stored (roster.tcl OnResult).
    # A session bound inside SASL2 (XEP-0386 Bind 2) may get no
    # post-authentication stream features, so the rosterver feature is never
    # seen there although the server versions the roster -- roster.tcl sends
    # `ver` for that case anyway -- and the line read unsupported on such a
    # server (ejabberd with mod_roster versioning on, the user's report).
    method RosterVersioned {} {
        expr {![catch {[$client store] roster_version [$client account_id]} v] && $v ne ""}
    }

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
            "RFC 6121" "Roster Versioning" [expr {"urn:xmpp:features:rosterver" in $stream
                || [$self RosterVersioned]}] "" \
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

# The callback of a status request that may outlive its module (an account
# removed while the fetch is under way): delivered only while it exists.
proc tacky_serverinfo_relay {obj method args} {
    if {[info commands $obj] eq ""} return
    $obj $method {*}$args
}
