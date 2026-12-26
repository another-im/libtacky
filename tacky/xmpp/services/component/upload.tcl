# upload.tcl - `tacky::xmpp::component upload H ...`: upload slots (XEP-0363)
# for a component (README.md beside this file is the contract). It finds the
# service and asks it for slots; it neither fetches nor puts a file.
#
#   upload H service {JID ..} ?-allow-http 1?   where to ask: the addresses
#                                   in turn, the first that serves XEP-0363
#   upload H service               -> {state idle|asking|found|none jid J max N}
#   upload H slot NAME SIZE TYPE CMD ?-from JID? ?-wait MS?
#                                  {*}CMD RESULT, once, from the event loop
#   upload H limit                 -> the service's largest file in bytes, ""
#                                   while it is not known or not said
#
# A slot asked for while the stream is down, or before the service is found,
# waits; one lost with the stream is asked for again at the next `ready`, so
# that a file does not fail for a server restarted. Everything of the
# service's answer is checked before the host sees it.

namespace eval ::tacky::xmpp::component::upload {
    namespace path ::tacky::xmpp::component
    variable NS urn:xmpp:http:upload:0
    variable INFO http://jabber.org/protocol/disco#info
    # A service that no address had is looked for again after this long.
    variable RETRY_MS 300000
    # How long one address has to describe itself.
    variable ASK_MS 10000
    # Slots waiting or asked for at once, over all; more are refused.
    variable SLOTS_MAX 1024
    # How often one slot is asked for when streams end under it.
    variable TRIES 3
    variable URL_MAX 8192
    variable HEADERS_MAX 8
    # H -> {addresses http state jid max failed gen slots seq}; slots:
    # n -> {name size type cmd from timer tries asked}
    variable U
    array set U {}
}

proc ::tacky::xmpp::component::upload::New {H} {
    variable U
    set U($H) [dict create addresses {} http 0 state idle jid "" max "" failed 0 gen 0 slots {} seq 0]
    [Entity $H] bus subscribe upload <Ready> [list ::tacky::xmpp::component::upload::OnReady $H]
}

proc ::tacky::xmpp::component::upload::Destroy {H} {
    variable U
    unset -nocomplain U($H)
}

proc ::tacky::xmpp::component::upload::Cmd {H args} {
    set rest [lassign $args sub]
    switch -- $sub {
        service { Service $H {*}$rest }
        slot { SlotCmd $H {*}$rest }
        limit {
            if {[llength $rest]} { Arg "wrong # args: should be \"upload H limit\"" }
            variable U
            dict get $U($H) max
        }
        default { Arg "upload: expected service, slot or limit, got \"$sub\"" }
    }
}

proc ::tacky::xmpp::component::upload::Service {H args} {
    variable U
    if {![llength $args]} { return [dict filter $U($H) key state jid max] }
    set opts [lassign $args addresses]
    if {[catch {llength $addresses} n] || !$n} { Arg "upload service: a list of JIDs is required" }
    foreach j $addresses {
        if {![jid valid $j]} { Arg "upload service: \"$j\" is not a JID" }
    }
    if {[llength $opts] % 2} { Arg "wrong # args: should be \"upload H service {JID ..} ?-allow-http 1?\"" }
    set http 0
    foreach {k v} $opts {
        if {$k ne "-allow-http"} { Arg "unknown option $k" }
        if {![string is boolean -strict $v]} { Arg "-allow-http: expected boolean value but got \"$v\"" }
        set http [expr {$v ? 1 : 0}]
    }
    dict set U($H) addresses $addresses
    dict set U($H) http $http
    Reset $H
    Look $H
    return
}

proc ::tacky::xmpp::component::upload::SlotCmd {H args} {
    variable U
    variable SLOTS_MAX
    if {[llength $args] < 4 || [llength $args] % 2} {
        Arg "wrong # args: should be \"upload H slot NAME SIZE TYPE CMD ?-from JID? ?-wait MS?\""
    }
    set opts [lassign $args name size type cmd]
    if {$name eq ""} { Arg "slot: a NAME is required" }
    set bytes [::tacky::xmpp::uint $size]
    if {$bytes in {"" 0}} { Arg "slot: SIZE must be a positive number of bytes, not \"[string range $size 0 40]\"" }
    if {[catch {llength $cmd} n] || !$n} { Arg "slot: a command prefix is required" }
    if {$type eq ""} { set type application/octet-stream }
    set from [Domain $H]
    set wait 600000
    foreach {k v} $opts {
        switch -- $k {
            -from {
                if {![Ours $H $v]} { Arg "slot: -from must be [Domain $H] or a JID at it, not \"$v\"" }
                set from $v
            }
            -wait {
                if {[::tacky::xmpp::uint $v] in {"" 0}} { Arg "-wait: expected a positive integer but got \"$v\"" }
                set wait $v
            }
            default { Arg "unknown option $k" }
        }
    }
    if {![llength [dict get $U($H) addresses]]} { Arg "slot: `upload H service` comes first" }
    if {[dict size [dict get $U($H) slots]] >= $SLOTS_MAX} {
        Call $H $cmd [No resource-constraint "$SLOTS_MAX slots are waiting already"]
        return
    }
    set n [dict get [dict incr U($H) seq] seq]
    set timer [After $H $wait [list ::tacky::xmpp::component::upload::Late $H $n $wait]]
    dict set U($H) slots $n [dict create name $name size $bytes type $type cmd $cmd from $from \
        timer $timer tries 0 asked 0]
    if {[dict get $U($H) state] eq "none"
            && [tacky::clock milliseconds] - [dict get $U($H) failed] >= $::tacky::xmpp::component::upload::RETRY_MS} {
        Reset $H
    }
    Look $H
    return
}

# -- the service -------------------------------------------------------------------

# Whether a request goes out now rather than to the next stream.
proc ::tacky::xmpp::component::upload::Up {H} { Get $H ready }

proc ::tacky::xmpp::component::upload::Reset {H} {
    variable U
    dict incr U($H) gen
    set U($H) [dict replace $U($H) state idle jid "" max ""]
}

# What the service is may have changed with the server: found anew.
proc ::tacky::xmpp::component::upload::OnReady {H args} {
    Reset $H
    Look $H
}

proc ::tacky::xmpp::component::upload::Look {H} {
    variable U
    switch -- [dict get $U($H) state] {
        idle {
            if {![llength [dict get $U($H) addresses]] || ![Up $H]} return
            dict set U($H) state asking
            Ask $H [dict get $U($H) gen] [dict get $U($H) addresses]
        }
        found - none { Go $H }
    }
}

proc ::tacky::xmpp::component::upload::Ask {H gen addresses} {
    variable U
    variable INFO
    variable ASK_MS
    if {![llength $addresses]} {
        Log $H warn "no upload service at [join [dict get $U($H) addresses] {, }]"
        set U($H) [dict replace $U($H) state none failed [tacky::clock milliseconds]]
        Go $H
        return
    }
    set rest [lassign $addresses to]
    Send1 $H $to [Domain $H] [j query -ns $INFO] $ASK_MS \
        [list ::tacky::xmpp::component::upload::OnInfo $H $gen $to $rest]
}

proc ::tacky::xmpp::component::upload::OnInfo {H gen to rest res} {
    variable U
    variable NS
    if {![info exists U($H)] || [dict get $U($H) gen] != $gen} return
    if {![dict get $res ok]} {
        # The stream went: the next one starts over.
        if {[dict get $res condition] eq "disconnected"} { Reset $H; return }
        Log $H debug "upload: $to: [dict get $res condition]"
        Ask $H $gen $rest
        return
    }
    if {![llength [xsearch [dict get $res node] query feature @var $NS]]} {
        Log $H debug "upload: $to does not serve $NS"
        Ask $H $gen $rest
        return
    }
    set U($H) [dict replace $U($H) state found jid $to max [LimitOf [dict get $res node]]]
    Go $H
}

# The max-file-size of the form whose hidden FORM_TYPE is XEP-0363's (section
# 3; XEP-0068 4.3), "" for none.
proc ::tacky::xmpp::component::upload::LimitOf {node} {
    variable NS
    foreach x [xsearch $node query x -ns jabber:x:data] {
        set ours 0
        set max ""
        foreach f [xsearch $x field] {
            set v [string trim [xsearch $f value -get body]]
            switch -- [Attr $f var] {
                FORM_TYPE { set ours [expr {[Attr $f type] eq "hidden" && $v eq $NS}] }
                max-file-size { set max [::tacky::xmpp::uint $v] }
            }
        }
        if {$ours && $max ni {"" 0}} { return $max }
    }
    return ""
}

# -- the slots -----------------------------------------------------------------------

# Every slot not asked for yet: asked for, or refused.
proc ::tacky::xmpp::component::upload::Go {H} {
    variable U
    variable NS
    foreach n [dict keys [dict get $U($H) slots]] {
        if {![dict exists $U($H) slots $n] || [dict get $U($H) slots $n asked]} continue
        if {[dict get $U($H) state] eq "none"} {
            Done $H $n [No service-unavailable "no upload service"]
            continue
        }
        if {![Up $H]} return
        set s [dict get $U($H) slots $n]
        set max [dict get $U($H) max]
        if {$max ne "" && [dict get $s size] > $max} {
            Done $H $n [No not-acceptable "the file is larger than the service takes" $max]
            continue
        }
        dict set U($H) slots $n asked 1
        set tries [expr {[dict get $s tries] + 1}]
        dict set U($H) slots $n tries $tries
        # (a NAME or TYPE no stanza can carry is that slot's own failure)
        if {[catch {
            Send1 $H [dict get $U($H) jid] [dict get $s from] \
                [j request -ns $NS -filename [dict get $s name] -size [dict get $s size] \
                    -content-type [dict get $s type]] \
                [Opt $H request_timeout] [list ::tacky::xmpp::component::upload::OnSlot $H $n $tries]
        } err]} {
            Done $H $n [No bad-request $err]
        }
    }
}

proc ::tacky::xmpp::component::upload::Send1 {H to from payload ms cb} {
    ::tacky::xmpp::component::Request $H [dict create tag iq ns {} body {} tail {} children [list $payload] \
        attrs [dict create type get to $to from $from id [binary encode hex [tacky::crypto::random 16]]]] $cb $ms
}

proc ::tacky::xmpp::component::upload::OnSlot {H n tries res} {
    variable U
    variable NS
    variable TRIES
    if {![info exists U($H)] || ![dict exists $U($H) slots $n]
            || [dict get $U($H) slots $n tries] != $tries} return
    if {[dict get $res ok]} {
        Done $H $n [ReadSlot [dict get $res node] [dict get $U($H) http]]
        return
    }
    set cond [dict get $res condition]
    if {$cond eq "disconnected" && $tries < $TRIES} {
        dict set U($H) slots $n asked 0
        Look $H
        return
    }
    set max ""
    if {[dict get $res node] ne ""} {
        set max [::tacky::xmpp::uint [string trim \
            [xsearch [dict get $res node] error file-too-large -ns $NS max-file-size -get body]]]
    }
    Done $H $n [No $cond [dict get $res text] $max]
}

proc ::tacky::xmpp::component::upload::Late {H n ms} {
    Done $H $n [No timeout "no slot in $ms ms"]
}

proc ::tacky::xmpp::component::upload::Done {H n result} {
    variable U
    if {![info exists U($H)] || ![dict exists $U($H) slots $n]} return
    set s [dict get $U($H) slots $n]
    dict unset U($H) slots $n
    Cancel $H [dict get $s timer]
    Call $H [dict get $s cmd] $result
}

proc ::tacky::xmpp::component::upload::No {condition text {max ""}} {
    dict create ok 0 condition $condition text $text max $max
}

# The slot NODE gives: XEP-0363 section 4's two https addresses, and of the
# headers the three names it allows, without the line ends that would make
# two of one.
proc ::tacky::xmpp::component::upload::ReadSlot {node http} {
    variable NS
    variable URL_MAX
    variable HEADERS_MAX
    set slot [lindex [xsearch $node slot -ns $NS] 0]
    if {$slot eq ""} { return [No undefined-condition "the answer has no slot"] }
    foreach what {put get} {
        set url [xsearch $slot $what -get @url]
        if {[string length $url] > $URL_MAX || ![regexp -nocase {^(https?)://[^/?#\s]+[^\s\x00-\x1f\x7f]*$} $url -> scheme]
                || (!$http && [string tolower $scheme] ne "https")} {
            return [No undefined-condition "the slot's $what address is not one of https"]
        }
        set $what $url
    }
    set headers {}
    foreach h [lrange [xsearch $slot put header] 0 $HEADERS_MAX-1] {
        set name [Attr $h name]
        set value [string map {\r "" \n ""} [dict get $h body]]
        if {[string tolower $name] in {authorization cookie expires} && [string length $value] <= $URL_MAX} {
            lappend headers $name $value
        }
    }
    dict create ok 1 put $put get $get headers $headers
}
