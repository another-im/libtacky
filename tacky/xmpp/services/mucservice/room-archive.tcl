# room-archive.tcl - part of tacky::xmpp::mucservice (mucservice.tcl): the room's
# XEP-0313 archive (urn:xmpp:mam:2, and #extended), over the backend's
# `history`. A query to the room's bare JID by anyone who may read it (a
# members-only room: its members; never an outcast). Form fields: with,
# start, end, before-id, after-id, ids (also in the {urn:xmpp:mam:2}
# spelling) and <flip-page/>; RSM: max (default 50, at most -mam-max; 0
# counts only), after, before (empty: the last page), no index. The
# backend pages; an id it does not have is its item-not-found (XEP-0059
# 2.6), never a bound to start from. Each result is the stanza as the room
# sent it, its stanza-id the archive id; the fin carries first, last, and
# the backend's count when it gives one. XEP-0431's full-text field (and
# ejabberd's withtext) is QUERY text, the field offered when the room's
# features name urn:xmpp:fulltext:0.

namespace eval ::tacky::xmpp::mucservice {
    variable MAM_DEFAULT 50
    variable MAM_MAX_IDS 100
    variable FULLTEXT {{urn:xmpp:fulltext:0}fulltext}
    variable MAM_MAX_TEXT 512
}

proc ::tacky::xmpp::mucservice::MamFields {H req room} {
    variable NS_MAM
    variable NS_DATA
    if {[jid resource [Attr $req to]] ne ""} {
        tacky::xmpp::component error $H $req item-not-found -text "no archive here"
        return
    }
    Spawn [list ::tacky::xmpp::mucservice::MamFielding $H $req $room]
}

# The form, with XEP-0431's full-text field when the room's features name
# urn:xmpp:fulltext:0 (the backend searches: QUERY text).
proc ::tacky::xmpp::mucservice::MamFielding {H req room} {
    variable NS_MAM
    variable NS_DATA
    variable FULLTEXT
    IqGuard $H $req {
        set from [Full [Attr $req from]]
        CheckHold $H [Bare $from]
        set info [V $H room $room [Bare $from] {*}[Cx $H purpose mam from $from]]
        set search [expr {"urn:xmpp:fulltext:0" in [Getd $info features]}]
        tacky::xmpp::component reply $H $req [j query -ns $NS_MAM {
            j x -ns $NS_DATA -type form {
                j field -var FORM_TYPE -type hidden { j value -body $NS_MAM }
                j field -var with -type jid-single
                j field -var start -type text-single
                j field -var end -type text-single
                j field -var before-id -type text-single
                j field -var after-id -type text-single
                j field -var ids -type text-multi
                if {$search} { j field -var $FULLTEXT -type text-single }
            }
        }]
    }
}

proc ::tacky::xmpp::mucservice::MamQuery {H req room} {
    Spawn [list ::tacky::xmpp::mucservice::MamQuerying $H $req $room]
}

proc ::tacky::xmpp::mucservice::MamQuerying {H req room} {
    variable NS_MAM
    variable NS_RSM
    variable NS_DATA
    variable MAM_DEFAULT
    variable MAM_MAX_IDS
    IqGuard $H $req {
        if {[jid resource [Attr $req to]] ne ""} { Fail item-not-found -text "no archive here" }
        set from [Full [Attr $req from]]
        set viewer [Bare $from]
        CheckHold $H $viewer
        set k [K $H $room $viewer]
        set info [V $H room $room $viewer {*}[Cx $H purpose mam from $from]]
        set me [Standing $H $k $from]
        set aff [dict get $me affiliation]
        if {$aff eq "outcast"} { Fail forbidden -text "You are banned from this room." }
        if {[Getd $info membersonly 0] && $aff ni {owner admin member} && ![Admitted $me]} {
            Fail forbidden -text "This room's archive is for its members."
        }
        set q [lindex [xsearch $req query -ns $NS_MAM] 0]
        set qid [Attr $q queryid]
        set f [dict create]
        foreach fld [xsearch $q x -ns $NS_DATA field] {
            set var [Attr $fld var]
            regsub "^\\{$NS_MAM\\}(before-id|after-id|ids)\$" $var {\1} var
            dict set f $var [xsearch $fld value -gather body]
        }
        set one {{f var} { if {[dict exists $f $var]} {lindex [dict get $f $var] 0} }}
        if {[apply $one $f FORM_TYPE] ni [list "" $NS_MAM]} { Fail bad-request -text "FORM_TYPE is not $NS_MAM" }
        if {[catch {
            set start [Seconds [apply $one $f start] up]
            set end [Seconds [apply $one $f end] down]
        }]} { Fail bad-request -text "start or end is not an XEP-0082 date-time" }
        set rsm [lindex [xsearch $q set -ns $NS_RSM] 0]
        if {$rsm ne "" && [llength [xsearch $rsm index]]} { Fail feature-not-implemented -text "no RSM index" }
        set max [if {$rsm ne ""} {xsearch $rsm max -get body}]
        if {$max eq ""} { set max $MAM_DEFAULT }
        if {[set max [tacky::xmpp::uint $max]] eq ""} { Fail bad-request -text "max" }
        set max [expr {min($max, [Opt $H -mam-max])}]
        set query [dict create max $max last 0]
        if {$start ne ""} { dict set query start $start }
        if {$end ne ""} { dict set query end $end }
        if {$rsm ne ""} {
            if {[llength [xsearch $rsm before]]} {
                dict set query last 1
                set b [xsearch $rsm before -get body]
                if {$b ne ""} { dict set query before $b }
            }
            set a [xsearch $rsm after -get body]
            if {$a ne ""} { dict set query after $a }
        }
        foreach {fv qk} {before-id before_id after-id after_id with with} {
            set v [apply $one $f $fv]
            if {$v ne ""} { dict set query $qk $v }
        }
        # XEP-0431 full-text search (and ejabberd's older withtext): the
        # backend's to do, QUERY text
        variable FULLTEXT
        variable MAM_MAX_TEXT
        set text [string trim [apply $one $f $FULLTEXT]]
        if {$text eq ""} { set text [string trim [apply $one $f withtext]] }
        if {[string length [encoding convertto utf-8 $text]] > $MAM_MAX_TEXT} {
            Fail policy-violation -text "a search of at most $MAM_MAX_TEXT bytes"
        }
        if {$text ne ""} { dict set query text $text }
        if {[dict exists $f ids]} {
            set ids [dict get $f ids]
            if {[llength $ids] > $MAM_MAX_IDS} { Fail policy-violation -text "at most $MAM_MAX_IDS ids" }
            dict set query ids $ids
        }
        set bounded [expr {$start ne "" || $end ne "" || [dict exists $query before_id]
            || [dict exists $query after_id] || [dict exists $query ids] || [dict exists $query with]
            || [dict exists $query text]}]
        set flip [expr {[llength [xsearch $q flip-page]] > 0}]
        set page [V $H history $room $viewer $query {*}[HistoryCx $H purpose mam from $from]]
        set msgs [expr {$max == 0 ? {} : [Getd $page messages]}]
        # Whether the asker is shown real JIDs: as presence has it, for a
        # session or a member without one.
        set sees [dict get $me seesjids]
        if {$sees eq ""} { set sees [expr {[Getd $info anonymity semi] eq "non" || [dict get $me role] eq "moderator"}] }
        MamAnswer $H $k $req $from $qid $msgs $page $flip $bounded $sees
    }
}

proc ::tacky::xmpp::mucservice::MamAnswer {H k req to qid msgs page flip bounded sees} {
    variable NS_MAM
    variable NS_RSM
    variable NS_FORWARD
    variable NS_DELAY
    set room [RoomOf $k]
    set first [if {[llength $msgs]} {Getd [lindex $msgs 0] id}]
    set last [if {[llength $msgs]} {Getd [lindex $msgs end] id}]
    set order [expr {$flip ? [lreverse $msgs] : $msgs}]
    foreach m $order {
        set inner [Archived $H $k $m $to $sees]
        if {$inner eq ""} continue
        dict unset inner attrs to
        dict set inner ns jabber:client
        set rattrs [list -id [Getd $m id]]
        if {$qid ne ""} { lappend rattrs -queryid $qid }
        set stamp [Stamp [Getd $m stamp [tacky::clock seconds]]]
        Send $H [j message -to $to -from $room {
            j result -ns $NS_MAM {*}$rattrs {
                j forwarded -ns $NS_FORWARD {
                    j delay -ns $NS_DELAY -stamp $stamp
                    j #as-is $inner
                }
            }
        }]
    }
    set complete [string is true -strict [Getd $page complete 0]]
    set count [Getd $page count]
    if {$bounded || ![::tacky::xmpp::isint $count]} { set count "" }
    set fattrs [expr {$complete ? {-complete true} : {}}]
    tacky::xmpp::component reply $H $req [j fin -ns $NS_MAM {*}$fattrs {
        j set -ns $NS_RSM {
            if {$first ne ""} { j first -body $first; j last -body $last }
            if {$count ne ""} { j count -body $count }
        }
    }]
}
