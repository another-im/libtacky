# bus.tcl - tacky_client_bus, the entity's internal pub/sub bus, for the
# communication between the modules of one entity: a client's (tacky_client,
# client.tcl) and a component's (tacky/xmpp/component/entity.tcl) alike, the
# one type both install as `$E bus`. Modules subscribe in their constructors
# and unsubscribe in their destructors. Not the tacky event system, which may
# be sending its events to another thread.
#
#   $bus subscribe TAG EVENT CMD   {*}CMD ARG .. on every publish of EVENT
#   $bus unsubscribe TAG           every subscription made under TAG
#   $bus publish EVENT ?ARG ..?    synchronous, in subscription order;
#                                  every subscriber runs whatever an
#                                  earlier one did
#
# One subscriber's failure (a store error in message:<OwnRead>, an early
# module throwing in <Ready>) must not cost the subscribers after it their
# event (the audit of 2026-10-08, S16). Each failure goes to -onerror,
# {*}CMD EVENT MSG OPTIONS, and publish returns normally: the client's bus
# logs there, so its publisher goes on too (`emit` hands the event to the
# host after the bus). With no -onerror (a component's, whose entity logs
# what publish raises) the first failure is raised once every subscriber
# has run.
#
# Until 2026-10-07 it sat at the end of client.tcl.
package require tacky::core::type

tacky::type tacky_client_bus {
    variable Subs       ;# dict: event -> list of {tag command}
    # dict: tag -> {event 1 ..}, the events TAG has subscriptions on: an
    # unsubscribe filters those lists alone, not every event's. A client's
    # modules make some 245 subscriptions and 49 of them unsubscribe as it
    # goes, which over every list was some 12,000 entries looked at.
    variable Tags

    option -onerror ""

    constructor args {
        set Subs [dict create]
        set Tags [dict create]
        $self configurelist $args
    }

    method subscribe {tag event cmd} {
        dict lappend Subs $event [list $tag $cmd]
        dict set Tags $tag $event 1
    }

    method unsubscribe {tag} {
        if {![dict exists $Tags $tag]} return
        set events [dict keys [dict get $Tags $tag]]
        dict unset Tags $tag
        foreach event $events {
            if {![dict exists $Subs $event]} continue
            set entries [dict get $Subs $event]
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
        set failed {}
        foreach entry [dict get $Subs $event] {
            if {[catch {{*}[lindex $entry 1] {*}$args} err opts] == 1} {
                if {$options(-onerror) ne ""} {
                    catch {{*}$options(-onerror) $event $err $opts}
                } elseif {$failed eq ""} {
                    set failed [list $err $opts]
                }
            }
        }
        if {$failed ne ""} {
            lassign $failed err opts
            return -options $opts $err
        }
    }
}
