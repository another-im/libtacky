# The envelopes tacky::xmpp::sce writes, made deterministic (a fixed <rpad>
# and <time> in place of wrap's random and current ones), for the second
# implementation to read: gen_tacky.tcl writes each as tacky_<name>.xml,
# gen_vectors.py checks them with Python's own XML parser and records the
# verdict and SHA-256 in tacky_verified.txt, and test_sce.tcl rebuilds each
# from here and requires the same bytes. Sourced, with tacky::xmpp::sce loaded.

proc sce_sample_fix {env rpad stamp} {
    set kids {}
    foreach c [dict get $env children] {
        switch -- [dict get $c tag] {
            rpad    { dict set c body $rpad }
            time    { dict set c attrs stamp $stamp }
        }
        lappend kids $c
    }
    dict set env children $kids
    return $env
}

proc sce_samples {} {
    set s {}
    dict set s chat [sce_sample_fix [::tacky::xmpp::sce::wrap [list \
        [j body -ns jabber:client -body "Hello, Juliet <3 & more"] \
        [j x -ns jabber:x:oob { j url -body https://example.org/a?b=1&c=2 }]] \
        -to juliet@capulet.lit -from romeo@montague.lit/garden] \
        abcDEF0123+/xyz 2026-10-10T08:00:00Z]
    dict set s unicode [sce_sample_fix [::tacky::xmpp::sce::wrap [list \
        [j body -ns jabber:client -body "Привет 👋 — naïve café \"quoted\" 'single'"] \
        [j reply -ns urn:xmpp:reply:0 -id m-1 -to juliet@capulet.lit/balcony]] \
        -to juliet@capulet.lit -from romeo@montague.lit] \
        Q 2026-01-02T03:04:05Z]
    dict set s groupchat [sce_sample_fix [::tacky::xmpp::sce::wrap [list \
        [j body -ns jabber:client -body "to the room"] \
        [j active -ns http://jabber.org/protocol/chatstates]] \
        -to verona@rooms.capulet.lit -from romeo@montague.lit] \
        0000000000000000000000000000000000000000 2026-10-10T08:00:01Z]
    dict set s empty [sce_sample_fix [::tacky::xmpp::sce::wrap {} \
        -to juliet@capulet.lit -from romeo@montague.lit] "" 2026-10-10T08:00:02Z]
    return $s
}
