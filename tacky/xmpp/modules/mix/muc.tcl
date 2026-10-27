# Part of the mix module tree (../mix.tcl): XEP-0408 MIX-MUC
# Interoperation, version 0.2.0 (2021-03-09, Deferred), the wire shapes
# only: a service's disco#info names its mirror, a MIX service the MUC
# service that mirrors its channels as rooms and the other way round.
#
#   ::tacky::mix::parse_mirror QUERY      -> {muc_mirror JID mix_mirror JID} of
#                                            a disco#info <query/>: either ""
#                                            when its form is absent

namespace eval ::tacky::mix {
    variable FORM_MUC_MIRROR urn:xmpp:mix:muc:0#muc-mirror
    variable FORM_MIX_MIRROR urn:xmpp:mix:muc:0#mix-mirror
}

proc ::tacky::mix::parse_mirror {query} {
    set out [dict create muc_mirror "" mix_mirror ""]
    foreach x [xsearch $query x -ns jabber:x:data] {
        set form [::tacky::forms::parse $x]
        set type ""
        set values {}
        foreach f [dict get $form fields] {
            if {[dict get $f var] eq "FORM_TYPE"} {
                set type [lindex [dict get $f value] 0]
            } else {
                dict set values [dict get $f var] [lindex [dict get $f value] 0]
            }
        }
        if {$type eq $::tacky::mix::FORM_MUC_MIRROR && [dict exists $values muc-mirror]} {
            dict set out muc_mirror [dict get $values muc-mirror]
        } elseif {$type eq $::tacky::mix::FORM_MIX_MIRROR && [dict exists $values mix-mirror]} {
            dict set out mix_mirror [dict get $values mix-mirror]
        }
    }
    return $out
}
