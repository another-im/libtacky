if 0 {
    tacky_polls - polls in a chat, ProcessOne's protocol (urn:fluux:poll:0,
    docs/protocol/poll-fluux-0.md; since 1.2.0, which replaced libtacky's
    own https://ns.another.im/poll/0 of 1.1.5, see docs/protocol/poll-0.md).

    A poll is a message carrying <poll xmlns='urn:fluux:poll:0'/>: a title,
    an optional description, two or more options each with its emoji, and
    whether several may be chosen, whether results wait for one's own vote
    and a deadline. Its body is the fallback text. A vote is no message of
    its own: it is the voter's XEP-0444 reactions on the poll, an option
    counted for each of its emojis in the voter's set (one, the last in
    option order, on a single-answer poll). The creator closes it with a
    message carrying <poll-closed/> and the final tally, which is checked
    against the poll (the same author, title and emojis) before it closes
    anything, and shown on trust while the poll is not stored (the poll is
    asked of the archive by id, and the check runs when it comes). The
    creator's client answers <poll-results/> IQs with its tally.

    The rooms are the protocol's scope; a one-to-one chat carries the same
    elements (an extension of ours: Fluux Messenger draws polls in rooms
    only), the voter being the contact's bare JID.

    A poll is a row whose content type is `poll` (MessageContent.poll, a
    Poll): the `poll` column holds it as received (question, description,
    options, emojis, multiple, hide_results, deadline) and what came later
    (closed, closed_ts, results: the creator's tallies; answer: the
    creator's <poll-results/>). A <poll-closed/> message is a row of its
    own, a poll whose `closes` names the poll, `verified` once checked; one
    that fails the check is the text of its body.

    Tacky API:
        tacky polls send -acc $acc -jid $chat -question $q -options {a b ...}
                ?-emojis {e1 e2 ...}? ?-description $d? ?-allow_multiple 0|1?
                ?-hide_results 0|1? ?-deadline $us? ?-silent 0|1?
            -> the poll row's stamp
        tacky polls vote -acc $acc -jid $chat -id $pollId -choices {0 2 ...}
            Our reactions on the poll: the option emojis chosen, replacing
            our earlier ones, our other reactions kept; empty withdraws.
        tacky polls close -acc $acc -jid $chat -id $pollId
            Only the poll's creator closes it: a <poll-closed/> message.
        tacky polls results -acc $acc -jid $room -id $pollId -command $cb
            Ask the creator for its tally (<poll-results/>); answers the Poll.

    Events:
        polls <Updated>  -jid $chat -timestamp $ts -poll $poll
}

tacky::type tacky_polls {
    option -client -readonly yes

    variable client
    # Session state: the poll ids asked of an archive (FetchPoll) and of a
    # creator (AskCreator), each once a session.
    variable Fetched -array {}
    variable Asked -array {}
    # The same questions while the chat syncs (message Quiet), asked when
    # it settles if still open: the walk may bring the poll a close names,
    # or the close of a late poll, before it ends. chat -> id -> 1 and
    # chat -> poll stamp -> 1.
    variable HeldFetch {}
    variable HeldAsk {}

    typevariable NS urn:fluux:poll:0
    typevariable DefaultEmojis {1️⃣ 2️⃣ 3️⃣ 4️⃣ 5️⃣ 6️⃣ 7️⃣ 8️⃣ 9️⃣}
    typevariable MinOptions 2
    typevariable MaxOptions 20
    typevariable MaxQuestion 300
    typevariable MaxOption 100
    typevariable MaxDescription 1024
    # How many archive and creator questions may be asked in one session.
    typevariable MaxAsks 64
    # A poll stored this long after it was sent is a late one: its creator
    # is asked for the tally (AskCreator).
    typevariable LateUs 60000000

    constructor args {
        $self configurelist $args
        set client $options(-client)
        catch {$client caps addFeature $NS}
        catch {$client iq handler get $NS [mymethod OnResultsQuery]}
        $client bus subscribe $self message:<Settled> [mymethod OnSettled]
    }

    destructor {
        catch {$client iq unhandler get $NS}
        catch {$client bus unsubscribe $self}
    }

    # Whether the message module holds what an archived row would say
    # about the chat now (message HoldsForArchived), and whether it still
    # would at a settle (message Quiet).
    method Holds {chatJid} {
        expr {![catch {$client message HoldsForArchived $chatJid} q] && $q}
    }
    method Quiet {chatJid} {
        expr {![catch {$client message Quiet $chatJid} q] && $q}
    }

    # The message module's store: `$self MS rowByTarget ...`.
    method MS {args} { $client message messagestore {*}$args }

    # --- sending --------------------------------------------------------

    tackymethod send {args} {
        array set opts {-question "" -options {} -emojis {} -description ""
            -allow_multiple 0 -hide_results 0 -deadline 0 -silent 0 -require_encryption 0}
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
        set emojis $opts(-emojis)
        if {![llength $emojis]} {
            if {[llength $answers] > [llength $DefaultEmojis]} {
                error "polls send: past [llength $DefaultEmojis] options each needs its emoji (-emojis)"
            }
            set emojis [lrange $DefaultEmojis 0 [expr {[llength $answers] - 1}]]
        } elseif {[llength $emojis] != [llength $answers]} {
            error "polls send: -emojis has one emoji per option"
        }
        foreach e $emojis {
            if {![reaction_is_one_emoji $e]} { error "polls send: \"$e\" is not one emoji" }
        }
        if {[llength [lsort -unique $emojis]] != [llength $emojis]} {
            error "polls send: each option has an emoji of its own"
        }
        set desc [string trim $opts(-description)]
        if {[string length $desc] > $MaxDescription} {
            error "polls send: the description is at most $MaxDescription characters"
        }
        set poll [dict create question $q options $answers emojis $emojis \
            multiple [Bool $opts(-allow_multiple)] hide_results [Bool $opts(-hide_results)] closed 0]
        if {$desc ne ""} { dict set poll description $desc }
        set deadline $opts(-deadline)
        if {$deadline ne "" && $deadline != 0} {
            if {![string is wide -strict $deadline] || $deadline < 0} {
                error "polls send: -deadline is a time in microseconds"
            }
            dict set poll deadline [expr {wide($deadline)}]
        }
        $client message send -chat $opts(-jid) -body [FallbackBody $poll] \
            -silent $opts(-silent) -require_encryption $opts(-require_encryption) \
            -content [dict create nodes [list [PollNode $poll] [PollFallback]] \
                columns [dict create poll $poll] \
                outside [list [j store -ns urn:xmpp:hints]]]
    }

    # A vote is our reaction set on the poll (poll-fluux-0.md §4): the
    # option emojis chosen in place of the poll's emojis we had, our other
    # reactions kept.
    tackymethod vote {args} {
        array set opts {-choices {}}
        array set opts $args
        set chatJid $opts(-jid)
        $client message RefuseSecret $chatJid "a poll"
        set row [$self PollRow $chatJid $opts(-id)]
        if {$row eq ""} { error "polls vote: no such poll" }
        set poll [dict get $row poll]
        if {[dict getdef $poll closed 0]} { error "polls vote: the poll is closed" }
        set deadline [dict getdef $poll deadline ""]
        if {$deadline ne "" && [tacky::clock microseconds] >= $deadline} {
            error "polls vote: the poll's deadline has passed"
        }
        set emojis [OptionEmojis $poll]
        set n [llength [dict get $poll options]]
        foreach c $opts(-choices) {
            if {![string is entier -strict $c] || $c < 0 || $c >= $n} {
                error "polls vote: no option $c"
            }
        }
        set choices [lsort -unique -integer $opts(-choices)]
        if {[llength $choices] > 1 && ![dict getdef $poll multiple 0]} {
            error "polls vote: the poll takes one answer"
        }
        foreach c $choices {
            if {[lindex $emojis $c] eq ""} { error "polls vote: option $c has no emoji to react with" }
        }
        set ts [dict get $row timestamp]
        set targetId [$client message ReferenceId $chatJid $ts]
        if {$targetId eq ""} { error "polls vote: the poll has not reached the room yet" }
        set mine [$self MS ownReactions $chatJid $targetId \
            [$client message OwnReactionSenderId $chatJid]]
        set set {}
        foreach e $mine {
            if {$e ni $emojis} { lappend set $e }
        }
        foreach c $choices {
            set e [lindex $emojis $c]
            if {$e ni $set} { lappend set $e }
        }
        $client message SetReactions $chatJid $ts $set
        return
    }

    # The creator's close (§5): a <poll-closed/> message with the tally as
    # it stands, a row of its own, and the poll closed at once here (the
    # check of OnStored passes for our own).
    tackymethod close {args} {
        set chatJid [dict get $args -jid]
        set row [$self PollRow $chatJid [dict get $args -id]]
        if {$row eq ""} { error "polls close: no such poll" }
        if {[dict get $row own_id] eq ""} { error "polls close: only its creator closes a poll" }
        set poll [dict get $row poll]
        if {[dict getdef $poll closed 0]} return
        set view [$self View $chatJid [dict get $row timestamp]]
        set tallies [lmap o [dict get $view options] {
            dict create emoji [dict get $o emoji] label [dict get $o label] \
                count [dict get $o count] voters [dict get $o voters]
        }]
        set closes [ClientId $row]
        set closed [dict create closes $closes question [dict get $poll question] \
            tallies $tallies verified 1]
        if {[dict getdef $poll description ""] ne ""} {
            dict set closed description [dict get $poll description]
        }
        $client message send -chat $chatJid -body [ClosedBody $closed] \
            -content [dict create nodes [list [ClosedNode $closed] [PollFallback]] \
                columns [dict create poll $closed] \
                outside [list [j store -ns urn:xmpp:hints]]]
        return
    }

    # Ask the poll's creator for its tally (§6): an IQ to the creator's
    # real JID, which the room shows (a room that hides it cannot be asked);
    # the answer is kept on the poll and counts while no reaction came after
    # it. Answers the Poll as it then stands.
    method results {args} {
        set opts [dict merge {-command "" -onerror ""} $args]
        dict set opts -onerror [tacky_onerror $client polls results \
                [dict get $opts -command] [dict get $opts -onerror]]
        set cb [dict get $opts -command]
        set onerr [dict get $opts -onerror]
        set chatJid [dict get $opts -jid]
        set err ""
        set to ""
        set row ""
        if {![IsRoomChatJid $chatJid]} {
            set err "polls results: a poll's creator is asked in a room"
        } else {
            set row [$self PollRow $chatJid [dict get $opts -id]]
            if {$row eq ""} {
                set err "polls results: no such poll"
            } elseif {[dict get $row own_id] eq ""} {
                set to [$self CreatorJid $chatJid $row]
                if {$to eq ""} { set err "polls results: the room shows no real JID for the poll's creator" }
            }
        }
        if {$err ne ""} {
            if {$onerr ne ""} { {*}$onerr $err; return }
            error $err
        }
        if {$to eq ""} {
            # Ours: our own tally is the answer.
            set out [$self View $chatJid [dict get $row timestamp]]
            if {$cb ne ""} { {*}$cb $out; return }
            return $out
        }
        $self Ask $chatJid [dict get $row timestamp] $to $cb $onerr
        return
    }

    # --- the results IQ (§6) ----------------------------------------------

    # A <poll-results/> get: answered for a poll of ours in the room it
    # names, asked by one of the room's occupants as the room shows them
    # (their real JID among its occupants'); anyone else, or a poll that is
    # not ours, gets item-not-found. The IQ goes in the clear: for a poll
    # that went encrypted (its <poll/> inside the envelope) the tallies
    # name the options by emoji alone, no label, so the option texts the
    # envelope hid do not leave through the servers; the asker holds them
    # from the poll it read. The counts it shows the servers, where the
    # votes are sealed (message.tcl SendReactions) too; never who voted.
    method OnResultsQuery {stanza} {
        set q [lindex [xsearch $stanza poll-results -ns $NS] 0]
        set id [xsearch $q -get @message-id]
        set room [xsearch $q -get @room]
        set from [xsearch $stanza -get @from]
        if {$id eq "" || $room eq "" || ![jid valid $room] || ![jid valid $from]} {
            ::tacky::xmpp::fail item-not-found
        }
        set room [jid norm [jid bare $room]]
        set chatJid $room?join
        if {![$self IsOccupant $room [jid norm [jid bare $from]]]} {
            ::tacky::xmpp::fail item-not-found
        }
        set row [$self PollRow $chatJid $id]
        if {$row eq "" || [dict get $row own_id] eq ""} { ::tacky::xmpp::fail item-not-found }
        set view [$self View $chatJid [dict get $row timestamp]]
        set closed [expr {[dict get $view closed] ? "true" : "false"}]
        set sealed [expr {[dict get $row encryption] ne ""}]
        $client iq respond -for $stanza -payload [j poll-results -ns $NS -message-id $id \
            -closed $closed {
                foreach o [dict get $view options] {
                    if {$sealed} {
                        j tally -emoji [dict get $o emoji] -count [dict get $o count]
                    } else {
                        j tally -emoji [dict get $o emoji] -label [dict get $o label] \
                            -count [dict get $o count]
                    }
                }
            }]
    }

    # Whether $bare is the real JID of one of the room's occupants now.
    method IsOccupant {room bare} {
        if {[catch {$client muc OccupantsOf $room} occs]} { return 0 }
        dict for {nick occ} $occs {
            if {[$client muc OccupantRealJid $occ] eq $bare} { return 1 }
        }
        return 0
    }

    # The full real JID of the poll's creator among the room's occupants:
    # by its occupant id, else (a room that vouches for none) its nick.
    method CreatorJid {chatJid row} {
        regsub {\?join$} $chatJid {} room
        if {[catch {$client muc OccupantsOf $room} occs]} { return "" }
        set occId [dict get $row occupant_id]
        set nick [jid resource [dict get $row from_jid]]
        dict for {n occ} $occs {
            set mine [expr {$occId ne "" ? [dict getdef $occ occupant_id ""] eq $occId : $n eq $nick}]
            if {!$mine} continue
            set real [dict getdef $occ jid ""]
            if {$real ne "" && [jid valid $real] && [jid resource $real] ne ""} { return $real }
        }
        return ""
    }

    method Ask {chatJid ts to cb onerr} {
        set row [$self MS rowAt $chatJid $ts]
        regsub {\?join$} $chatJid {} room
        $client iq request -type get -to $to \
            -payload [j poll-results -ns $NS -message-id [ClientId $row] -room $room] \
            -command [mymethod OnAnswer $chatJid $ts $cb $onerr]
    }

    # The creator's answer: its tallies (in the poll's emojis) and whether
    # it closed the poll, kept as `answer`; a closed answer closes a poll
    # that came in the clear. One that came encrypted is closed only by its
    # creator's <poll-closed/> inside the same encryption (Verify): the
    # answer is a clear IQ, which either server can write, so it is kept
    # to show while the poll is open and closes nothing.
    method OnAnswer {chatJid ts cb onerr stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set cond [xsearch $stanza error 0 -get node]
            set why [if {$cond eq ""} {string cat error} else {dict get $cond tag}]
            if {$onerr ne ""} { {*}$onerr "polls results: the creator answered $why" }
            return
        }
        set row [$self MS rowAt $chatJid $ts]
        if {$row eq "" || [dict get $row poll] eq ""} {
            if {$onerr ne ""} { {*}$onerr "polls results: no such poll" }
            return
        }
        set poll [dict get $row poll]
        set node [lindex [xsearch $stanza poll-results -ns $NS] 0]
        set tallies [KnownTallies $poll [ParseTallies $node]]
        set closed [expr {[xsearch $node -get @closed] in {true 1}}]
        dict set poll answer [dict create at [tacky::clock microseconds] closed $closed tallies $tallies]
        # In a room whose poll row has no occupant id, the creator was found
        # by nick (CreatorJid), which someone else may hold now: the answer
        # is kept as theirs to show, but it does not close the poll.
        set byNick [expr {[string match {*\?join} $chatJid] && [dict get $row occupant_id] eq ""}]
        set sealed [expr {[dict get $row encryption] ne ""}]
        if {$closed && !$byNick && !$sealed && ![dict getdef $poll closed 0]} {
            dict set poll closed 1
            dict set poll closed_ts [tacky::clock microseconds]
            dict set poll results $tallies
        }
        $self MS setPoll $chatJid $ts $poll
        $self EmitRow $chatJid $ts
        if {$cb ne ""} { {*}$cb [$self View $chatJid $ts] }
    }

    # --- reading --------------------------------------------------------

    # The poll column a message's <poll/> or <poll-closed/> makes, or "" for
    # neither, or one that is malformed (its body is then plain text).
    method ParsePoll {msgNode} {
        set node [lindex [xsearch $msgNode poll -ns $NS] 0]
        if {$node ne ""} { return [ParsePollNode $node] }
        set node [lindex [xsearch $msgNode poll-closed -ns $NS] 0]
        if {$node ne ""} { return [ParseClosedNode $node] }
        return ""
    }

    # A <poll/> (§3), as the poll column keeps it. Options without an emoji
    # or a label are skipped (and the poll is none with fewer than two
    # left); text past the limits is cut.
    proc ParsePollNode {node} {
        set q [string range [string trim [xsearch $node title -get body]] 0 [expr {$MaxQuestion - 1}]]
        if {$q eq ""} { return "" }
        set answers {}
        set emojis {}
        foreach o [xsearch $node option] {
            set e [string trim [xsearch $o -get @emoji]]
            set l [string range [string trim [xsearch $o -get body]] 0 [expr {$MaxOption - 1}]]
            if {$e eq "" || $l eq "" || [string length $e] > 16} continue
            lappend answers $l
            lappend emojis $e
        }
        if {[llength $answers] < $MinOptions || [llength $answers] > $MaxOptions} { return "" }
        set poll [dict create question $q options $answers emojis $emojis \
            multiple [expr {[xsearch $node -get @allow-multiple] in {true 1}}] \
            hide_results [expr {[xsearch $node -get @hide-results] in {true 1}}] closed 0]
        set desc [string range [string trim [xsearch $node description -get body]] 0 \
            [expr {$MaxDescription - 1}]]
        if {$desc ne ""} { dict set poll description $desc }
        set dl [string trim [xsearch $node -get @deadline]]
        if {$dl ne ""} {
            set us [ParseTimestamp $dl]
            if {$us ne ""} { dict set poll deadline $us }
        }
        return $poll
    }

    # A <poll-closed/> (§5), as the poll column of its own row keeps it: the
    # id of the poll it closes, its title and tallies, not yet verified.
    proc ParseClosedNode {node} {
        set id [xsearch $node -get @message-id]
        set q [string range [string trim [xsearch $node title -get body]] 0 [expr {$MaxQuestion - 1}]]
        if {$id eq "" || $q eq ""} { return "" }
        set out [dict create closes $id question $q tallies [ParseTallies $node] verified 0]
        set desc [string range [string trim [xsearch $node description -get body]] 0 \
            [expr {$MaxDescription - 1}]]
        if {$desc ne ""} { dict set out description $desc }
        return $out
    }

    # The <tally/>s under $node: {emoji label count voters}, the count
    # never below 0, voters the comma-separated list split; at most
    # MaxOptions, those without an emoji skipped.
    proc ParseTallies {node} {
        set out {}
        foreach t [xsearch $node tally] {
            set e [string trim [xsearch $t -get @emoji]]
            if {$e eq "" || [string length $e] > 16} continue
            set c [xsearch $t -get @count]
            set c [expr {[::tacky::xmpp::isint $c] && $c > 0 ? min(int($c), 1000000000) : 0}]
            set voters {}
            foreach v [split [xsearch $t -get @voters] ,] {
                if {[string trim $v] ne ""} { lappend voters [string trim $v] }
            }
            lappend out [dict create emoji $e \
                label [string range [xsearch $t -get @label] 0 [expr {$MaxOption - 1}]] \
                count $c voters [lrange $voters 0 999]]
            if {[llength $out] >= $MaxOptions} break
        }
        return $out
    }

    # Tallies of the poll's own emojis only.
    proc KnownTallies {poll tallies} {
        set emojis [OptionEmojis $poll]
        set out {}
        foreach t $tallies {
            if {[dict get $t emoji] in $emojis} { lappend out $t }
        }
        return $out
    }

    # A stored row's poll column changed hands (message.tcl OnInserted): a
    # <poll-closed/> is checked against its poll now, or when the poll is
    # stored (a pending patch, and the archive asked for it); a late poll
    # of someone else's in a room has its creator asked for the tally.
    method OnStored {chatJid ts} {
        set row [$self MS rowAt $chatJid $ts]
        if {$row eq "" || [dict get $row poll] eq ""} return
        set poll [dict get $row poll]
        if {[catch {dict size $poll}]} return
        if {[dict exists $poll closes]} {
            set targets [$self PollRows $chatJid [dict get $poll closes]]
            if {[llength $targets]} {
                # The poll by the close's author among those the id names
                # (an origin-id is its sender's to choose), else the first.
                set target [lindex $targets 0]
                foreach t $targets {
                    if {[$self CloseAuthorOk $chatJid $row $t]} { set target $t; break }
                }
                $self Verify $chatJid $row $target
            } elseif {[dict getdef $poll verified 0]} {
                # Ours, and our poll is not here: nothing to close.
            } else {
                # On trust until the poll comes (§5.7): checked when a poll
                # row naming the id is stored (below), which the archive is
                # asked for.
                $self FetchPoll $chatJid [dict get $poll closes]
            }
            return
        }
        # A poll: the closes that came before it and name one of its ids.
        set ids [list [dict get $row server_id] [dict get $row origin_id] [dict get $row own_id]]
        foreach {cts c} [$self MS pollRows $chatJid] {
            if {[catch {dict get $c closes} cid] || [dict getdef $c verified 0]} continue
            if {$cid eq "" || $cid ni $ids} continue
            set closer [$self MS rowAt $chatJid $cts]
            if {[$client message AttachAuthorOk $chatJid $closer $row]} {
                $self Verify $chatJid $closer $row
            } elseif {[llength [$self PollRows $chatJid $cid]] == 1} {
                # The only poll of that id, by someone else: no close.
                $self Verify $chatJid $closer $row
            }
        }
        if {[IsRoomChatJid $chatJid] && [dict get $row own_id] eq ""
                && ![dict getdef $poll closed 0]
                && [tacky::clock microseconds] - $ts > $LateUs} {
            $self AskCreator $chatJid $row
        }
    }

    # §5.6: the <poll-closed/> row $closer against the poll row $target:
    # the same author (message.tcl AttachAuthorOk: ours to ours, the same
    # occupant id in a room, else the same nick where the room vouches for
    # no ids, the same bare JID in a 1:1, inside the poll's encryption from
    # its device), the same title, and only the poll's emojis tallied.
    # Passed, the poll is closed with the tallies (once: a later close
    # changes nothing) and the close is `verified`; failed, the close is a
    # message of words. A poll closed by its creator's <poll-results/>
    # answer, not by a close (no close row at its closed_ts), takes the
    # close's tallies: the close is the creator's own word in the chat, and
    # a store written before 1.4.0 may hold an encrypted poll closed by a
    # clear answer (issue #95).
    method Verify {chatJid closer target} {
        set c [dict get $closer poll]
        set p [dict get $target poll]
        set ok [expr {![dict exists $p closes]
            && [$self CloseAuthorOk $chatJid $closer $target]
            && [dict get $c question] eq [dict get $p question]}]
        if {$ok} {
            set emojis [OptionEmojis $p]
            foreach t [dict get $c tallies] {
                if {[dict get $t emoji] ni $emojis} { set ok 0; break }
            }
        }
        set cts [dict get $closer timestamp]
        if {!$ok} {
            jlog warn "polls $chatJid: a poll-closed at $cts does not match its poll; kept as words"
            $self MS setPoll $chatJid $cts ""
            $self EmitRow $chatJid $cts
            return 0
        }
        if {![dict getdef $c verified 0]} {
            dict set c verified 1
            $self MS setPoll $chatJid $cts $c
            $self EmitRow $chatJid $cts
        }
        if {![dict getdef $p closed 0] || [$self ClosedByAnswer $chatJid $p]} {
            dict set p closed 1
            dict set p closed_ts $cts
            dict set p results [dict get $c tallies]
            set pts [dict get $target timestamp]
            $self MS setPoll $chatJid $pts $p
            $self EmitRow $chatJid $pts
        }
        return 1
    }

    # Whether the close row $closer may close the poll row $target: its
    # author's (message.tcl AttachAuthorOk). Our own close as `polls close`
    # stored it, `verified 1` already (a value only it writes on a row:
    # ParseClosedNode reads every close off the wire as 0, and Verify sets
    # 1 only after this check), closes our own poll whatever it went
    # under: parked while OMEMO was not ready it has no OMEMO profile yet,
    # and under 0.3 alone it has no OMEMO 2 one, which SealedPatchOk
    # rightly asks of a pointer at an OMEMO 2 row that came off the wire
    # (issue #98).
    method CloseAuthorOk {chatJid closer target} {
        if {[dict getdef [dict get $closer poll] verified 0]
                && [dict get $closer own_id] ne ""} {
            return [expr {[dict get $target own_id] ne ""}]
        }
        $client message AttachAuthorOk $chatJid $closer $target
    }

    # Whether the poll column $p was closed by its creator's answer to
    # <poll-results/> (OnAnswer) rather than by a <poll-closed/> row.
    method ClosedByAnswer {chatJid p} {
        if {![dict getdef $p closed 0] || ![dict exists $p answer]
                || ![dict getdef [dict get $p answer] closed 0]} { return 0 }
        set at [dict getdef $p closed_ts ""]
        if {$at eq ""} { return 1 }
        set r [$self MS rowAt $chatJid $at]
        expr {$r eq "" || [catch {dict exists [dict get $r poll] closes} c] || !$c}
    }

    # The poll a <poll-closed/> names, asked of the chat's archive by id
    # (§5.7, the XEP-0313 `ids` field), once a session. What comes is
    # stored like any page's message when it carries that id; OnStored
    # then checks the close against it. An archive that does not list
    # urn:xmpp:mam:2#extended is not asked (mam SendQuery fails the
    # query): the close stays shown on trust.
    method FetchPoll {chatJid id} {
        if {[info exists Fetched($chatJid,$id)] || [array size Fetched] >= $MaxAsks} return
        if {[$self Holds $chatJid]} {
            dict set HeldFetch $chatJid $id 1
            return
        }
        set Fetched($chatJid,$id) 1
        if {[catch {$client mam queryChat $chatJid -ids [list $id] -max 1 \
                -command [mymethod OnFetched $chatJid $id]} err]} {
            jlog debug "polls $chatJid: no archive query for poll $id: $err"
        }
    }

    method OnFetched {chatJid id result} {
        if {[dict exists $result error]} {
            jlog debug "polls $chatJid: the archive did not give poll $id: [dict getdef $result error_condition {}]"
            return
        }
        $client message pages storeFetched $chatJid [dict get $result messages] [list $id]
    }

    # A late poll's creator, asked once a session (OnStored).
    method AskCreator {chatJid row} {
        set ts [dict get $row timestamp]
        if {[info exists Asked($chatJid,$ts)] || [array size Asked] >= $MaxAsks} return
        if {[$self Holds $chatJid]} {
            dict set HeldAsk $chatJid $ts 1
            return
        }
        set to [$self CreatorJid $chatJid $row]
        if {$to eq ""} return
        set Asked($chatJid,$ts) 1
        $self Ask $chatJid $ts $to "" ""
    }

    # A sync settled: what each chat no longer syncing held is asked, if it
    # still needs asking -- a poll the walk brought needs no fetch, and a
    # late poll it closed no tally.
    method OnSettled {args} {
        set fetch $HeldFetch
        set ask $HeldAsk
        dict for {chatJid ids} $fetch {
            if {[$self Quiet $chatJid]} continue
            dict unset HeldFetch $chatJid
            dict for {id _} $ids {
                if {![llength [$self PollRows $chatJid $id]]} { $self FetchPoll $chatJid $id }
            }
        }
        dict for {chatJid stamps} $ask {
            if {[$self Quiet $chatJid]} continue
            dict unset HeldAsk $chatJid
            dict for {ts _} $stamps {
                set row [$self MS rowAt $chatJid $ts]
                if {$row eq "" || [dict get $row poll] eq ""
                        || [catch {dict getdef [dict get $row poll] closed 0} closed] || $closed} continue
                $self AskCreator $chatJid $row
            }
        }
    }

    # The rows of the polls (not closes) $id names in the chat, in
    # rowsByTarget's order; PollRow the first, or "".
    method PollRows {chatJid id} {
        set out {}
        foreach row [$self MS rowsByTarget $chatJid $id] {
            set p [dict get $row poll]
            if {$p eq "" || [catch {dict size $p}] || [dict exists $p closes]} continue
            lappend out $row
        }
        return $out
    }
    method PollRow {chatJid id} { lindex [$self PollRows $chatJid $id] 0 }

    # Reactions on a row changed (message.tcl EmitReactionPatch): a poll's
    # tally with them.
    method OnReactions {chatJid ts} {
        if {![$self MS isPoll $chatJid $ts]} return
        $self EmitRow $chatJid $ts
    }

    # The Poll of the row at $ts, as a host gets it.
    method View {chatJid ts} {
        set row [lindex [$self MS get ids $chatJid [list $ts]] 0]
        dict get $row content poll
    }

    # The poll row at $ts changed: <Updated> with the poll, and the row.
    method EmitRow {chatJid ts} {
        set row [lindex [$self MS get ids $chatJid [list $ts]] 0]
        if {$row eq ""} return
        if {[dict getdef [dict getdef $row content {}] type ""] eq "poll"} {
            $client emit polls <Updated> -jid $chatJid -timestamp $ts \
                -poll [dict get $row content poll]
        }
        $client emit message <Edited> -jid $chatJid -message $row
    }

    # A correction of the poll by its author (XEP-0308): the new poll over
    # the old one, which keeps what came after it (closed, results, the
    # creator's answer).
    method MergePoll {old new ts} {
        if {$old eq "" || [catch {dict size $old}]} { return $new }
        if {[dict exists $old closes] || [dict exists $new closes]} { return $old }
        foreach k {closed closed_ts results answer} {
            if {[dict exists $old $k]} { dict set new $k [dict get $old $k] }
        }
        return $new
    }

    method FallbackBody {poll} {
        if {[dict exists $poll closes]} { return [ClosedBody $poll] }
        FallbackBody $poll
    }

    # The elements a stored row of ours carries again on a retry
    # (owncontent.tcl ContentNodes).
    proc Nodes {poll} {
        if {[dict exists $poll closes]} {
            return [list [ClosedNode $poll] [PollFallback]]
        }
        return [list [PollNode $poll] [PollFallback]]
    }

    # --- the wire ---------------------------------------------------------

    proc Bool {v} { expr {[string is true -strict $v] && $v ? 1 : 0} }

    # The emoji of each option: the poll's own, else (a poll of
    # https://ns.another.im/poll/0, stored before 1.2.0) the numbered set, "" past it.
    proc OptionEmojis {poll} {
        set n [llength [dict getdef $poll options {}]]
        set emojis [dict getdef $poll emojis {}]
        if {[llength $emojis] == $n} { return $emojis }
        set out {}
        for {set i 0} {$i < $n} {incr i} { lappend out [lindex $DefaultEmojis $i] }
        return $out
    }

    # The id a <poll-closed/> and a <poll-results/> name a poll by: its
    # sender's id for it (§8.2), the origin-id (or @id) of the message,
    # ours as we sent it.
    proc ClientId {row} {
        foreach k {origin_id own_id server_id} {
            if {[dict get $row $k] ne ""} { return [dict get $row $k] }
        }
        return ""
    }

    # The XEP-0428 fallback of a poll or a close: the whole body, said with
    # an empty <body/> as poll-fluux-0.md §3.1 writes it (interop issue 1,
    # M25; one without, which XEP-0428 reads the same, is still read).
    proc PollFallback {} {
        j fallback -ns urn:xmpp:fallback:0 -for $::tacky_polls::NS { j body }
    }

    proc PollNode {poll} {
        set attrs {}
        if {[dict getdef $poll multiple 0]} { lappend attrs -allow-multiple true }
        if {[dict getdef $poll hide_results 0]} { lappend attrs -hide-results true }
        if {[dict getdef $poll deadline ""] ne ""} {
            lappend attrs -deadline [clock format [expr {[dict get $poll deadline] / 1000000}] \
                -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        }
        set emojis [OptionEmojis $poll]
        j poll -ns $NS {*}$attrs {
            j title -body [dict get $poll question]
            if {[dict getdef $poll description ""] ne ""} {
                j description -body [dict get $poll description]
            }
            foreach o [dict get $poll options] e $emojis {
                j option -emoji $e -body $o
            }
        }
    }

    proc ClosedNode {closed} {
        j poll-closed -ns $NS -message-id [dict get $closed closes] {
            j title -body [dict get $closed question]
            if {[dict getdef $closed description ""] ne ""} {
                j description -body [dict get $closed description]
            }
            foreach t [dict get $closed tallies] {
                set a [list -emoji [dict get $t emoji] -label [dict get $t label] \
                    -count [dict get $t count]]
                if {[llength [dict getdef $t voters {}]]} {
                    lappend a -voters [join [dict get $t voters] ,]
                }
                j tally {*}$a
            }
        }
    }

    # The text a client without polls shows (§3.6): "📊 Poll: " and the
    # title, the description on its own line, then each option's emoji and
    # label.
    proc FallbackBody {poll} {
        set lines [list "\U0001F4CA Poll: [dict get $poll question]"]
        if {[dict getdef $poll description ""] ne ""} { lappend lines [dict get $poll description] }
        foreach o [dict get $poll options] e [OptionEmojis $poll] {
            lappend lines [string trim "$e $o"]
        }
        join $lines \n
    }

    # A close's text (§5.1): "📊 Poll closed: " and the title, then each
    # option's emoji, label and count.
    proc ClosedBody {closed} {
        set lines [list "\U0001F4CA Poll closed: [dict get $closed question]"]
        foreach t [dict get $closed tallies] {
            lappend lines "[dict get $t emoji] [dict get $t label]: [dict get $t count]"
        }
        join $lines \n
    }
}
