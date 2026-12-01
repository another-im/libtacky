# url.tcl - URLs as this library needs them (sourced by http.tcl): parsing
# an http or https URL into its parts, resolving a redirect's Location
# against the URL that answered (RFC 3986 §5.2), the parts' comparisons and
# renderings, and the loopback rule for plain http. Pure procedures: no
# state, no I/O. A URL that does not parse is the transfer's error, raised
# with Abort (transfer.tcl) in the words below.
#
# It is not a general URL library: no percent-decoding (the target goes on
# the wire as written), no IDNA, no userinfo (dropped), no fragment (the
# client's own, never sent), and only the schemes http and https.
#
# A parsed URL is a dict {https 0|1 host H port N target T}: host without
# brackets, port always set (443 or 80 by default), target the path and
# query as the request line carries them, "/" at least.

# The parts of URL S, or Abort with "bad url: S", "unsupported scheme in
# S" or "bad port in S".
proc ::tacky::http::ParseUrl {s} {
    set s [DropFragment $s]
    # Nothing that could end the request line early or split it.
    if {[regexp {[\x00-\x20\x7f]} $s]} { Abort "bad url: $s" }
    set sep [string first :// $s]
    if {$sep < 0} { Abort "bad url: $s" }
    switch -- [string tolower [string range $s 0 $sep-1]] {
        http    { set https 0 }
        https   { set https 1 }
        default { Abort "unsupported scheme in $s" }
    }
    lassign [SplitAuthority [string range $s $sep+3 end]] authority target
    lassign [SplitHostPort $authority $s] host port written
    if {$host eq ""} { Abort "bad url: $s" }
    if {!$written} {
        set port [expr {$https ? 443 : 80}]
    } elseif {![regexp {^[0-9]{1,5}$} $port] || $port > 65535} {
        Abort "bad port in $s"
    } else {
        set port [scan $port %d]
    }
    return [dict create https $https host $host port $port target $target]
}

# S without its fragment.
proc ::tacky::http::DropFragment {s} {
    set hash [string first # $s]
    if {$hash < 0} { return $s }
    return [string range $s 0 $hash-1]
}

# What follows a URL's `://` -> {authority target}; userinfo dropped (the
# last @ ends it), a bare query given its "/".
proc ::tacky::http::SplitAuthority {rest} {
    if {[regexp -indices {[/?]} $rest at]} {
        set i [lindex $at 0]
        set authority [string range $rest 0 $i-1]
        set target [string range $rest $i end]
        if {[string index $target 0] eq "?"} { set target /$target }
    } else {
        set authority $rest
        set target /
    }
    set at [string last @ $authority]
    if {$at >= 0} { set authority [string range $authority $at+1 end] }
    return [list $authority $target]
}

# An authority -> {host port written}: written is 1 when a colon names a
# port (perhaps an empty or a bad one, the caller's to judge); a bracketed
# IPv6 literal loses its brackets. URL is for the error's words.
proc ::tacky::http::SplitHostPort {authority url} {
    if {[string index $authority 0] eq "\["} {
        set close [string first "\]" $authority]
        if {$close < 0} { Abort "bad url: $url" }
        set host [string range $authority 1 $close-1]
        set rest [string range $authority $close+1 end]
        if {[string index $rest 0] ne ":"} { return [list $host "" 0] }
        return [list $host [string range $rest 1 end] 1]
    }
    set colon [string last : $authority]
    if {$colon < 0} { return [list $authority "" 0] }
    return [list [string range $authority 0 $colon-1] [string range $authority $colon+1 end] 1]
}

# The URL a Location names, against BASE (a parsed URL): RFC 3986 §5.2's
# reference resolution for the references HTTP has. A scheme makes it
# absolute (a `://` inside a query does not), `//host/p` keeps only the
# scheme, a path is merged with the base's directory (never its query) and
# its dot segments removed; the fragment is the client's own.
proc ::tacky::http::Resolve {base location} {
    set location [DropFragment $location]
    if {[regexp {^[A-Za-z][A-Za-z0-9+.-]*:} $location]} { return [ParseUrl $location] }
    if {[regexp {[\x00-\x20\x7f]} $location]} { Abort "bad url: $location" }
    if {[string range $location 0 1] eq "//"} {
        return [ParseUrl [Scheme $base]:$location]
    }
    set target [dict get $base target]
    set q [string first ? $target]
    set path [if {$q >= 0} {string range $target 0 $q-1} else {string cat $target}]
    if {$location eq ""} {
        set next $target
    } elseif {[string index $location 0] eq "/"} {
        set next $location
    } elseif {[string index $location 0] eq "?"} {
        set next $path$location
    } else {
        set next [string range $path 0 [string last / $path]]$location
    }
    set q [string first ? $next]
    if {$q >= 0} {
        set next [RemoveDots [string range $next 0 $q-1]][string range $next $q end]
    } else {
        set next [RemoveDots $next]
    }
    dict set base target $next
    return $base
}

# RFC 3986 §5.2.4 on an absolute path.
proc ::tacky::http::RemoveDots {path} {
    set segments [lrange [split $path /] 1 end]
    set last [expr {[llength $segments] - 1}]
    set out {}
    set i 0
    foreach segment $segments {
        switch -- $segment {
            .  { if {$i == $last} { lappend out "" } }
            .. {
                set out [lrange $out 0 end-1]
                if {$i == $last} { lappend out "" }
            }
            default { lappend out $segment }
        }
        incr i
    }
    return /[join $out /]
}

# The loopback rule: whether a parsed URL may be dialled. https anywhere;
# plain http only to this machine (127.0.0.0/8, ::1, localhost in any
# case), so nothing leaves it in the clear. The client module http.tcl
# keeps the same rule and the same words for what a host asks.
proc ::tacky::http::Allowed {u} {
    if {[dict get $u https]} { return 1 }
    set host [string tolower [dict get $u host]]
    expr {$host in {localhost ::1}
        || [regexp {^127\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$} $host]}
}

# Same scheme, host (any case) and port: where the caller's headers, and a
# body carrying an OAuth secret, may go.
proc ::tacky::http::SameOrigin {a b} {
    expr {[dict get $a https] == [dict get $b https]
        && [string equal -nocase [dict get $a host] [dict get $b host]]
        && [dict get $a port] == [dict get $b port]}
}

# "http" or "https".
proc ::tacky::http::Scheme {u} {
    return [expr {[dict get $u https] ? "https" : "http"}]
}

# The Host header: brackets for an IPv6 literal, the port only when it is
# not the scheme's default.
proc ::tacky::http::HostHeader {u} {
    set host [dict get $u host]
    if {[string first : $host] >= 0} { set host \[$host\] }
    set default [expr {[dict get $u https] ? 443 : 80}]
    if {[dict get $u port] == $default} {string cat $host} else {string cat "$host:[dict get $u port]"}
}

# A parsed URL written out again (what a done's `url` and the refusals say).
proc ::tacky::http::Render {u} {
    return [Scheme $u]://[HostHeader $u][dict get $u target]
}
