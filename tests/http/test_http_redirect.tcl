# tacky/http/redirect.tcl: the redirect policy's decisions, as a table:
# where a hop goes, as which request, and every refusal in its words. The
# policy is a pure procedure (the caller's rule aside, a command it asks);
# the conformance suite drives the same rules over sockets.

source [file join [file dirname [info script]] helpers.tcl]

proc P {s} { ::tacky::http::ParseUrl $s }

# The hop from a request METHOD BODY_KIND (TEXT) to CUR, first sent to
# ORIGIN, answered STATUS with LOCATION -> {url method body_kind} or the
# refusal.
proc hop {cur status method bodyKind location args} {
    set from [dict create cur [P $cur] origin [P $cur] status $status method $method \
        body_kind $bodyKind text "" secret_body 0 rule ""]
    foreach {k v} $args {
        if {$k eq "origin"} { set v [P $v] }
        dict set from $k $v
    }
    if {[catch {::tacky::http::RedirectHop $from $location} hop]} { return $hop }
    list [::tacky::http::Render [dict get $hop url]] [dict get $hop method] [dict get $hop body_kind]
}

test http-redirect-methods {303, and 301/302 of anything but a GET, become a GET without a body; 307 and 308 repeat the request} -body {
    set out {}
    foreach status {301 302 303 307 308} {
        foreach {method kind} {GET none PUT file POST bytes} {
            lappend out "$status $method: [hop https://h/a $status $method $kind /b]"
        }
    }
    join $out \n
} -result {301 GET: https://h/b GET none
301 PUT: https://h/b GET none
301 POST: https://h/b GET none
302 GET: https://h/b GET none
302 PUT: https://h/b GET none
302 POST: https://h/b GET none
303 GET: https://h/b GET none
303 PUT: https://h/b GET none
303 POST: https://h/b GET none
307 GET: https://h/b GET none
307 PUT: https://h/b PUT file
307 POST: https://h/b POST bytes
308 GET: https://h/b GET none
308 PUT: https://h/b PUT file
308 POST: https://h/b POST bytes}

test http-redirect-never-down-from-tls {https to http is refused whatever the host; http to https is followed} -body {
    list [hop https://h/a 302 GET none http://h/b] [hop https://h/a 302 GET none http://127.0.0.1/b] \
        [hop http://127.0.0.1/a 302 GET none https://h/b]
} -result {{redirect from https to http refused: http://h/b} {redirect from https to http refused: http://127.0.0.1/b} {https://h/b GET none}}

test http-redirect-loopback-rule {plain http to plain http stays on this machine} -body {
    list [hop http://127.0.0.1:81/a 302 GET none http://localhost:82/b] \
        [hop http://127.0.0.1:81/a 302 GET none http://10.0.0.1/b] \
        [hop http://127.0.0.1:81/a 302 GET none //example.com/b]
} -result {{http://localhost:82/b GET none} {plain http only to this machine: http://10.0.0.1/b} {plain http only to this machine: http://example.com/b}}

proc only_h {url} { string match https://h/* $url }
proc says {answer url} { return $answer }

test http-redirect-the-callers-rule {the rule is asked with the resolved URL; false, an error or a non-boolean refuses} -body {
    set ::asked {}
    list [hop https://h/a 302 GET none /b rule only_h] [hop https://h/a 302 GET none https://o/b rule only_h] \
        [hop https://h/a 302 GET none /b rule {says yes}] [hop https://h/a 302 GET none /b rule {says 0}] \
        [hop https://h/a 302 GET none /b rule {says maybe}] [hop https://h/a 302 GET none /b rule {error boom}] \
        [hop https://h/a 302 GET none ../c?x#f rule {apply {{u} { lappend ::asked $u; return 1 }}}] $::asked
} -result {{https://h/b GET none} {redirect refused: https://o/b} {https://h/b GET none} {redirect refused: https://h/b} {redirect refused: https://h/b} {redirect refused: https://h/b} {https://h/c?x GET none} https://h/c?x}

test http-redirect-oauth-secrets-stay-home {a text body carrying an OAuth secret is repeated within its origin only; other bodies go anywhere} -body {
    set out {}
    foreach text {code=1 a=1&code_verifier=v refresh_token=r&x=1 x=1&client_secret=s codex=1 encode=2&x=code=1 ""} {
        lappend out [hop https://h/t 307 POST bytes https://o/t text $text] \
            [hop https://h/t 307 POST bytes /t2 text $text]
    }
    lappend out [hop https://h/t 303 POST bytes https://o/t text code=1] \
        [hop https://h/t 308 PUT file https://o/t]
} -result {{redirect refused: https://o/t} {https://h/t2 POST bytes} {redirect refused: https://o/t} {https://h/t2 POST bytes} {redirect refused: https://o/t} {https://h/t2 POST bytes} {redirect refused: https://o/t} {https://h/t2 POST bytes} {https://o/t POST bytes} {https://h/t2 POST bytes} {https://o/t POST bytes} {https://h/t2 POST bytes} {https://o/t POST bytes} {https://h/t2 POST bytes} {https://o/t GET none} {https://o/t PUT file}}

test http-redirect-json-secrets-stay-home {a JSON body with an OAuth secret's name in an object at any depth, however its letters are written, stays with its origin; the names as values or in other names, and other text, go anywhere} -body {
    lmap text {
        {{"code":"x"}} { {"a":1, "code_verifier" : "v"}} {{"grant":{"list":[1,{"refresh_token":"r"}]}}}
        {[{"client_secret":null}]} {{"\u0063ode":"x"}} {{"code\u005fverifier":"x"}}
        {{"grant_type":"code","a":["client_secret"]}} {{"codex":1,"encode":2}} {{"text":"say \"code\": 1"}} {"code": is a word}
    } { lindex [hop https://h/t 307 POST bytes https://o/t text $text] 0 }
} -result {redirect redirect redirect redirect redirect redirect https://o/t https://o/t https://o/t https://o/t}

test http-carries-secret-reads-every-letter-escaped {each of the four names is one with all its letters written as \u00XX, in either case of the hex; with one letter another it is none} -body {
    lmap name {code code_verifier refresh_token client_secret} {
        lmap fmt {%02x %02X} {
            set esc [join [lmap c [split $name ""] { string cat {\u00} [format $fmt [scan $c %c]] }] ""]
            list [::tacky::http::carries_secret "\{\"a\":\[\{\"$esc\" : 1\}\]\}"] \
                [::tacky::http::carries_secret "\{\"a\":\[\{\"x$esc\" : 1\}\]\}"]
        }
    }
} -result {{{1 0} {1 0}} {{1 0} {1 0}} {{1 0} {1 0}} {{1 0} {1 0}}}

test http-redirect-a-body-said-to-be-secret-stays-home {the spec's secret_body keeps any text body with its origin; the hop that drops the body goes on} -body {
    list [hop https://h/t 307 POST bytes https://o/t text opaque secret_body 1] \
        [hop https://h/t 307 POST bytes /t2 text opaque secret_body 1] \
        [hop https://h/t 302 POST bytes https://o/t text opaque secret_body 1]
} -result {{redirect refused: https://o/t} {https://h/t2 POST bytes} {https://o/t GET none}}

test http-redirect-a-file-said-to-be-secret-stays-home {the spec's secret_body keeps a file body with its origin too; a file nobody spoke for goes anywhere} -body {
    list [hop https://h/t 307 PUT file https://o/t secret_body 1] \
        [hop https://h/t 307 PUT file /t2 secret_body 1] \
        [hop https://h/t 302 POST file https://o/t secret_body 1] \
        [hop https://h/t 307 PUT file https://o/t]
} -result {{redirect refused: https://o/t} {https://h/t2 PUT file} {https://o/t GET none} {https://o/t PUT file}}

test http-redirect-the-origin-is-the-first-request {a secret may come back to the origin after a hop away} -body {
    hop https://o/t 307 POST bytes https://h/back origin https://h/t text code=1
} -result {https://h/back POST bytes}

test http-redirect-bad-locations {a Location that does not parse is the parser's words} -body {
    list [hop https://h/a 302 GET none ftp://h/x] [hop https://h/a 302 GET none "/a b"] \
        [hop https://h/a 302 GET none mailto:x]
} -result {{unsupported scheme in ftp://h/x} {bad url: /a b} {bad url: mailto:x}}
