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
#   ::tacky::hashcash::problem LABEL
#       "" for a label we will solve, else why not (a sentence fragment:
#       "malformed: ...", "too hard: ...").
#   ::tacky::hashcash::solve PREFIX LABEL DEADLINE_MS DONE FAIL
#       Starts a solve in slices of the event loop and returns its token.
#       DONE hears the solution; FAIL hears {deadline SECONDS} when the
#       solve outlasted DEADLINE_MS, or {malformed MESSAGE} when the native
#       solver refused the arguments. Neither is called once cancelled.
#   ::tacky::hashcash::cancel TOKEN
#       Stops a solve; an unknown or finished token is a no-op.
#
# With the tackycrypto extension a slice is 200000 digests in C
# (tacky::crypto::hashcash_solve), a few milliseconds and the whole of
# difficulty 4 to 5 in one go; without it (a build that has no FFI, the
# fallback for the browser) 512 digests of tcllib's pure Tcl. Either way the
# interpreter answers between slices (`after 0`), so a difficulty of several
# hex digits never freezes the thread.

package require sha256
catch {package require tacky::crypto}

namespace eval ::tacky::hashcash {
    # The label's length in hex digits is the difficulty: 16^n digests
    # expected. Our servers ask 4 locally and 6 in public; past 20 no client
    # would ever finish, so the challenge is refused as hostile, as is a
    # label no digest can end with (longer than MaxLabelBytes, or not hex).
    variable MaxLabelBytes 256
    variable MaxDifficulty 20
    # token -> {prefix P label L counter N deadline MS done CMD fail CMD timer ID}
    variable Solves
    array set Solves {}
    variable Seq 0
}

proc ::tacky::hashcash::problem {label} {
    variable MaxLabelBytes
    variable MaxDifficulty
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

proc ::tacky::hashcash::solve {prefix label deadlineMs done fail} {
    variable Solves
    variable Seq
    set token hc[incr Seq]
    set Solves($token) [dict create prefix $prefix label [string tolower $label] \
        counter 0 deadline [expr {[clock milliseconds] + $deadlineMs}] \
        seconds [expr {$deadlineMs / 1000}] done $done fail $fail \
        timer [after 0 [list ::tacky::hashcash::Slice $token]]]
    return $token
}

proc ::tacky::hashcash::cancel {token} {
    variable Solves
    if {![info exists Solves($token)]} return
    after cancel [dict get $Solves($token) timer]
    unset Solves($token)
}

# One slice of a solve: done, failed, or the next slice queued.
proc ::tacky::hashcash::Slice {token} {
    variable Solves
    if {![info exists Solves($token)]} return
    set s $Solves($token)
    dict with s {}
    if {[clock milliseconds] > $deadline} {
        unset Solves($token)
        {*}$fail [list deadline $seconds]
        return
    }
    set found ""
    if {[info commands ::tacky::crypto::hashcash_solve] ne ""} {
        set rc [catch {::tacky::crypto::hashcash_solve $prefix $label $counter 200000} result]
        if {$rc == 0} {
            set found "$prefix$result"
        } elseif {[lindex $::errorCode 3] eq "NOTFOUND"} {
            incr counter 200000
        } else {
            # Anything else is the extension refusing the arguments; the
            # label came from the challenger, so say so and stop.
            unset Solves($token)
            {*}$fail [list malformed $result]
            return
        }
    } else {
        for {set i 0} {$i < 512} {incr i} {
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
    dict set Solves($token) timer [after 0 [list ::tacky::hashcash::Slice $token]]
}
