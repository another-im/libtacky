# ::tacky::hashcash — the XEP-0158 SHA-256 proof of work, solved for whoever
# asks: an account's registration (register.tcl) and a challenge that
# arrives in a message, a room's on a join (captcha.tcl).
#
# The challenge is a form field `SHA-256` whose label is a hex suffix (the
# server's ejabberd_captcha mk_pow_field, `captcha_pow: N` digits); the
# answer is `<prefix><counter>` whose lowercase hex SHA-256 ends with the
# label, the prefix being the form's `from` field (ejabberd's verify_pow
# checks both, and the challenge id the form carries beside it).
#
#   ::tacky::hashcash::problem LABEL ?PREFIX?
#       "" for a label (and prefix) we will solve, else why not (a sentence
#       fragment: "malformed: ...", "too hard: ...").
#   ::tacky::hashcash::solve PREFIX LABEL DEADLINE_MS DONE FAIL ?PROGRESS? ?EVERY_MS?
#       Starts a solve in slices of the event loop and returns its token.
#       PROGRESS (since 1.3.0-rc1, the anonymous login's proof of work)
#       hears the counters tried so far, at most once per EVERY_MS (500).
#       DONE hears the solution; FAIL hears {deadline SECONDS} when the
#       solve outlasted DEADLINE_MS, or {malformed MESSAGE} when the native
#       solver refused the arguments or `problem` refuses them (a prefix
#       longer than a JID). Neither is called once cancelled.
#   ::tacky::hashcash::cancel TOKEN
#       Stops a solve; an unknown or finished token is a no-op.
#
# With the tackycrypto extension a slice is up to 200000 digests in C
# (tacky::crypto::hashcash_solve), a few milliseconds and the whole of
# difficulty 4 to 5 in one go; without it (a build that has no FFI, the
# fallback for the browser) up to 512 digests of tcllib's pure Tcl. Each
# digest hashes the whole prefix, which the challenger chose: a slice is cut
# to SliceBytes (SliceTries), and a prefix longer than a JID is refused, so
# that a slice stays milliseconds whatever the prefix (audit 2026-10-30 A1
# H1: a 120 KB `from` field held one 200000-digest slice ten seconds).
# Either way the interpreter answers between slices (`after 0`), so a
# difficulty of several hex digits never freezes the thread.

package require sha256
catch {package require tacky::crypto}

namespace eval ::tacky::hashcash {
    # The label's length in hex digits is the difficulty: 16^n digests
    # expected. Our servers ask 4 locally and 6 in public; past 20 no client
    # would ever finish, so the challenge is refused as hostile, as is a
    # label no digest can end with (longer than MaxLabelBytes, or not hex).
    variable MaxLabelBytes 256
    variable MaxDifficulty 20
    # The prefix is a JID (ejabberd hashes the challenged JID, jid:encode),
    # and a JID is at most 3071 bytes (RFC 7622 3.1).
    variable MaxPrefixBytes 3071
    # The bytes one slice may hash, native and pure Tcl: about 10 ms each.
    variable SliceBytes {native 16777216 tcl 262144}
    # token -> {prefix P label L counter N deadline MS done CMD fail CMD timer ID}
    variable Solves
    array set Solves {}
    variable Seq 0
}

proc ::tacky::hashcash::problem {label {prefix ""}} {
    variable MaxLabelBytes
    variable MaxDifficulty
    variable MaxPrefixBytes
    set pn [string length [encoding convertto utf-8 $prefix]]
    if {$pn > $MaxPrefixBytes} {
        return "malformed: the prefix is $pn bytes, at most $MaxPrefixBytes are accepted"
    }
    set n [string length $label]
    if {$n > $MaxLabelBytes} {
        return "malformed: the label is $n characters, at most $MaxLabelBytes are accepted"
    }
    if {![regexp {^[0-9A-Fa-f]+$} $label]} {
        return "malformed: the label is not hexadecimal"
    }
    if {$n > $MaxDifficulty} {
        return "too hard: $n hex digits, at most $MaxDifficulty are accepted"
    }
    return ""
}

proc ::tacky::hashcash::solve {prefix label deadlineMs done fail {progress ""} {everyMs 500}} {
    variable Solves
    variable Seq
    set token hc[incr Seq]
    set why [problem $label $prefix]
    if {$why ne ""} {
        # Refused as the solver would refuse it, from the event loop as
        # every other answer comes.
        set Solves($token) [dict create done $done fail $fail \
            timer [tacky::clock after 0 [list ::tacky::hashcash::Refuse $token $why]]]
        return $token
    }
    set pn [string length [encoding convertto utf-8 $prefix]]
    set Solves($token) [dict create prefix $prefix label [string tolower $label] \
        counter 0 deadline [expr {[tacky::clock milliseconds] + $deadlineMs}] \
        seconds [expr {$deadlineMs / 1000}] done $done fail $fail \
        native [SliceTries $pn 1] tcl [SliceTries $pn 0] \
        progress $progress every $everyMs lastp [tacky::clock milliseconds] \
        timer [tacky::clock after 0 [list ::tacky::hashcash::Slice $token]]]
    return $token
}

# How many digests one slice tries for a prefix of $prefixBytes: 200000
# natively and 512 in pure Tcl, fewer as the prefix grows, so that a slice
# hashes at most SliceBytes; at least one.
proc ::tacky::hashcash::SliceTries {prefixBytes native} {
    variable SliceBytes
    set cap [expr {$native ? 200000 : 512}]
    set budget [dict get $SliceBytes [expr {$native ? "native" : "tcl"}]]
    # The counter's decimal digits ride along: 20 at most.
    expr {max(1, min($cap, $budget / ($prefixBytes + 20)))}
}

proc ::tacky::hashcash::Refuse {token why} {
    variable Solves
    if {![info exists Solves($token)]} return
    set fail [dict get $Solves($token) fail]
    unset Solves($token)
    {*}$fail [list malformed $why]
}

proc ::tacky::hashcash::cancel {token} {
    variable Solves
    if {![info exists Solves($token)]} return
    tacky::clock after cancel [dict get $Solves($token) timer]
    unset Solves($token)
}

# One slice of a solve: done, failed, or the next slice queued.
proc ::tacky::hashcash::Slice {token} {
    variable Solves
    if {![info exists Solves($token)]} return
    set s $Solves($token)
    dict with s {}
    if {[tacky::clock milliseconds] > $deadline} {
        unset Solves($token)
        {*}$fail [list deadline $seconds]
        return
    }
    set found ""
    if {[info commands ::tacky::crypto::hashcash_solve] ne ""} {
        set rc [catch {::tacky::crypto::hashcash_solve $prefix $label $counter $native} result]
        if {$rc == 0} {
            set found "$prefix$result"
        } elseif {[lindex $::errorCode 3] eq "NOTFOUND"} {
            incr counter $native
        } else {
            # Anything else is the extension refusing the arguments; the
            # label came from the challenger, so say so and stop.
            unset Solves($token)
            {*}$fail [list malformed $result]
            return
        }
    } else {
        for {set i 0} {$i < $tcl} {incr i} {
            set candidate "$prefix$counter"
            if {[string match "*$label" [::sha2::sha256 -hex $candidate]]} {
                set found $candidate
                break
            }
            incr counter
        }
    }
    if {$found ne ""} {
        unset Solves($token)
        {*}$done $found
        return
    }
    dict set Solves($token) counter $counter
    if {$progress ne "" && [tacky::clock milliseconds] - $lastp >= $every} {
        dict set Solves($token) lastp [tacky::clock milliseconds]
        if {[catch {{*}$progress $counter} err]} { catch {jlog warn "hashcash progress: $err"} }
        if {![info exists Solves($token)]} return
    }
    dict set Solves($token) timer [tacky::clock after 0 [list ::tacky::hashcash::Slice $token]]
}
