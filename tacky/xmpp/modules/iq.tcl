if 0 {
    To set up this module you need to give it a `-send-command` option and to call its `feed` method with incoming stanzas.
    A `-withdraw-command` (called with the id and the `to` of a request this
    module gave up on: its timeout, failAll) lets the owner take the request
    off its stream's queues, so one that waited for a link is not written
    when the link returns (the review of 2026-11-07, A-M1).

    To use this module:
    $client iq handler get|set $ns $command
    $client iq request -payload $payload -command $command -to $jid
    $client iq respond -for $stanza -payload [j query -ns ...]
    $client iq failAll $text    ;# answer every pending request with an error
    $client iq hold $stanza ?$handler?  ;# withhold a host request's refusal (XEP-0518)

    A request handler that fails answers by the rule of tacky/xmpp/fail.tcl,
    which the component's router shares: an error raised by
    ::tacky::xmpp::fail (errorcode TACKY XMPP FAIL ...) is answered with that
    stanza error and goes no further; any other error is answered
    internal-server-error and then raised on to feed's caller, as it was
    before the rule (2026-10-07), so the bug still reaches the log and the
    background error handler. A handler that answered the request itself
    before it threw is not answered twice.
}

tacky::type iq {
    # Array of incoming request handlers in the form
    # RequestHandlers($type,$ns)=$cmdPref where $cmdPref gets called like
    # {*}$cmdPref $stanza
    variable RequestHandlers

    # Array of incoming response handlers in the form
    # ResponseHandlers($jid,$id)=$cmdPref $cmdPref gets called like
    # {*}$cmdPref $stanza
    variable ResponseHandlers

    # Counter for generating unique IQ IDs. One id space per stream: a
    # module that takes over a stream another module was using (the
    # client's tier switch keeps the stream, client.tcl HandOver) is seeded
    # with that module's count (`seed`), so an answer to a request the
    # earlier module made, still on its way, meets no request of this one
    # with the same id and is dropped as unrequested rather than handed to
    # the wrong handler (the review of 2026-11-07, A-H1).
    variable idCounter 0

    # Command prefix to be invoke for sending stanzas (be that
    # requests or responses) in the form {*}$cmdPrefix $jid $stanza
    option -send-command

    # Command prefix returning our bound JID ("" before bind); used to
    # decide which senders may answer server-directed requests
    option -own-jid-command -default ""

    # Command prefix called as {*}$cmd $id $to when a request is given up
    # on before any answer came (AnswerError: its timeout, failAll, a
    # refusal): the owner takes it off its stream's queues, where a request
    # made offline waits for the link and one unacknowledged waits for a
    # replay, so the server never gets what the caller was told had failed
    # (a password change, an account removal) and a room's self-pings do
    # not pile up offline. "" asks nothing of anyone.
    option -withdraw-command -default ""

    # Milliseconds to wait for a response before answering the handler
    # ourselves. 0 waits forever.
    option -default-timeout -default 60000

    # Milliseconds a request may wait while there is no session to send it on.
    # A request made offline is buffered rather than sent, so the clock above
    # is not the right one: nothing has been asked of a server yet. But it
    # cannot be "wait for the session", either, because the session may never
    # come -- a wrong password, a host that does not resolve, a laptop that
    # stays shut -- and every request the Qt host makes carries a token it
    # waits on forever (README.md 4.5). So an offline request gets its own,
    # longer deadline, and answers with the same timeout error a refusing
    # server would have produced.
    #
    # 120s is one worst-case reconnect: a 20s connect timeout plus the 60s the
    # backoff settles on, with room for the one before it. A reconnect that
    # lands inside that window re-arms the live clock instead (see `live`), so
    # this only fires for a session that is not coming.
    option -offline-timeout -default 120000

    # Non-empty: a request is not sent but answered with this as its error
    # (cancel, undefined-condition), as soon as its caller is done -- the
    # account is disabled, and no session is coming until it is enabled
    # (client.tcl -enabled). The answers still due, cancelled with the module.
    option -refuse -default ""
    variable Refusals {}

    # Pending timers, and {timeout to id deadline} per outstanding request,
    # both keyed like ResponseHandlers. The deadline (clock milliseconds, ""
    # for a request that waits forever) is the latest a request may be
    # answered by, whatever the clocks do: its timeout plus one offline
    # deadline from when it was made. Without it a link that flapped
    # faster than either clock re-armed them for ever and the request never
    # ended.
    variable Timers
    variable Pending

    # The requests made while the host's call that asked for them ran
    # (tacky_call counts ::tacky_host_calls), or with -payable 1: only
    # their callers may be held for a payment (`hold`). Keyed like
    # ResponseHandlers.
    variable Payable

    # Requests whose refusal payment.tcl holds back for a paid retry
    # (`hold`, XEP-0518): {handler refusal} keyed like ResponseHandlers,
    # their Pending entry and clock kept. The request's own timeout, failAll
    # and the destructor answer the handler with the refusal; `unhold`
    # hands the handler back for the retry, `answerHeld` answers it now.
    variable Held

    # Whether there is a session to send on. It picks which of the two clocks
    # above a pending request is on, and switching it moves every one of them
    # (`live`): a stream that drops must not time out a request that stream
    # management will replay, and a stream that comes up must take its
    # requests off the offline clock. `held` is a session the host
    # suspended (conn suspend: the OS is freezing us): no clock runs until it
    # is resumed or closed, and the deadlines move on by the time it was held,
    # so a request does not time out on the thaw with its answer on the way.
    variable Live 0
    variable HeldSince ""

    # Requests held back while a fresh session's first stanzas go out
    # (`defer`): "" when none are, else the namespaces that are not held;
    # the held ones as {key stanza} in the order they were made.
    variable DeferExcept ""
    variable Deferred {}

    # {from id answered} of the request whose handler is running, so that a
    # handler that answered before it threw is not answered again (respond
    # sets answered when it answers that request).
    variable Current ""

    constructor args {
        $self configurelist $args
    }

    destructor {
        foreach key [array names Timers] {
            tacky::clock after cancel $Timers($key)
        }
        foreach id $Refusals { tacky::clock after cancel $id }
        # A held caller is answered: nothing else will (FABLE-REVIEW M7).
        foreach key [array names Held] {
            if {[catch {$self answerHeld $key} err]} {
                jlog warn "iq: a held request's handler threw: $err"
            }
        }
    }

    # Invoke when we receive an incoming stanza
    method feed {stanza} {
        lassign [xsearch $stanza -get {@type @id @from}] type_ id from
        set ns [xsearch $stanza 0 -get ns]

        switch -- $type_ {
            "get" -
            "set" {
                if {[info exists RequestHandlers($type_,$ns)]} {
                    set saved $Current
                    set Current [list $from $id 0]
                    set code [catch {{*}$RequestHandlers($type_,$ns) $stanza} msg opts]
                    set answered [lindex $Current 2]
                    set Current $saved
                    if {$code == 1} {
                        $self Failed $stanza $answered $msg $opts
                    } elseif {$code != 0} {
                        return -options $opts $msg
                    }
                } else {
                    # RFC 6120 8.4: a request for a namespace nobody here
                    # handles is answered service-unavailable (not
                    # feature-not-implemented, which would say we know the
                    # namespace but lack this part of it).
                    jlog debug "Unknown stanza" -stanza $stanza
                    set errorResponse [j iq -type error -id $id {
                        j error -type cancel {
                            j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                        }
                    }]
                    if {$from ne ""} {
                        dict set errorResponse attrs to $from
                    }
                    {*}$options(-send-command) $errorResponse
                }
            }
            "error" -
            "result" {
                set keys [$self AnswerKeys $from $id]
                set handler ""
                foreach key $keys {
                    if {[info exists ResponseHandlers($key)]} {
                        set handler $ResponseHandlers($key)
                        $self Forget $key
                        break
                    }
                }
                if {$handler ne ""} {
                    {*}$handler $stanza
                } else {
                    jlog debug "Unrequested response?" -stanza $stanza
                }
            }
        }
    }

    # The ResponseHandlers keys an answer from $from to $id may meet, in
    # the order feed tries them (see feed's rule, RFC 6120 8.1.2.1).
    method AnswerKeys {from id} {
        # RFC 6120 8.1.2.1: a response only counts when it comes
        # from the entity the request was addressed to.  Requests
        # with no -to (stored at ",$id") are answered by our own
        # server with no from, our bare JID, the bare domain, or
        # this session's own full JID; conversely a request to our
        # own bare JID may be answered with no from.
        set own ""
        if {$options(-own-jid-command) ne ""} {
            set own [{*}$options(-own-jid-command)]
        }
        set fromSelf [jid fromMe $from $own]
        if {!$fromSelf && $own ne "" && [jid valid $from]} {
            if {[jid resource $from] eq ""} {
                # The bare domain, compared prepared (an IDN domain
                # may be written either way).
                set fromSelf [jid matches-bare $from [jid domain $own]]
            } elseif {[jid resource $own] ne ""} {
                # This session's full JID: ejabberd answers the
                # XEP-0077 <remove/> from it. Nobody but the server
                # can write it (it stamps every other session's
                # from with that session's own resource, and the
                # resource is bound to this stream alone), so it
                # admits nothing the bare JID did not. Another of
                # our resources stays out: that is a client.
                set fromSelf [expr {[jid compared $from] eq [jid compared $own]}]
            }
        }
        set keys [list [Key $from $id]]
        if {$fromSelf} {
            lappend keys ",$id"
            if {$own ne ""} {
                lappend keys [Key [jid bare $own] $id]
            }
        }
        return $keys
    }

    # Use: $client iq take $stanza
    # The handler of the request $stanza (a result or an error) answers,
    # taken off this module as feed would take it, and not called: its
    # timer stops and feed will find nobody waiting for the answer; "" when
    # no request of ours is waiting for it. payment.tcl takes its own paid
    # retry's handler when the retry is refused again (XEP-0518, since
    # 1.3.0).
    method take {stanza} {
        set key [$self WaitingKey $stanza]
        if {$key eq ""} { return "" }
        set handler $ResponseHandlers($key)
        $self Forget $key
        return $handler
    }

    # Use: $client iq peek $stanza -> the handler $stanza would answer, ""
    # for none.
    method peek {stanza} {
        set key [$self WaitingKey $stanza]
        if {$key eq ""} { return "" }
        return $ResponseHandlers($key)
    }

    # The key of the request of ours $stanza (a result or an error)
    # answers, "" for none.
    method WaitingKey {stanza} {
        lassign [xsearch $stanza -get {@type @id @from}] type_ id from
        if {$type_ ni {result error}} { return "" }
        foreach key [$self AnswerKeys $from $id] {
            if {[info exists ResponseHandlers($key)]} { return $key }
        }
        return ""
    }

    # Use: $client iq hold $stanza ?$handler?
    # XEP-0518 (payment.tcl, since 1.3.0): $stanza, a refusal asking a
    # payment, is withheld from the request's handler, which waits for the
    # paid retry instead (`unhold`) -- but no longer than the request's own
    # timeout, when it hears $stanza after all, nor past failAll or this
    # module's end, which answer it the same. Only a request the host asked
    # for (Payable); with $handler, the request's handler is replaced by it
    # whatever made the request (the paid retry of a host's request, refused
    # again: the host's caller waits on). Answers a key for unhold and
    # answerHeld, "" when nothing was held: the refusal then goes to the
    # handler as any answer does (an internal caller -- disco, MAM paging --
    # is answered at once, FABLE-REVIEW M7).
    method hold {stanza {handler ""}} {
        set key [$self WaitingKey $stanza]
        if {$key eq ""} { return "" }
        if {$handler eq ""} {
            if {![info exists Payable($key)]} { return "" }
            set handler $ResponseHandlers($key)
        }
        unset ResponseHandlers($key)
        set Held($key) [list $handler $stanza]
        return $key
    }

    # Use: $client iq unhold $key -> the held handler, taken off with its
    # request and clock (for the paid retry to answer); "" when it was
    # answered already.
    method unhold {key} {
        if {![info exists Held($key)]} { return "" }
        set handler [lindex $Held($key) 0]
        unset Held($key)
        $self Forget $key
        return $handler
    }

    # Use: $client iq answerHeld $key: the held handler hears the refusal
    # it was held on, now (dismissed, lapsed); nothing when it was answered.
    method answerHeld {key} {
        if {![info exists Held($key)]} return
        lassign $Held($key) handler stanza
        unset Held($key)
        $self Forget $key
        {*}$handler $stanza
    }

    # A request handler threw (see the header): answer with the condition
    # ::tacky::xmpp::fail raised, or internal-server-error and raise on.
    method Failed {stanza answered msg opts} {
        if {[::tacky::xmpp::fail::is $opts]} {
            if {$answered} return
            lassign [::tacky::xmpp::fail::args $opts] cond etype text app
            if {[catch {
                ::tacky::xmpp::fail::error_node $cond -type $etype -text $text -app $app
            } err]} {
                jlog warn "iq handler failed with an unusable condition: $err" -stanza $stanza
                set err [::tacky::xmpp::fail::error_node internal-server-error]
            }
            $self respond -for $stanza -type error -payload $err
            return
        }
        if {!$answered} {
            $self respond -for $stanza -type error \
                -payload [::tacky::xmpp::fail::error_node internal-server-error]
        }
        return -options $opts $msg
    }

    # The ResponseHandlers key for an answer from $jid to $id: localpart and
    # domain are compared without case (RFC 7622), the resource as it is,
    # and an IDN domain in either spelling (A-label or U-label) as one, as
    # every other comparison of JIDs reads it (jid compared).
    proc Key {jid id} {
        if {$jid ne "" && [jid valid $jid]} { set jid [jid compared $jid] }
        return $jid,$id
    }

    # The count the ids are made from, and how to carry it on to the
    # module that takes this one's stream: `seed N` starts this module's
    # ids above N (nothing when N is below what it has given already).
    method counter {} { return $idCounter }
    method seed {n} {
        if {[string is entier -strict $n] && $n > $idCounter} { set idCounter $n }
    }

    # Registers handler for incoming iq requests of $type (= get|set) and containing a payload of $ns
    method handler {type_ ns command} {
        set RequestHandlers($type_,$ns) $command
    }

    # Unregisters handler for incoming iq requests
    method unhandler {type_ ns} {
        unset -nocomplain RequestHandlers($type_,$ns)
    }

    # Move every outstanding request onto the other clock: 1 (a session),
    # 0 (none yet, or it dropped) or held (suspended by the host). Re-arming
    # from scratch is deliberate in both directions: a request that survived
    # an outage gets the server its full response time once the stream is
    # back, and one made while up gets the full offline deadline if it goes
    # down -- each within the request's own deadline, so a flapping link
    # still ends it.
    method live {flag} {
        if {$flag ne "held"} { set flag [expr {!!$flag}] }
        if {$flag eq $Live} return
        if {$Live eq "held"} {
            # Held time is no one's: every deadline moves on by it.
            set held [expr {[tacky::clock milliseconds] - $HeldSince}]
            set HeldSince ""
            foreach key [array names Pending] {
                lassign $Pending($key) timeout to id deadline
                if {$deadline ne ""} {
                    set Pending($key) [list $timeout $to $id [expr {$deadline + $held}]]
                }
            }
        }
        set Live $flag
        if {$flag eq "held"} { set HeldSince [tacky::clock milliseconds] }
        foreach key [array names Pending] {
            $self ArmTimer $key
        }
    }

    # Whether a stream is up now: a request made now is answered, rather
    # than held for a stream that may be a while coming (groupcall gives up
    # a call it would otherwise start into nothing).
    method IsLive {} {
        return [expr {$Live eq "1"}]
    }

    method ArmTimer {key} {
        $self CancelTimer $key
        if {$Live eq "held"} return
        lassign $Pending($key) timeout _to _id deadline
        if {!$Live} {
            # Waiting for a session, not for a server.
            set timeout $options(-offline-timeout)
        }
        if {$timeout <= 0} return
        if {$deadline ne ""} {
            set timeout [expr {max(0, min($timeout, $deadline - [tacky::clock milliseconds]))}]
        }
        set Timers($key) [tacky::clock after $timeout [mymethod OnTimeout $key]]
    }

    method CancelTimer {key} {
        if {[info exists Timers($key)]} {
            tacky::clock after cancel $Timers($key)
            unset Timers($key)
        }
    }

    method Forget {key} {
        $self CancelTimer $key
        unset -nocomplain Pending($key)
        unset -nocomplain ResponseHandlers($key)
        unset -nocomplain Payable($key)
    }

    # Answer with the error stanza a refusing server would have sent, so
    # existing error branches handle it unchanged; a held request with the
    # refusal it was held on (no paid retry came in its time).
    method OnTimeout {key} {
        if {[info exists Held($key)]} {
            unset -nocomplain Timers($key)
            $self answerHeld $key
            return
        }
        $self AnswerError $key wait remote-server-timeout "No response from the server"
    }

    # Use: $client iq failAll $text
    # Answers every outstanding request's handler, once, with an error
    # (cancel, undefined-condition, $text): the account is being removed or
    # disabled and no answer is coming on this client. Not
    # service-unavailable, which callers read as a missing feature. A
    # handler that throws does not keep the others from their answer.
    # A handler answered here may ask again (the next disco#info of a
    # probe), so it goes round until nothing is left -- or, against a
    # handler that always asks again, gives up after a bound.
    method failAll {text} {
        foreach id $Refusals { tacky::clock after cancel $id }
        set Refusals {}
        # A held request (`hold`) hears the refusal it was held on.
        foreach key [array names Held] {
            if {[catch {$self answerHeld $key} err]} {
                jlog error "iq: a held request's handler threw: $err"
            }
        }
        for {set round 0} {$round < 32} {incr round} {
            set keys [lmap key [array names ResponseHandlers] {
                expr {[info exists Pending($key)] ? $key : [continue]}
            }]
            if {![llength $keys]} return
            foreach key $keys {
                if {[catch {$self AnswerError $key cancel undefined-condition $text} err]} {
                    jlog error "iq: a failed request's handler threw: $err"
                }
            }
        }
        jlog warn "iq failAll: requests still being made after $round rounds"
    }

    method Refuse {key text} {
        set Refusals [lrange $Refusals 1 end]
        $self AnswerError $key cancel undefined-condition $text
    }

    # Forget the request under $key -- the stream's copy with it, so it is
    # not written later (-withdraw-command) -- and answer its handler with
    # the error stanza its peer would have sent.
    method AnswerError {key errType condition text} {
        if {![info exists ResponseHandlers($key)]} return
        set handler $ResponseHandlers($key)
        lassign $Pending($key) _timeout to id
        $self Forget $key
        if {$options(-withdraw-command) ne ""
                && [catch {{*}$options(-withdraw-command) $id $to} err]} {
            jlog warn "iq: the request given up on was not withdrawn: $err" -id $id
        }
        set optionalFrom {}
        if {$to ne ""} {
            set optionalFrom [list -from $to]
        }
        {*}$handler [j iq {*}$optionalFrom -type error -id $id {
            j error -type $errType {
                j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text
            }
        }]
    }

    # Use: $client iq defer NSLIST ... $client iq release
    # Between the two, a request whose payload is in none of NSLIST is
    # kept back, its clock running, and written by `release` in the order
    # it was made: the client's fresh <Ready> has every module ask what it
    # needs, and only the session's must-haves (the roster, carbons, the
    # archive's catch-up) are to precede the initial presence (client.tcl
    # OnReady). A refusal to write is answered as `request` answers one.
    method defer {nsList} {
        set DeferExcept [linsert $nsList 0 -]
    }

    method release {} {
        set DeferExcept ""
        set held $Deferred
        set Deferred {}
        foreach item $held {
            lassign $item key stanza command
            if {![info exists Pending($key)]} continue
            $self Write $key $stanza $command
        }
    }

    # Use: iq request get|set -payload $payload -command $command -to $jid
    # Sends request of $type (=get|set) to $jid with $payload. If $command is specified, it will be called when we get a response
    # -timeout overrides -default-timeout for this request; 0 waits forever.
    # -payable 1 (default: whether a host's call is running, tacky_call)
    # lets a payment refusal hold its caller (`hold`); 0 never.
    # Returns the request's id (the one given, or the one made here), so the
    # caller can know the request again on the wire (client.tcl unregister
    # watches the server's ack for it).
    method request {args} {
        array set opts {-type get -command control::no-op -to ""}
        array set opts $args

        # Allow supplying custom id, otherwise fill automatically
        if {![info exists opts(-id)]} {
            set opts(-id) [incr idCounter]
        }

        # Stanzas can have no -to if they're addressed to the server
        if {$opts(-to) eq ""} {
            set optionalTo {}
        } else {
            set optionalTo [list -to $opts(-to)]
        }
        set key [Key $opts(-to) $opts(-id)]
        set ResponseHandlers($key) $opts(-command)
        if {![info exists opts(-payable)]} {
            set opts(-payable) [expr {[info exists ::tacky_host_calls] && $::tacky_host_calls > 0}]
        }
        if {$opts(-payable)} { set Payable($key) 1 } else { unset -nocomplain Payable($key) }
        if {![info exists opts(-timeout)]} {
            set opts(-timeout) $options(-default-timeout)
        }
        set deadline ""
        if {$opts(-timeout) > 0} {
            # Made while held, it is on the held time's books from the
            # start: the thaw moves it on by all of that time.
            set made [expr {$Live eq "held" ? $HeldSince : [tacky::clock milliseconds]}]
            set deadline [expr {$made + $opts(-timeout) + $options(-offline-timeout)}]
        }
        set Pending($key) [list $opts(-timeout) $opts(-to) $opts(-id) $deadline]
        if {$options(-refuse) ne ""} {
            lappend Refusals [tacky::clock after idle [mymethod Refuse $key $options(-refuse)]]
            return $opts(-id)
        }
        $self ArmTimer $key
        set _iq [j iq \
                                {*}$optionalTo \
                                -type $opts(-type) \
                                -id $opts(-id) {
                                    j #as-is $opts(-payload)
                                }]
        if {$DeferExcept ne ""
                && [dict getdef $opts(-payload) ns ""] ni [lrange $DeferExcept 1 end]} {
            lappend Deferred [list $key $_iq $opts(-command)]
            return $opts(-id)
        }
        $self Write $key $_iq $opts(-command)
        return $opts(-id)
    }

    # Write a request made under $key, or answer it as refused.
    method Write {key _iq command} {
        if {[catch {{*}$options(-send-command) $_iq} err opts_]} {
            # A request the stream refuses to write (ARG: over the
            # server's XEP-0478 limit, or past the writer's own bounds) is
            # never in flight: it is answered at once, after this call has
            # returned, as a server refusing it would, with the
            # policy-violation XEP-0478 names and the refusal's words, so
            # every caller's error branch reports it and no timeout
            # answers it a second time. Anything else is raised as before.
            # The session names one over the limit ARG TOO_LARGE (since
            # 1.2.13 that is answered too: it was raised past the
            # caller's error branch, so a bookmarks write it refused stayed
            # pending and went out on a later stream, interop #29 c1753).
            $self Forget $key
            set ec [dict get $opts_ -errorcode]
            if {[lindex $ec end] ne "ARG" && [lrange $ec end-1 end] ne {ARG TOO_LARGE}} {
                return -options $opts_ $err
            }
            set to [dict getdef [dict get $_iq attrs] to ""]
            set optionalFrom [expr {$to eq "" ? {} : [list -from $to]}]
            set answer [j iq {*}$optionalFrom -type error -id [dict get $_iq attrs id] {
                j error -type modify {
                    j policy-violation -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Not sent: $err"
                }
            }]
            tacky::clock after idle [list {*}$command $answer]
            return
        }
    }

    # A request of ours ($stanza as it was written) that the stream dropped
    # unsent when it flushed its queue (connection.tcl's sm <Refused> with
    # -too_large: a new stream's server limit smaller than the one it was
    # checked against; client.tcl OnSmRefused passes no other): answered now as
    # `Write` answers one refused at the call, policy-violation "Not sent",
    # rather than by its timeout, which a caller reads as worth another try
    # (a bookmarks write stayed pending and its row in place, interop #34
    # 0048-2). An answer or another's request is nothing here.
    method refused {stanza text} {
        if {[xsearch $stanza -get @type] ni {get set}} return
        set key [Key [xsearch $stanza -get @to] [xsearch $stanza -get @id]]
        if {![info exists Pending($key)]} return
        $self AnswerError $key modify policy-violation "Not sent: $text"
    }

    # Use: $client iq respond result|error -for $stanza -payload $payload
    # Sends response of $type (=result|error) in response to $stanza (i.e. the stanza's jid with the same id) with payload $payload
    # An empty -payload answers with a bare result (a ping, a push ack).
    tackymethod respond {args} {
        array set opts {-type result -payload ""}
        array set opts $args

        lassign [xsearch $opts(-for) -get {@from @id}] from id
        if {$Current ne "" && [lrange $Current 0 1] eq [list $from $id]} {
            lset Current 2 1
        }
        if {$from ne ""} {
            set params(-to) $from
        }
        set params(-type) $opts(-type)
        set params(-id) $id
        set answer [j iq {*}[array get params] {
            if {$opts(-payload) ne ""} { j #as-is $opts(-payload) }
        }]
        if {[catch {{*}$options(-send-command) $answer} err errOpts]} {
            # A result over the server's XEP-0478 limit is never written
            # (TOO_LARGE): the requester would wait for it until its own
            # timeout. It is told instead, with the error XEP-0478 names
            # and the refusal's words, which fit where the result did not.
            if {$opts(-type) ne "result"
                    || [lrange [dict get $errOpts -errorcode] end-1 end] ne {ARG TOO_LARGE}} {
                return -options $errOpts $err
            }
            jlog warn "a result over the server's limit answered policy-violation" -id $id -error $err
            set params(-type) error
            {*}$options(-send-command) [j iq {*}[array get params] {
                j error -type modify {
                    j policy-violation -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Not sent: $err"
                }
            }]
        }
    }
}
