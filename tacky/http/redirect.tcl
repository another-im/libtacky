# redirect.tcl - the redirect policy (sourced by http.tcl): whether a 301,
# 302, 303, 307 or 308 with a Location is followed, where to, and as which
# request. RedirectHop decides, with no state of its own; Redirect is the
# transfer's step that applies the decision and starts the next exchange.
# A 3xx without a Location is an answer like any other (receive.tcl).
#
# The rules, in the order they are judged:
#
#   1. The Location resolves against the URL that answered (url.tcl); one
#      that does not parse ends the transfer with its reason.
#   2. Never down from TLS: https -> http is refused ("redirect from https
#      to http refused: LOCATION"), so an upload or a share never goes in
#      the clear to a host the answer chose.
#   3. The loopback rule: plain http only to this machine ("plain http only
#      to this machine: URL").
#   4. The caller's rule (the spec's redirect_allowed, the transfer
#      module's -redirect-allowed), asked `{*}CMD URL` with the resolved URL
#      before anything is dialled: false or an error refuses ("redirect
#      refused: URL"), and the refused host is never connected to. The
#      answer `public` follows the hop and makes the rest of the transfer
#      public-only (spec.tcl's `public`) from that hop on: a hop that
#      leaves the host a caller trusts for its own (an automatic fetch
#      from the account's own server) is held to the public internet like
#      any other host's.
#   5. 303, and 301/302 of a request that is not a GET, become a GET with
#      no body; 307 and 308 repeat the request as it was, a file body from
#      its start.
#   6. A text body that still goes with it and is a secret (the spec's
#      `secret_body`, or one that carries an OAuth secret: code,
#      code_verifier, refresh_token, client_secret, RFC 6749 §4.1.3, §6,
#      in a form or in JSON) stays with its origin, as the caller's
#      headers do ("redirect refused: URL").
#   7. At most MAX_REDIRECTS hops ("stopped after 10 redirects").
#
# The caller's headers follow only within the origin: that is the request
# head's rule (request.tcl), judged at each exchange.

# The hop a redirect makes. FROM is a dict of the exchange that answered:
# cur origin status method body_kind text secret_body rule (the parsed URLs
# it went to and started from, the answer's status, the request's method and
# body kind, a text body, the spec's word on it, the caller's rule).
# -> {url U method M body_kind K public P}, U parsed, P 1 when the caller's
# rule answered `public`; or Abort with the refusal's words (rules 1 to 6).
proc ::tacky::http::RedirectHop {from location} {
    set cur [dict get $from cur]
    set next [Resolve $cur $location]
    if {[dict get $cur https] && ![dict get $next https]} {
        Abort "redirect from https to http refused: $location"
    }
    if {![Allowed $next]} { Abort "plain http only to this machine: [Render $next]" }
    set to [Render $next]
    set rule [dict get $from rule]
    set public 0
    if {$rule ne ""} {
        if {[catch {{*}$rule $to} ok]} { Abort "redirect refused: $to" }
        if {$ok eq "public"} {
            set public 1
        } elseif {![string is true -strict $ok]} {
            Abort "redirect refused: $to"
        }
    }
    set method [dict get $from method]
    set bodyKind [dict get $from body_kind]
    set status [dict get $from status]
    if {$status == 303 || ($status in {301 302} && $method ne "GET")} {
        set method GET
        set bodyKind none
    }
    if {$bodyKind eq "bytes" && ![SameOrigin [dict get $from origin] $next]
            && [SecretBody [dict get $from secret_body] [dict get $from text]]} {
        Abort "redirect refused: $to"
    }
    return [dict create url $next method $method body_kind $bodyKind public $public]
}

# Whether a text body is a secret: the caller says so (SAID), or it carries
# one of OAuth's.
proc ::tacky::http::SecretBody {said text} {
    expr {$said || [CarriesOAuthSecret $text]}
}

# Whether a body carries one of OAuth's secrets: a form's field, or a member
# of a JSON object at any depth. Read from the text, whatever its type says:
# in JSON a string followed by a colon is a member's name and nothing else.
proc ::tacky::http::CarriesOAuthSecret {text} {
    if {[regexp {(?:^|&)(?:code|code_verifier|refresh_token|client_secret)=} $text]} { return 1 }
    if {![regexp {^[\s\uFEFF]*[\[\{]} $text]} { return 0 }
    # A name's letters may be written as \u0063.
    set text [regsub -all -command {\\u00([4-7][0-9A-Fa-f])} $text {apply {{all hex} {
        set c [format %c [scan $hex %x]]
        if {[regexp {[a-z_]} $c]} { return $c }
        return $all
    }}}]
    regexp {"(?:code|code_verifier|refresh_token|client_secret)"\s*:} $text
}

# The step: transfer T's answer was a redirect to LOCATION.
proc ::tacky::http::Redirect {t location} {
    variable MAX_REDIRECTS
    set from [dict create cur [Get $t cur] origin [Get $t origin] status [Get $t status] \
        method [Get $t method] body_kind [Get $t body_kind] text [Get $t text] \
        secret_body [Get $t secret_body] rule [Get $t rule]]
    set hop [RedirectHop $from $location]
    if {[Bump $t redirects] > $MAX_REDIRECTS} {
        Abort "stopped after $MAX_REDIRECTS redirects"
    }
    Put $t cur [dict get $hop url]
    Put $t method [dict get $hop method]
    Put $t body_kind [dict get $hop body_kind]
    # Once public-only, the transfer stays so for every later hop.
    if {[dict get $hop public]} { Put $t public 1 }
    Exchange $t
}
