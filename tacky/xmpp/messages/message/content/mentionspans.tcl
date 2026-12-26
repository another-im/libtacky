# Mentions as places in a body: the ones a host asks for checked, moved as
# the text is changed on its way out, kept through a correction, and a nick
# named in the words alone. No wire form is known here (mentions.tcl,
# references.tcl).

# The caller's -mentions for a body we send, as the dicts the row keeps;
# an error for the first that does not fit the body or names no JID.
# A person (kind user, or none) is {begin B end E uri xmpp:...}, as strict
# as it always was, with an occupant_id or a jid (a bare JID) of the
# caller's kept beside; a group, kind everyone or kind role (with role
# moderator, participant or visitor), may leave out its span (or give 0
# and 0) and its uri, and a uri it gives is an xmpp: JID. Whatever else a
# mention carries (noping, active) is dropped.
proc CheckMentions {body mentions} {
    set len [string length $body]
    set out {}
    foreach m $mentions {
        if {[catch {dict size $m}]} {
            error "send: a mention is {begin B end E uri xmpp:...}, got \"$m\""
        }
        set kind [dict getdef $m kind ""]
        if {$kind ni {"" user everyone role}} {
            error "send: mention kind \"$kind\" is not user, everyone or role"
        }
        set group [expr {$kind in {everyone role}}]
        if {$group && ![dict exists $m begin] && ![dict exists $m end]} {
            set b 0
            set e 0
        } elseif {[catch {dict get $m begin} b] || [catch {dict get $m end} e]
                || !$group && ![dict exists $m uri]} {
            error "send: a mention is {begin B end E uri xmpp:...}, got \"$m\""
        }
        set uri [dict getdef $m uri ""]
        if {$group && [::tacky::xmpp::isint $b] && [::tacky::xmpp::isint $e]
                && $b == 0 && $e == 0} {
            # No span: the group is named, no word of the body marked.
        } elseif {![::tacky::xmpp::isint $b] || ![::tacky::xmpp::isint $e]
                || $b < 0 || $e <= $b || $e > $len} {
            error "send: mention $b-$e is not a range of the body"
        }
        if {!($group && $uri eq "") && ![MentionUriOk $uri]} {
            error "send: mention uri \"$uri\" is not an xmpp: JID"
        }
        set d [dict create begin [expr {$b}] end [expr {$e}] uri $uri]
        if {$kind eq "role"} {
            set role [dict getdef $m role ""]
            if {$role ni {moderator participant visitor}} {
                error "send: a role mention names moderator, participant or visitor, not \"$role\""
            }
            dict set d kind role
            dict set d role $role
        } elseif {$kind eq "everyone"} {
            dict set d kind everyone
        } else {
            set occ [dict getdef $m occupant_id ""]
            set who [dict getdef $m jid ""]
            if {$occ ne ""} {
                dict set d occupant_id $occ
            } elseif {$who ne ""} {
                if {![jid valid $who] || [jid resource $who] ne ""} {
                    error "send: mention jid \"$who\" is not a bare JID"
                }
                dict set d jid [jid norm $who]
            }
        }
        lappend out $d
    }
    return $out
}

# $mentions, offsets into $raw, as offsets into [XmlText $raw]: each
# begin and end moved back by the characters XmlText drops before it, so
# a mention still marks the words it marked (XEP-0426 §2 counts in the
# body sent). Whatever is not a mention's span is left for CheckMentions.
proc XmlTextMentions {raw mentions} {
    set gone [regexp -all -indices -inline \
        {[\x00-\x08\x0B\x0C\x0E-\x1F\uD800-\uDFFF\uFFFE\uFFFF]} $raw]
    if {![llength $gone] || ![llength $mentions]} { return $mentions }
    lmap m $mentions {
        if {![catch {dict size $m}]} {
            foreach k {begin end} {
                if {![dict exists $m $k] || ![::tacky::xmpp::isint [dict get $m $k]]} continue
                set at [dict get $m $k]
                set n 0
                foreach g $gone {
                    if {[lindex $g 0] >= $at} break
                    incr n
                }
                dict set m $k [expr {$at - $n}]
            }
        }
        set m
    }
}

# A caption's -mentions (send_file, send_album, set_caption)
# as CheckMentions takes them for the caption as sent: offsets into RAW as
# the host gave it, moved past what XmlText drops and the white space
# trimmed off its start; none
# for an empty caption.
proc CaptionMentions {raw caption mentions} {
    if {$caption eq "" || ![llength $mentions]} { return {} }
    set mentions [XmlTextMentions $raw $mentions]
    set text [XmlText $raw]
    set lead [expr {[string length $text] - [string length [string trimleft $text]]}]
    if {$lead} {
        set mentions [lmap m $mentions {
            if {![catch {dict size $m}] && !([dict getdef $m begin 0] == 0 && [dict getdef $m end 0] == 0)} {
                foreach k {begin end} {
                    if {[dict exists $m $k] && [::tacky::xmpp::isint [dict get $m $k]]} {
                        dict set m $k [expr {[dict get $m $k] - $lead}]
                    }
                }
            }
            set m
        }]
    }
    return [CheckMentions $caption $mentions]
}

# The body and the checked mentions (CheckMentions) of a room message as
# they go out: each person's span that starts with "@" (and holds more)
# loses it from the body, the spans after moved back; the first of them,
# when it opened the message and stands before white space or the end,
# gets ":" after it ("nick: "), unless a ":" or "," is there already.
# Group mentions and spans without an "@" are left as they are.
proc PlainNickMentions {body mentions} {
    set drop {}
    foreach m $mentions {
        if {[dict getdef $m kind ""] ni {"" user}} continue
        set b [dict get $m begin]
        if {[dict get $m end] - $b > 1 && [string index $body $b] eq "@"} {
            lappend drop $b
        }
    }
    if {![llength $drop]} { return [list $body $mentions] }
    set drop [lsort -integer -unique $drop]
    # code points before $at that go
    set gone [list apply {{drop at} {
        set n 0
        foreach d $drop { if {$d < $at} { incr n } }
        return $n
    }} $drop]
    set out ""
    set from 0
    foreach d $drop {
        append out [string range $body $from [expr {$d - 1}]]
        set from [expr {$d + 1}]
    }
    append out [string range $body $from end]
    set mentions [lmap m $mentions {
        set b [dict get $m begin]
        set e [dict get $m end]
        # A group's 0 and 0 marks no span and stays so.
        if {$e > $b} {
            dict set m begin [expr {$b - [{*}$gone $b]}]
            dict set m end [expr {$e - [{*}$gone $e]}]
        }
        set m
    }]
    # "@nick" opening the message: "nick: ".
    if {[lindex $drop 0] == 0} {
        foreach m $mentions {
            if {[dict getdef $m kind ""] in {"" user} && [dict get $m begin] == 0} {
                set e [dict get $m end]
                set next [string index $out $e]
                if {$next eq "" || [string is space $next]} {
                    set out [string cat [string range $out 0 [expr {$e - 1}]] : [string range $out $e end]]
                    set mentions [lmap x $mentions {
                        if {[dict get $x begin] >= $e && [dict get $x end] > $e} {
                            dict set x begin [expr {[dict get $x begin] + 1}]
                            dict set x end [expr {[dict get $x end] + 1}]
                        }
                        set x
                    }]
                }
                break
            }
        }
    }
    return [list $out $mentions]
}

# The mentions of $old, offsets into it, that a correction to $new leaves
# standing, as offsets into $new: each whose words $new still has, as whole
# words where they were ("me" is not in "meeting"). The words the two begin
# or end with alike stay where they are; a span between is the first such
# place no other mention has. One that marks no span (0 and 0, a group) stands
# while there are words. Both texts and the mentions are a peer's, so the
# search is bounded: at most 256 places a span, and $budget characters in all
# (a span's length times $new's); one not found within that is dropped.
proc KeptMentions {old new mentions} {
    if {$new eq ""} { return {} }
    set lo [string length $old]
    set ln [string length $new]
    set most [expr {min($lo, $ln)}]
    set head [CommonHead $old $new $most]
    set tail [CommonHead [string reverse $old] [string reverse $new] [expr {$most - $head}]]
    # {begin end} in $old -> where it begins in $new
    set at [dict create {0 0} 0]
    set later {}
    foreach m $mentions {
        set b [dict get $m begin]
        set e [dict get $m end]
        set span [list $b $e]
        if {[dict exists $at $span] || $b < 0 || $e <= $b || $e > $lo} continue
        set nb [expr {$e <= $head ? $b : $b >= $lo - $tail ? $b + $ln - $lo : -1}]
        if {$nb >= 0 && [SameWords $old $b $e $new $nb]} {
            dict set at $span $nb
        } elseif {$span ni $later} {
            lappend later $span
        }
    }
    set budget 50000000
    # {words edges} -> where the search for the last such span ended.
    set from [dict create]
    foreach span $later {
        lassign $span b e
        set n [expr {$e - $b}]
        if {$n * $ln > $budget} continue
        incr budget [expr {-$n * $ln}]
        set words [string range $old $b [expr {$e - 1}]]
        set key [list $words [InWord $old $b] [InWord $old $e]]
        set nb [dict getdef $from $key -1]
        for {set tries 0} {$tries < 256} {incr tries} {
            set nb [string first $words $new [expr {$nb + 1}]]
            if {$nb < 0} { set nb $ln; break }
            if {![SameEdges $old $b $e $new $nb]} continue
            set free 1
            dict for {o ob} $at {
                if {$nb < $ob + [lindex $o 1] - [lindex $o 0] && $ob < $nb + $n} { set free 0; break }
            }
            if {$free} { dict set at $span $nb; break }
        }
        dict set from $key $nb
    }
    set out {}
    foreach m $mentions {
        set span [list [dict get $m begin] [dict get $m end]]
        if {![dict exists $at $span]} continue
        set nb [dict get $at $span]
        dict set m end [expr {$nb + [dict get $m end] - [dict get $m begin]}]
        dict set m begin $nb
        lappend out $m
    }
    return $out
}

# How many characters, at most $most, $a and $b begin with alike.
proc CommonHead {a b most} {
    set lo 0
    while {$lo < $most} {
        set mid [expr {($lo + $most + 1) / 2}]
        if {[string range $a 0 $mid-1] eq [string range $b 0 $mid-1]} { set lo $mid } else { set most [expr {$mid - 1}] }
    }
    return $lo
}

# Whether the words $old has from $b to $e stand in $new at $nb, a word
# beginning or ending there where one did in $old.
proc SameWords {old b e new nb} {
    set ne [expr {$nb + $e - $b}]
    expr {[string range $new $nb $ne-1] eq [string range $old $b $e-1]
        && [SameEdges $old $b $e $new $nb]}
}

# The second half of SameWords: the edges alone.
proc SameEdges {old b e new nb} {
    set ne [expr {$nb + $e - $b}]
    foreach {o n} [list $b $nb $e $ne] {
        if {![InWord $old $o] && [InWord $new $n]} { return 0 }
    }
    return 1
}

# Whether the place before character $i of $text is inside a word.
proc InWord {text i} {
    regexp {^\w\w$} [string range $text $i-1 $i]
}

# Whether $body names $nick (MentionsMe's rule under muc_legacy_mentions):
# the nick as a whole word anywhere, with or without an "@", caseless; the
# characters either side are not word characters, so a nick that starts or
# ends with punctuation ("[bot]", "a.") is found as much as a word is.
# Links and code spans (XEP-0393 `inline` and ``` blocks) are taken out
# first, so "https://example.com/max-bridge" and "`max`" name nobody. A
# spot where a longer nick of $others (the room's present occupants) is
# written whole -- "ann.bee", "Ann-Marie", "Ann Bee" for "ann" -- names
# that one, not us.
proc nick_named_in {nick body {others {}}} {
    if {$nick eq ""} { return 0 }
    regsub -all {```(?:[^`]|`(?!``))*(?:```|$)} $body { } body
    regsub -all {`[^`\n]+`} $body { } body
    regsub -all -nocase {(?:[a-z][a-z0-9+.-]*://|www\.|xmpp:|mailto:)\S+} $body { } body
    set quoted [regsub -all {\W} $nick {\\&}]
    # The longer nicks, by their length: a spot is looked up once a length,
    # not held against each nick of the room. A body with more than
    # NICK_SPOTS spots, each a longer nick, names nobody.
    set longer [dict create]
    foreach o $others {
        if {[string length $o] > [string length $nick]
                && [string equal -nocase -length [string length $nick] $o $nick]} {
            dict set longer [string length $o] [string tolower $o] 1
        }
    }
    set spots 0
    foreach {whole at} [regexp -all -inline -indices -nocase -- "(?:^|\\W)(${quoted})(?=\\W|$)" $body] {
        if {[incr spots] > 256} { return 0 }
        set from [lindex $at 0]
        set theirs 0
        dict for {len names} $longer {
            if {[dict exists $names [string tolower [string range $body $from [expr {$from + $len - 1}]]]]
                    && ![regexp {^\w} [string index $body [expr {$from + $len}]]]} { set theirs 1; break }
        }
        if {!$theirs} { return 1 }
    }
    return 0
}
