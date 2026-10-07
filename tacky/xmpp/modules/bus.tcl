# bus.tcl - tacky_client_bus, the entity's internal pub/sub bus, for the
# communication between the modules of one entity: a client's (tacky_client,
# client.tcl) and a component's (tacky/xmpp/component/entity.tcl) alike, the
# one type both install as `$E bus`. Modules subscribe in their constructors
# and unsubscribe in their destructors. Not the tacky event system, which may
# be sending its events to another thread.
#
#   $bus subscribe TAG EVENT CMD   {*}CMD ARG .. on every publish of EVENT
#   $bus unsubscribe TAG           every subscription made under TAG
#   $bus publish EVENT ?ARG ..?    synchronous, in subscription order; an
#                                  error of a subscriber is the publisher's
#
# Until 2026-10-07 it sat at the end of client.tcl.
package require snit

snit::type tacky_client_bus {
    variable Subs       ;# dict: event -> list of {tag command}

    constructor args {
        set Subs [dict create]
    }

    method subscribe {tag event cmd} {
        dict lappend Subs $event [list $tag $cmd]
    }

    method unsubscribe {tag} {
        dict for {event entries} $Subs {
            set filtered {}
            foreach entry $entries {
                if {[lindex $entry 0] ne $tag} {
                    lappend filtered $entry
                }
            }
            if {[llength $filtered] == 0} {
                dict unset Subs $event
            } else {
                dict set Subs $event $filtered
            }
        }
    }

    method publish {event args} {
        if {![dict exists $Subs $event]} return
        foreach entry [dict get $Subs $event] {
            {*}[lindex $entry 1] {*}$args
        }
    }
}
