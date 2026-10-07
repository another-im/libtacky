# adhoc.tcl - `tacky::xmpp::component`'s XEP-0050 ad-hoc commands responder
# (README.md beside this file is the contract).
#
# A `<command/>` iq set names a registered node and runs it as a small
# conversation, one stage per round trip: no sessionid is a fresh run
# (`first 1`); a sessionid continues a session already open, bound to the
# requester's prepared bare JID, until a stage comes back completed or
# canceled. The host's CMD is called once per stage with a REQ dict and
# answers with a STAGE dict (mirroring lib/xmpp/client/modules/adhoc.tcl, the
# client half, which reads exactly this shape back); this file turns that
# into the `<command/>` reply (`<actions execute=DEFAULT>`, `<note type=..>`,
# the form through `::tacky::forms::offer`, never `serialize`, which is the
# client's submit writer), mints and times out session ids (tackycrypto
# random bytes, hex), enforces `-allow` and `-max-sessions`, and keeps
# nothing outside `::tacky::xmpp::component::State(H)`'s own `adhoc` key.
#
# `cancel` always reaches CMD, whatever the last stage allowed, and its
# answer's status is forced to `canceled` regardless of what CMD returns.
# A CMD may also answer later: {status deferred} now, `adhoc H resume TICKET
# STAGE` (or `adhoc H fail TICKET ..`) when it can, within -defer-timeout
# ("deferred stages" below).
#
# A session that falls silent for `-session-timeout` ms calls CMD with
# action `cancel` and `timeout 1` in REQ so it can clean up, and sends
# nothing. A CMD that throws is not caught here: the dispatcher's own error
# rule (component.tcl's Incoming) turns it into internal-server-error,
# exactly as any other handler's.
#
# Disco registration, through disco.tcl's AddIdentity/RemoveIdentity,
# AddFeature/RemoveFeature and SetItems (additive and removable, unlike the
# public ensemble's own `identity`/`feature`/`forget`): the commands node
# (http://jabber.org/protocol/commands) gets its identity
# (automation/command-list), its own feature and an items callback filtered
# by each command's `-allow`, and the component's root gets the commands
# feature, all once, the first time any command is registered, and removed
# once the last one is forgotten; each command's own node gets identity
# automation/command-node and features (its own `-features` plus the
# commands namespace and jabber:x:data), added when it is first registered
# and removed when it is forgotten. disco.tcl knows nothing of commands or
# sessions: to it this is just nodes with identities, features and items,
# like any the host registers by hand.

namespace eval ::tacky::xmpp::component::adhoc {
    namespace path ::tacky::xmpp::component
    variable NS_COMMANDS http://jabber.org/protocol/commands
    variable NS_DATA jabber:x:data
    variable ACTIONS {execute next prev complete cancel}
}

# -- the public ensemble: `tacky::xmpp::component adhoc H ...` ---------------------

proc ::tacky::xmpp::component::adhoc::Cmd {H args} {
    if {![llength $args]} { Arg "wrong # args: should be \"adhoc H command|forget|resume|fail ...\"" }
    set sub [lindex $args 0]
    set rest [lrange $args 1 end]
    switch -- $sub {
        command { tailcall Command $H {*}$rest }
        forget  { tailcall Forget $H {*}$rest }
        resume  { tailcall Resume $H {*}$rest }
        fail    { tailcall FailTicket $H {*}$rest }
        default { Arg "adhoc: unknown subcommand \"$sub\"" }
    }
}

proc ::tacky::xmpp::component::adhoc::Command {H node args} {
    if {$node eq ""} { Arg "adhoc command: NODE is required" }
    if {[llength $args] % 2} {
        Arg "wrong # args: should be \"adhoc command NODE -name NAME -command CMD ?-allow CMD? ?-features {VAR ..}?\""
    }
    array set opts {-name "" -command "" -allow "" -features {}}
    foreach {k v} $args {
        switch -- $k {
            -name     { set opts(-name) $v }
            -command  { set opts(-command) $v }
            -allow    { set opts(-allow) $v }
            -features { set opts(-features) $v }
            default   { Arg "adhoc command: unknown option $k" }
        }
    }
    if {$opts(-name) eq ""} { Arg "adhoc command: -name is required" }
    if {$opts(-command) eq ""} { Arg "adhoc command: -command is required" }
    variable NS_COMMANDS
    set old [GetCommand $H $node]
    set isNew [expr {$old eq ""}]
    set first [expr {$isNew && ![HasAnyCommand $H]}]
    SetCommand $H $node [dict create \
        name $opts(-name) cmd $opts(-command) allow $opts(-allow) features $opts(-features)]
    Register $H
    if {!$isNew} {
        # A command registered again: its node keeps its identity and the two
        # features every command has; its own -features are replaced.
        foreach f [DGet $old features {}] {
            if {$f ni [list $NS_COMMANDS jabber:x:data]} { disco::RemoveFeature $H $node $f }
        }
        foreach f $opts(-features) { disco::AddFeature $H $node $f }
    } else {
        if {$first} {
            disco::AddIdentity $H $NS_COMMANDS automation command-list
            disco::AddFeature $H $NS_COMMANDS $NS_COMMANDS
            disco::SetItems $H $NS_COMMANDS [list ::tacky::xmpp::component::adhoc::Items]
            disco::AddFeature $H "" $NS_COMMANDS
        }
        disco::AddIdentity $H $node automation command-node
        disco::AddFeature $H $node $NS_COMMANDS
        disco::AddFeature $H $node jabber:x:data
        foreach f $opts(-features) { disco::AddFeature $H $node $f }
    }
    return
}

proc ::tacky::xmpp::component::adhoc::Forget {H node} {
    variable NS_COMMANDS
    set reg [GetCommand $H $node]
    if {$reg eq ""} { return }
    ForgetCommand $H $node
    disco::RemoveIdentity $H $node automation command-node
    disco::RemoveFeature $H $node $NS_COMMANDS
    disco::RemoveFeature $H $node jabber:x:data
    foreach f [DGet $reg features {}] {
        if {$f ni [list $NS_COMMANDS jabber:x:data]} { disco::RemoveFeature $H $node $f }
    }
    if {![HasAnyCommand $H]} {
        disco::RemoveIdentity $H $NS_COMMANDS automation command-list
        disco::RemoveFeature $H $NS_COMMANDS $NS_COMMANDS
        disco::SetItems $H $NS_COMMANDS ""
        disco::RemoveFeature $H "" $NS_COMMANDS
    }
    return
}

# Whether any command is registered at all, before this one (decides
# whether the commands node and the root's feature need their first
# registration, or their last removal).
proc ::tacky::xmpp::component::adhoc::HasAnyCommand {H} {
    set a [Get $H adhoc]
    return [expr {[dict exists $a commands] && [dict size [dict get $a commands]] > 0}]
}

# disco#items of the commands node, filtered per requester (README 3.4:
# "disco#items on that node: one item per registered command the requester
# may run"); the items callback disco.tcl calls as {*}CMD H FROM NODE.
proc ::tacky::xmpp::component::adhoc::Items {H from node} {
    set a [Get $H adhoc]
    set out {}
    if {![dict exists $a commands]} { return $out }
    dict for {cnode reg} [dict get $a commands] {
        if {![Allowed $H $reg $from $cnode]} continue
        lappend out [dict create jid [component::Domain $H] name [DGet $reg name] node $cnode]
    }
    return $out
}

# Whether FROM (a prepared bare JID) may run the command REG at CNODE: its
# -allow, everyone without one. An -allow that throws, or answers anything
# but a boolean, denies (and is logged): one broken callback must not open
# a command, nor break the listing of the others.
proc ::tacky::xmpp::component::adhoc::Allowed {H reg from cnode} {
    set allow [DGet $reg allow]
    if {$allow eq ""} { return 1 }
    if {[catch {{*}$allow $H $from $cnode} ok] || ![string is boolean -strict $ok]} {
        component::Log $H warn "the -allow of command \"$cnode\" failed or answered no boolean: denied"
        return 0
    }
    return [expr {$ok ? 1 : 0}]
}

# Installs the iq route (idempotent; safe to call on every `command`).
proc ::tacky::xmpp::component::adhoc::Register {H} {
    variable NS_COMMANDS
    component::Route $H iq set $NS_COMMANDS [list ::tacky::xmpp::component::adhoc::Handler]
}

# -- the state dict: ::tacky::xmpp::component::State(H) adhoc --------------------
#
#   commands   node -> {name NAME cmd CMD allow ALLOWCMD features {VAR ..}}
#   sessions   sessionid -> {node N requester BARE from FULLJID timer TID
#                            actions {..} default ACTION state X cmd CMD}
#
# `cmd` is copied into a session at creation, so a session already open
# keeps running even if its node is later forgotten.

proc ::tacky::xmpp::component::adhoc::GetCommand {H node} {
    set a [Get $H adhoc]
    if {[dict exists $a commands $node]} { return [dict get $a commands $node] }
    return ""
}

proc ::tacky::xmpp::component::adhoc::SetCommand {H node reg} {
    set a [Get $H adhoc]
    dict set a commands $node $reg
    Set $H adhoc $a
}

proc ::tacky::xmpp::component::adhoc::ForgetCommand {H node} {
    set a [Get $H adhoc]
    if {[dict exists $a commands $node]} { dict unset a commands $node }
    Set $H adhoc $a
}

proc ::tacky::xmpp::component::adhoc::GetSession {H sid} {
    set a [Get $H adhoc]
    if {[dict exists $a sessions $sid]} { return [dict get $a sessions $sid] }
    return ""
}

proc ::tacky::xmpp::component::adhoc::SetSession {H sid rec} {
    set a [Get $H adhoc]
    dict set a sessions $sid $rec
    Set $H adhoc $a
}

proc ::tacky::xmpp::component::adhoc::DropSession {H sid} {
    set a [Get $H adhoc]
    if {[dict exists $a sessions $sid]} { dict unset a sessions $sid }
    Set $H adhoc $a
}

# Called by component.tcl's `status` (README: "adhoc::Count H -> live sessions").
proc ::tacky::xmpp::component::adhoc::Count {H} {
    set a [Get $H adhoc]
    if {[dict exists $a sessions]} { return [dict size [dict get $a sessions]] }
    return 0
}

# Called by component.tcl's `destroy`, before State(H) goes. Every session's
# timer is cancelled by component.tcl's own timer walk regardless
# (README: "their timers are cancelled by component.tcl anyway"); nothing
# here outlives State(H), which goes right after this returns.
proc ::tacky::xmpp::component::adhoc::Destroy {H} {
    return
}

# -- helpers -----------------------------------------------------------------------

proc ::tacky::xmpp::component::adhoc::NewSessionid {} {
    return [binary encode hex [tacky::crypto::random 16]]
}

proc ::tacky::xmpp::component::adhoc::BadSessionid {} {
    variable NS_COMMANDS
    return [j bad-sessionid -ns $NS_COMMANDS]
}

proc ::tacky::xmpp::component::adhoc::BadAction {} {
    variable NS_COMMANDS
    return [j bad-action -ns $NS_COMMANDS]
}

# One field of any dict, "" (or DEFAULT) when the key is absent.
proc ::tacky::xmpp::component::adhoc::DGet {d key {default ""}} {
    if {[dict exists $d $key]} { return [dict get $d $key] }
    return $default
}

# The submitted form (parse of the <command/>'s <x jabber:x:data>, "" when
# there is none) and its values as a {var {v ..} ...} map (forms::parse's
# field list, keyed by var, fields with no var left out).
proc ::tacky::xmpp::component::adhoc::ParseForm {cmdNode} {
    variable NS_DATA
    set formNode [xsearch $cmdNode x -ns $NS_DATA -get node]
    if {$formNode eq ""} { return [list "" {}] }
    set form [::tacky::forms::parse $formNode]
    set values {}
    foreach f [dict get $form fields] {
        if {[dict get $f var] ne ""} { dict set values [dict get $f var] [dict get $f value] }
    }
    return [list $form $values]
}

# A CMD that returns something unusable is a bug in the host, not a refusal:
# a plain Tcl error, so the dispatcher's generic rule answers
# internal-server-error (README: "The error rule").
proc ::tacky::xmpp::component::adhoc::CheckStage {stage} {
    if {[catch {dict size $stage}] || ![dict exists $stage status]} {
        error "adhoc: CMD must return a STAGE dict with a status"
    }
    if {[DGet $stage status] ni {executing completed canceled}} {
        error "adhoc: CMD returned an unknown status \"[DGet $stage status]\""
    }
    set actions [DGet $stage actions {}]
    if {[catch {llength $actions}]} { error "adhoc: CMD returned actions that are not a list" }
    foreach a $actions {
        if {$a ni {execute next prev complete}} {
            error "adhoc: CMD returned an unknown action \"$a\""
        }
    }
    set default [DGet $stage default ""]
    if {$default ne "" && $default ni $actions && !($default eq "execute" && ![llength $actions])} {
        error "adhoc: CMD's default action \"$default\" is not one of its actions"
    }
    foreach n [DGet $stage notes {}] {
        if {[catch {dict size $n}] || [DGet $n type info] ni {info warn error}} {
            error "adhoc: CMD returned a note that is not {type info|warn|error text T}"
        }
    }
    set form [DGet $stage form ""]
    if {$form ne "" && ([catch {dict size $form}] || ![dict exists $form fields])} {
        error "adhoc: CMD returned a form that is not a form dict"
    }
}

# From a STAGE while executing: {xmlActions xmlDefault validActions
# validDefault}. xmlActions/xmlDefault are what the wire gets (XEP-0050 3.4:
# no <actions/> at all when the stage names none, standing for a
# single-stage command whose only move is execute again; `execute` is never
# one of its own children). validActions/validDefault are what the module
# remembers to check the next incoming action against -- {execute} in that
# same case.
proc ::tacky::xmpp::component::adhoc::NormalizeActions {stage} {
    set raw [DGet $stage actions {}]
    if {![llength $raw]} {
        return [list {} "" {execute} execute]
    }
    set xmlActions [lsearch -all -inline -not -exact $raw execute]
    set xmlDefault [DGet $stage default ""]
    if {$xmlDefault eq "" && [llength $xmlActions]} { set xmlDefault [lindex $xmlActions 0] }
    set validDefault [DGet $stage default $xmlDefault]
    if {$validDefault eq ""} { set validDefault $xmlDefault }
    return [list $xmlActions $xmlDefault $raw $validDefault]
}

# The <command/> reply: node, sessionid and status always given; actions
# (already wire-shaped, "" default) is the <actions execute=DEFAULT> element,
# left out entirely when ACTIONS is empty; STAGE's notes and form (offered,
# never serialized: README "Forms go out through ::tacky::forms::offer").
proc ::tacky::xmpp::component::adhoc::SendStage {H request sid cnode status actions default stage} {
    variable NS_COMMANDS
    set notes [DGet $stage notes {}]
    set form [DGet $stage form ""]
    set payload [j command -ns $NS_COMMANDS -node $cnode -sessionid $sid -status $status {
        if {[llength $actions]} {
            j actions -execute $default {
                foreach a $actions { j $a }
            }
        }
        foreach n $notes {
            j note -type [DGet $n type info] -body [DGet $n text ""]
        }
        if {$form ne ""} { j #as-is [::tacky::forms::offer $form] }
    }]
    component::Reply $H $request $payload
}

# -session-timeout ms of silence: CMD cleans up (action cancel, timeout 1),
# nothing is sent (README 3.4 / the design's session-timeout rule). Runs
# inside component::After's Fire, which already logs a Tcl error from here.
proc ::tacky::xmpp::component::adhoc::SessionTimeout {H sid} {
    set sess [GetSession $H $sid]
    if {$sess eq ""} return
    DropSession $H $sid
    set req [dict create node [DGet $sess node] sessionid $sid action cancel \
        from [DGet $sess from] first 0 form "" values {} state [DGet $sess state] timeout 1]
    {*}[DGet $sess cmd] $H $req
    return
}

# -- deferred stages ------------------------------------------------------------------
#
# A CMD that cannot answer at once returns {status deferred}; REQ's `ticket`
# names the request, and the host answers it later with `adhoc H resume
# TICKET STAGE` (or `adhoc H fail TICKET CONDITION ..`). Until then the
# request is open: the dispatcher answers nothing for a handler that returns
# without answering. A ticket's record, in the adhoc dict's `tickets`:
#
#   {request NODE sid S cnode N cmd CMD bare B from F fresh 0|1 timer T}
#
# A continuing session with a ticket open is `busy` (its record's `busy`
# key): its -session-timeout is suspended, every action but cancel on it is
# bad-request, and cancel answers the open request canceled before its own.
# A ticket not resumed within -defer-timeout answers remote-server-timeout;
# a continuing session is back at its last stage, a fresh run made none.

proc ::tacky::xmpp::component::adhoc::GetTicket {H ticket} {
    set a [Get $H adhoc]
    if {[dict exists $a tickets $ticket]} { return [dict get $a tickets $ticket] }
    return ""
}

proc ::tacky::xmpp::component::adhoc::TakeTicket {H ticket} {
    set a [Get $H adhoc]
    if {![dict exists $a tickets $ticket]} { return "" }
    set rec [dict get $a tickets $ticket]
    dict unset a tickets $ticket
    Set $H adhoc $a
    component::Cancel $H [dict get $rec timer]
    return $rec
}

proc ::tacky::xmpp::component::adhoc::Defer {H ticket request sid cnode cmd bare from fresh} {
    set timer [component::After $H [component::Opt $H defer_timeout] \
        [list ::tacky::xmpp::component::adhoc::DeferTimeout $H $ticket]]
    set a [Get $H adhoc]
    dict set a tickets $ticket [dict create request $request sid $sid cnode $cnode cmd $cmd \
        bare $bare from $from fresh $fresh timer $timer]
    Set $H adhoc $a
    if {!$fresh} {
        set sess [GetSession $H $sid]
        component::Cancel $H [DGet $sess timer]
        dict set sess timer ""
        dict set sess busy $ticket
        SetSession $H $sid $sess
    }
}

# A continuing session whose ticket is gone without a new stage: back at its
# last stage, with its -session-timeout running again.
proc ::tacky::xmpp::component::adhoc::Unbusy {H sid} {
    set sess [GetSession $H $sid]
    if {$sess eq ""} return
    dict set sess busy ""
    dict set sess timer [component::After $H [component::Opt $H session_timeout] \
        [list ::tacky::xmpp::component::adhoc::SessionTimeout $H $sid]]
    SetSession $H $sid $sess
}

proc ::tacky::xmpp::component::adhoc::DeferTimeout {H ticket} {
    set rec [TakeTicket $H $ticket]
    if {$rec eq ""} return
    component::Log $H warn "ad-hoc command [dict get $rec cnode]: a deferred stage was not\
        resumed in [component::Opt $H defer_timeout] ms: answered remote-server-timeout"
    component::Error $H [dict get $rec request] remote-server-timeout
    if {![dict get $rec fresh]} { Unbusy $H [dict get $rec sid] }
}

# `adhoc H resume TICKET STAGE` -> 1, or 0 for a ticket that is unknown,
# answered, cancelled or timed out (nothing is sent then). A STAGE the wire
# cannot carry answers the open request internal-server-error and is a Tcl
# error here, the host's bug, as it would have been from CMD.
proc ::tacky::xmpp::component::adhoc::Resume {H args} {
    if {[llength $args] != 2} { Arg "wrong # args: should be \"adhoc H resume TICKET STAGE\"" }
    lassign $args ticket stage
    set rec [TakeTicket $H $ticket]
    if {$rec eq ""} { return 0 }
    dict with rec {}
    if {[catch {
        if {[DGet $stage status] eq "deferred"} { error "adhoc: a resumed STAGE cannot be deferred again" }
        CheckStage $stage
    } err]} {
        component::Error $H $request internal-server-error
        if {!$fresh} { Unbusy $H $sid }
        error $err
    }
    Apply $H $request $sid $cnode $cmd $bare $from $stage ""
    return 1
}

# `adhoc H fail TICKET CONDITION ?-type T? ?-text T? ?-app NODE?` -> 1 | 0: the
# open request answered with that iq error, as `fail` from CMD would have; a
# continuing session stays at its last stage.
proc ::tacky::xmpp::component::adhoc::FailTicket {H args} {
    if {[llength $args] < 2} {
        Arg "wrong # args: should be \"adhoc H fail TICKET CONDITION ?-type T? ?-text T? ?-app NODE?\""
    }
    set rest [lassign $args ticket cond]
    set rec [GetTicket $H $ticket]
    if {$rec eq ""} { return 0 }
    # Checked before the ticket is spent: a bad condition is the host's error
    # and leaves the request open for a correct call.
    component::Error $H [dict get $rec request] $cond {*}$rest
    TakeTicket $H $ticket
    if {![dict get $rec fresh]} { Unbusy $H [dict get $rec sid] }
    return 1
}

# A STAGE (checked) applied: the session opened, moved on or closed, its
# timer restarted, the <command/> reply sent. OLDTIMER is the continuing
# session's timer to cancel ("" for none).
proc ::tacky::xmpp::component::adhoc::Apply {H request sid cnode cmd bare from stage oldTimer} {
    set status [DGet $stage status]
    if {$oldTimer ne ""} { component::Cancel $H $oldTimer }
    if {$status eq "executing"} {
        lassign [NormalizeActions $stage] xmlActions xmlDefault validActions validDefault
        set timer [component::After $H [component::Opt $H session_timeout] \
            [list ::tacky::xmpp::component::adhoc::SessionTimeout $H $sid]]
        SetSession $H $sid [dict create node $cnode requester $bare from $from timer $timer \
            actions $validActions default $validDefault state [DGet $stage state ""] cmd $cmd busy ""]
    } else {
        set xmlActions {}
        set xmlDefault ""
        DropSession $H $sid
    }
    SendStage $H $request $sid $cnode $status $xmlActions $xmlDefault $stage
}

# -- the responder -------------------------------------------------------------------

proc ::tacky::xmpp::component::adhoc::Handler {H node} {
    variable NS_COMMANDS
    variable ACTIONS

    set from [component::Attr $node from]
    set bare [component::Bare $from]
    set cmdNode [xsearch $node command -ns $NS_COMMANDS -get node]
    if {$cmdNode eq ""} { component::Fail bad-request }

    set cnode [xsearch $cmdNode -get @node]
    set sessionid [xsearch $cmdNode -get @sessionid]
    set action [xsearch $cmdNode -get @action]
    if {$action eq ""} { set action execute }
    if {$action ni $ACTIONS} { component::Fail bad-request -app [BadAction] }

    lassign [ParseForm $cmdNode] form values

    if {$sessionid eq ""} {
        # A fresh run: no session to reference yet, so the command's own
        # registration (and -allow) is what gates it.
        set reg [GetCommand $H $cnode]
        if {$reg eq ""} { component::Fail item-not-found }
        if {![Allowed $H $reg $bare $cnode]} { component::Fail forbidden }
        if {$action ni {execute cancel}} { component::Fail bad-request -app [BadAction] }

        set sid [NewSessionid]
        set cmd [DGet $reg cmd]

        if {$action eq "cancel"} {
            set req [dict create node $cnode sessionid "" action cancel from $from \
                first 1 form $form values $values state ""]
            set stage [{*}$cmd $H $req]
            if {![Exists $H]} return
            CheckStage $stage
            SendStage $H $node $sid $cnode canceled {} "" $stage
            return
        }

        set max [component::Opt $H max_sessions]
        if {[Count $H] >= $max} { component::Fail resource-constraint }

        set ticket [NewSessionid]
        set req [dict create node $cnode sessionid "" action execute from $from \
            first 1 form $form values $values state "" ticket $ticket]
        set stage [{*}$cmd $H $req]
        if {![Exists $H]} return
        if {[DGet $stage status] eq "deferred"} {
            Defer $H $ticket $node $sid $cnode $cmd $bare $from 1
            return
        }
        CheckStage $stage
        Apply $H $node $sid $cnode $cmd $bare $from $stage ""
        return
    }

    # Continuing: the sessionid must name a live session of this requester
    # on this node (README 3.4 / XEP-0050 4.4: else bad-request <bad-sessionid/>).
    set sess [GetSession $H $sessionid]
    if {$sess eq "" || [DGet $sess node] ne $cnode || [DGet $sess requester] ne $bare} {
        component::Fail bad-request -app [BadSessionid]
    }
    set cmd [DGet $sess cmd]
    set sid $sessionid

    set busy [DGet $sess busy ""]
    if {$action eq "cancel"} {
        if {$busy ne ""} {
            # The open request is answered canceled first; a later resume of
            # its ticket finds nothing and sends nothing.
            set rec [TakeTicket $H $busy]
            if {$rec ne ""} {
                SendStage $H [dict get $rec request] $sid $cnode canceled {} "" {}
            }
        }
        component::Cancel $H [DGet $sess timer]
        DropSession $H $sid
        set req [dict create node $cnode sessionid $sid action cancel from $from \
            first 0 form $form values $values state [DGet $sess state]]
        set stage [{*}$cmd $H $req]
        if {![Exists $H]} return
        CheckStage $stage
        SendStage $H $node $sid $cnode canceled {} "" $stage
        return
    }

    if {$busy ne ""} {
        component::Fail bad-request -text "this session's last request is still being answered"
    }

    # XEP-0050 3.4: `execute` is the default action, which <actions
    # execute=DEFAULT/> named; CMD hears the action it stands for.
    if {$action eq "execute" && "execute" ni [DGet $sess actions]} {
        set action [DGet $sess default]
    }

    # Every other action must be one the last stage actually offered
    # (XEP-0050 4.4: else bad-request <bad-action/>); {execute} stands for a
    # stage that named none (NormalizeActions).
    if {$action ni [DGet $sess actions]} { component::Fail bad-request -app [BadAction] }

    set ticket [NewSessionid]
    set req [dict create node $cnode sessionid $sid action $action from $from \
        first 0 form $form values $values state [DGet $sess state] ticket $ticket]
    set stage [{*}$cmd $H $req]
    if {![Exists $H]} return
    if {[DGet $stage status] eq "deferred"} {
        if {[GetSession $H $sid] eq ""} { component::Error $H $node item-not-found; return }
        Defer $H $ticket $node $sid $cnode $cmd $bare $from 0
        return
    }
    CheckStage $stage
    Apply $H $node $sid $cnode $cmd $bare $from $stage [DGet $sess timer]
}
