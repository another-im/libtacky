#!/usr/bin/env wish9.0
#
# tacky-tk -- the reference client: Tacky in a Tk window, as small as a
# working chat client can be.
#
# It is here to be read. Every client built on libtacky (a Qt desktop, a
# web page, a Swift app) talks to the same library through the same
# frames; this one does it in Tacky's own language, in one file, so the
# shape of a host is plain: boot the library, listen for events, call
# methods, draw what comes back. It shows accounts, the chat list and a
# conversation, and sends text. Nothing else -- no calls, files, rooms,
# OMEMO or settings -- and each of those is a method away in the same
# style (schema/tacky.schema.json in the superproject names them all).
#
# Run it from a checkout of libtacky whose `make` has been done, so
# _build/ext/ holds the extensions a machine's own Tcl 9 loads:
#
#     wish9.0 examples/tacky-tk/tacky-tk.tcl              a profile of its own
#     wish9.0 examples/tacky-tk/tacky-tk.tcl -transient   nothing written to disk
#
# How Tacky is driven, the four verbs used below:
#
#     tacky <module> <method> -key value ...             a notify: no answer
#     tacky <module> <method> ... -command CMD           a request: CMD gets the answer
#     tacky listen ?-tag T? <module> <Event> ?-key v? CMD   CMD gets each event's args
#     tacky observe ...                                  listen, and the current value at once
#
# An event's arguments come as one `-key value` list, so `dict get $ev -acc`
# reads them. A request's answer is what the schema says: a list, a dict or
# a word. `unlisten T` drops every listener and pending answer tagged T.

# ---------------------------------------------------------------------------
# Boot: where the library is, then the library itself.

set root [file normalize [file join [file dirname [info script]] .. ..]]
lappend auto_path [file join $root tacky]
lappend auto_path [file join $root tests driver]
lappend auto_path {*}[glob -nocomplain -type d [file join $root _build ext *]]

package require Tk
package require tacky::driver

# `-transient` keeps every store in RAM. Anything else is an error: the
# point of a reference client is that its surface is small and exact.
set transient [expr {"-transient" in $argv}]
foreach arg $argv {
    if {$arg ne "-transient"} {
        puts stderr "usage: tacky-tk.tcl ?-transient?"
        exit 2
    }
}

# The library, in this interpreter. `-app-name` gives this client a profile
# of its own under ~/.config/tacky/tacky-tk (and the data and cache roots
# beside it), so it never shares an account list with another product.
# A media backend must be named: `auto` takes whichever native one the build
# carries (webrtc beside the executable, or datachannel's extensions). This
# client draws no calls, so a build with neither runs on `remote`, which
# needs nothing native, rather than not starting.
set tk_boot [list -transient $transient -app-name tacky-tk \
    -client-name "Tacky (Tk)" -client-form pc]
if {[catch {tacky_init {*}$tk_boot -media-backend auto}]} {
    tacky_init {*}$tk_boot -media-backend remote
}
unset tk_boot

# ---------------------------------------------------------------------------
# Small helpers over the shapes Tacky answers with.

# The words of a message row: a text's body, a picture's caption, or a note
# for what this client does not draw.
proc message_text {msg} {
    if {[dict getdef $msg retracted 0]} {
        return "(message deleted)"
    }
    if {![dict exists $msg content]} {
        return ""
    }
    set content [dict get $msg content]
    switch -- [dict get $content type] {
        text  { return [dict get $content body] }
        media { return "(attachment) [dict getdef $content caption {}]" }
        call  { return "(call)" }
    }
    return ""
}

# A stamp is microseconds; the clock wants seconds.
proc when {timestamp_us} {
    clock format [expr {$timestamp_us / 1000000}] -format {%Y-%m-%d %H:%M}
}

# Who wrote a row: "me", a room-mate's nick, or the contact's bare JID.
proc who {msg} {
    if {[dict getdef $msg is_outgoing 0]} {
        return "me"
    }
    set from [dict getdef $msg from_jid ""]
    if {[string first / $from] >= 0} {
        return [string range $from [expr {[string first / $from] + 1}] end]
    }
    return $from
}

# ---------------------------------------------------------------------------
# The window: accounts on top, chats on the left, the conversation on the
# right, a status line at the bottom.

wm title . "Tacky (Tk)"
wm geometry . 900x600

ttk::frame .top -padding 4
ttk::label .top.label -text "Account:"
ttk::combobox .top.account -state readonly -width 32
ttk::label .top.state -text "" -width 16
ttk::button .top.add -text "Add account…" -command accounts::AddDialog
ttk::button .top.chat -text "New chat…" -command chats::NewDialog
pack .top.label .top.account .top.state -side left -padx 2
pack .top.chat .top.add -side right -padx 2

ttk::panedwindow .body -orient horizontal
ttk::treeview .body.chats -columns {name preview} -show {} -selectmode browse
.body.chats column name -width 200 -stretch 0
.body.chats column preview -width 60
ttk::frame .body.conv
text .body.conv.log -wrap word -state disabled -font TkTextFont
ttk::entry .body.conv.entry
pack .body.conv.entry -side bottom -fill x -pady {4 0}
pack .body.conv.log -side top -fill both -expand 1
.body add .body.chats -weight 1
.body add .body.conv -weight 3

ttk::label .status -text "" -anchor w -padding {4 2}

pack .top -side top -fill x
pack .status -side bottom -fill x
pack .body -side top -fill both -expand 1 -padx 4 -pady 4

# Styling of the conversation: who, when, and the sent/failed mark.
.body.conv.log tag configure meta -foreground gray40
.body.conv.log tag configure me -foreground {dark blue}

bind .top.account <<ComboboxSelected>> {accounts::Select [.top.account get]}
bind .body.chats <<TreeviewSelect>> {conversation::Open [.body.chats selection]}
bind .body.conv.entry <Return> {conversation::Send}

proc status {text} {
    .status configure -text $text
}

# ---------------------------------------------------------------------------
# Accounts: the ones Tacky knows, adding one, and the connection state of
# the one selected.

namespace eval accounts {
    variable current ""   ;# the account (bare JID) the window is showing

    # At start: whatever accounts the profile holds. `account list` answers
    # their bare JIDs; the first one is selected for the user.
    proc Load {} {
        tacky account list -tag accounts -command accounts::Loaded
    }

    proc Loaded {jids} {
        .top.account configure -values $jids
        if {[llength $jids] > 0 && [.top.account get] eq ""} {
            .top.account set [lindex $jids 0]
            Select [lindex $jids 0]
        }
        if {[llength $jids] == 0} {
            status "No account yet: add one."
        }
    }

    # Showing an account: its connection state (observe answers the current
    # one at once, then each change), and its chats. The listeners of the
    # account shown before are dropped by their tag.
    proc Select {acc} {
        variable current
        if {$acc eq $current} return
        tacky unlisten selected
        set current $acc
        tacky observe -tag selected conn <State> -acc $acc accounts::State
        tacky listen -tag selected conn <AuthError> -acc $acc accounts::AuthError
        chats::Load $acc
        conversation::Close
    }

    proc State {ev} {
        set state [dict get $ev -state]
        if {$state eq "waiting"} {
            set state "waiting ([expr {[dict getdef $ev -retry_in 0] / 1000}] s)"
        }
        .top.state configure -text $state
    }

    proc AuthError {ev} {
        status "Sign-in refused: [dict getdef $ev -message {}]"
    }

    # A JID and a password. `account add` stores them, `account enable`
    # connects; `account <Added>` is not waited for, the list is asked again.
    proc AddDialog {} {
        set w .addaccount
        catch {destroy $w}
        toplevel $w
        wm title $w "Add account"
        wm transient $w .
        ttk::label $w.jl -text "JID:"
        ttk::entry $w.jid -width 32
        ttk::label $w.pl -text "Password:"
        ttk::entry $w.password -width 32 -show *
        ttk::button $w.ok -text "Add" -command [list accounts::Add $w]
        grid $w.jl $w.jid -sticky w -padx 4 -pady 2
        grid $w.pl $w.password -sticky w -padx 4 -pady 2
        grid $w.ok -column 1 -sticky e -padx 4 -pady 4
        bind $w.password <Return> [list accounts::Add $w]
        focus $w.jid
    }

    proc Add {w} {
        set jid [string trim [$w.jid get]]
        set password [$w.password get]
        if {$jid eq "" || [string first @ $jid] < 0} {
            status "A JID looks like user@domain."
            return
        }
        destroy $w
        tacky account add -acc $jid -password $password
        tacky account enable -acc $jid
        .top.account set $jid
        Select $jid
        Load
    }
}

# ---------------------------------------------------------------------------
# The chat list: one row per contact, room or chat with history, newest
# activity first. `chatlist get` answers every row; then <Item> replaces a
# row, <Remove> drops one, and <Changed> says to read the list again.

namespace eval chats {
    variable rows      ;# chat JID -> the row dict, as Tacky answered it
    array set rows {}

    proc Load {acc} {
        variable rows
        array unset rows
        tacky listen -tag selected chatlist <Item> -acc $acc chats::Item
        tacky listen -tag selected chatlist <Remove> -acc $acc chats::Remove
        tacky listen -tag selected chatlist <Changed> -acc $acc [list chats::Load $acc]
        tacky chatlist get -acc $acc -tag selected -command chats::Loaded
    }

    proc Loaded {entries} {
        variable rows
        array unset rows
        foreach entry $entries {
            set rows([dict get $entry jid]) $entry
        }
        Redraw
    }

    proc Item {ev} {
        variable rows
        set rows([dict get $ev -jid]) [dict get $ev -item]
        Redraw
    }

    proc Remove {ev} {
        variable rows
        unset -nocomplain rows([dict get $ev -jid])
        Redraw
    }

    # Every row again, sorted by its newest message: the treeview's item id
    # is the chat's JID, which is what a selection then hands to the
    # conversation. The selection survives a redraw.
    proc Redraw {} {
        variable rows
        set selected [.body.chats selection]
        .body.chats delete [.body.chats children {}]
        set order [lsort -integer -decreasing -index 1 [lmap jid [array names rows] {
            list $jid [dict getdef $rows($jid) last_activity 0]
        }]]
        foreach pair $order {
            set jid [lindex $pair 0]
            set row $rows($jid)
            set name [dict getdef $row name ""]
            if {$name eq ""} { set name $jid }
            set unread [dict getdef $row unread 0]
            if {$unread > 0} { append name " ($unread)" }
            set preview ""
            if {[dict exists $row last_message]} {
                set preview [message_text [dict get $row last_message]]
            }
            .body.chats insert {} end -id $jid -values [list $name $preview]
        }
        if {$selected ne "" && [.body.chats exists $selected]} {
            .body.chats selection set $selected
        }
    }

    # Starting a chat with someone new is a roster add: Tacky asks for their
    # presence and the chat list gains the row (an <Item> event).
    proc NewDialog {} {
        if {$::accounts::current eq ""} {
            status "Add an account first."
            return
        }
        set w .newchat
        catch {destroy $w}
        toplevel $w
        wm title $w "New chat"
        wm transient $w .
        ttk::label $w.jl -text "Contact's JID:"
        ttk::entry $w.jid -width 32
        ttk::button $w.ok -text "Start" -command [list chats::New $w]
        grid $w.jl $w.jid -sticky w -padx 4 -pady 2
        grid $w.ok -column 1 -sticky e -padx 4 -pady 4
        bind $w.jid <Return> [list chats::New $w]
        focus $w.jid
    }

    proc New {w} {
        set jid [string trim [$w.jid get]]
        if {$jid eq "" || [string first @ $jid] < 0} {
            status "A JID looks like user@domain."
            return
        }
        destroy $w
        tacky roster add -acc $::accounts::current -jid $jid
        conversation::Open $jid
    }
}

# ---------------------------------------------------------------------------
# The conversation: the newest page of a chat's history, then each message
# as it arrives, and the entry that sends one.

namespace eval conversation {
    variable chat ""    ;# the chat JID shown, "" for none
    variable acc ""     ;# the account it belongs to

    proc Open {jid} {
        variable chat
        variable acc
        if {$jid eq "" || $jid eq $chat} return
        tacky unlisten conversation
        set chat $jid
        set acc $::accounts::current
        Clear
        # Live events for this chat only: the filters `-acc` and `-jid` on
        # the listener are matched against the event's arguments.
        tacky listen -tag conversation message <New> -acc $acc -jid $jid conversation::New
        tacky listen -tag conversation message <Status> -acc $acc -jid $jid conversation::Status
        # The last fifty rows, oldest first once sorted; a real client pages
        # older ones with `-before` the oldest stamp it has.
        tacky message history -acc $acc -chat $jid -limit 50 \
            -tag conversation -command conversation::Loaded
        focus .body.conv.entry
    }

    proc Close {} {
        variable chat
        tacky unlisten conversation
        set chat ""
        Clear
    }

    proc Clear {} {
        variable newest
        set newest {0 ""}
        .body.conv.log configure -state normal
        .body.conv.log delete 1.0 end
        .body.conv.log configure -state disabled
    }

    proc Loaded {messages} {
        foreach msg [lsort -integer -index 1 [lmap m $messages {
            list $m [dict get $m timestamp]
        }]] {
            Append [lindex $msg 0]
            Newest [lindex $msg 0]
        }
        MarkRead
    }

    # A message stored for this chat: ours echoed back as well as theirs.
    proc New {ev} {
        Append [dict get $ev -message]
        Newest [dict get $ev -message]
        MarkRead
    }

    # The newest row shown, by its stamp: its id is what MarkRead names.
    variable newest {0 ""}
    proc Newest {m} {
        variable newest
        set ts [dict get $m timestamp]
        if {$ts > [lindex $newest 0]} { set newest [list $ts [dict get $m id]] }
    }

    # A send moved on: `sent`, `delivered`, or failed with a reason. The row
    # is found by its stamp, which is the key of a message within a chat.
    proc Status {ev} {
        set stamp [dict get $ev -timestamp]
        set mark [Mark [dict getdef $ev -server_status ""] [dict getdef $ev -fail_reason ""]]
        set range [.body.conv.log tag ranges mark$stamp]
        if {$range eq ""} return
        .body.conv.log configure -state normal
        .body.conv.log delete {*}$range
        .body.conv.log insert [lindex $range 0] $mark [list meta mark$stamp]
        .body.conv.log configure -state disabled
    }

    proc Mark {server_status fail_reason} {
        if {$fail_reason ne ""} { return " ✗ $fail_reason" }
        switch -- $server_status {
            sent      { return " ✓" }
            delivered { return " ✓✓" }
        }
        return ""
    }

    proc Append {msg} {
        set stamp [dict get $msg timestamp]
        set mine [dict getdef $msg is_outgoing 0]
        set log .body.conv.log
        $log configure -state normal
        $log insert end "[when $stamp] " meta
        $log insert end "[who $msg]: " [expr {$mine ? "me" : "meta"}]
        $log insert end [message_text $msg]
        if {$mine} {
            $log insert end [Mark [dict getdef $msg server_status ""] [dict getdef $msg fail_reason ""]] \
                [list meta mark$stamp]
        }
        $log insert end "\n"
        $log configure -state disabled
        $log see end
    }

    # Our read watermark follows the newest row, so the unread count in the
    # chat list (and on our other devices) goes down. A row is named by its
    # id (Message.id). A call without `-command`: in this interpreter a
    # method answers in place, the short form for a fire-and-forget call.
    # (`-command` is the form that also works when Tacky runs in a thread
    # or a child process.)
    proc MarkRead {} {
        variable chat
        variable acc
        variable newest
        if {$chat eq ""} return
        set id [lindex $newest 1]
        if {$id eq ""} return
        tacky message mark_own_read -acc $acc -chat $chat -id $id
    }

    # `message send` stores the row first (a <New> for this chat draws it)
    # and confirms it later (a <Status> moves its mark).
    proc Send {} {
        variable chat
        variable acc
        set body [string trim [.body.conv.entry get]]
        if {$chat eq "" || $body eq ""} return
        tacky message send -acc $acc -chat $chat -body $body
        .body.conv.entry delete 0 end
    }
}

# ---------------------------------------------------------------------------
# Errors: a method that failed after answering nothing says so here; a
# background error goes to backend's log, whose reporter `tacky_init` installed.

tacky listen error <MethodError> {apply {{ev} {
    status "[dict get $ev -module] [dict get $ev -method]: [dict get $ev -message]"
}}}

# A store the user encrypted needs a passphrase this client does not ask
# for; say so rather than fail on every method.
tacky storage status -command {apply {{state} {
    if {$state eq "locked"} {
        status "The store is encrypted; this client cannot unlock it."
    } else {
        accounts::Load
    }
}}}

# Leaving: the library closes its sessions and stores on destroy.
wm protocol . WM_DELETE_WINDOW {
    catch {tacky destroy}
    exit
}
