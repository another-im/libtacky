# entity.tcl - the component's entity: the object a shared XEP module of
# tacky/xmpp/modules/ is given as `-client`, one per `tacky::xmpp::component`
# handle, so that the module file a client loads serves a component too.
#
# The entity interface (what a shared module may call on $client; the client's
# tacky_client, tacky/xmpp/modules/client.tcl, has the same):
#
#   $E kind                       component (the client says client)
#   $E cget -jid                  the component's domain
#   $E write NODE                 sends a stanza through the handle: its `from`
#                                 defaulted to the domain, an address not at
#                                 the domain refused (Send)
#   $E iq request -type get|set -to J -payload P ?-command CB? ?-timeout MS? ?-id ID?
#                                 CB gets the answer stanza, result or error;
#                                 no answer in time (MS, the handle's
#                                 -request-timeout by default, 0 waiting for
#                                 ever) or the stream ending first is an error
#                                 stanza <remote-server-timeout/> (type wait)
#                                 from J, as the client's iq.tcl answers its
#                                 own timeouts. No -to asks the server. Returns
#                                 the id.
#   $E iq handler get|set NS CMD  {*}CMD STANZA for an inbound iq get or set
#                                 whose payload is NS, through the handle's
#                                 router: its addressing check, and its error
#                                 rule (::tacky::xmpp::fail, tacky/xmpp/fail.tcl,
#                                 answered as that error; another throw
#                                 internal-server-error)
#   $E iq unhandler get|set NS
#   $E iq respond -for STANZA ?-type result|error? ?-payload P?
#                                 an answer to an inbound request; for an
#                                 error P is the <error/> node
#   $E bus subscribe TAG EVENT CMD | unsubscribe TAG | publish EVENT ?ARG ..?
#                                 the client's bus (modules/bus.tcl). The
#                                 entity publishes <Ready> when the stream is
#                                 ready, <Disconnect> when a ready stream ends
#                                 (or is closed), <Message> NODE and
#                                 <Presence> NODE for an inbound stanza no
#                                 host `handle` claimed (a host handler wins),
#                                 and MODULE:EVENT ARGS for every emit. A
#                                 subscriber's error is logged, not raised.
#   $E emit MODULE EVENT ?-key value ..?
#                                 the event {type module module MODULE event
#                                 EVENT key value ..} to the handle's -command
#                                 (each key without its dash)
#   $E after MS SCRIPT -> TOKEN | $E cancel TOKEN
#                                 a timer owned by the entity, on the process's
#                                 clock (tacky::clock), SCRIPT run at global
#                                 level, an error in it logged; destroy
#                                 cancels every one left
#   $E log LEVEL TEXT             debug info warn error: a `log` event
#   $E MODULE ...                 a module loaded on this entity, as `$client
#                                 caps add ..` on a client; `$E MODULE info`
#                                 is the module's describe, snit keeping
#                                 `info` for itself (tacky_client does the same)
#
# For the parts of component/ (component.tcl's `Calls across files`):
#
#   $E load NAME ?-option value ..?   the module tacky_NAME, made once with
#                                 -client $E and the options (the file
#                                 tacky/xmpp/modules/NAME.tcl sourced first
#                                 when the type is not defined yet); returns
#                                 the module's command. A second load of a
#                                 loaded module returns it as it is.
#   $E modules                    the names loaded, in load order
#
# destroy destroys the modules (the last loaded first), then cancels the
# entity's timers; the handle's own timers are the handle's.
#
# A shared module file stands on what this file and tacky::xmpp give: snit,
# j, xsearch, jid, ::tacky::forms, ::tacky::bob, ::tacky::xmpp::fail,
# ::tacky::xmpp::stanza_error and the bus type, and `tackymethod` (the client's
# macro when the client is loaded, else the plain one below). Not the client's
# globals (jlog, stanza_error, tacky emit, the store): it logs and emits
# through the entity.

package require tacky::core::type
package require tacky::core::clock
package require tacky::xmpp
package require tacky::crypto

namespace eval ::tacky::xmpp::component::entity {
    variable ModulesDir [file normalize [file join [file dirname [info script]] .. modules]]
    variable Tn 0
}

if {[info commands ::tacky_client_bus] eq ""} {
    uplevel #0 [list source [file join $::tacky::xmpp::component::entity::ModulesDir bus.tcl]]
}

# A shared module may declare its host-facing methods with `tackymethod`
# (tacky/xmpp/client/client.tcl). Without the client here, the macro is the
# method itself, with the -command and -onerror of the client's: the result
# to -command, an error to -onerror or raised.
apply {{} {
    if {[info commands ::tacky::type::kw::tackymethod] ne ""} return
    tacky::type::macro tackymethod {name arglist body} {
        method $name $arglist [string map [list %BODY% $body] {
            set _code [catch {%BODY%} _result _opts]
            if {$_code == 2 && [dict get $_opts -code] == 1} {
                set _code 1
                dict set _opts -code 1
                dict set _opts -level 0
            }
            if {$_code == 1} {
                if {[dict exists $args -command] && [dict exists $args -onerror]} {
                    {*}[dict get $args -onerror] $_result
                    return
                }
                return -options $_opts $_result
            }
            if {[dict exists $args -command]} {
                {*}[dict get $args -command] $_result
                return
            }
            return -options $_opts $_result
        }]
    }
}}

# The router calls a handler with the handle first; a module's handler takes
# the stanza alone. This is where the package answers a request by itself, so
# it is here that the host's -answer-policy is asked first.
proc ::tacky::xmpp::component::entity::Handler {cmd H node} {
    set policy [::tacky::xmpp::component::Opt $H answer_policy]
    if {$policy ne ""} {
        Ask $policy $H $node
        if {![::tacky::xmpp::component::Exists $H]} return
    }
    tailcall {*}$cmd $node
}

# {*}POLICY H FROM TO NS TYPE -> serve | {CONDITION ?TEXT?}: returns to serve,
# raises the refusal otherwise (the router's error rule answers it). FROM and
# TO are prepared, FROM the server's domain when the request names nobody. A
# policy that raises `fail` refuses as it says; one that throws, or answers
# what is neither, refuses internal-server-error and is logged.
proc ::tacky::xmpp::component::entity::Ask {policy H node} {
    set from [dict getdef $node attrs from ""]
    if {$from eq ""} { set from [::tacky::xmpp::component::Server $H] }
    if {![jid valid $from] || [catch {jid compared $from} from]} {
        ::tacky::xmpp::fail jid-malformed
    }
    set to [jid compared [dict get $node attrs to]]
    set ns [dict get [lindex [dict get $node children] 0] ns]
    set type [dict get $node attrs type]
    if {[catch {{*}$policy $H $from $to $ns $type} answer opts]} {
        if {[::tacky::xmpp::fail::is $opts]} { return -options $opts $answer }
        set why "failed: $answer"
    } elseif {$answer eq "serve"} {
        return
    } elseif {[catch {llength $answer} n] || $n < 1 || $n > 2
            || ![dict exists $::tacky::xmpp::fail::Conditions [lindex $answer 0]]} {
        set why "answered \"$answer\", neither serve nor a stanza error condition"
    } else {
        ::tacky::xmpp::fail [lindex $answer 0] -text [lindex $answer 1]
    }
    if {[::tacky::xmpp::component::Exists $H]} {
        ::tacky::xmpp::component::Log $H error "-answer-policy for iq $type $ns $why: refused"
    }
    ::tacky::xmpp::fail internal-server-error
}

# A request's answer, from the router's result dict: the stanza when there is
# one, else (a timeout, the stream gone) the error stanza a server that gave
# up would have sent.
proc ::tacky::xmpp::component::entity::AnswerTo {cmd to id result} {
    if {$cmd eq ""} return
    set node [dict get $result node]
    if {$node eq ""} {
        set text [dict get $result text]
        set node [dict create tag iq ns {} body {} tail {} \
            attrs [dict create type error id $id from $to] \
            children [list [::tacky::xmpp::fail::error_node remote-server-timeout -text $text]]]
    }
    {*}$cmd $node
}

tacky::type ::tacky::xmpp::component::entity::Entity {
    option -handle -readonly yes -default ""
    option -jid -readonly yes -default ""

    component bus -public bus

    variable Modules {}
    # n -> {after-id script}
    variable Timers -array {}

    constructor args {
        $self configurelist $args
        install bus using tacky_client_bus $self.bus
    }

    destructor {
        foreach name [lreverse $Modules] {
            if {[catch {$self.$name destroy} err]} {
                catch {$self log error "the $name module failed to go: $err"}
            }
        }
        set Modules {}
        foreach n [array names Timers] { tacky::clock after cancel [lindex $Timers($n) 0] }
        array unset Timers
        catch {$bus destroy}
    }

    method kind {} { return component }

    method write {node} {
        ::tacky::xmpp::component::Send $options(-handle) $node
    }

    # -- iq ------------------------------------------------------------------------

    method {iq request} args {
        set H $options(-handle)
        if {[llength $args] % 2} {
            return -code error -errorcode {TACKY COMPONENT ARG} \
                "wrong # args: should be \"iq request -type get|set -to J -payload P ?-command CB? ?-timeout MS? ?-id ID?\""
        }
        set o [dict create -type get -to "" -payload "" -command "" -id "" \
            -timeout [::tacky::xmpp::component::Opt $H request_timeout]]
        foreach {k v} $args {
            if {![dict exists $o $k]} {
                return -code error -errorcode {TACKY COMPONENT ARG} "unknown option $k"
            }
            dict set o $k $v
        }
        dict with o {}
        if {${-type} ni {get set}} {
            return -code error -errorcode {TACKY COMPONENT ARG} \
                "iq request: -type must be get or set, not \"${-type}\""
        }
        set ms ${-timeout}
        if {![string is entier -strict $ms] || $ms < 0} {
            return -code error -errorcode {TACKY COMPONENT ARG} \
                "-timeout: expected a non-negative integer but got \"$ms\""
        }
        set to ${-to}
        if {$to eq ""} { set to [::tacky::xmpp::component::Server $H] }
        set id ${-id}
        if {$id eq ""} { set id [binary encode hex [tacky::crypto::random 16]] }
        set kids {}
        if {${-payload} ne ""} { lappend kids ${-payload} }
        set node [dict create tag iq ns {} body {} tail {} \
            attrs [dict create type ${-type} to $to id $id] children $kids]
        ::tacky::xmpp::component::Request $H $node \
            [list ::tacky::xmpp::component::entity::AnswerTo ${-command} $to $id] $ms
        return $id
    }

    method {iq handler} {iqtype ns cmd} {
        ::tacky::xmpp::component::Route $options(-handle) iq $iqtype $ns \
            [list ::tacky::xmpp::component::entity::Handler $cmd]
    }

    method {iq unhandler} {iqtype ns} {
        ::tacky::xmpp::component::Unroute $options(-handle) iq $iqtype $ns
    }

    method {iq respond} args {
        if {[llength $args] % 2} {
            return -code error -errorcode {TACKY COMPONENT ARG} \
                "wrong # args: should be \"iq respond -for STANZA ?-type result|error? ?-payload P?\""
        }
        set o [dict create -for "" -type result -payload ""]
        foreach {k v} $args {
            if {![dict exists $o $k]} {
                return -code error -errorcode {TACKY COMPONENT ARG} "unknown option $k"
            }
            dict set o $k $v
        }
        if {[dict get $o -type] ni {result error}} {
            return -code error -errorcode {TACKY COMPONENT ARG} \
                "iq respond: -type must be result or error, not \"[dict get $o -type]\""
        }
        ::tacky::xmpp::component::Respond $options(-handle) \
            [dict get $o -for] [dict get $o -type] [dict get $o -payload]
    }

    # -- events, timers, log -------------------------------------------------------

    # A bus event of the entity's own; a subscriber's error is logged.
    method Publish {event args} {
        if {[catch {$bus publish $event {*}$args} err]} {
            catch {$self log error "a subscriber of $event failed: $err"}
        }
    }

    method emit {module event args} {
        if {[llength $args] % 2} {
            return -code error -errorcode {TACKY COMPONENT ARG} \
                "wrong # args: should be \"emit MODULE EVENT ?-key value ...?\""
        }
        $self Publish ${module}:${event} {*}$args
        set ev [dict create type module module $module event $event]
        foreach {k v} $args { dict set ev [string trimleft $k -] $v }
        ::tacky::xmpp::component::Emit $options(-handle) $ev
    }

    method after {ms script} {
        set n [incr ::tacky::xmpp::component::entity::Tn]
        set Timers($n) [list [tacky::clock after $ms [mymethod Fire $n]] $script]
        return entityafter$n
    }

    method cancel {token} {
        if {![regexp {^entityafter([0-9]+)$} $token -> n]} return
        if {![info exists Timers($n)]} return
        tacky::clock after cancel [lindex $Timers($n) 0]
        unset Timers($n)
    }

    method Fire {n} {
        if {![info exists Timers($n)]} return
        set script [lindex $Timers($n) 1]
        unset Timers($n)
        if {[catch {uplevel #0 $script} err]} {
            catch {$self log error "a timer of the entity failed: $err"}
        }
    }

    method log {level text} {
        if {$level ni {debug info warn error}} {
            return -code error -errorcode {TACKY COMPONENT ARG} \
                "log: level must be debug, info, warn or error, not \"$level\""
        }
        ::tacky::xmpp::component::Log $options(-handle) $level $text
    }

    # -- modules -------------------------------------------------------------------

    method load {name args} {
        if {![regexp {^[a-z][a-z0-9_]*$} $name]} {
            return -code error -errorcode {TACKY COMPONENT ARG} "no such module name: \"$name\""
        }
        if {$name in $Modules} { return $self.$name }
        if {[info commands ::tacky_$name] eq ""} {
            set path [file join $::tacky::xmpp::component::entity::ModulesDir $name.tcl]
            if {![file exists $path]} {
                return -code error -errorcode {TACKY COMPONENT ARG} "no module $name: $path"
            }
            uplevel #0 [list source $path]
        }
        ::tacky_$name $self.$name -client $self {*}$args
        lappend Modules $name
        return $self.$name
    }

    method modules {} { return $Modules }

    delegate method * using {%s Module %m}

    method Module {name args} {
        if {$name ni $Modules} {
            return -code error "unknown subcommand \"$name\": must be after, bus, cancel,\
                cget, emit, iq, kind, load, log, modules, write[join [lmap m $Modules {string cat ", " $m}] {}]"
        }
        if {[lindex $args 0] eq "info"} { lset args 0 describe }
        tailcall $self.$name {*}$args
    }
}
