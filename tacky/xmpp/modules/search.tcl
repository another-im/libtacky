# tacky_search - finding people: XEP-0030 service discovery on the account's
# domain, XEP-0055 Jabber Search against whatever answers it, and the
# resolution of a typed address to the JID a gateway (XEP-0100) gives it.
#
# The account's server names its services in disco#items; each one is asked
# disco#info, and the module keeps what came back: a directory (vjud on
# ejabberd, mod_vjud on Prosody, our own personal-code component), the
# gateways (XEP-0100 and the XEP-0030 registrar's gateway types), and
# anything else that advertises jabber:iq:search. That list is what a "Find
# people" screen starts from; the search itself is the form the service hands out (XEP-0004,
# or the legacy first/last/nick/email fields made into one) and the rows it
# answers with.
#
#   tacky search services -acc $acc ?-refresh 1?
#       The services discovered on the domain, one dict each:
#         jid name category type features identities
#       `identities` is every disco#info identity as {category type name},
#       in the server's order; category/type/name are the gateway identity
#       when the service has one, else the first. Empty until <Ready> has
#       run the discovery; -refresh 1 asks again.
#   tacky search form -acc $acc -service $jid -command $cb ?-onerror $ecb?
#       The service's search form as a form dict (form.tcl).
#   tacky search submit -acc $acc -service $jid -values {var value ...} \
#         ?-form $formDict? -command $cb ?-onerror $ecb?
#       Run the search. The answer is {reported {{var label} ...} rows {...}},
#       each row {jid J fields {var value ...} values {var {v ...} ...}}:
#       a multi-valued field is its values one per line in fields, and the
#       list in values. -form is the dict `form` returned (its hidden
#       FORM_TYPE rides back with it); a form made from legacy fields
#       (legacy 1) goes back as the legacy <first/> <last/> <nick/> <email/>
#       elements, not a data form. Without -form the values go as a bare
#       submit form, which every ejabberd/Prosody directory accepts.
#   tacky search listing -acc $acc -service $jid ?-name N? ?-phone P? ?-code C? \
#         -command $cb ?-onerror $ecb?
#       List the account in a people directory (docs/protocol/directory-0.md):
#       what others may find it by. A field left out or empty is not
#       listed; the listing replaces the last. Since 1.3.11 it is an
#       XEP-0077 registration (a submitted jabber:iq:register form) when
#       the service's disco#info has jabber:iq:register and the service is
#       a bare domain other than the account's own, else the deprecated
#       https://ns.another.im/directory/0 <listing/>. The answer is {}; a
#       refusal (a personal code someone else holds, a registry's field)
#       reaches -onerror with the service's text.
#   tacky search unlist -acc $acc -service $jid -command $cb ?-onerror $ecb?
#       Remove the account's listing from that directory: XEP-0077's
#       <remove/> under the same rule as listing, else directory/0's
#       <unlist/>.
#   tacky gateway resolve -acc $acc -address $text
#       (client.tcl delegates it here.) What a typed address means on this
#       account's domain: {kind jid gateway label ok error}.
#         a plausible bare JID          kind xmpp, jid lower-cased bare
#         anything else                 kind unknown, ok 0 error not-an-address
#       `label` is what a client shows for it. Resolving touches nothing:
#       the client adds the roster item itself.
#
#   tacky gateway prompt -acc $acc -jid $gateway -command $cb ?-onerror $ecb?
#       (client.tcl delegates it here.) XEP-0100's jabber:iq:gateway get:
#       {desc D prompt P}, what the gateway asks the user for.
#   tacky gateway translate -acc $acc -jid $gateway -address $text -command $cb ?-onerror $ecb?
#       The gateway's own translation of what the user typed into the JID
#       to chat with (bare, normalised); an answer outside the gateway's
#       domain is refused.
#
#   tacky gateway registration -acc $acc -jid $service -command $cb ?-onerror $ecb?
#       XEP-0077's get towards a service (a gateway, XEP-0100 4.1): what
#       registering there asks, or that the account is registered.
#       {registered 0|1 instructions T form F media {var {type data}} url U}:
#       registered is 1 when the answer carries <registered/> (XEP-0077 3.2,
#       XEP-0100 4.2); form is the service's data form, else its legacy
#       fields made into one (legacy 1), left out when it asks nothing;
#       media the XEP-0231 images its fields name (a gateway's QR code),
#       decoded and checked against their cid; url an XEP-0066 redirect.
#   tacky gateway register -acc $acc -jid $service -form $form ?-values {var val ..}? \
#         -command $cb ?-onerror $ecb?
#       XEP-0077's set: the form as `registration` gave it, filled from
#       -values, sent back as it came (a data form, or the legacy elements).
#       A result is {registered 1}; then, for a gateway (disco identity
#       category gateway), XEP-0100 4.1 steps 10 and 11: the gateway is
#       added to the roster and its presence asked for, and its subscribe
#       is approved when it comes, without asking the host.
#       An error that carries the next form in its query (XEP-0077 3.3's
#       shape: a service whose registration takes more than one round,
#       such as a login code sent once the first form is in) is
#       {registered 0 form F media M instructions T error E}, E the
#       error's text; any other error reaches -onerror.
#   tacky gateway unregister -acc $acc -jid $service -command $cb ?-onerror $ecb?
#       XEP-0077 3.2's <remove/>; on the result, for a gateway, XEP-0100
#       4.3 step 6: the gateway's roster item and its users' (every item at
#       the gateway's domain) are removed. Answers "".
#
#   tacky listen search <Services> -acc $acc
#       -services {...}   the discovered list, after every discovery.

tacky::type tacky_search {
    variable client
    # The services found on the domain: list of dicts.
    variable Services {}
    variable Discovering 0
    # The current walk: items still to be asked disco#info, as
    # {index jid name}; how many asks are out; the answers by index, so the
    # list keeps the server's order however the answers land; and a
    # generation, so an answer to a walk that was abandoned (a disconnect
    # mid-way, its timeouts still to fire) is dropped.
    variable Pending {}
    variable InFlight 0
    variable Found {}
    variable Gen 0
    # How many disco#info requests are out at once. One at a time let a
    # single silent service stall the whole walk for an iq timeout; all at
    # once is a burst the server may throttle. Eight covers a usual
    # server's whole list in one go, so the walk is written before the
    # session's bulk (a fresh device's OMEMO bundles, tens of kilobytes):
    # with four, the fifth ask of a server with five services was written
    # after them and waited five seconds behind them on a shaped stream
    # (2026-11-30), and with it the list and the gateway it names.
    typevariable CONCURRENCY 8

    option -client -readonly yes

    typevariable NS_ITEMS http://jabber.org/protocol/disco#items
    typevariable NS_INFO  http://jabber.org/protocol/disco#info
    typevariable NS_SEARCH jabber:iq:search
    typevariable NS_DATA  jabber:x:data

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
    }

    destructor {
        catch {$client bus unsubscribe $self}
    }

    method OnReady {args} {
        $self Discover
    }

    method OnDisconnect {args} {
        set Discovering 0
        incr Gen
    }

    # -- discovery --------------------------------------------------------

    tackymethod services {args} {
        if {[dict exists $args -refresh] && [dict get $args -refresh]} {
            $self Discover 1
        }
        return $Services
    }

    # $fresh: the services asked again (a refresh), not answered from what
    # another module had them say this session (disco ask).
    variable Fresh 0
    method Discover {{fresh 0}} {
        if {$Discovering} return
        set Discovering 1
        set Fresh $fresh
        set Found {}
        set Pending {}
        set InFlight 0
        incr Gen
        set domain [jid domain [$client cget -jid]]
        # Every page of the domain's listing (disco collect follows XEP-0059).
        $client disco collect $domain "" [mymethod OnItems $Gen] \
            [mymethod OnItemsFailed $Gen] 0
    }

    method OnItemsFailed {gen message} {
        if {$gen != $Gen} return
        set Discovering 0
    }

    method OnItems {gen items} {
        if {$gen != $Gen} return
        set Pending {}
        set i 0
        foreach it $items {
            if {[dict get $it node] eq ""} {
                lappend Pending [list [incr i] [dict get $it jid] [dict get $it name]]
            }
        }
        $self InfoNext
    }

    # Keep CONCURRENCY asks in flight until the queue is empty; the walk is
    # over when the last one has answered.
    method InfoNext {} {
        while {[llength $Pending] && $InFlight < $CONCURRENCY} {
            set Pending [lassign $Pending next]
            lassign $next idx ij name
            incr InFlight
            ::tacky::disco::ask $client $ij [mymethod OnInfo $Gen $idx $ij $name] -fresh $Fresh
        }
        if {[llength $Pending] || $InFlight > 0} return
        set Services {}
        foreach idx [lsort -integer [dict keys $Found]] {
            lappend Services [dict get $Found $idx]
        }
        set Discovering 0
        $client emit search <Services> -services $Services
    }

    method OnInfo {gen idx ij name stanza} {
        if {$gen != $Gen} return
        incr InFlight -1
        if {[xsearch $stanza -get @type] eq "result"} {
            set identities {}
            xsearch $stanza query identity -script identity {
                lappend identities [dict create \
                    category [xsearch $identity -get @category] \
                    type [xsearch $identity -get @type] \
                    name [xsearch $identity -get @name]]
            }
            # The gateway identity speaks for a service that has one (a
            # gateway is also a conference, a pubsub service...); else the
            # first identity does, as before.
            set main ""
            foreach identity $identities {
                if {[dict get $identity category] eq "gateway"} { set main $identity; break }
            }
            if {$main eq ""} { set main [lindex $identities 0] }
            set category ""
            set type_ ""
            if {$main ne ""} {
                set category [dict get $main category]
                set type_ [dict get $main type]
                if {[dict get $main name] ne ""} { set name [dict get $main name] }
            }
            set features [lsort [xsearch $stanza query feature -gather @var]]
            dict set Found $idx [dict create jid $ij name $name \
                category $category type $type_ features $features \
                identities $identities]
        }
        $self InfoNext
    }

    # The discovered service with this JID, or "".
    method Service {ij} {
        foreach s $Services {
            if {[string equal -nocase [dict get $s jid] $ij]} { return $s }
        }
        return ""
    }

    # -- the form -----------------------------------------------------------

    method form {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client search form $opts(-command) $opts(-onerror)]
        set service [dict get $args -service]
        $client iq request -type get -to $service \
            -payload [j query -ns $NS_SEARCH] \
            -command [mymethod OnForm $opts(-command) $opts(-onerror)]
    }

    method OnForm {command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            $self Fail $onerror $stanza "The directory did not answer"
            return
        }
        set query [xsearch $stanza query -ns $NS_SEARCH -get node]
        if {$query eq ""} {
            $self Fail $onerror "" "The directory answered without a form"
            return
        }
        set x [xsearch $query x -ns $NS_DATA -get node]
        set legacy 0
        if {$x eq ""} {
            set x [LegacyForm $query]
            set legacy 1
        }
        set form [::tacky::forms::parse $x]
        # Made from legacy fields: the answers go back the same way.
        if {$legacy} { dict set form legacy 1 }
        if {$command ne ""} { {*}$command $form }
    }

    # XEP-0055 without data forms: <first/> <last/> <nick/> <email/> as empty
    # children of the query, made into the same shape as a real form.
    proc LegacyForm {query} {
        set labels {first "First name" last "Family name" nick Nickname email E-mail}
        set instructions [string trim [xsearch $query instructions -get body]]
        j x -ns jabber:x:data -type form {
            if {$instructions ne ""} { j instructions -body $instructions }
            foreach child [dict get $query children] {
                set ctag [dict get $child tag]
                if {$ctag ni {first last nick email}} continue
                j field -var $ctag -type text-single -label [dict get $labels $ctag]
            }
        }
    }

    # -- the search -----------------------------------------------------------

    method submit {args} {
        array set opts {-command "" -onerror "" -form "" -values {}}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client search submit $opts(-command) $opts(-onerror)]
        set service [dict get $args -service]
        set values $opts(-values)
        if {$opts(-form) ne "" && [dict getdef $opts(-form) legacy 0]} {
            # XEP-0055 2.1 without data forms: the criteria as the query's
            # own <first/> <last/> <nick/> <email/>, only those, only filled.
            set form [::tacky::forms::apply $opts(-form) $values]
            set payload [j query -ns $NS_SEARCH {
                foreach f [dict get $form fields] {
                    set var [dict get $f var]
                    set val [lindex [dict get $f value] 0]
                    if {$var ni {first last nick email} || $val eq ""} continue
                    j $var -body $val
                }
            }]
            $client iq request -type set -to $service -payload $payload \
                -command [mymethod OnResult $opts(-command) $opts(-onerror)]
            return
        }
        if {$opts(-form) ne ""} {
            set form [::tacky::forms::apply $opts(-form) $values]
            # A field left blank is no criterion: the directory would match
            # it against an empty string, or refuse the query.
            set fields {}
            foreach f [dict get $form fields] {
                if {[dict get $f type] eq "hidden" || [join [dict get $f value] ""] ne ""} {
                    lappend fields $f
                }
            }
            dict set form fields $fields
            set x [::tacky::forms::serialize $form]
        } else {
            set x [j x -ns $NS_DATA -type submit {
                j field -var FORM_TYPE -type hidden { j value -body jabber:iq:search }
                foreach {var val} $values {
                    if {$val eq ""} continue
                    j field -var $var { j value -body $val }
                }
            }]
        }
        $client iq request -type set -to $service \
            -payload [j query -ns $NS_SEARCH { j #as-is $x }] \
            -command [mymethod OnResult $opts(-command) $opts(-onerror)]
    }

    method OnResult {command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            $self Fail $onerror $stanza "The search failed"
            return
        }
        set query [xsearch $stanza query -ns $NS_SEARCH -get node]
        set reported {}
        set rows {}
        set x [xsearch $query x -ns $NS_DATA -get node]
        if {$x ne ""} {
            xsearch $x reported field -script f {
                set var [xsearch $f -get @var]
                set label [xsearch $f -get @label]
                if {$label eq ""} { set label $var }
                lappend reported [list $var $label]
            }
            xsearch $x item -script item {
                set fields {}
                set allValues {}
                set rowJid ""
                xsearch $item field -script f {
                    set var [xsearch $f -get @var]
                    # Every <value/>: a multi-valued field (text-multi,
                    # list-multi, jid-multi) is all of them, one per line
                    # in `fields` and as a list in `values`.
                    set vals [xsearch $f value -gather body]
                    if {$var eq "jid"} { set rowJid [lindex $vals 0] }
                    lappend fields $var [join $vals \n]
                    lappend allValues $var $vals
                }
                lappend rows [dict create jid $rowJid fields $fields values $allValues]
            }
        } else {
            # Legacy result: <item jid='..'><first/>..</item>.
            set seen {}
            xsearch $query item -script item {
                set fields {}
                set allValues {}
                foreach child [dict get $item children] {
                    set ctag [dict get $child tag]
                    lappend fields $ctag [dict get $child body]
                    lappend allValues $ctag [list [dict get $child body]]
                    if {$ctag ni $seen} { lappend seen $ctag }
                }
                lappend rows [dict create jid [xsearch $item -get @jid] fields $fields values $allValues]
            }
            foreach ctag $seen { lappend reported [list $ctag $ctag] }
        }
        if {$command ne ""} {
            {*}$command [dict create reported $reported rows $rows]
        }
    }

    method Fail {onerror stanza fallback} {
        set text $fallback
        if {$stanza ne ""} {
            set err [stanza_error $stanza]
            if {[dict get $err text] ne ""} {
                set text [dict get $err text]
            } elseif {[dict get $err condition] ne "unknown"} {
                set text "$fallback ([dict get $err condition])"
            }
        }
        if {$onerror ne ""} { {*}$onerror $text }
    }

    # -- listing oneself in a people directory --------------------------------

    # directory/0, deprecated since 1.3.11: the listing for a directory
    # that does not take XEP-0077 (anotherim-server's before it did).
    typevariable NS_DIRECTORY https://ns.another.im/directory/0

    method listing {args} {
        array set opts {-command "" -onerror "" -name "" -phone "" -code ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client search listing $opts(-command) $opts(-onerror)]
        set service [dict get $args -service]
        set fields {}
        foreach k {name phone code} {
            set v [string trim $opts(-$k)]
            if {$v ne ""} { lappend fields $k $v }
        }
        $self ListingVia $service [mymethod SendListing $service $fields \
            [mymethod OnListed $opts(-command) $opts(-onerror) "The directory refused the listing"]]
    }

    method SendListing {service fields done via} {
        if {$via eq "register"} {
            set payload [j query -ns $NS_REGISTER {
                j x -ns $NS_DATA -type submit {
                    j field -var FORM_TYPE -type hidden { j value -body $NS_REGISTER }
                    foreach {k v} $fields {
                        j field -var $k { j value -body $v }
                    }
                }
            }]
        } else {
            set payload [j listing -ns $NS_DIRECTORY {
                foreach {k v} $fields { j $k -body $v }
            }]
        }
        $client iq request -type set -to $service -payload $payload -command $done
    }

    method unlist {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client search unlist $opts(-command) $opts(-onerror)]
        set service [dict get $args -service]
        $self ListingVia $service [mymethod SendUnlist $service \
            [mymethod OnListed $opts(-command) $opts(-onerror) "The directory did not remove the listing"]]
    }

    method SendUnlist {service done via} {
        if {$via eq "register"} {
            set payload [j query -ns $NS_REGISTER { j remove }]
        } else {
            set payload [j unlist -ns $NS_DIRECTORY]
        }
        $client iq request -type set -to $service -payload $payload -command $done
    }

    # CMD called with `register` when SERVICE takes the listing as XEP-0077
    # (its disco#info, asked once a session, has jabber:iq:register), else
    # with `directory`. Never `register` towards the account's own server
    # or anything but a bare domain: XEP-0077's <remove/> there cancels the
    # account itself.
    method ListingVia {service cmd} {
        if {[jid username $service] ne "" || [jid resource $service] ne ""
            || [string equal -nocase [jid domain $service] [jid domain [$client cget -jid]]]} {
            {*}$cmd directory
            return
        }
        ::tacky::disco::ask $client $service [mymethod OnListingInfo $cmd]
    }

    method OnListingInfo {cmd stanza} {
        set via directory
        if {[xsearch $stanza -get @type] eq "result"
            && $NS_REGISTER in [xsearch $stanza query feature -gather @var]} {
            set via register
        }
        {*}$cmd $via
    }

    method OnListed {command onerror fallback stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            $self Fail $onerror $stanza $fallback
            return
        }
        if {$command ne ""} { {*}$command {} }
    }

    # -- addresses ----------------------------------------------------------

    # `gateway resolve`: what a typed address means here. Pure: the roster is
    # not touched, and the answer is a dict whether or not it can be used.
    tackymethod Resolve {args} {
        set address [string trim [dict get $args -address]]
        set r [dict create kind unknown jid "" gateway "" label $address ok 0 error ""]

        # A plausible bare JID is plain XMPP.
        if {[jid valid $address] && [jid username $address] ne ""
            && [jid resource $address] eq "" && [jid query $address] eq ""
            && [string match *.* [jid domain $address]]} {
            set bare [jid norm $address]
            dict set r kind xmpp
            dict set r jid $bare
            dict set r label $bare
            dict set r ok 1
            return $r
        }

        dict set r error not-an-address
        return $r
    }

    # -- XEP-0100 jabber:iq:gateway: the gateway's own address translation --
    #
    # `gateway prompt` (client.tcl delegates it here): what the gateway asks
    # for, {desc D prompt P} -- the explanation and the field's name ("" for
    # what it did not say). `gateway translate`: the user's input (an ICQ
    # number, a phone number, a legacy address) sent back in <prompt/>, and
    # the JID the gateway answers, which must be at the gateway's own domain
    # or below it: a gateway names its own users, never someone else's.

    typevariable NS_GATEWAY jabber:iq:gateway

    method GatewayPrompt {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client search GatewayPrompt \
                $opts(-command) $opts(-onerror)]
        set gw [dict get $args -jid]
        $client iq request -type get -to $gw -payload [j query -ns $NS_GATEWAY] \
            -command [mymethod OnGatewayPrompt $opts(-command) $opts(-onerror)]
    }

    method OnGatewayPrompt {command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            $self Fail $onerror $stanza "The gateway does not translate addresses"
            return
        }
        set q [xsearch $stanza query -ns $NS_GATEWAY -get node]
        if {$q eq ""} {
            $self Fail $onerror "" "The gateway answered without a prompt"
            return
        }
        if {$command ne ""} {
            {*}$command [dict create desc [string trim [xsearch $q desc -get body]] \
                prompt [string trim [xsearch $q prompt -get body]]]
        }
    }

    method GatewayTranslate {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client search GatewayTranslate \
                $opts(-command) $opts(-onerror)]
        set gw [dict get $args -jid]
        set address [string trim [dict get $args -address]]
        if {$address eq ""} { error "gateway translate: -address is empty" }
        $client iq request -type set -to $gw \
            -payload [j query -ns $NS_GATEWAY { j prompt -body $address }] \
            -command [mymethod OnGatewayTranslate $gw $opts(-command) $opts(-onerror)]
    }

    method OnGatewayTranslate {gw command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            $self Fail $onerror $stanza "The gateway could not translate the address"
            return
        }
        set q [xsearch $stanza query -ns $NS_GATEWAY -get node]
        # <jid/> in XEP-0100 6.3; older gateways answered in <prompt/>.
        set out ""
        if {$q ne ""} {
            set out [string trim [xsearch $q jid -get body]]
            if {$out eq ""} { set out [string trim [xsearch $q prompt -get body]] }
        }
        if {$out eq "" || ![jid valid $out] || [jid resource $out] ne ""} {
            $self Fail $onerror "" "The gateway answered no address"
            return
        }
        set out [jid norm $out]
        set gwDomain [string tolower [jid domain $gw]]
        set domain [jid domain $out]
        if {$domain ne $gwDomain && ![string match *.$gwDomain $domain]} {
            jlog warn "gateway $gw translated to $out, outside its domain; refused"
            $self Fail $onerror "" "The gateway answered an address that is not its own"
            return
        }
        if {$command ne ""} { {*}$command $out }
    }

    # -- XEP-0077 towards a service: a gateway's registration (XEP-0100 4) --
    #
    # The header has the contract. The form parsing and the answer's shape
    # are forms.tcl's, shared with an account's registration (register.tcl).

    typevariable NS_REGISTER jabber:iq:register
    typevariable NS_BOB urn:xmpp:bob

    # The service a gateway method may address: a remote service's domain
    # JID, never the account's own server or an account (a user's bare or
    # full JID). A <remove/> to our own domain or bare JID is byte for byte
    # account unregister's and deletes the account; a register set to it
    # is an in-band password change behind the account module (AUDIT
    # 2026-10-25 #2). Raises before anything is sent.
    method GatewayTarget {verb raw} {
        set raw [string trim $raw]
        if {$raw eq "" || ![jid valid $raw] || [catch {jid norm $raw} gw]} {
            error "gateway $verb: \"$raw\" is not a service address"
        }
        set own [$client cget -jid]
        if {[jid username $gw] ne ""
                || ($own ne "" && [::jid::Compared [jid domain $gw]] eq [::jid::Compared [jid domain $own]])} {
            error "gateway $verb: $gw is not a remote service"
        }
        return $gw
    }

    # Callers asking one service while its answer is out share the one
    # request: the host asked telegram.another.im 22 times within 0.7 s
    # (an Android log of 2026-11-03, 06:25:57.9-58.6).
    variable RegAsking {}
    method GatewayRegistration {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client search GatewayRegistration \
                $opts(-command) $opts(-onerror)]
        set gw [$self GatewayTarget registration [dict get $args -jid]]
        set first [expr {![dict exists $RegAsking $gw]}]
        dict lappend RegAsking $gw [list $opts(-command) $opts(-onerror)]
        if {!$first} return
        $client iq request -type get -to $gw -payload [j query -ns $NS_REGISTER] \
            -command [mymethod OnRegistrations $gw]
    }

    method OnRegistrations {gw stanza} {
        set waiters [dict getdef $RegAsking $gw {}]
        dict unset RegAsking $gw
        foreach w $waiters {
            lassign $w command onerror
            if {[catch {$self OnRegistration $command $onerror $stanza} err]} {
                jlog error "gateway registration $gw: an answer's handler failed: $err"
            }
        }
    }

    method OnRegistration {command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            $self Fail $onerror $stanza "The service does not register accounts"
            return
        }
        set q [xsearch $stanza query -ns $NS_REGISTER -get node]
        if {$q eq ""} {
            $self Fail $onerror "" "The service answered without a registration form"
            return
        }
        if {$command ne ""} { {*}$command [$self RegistrationOf $stanza $q] }
    }

    # {registered instructions form media url} of a jabber:iq:register
    # query; form left out when it asks nothing.
    method RegistrationOf {stanza q} {
        # The redirect (XEP-0066) only when it is a web page: a service's
        # javascript: or file: url never reaches a host.
        set url [string trim [xsearch $q x -ns jabber:x:oob url -get body]]
        if {![regexp -nocase {^https?://[^\s]+$} $url]} { set url "" }
        set out [dict create registered [expr {[xsearch $q registered -get node] ne ""}] \
            instructions [string trim [xsearch $q instructions -get body]] media {} \
            url $url]
        set legacy [expr {[xsearch $q x -ns $NS_DATA -get node] eq ""}]
        set form [::tacky::forms::parse [::tacky::forms::fromRegister $q]]
        if {![llength [dict get $form fields]]} { return $out }
        if {$legacy} { dict set form legacy 1 }
        if {[dict get $out instructions] eq "" && [dict exists $form instructions]} {
            dict set out instructions [dict get $form instructions]
        }
        dict set out form $form
        # Inline images the form names by cid (a QR code), inside the query
        # or beside it in the iq: only bytes that hash to their cid, capped.
        set mediaFields [::tacky::forms::mediaMap $form]
        set media {}
        foreach d [concat [xsearch $q data -ns $NS_BOB] [xsearch $stanza data -ns $NS_BOB]] {
            set cid [xsearch $d -get @cid]
            if {![dict exists $mediaFields $cid]} continue
            if {[catch {::tacky::bob::check $cid [dict get $d body] [form_media_max]} bytes]} {
                jlog warn "gateway registration: <data cid='$cid'> dropped: $bytes"
                continue
            }
            # A raster picture only: an image/svg+xml (script) or any other
            # type a host might hand a webview is dropped.
            set type [string tolower [string trim [xsearch $d -get @type]]]
            if {$type ni {image/png image/jpeg image/gif image/webp}} {
                jlog warn "gateway registration: <data cid='$cid'> of type '$type' dropped"
                continue
            }
            dict set media [dict get $mediaFields $cid] \
                [dict create type $type data [binary encode base64 $bytes]]
        }
        dict set out media $media
        return $out
    }

    method GatewayRegister {args} {
        array set opts {-command "" -onerror "" -values {}}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client search GatewayRegister \
                $opts(-command) $opts(-onerror)]
        set gw [$self GatewayTarget register [dict get $args -jid]]
        set form [::tacky::forms::apply [dict get $args -form] $opts(-values)]
        set why [::tacky::forms::validate $form]
        if {$why ne ""} { error "gateway register: $why" }
        $client iq request -type set -to $gw -payload [::tacky::forms::toRegister $form] \
            -command [mymethod OnRegister $gw $opts(-command) $opts(-onerror)]
    }

    method OnRegister {gw command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "result"} {
            $self Linked $gw
            if {$command ne ""} { {*}$command [dict create registered 1] }
            return
        }
        # XEP-0077 3.3's shape: the next form in the error's query.
        set q [xsearch $stanza query -ns $NS_REGISTER -get node]
        if {$q ne ""} {
            set next [$self RegistrationOf $stanza $q]
            if {[dict exists $next form]} {
                dict set next registered 0
                dict set next error [stanza_error_text $stanza]
                if {$command ne ""} { {*}$command $next }
                return
            }
        }
        $self Fail $onerror $stanza "The service refused the registration"
    }

    # XEP-0100 4.1 steps 10 and 11, once registered with a gateway (here or
    # by its ad-hoc register command, adhoc.tcl): the gateway in the roster
    # with its presence asked for, and its own subscribe approved ahead.
    # Nothing for a service that is no gateway, nor for a JID with a node
    # or a resource, whatever its disco#info says: a gateway's address is a
    # hostname (XEP-0100 6.1), as GatewayTarget has it, and an ad-hoc
    # `register` (adhoc.tcl) may come from anyone. A user's JID claiming a
    # gateway identity would otherwise enter the roster with a subscribe,
    # and a server keying the roster by bare JID (ejabberd) lays it over
    # that user's own item.
    method Linked {gw} {
        if {[$client kind] ne "client"} return
        if {[jid username $gw] ne "" || [jid resource $gw] ne ""} {
            jlog inform "gateway $gw: registered, but a gateway's address is a hostname; roster left alone"
            return
        }
        $self IfGateway $gw [mymethod LinkedGateway $gw]
        # The rooms of it a join was refused (bookmarks GatewayBack).
        $client bus publish search:<Linked> -jid $gw
    }

    # {*}$yes when $gw is a gateway: by the domain's discovery when it
    # listed $gw, else by asking it (roster IfGateway).
    method IfGateway {gw yes} {
        set svc [$self Service $gw]
        if {$svc ne ""} {
            foreach id [dict get $svc identities] {
                if {[dict getdef $id category ""] eq "gateway"} { {*}$yes; return }
            }
            if {[dict get $svc category] eq "gateway"} { {*}$yes }
            return
        }
        $client roster IfGateway $gw $yes {}
    }

    method LinkedGateway {gw} {
        $client roster Expect -jid $gw
        if {[$client roster subscription -jid $gw] in {to both}} return
        set svc [$self Service $gw]
        set nameArgs {}
        if {$svc ne "" && [dict get $svc name] ne ""} { lappend nameArgs -name [dict get $svc name] }
        $client roster add -jid $gw {*}$nameArgs
    }

    method GatewayUnregister {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client search GatewayUnregister \
                $opts(-command) $opts(-onerror)]
        set gw [$self GatewayTarget unregister [dict get $args -jid]]
        $client iq request -type set -to $gw -payload [j query -ns $NS_REGISTER { j remove }] \
            -command [mymethod OnUnregister $gw $opts(-command) $opts(-onerror)]
    }

    method OnUnregister {gw command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            $self Fail $onerror $stanza "The service did not remove the registration"
            return
        }
        $self Unlinked $gw
        if {$command ne ""} { {*}$command "" }
    }

    # XEP-0100 4.3 step 6: the gateway and its users leave the roster.
    method Unlinked {gw} {
        if {[$client kind] ne "client"} return
        $self IfGateway $gw [mymethod UnlinkedGateway $gw]
    }

    method UnlinkedGateway {gw} {
        foreach item [$client roster get] {
            set j [dict get $item jid]
            set at [string first @ $j]
            if {$j eq $gw || ($at > 0 && [string range $j $at+1 end] eq $gw)} {
                $client roster remove -jid $j
            }
        }
    }
}
