# tacky::xmpp::sce: XEP-0420 Stanza Content Encryption, the envelope OMEMO 2
# (XEP-0384 >= 0.8, its "SCE Profile") encrypts, as node dicts and bytes.
# No client and no crypto beyond the padding's randomness: the caller
# encrypts what `serialize` gives and hands what it decrypted to `unwrap`.
#
#   ::tacky::xmpp::sce::wrap NODES -to JID -from JID ?-time 0|1|ms? ?-at US? ?-rpad 0|1?
#       -> the node <envelope xmlns='urn:xmpp:sce:1'><content>NODES</content>
#          <rpad>..</rpad><time stamp=..../><to jid=../><from jid=../></envelope>.
#          -to is the bare JID the stanza goes to (the contact for 1:1, the
#          room for groupchat), -from our own bare JID; a resource is
#          dropped. -time 1 (default) adds <time stamp='YYYY-MM-DDThh:mm:ssZ'/>,
#          now in UTC; -time ms the same with milliseconds (..:ss.mmmZ, as
#          XEP-0082 allows), for what a receiver orders by its time (a
#          XEP-0450 trust message); -at the time to write instead of now, in
#          epoch microseconds; -rpad 1 (default) adds <rpad> with 0 to 200 random
#          characters of the base64 alphabet. Every node must be
#          namespace-qualified (a body as jabber:client) and not one the
#          envelope may not carry (below): otherwise an error, never a
#          silent strip on the sending side.
#   ::tacky::xmpp::sce::serialize NODE  -> the node as UTF-8 bytes (a byte
#          array): tacky::core::xml::write, which writes xmlns wherever an
#          element's namespace differs from its parent's, so every content
#          child carries its own.
#   ::tacky::xmpp::sce::parse BYTES     -> the node. BYTES must be valid
#          UTF-8 and at most 1 MiB (the stream's stanza bound); the XML goes
#          through tacky::core::xml::parse, the stream reader's bounded
#          parser (no DTD, so no entities beyond the five predefined and
#          character references; no comments; one root; depth 100).
#   ::tacky::xmpp::sce::unwrap ENVELOPE -from JID -to JID ?-groupchat 0|1?
#                                       ?-allowed NSLIST? ?-stamp SECS? ?-skew SECS?
#       ENVELOPE is the decrypted bytes or an already parsed node. -> a dict
#          content  the content's children that may be read (below)
#          time     the <time> stamp as epoch seconds, "" when there is none
#          time_us  the same in microseconds, its fraction kept, "" for none
#          time_exact 1 when the stamp had a fraction, 0 when whole seconds
#          from     the from affix's bare JID, prepared (`jid norm`); "" when a
#                   1:1 envelope has none
#          to       the to affix's bare JID, prepared; "" when there is none
#          rpad_ok  1 (an envelope without <rpad> is refused)
#          dropped  {ns}tag of each content child that was discarded
#       -from is the sender's bare JID: the stanza's for 1:1, the occupant's
#          real JID as the room gives it for groupchat (XEP-0384 needs a
#          non-anonymous room). -to is the bare JID the stanza was addressed
#          to: ours for 1:1, the contact for a sent carbon, the room for
#          groupchat. -allowed keeps only content children of those
#          namespaces. With -stamp (the stanza's send time: its delay, or
#          when it arrived) a <time> more than -skew seconds (default 3600)
#          after it, or more than -behind seconds before it (default -skew;
#          a negative -behind sets no bound that way), is refused: XEP-0420
#          has a receiver check the stamp against the stanza's time.
#
# Affixes (XEP-0384's SCE Profile: rpad MUST, time MAY, from SHOULD, to MUST
# in a group chat). wrap writes all four, as QXmpp (Kaidan) does. unwrap
# refuses an envelope without <rpad>, a <from> other than -from, a <to>
# other than -to, a missing <to> with -groupchat 1 (a group message turned
# into a private one, or the other way round), a group chat envelope
# without <from>, a <time> that is not a XEP-0082 DateTime, and any affix
# or <content> given twice (xs:all: once each; two <from>s could tell two
# readers two senders). A missing <to> or <from> in 1:1 is accepted, since
# XEP-0384 does not require either there (from is a SHOULD) and the
# ratchet the envelope came out of binds the sender's device to its JID
# (PA2 L13 of 2026-11-20: a minimal OMEMO 2 sender's every message read as
# undecryptable); in a room the <from/> stays required, as the one thing
# tying the message to the real JID the room gave us. A longer
# <rpad> than ours is never refused (XEP-0420). Affixes of other namespaces
# or names are protocol extensions and are ignored. JIDs compare in their
# prepared form (`jid compared`), bare.
#
# Content children that are discarded on receipt (XEP-0420 "Server-processed
# Elements" and "Business Rules"): XEP-0334 hints (urn:xmpp:hints), XEP-0359
# <stanza-id/> (urn:xmpp:sid:0), XEP-0033 addresses
# (http://jabber.org/protocol/address), XEP-0380 <encryption/>
# (urn:xmpp:eme:0), and anything not namespace-qualified, which after
# parsing reads as the envelope's own urn:xmpp:sce:1 -- a nested <envelope>
# among them. -allowed {} (the default) filters nothing beyond these.
#
# Errors raise with -errorcode {TACKY_SCE REASON}, REASON one of TOO_LARGE,
# NOT_UTF8, MALFORMED (not XML), NOT_ENVELOPE, NO_CONTENT, DUPLICATE,
# NO_RPAD, NO_FROM, FROM_MISMATCH, NO_TO, TO_MISMATCH, BAD_TIME, TIME_SKEW,
# BAD_JID (wrap's or unwrap's own -to/-from), NO_NAMESPACE and FORBIDDEN
# (wrap's NODES), USAGE.
#
# A package of its own beside tacky::xmpp (whose files read and write no
# XML), indexed by tacky/xmpp/pkgIndex.tcl; omemo.tcl requires it for
# OMEMO 2's payload.
package require tacky::xmpp
package require tacky::core
package require tacky::crypto
package provide tacky::xmpp::sce 0.1

namespace eval ::tacky::xmpp::sce {
    variable NS urn:xmpp:sce:1
    # The stream's stanza bound (tacky-core MAX_STANZA_BYTES).
    variable MAX_BYTES 1048576
    variable RPAD_MAX 200
    variable ALPHABET ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/
    # Namespace -> the tags that may not be in an envelope ("*" every one).
    variable FORBIDDEN {
        urn:xmpp:hints *
        urn:xmpp:sid:0 stanza-id
        http://jabber.org/protocol/address *
        urn:xmpp:eme:0 *
    }
}

proc ::tacky::xmpp::sce::Fail {reason msg} {
    return -code error -level 2 -errorcode [list TACKY_SCE $reason] "sce: $msg"
}

proc ::tacky::xmpp::sce::Options {cmd args allowed defaults} {
    if {[llength $args] % 2} { Fail USAGE "$cmd: options come in pairs" }
    set o $defaults
    foreach {k v} $args {
        if {$k ni $allowed} { Fail USAGE "$cmd: unknown option \"$k\"" }
        dict set o $k $v
    }
    return $o
}

# A bare JID from JID, or "" when it is not one.
proc ::tacky::xmpp::sce::Bare {j} {
    if {$j eq "" || ![jid valid $j]} { return "" }
    return [jid bare $j]
}

proc ::tacky::xmpp::sce::Forbidden {ns tag} {
    variable FORBIDDEN
    variable NS
    if {$ns eq "" || $ns eq $NS} { return 1 }
    if {[dict exists $FORBIDDEN $ns]} {
        set t [dict get $FORBIDDEN $ns]
        if {$t eq "*" || $t eq $tag} { return 1 }
    }
    return 0
}

proc ::tacky::xmpp::sce::Rpad {} {
    variable RPAD_MAX
    variable ALPHABET
    binary scan [::tacky::crypto::random 2] Su r
    set n [expr {$r % ($RPAD_MAX + 1)}]
    if {$n == 0} { return "" }
    set out ""
    # 256 is a multiple of 64: each byte's low six bits are uniform.
    binary scan [::tacky::crypto::random $n] cu* bytes
    foreach b $bytes { append out [string index $ALPHABET [expr {$b & 63}]] }
    return $out
}

proc ::tacky::xmpp::sce::wrap {nodes args} {
    variable NS
    set o [Options wrap $args {-to -from -time -at -rpad} {-to "" -from "" -time 1 -at "" -rpad 1}]
    set to [Bare [dict get $o -to]]
    set from [Bare [dict get $o -from]]
    if {$to eq ""} { Fail BAD_JID "wrap: -to \"[dict get $o -to]\" is not a JID" }
    if {$from eq ""} { Fail BAD_JID "wrap: -from \"[dict get $o -from]\" is not a JID" }
    foreach n $nodes {
        if {[catch {dict get $n tag} tag] || [catch {dict get $n ns} ns]} {
            Fail USAGE "wrap: not a node: $n"
        }
        if {$ns eq "" || $ns eq $NS} {
            Fail NO_NAMESPACE "wrap: <$tag> has no namespace of its own"
        }
        if {[Forbidden $ns $tag]} {
            Fail FORBIDDEN "wrap: <$tag xmlns='$ns'> may not be in an envelope"
        }
    }
    set kids [list [dict create tag content ns "" attrs {} body {} tail {} children $nodes]]
    if {[dict get $o -rpad]} {
        lappend kids [dict create tag rpad ns "" attrs {} body [Rpad] tail {} children {}]
    }
    set how [dict get $o -time]
    if {$how ni {0 1 ms}} { Fail USAGE "wrap: -time must be 0, 1 or ms, not \"$how\"" }
    if {$how ne "0"} {
        set at [dict get $o -at]
        if {$at eq ""} {
            set at [tacky::clock microseconds]
        } elseif {![string is wide -strict $at] || $at < 0} {
            Fail USAGE "wrap: -at must be epoch microseconds, not \"$at\""
        }
        set stamp [clock format [expr {$at / 1000000}] -format %Y-%m-%dT%H:%M:%S -gmt 1]
        if {$how eq "ms"} { append stamp [format .%03d [expr {($at / 1000) % 1000}]] }
        append stamp Z
        lappend kids [dict create tag time ns "" attrs [list stamp $stamp] body {} tail {} children {}]
    }
    lappend kids [dict create tag to ns "" attrs [list jid $to] body {} tail {} children {}]
    lappend kids [dict create tag from ns "" attrs [list jid $from] body {} tail {} children {}]
    return [dict create tag envelope ns $NS attrs {} body {} tail {} children $kids]
}

proc ::tacky::xmpp::sce::serialize {node} {
    if {[catch {::tacky::core::xml::write $node} xml]} {
        Fail MALFORMED "serialize: $xml"
    }
    return [encoding convertto utf-8 $xml]
}

proc ::tacky::xmpp::sce::parse {bytes} {
    variable MAX_BYTES
    if {[string length $bytes] > $MAX_BYTES} {
        Fail TOO_LARGE "parse: [string length $bytes] bytes, over the $MAX_BYTES an envelope may be"
    }
    if {[catch {encoding convertfrom -profile strict utf-8 $bytes} text]} {
        Fail NOT_UTF8 "parse: the envelope is not UTF-8"
    }
    if {[catch {::tacky::core::xml::parse $text} node]} {
        Fail MALFORMED "parse: $node"
    }
    return $node
}

# A XEP-0082 DateTime -> epoch seconds, or "" when it is not one.
proc ::tacky::xmpp::sce::Stamp {s} {
    # The form senders write, UTC with a Z and maybe a fraction, read by
    # position: the general pattern below is some 8 us of the regexp
    # engine's time, and every OMEMO 2 message has a <time/>.
    if {[string length $s] >= 20 && [string index $s end] eq "Z"
            && [string index $s 4] eq "-" && [string index $s 7] eq "-"
            && [string index $s 10] eq "T" && [string index $s 13] eq ":"
            && [string index $s 16] eq ":"
            && [string is digit -strict [string range $s 0 3][string range $s 5 6][string range $s 8 9][string range $s 11 12][string range $s 14 15][string range $s 17 18]]
            && ([string length $s] == 20 || ([string index $s 19] eq "."
                && [string is digit -strict [string range $s 20 end-1]]))} {
        set y [string range $s 0 3]
        set mo [string range $s 5 6]
        set d [string range $s 8 9]
        set h [string range $s 11 12]
        set mi [string range $s 14 15]
        set sec [string range $s 17 18]
        set zone Z
    } elseif {![regexp {^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.\d+)?(Z|([+-])(\d\d):(\d\d))$} \
              $s -> y mo d h mi sec zone sign zh zm]} {
        return ""
    }
    scan "$mo $d $h $mi $sec" "%d %d %d %d %d" mo d h mi sec
    if {$mo < 1 || $mo > 12 || $d < 1 || $d > 31 || $h > 23 || $mi > 59 || $sec > 60} {
        return ""
    }
    if {$sec == 60} { set sec 59 }
    if {[catch {clock scan "$y-$mo-$d $h:$mi:$sec" -format "%Y-%m-%d %H:%M:%S" -gmt 1} t]} {
        return ""
    }
    # clock scan rolls 2024-02-31 into March: refuse a day the month lacks.
    if {[clock format $t -format %d -gmt 1] != $d} { return "" }
    if {$zone ne "Z"} {
        scan "$zh $zm" "%d %d" zh zm
        if {$zh > 23 || $zm > 59} { return "" }
        set off [expr {$zh * 3600 + $zm * 60}]
        set t [expr {$sign eq "+" ? $t - $off : $t + $off}]
    }
    return $t
}

proc ::tacky::xmpp::sce::unwrap {envelope args} {
    variable NS
    set o [Options unwrap $args {-from -to -groupchat -allowed -stamp -skew -behind} \
               {-from "" -to "" -groupchat 0 -allowed "" -stamp "" -skew 3600 -behind ""}]
    set wantFrom [Bare [dict get $o -from]]
    set wantTo [Bare [dict get $o -to]]
    if {$wantFrom eq ""} { Fail BAD_JID "unwrap: -from \"[dict get $o -from]\" is not a JID" }
    if {$wantTo eq ""} { Fail BAD_JID "unwrap: -to \"[dict get $o -to]\" is not a JID" }

    if {[dict get $o -behind] eq ""} { dict set o -behind [dict get $o -skew] }
    foreach k {-stamp -skew -behind} {
        set v [dict get $o $k]
        if {$v ne "" && ![string is wide -strict $v]} { Fail USAGE "unwrap: $k \"$v\" is not seconds" }
    }
    if {![string is boolean -strict [dict get $o -groupchat]]} {
        Fail USAGE "unwrap: -groupchat is 0 or 1"
    }

    # XML (bytes) opens with "<"; a node dict never does.
    if {[string index [string trimleft $envelope] 0] eq "<"} {
        set node [parse $envelope]
    } else {
        set node $envelope
        if {[catch {
            foreach k {tag ns children} { dict get $node $k }
            foreach c [dict get $node children] { dict get $c tag; dict get $c ns }
        }]} {
            Fail MALFORMED "unwrap: neither XML nor a node"
        }
    }
    if {[dict get $node tag] ne "envelope" || [dict get $node ns] ne $NS} {
        Fail NOT_ENVELOPE "unwrap: <[dict get $node tag] xmlns='[dict get $node ns]'> is not an SCE envelope"
    }

    set seen [dict create]
    foreach c [dict get $node children] {
        set ns [dict get $c ns]
        if {$ns ne "" && $ns ne $NS} continue
        set tag [dict get $c tag]
        if {$tag ni {content rpad time to from}} continue
        if {[dict exists $seen $tag]} { Fail DUPLICATE "unwrap: <$tag> appears twice" }
        dict set seen $tag $c
    }
    if {![dict exists $seen content]} { Fail NO_CONTENT "unwrap: no <content>" }
    if {![dict exists $seen rpad]} { Fail NO_RPAD "unwrap: no <rpad> (XEP-0384 requires one)" }
    set from ""
    if {[dict exists $seen from]} {
        set fromAttr [expr {[dict exists $seen from attrs jid] ? [dict get $seen from attrs jid] : ""}]
        set from [Bare $fromAttr]
        if {$from eq "" || [jid compared $from] ne [jid compared $wantFrom]} {
            Fail FROM_MISMATCH "unwrap: <from jid='$fromAttr'/> is not the sender $wantFrom"
        }
    } elseif {[dict get $o -groupchat]} {
        Fail NO_FROM "unwrap: a group chat envelope without <from>"
    }

    set to ""
    if {[dict exists $seen to]} {
        set toAttr [expr {[dict exists $seen to attrs jid] ? [dict get $seen to attrs jid] : ""}]
        set to [Bare $toAttr]
        if {$to eq "" || [jid compared $to] ne [jid compared $wantTo]} {
            Fail TO_MISMATCH "unwrap: <to jid='$toAttr'/> is not $wantTo"
        }
    } elseif {[dict get $o -groupchat]} {
        Fail NO_TO "unwrap: a group chat envelope without <to>"
    }

    set time ""
    set timeUs ""
    set exact 0
    if {[dict exists $seen time]} {
        set s [expr {[dict exists $seen time attrs stamp] ? [dict get $seen time attrs stamp] : ""}]
        set time [Stamp $s]
        if {$time eq ""} { Fail BAD_TIME "unwrap: <time stamp='$s'/> is not a XEP-0082 DateTime" }
        set timeUs [expr {$time * 1000000}]
        if {[regexp {T\d\d:\d\d:\d\d\.(\d+)} $s -> frac]} {
            set exact 1
            scan [string range ${frac}000000 0 5] %d us
            incr timeUs $us
        }
        set ref [dict get $o -stamp]
        if {$ref ne ""} {
            set behind [dict get $o -behind]
            if {$time - $ref > [dict get $o -skew] || ($behind >= 0 && $ref - $time > $behind)} {
                Fail TIME_SKEW "unwrap: <time> is [expr {$time - $ref}] s off the stanza's time"
            }
        }
    }

    set allowed [dict get $o -allowed]
    set content {}
    set dropped {}
    foreach c [dict get $seen content children] {
        set ns [dict get $c ns]
        set tag [dict get $c tag]
        if {[Forbidden $ns $tag] || ($allowed ne "" && $ns ni $allowed)} {
            lappend dropped "{$ns}$tag"
            continue
        }
        lappend content $c
    }
    if {$to ne ""} { set to [jid norm $to] }
    if {$from ne ""} { set from [jid norm $from] }
    return [dict create content $content time $time time_us $timeUs time_exact $exact \
        from $from to $to rpad_ok 1 dropped $dropped]
}
