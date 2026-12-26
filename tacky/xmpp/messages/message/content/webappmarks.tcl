# https://ns.another.im/mtproto/1, its <webapps/>: which of a message's
# buttons open a web app of the sender's (quickresponses.tcl ParseQuick).

# The web app marks (mtproto/1's <webapps/>) of a <message>: {actionRefs
# responseRefs}, each a dict of an action id (a response value) to its ref,
# from the first <webapps/> that is a direct child of $msgNode (ParseQuick).
proc WebappMarks {msgNode} {
    set actionRefs {}
    set responseRefs {}
    set apps [lindex [xsearch $msgNode webapps -ns https://ns.another.im/mtproto/1] 0]
    if {$apps eq ""} { return [list {} {}] }
    set n 0
    foreach node [dict getdef $apps children {}] {
        if {[dict getdef $node tag ""] ne "app"} continue
        if {[dict getdef $node ns ""] ni {"" https://ns.another.im/mtproto/1}} continue
        if {[incr n] > 128} break
        set ref [xsearch $node -get @ref]
        if {![WebappToken $ref]} continue
        set id [xsearch $node -get @action]
        set value [xsearch $node -get @response]
        if {$id ne "" && $value eq ""} {
            if {![dict exists $actionRefs $id]} { dict set actionRefs $id $ref }
        } elseif {$value ne "" && $id eq ""} {
            if {![dict exists $responseRefs $value]} { dict set responseRefs $value $ref }
        }
    }
    list $actionRefs $responseRefs
}

# A web app's ref or session (mtproto/1): 1 to 2048 characters, not
# blank, with no control or bidi-override character (it goes back on the
# wire as it came).
proc WebappToken {s} {
    expr {$s ne "" && [string length $s] <= 2048 && [string trim $s] ne ""
          && ![regexp {[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2060-\u2069\ufeff]} $s]}
}
