# taco_search - finding people: XEP-0030 service discovery on the account's
# domain, XEP-0055 Jabber Search against whatever answers it, and the
# resolution of a typed address to the JID a gateway (XEP-0100) gives it.
#
# The account's server names its services in disco#items; each one is asked
# disco#info, and the module keeps what came back: a directory (vjud on
# ejabberd, mod_vjud on Prosody, our own personal-code component), the
# gateways (identity gateway/sip and the like; XEP-0100
# and the XEP-0030 registrar's gateway types), and anything else that
# advertises jabber:iq:search. That list is what a "Find people" screen
# starts from; the search itself is the form the service hands out (XEP-0004,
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
#   tacky gateway resolve -acc $acc -address $text
#       (client.tcl delegates it here.) What a typed address means on this
#       account's domain: {kind jid gateway label ok error}.
#         +digits (spaces, dashes, dots and parentheses dropped; E.164)
#                                      kind sip, jid <E.164>@<sip gateway>;
#                                      ok 0 error no-gateway without one
#         any address at a discovered gateway
#                                      kind sip, jid as typed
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
#   tacky listen search <Services> -acc $acc
#       -services {...}   the discovered list, after every discovery.

snit::type taco_search {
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
    # once is a burst the server may throttle.
    typevariable CONCURRENCY 4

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
            $self Discover
        }
        return $Services
    }

    method Discover {} {
        if {$Discovering} return
        set Discovering 1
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
            $client iq request -type get -to $ij \
                -payload [j query -ns $NS_INFO] \
                -command [mymethod OnInfo $Gen $idx $ij $name]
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

    # The first discovered gateway of this type (sip), or "".
    method Gateway {type_} {
        foreach s $Services {
            if {[dict get $s category] eq "gateway" && [dict get $s type] eq $type_} {
                return $s
            }
        }
        return ""
    }

    # -- the form -----------------------------------------------------------

    method form {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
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

    # -- addresses ----------------------------------------------------------

    # `gateway resolve`: what a typed address means here. Pure: the roster is
    # not touched, and the answer is a dict whether or not it can be used.
    tackymethod resolve {args} {
        set address [string trim [dict get $args -address]]
        set r [dict create kind unknown jid "" gateway "" label $address ok 0 error ""]

        # A telephone number: + and digits once spaces, dashes, dots and
        # parentheses are dropped (E.164 is what mod_jingle dials).
        set digits [string map {" " "" - "" . "" ( "" ) ""} $address]
        if {[regexp {^\+?[0-9]{3,15}$} $digits]} {
            # Not in an expr: there "+digits" is a number and loses its sign.
            set e164 $digits
            if {[string index $digits 0] ne "+"} { set e164 +$digits }
            dict set r label "$address by telephone"
            set sip [$self Gateway sip]
            if {$sip ne ""} {
                dict set r kind sip
                dict set r gateway [dict get $sip jid]
                dict set r jid "$e164@[dict get $sip jid]"
                dict set r ok 1
                return $r
            }
            dict set r kind sip
            dict set r error no-gateway
            return $r
        }

        # A bare JID: at a discovered gateway it is that gateway's kind;
        # anywhere else it is plain XMPP.
        if {[jid valid $address] && [jid username $address] ne ""
            && [jid resource $address] eq "" && [jid query $address] eq ""
            && [string match *.* [jid domain $address]]} {
            set bare [jid norm $address]
            set domain [jid domain $bare]
            dict set r jid $bare
            dict set r label $bare
            dict set r ok 1
            foreach type_ {sip} {
                set gw [$self Gateway $type_]
                if {$gw ne "" && [string equal -nocase [dict get $gw jid] $domain]} {
                    dict set r kind $type_
                    dict set r gateway [dict get $gw jid]
                    dict set r label [$self GatewayLabel $type_ $bare]
                    return $r
                }
            }
            dict set r kind xmpp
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

    method gateway_prompt {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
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

    method gateway_translate {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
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

    # What a client shows for a peer reached through a gateway.
    method GatewayLabel {type_ bare} {
        switch -- $type_ {
            sip { return "[jid username $bare] by telephone" }
        }
        return $bare
    }
}
