# XEP-0439 Quick Responses: the buttons a message offers, read, asked for by
# a host, and written.

# XEP-0439 Quick Responses (urn:xmpp:tmp:quick-response, version 0.1.0):
# the <action/>s and <response/>s a <message> offers, in the order sent, as
# {actions {{id I label L} ...} responses {{value V label L} ...}}, or ""
# when it offers none. An action needs an id and a response a value, each
# at most 256 characters with no control or bidi-override character in it:
# they go back on the wire as they came (select_action's <action-selected
# id/>, a response's value as a body), so one that would not is left out
# rather than altered. A label is cleaned and cut for showing; an action
# without one shows its id, a response its value. At most 64 of each.
# Anything else in the namespace (a row-break hint) is ignored.
#
# Since 1.4.0 an action or a response the message's own
# <webapps xmlns='https://ns.another.im/mtproto/1'/> marks (a direct child
# of the same <message>, docs/protocol/mtproto-1.md "Web apps") opens a web
# app of the sender's: it gains `app 1` and `app_ref`, the sender's opaque token that
# `webapp open` echoes. A ref is a WebappToken (at most 2048
# characters); at most 128 marks are read, the first for an action id or a
# response value counting; a mark naming none of the message's buttons is
# nothing. Who may be asked is webapps.tcl's to check (the row's sender).
#
# Since 1.4.0 in a room's chat too ($room 1), for its actions alone: an
# occupant's buttons (a bot in a gateway's group) are pressed with a private
# message to that occupant (select_action); the responses of a room's
# message are left out, since choosing one would post to every member,
# and no web app marks are applied there (no room bot's page opens).
proc ParseQuick {msgNode {room 0}} {
    set actions {}
    set responses {}
    foreach node [xsearch $msgNode * -ns urn:xmpp:tmp:quick-response] {
        switch -- [dict get $node tag] {
            action {
                set id [xsearch $node -get @id]
                if {![QuickWord $id] || [llength $actions] >= 64} continue
                set label [QuickLabel [xsearch $node -get @label]]
                if {$label eq ""} { set label [QuickLabel $id] }
                lappend actions [dict create id $id label $label]
            }
            response {
                if {$room} continue
                set value [xsearch $node -get @value]
                if {![QuickWord $value] || [llength $responses] >= 64} continue
                set label [QuickLabel [xsearch $node -get @label]]
                if {$label eq ""} { set label [QuickLabel $value] }
                lappend responses [dict create value $value label $label]
            }
        }
    }
    if {![llength $actions] && ![llength $responses]} { return "" }
    # A room's buttons open no web app (mtprotoapps asks only a 1:1 bot).
    if {$room} {
        lassign {{} {}} actionRefs responseRefs
    } else {
        lassign [WebappMarks $msgNode] actionRefs responseRefs
    }
    if {[dict size $actionRefs]} {
        set actions [lmap a $actions {
            set id [dict get $a id]
            if {[dict exists $actionRefs $id]} {
                dict set a app 1
                dict set a app_ref [dict get $actionRefs $id]
            }
            set a
        }]
    }
    if {[dict size $responseRefs]} {
        set responses [lmap r $responses {
            set v [dict get $r value]
            if {[dict exists $responseRefs $v]} {
                dict set r app 1
                dict set r app_ref [dict get $responseRefs $v]
            }
            set r
        }]
    }
    dict create actions $actions responses $responses
}

# A row's quick-response set ("" for none): its `quick` column as stored,
# or the `actions` and `responses` of a row as hosts see it.
proc RowQuick {row} {
    set q [dict getdef $row quick ""]
    if {$q eq "" || [catch {dict size $q}]} {
        set q [dict create actions [dict getdef $row actions {}] \
            responses [dict getdef $row responses {}]]
    }
    if {![llength [dict getdef $q actions {}]] && ![llength [dict getdef $q responses {}]]} {
        return ""
    }
    dict create actions [dict getdef $q actions {}] responses [dict getdef $q responses {}]
}

# The quick responses a host asks `message send` or `message edit` to offer
# -- -responses {value ...} and -actions {{id I label L} ...} --
# as the set ParseQuick reads, {actions {...} responses {...}}, or "" for
# none. Held to the reader's bounds, so what we send is what a reader of
# ours keeps: at most 64 of each, a value or an id a QuickWord, a label
# that cleans to 1..64 characters (a response's label is its value, an
# action's its id when it names none), and no two values, ids or labels
# alike (XEP-0439 §4: MUST NOT). Anything else is an error in words,
# before a row is stored or a stanza written.
proc QuickFromArgs {who responses actions} {
    if {[catch {llength $responses}] || [catch {llength $actions}]} {
        error "$who: -responses and -actions are lists"
    }
    if {[llength $responses] > 64 || [llength $actions] > 64} {
        error "$who: at most 64 quick responses and 64 actions"
    }
    set rs {}
    set seen {}
    foreach v $responses {
        set label [QuickClean $v]
        if {![QuickWord $v] || [string length $label] > 64} {
            error "$who: a quick response is 1 to 64 characters with no control character: \"$v\""
        }
        if {[dict exists $seen v$v] || [dict exists $seen l$label]} {
            error "$who: the quick response \"$v\" is there twice"
        }
        dict set seen v$v 1
        dict set seen l$label 1
        lappend rs [dict create value $v label $label]
    }
    set as {}
    set seen {}
    foreach a $actions {
        if {[catch {dict size $a}] || ![dict exists $a id]} {
            error "$who: an action is {id ID label LABEL}"
        }
        set id [dict get $a id]
        set label [QuickClean [dict getdef $a label ""]]
        if {$label eq ""} { set label [QuickClean $id] }
        if {![QuickWord $id]} {
            error "$who: an action's id is 1 to 256 characters with no control character: \"$id\""
        }
        if {[string length $label] > 64} {
            error "$who: an action's label is at most 64 characters: \"$label\""
        }
        if {[dict exists $seen i$id] || [dict exists $seen l$label]} {
            error "$who: the action \"$id\" or its label \"$label\" is there twice"
        }
        dict set seen i$id 1
        dict set seen l$label 1
        lappend as [dict create id $id label $label]
    }
    if {![llength $rs] && ![llength $as]} { return "" }
    dict create actions $as responses $rs
}

# What a message offering $quick (QuickFromArgs, or a row's `quick`) sends:
# {wireBody nodes}. The body gets the buttons as lines after a blank line
# -- the responses' labels on one, "[Yes] [No]", the actions' on the next
# -- so a reader without XEP-0439 (or of OMEMO 0.3 alone, whose envelope
# holds the body only) sees what it may answer; the nodes are the
# <response/>s and <action/>s and the XEP-0428 fallback naming those lines
# for urn:xmpp:tmp:quick-response, which ParseMessage strips them by. The
# nodes are content: inside an OMEMO 2 envelope with the body. A body of
# buttons alone is their lines alone. Offsets count the characters of the
# body as sent, a reply's quote included ($body is that).
proc QuickWire {body quick} {
    if {$quick eq "" || [catch {dict size $quick}]} { return [list $body {}] }
    set rs [dict getdef $quick responses {}]
    set as [dict getdef $quick actions {}]
    if {![llength $rs] && ![llength $as]} { return [list $body {}] }
    set lines {}
    if {[llength $rs]} {
        lappend lines [join [lmap r $rs { string cat "\[" [dict get $r label] "\]" }] " "]
    }
    if {[llength $as]} {
        lappend lines [join [lmap a $as { string cat "\[" [dict get $a label] "\]" }] " "]
    }
    set sep [expr {$body eq "" ? "" : "\n\n"}]
    set start [expr {[string length $body] + [string length $sep]}]
    set wire $body$sep[join $lines \n]
    set end [string length $wire]
    set nodes {}
    foreach r $rs {
        if {[dict get $r label] ne [dict get $r value]} {
            lappend nodes [j response -ns urn:xmpp:tmp:quick-response \
                -value [dict get $r value] -label [dict get $r label]]
        } else {
            lappend nodes [j response -ns urn:xmpp:tmp:quick-response -value [dict get $r value]]
        }
    }
    foreach a $as {
        lappend nodes [j action -ns urn:xmpp:tmp:quick-response \
            -id [dict get $a id] -label [dict get $a label]]
    }
    lappend nodes [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:tmp:quick-response {
        j body -start $start -end $end
    }]
    list $wire $nodes
}

# An action's id or a response's value as it may go back on the wire: 1 to
# 256 characters, not blank, with no control or bidi-override character.
proc QuickWord {s} {
    expr {$s ne "" && [string length $s] <= 256 && [string trim $s] ne ""
          && ![regexp {[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2060-\u2069\ufeff]} $s]}
}

# A peer's label for showing: at most 64 characters.
proc QuickLabel {s} {
    set s [QuickClean $s]
    if {[string length $s] > 64} { set s "[string trimright [string range $s 0 62]]…" }
    return $s
}

# A label's text: on one line, with no control or bidi-override character.
proc QuickClean {s} {
    set s [regsub -all {[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2060-\u2069\ufeff]+} $s " "]
    string trim [regsub -all {\s+} $s " "]
}
