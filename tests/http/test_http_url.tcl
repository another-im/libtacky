# tacky/http/url.tcl: parsing, resolution against the URL that answered,
# the loopback rule and the renderings, as tables. Pure procedures, no
# event loop.

source [file join [file dirname [info script]] helpers.tcl]

proc P {s} { ::tacky::http::ParseUrl $s }
# The error a URL that does not parse gives, or "" when it parses.
proc Perr {s} { if {[catch {P $s} m]} { return $m }; return "" }
proc R {base location} { ::tacky::http::Render [::tacky::http::Resolve [P $base] $location] }

test http-url-parts {scheme, host, port and target of the shapes a URL takes} -body {
    lmap u {
        https://h https://h/ http://h:8080/a/b?c=d HTTPS://H/x https://h?q=1 https://h/p#frag
        https://user:pw@h/p https://a@b@h/p {https://[2001:db8::1]/} {https://[2001:db8::1]:8443/x}
        {http://[::1]} https://h:443/x http://h:0/ https://h:65535/
    } { P $u }
} -result [list \
    {https 1 host h port 443 target /} {https 1 host h port 443 target /} \
    {https 0 host h port 8080 target /a/b?c=d} {https 1 host H port 443 target /x} \
    {https 1 host h port 443 target /?q=1} {https 1 host h port 443 target /p} \
    {https 1 host h port 443 target /p} {https 1 host h port 443 target /p} \
    {https 1 host 2001:db8::1 port 443 target /} {https 1 host 2001:db8::1 port 8443 target /x} \
    {https 0 host ::1 port 80 target /} {https 1 host h port 443 target /x} \
    {https 0 host h port 0 target /} {https 1 host h port 65535 target /}]

test http-url-refusals {what does not parse, and the words it says} -body {
    lmap u [list ftp://h/ h/x //h/x https:/h https:// http://:80/ http://h:/ http://h:x/ \
        http://h:65536/ http://h:123456/ {http://[::1/x} "https://h/a b" "https://h/\x7f" \
        "https://h/\x00" https://h/ok] { Perr $u }
} -result [list {unsupported scheme in ftp://h/} {bad url: h/x} {bad url: //h/x} \
    {bad url: https:/h} {bad url: https://} {bad url: http://:80/} {bad port in http://h:/} \
    {bad port in http://h:x/} {bad port in http://h:65536/} {bad port in http://h:123456/} \
    {bad url: http://[::1/x} {bad url: https://h/a b} "bad url: https://h/\x7f" \
    "bad url: https://h/\x00" {}]

test http-url-fragment-never-sent {the fragment is dropped before anything else is judged} -body {
    list [dict get [P {https://h/a?b#c d}] target] [Perr "https://h/x#\r\n"]
} -result {/a?b {}}

test http-url-resolve-table {a Location against the URL that answered: RFC 3986 §5.2 for the references HTTP has} -body {
    set base https://h:8443/a/b/c?q=1
    lmap location {
        /x x ./x ../x ../../x ../../../x . .. ?z #f "" //o/p //o:81/p
        http://127.0.0.1/x HTTPS://O/p x?y=1 ./a/./b/../c /a/b/../../.. /x/./ /x/.
    } { R $base $location }
} -result [list \
    https://h:8443/x https://h:8443/a/b/x https://h:8443/a/b/x https://h:8443/a/x https://h:8443/x \
    https://h:8443/x https://h:8443/a/b/ https://h:8443/a/ https://h:8443/a/b/c?z \
    https://h:8443/a/b/c?q=1 https://h:8443/a/b/c?q=1 https://o/p https://o:81/p \
    http://127.0.0.1/x https://O/p https://h:8443/a/b/x?y=1 https://h:8443/a/b/a/c https://h:8443/ \
    https://h:8443/x/ https://h:8443/x/]

test http-url-resolve-refusals {a Location that does not parse ends with the parser's words} -body {
    set base https://h/a
    lmap location [list mailto:x ftp://o/ "/a b" "x\ty" http:x] {
        catch {R $base $location} m; set m
    }
} -result [list {bad url: mailto:x} {unsupported scheme in ftp://o/} {bad url: /a b} "bad url: x\ty" {bad url: http:x}]

test http-url-loopback-rule {plain http only to 127.0.0.0/8, ::1 and localhost in any case; https anywhere} -body {
    lmap u {
        http://127.0.0.1/ http://127.1.2.3:9/ http://127.255.255.255/ {http://[::1]/} http://localhost/
        http://LOCALHOST:81/ https://example.com/ https://10.0.0.1/ http://0.0.0.0/ http://10.0.0.1/
        http://127.0.0.1.example/ http://localhost.example/ {http://[::2]/} {http://[::ffff:127.0.0.1]/}
        http://128.0.0.1/ http://127.0.0/ http://example.com/
    } { ::tacky::http::Allowed [P $u] }
} -result {1 1 1 1 1 1 1 1 0 0 0 0 0 0 0 0 0}

test http-url-same-origin {scheme, host in any case and port} -body {
    set a [P https://Host.example/x]
    lmap u {https://host.EXAMPLE:443/y http://host.example/ https://host.example:444/ https://other/} {
        ::tacky::http::SameOrigin $a [P $u]
    }
} -result {1 0 0 0}

test http-url-host-header-numeric-looking-host {a host that reads as a number is the Host header as written} -body {
    lmap u {https://0x7f000001/ http://007/ https://1e5:443/} {
        ::tacky::http::HostHeader [P $u]
    }
} -result {0x7f000001 007 1e5}

test http-url-host-header-and-render {Host has brackets for IPv6 and the port only when not the default; Render writes the URL back} -body {
    set out {}
    foreach u {https://h/a {https://[::1]:8443/x?y} http://h:443/ https://h:80/ http://LocalHost:80/p} {
        lappend out [::tacky::http::HostHeader [P $u]] [::tacky::http::Render [P $u]]
    }
    set out
} -result {h https://h/a {[::1]:8443} {https://[::1]:8443/x?y} h:443 http://h:443/ h:80 https://h:80/ LocalHost http://LocalHost/p}
