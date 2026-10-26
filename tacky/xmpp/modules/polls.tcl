if 0 {
    tacky_polls - polls in a chat (urn:tacky:poll:0, docs/protocol/poll-0.md;
    implemented since 1.1.5, reserved in the API since 0.9.9-alpha6).

    No XEP covers polls; Tacky carries them in a namespace of its own with a
    plain-text body as the fallback a client without it shows. A poll is a
    message whose content type is `poll` (MessageContent.poll, a Poll):
    the `poll` column of its row holds the poll as its author last sent it
    (question, options, multiple, anonymous, quiz, closed and when, close
    date, results, solution). Votes are bodyless messages naming the poll,
    never rows: they are filed per voter in poll_vote (messagestore
    applyVote), keyed by the id they named so one before its poll waits, and
    which count is decided when the poll is read (poll_view). The author's
    corrections carry the whole poll element: a close, or a gateway's
    results (message.tcl ParseCorrection, MergePoll here).

    Tacky API:
        tacky polls send -acc $acc -jid $chat -question $q -options {a b ...}
                ?-multiple 0|1? ?-anonymous 0|1? ?-silent 0|1?
            -> the poll row's stamp
        tacky polls vote -acc $acc -jid $chat -id $pollId -choices {0 2 ...}
            The option indexes chosen, replacing our earlier vote; empty
            withdraws it.
        tacky polls close -acc $acc -jid $chat -id $pollId
            Only the poll's author may close it.

    Events:
        polls <Updated>  -jid $chat -timestamp $ts -poll $poll
}

snit::type tacky_polls {
    option -client -readonly yes

    variable client

    typevariable NS urn:tacky:poll:0
    typevariable MinOptions 2
    typevariable MaxOptions 12
    typevariable MaxQuestion 300
    typevariable MaxOption 100
    typevariable MaxSolution 1024

    constructor args {
        $self configurelist $args
        set client $options(-client)
        catch {$client caps addFeature $NS}
    }

    # The message module's store: `$self MS rowByTarget ...`.
    method MS {args} { $client message messagestore {*}$args }

    # --- sending --------------------------------------------------------

    tackymethod send {args} {
        array set opts {-question "" -options {} -multiple 0 -anonymous 0 -silent 0}
        array set opts $args
        set q [string trim $opts(-question)]
        if {$q eq "" || [string length $q] > $MaxQuestion} {
            error "polls send: the question is 1 to $MaxQuestion characters"
        }
        set answers [lmap o $opts(-options) { string trim $o }]
        if {[llength $answers] < $MinOptions || [llength $answers] > $MaxOptions} {
            error "polls send: a poll has $MinOptions to $MaxOptions options"
        }
        foreach o $answers {
            if {$o eq "" || [string length $o] > $MaxOption} {
                error "polls send: an option is 1 to $MaxOption characters"
            }
        }
        set poll [dict create question $q options $answers \
            multiple [expr {[string is true -strict $opts(-multiple)] && $opts(-multiple)}] \
            anonymous [expr {[string is true -strict $opts(-anonymous)] && $opts(-anonymous)}] \
            quiz 0 closed 0]
        $client message send -chat $opts(-jid) -body [FallbackBody $poll] \
            -silent $opts(-silent) \
            -content [dict create nodes [list [PollNode $poll] \
                [content::fallback_node $NS]] columns [dict create poll $poll]]
    }

    tackymethod vote {args} {
        array set opts {-choices {}}
        array set opts $args
        set chatJid $opts(-jid)
        $client message RefuseSecret $chatJid "a poll"
        set row [$self MS rowByTarget $chatJid $opts(-id)]
        if {$row eq "" || [dict get $row poll] eq ""} { error "polls vote: no such poll" }
        set poll [dict get $row poll]
        if {[dict getdef $poll closed 0]} { error "polls vote: the poll is closed" }
        set n [llength [dict get $poll options]]
        set choices [lsort -unique -integer $opts(-choices)]
        foreach c $choices {
            if {![string is entier -strict $c] || $c < 0 || $c >= $n} {
                error "polls vote: no option $c"
            }
        }
        if {[llength $choices] > 1 && ![dict getdef $poll multiple 0]} {
            error "polls vote: the poll takes one answer"
        }
        # The id the vote names: the room's stanza-id, else the poll's own.
        set pollId [$client message ReferenceId $chatJid [dict get $row timestamp]]
        if {$pollId eq ""} { error "polls vote: the poll has not reached the room yet" }
        lassign [$client message DeriveAddressing $chatJid] msgType toJid
        set encMode [$client message OutgoingEncMode $chatJid $msgType]
        set node [j vote -ns $NS -poll $pollId {
            foreach c $choices { j choice -body $c }
        }]
        set oid [clock microseconds]
        # In the clear a vote has no body (a client without polls shows
        # nothing). Under OMEMO it has one, the vote in words with its
        # XEP-0428 fallback inside the envelope: a device that reads only
        # OMEMO 0.3, which carries the body alone, gets "📊 Voted: Ramen"
        # rather than an empty message (poll-0.md §3.2).
        set body ""
        set nodes [list $node]
        if {$encMode ne ""} {
            set body [VoteBody $poll $choices]
            lappend nodes [content::fallback_node $NS]
        }
        # Not a row: an encryption not ready yet is the caller's to retry.
        try {
            set stanza [$client message BuildMessageStanza wire $chatJid $body $oid $msgType $toJid \
                $encMode "" "" 0 "" "" {} $nodes "" "" \
                [dict create nobody [expr {$encMode eq ""}] outside [list [j store -ns urn:xmpp:hints] \
                    [content::no_push_node vote]]]]
        } trap TACKY_OMEMO_NOT_READY {} {
            error "polls vote: the chat's encryption is not ready yet: try again in a moment"
        } trap TACKY_OMEMO_TERMINAL {emsg} {
            error "polls vote: the vote could not be encrypted: $emsg"
        }
        $client write $stanza
        set voter [$client message OwnReactionSenderId $chatJid]
        $self MS applyVote $chatJid $pollId $voter 1 $choices [clock microseconds] \
            $encMode "" local
        $self EmitRow $chatJid [dict get $row timestamp]
        return
    }

    tackymethod close {args} {
        set chatJid [dict get $args -jid]
        set row [$self MS rowByTarget $chatJid [dict get $args -id]]
        if {$row eq "" || [dict get $row poll] eq ""} { error "polls close: no such poll" }
        if {[dict get $row own_id] eq ""} { error "polls close: only its author closes a poll" }
        set poll [dict get $row poll]
        if {[dict getdef $poll closed 0]} return
        set ts [dict get $row timestamp]
        set new [$self MergePoll $poll [dict replace $poll closed 1] [clock microseconds]]
        # The author's correction (poll-0.md §3.3), quiet for the push service.
        $client message edit -chat $chatJid -timestamp $ts -body [FallbackBody $new] \
            -content [dict create nodes [list [PollNode $new] [content::fallback_node $NS]] \
                columns [dict create poll $new] \
                outside [list [content::no_push_node poll-results]]]
        $self EmitRow $chatJid $ts
        return
    }

    # --- reading --------------------------------------------------------

    # The <poll/> a message carries, as the poll column keeps it, or "" for
    # none or one past poll-0.md's limits.
    method ParsePoll {msgNode} {
        set node [lindex [xsearch $msgNode poll -ns $NS] 0]
        if {$node eq ""} { return "" }
        set q [string trim [xsearch $node question -get body]]
        if {$q eq "" || [string length $q] > $MaxQuestion} { return "" }
        set answers [lmap o [xsearch $node option] { string trim [xsearch $o -get body] }]
        if {[llength $answers] < $MinOptions || [llength $answers] > $MaxOptions} { return "" }
        foreach o $answers {
            if {$o eq "" || [string length $o] > $MaxOption} { return "" }
        }
        set poll [dict create question $q options $answers]
        foreach a {multiple anonymous quiz closed} {
            dict set poll $a [expr {[xsearch $node -get @$a] in {1 true}}]
        }
        set cd [string trim [xsearch $node -get @close-date]]
        if {$cd ne ""} {
            set us [ParseTimestamp $cd]
            if {$us ne ""} { dict set poll close_date $us }
        }
        set res [lindex [xsearch $node results] 0]
        if {$res ne ""} {
            set total [xsearch $res -get @total]
            set opts {}
            foreach o [xsearch $res option] {
                set id [xsearch $o -get @id]
                set voters [xsearch $o -get @voters]
                if {![string is entier -strict $id] || $id < 0 || $id >= [llength $answers]} continue
                if {![string is entier -strict $voters] || $voters < 0} { set voters 0 }
                lappend opts [dict create id [expr {int($id)}] voters [expr {int($voters)}] \
                    chosen [expr {[xsearch $o -get @chosen] in {1 true}}] \
                    correct [expr {[xsearch $o -get @correct] in {1 true}}]]
            }
            if {![string is entier -strict $total] || $total < 0} { set total 0 }
            dict set poll results [dict create total [expr {int($total)}] options $opts]
        }
        set sol [string range [string trim [xsearch $node solution -get body]] 0 [expr {$MaxSolution - 1}]]
        if {$sol ne ""} { dict set poll solution $sol }
        return $poll
    }

    # A vote a message carries, as the verdict's fields {target_id choices
    # voter is_own encryption sender_fp}, or "": no <vote/>, no poll named,
    # or a room's voter with no XEP-0421 occupant id (as a reaction is
    # refused). The choices are checked against the poll when it is read.
    method ParseVote {chatJid msgNode} {
        set node [lindex [xsearch $msgNode vote -ns $NS] 0]
        if {$node eq ""} { return "" }
        set pollId [xsearch $node -get @poll]
        if {$pollId eq ""} { return "" }
        set choices {}
        foreach c [xsearch $node choice -gather body] {
            set c [string trim $c]
            if {![string is entier -strict $c] || $c < 0 || $c >= $MaxOptions} { return "" }
            lappend choices [expr {int($c)}]
        }
        set sender [$client message resolveSender $chatJid $msgNode]
        set voter [dict get $sender sender_id]
        if {$voter eq ""} { return "" }
        dict create target_id $pollId choices [lsort -unique -integer $choices] voter $voter \
            is_own [dict get $sender is_own] \
            encryption [expr {[dict exists $msgNode decrypted] ? "omemo" : ""}] \
            sender_fp [expr {[dict exists $msgNode sender_fp] ? [dict get $msgNode sender_fp] : ""}]
    }

    # A vote verdict (message.tcl ParsePatch): filed, and the poll told when
    # it is stored.
    method ApplyVote {chatJid verdict} {
        set ts [$self MS applyVote $chatJid [dict get $verdict target_id] \
            [dict get $verdict voter] [dict get $verdict is_own] [dict get $verdict choices] \
            [dict get $verdict timestamp] [dict get $verdict encryption] \
            [dict get $verdict sender_fp] [dict getdef $verdict clock server]]
        if {$ts ne ""} { $self EmitRow $chatJid $ts }
    }

    # The poll $new from its author's correction, over $old: a close is for
    # good (closed_ts the first close's stamp, $ts), and results it does not
    # carry are the old ones.
    method MergePoll {old new ts} {
        if {$old eq ""} { return $new }
        if {[dict getdef $old closed 0]} {
            dict set new closed 1
            dict set new closed_ts [dict getdef $old closed_ts $ts]
        } elseif {[dict getdef $new closed 0]} {
            dict set new closed_ts $ts
        }
        if {![dict exists $new results] && [dict exists $old results]} {
            dict set new results [dict get $old results]
        }
        return $new
    }

    # The poll row at $ts changed: <Updated> with the poll, and the row.
    method EmitRow {chatJid ts} {
        set row [lindex [$self MS get ids $chatJid [list $ts]] 0]
        if {$row eq "" || [dict getdef [dict getdef $row content {}] type ""] ne "poll"} return
        $self Emit $chatJid $ts [dict get $row content poll]
        $client emit message <Edited> -jid $chatJid -message $row
    }

    # A poll changed: the whole poll, and its row's stamp.
    method Emit {chatJid ts poll} {
        $options(-client) emit polls <Updated> -jid $chatJid -timestamp $ts -poll $poll
    }

    method FallbackBody {poll} { FallbackBody $poll }

    # --- the wire ---------------------------------------------------------

    # The <poll/> of a poll: its question, options, flags, close date and,
    # from a gateway, results and solution.
    proc PollNode {poll} {
        set attrs {}
        foreach a {multiple anonymous quiz closed} {
            if {[dict getdef $poll $a 0]} { lappend attrs -$a 1 }
        }
        if {[dict getdef $poll close_date ""] ne ""} {
            lappend attrs -close-date [clock format [expr {[dict get $poll close_date] / 1000000}] \
                -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        }
        j poll -ns $NS {*}$attrs {
            j question -body [dict get $poll question]
            set i 0
            foreach o [dict get $poll options] {
                j option -id $i -body $o
                incr i
            }
            if {[dict exists $poll results]} {
                set res [dict get $poll results]
                j results -total [dict getdef $res total 0] {
                    foreach o [dict getdef $res options {}] {
                        set oa [list -id [dict get $o id] -voters [dict get $o voters]]
                        if {[dict getdef $o chosen 0]} { lappend oa -chosen 1 }
                        if {[dict getdef $o correct 0]} { lappend oa -correct 1 }
                        j option {*}$oa
                    }
                }
            }
            if {[dict getdef $poll solution ""] ne ""} { j solution -body [dict get $poll solution] }
        }
    }

    # A vote in words, for an encrypted vote's body (poll-0.md §3.2):
    # "📊 Voted: A, B" on the question's line, or that the vote was withdrawn.
    proc VoteBody {poll choices} {
        set q [dict get $poll question]
        if {![llength $choices]} { return "\U0001F4CA Withdrew my vote on: $q" }
        set words [lmap c $choices { lindex [dict get $poll options] $c }]
        return "\U0001F4CA Voted: [join $words {, }] (on: $q)"
    }

    # The text a client without polls shows (poll-0.md §3): the question,
    # the options numbered from 1, with counts once there are results.
    proc FallbackBody {poll} {
        set head "\U0001F4CA [dict get $poll question]"
        if {[dict getdef $poll closed 0]} { append head " (closed)" }
        set lines [list $head]
        set counts {}
        set correct {}
        if {[dict exists $poll results]} {
            foreach o [dict getdef [dict get $poll results] options {}] {
                dict set counts [dict get $o id] [dict get $o voters]
                if {[dict getdef $o correct 0]} { lappend correct [dict get $o id] }
            }
        }
        set i 0
        foreach o [dict get $poll options] {
            set line "[expr {$i + 1}]. $o"
            if {[dict exists $counts $i]} { append line ": [dict get $counts $i]" }
            if {$i in $correct} { append line " ✓" }
            lappend lines $line
            incr i
        }
        if {[dict getdef $poll multiple 0] && ![dict getdef $poll closed 0]} {
            lappend lines "(several answers allowed)"
        }
        join $lines \n
    }
}
