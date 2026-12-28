if 0 {
    tacky_message_pages - a page of a chat for the host, from the store and,
    where a hole ends it, from the archive (XEP-0313): the message module's
    part `pages`. The media browser's pages too, and the tags a host cancels
    its requests by.

    A page is read from the store first. The store ends it at a hole, a
    stretch of the archive not fetched yet, and says so (`bounded`); then one
    page of the archive is asked for and stored, the holes it closes go, a new
    one is placed where it ends, and the store is read again. So the host only
    ever hears the store's rows, short pages too. An empty page tells it that
    the chat begins here, so nothing else may be answered with one.

    A request on its way is one dict:
      chat before after limit   what was asked; one of before and after, or
                                neither for the newest page
      scope       {} every row, {""} the timeline, {ID} one thread, {GENERAL}
                  what is in no thread
      command onerror tag       who hears of it
      bounded     whether a hole ended the store's page
      attempt     how many of our archive ids the archive did not know

    The face, beside the API (history goto goto_reply fetch media media_counts
    cancel):
      stored CHAT BEFORE AFTER LIMIT ?SCOPE?   the store's page {messages bounded}
      ask REQUEST                 its page asked of the archive
      rows REQUEST                the rows of its page as the store has them now
      storeFetched CHAT RESULTS IDS   what a query for IDS brought, stored
      tagged TAG COMMAND ONERROR  {COMMAND ONERROR} as a tagged call hears them
      tagLive TAG                 whether a call under TAG waits for its answer

    Asked of the module: IngestMamBatch, FlushRuns, EmitTail, max_timestamp;
    unreadspans for what a page does to the holes; archivepage noArchive;
    strangers withheld and readPast; gwhistory; stanzaids afterRooms; syncs
    and roomwalks syncing; NoSession, ArchiveErrorText, ToServerClock.
}

tacky::type tacky_message_pages {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    # An archive id of ours the archive does not know: how many are tried.
    typevariable MaxCursorRetries 5

    variable client
    variable message
    variable store
    # The chats whose hole above the newest row is being asked about.
    variable AskedAbove {}
    # tag -> the ids of the calls under it; id -> {tag onerror}.
    variable Tags {}
    variable Calls {}
    variable CallSeq 0

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    # === A page of a chat ===

    # history -chat $jid ?-before $ts | -after $ts? ?-limit 50?
    #         ?-thread $t | -general 1? ?-tag $tag? -command $cb ?-onerror $cb?
    # -thread "" pages the timeline without the threads' messages, -thread $id
    # one thread; without either every row comes in one timeline.
    method history {args} {
        set opts [dict merge {-before "" -after "" -limit 50 -command "" -onerror "" -tag ""} $args]
        set chatJid [dict get $opts -chat]
        # With no chat the archive would answer the account's whole one, filed
        # under the empty JID.
        NeedChat history $chatJid
        set before [dict get $opts -before]
        set after [dict get $opts -after]
        set limit [dict get $opts -limit]
        set scope [ThreadScope $opts]
        set tag [dict get $opts -tag]
        lassign [$self tagged $tag [dict get $opts -command] [dict get $opts -onerror]] command onerror
        set newest [expr {$before eq "" && $after eq ""}]
        set withGateway [FromGateway $scope]

        # A private chat (OTR's under the peer's full JID, an MTProto one) is
        # off the record: what this device stored and nothing else. The
        # archive asked with the full JID would bring that device's ordinary
        # messages into it. An OTR one shows OTR's rows alone: others, which a
        # 0.8.1 store filed there, are archived, never deleted.
        set private [$client privateChat $chatJid]
        if {$private eq "otr" && [$store archiveForeign $chatJid]} {
            catch {$client chatlist EmitEntry $chatJid}
        }
        set page [$self stored $chatJid $before $after $limit $scope]
        set rows [dict get $page messages]
        set bounded [dict get $page bounded]
        if {$private ne ""} {
            {*}$command $rows
            return
        }
        # Opened while a catch-up covers it, a chat shows every stored row,
        # over the holes the run placed among them (the run's newest page
        # leaves one below each chat's rows, and the page would be the one
        # newest row): the run fills them, and the host reads again at its
        # <CatchupDone>. With no run the page ends at the hole, as nothing but
        # paging back would fill it.
        if {$newest && $bounded && [llength $rows] < $limit
                && ([$message syncs syncing $chatJid] || [$message roomwalks syncing $chatJid])} {
            set rows [dict get [$store get newest $chatJid $limit {*}[ScopeArgs $scope]] messages]
        }
        # What the contact's own archive holds past our newest row.
        if {$newest && $withGateway} { $message gwhistory opened $chatJid }

        # A chat opened shows what is here, a hole or not: the host scrolls
        # into it later. With nothing here it asks for the archive's newest.
        if {[llength $rows] >= $limit || ([llength $rows] && (!$bounded || $newest))} {
            {*}$command $rows
            if {$newest && $withGateway} { $self AskAbove $chatJid $limit $scope }
            return
        }
        # At the newest row, with no hole ahead, the archive has no more.
        if {$after ne "" && !$bounded} {
            set last [$message max_timestamp -chat $chatJid]
            if {$last eq "" || $after >= $last} {
                {*}$command $rows
                return
            }
        }
        # Below what our own archive holds, the page is the contact's.
        if {$before ne "" && ![llength $rows] && !$bounded && $withGateway
                && [$message gwhistory beyondFloor $chatJid $before]} {
            $message gwhistory back $chatJid $before $limit $scope [mymethod tagLive $tag] $command \
                [$self Last history $command $onerror]
            return
        }
        # With no network the archive's page would wait for a session that is
        # not coming: answered as when the archive fails.
        if {[$message NoSession]} {
            if {$onerror ne "" && ![llength $rows]} {
                {*}$onerror [NotConnected]
            } else {
                {*}$command $rows
            }
            return
        }
        # The archive is asked from here on (mam `answering`).
        $self ask [dict create chat $chatJid before $before after $after limit $limit scope $scope \
            command [$client mam telling $command] onerror [$client mam telling $onerror] tag $tag bounded $bounded attempt 0]
    }

    method stored {chatJid before after limit {scope {}}} {
        lassign [if {$before ne ""} { list before $before } elseif {$after ne ""} { list after $after }] side at
        if {$side eq ""} { return [$store get latest $chatJid $limit {*}[ScopeArgs $scope]] }
        $store get $side $chatJid $at $limit {*}[ScopeArgs $scope]
    }

    method rows {request} {
        dict get [$self stored {*}[lmap key {chat before after limit scope} { dict get $request $key }]] messages
    }

    proc ScopeArgs {scope} {
        if {[llength $scope]} { list -thread [lindex $scope 0] }
    }

    # Whether a page of $scope takes the contact's archive: every row or the
    # timeline. A thread's is our archive's alone.
    proc FromGateway {scope} {
        expr {![llength $scope] || [lindex $scope 0] in [list "" $::tacky_message::GENERAL]}
    }

    # A hole above the chat's newest row is no older page to scroll into: once
    # the catch-up that left it is over, opening the chat asks for what
    # follows, and its <Tail> brings that to the view. While a run covers the
    # chat it is the run's to read. One such query a chat at a time.
    method AskAbove {chatJid limit scope} {
        if {[$message syncs syncing $chatJid] || [dict exists $AskedAbove $chatJid]} return
        set top [$store hole above $chatJid]
        if {$top eq ""} return
        dict set AskedAbove $chatJid 1
        set done [mymethod AboveAnswered $chatJid]
        $self ask [dict create chat $chatJid before "" after $top limit $limit scope $scope \
            command $done onerror $done tag "" bounded 1 attempt 0]
    }

    method AboveAnswered {chatJid args} { dict unset AskedAbove $chatJid }

    # === The archive's page ===

    # Asked from the stored row nearest to the cursor that has an archive id.
    # Where none has one (a gateway's chat whose live lines are not stamped),
    # by time: with no cursor at all the archive would answer its newest page
    # again and again, which reads as "no more history".
    method ask {request} {
        set chatJid [dict get $request chat]
        set limit [dict get $request limit]
        lassign [if {[dict get $request before] ne ""} {
            list older before [dict get $request before] -end {-before ""}
        } elseif {[dict get $request after] ne ""} {
            list newer after [dict get $request after] -start {}
        } else {
            list older "" ""
        }] direction side at bound rest
        if {$side eq ""} {
            # An empty <before/> is the archive's newest page; with none at
            # all it is its oldest. Of the scope's rows alone: the chat's
            # oldest may be another thread's.
            set cursor [$store cursorServerId $chatJid first "" {*}[ScopeArgs [dict get $request scope]]]
            set from [list -before [$message unreadspans placed $chatJid older $cursor]]
        } else {
            set cursor [$message unreadspans storedEdge $chatJid $direction $at $limit \
                [$store cursorServerId $chatJid $side $at]]
            set from [if {$cursor ne ""} {
                list -$side $cursor
            } else {
                list $bound [FormatTimestampISO [$message ToServerClock $at]] {*}$rest
            }]
        }
        $self Query $request $direction $cursor 1 $from
    }

    # $from: where the page starts; $cursor the id of ours it goes by, "" for
    # none; $n counts the pages asked for this request.
    method Query {request direction cursor n from} {
        $client mam queryChat [dict get $request chat] -max [dict get $request limit] {*}$from \
            -command [list $message stanzaids afterRooms [$client mam answering \
                [mymethod OnPage $request $direction $cursor $n] [$self lastWord $request]]]
    }

    # What hears that not even the stored rows could be read (mam `answering`).
    method lastWord {request} { $self Last history [dict get $request command] [dict get $request onerror] }
    method Last {call command onerror} { tacky_onerror $client message $call $command $onerror }

    method OnPage {request direction cursor n result} {
        if {[dict exists $result error]} {
            $self OnRefused $request $direction $cursor $result
            return
        }
        set chatJid [dict get $request chat]
        if {[$message strangers withheld $chatJid $result]} {
            $message strangers readPast $request $direction 1 $result
            return
        }
        # Stored even when the call was cancelled meanwhile.
        set filed [$self File $chatJid $result [if {$direction eq "older"} { list [dict get $request before] }]]
        $message unreadspans sweepRange $chatJid $filed $direction \
            [dict get $request before] [dict get $request after]
        set live [$self tagLive [dict get $request tag]]
        set rows [$self rows $request]

        # A page of receipts and chat states alone would leave the host where
        # it was, asking the same again for ever: on to the next page while
        # there is nothing to show, MaxFillPages at most.
        set complete [dict get $result complete]
        if {$live && ![llength $rows] && !$complete && [llength [dict get $result messages]]
                && $n < $::tacky_message::MaxFillPages} {
            lassign [dict get {older {first -before} newer {last -after}} $direction] edge flag
            set next [dict get $result $edge]
            if {$next ne ""} {
                $self Query $request $direction "" [expr {$n + 1}] [list $flag $next]
                return
            }
        }

        if {$complete} {
            $self ClearBounding $request $direction
            # Rows the archive holds no more may stand behind the hole just
            # cleared, which ended the read above.
            if {[dict get $request bounded]} { set rows [$self rows $request] }
            # Nothing older in ours: the contact's archive, if it keeps one.
            set before [dict get $request before]
            set scope [dict get $request scope]
            if {$direction eq "older" && $live && [FromGateway $scope]
                    && [$message gwhistory ownFloor $chatJid $before] && ![llength $rows]} {
                $message gwhistory back $chatJid $before [dict get $request limit] $scope \
                    [mymethod tagLive [dict get $request tag]] [dict get $request command] [$self lastWord $request]
                return
            }
        } else {
            # Read again, to end at the hole now placed: past it the host
            # would page on from the far end and never come back.
            $message unreadspans farEdge $chatJid $filed $direction
            set rows [$self rows $request]
        }
        if {$live} { {*}[dict get $request command] $rows }
    }

    method OnRefused {request direction cursor result} {
        if {![$self tagLive [dict get $request tag]]} return
        set chatJid [dict get $request chat]
        set condition [dict getdef $result error_condition ""]
        # An id of ours the archive never had (a live stanza-id of another's,
        # or a wrong `by`): the row loses it, and the next one is tried.
        if {$condition eq "item-not-found" && $cursor ne "" && [dict get $request attempt] < $MaxCursorRetries} {
            $store demote $chatJid $cursor
            dict incr request attempt
            $self ask $request
            return
        }
        # With no archive at all the hole marks nothing to fetch, and the view
        # would stop at it for good: it goes, and the rows beyond it are the
        # page.
        if {[$message archivepage noArchive $result]} { $self ClearBounding $request $direction }
        set rows [$self rows $request]
        if {[dict get $request onerror] ne "" && ![llength $rows]} {
            {*}[dict get $request onerror] [$message ArchiveErrorText $condition]
            return
        }
        {*}[dict get $request command] $rows
    }

    method ClearBounding {request direction} {
        $message unreadspans clearBounding [dict get $request chat] $direction \
            {*}[lmap key {before after bounded} { dict get $request $key }]
    }

    # An archive's page read and stored, and its span as the rows are stored
    # ({timestamp T} each): a row held already keeps the stamp it got then,
    # ours for a live one, and the archive's may be far from that. $older {TS}
    # is a page paged back from TS. The page may bring the chat's newest row.
    method File {chatJid result {older {}}} {
        lassign [$message IngestMamBatch $chatJid $result] parsed fresh
        if {[llength $fresh]} {
            if {[llength $older]} {
                set fresh [$message unreadspans olderThanStored $chatJid $result $fresh [lindex $older 0]]
            }
            set inserted [dict get [$store store $fresh] inserted]
            $message FlushRuns
            $message ReadByOwn $chatJid $inserted
            if {[llength $inserted]} { $message EmitTail $chatJid }
        }
        $message unreadspans storedSpan $chatJid $parsed
    }

    # === A jump ===

    # goto -chat $jid -date $ts ?-source local|remote? ?-limit 50?
    #      ?-thread $t | -general 1? ?-tag $tag? -command $cb ?-onerror $cb?
    # A point in time: {messages $list anchor $ts}, the store's rows around
    # it; `remote` asks the archive from there first.
    method goto {args} {
        set opts [dict merge {-source local -limit 50 -tag "" -onerror ""} $args]
        set chatJid [dict get $opts -chat]
        NeedChat goto $chatJid
        set date [dict get $opts -date]
        set limit [dict get $opts -limit]
        set tag [dict get $opts -tag]
        lassign [$self tagged $tag [dict get $opts -command] [dict get $opts -onerror]] command onerror
        set around [list $store get around $chatJid $date $limit {*}[ScopeArgs [ThreadScope $opts]]]
        if {[dict get $opts -source] eq "local"} {
            {*}$command [{*}$around]
            return
        }
        $client mam queryChat $chatJid -start [FormatTimestampISO [$message ToServerClock $date]] -max $limit \
            -command [list $message stanzaids afterRooms [$client mam answering \
                [mymethod OnGoto $chatJid $around [$client mam telling $command] [$client mam telling $onerror] $tag] \
                [$self Last goto $command $onerror]]]
    }

    method OnGoto {chatJid around command onerror tag result} {
        if {[dict exists $result error]} {
            if {![$self tagLive $tag]} return
            set there [{*}$around]
            # Nothing stored to land on either: the jump did not happen.
            if {$onerror ne "" && ![llength [dict get $there messages]]} {
                {*}$onerror [$message ArchiveErrorText [dict getdef $result error_condition ""]]
                return
            }
            {*}$command $there
            return
        }
        if {[$message strangers withheld $chatJid $result]} { dict set result messages {} }
        # An island: whole within itself, and not fetched on either side,
        # above only when the archive had no more.
        set span [$self File $chatJid $result]
        $message unreadspans sweepSpan $chatJid $span
        $message unreadspans farEdge $chatJid $span older
        if {![dict get $result complete]} { $message unreadspans farEdge $chatJid $span newer }
        if {[$self tagLive $tag]} { {*}$command [{*}$around] }
    }

    # goto_reply -chat $jid -reply_id $rid ?-reply_to $jid? ?-limit 50?
    #            ?-thread $t? ?-tag $tag? -command $cb
    # To the message an XEP-0461 reply names, when it is stored here; an empty
    # page when it is not.
    method goto_reply {args} {
        set opts [dict merge {-limit 50 -tag "" -reply_to ""} $args]
        set chatJid [dict get $opts -chat]
        set ts [$store resolveReply $chatJid [dict get $opts -reply_id] [dict get $opts -reply_to]]
        if {$ts eq ""} {
            {*}[dict get $opts -command] {messages {} anchor ""}
            return
        }
        $self goto -chat $chatJid -date $ts {*}[dict filter $opts key -limit -tag -command -thread]
    }

    # === A message by its id ===

    # fetch -acc A -jid CHAT -id ID -command CB  -> 1 | 0
    # Looked up in the chat's archive and stored as an island: XEP-0313's
    # `ids` field, or, where the archive takes none (no urn:xmpp:mam:2#extended:
    # ejabberd through 26.09), paged to: the message after it, then the one
    # before that. What a host with a pinned message asks. 1 once a message
    # under the id is stored. A room we are neither in nor have bookmarked and
    # a secret chat are not asked: the service would learn our JID and the id.
    method fetch {args} {
        set chat [dict getdef $args -jid ""]
        set id [dict getdef $args -id ""]
        if {$chat eq "" || $id eq ""} {
            return -code error -errorcode {TACKY MESSAGE ARGS} "message fetch: -jid and -id are required"
        }
        if {[$client privateChat $chat] ne ""} {
            return -code error -errorcode {TACKY MESSAGE SECRET} "message fetch: a secret chat's archive is never asked"
        }
        if {[IsRoomChatJid $chat] && ![$self OurRoom [jid norm [regsub {\?join$} $chat {}]]]} {
            return -code error -errorcode {TACKY MESSAGE NOT_OURS} \
                "message fetch: a room we are neither in nor have bookmarked is not asked"
        }
        $client mam queryChat $chat -ids [list $id] -max 1 \
            -command [list $message stanzaids afterRooms [$client mam answering \
                [mymethod OnFetchById $chat $id [$client mam telling [dict getdef $args -command ""]]] ""]]
        return
    }

    method OurRoom {room} {
        if {![catch {$client muc IsKnown $room} known] && $known} { return 1 }
        expr {![catch {$client bookmarks Row $room} row] && $row ne ""}
    }

    method Fetched {chat id command} {
        if {$command eq ""} return
        set ts ""
        catch {set ts [$store refTargetTs $chat $id]}
        {*}$command [expr {$ts ne "" && $ts != 0 ? 1 : 0}]
    }

    method OnFetchById {chat id command result} {
        if {![dict exists $result error]} {
            $self storeFetched $chat [dict get $result messages] [list $id]
        } elseif {[dict getdef $result error_condition ""] eq "feature-not-implemented"
                && ![catch {$client mam queryChat $chat -after $id -max 1 \
                    -command [$client mam answering [mymethod OnFetchAfter $chat $id $command] ""]}]} {
            return
        }
        $self Fetched $chat $id $command
    }

    # The page before the message that follows it, or the archive's last.
    method OnFetchAfter {chat id command result} {
        if {![dict exists $result error]} {
            set next [lindex [dict get $result messages] 0]
            set before [if {$next ne ""} { xsearch $next -get @id }]
            if {($next eq "" || $before ni [list "" $id])
                    && ![catch {$client mam queryChat $chat -before $before -max 1 \
                        -command [$client mam answering [mymethod OnFetchPage $chat $id $command] ""]}]} return
        }
        $self Fetched $chat $id $command
    }

    method OnFetchPage {chat id command result} {
        if {![dict exists $result error]} {
            $self storeFetched $chat [lmap found [dict get $result messages] {
                if {[xsearch $found -get @id] ne $id} continue
                set found
            }] [list $id]
        }
        $self Fetched $chat $id $command
    }

    # One with none of $ids is left out: an archive that does not know the
    # field answers with its newest.
    method storeFetched {chatJid results ids} {
        set found [lmap result $results {
            set stanza [lindex [xsearch $result forwarded -ns urn:xmpp:forward:0 message] 0]
            set names [list [xsearch $result -get @id]]
            if {$stanza ne ""} {
                lappend names [xsearch $stanza -get @id] [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id]
            }
            if {![llength [lmap id $ids { if {$id eq "" || $id ni $names} continue; set id }]]} continue
            set result
        }]
        if {![llength $found]} return
        set page [dict create messages $found]
        if {[$message strangers withheld $chatJid $page]} return
        set span [$self File $chatJid $page]
        foreach side {older newer} { $message unreadspans farEdge $chatJid $span $side }
    }

    # === The media browser ===

    # media -chat $jid ?-kind K? ?-limit N? ?-before TS?
    # The rows carrying media, newest first; -chat "" is the account's.
    # -kind "" is any, `media` image or video, else image video audio file
    # webxdc link. Each attachment comes with what is known of it here (hash
    # downloaded localpath encrypted verified), so that a grid draws what is
    # on disk and fetches the rest alone; a row's links, if any, as `links`.
    method media {args} {
        set opts [dict merge {-chat "" -kind "" -limit 60 -before ""} $args]
        lmap row [$store mediaRows {*}[lmap key {-chat -kind -limit -before} { dict get $opts $key }]] {
            set content [dict getdef $row content {}]
            if {[dict exists $content attachments]} {
                dict set row content attachments \
                    [lmap file [dict get $content attachments] { $self Described $file }]
            }
            set links [body_links [dict getdef $content caption [dict getdef $content body ""]]]
            if {[llength $links]} { dict set row links $links }
            set row
        }
    }

    # media_counts -chat $jid: kind -> count, every kind present, and `media`.
    method media_counts {args} { $store mediaCounts [dict getdef $args -chat ""] }

    # The attachment and what the file module knows of it with no transfer.
    method Described {file} {
        set facts {hash "" downloaded 0 localpath "" encrypted 0 verified 0}
        set by [concat {*}[lmap {key option} {url -url path -path} {
            if {[dict getdef $file $key ""] eq ""} continue
            list $option [dict get $file $key]
        }]]
        if {[llength $by] && ![catch {$client file describe {*}$by} known] && ![catch {dict size $known}]} {
            set facts [dict merge $facts [dict filter $known key {*}[dict keys $facts]]]
        }
        dict merge $file $facts
    }

    # === The tags ===

    # cancel -tag T: every call under it answers now, once, with the error
    # `cancelled` (the host is owed a reply). What the archive brings later is
    # stored and answers nothing, though a new call has taken the tag.
    method cancel {args} {
        set tag [dict get $args -tag]
        set ids [dict getdef $Tags $tag {}]
        dict unset Tags $tag
        foreach id $ids {
            if {![dict exists $Calls $id]} continue
            set onerror [lindex [dict get $Calls $id] 1]
            dict unset Calls $id
            if {$onerror ne "" && [catch {{*}$onerror cancelled} err]} {
                jlog warn "message cancel: the -onerror of a call under $tag: $err"
            }
        }
    }

    # A call starting: what it answers by lets its tag go, and is silent when
    # `cancel` answered already.
    method tagged {tag command onerror} {
        if {$tag eq ""} { return [list $command $onerror] }
        set id [incr CallSeq]
        dict lappend Tags $tag $id
        dict set Calls $id [list $tag $onerror]
        lmap answer [list $command $onerror] {
            if {$answer eq ""} { string cat "" } else { mymethod Answer $id $answer }
        }
    }

    method tagLive {tag} { expr {$tag eq "" || [dict exists $Tags $tag]} }

    method Answer {id command args} {
        if {![dict exists $Calls $id]} return
        set tag [lindex [dict get $Calls $id] 0]
        dict unset Calls $id
        set left [lsearch -all -inline -not -exact [dict getdef $Tags $tag {}] $id]
        if {[llength $left]} { dict set Tags $tag $left } else { dict unset Tags $tag }
        {*}$command {*}$args
    }
}
# The message module's own procs by their bare names.
namespace eval ::tacky_message_pages { namespace path [list ::tacky_message {*}[namespace path]] }
