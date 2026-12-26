# XEP-0363 HTTP File Upload as a protocol: the service that takes our files
# (one probe for all who wait), a slot, a file deleted there, and a gateway's
# own service for its users.

tacky::type tacky_file_uploadservice {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes

    variable client
    variable facade

    typevariable NS         urn:xmpp:http:upload:0
    typevariable DISCO_ITEMS http://jabber.org/protocol/disco#items
    typevariable DISCO_INFO  http://jabber.org/protocol/disco#info
    variable ServiceJid  ""   ;# discovered upload component ("" = none/unknown)
    variable MaxFileSize 0    ;# bytes; 0 = unknown / no advertised limit
    variable Candidate   ""   ;# the transient service seen so far in a probe
    variable CandidateMax 0
    # Whether that service, and the one found, deletes an upload (NS_DELETE).
    variable CandidateDeletes 0
    variable Deletes 0
    typevariable NS_DELETE urn:xmpp:http:upload:delete:0
    variable Discovered  0    ;# whether discovery has been attempted this session
    variable ServiceWaiters {} ;# commands waiting on the probe in flight
    # The probe's generation: a drop starts a new one, so the answers to a
    # walk the drop cut off (iq.tcl keeps its requests across a drop) are
    # dropped instead of ending that walk with "no service" for the session.
    variable ProbeGen 0
    # Why the last probe got no answer ("" once one resolved): the words
    # of an upload failed for want of a service.
    variable ProbeError ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
    }

    # Whether the PUT into a gateway's slot at $putUrl is held to the
    # public internet (-public 1: https, no address of this device or a
    # private network, every redirect hop the same): always, unless its
    # host is the account's own server's (OwnHost), the one host trusted
    # with a private address. A name of the gateway's own is no such
    # trust: the gateway's DNS can resolve it to 127.0.0.1 or the LAN (the
    # TG5B review of 1.2.14, M1).
    method GatewayPutPublic {putUrl} {
        if {[attachment_url_host $putUrl] in $::tacky_file::GatewayHostsForTest} { return 0 }
        expr {![$facade OwnHost $putUrl]}
    }

    # Whether a gateway's slot may go to a PUT this module cannot hold to
    # the public internet: the
    # transfer backend, or a host that PUTs itself (`message upload_slot`).
    # Its host must be the gateway's domain or below, the registrable
    # domain the gateway's is under (telegram.example.org's links on
    # example.org: registrable_domain), or the account's own; never an IP
    # literal, which names no one's domain. A name check only: the
    # gateway's DNS still says where its names lead, which is why the
    # builtin backend PUTs every gateway slot public-only instead
    # (GatewayPutPublic).
    method GatewayPutHostOk {service putUrl} {
        set host [attachment_url_host $putUrl]
        if {$host in $::tacky_file::GatewayHostsForTest} { return 1 }
        if {[$facade OwnHost $putUrl]} { return 1 }
        set dom [jid domain $service]
        if {[host_is_ip_literal $host] || [host_is_ip_literal $dom]} { return 0 }
        if {[host_within $host $dom]} { return 1 }
        set reg [registrable_domain $dom]
        expr {$reg ne "" && [host_within $host $reg]}
    }

    # A gateway's slot refusal $why (OnSlotResult's words) for a file of
    # $size bytes, when it is XEP-0363's <file-too-large/>: the words the
    # upload fails with, as the gateway's advertised limit says them
    # (`file exceeds gateway limit (SIZE > MAX)`, or with no limit given
    # `file exceeds gateway limit`); "" for any other refusal.
    method GatewayTooLarge {why size} {
        if {![string match "slot refused: file-too-large*" $why]} { return "" }
        if {[regexp {max-file-size=(\d+)} $why -> max]} {
            return "file exceeds gateway limit ($size > $max)"
        }
        return "file exceeds gateway limit"
    }

    # Whether $peer, a chat's JID, is a user or a room behind a gateway
    # the account is registered with: a localpart at a domain not the
    # account's own, that domain a roster item subscribed to (to or both),
    # as XEP-0100 registration leaves it. The roster alone, no network:
    # GatewayService asks the gateway what it serves.
    method AtGateway {peer} {
        if {$peer eq "" || [$client kind] ne "client"} { return 0 }
        if {[catch {list [jid username $peer] [jid domain $peer]} parts]} { return 0 }
        lassign $parts user dom
        if {$user eq "" || $dom eq ""} { return 0 }
        if {[string equal -nocase $dom [jid domain [$client cget -jid]]]} { return 0 }
        if {[catch {$client roster subscription -jid $dom} sub]} { return 0 }
        expr {$sub in {to both}}
    }

    # The upload service of $peer behind its gateway, as {*}$cmd JID MAX:
    # the peer's own bare JID (a room's JID for a room or its occupant)
    # when its disco#info lists XEP-0363, and its max-file-size (0 for
    # none said); "" 0 when it does not, or $peer is at no gateway we are
    # registered with (AtGateway). The gateway advertises uploads on its
    # users' and rooms' JIDs only, never on its own domain, so a client
    # looking for the server's upload service among the domain's items
    # never takes the gateway for it. The disco#info
    # is the session's shared answer (disco ask), asked once.
    #
    # The gateway's own domain must say it is one first (an identity of
    # category gateway in its disco#info):
    # a subscribed bare-domain item alone is any service the user ever
    # subscribed to, and its users' files are not to go up in the clear
    # because of it. Both answers are the session's shared ones (disco ask).
    method GatewayService {peer cmd} {
        if {![$self AtGateway $peer]} {
            {*}$cmd "" 0
            return
        }
        set dom [jid domain $peer]
        if {[catch {::tacky::disco::ask $client $dom [mymethod OnGatewayDomainInfo $peer $cmd]} err]} {
            jlog debug "upload: $dom not asked: $err"
            {*}$cmd "" 0
        }
    }

    method OnGatewayDomainInfo {peer cmd stanza} {
        if {[xsearch $stanza -get @type] ne "result"
                || "gateway" ni [xsearch $stanza query identity -gather @category]} {
            {*}$cmd "" 0
            return
        }
        set bare [jid bare $peer]
        if {[catch {::tacky::disco::ask $client $bare [mymethod OnGatewayInfo $bare $cmd]} err]} {
            jlog debug "upload: $bare not asked: $err"
            {*}$cmd "" 0
        }
    }

    method OnGatewayInfo {bare cmd stanza} {
        if {[xsearch $stanza -get @type] ne "result"
                || [llength [xsearch $stanza query feature @var $NS]] == 0} {
            {*}$cmd "" 0
            return
        }
        {*}$cmd $bare [$self ReadMaxFileSize $stanza]
    }

    # A reconnect may land on a different server, so forget the discovered
    # service and re-probe lazily on the next upload. The probe the drop cut
    # off is dropped with its generation; the uploads that were waiting on
    # it ask again at once, the new probe held by the IQ module until there
    # is a session to send it on (and answered by its offline deadline if
    # none comes); else their uploads would sit `active` until the stall
    # watch failed them.
    method serviceLost {} {
        set ServiceJid ""
        set MaxFileSize 0
        set Candidate ""
        set CandidateMax 0
        set Deletes 0
        set Discovered 0
        set waiters $ServiceWaiters
        set ServiceWaiters {}
        incr ProbeGen
        foreach cmd $waiters { $self DiscoverService $cmd }
    }

    # The client is going: nobody waits for the probe any more.
    method serviceClosing {} { set ServiceWaiters {} }

    # Why the last probe found no service, "" when it was answered.
    method probeError {} { return $ProbeError }

    # The upload service as discovered this session, for a front end that
    # shows the limit: {upload J upload_max N discovered 0|1}.
    method services {args} {
        return [dict create upload $ServiceJid upload_max $MaxFileSize \
            discovered $Discovered]
    }

    # A slot, for a caller that will do the PUT itself.
    #
    # `upload` above is the whole transfer -- discover, slot, PUT, report --
    # and is what a host with a transfer backend wants. A browser is the other
    # case: it has no filesystem path to hand us and an HTTP client of its own,
    # better than any we could carry, so what it needs from here is only the
    # half that is XMPP. This is that half, and it is the same disco and the
    # same IQ; nothing about XEP-0363 is duplicated by having two doors onto
    # it.
    #
    # `-size` is the number of bytes that will actually be PUT, which for an
    # encrypted share is not the size of the file (see `message upload_slot`,
    # which is where that adjustment belongs because that is where the decision
    # to encrypt is taken).
    method slot {args} {
        array set opts {-name "" -size 0 -mime "" -command "" -onerror ""}
        array set opts $args
        $facade DropPersonal slot opts
        set opts(-onerror) [tacky_onerror $client file slot $opts(-command) $opts(-onerror)]
        set name $opts(-name)
        if {$name eq ""} {
            $self SlotFailed $opts(-onerror) "a slot needs a filename"
            return
        }
        # Nothing to share, as `upload` says of an empty file: refused before
        # anything goes out, not left to the service (one grants it).
        if {$opts(-size) == 0} {
            $self SlotFailed $opts(-onerror) "file is empty"
            return
        }
        set mime $opts(-mime)
        if {$mime eq ""} { set mime [attachment_mime $name] }
        $self DiscoverService [mymethod OnServiceForSlot \
            $name $opts(-size) $mime $opts(-command) $opts(-onerror)]
    }

    # delete_upload -url U: the account's upload service takes a file of ours
    # off again (xsf/xeps pull request 1584: the uploader's bare address
    # alone may). U is the address the upload answered, an aesgcm:// one too:
    # what goes out is its https form without the fragment, which has the
    # key. Answers "" once it is gone, which it may have been already.
    method delete_upload {args} {
        array set opts {-url "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client file delete_upload $opts(-command) $opts(-onerror)]
        set url [regsub {#.*$} [string trim $opts(-url)] {}]
        regsub -nocase {^aesgcm://} $url https:// url
        if {![regexp -nocase {^https://[^/\s]+/\S} $url]} {
            $self DeleteFailed $opts(-onerror) "not the address of an upload"
            return
        }
        $self DiscoverService [mymethod OnServiceForDelete $url $opts(-command) $opts(-onerror)]
    }

    method OnServiceForDelete {url cmd ecb serviceJid} {
        if {$serviceJid eq "" || !$Deletes} {
            $self DeleteFailed $ecb "unsupported"
            return
        }
        $client iq request -type set -to $serviceJid \
            -payload [j delete -ns $NS_DELETE -url $url] \
            -command [mymethod OnUploadDeleted $cmd $ecb]
    }

    method OnUploadDeleted {cmd ecb stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set e [stanza_error $stanza]
            if {[dict get $e condition] ni {item-not-found gone}} {
                set text [string trim [regsub -all {\s+} [dict get $e text] " "]]
                $self DeleteFailed $ecb "delete refused: [dict get $e condition][if {$text ne ""} {string cat ": [string range $text 0 255]"}]"
                return
            }
        }
        if {$cmd ne ""} { {*}$cmd "" }
    }

    method DeleteFailed {ecb why} {
        if {$ecb eq ""} {
            jlog warn "upload delete: $why"
            return
        }
        {*}$ecb $why
    }

    method OnServiceForSlot {name size mime cmd ecb serviceJid} {
        if {$serviceJid eq ""} {
            $self SlotFailed $ecb "no upload service advertised by server"
            return
        }
        $self SlotAt $serviceJid $MaxFileSize $name $size $mime $cmd $ecb
    }

    # A slot of $serviceJid (limit $max, 0 for none) for a caller that
    # PUTs itself: `slot`'s, and `message upload_slot`'s at a chat's
    # gateway (GatewayService), whose words say "gateway limit".
    method SlotAt {serviceJid max name size mime cmd ecb {what server}} {
        if {$size == 0} {
            $self SlotFailed $ecb "file is empty"
            return
        }
        # Refused here rather than on the PUT: the server would reject it, but
        # only after the caller had sent every byte.
        if {$max > 0 && $size > $max} {
            $self SlotFailed $ecb "file exceeds $what limit ($size > $max)"
            return
        }
        if {$mime eq ""} { set mime [attachment_mime $name] }
        $self RequestSlot $serviceJid $name $size $mime \
            [mymethod OnSlotForCaller $cmd $ecb $max [if {$what eq "gateway"} {string cat $serviceJid}] $mime]
    }

    # A gateway's slot for a host that PUTs itself ($gateway the service):
    # one on a host of neither the gateway's domain nor ours is refused
    # (GatewayPutHostOk), the host's own PUT being no public-only one.
    # `content_type` is the type the slot was asked for,
    # the Content-Type the host's PUT states: an encrypted file's slot
    # asks application/octet-stream (`message upload_slot`), not the
    # file's own type.
    method OnSlotForCaller {cmd ecb max gateway mime slot} {
        lassign $slot putUrl getUrl headers why
        if {$putUrl eq "" || $getUrl eq ""} {
            $self SlotFailed $ecb [if {$why ne ""} {string cat $why} else {string cat "server returned no slot"}]
            return
        }
        if {$gateway ne "" && ![$self GatewayPutHostOk $gateway $putUrl]} {
            $self SlotFailed $ecb "slot refused: a PUT host of neither the gateway nor the server"
            return
        }
        if {$cmd eq ""} return
        {*}$cmd [dict create put_url $putUrl get_url $getUrl \
            headers $headers max_file_size $max content_type $mime]
    }

    # A slot request has no transfer behind it, so there is no `file <Update>`
    # to carry a failure and the caller's own error leg is the only report.
    method SlotFailed {ecb why} {
        if {$ecb eq ""} {
            jlog warn "upload slot: $why"
            return
        }
        {*}$ecb $why
    }

    method RequestSlot {serviceJid filename size mime cmd} {
        $client iq request -type get -to $serviceJid \
            -payload [j request -ns $NS \
                -filename $filename -size $size -content-type $mime] \
            -command [mymethod OnSlotResult $cmd]
    }

    # The answer to a slot request, as {putUrl getUrl headers ""}, or
    # {"" "" {} WHY} when there is none. WHY is what the host's error
    # reads (the schema's notes on `file slot`): `slot refused: CONDITION`
    # with the stanza error's condition (`unknown` when it names none) and
    # the service's text after it (`: TEXT`) when it sent one, and
    # for XEP-0363 §5's <file-too-large/> the service's limit after it,
    # `slot refused: file-too-large max-file-size=N`, when it says one.
    method OnSlotResult {cmd stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set why "slot refused: [dict get [stanza_error $stanza] condition]"
            set tooLarge [xsearch $stanza error file-too-large -ns $NS -get node]
            if {$tooLarge ne ""} {
                set why "slot refused: file-too-large"
                set max [string trim [xsearch $tooLarge max-file-size -get body]]
                if {[::tacky::xmpp::isint $max] && $max >= 0} {
                    append why " max-file-size=$max"
                }
            } else {
                # The service's own words, on one line: what is full, and how
                # full (a quota's <resource-constraint/>).
                set text [string trim [regsub -all {\s+} [dict get [stanza_error $stanza] text] " "]]
                if {$text ne ""} { append why ": [string range $text 0 255]" }
            }
            {*}$cmd [list "" "" {} $why]
            return
        }
        set putUrl [xsearch $stanza slot put -get @url]
        set getUrl [xsearch $stanza slot get -get @url]
        # XEP-0363 §4.1: both URLs are HTTPS. A plain http slot would send the
        # file and its Authorization header in the clear, and an encrypted
        # share of it becomes an aesgcm:// link its recipients fetch as
        # https:// from a plain port.
        foreach u [list $putUrl $getUrl] {
            if {![string match -nocase https://* $u]} {
                # Scheme and host only: a slot's path and query are often
                # its capability (a signed token).
                jlog warn "upload slot: refused, not an https URL: [log_url $u]"
                {*}$cmd [list "" "" {} "slot refused: not an https URL"]
                return
            }
        }
        set headers {}
        # XEP-0363 §4.2 allows three header names; anything else a slot
        # names is dropped, so a service cannot make the client send
        # arbitrary headers to the upload URL. The values lose any newline,
        # as §4.2 requires of the client.
        xsearch $stanza slot put header -script h {
            set n [xsearch $h -get @name]
            set v [string map {\r "" \n ""} [xsearch $h -get body]]
            if {[string tolower $n] in {authorization cookie expires}} {
                lappend headers $n $v
            }
        }
        {*}$cmd [list $putUrl $getUrl $headers ""]
    }

    # Uploads started before the probe finishes queue behind it instead of
    # each running their own disco#items plus a disco#info per component.
    method DiscoverService {cmd} {
        if {$Discovered} {
            {*}$cmd $ServiceJid
            return
        }
        lappend ServiceWaiters $cmd
        if {[llength $ServiceWaiters] > 1} return
        set Candidate ""
        set CandidateMax 0
        set domain [jid domain [$client cget -jid]]
        $client iq request -type get -to $domain \
            -payload [j query -ns $DISCO_ITEMS] \
            -command [mymethod IfProbe $ProbeGen OnDiscoItems]
    }

    # A probe answer, unless a drop has started a new probe since it was asked.
    method IfProbe {gen method args} {
        if {$gen != $ProbeGen} return
        $self $method {*}$args
    }

    method ServiceResolved {jid maxsize} {
        set ServiceJid $jid
        set MaxFileSize $maxsize
        set Deletes [expr {$jid ne "" && $CandidateDeletes}]
        set Discovered 1
        set ProbeError ""
        set waiters $ServiceWaiters
        set ServiceWaiters {}
        foreach cmd $waiters { {*}$cmd $ServiceJid }
    }

    method OnDiscoItems {stanza} {
        # No answer (the IQ's own deadline, a refusal): the domain itself
        # is still asked (an upload service on the VirtualHost needs no item),
        # but what is not found is not kept for the session: a timeout read as
        # "no items" would fail every upload "no upload service" until the
        # next reconnect. The waiters hear "" and
        # say why (OnDomainInfo).
        if {[xsearch $stanza -get @type] eq "error"} {
            set ProbeError [dict get [stanza_error $stanza] condition]
            set domain [jid norm [jid domain [$client cget -jid]]]
            $client iq request -type get -to $domain \
                -payload [j query -ns $DISCO_INFO] \
                -command [mymethod IfProbe $ProbeGen OnDomainInfo $domain]
            return
        }
        # The account's domain is probed first: Prosody's
        # mod_http_file_share (and other servers' upload modules) may sit on
        # the VirtualHost itself, which no disco#items lists (Conversations,
        # Gajim and Fluux read it too).
        set domain [jid domain [$client cget -jid]]
        set items [list [jid norm $domain]]
        xsearch $stanza query item -script it {
            set ij [xsearch $it -get @jid]
            if {$ij ne "" && [jid norm $ij] ni $items} { lappend items $ij }
        }
        $self ProbeNext $items
    }

    # The domain's disco#info after a disco#items that failed: its upload
    # service resolves the probe; none leaves nothing kept and the waiters
    # hearing "" (ProbeError says why).
    method OnDomainInfo {domain stanza} {
        $self Consider $domain $stanza
        if {$Candidate ne ""} {
            $self ServiceResolved $Candidate $CandidateMax
            return
        }
        set waiters $ServiceWaiters
        set ServiceWaiters {}
        foreach cmd $waiters { {*}$cmd "" }
    }

    # Probe the components one at a time until one advertises the upload
    # feature: the first is the upload service. Caches the result for the
    # rest of the session.
    method ProbeNext {items} {
        if {[llength $items] == 0 || $Candidate ne ""} {
            $self ServiceResolved $Candidate $CandidateMax
            return
        }
        set items [lassign $items first]
        $client iq request -type get -to $first \
            -payload [j query -ns $DISCO_INFO] \
            -command [mymethod IfProbe $ProbeGen OnDiscoInfo $first $items]
    }

    # A gateway (identity category gateway) is never the account's own
    # service, whatever it advertises: one that serves XEP-0363 takes
    # uploads for its own users' chats only, and the server lists it among
    # its items like any component (a gateway may advertise uploads on its
    # users' JIDs alone, not its domain, but another may not).
    method OnDiscoInfo {jidProbed rest stanza} {
        $self Consider $jidProbed $stanza
        $self ProbeNext $rest
    }

    # What $jidProbed's disco#info $stanza makes of it: the upload service
    # (Candidate) when it is the first to advertise XEP-0363, or nothing.
    method Consider {jidProbed stanza} {
        if {$Candidate eq "" && [llength [xsearch $stanza query feature @var $NS]] > 0
                && "gateway" ni [xsearch $stanza query identity -gather @category]} {
            set Candidate $jidProbed
            set CandidateMax [$self ReadMaxFileSize $stanza]
            set CandidateDeletes [expr {[llength [xsearch $stanza query feature @var $NS_DELETE]] > 0}]
        }
    }

    # XEP-0363 §3: the limit is the max-file-size of the XEP-0128 form
    # whose FORM_TYPE is urn:xmpp:http:upload:0, never of another form a
    # component's disco#info carries beside it. A FORM_TYPE field that is
    # not type='hidden' gives the form no type at all (XEP-0068 §4.3: it
    # MUST be ignored), so its max-file-size is no limit either.
    method ReadMaxFileSize {stanza} {
        set size 0
        foreach x [xsearch $stanza query x -ns jabber:x:data] {
            set formType ""
            set max ""
            foreach f [xsearch $x field] {
                switch -- [xsearch $f -get @var] {
                    FORM_TYPE {
                        if {[xsearch $f -get @type] eq "hidden"} {
                            set formType [string trim [xsearch $f value -get body]]
                        }
                    }
                    max-file-size { set max [string trim [xsearch $f value -get body]] }
                }
            }
            if {$formType eq $NS && [::tacky::xmpp::isint $max] && $max >= 0} {
                set size $max
            }
        }
        return $size
    }
}
namespace eval ::tacky_file_uploadservice { namespace path [list ::tacky_file {*}[namespace path]] }
