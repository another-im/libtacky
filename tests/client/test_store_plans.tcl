# Every statement of the message store and how SQLite reads for it: none may
# walk a whole chat or a whole account but those named below, each with why.
# A statement loses its index by a word (a partial index's condition left
# out, an ORDER BY that takes the key, a column compared bare), answers the
# same and passes every other suite, and costs a tenth of a second a call in
# a room of 400,000 messages.
#
# The statements are read out of the sources: every {SELECT ...} written
# whole there is planned as it stands, on a store with the schema and no
# rows (no ANALYZE is ever run, so the plan is the one of a full store). One
# put together at run time is taken as its method runs it (Built).
#
# What a plan cannot say: whether a range of stamps, or of chats, is short.
# transferChats, transferHeld and a page behind a far hole read long ones.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client

namespace eval ::plans {
    variable here [file dirname [file normalize [info script]]]
    variable tree [file join [file dirname [file dirname $here]] tacky xmpp]

    # What walks, and why it may: METHOD {MOST WHY ?LEAST?}. MOST statements
    # of the method do; fewer than LEAST (MOST when absent) means the entry
    # is out of date: lower it. The list only shrinks.
    #   first    stops at the first row that answers, and nearly always has one
    #   newest   from the chat's end, stops at the first row or a page's
    #   chats    chat by chat down the key, a row or two each
    #   whole    is meant to read them all: a delete, an export, a test's own
    #   once     asked once a store or once a chat
    #   slow     too slow in a large chat; what stands beside it is known
    variable Allowed {
        "get latest"            {2 newest}
        "get newest"            {1 newest}
        lastMessage             {1 newest}
        tailRow                 {1 newest}
        maxTimestamp            {1 newest}
        minTimestamp            {1 newest}
        cursorServerId          {1 first}
        newestOwnTs             {2 newest}
        newestArchived          {2 "newest, chats"}
        newestUnder             {1 "chats: the first chat's name, one entry; then a row a chat, 16 ms at 1,600"}
        "hole removeAboveArchived" {1 first}
        authorsSince            {1 newest}
        hasChat                 {1 first}
        hasSaid                 {1 first}
        hasPeerRows             {1 first}
        hasOwn                  {1 first}
        hasArchived             {1 first}
        onlyDeclinedInvites     {2 first}
        onlySelfInvites         {2 first}
        onlyRoomChatRows        {2 first}
        lastMessages            {1 chats}
        activity                {1 chats}
        unreadTallies           {2 "chats: its two forms, with threads read alone and without"}
        receivedSince           {1 chats}
        plainChatsOfRooms       {1 chats}
        ownChats                {1 "whole: our rows' index, for the chats we wrote in"}
        clearChat               {3 whole}
        ClearDelete             {1 whole}
        archiveForeign          {1 whole}
        rows                    {1 "whole: tests"}
        count                   {1 "whole: tests"}
        inviteRows              {1 "once a store: the tidying of 1.2.6"}
        selfInviteRowsOf        {1 "once a chat: the same"}
        authors                 {1 "once a chat a run: authorsSince goes on from it"}
        newestOfOccupant        {1 "slow: a room's rows, at a take-over of a nick"}
        threads                 {1 "slow: General alone, 208 ms at 400,000"}
        search                  {1 "slow: a chat's search, 32 ms at 400,000"}
        DropRow                 {1 "slow: a widget's row deleted, for another of its app"}
        UnshownUrls             {1 "slow: one walk for many urls"}
        showsUrl                {1 "slow: a url of a deleted message, 0.9 s at a million"}
        attachmentLists         {1 "slow: an anonymous account removed"}
        omemoAttachmentLists    {1 "slow: the at-rest walk's start"}
        matrixUnread            {1 "slow: a gateway's keys come"}
        foreignRows             {1 "slow: an OpenPGP key set"}
        peerOccupantId          {1 "newest; slow in a private chat whose peer has none"}
        ownActionRow            {1 "slow: a button pressed in a chat with few"}
        peerAppRow              {1 "slow: the same"}
        lastSubscriptionNotice  {1 "slow: a contact request"}
        invitesById             {1 "slow: a call invite answered"}
        hasEncryption           {1 "slow: a chat with a resource, no secret one"}
        wasEncrypted            {2 "slow: a room never encrypted, once a session; ours off our rows" 1}
        newestInvite            {1 "slow: a group call" 0}
        unstampedIdTs           {1 "slow: a room marker for an id not held" 0}
    }

    # The methods whose statement is put together as they run, and calls that
    # make each form of it.
    variable Built {
        ClearDelete        {bob@x {{}}}
        clearChat          {{{} 1}}
        LiveUnread         {{bob@x 0}}
        liveUnreadable     {bob@x}
        liveUnreadables    {{}}
        readPointTsMany    {{{bob@x s1 eve@x s2}}}
        applyEditAt        {{bob@x 1000000 new <m/> 2000000 {encryption {} sender_fp {} columns {poll p}}}}
        transferQuery      {{bob@x {} {} before {} 50} {bob@x 1 9 after 3 50}}
        transferChats      {{{} {} 50} {{} {} 50 1}}
        transferHeld       {{bob@x {}}}
        transferLookup     {{bob@x s1 o1 bob@x}}
        adoptTransferred   {{ROW 7}}
        unreadableList     {50}
        unreadTallies      {{}}
        attachWaiting      {{{}} bob@x}
        attachSourcesPending {{{}} bob@x}
        mediaRows          {{bob@x {} 50} {bob@x file 50 9} {{} {} 50} {{} media 50 9}}
        mediaCounts        {bob@x {{}}}
    }
}

# {line method statement} of every statement written whole in a file (`INSERT
# ON`, `UPDATE OF` are a trigger's events, no statements).
proc ::plans::literal {path} {
    set f [open $path]
    fconfigure $f -encoding utf-8
    set src [read $f]
    close $f
    set out {}
    set line 0
    set at 0
    set name ""
    set lines [split $src \n]
    foreach l $lines {
        incr line
        regexp {^    (?:method|proc|typemethod) ("[^"]+"|\S+)} $l -> name
        if {![string match "#*" [string trimleft $l]]} {
            set text $l[string cat "\n" [lindex $lines $line]]
            foreach pos [regexp -all -inline -indices {\{\s*(?:SELECT|INSERT|UPDATE|DELETE|WITH|DROP)\M(?! O[NF] )} $text] {
                set from [lindex $pos 0]
                # One that starts on the next line is found there.
                if {$from >= [string length $l]} continue
                lappend out [list $line [string trim $name \"] [braced $src [expr {$at + $from}]]]
            }
        }
        incr at [string length $l]
        incr at
    }
    return $out
}

# What stands between the brace at $i and the one that closes it.
proc ::plans::braced {src i} {
    set depth 0
    set n [string length $src]
    for {set j $i} {$j < $n} {incr j} {
        switch -- [string index $src $j] {
            "\\" { incr j }
            "\{" { incr depth }
            "\}" { if {[incr depth -1] == 0} { return [string range $src $i+1 $j-1] } }
        }
    }
    error "no closing brace"
}

# The forms a statement's marks (string map's words in the sources) take.
proc ::plans::forms {sql} {
    set sql [string map [list COND "" \
        THREAD_READ [::tacky_messagestore::ThreadReadSql [expr {[regexp {\mchat_message m\M} $sql] ? "m" : "chat_message"}]]] $sql]
    if {![regexp {\mSCOPE\M} $sql]} { return [list $sql] }
    list [string map {HINT {INDEXED BY chat_message_thread} SCOPE {m.thread != '' GROUP BY m.thread}} $sql] \
        [string map {HINT {} SCOPE {m.thread = ''}} $sql]
}

# The steps of a plan that read a chat's every row or an account's: the key,
# or an index that holds an entry for (nearly) every message, asked by the
# account alone or the account and the chat.
proc ::plans::walks {plan} {
    set out {}
    foreach step $plan {
        if {[regexp {^SCAN (?:chat_message|m|h)\M} $step]} { lappend out $step; continue }
        if {[regexp {INDEX (sqlite_autoindex_chat_message_1|chat_message_(?:server_id|origin_id|own_id|pending|wire_id|id|unread|own_unread)) \(account_id=\?(?: AND chat_jid=\?)?\)} $step]} {
            lappend out $step
        }
    }
    return $out
}

proc ::plans::plan {db sql} {
    set out {}
    uplevel #0 [list $db eval "EXPLAIN QUERY PLAN $sql" ::plans::row {
        lappend ::plans::steps $::plans::row(detail)
    }]
    set out $::plans::steps
    set ::plans::steps {}
    return $out
}
set ::plans::steps {}

proc ::plans::flat {sql} { regsub -all {\s+} [string trim $sql] " " }

# A row another device hands over (adoptTransferred).
proc ::plans::handed_over {} {
    set row [dict create]
    foreach c $::tacky_backup::RowColumns { dict set row $c "" }
    dict merge $row {chat_jid bob@x timestamp 5000000 kind message encryption omemo
        server_id s1 origin_id o1 from_jid bob@x body hello reply_fallback 0}
}

# method -> the walking statements of it, over every source file and the
# built ones; `faults`: the statements no plan was made for.
proc ::plans::survey {} {
    variable tree
    variable Built
    set found [dict create]
    set faults {}
    set seen 0
    set whole [dict create]
    tacky_store create ::plans_st
    set db [::plans_st db]
    tacky_messagestore create ::plans_ms -store ::plans_st -account [::plans_st account_id me@example.com]
    try {
        # A table of older stores that one method still reads.
        $db eval {CREATE TABLE IF NOT EXISTS scheduled_message (account_id, chat_jid, origin_id, state, at_us, msg)}
        foreach path [sources] {
            foreach st [literal $path] {
                lassign $st line method sql
                incr seen
                foreach form [forms $sql] {
                    dict set whole [flat [::tacky_messagestore::Sql $form]] 1
                    if {[catch {plan $db [::tacky_messagestore::Sql $form]} steps]} {
                        set ::plans::steps {}
                        lappend faults "[file tail $path]:$line $method: $steps"
                        continue
                    }
                    if {[llength [walks $steps]]} { dict lappend found $method "$line: [lindex [walks $steps] 0]" }
                }
            }
        }
        # The built ones, as they are run.
        rename $db ${db}_real
        proc $db {sub args} [string map [list @DB@ ${db}_real] {
            if {$sub in {eval onecolumn exists}} {
                set steps {}
                if {![catch {uplevel 1 [list @DB@ eval "EXPLAIN QUERY PLAN [lindex $args 0]"]} p]} {
                    foreach {a b c d} $p { lappend steps $d }
                    if {[llength [::plans::walks $steps]]} {
                        dict set ::plans::built [::plans::flat [lindex $args 0]] \
                            [lindex [::plans::walks $steps] 0]
                    }
                }
            }
            tailcall @DB@ $sub {*}$args
        }]
        dict for {method calls} $Built {
            set ::plans::built [dict create]
            foreach args $calls {
                if {[lindex $args 0] eq "ROW"} { lset args 0 [handed_over] }
                if {[catch {::plans_ms $method {*}$args} e]} { lappend faults "$method $args: $e" }
            }
            dict for {sql step} $::plans::built {
                if {[dict exists $whole $sql]} continue
                dict lappend found $method "built: $step"
            }
        }
    } finally {
        ::plans_ms destroy
        catch { rename $db {}; rename ${db}_real $db }
        ::plans_st destroy
    }
    return [dict create found $found faults $faults seen $seen]
}

# The store's source files, wherever this tree keeps them.
proc ::plans::sources {} {
    variable tree
    foreach dir {modules messages} {
        set main [file join $tree $dir messagestore.tcl]
        if {[file isfile $main]} {
            return [list $main {*}[lsort [glob -nocomplain -directory [file join $tree $dir store] *.tcl]]]
        }
    }
    error "no messagestore.tcl"
}

# The methods that put a statement together: a quoted one, or one handed on
# in a variable.
proc ::plans::building {} {
    set out {}
    foreach path [sources] {
        set f [open $path]
        fconfigure $f -encoding utf-8
        set name ""
        foreach l [split [read $f] \n] {
            regexp {^    (?:method|proc|typemethod) ("[^"]+"|\S+)} $l -> name
            if {[string match "#*" [string trimleft $l]]} continue
            if {[regexp {(?:\$db (?:eval|onecolumn|exists)|Hinted (?:eval|onecolumn) \$db|(?:One|Rows|HintedRows|Exists) \$db) (?:"(?!CREATE )|\$sql)} $l]} {
                dict set out [string trim $name \"] 1
            }
        }
        close $f
    }
    # The helpers themselves.
    lsort [dict keys [dict remove $out Hinted Rows HintedRows One Exists]]
}

# --- the names a statement binds -------------------------------------------

# {name kind text} of every method, proc and typemethod of a source file,
# its comments left out, and the names of its type's variables: {methods
# instance type}.
proc ::plans::bodies {path} {
    set f [open $path]
    fconfigure $f -encoding utf-8
    set out {}
    set instance {}
    set type {}
    set name ""
    foreach l [split [read $f] \n] {
        if {[string match "#*" [string trimleft $l]]} continue
        if {[regexp {^    (typevariable|variable) (\w+)} $l -> what v]} {
            if {$what eq "variable"} { lappend instance $v } else { lappend type $v }
            continue
        }
        if {[regexp {^    (method|proc|typemethod) ("[^"]+"|\S+)(.*)$} $l -> kind name rest]} {
            lappend out [list [string trim $name \"] $kind $rest]
        } elseif {[llength $out]} {
            lset out end 2 "[lindex $out end 2]\n$l"
        }
    }
    close $f
    list $out $instance $type
}

# The names a method's statements bind that nothing in the method gives a
# value: tclsqlite binds such a one as NULL, and the statement matches
# nothing without a word. A name is given by any word of the method outside
# its statements that is it (an argument, a set, a foreach, a lassign), or
# is a variable of the type: a method's own instance's, and for a proc
# only the type's.
proc ::plans::unbound {text kind instance type} {
    # The statements out of the text, and what they bind.
    set names {}
    set rest $text
    foreach st [lreverse [statements $text]] {
        lassign $st from to sql
        lappend names {*}[bound $sql]
        if {[regexp {\mIN_SCOPE\M} $sql]} { lappend names thread }
        set rest [string replace $rest $from $to " "]
    }
    # Those written in quotes bind by \$name.
    foreach {- v} [regexp -all -inline {\\\$(\w+)} $text] { lappend names $v }
    # What two texts bind in the method that puts them in.
    if {[string first {[TransferWhere]} $text] >= 0} { lappend names now }
    if {[regexp {\[LiveSql[\] ]} $text]} { lappend names account }
    set out {}
    foreach v [lsort -unique $names] {
        if {$v in $type || ($kind eq "method" && $v in $instance)} continue
        # `dict with` gives a row's columns.
        if {[regexp {\mdict with\M} $rest] && $v in [concat [::tacky_messagestore::Cols] wire_id unreadable_live]} continue
        if {[regexp "(^|\[^\\\$\\w-\])$v\\M" $rest]} continue
        # A column another statement of the method names for its script.
        if {[regexp "\\mAS $v\\M" $text]} continue
        lappend out $v
    }
    return $out
}

proc ::plans::bound {sql} {
    # A word in SQL's own quotes binds nothing.
    regsub -all {'[^']*'} $sql "" sql
    lmap {- v} [regexp -all -inline {[$@](\w+)} $sql] { set v }
}

# {from to sql} of the statements in braces in a text.
proc ::plans::statements {text} {
    set out {}
    set at 0
    while {[regexp -indices -start $at {\{\s*(?:SELECT|INSERT|UPDATE|DELETE|WITH|DROP|CREATE)\M(?! O[NF] )} $text m]} {
        set from [lindex $m 0]
        set sql [braced $text $from]
        set to [expr {$from + [string length $sql] + 1}]
        lappend out [list $from $to $sql]
        set at [expr {$to + 1}]
    }
    return $out
}

set ::plans::result [::plans::survey]

test store-plans-every-statement-has-a-plan {every statement written in the store's sources is found and planned, and every method that puts one together is run for it} -body {
    list [dict get $::plans::result faults] \
        [expr {[dict get $::plans::result seen] > 300 ? "many" : [dict get $::plans::result seen]}] \
        [lmap m [::plans::building] { if {[dict exists $::plans::Built $m]} continue; set m }]
} -result {{} many {}}

test store-plans-no-new-walk {no statement walks a whole chat or account but those the list names: a new one has lost its index, or never had one} -body {
    set out {}
    dict for {method steps} [dict get $::plans::result found] {
        set most [lindex [dict getdef $::plans::Allowed $method 0] 0]
        if {[llength $steps] > $most} { lappend out "$method: [llength $steps] walk, $most may: [join $steps {; }]" }
    }
    join $out \n
} -result {}

test store-plans-the-list-only-shrinks {a method that no longer walks, or walks with fewer statements, leaves the list or has its number lowered} -body {
    set out {}
    dict for {method entry} $::plans::Allowed {
        lassign $entry most why least
        if {$least eq ""} { set least $most }
        set n [llength [dict getdef [dict get $::plans::result found] $method {}]]
        if {$n < $least} { lappend out "$method: $n, the list says $most" }
    }
    join $out \n
} -result {}

test store-plans-a-lost-index-is-seen {the ways a statement loses its index are walks to this suite, and the statement as it should be is none} -setup {
    tacky_store create ::plans_st
} -cleanup { ::plans_st destroy } -body {
    lmap where {
        {chat_jid='x' AND server_id != '' AND server_id='s'}
        {chat_jid='x' AND server_id='s'}
        {chat_jid='x' AND (server_id='s' OR origin_id='s')}
        {chat_jid='x' AND timestamp=5}
        {encryption='omemo'}
    } { llength [::plans::walks [::plans::plan [::plans_st db] "SELECT body FROM chat_message WHERE account_id=1 AND $where"]] }
} -result {0 1 1 0 1}

test store-plans-every-name-bound-is-there {every name a statement binds is an argument, a local or a variable of the method it is run in: one that is not binds NULL, and the statement matches nothing without an error} -body {
    set out {}
    foreach path [::plans::sources] {
        lassign [::plans::bodies $path] methods instance type
        foreach m $methods {
            lassign $m name kind text
            foreach v [::plans::unbound $text $kind $instance $type] {
                # These two are texts for others: their callers are asked.
                if {"$name $v" in {"ScopeSql thread" "TransferWhere now" "LiveSql account"}} continue
                lappend out "$name: \$$v"
            }
        }
    }
    set out
} -result {}

test store-plans-an-unbound-name-is-seen {a method that forgot a variable, and a proc that took the instance's, are seen; what they give a value is not} -body {
    set ask {[$db eval {SELECT body FROM t WHERE a=$account AND b=$jid AND c='$no'}]}
    list [::plans::unbound " {jid} {\n return $ask }" method {db account} {}] \
        [::plans::unbound " {ts} {\n return $ask }" method {db account} {}] \
        [::plans::unbound " {db jid} {\n return $ask }" proc {db account} {}] \
        [::plans::unbound " {} {\n foreach jid \$l { $ask } }" method {db account} {}] \
        [::plans::unbound " {} {\n \$db eval \"SELECT 1 WHERE b=\\\$jid\" }" method {db} {}]
} -result {{} jid account {} jid}

cleanupTests
