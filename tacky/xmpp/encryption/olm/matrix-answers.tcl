# matrix-answers.tcl - what the module `matrix` answers when the core asks
# (client/ask.tcl): the questions it enrols for, and the answers that are no
# method of the module as it is. Methods of tacky_matrix, added to it here.

# Its constructor's: the module answers from now on. Its destructor forgets.
tacky::type::method tacky_matrix Enrol {} {
    foreach {question method} {
        writes        Routes
        holds         AskHolds
        stamps        AskStamps
        sealsNow      AskSealsNow
        sealedWith    AskSealedWith
        sealedEdit    sealedEdit
        opens         Sealed
        opened        AskOpened
        openedIn      decryptRoom
        untrusted     AskUntrusted
        takesArchived AskTakesArchived
        thumbs        TakeThumbs
        bindsDevices  AskBindsDevices
        boundDevice   BoundMegolm
        rowFields     AskRowFields
        fileSource    AskFileSource
    } {
        $options(-client) ask answer $question matrix [list $self $method]
    }
    $options(-client) bus subscribe $self installation:<Setting> [list $self OnInstallationSetting]
}
tacky::type::method tacky_matrix OnInstallationSetting {args} {
    $self OnSetting [dict get $args -key] [dict get $args -value]
}

# The chat is ours while Megolm is on here: a gateway's, or one between XMPP
# accounts whose Megolm is on (megolm/0).
tacky::type::method tacky_matrix AskHolds {chat} {
    expr {![catch {$self Enabled} e] && $e
        && ([$self bridge claims $chat] ne "0" || (![catch {$self IsMegolm $chat} g] && $g))}
}
tacky::type::method tacky_matrix AskStamps {enc} { expr {$enc eq "matrix"} }
tacky::type::method tacky_matrix AskSealsNow {enc} { expr {$enc eq "matrix" && [$self Enabled]} }
tacky::type::method tacky_matrix AskSealedWith {enc bare} { expr {$enc eq "matrix" && [$self KeptSealed $bare]} }
tacky::type::method tacky_matrix AskBindsDevices {bare} { expr {[$self MayBind $bare] ne "0"} }
tacky::type::method tacky_matrix AskOpened {ts node} { $self decryptForwarded $node $ts }
tacky::type::method tacky_matrix AskUntrusted {kind from fp} {
    if {$kind eq "device"} { $self senderUntrusted $from $fp }
}
tacky::type::method tacky_matrix AskTakesArchived {kind node args} {
    expr {$kind eq "to-device" && [$self TakesArchived $node]}
}
# Whether each chat of ours is encrypted and its members' devices' trust in a
# word (entryOf). Of many, a contact's is looked at only where we hold one.
tacky::type::method tacky_matrix AskRowFields {chats online} {
    if {![$self Enabled]} { return [$self SealedRowFields $chats] }
    set many [expr {[llength $chats] > 1}]
    set held [if {$many} {$self Holds}]
    set out {}
    foreach chat $chats {
        if {$many && [string first / $chat] < 0 && ![string match {*\?join} $chat]} {
            set key [jid norm $chat]
            if {![dict exists $held $key] && ![dict exists $held [jid domain $key]]} continue
        }
        if {[catch {$self EntryNow $chat} entry] || $entry eq ""} continue
        lappend out $chat [dict create matrix $entry]
    }
    return $out
}
# The same with Megolm off: the gateway's chats known to be encrypted alone,
# where nothing can be written.
tacky::type::method tacky_matrix SealedRowFields {chats} {
    set sealed [$self GatewaySealed]
    if {![dict size $sealed]} { return {} }
    set out {}
    foreach chat $chats {
        if {[catch {Bare $chat} b] || ![dict exists $sealed $b]} continue
        lappend out $chat [dict create matrix [dict create encrypted 1 trust none gateway 1]]
    }
    return $out
}
# What entryOf answers, with us known to be on.
tacky::type::method tacky_matrix EntryNow {chat} {
    set claimed [$self bridge claims $chat]
    if {$claimed eq "wait" || ($claimed eq "0" && ![$self IsNative $chat])} { return "" }
    set room [$self RoomOf $chat]
    set r [if {$room ne ""} {$self Get room/$room}]
    set enc [$self ShownSealed $chat $r]
    dict create encrypted $enc trust [if {$enc && $r ne ""} {$self ChatTrust $room} else {string cat none}] gateway $claimed
}
# What makes a 1:1 chat a Matrix one, for a list asking of every chat
# (chatlist.tcl Facts): the gateways' domains and the bare JIDs of the
# rooms known, each -> 1. A chat whose domain and JID are neither has no
# `entryOf` and is not `Callable`.
tacky::type::method tacky_matrix Holds {} {
    if {![$self Enabled]} { return {} }
    set out {}
    foreach j [$self RoomJids] { dict set out $j 1 }
    foreach d [$self bridge domains] { dict set out $d 1 }
    return $out
}

# A file of ours (mxc://, megolm+https://): the handle the module `file` asks
# where it is, opens it with and has it judged by (files/downloads.tcl
# OnSource says what an answer holds).
tacky::type::method tacky_matrix AskFileSource {url} {
    if {[is_mxc_url $url]} { list $self OwnFile $url }
}
tacky::type::method tacky_matrix OwnFile {url verb args} {
    switch -- $verb {
        refusesAuto {
            # Only a Matrix chat's sender has files fetched through the
            # account's gateway by themselves: a url in any other chat would
            # have it fetch from a homeserver the sender chose. megolm/0's
            # https form names the sender's own upload host, which `file`
            # judges as it does any share's.
            if {![is_megolm_https_url $url] && ![$self IsMatrix [lindex $args 0]]} { return autofetch-blocked }
        }
        source { $self FetchFile $url [list $self OwnFileAt [lindex $args 0]] }
        open {
            lassign $args part answer
            $self OpenFile $part [dict get $answer key] [dict get $answer iv] [dict get $answer sha256]
        }
        isPlain { mxc_plain $url [lindex $args 0] }
    }
}
tacky::type::method tacky_matrix OwnFileAt {cmd verdict answer} {
    if {$verdict eq "ok"} {
        set keyed [expr {[dict get $answer key] ne ""}]
        set answer [dict merge $answer [dict create opens $keyed sealed $keyed asis [expr {!$keyed}]]]
    }
    {*}$cmd $verdict $answer
}
