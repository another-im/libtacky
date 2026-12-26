# tacky_adhoc - XEP-0050 Ad-Hoc Commands, both halves, for any entity (a
# client's tacky_client, a component's entity): running another entity's
# commands, and offering commands of its own.
#
# -- running a service's commands (the client half) -----------------------------
#
# A service that has something to be done to it -- a gateway's "Link an
# account", "Unregister" -- lists its commands in
# disco#items under the commands node and runs each one as a small
# conversation: execute, a form comes back, the answers go up with the
# session id, until the status is completed. Every stage is handed to the
# caller as one dict, so a front end draws whatever form arrived (the same
# DataForm the registration uses) and presses whichever action the stage
# allows. Inline XEP-0231 images the form points at (a gateway's QR code)
# are decoded and returned under `media`, keyed by field var.
#
#   tacky adhoc list -acc $acc -jid $service -command $cb ?-onerror $ecb?
#       {{node N name X jid J} ...}
#       `jid` is the item's own JID (XEP-0030 4.3 lets a service list
#       commands on another entity), the service's when the item names none;
#       execute is sent there.
#   tacky adhoc execute -acc $acc -jid $service -node $node \
#         ?-sessionid $sid? ?-action execute|next|prev|complete|cancel? \
#         ?-values {var value ...}? ?-form $formDict? -command $cb ?-onerror $ecb?
#       One stage: {status executing|completed|canceled sessionid S node N
#                   actions {next complete ...} default next
#                   form <form dict or "">  notes {{type info text ...} ...}
#                   media {var {type image/png data <base64>} ...}}
#       `actions` is never empty while executing: a stage without <actions>
#       is {execute} with default execute (XEP-0050 3.4, a single-stage
#       command); <actions> without an execute attribute defaults to next.
#       With -form, the filled form is checked first (forms::validate): a
#       required field left empty reaches -onerror and nothing is sent.
#       Media is only bytes that hash to their cid, strictly base64 and at
#       most MEDIA_MAX (1 MiB; ::tacky::bob::check); any other <data/> is
#       dropped. `cancel` and `prev` carry no form (3.2: prev goes back to
#       the previous stage's form, the current one's answers are dropped).
#       A note is {type text}; `body` repeats `text` for the hosts that
#       read the old key. A refusal (of `list` too) reaches -onerror as text, the
#       service's or ours when it sent none, with the stanza condition in
#       parentheses after it: "Node not found (item-not-found)" (always,
#       since 1.5.0; before, only without a text of the service's). A
#       XEP-0050 condition (bad-sessionid, session-expired, bad-action,
#       bad-locale, bad-payload, malformed-action, 4.4) follows in
#       parentheses of its own, last.
#       When the completed command was `register` on a service the search
#       module knows as a gateway (XEP-0100), the gateway is added to the
#       roster and asked for presence (`roster add`) so its own subscribe
#       back (XEP-0100 4.1) lands on a mutual item, not as a stranger's knock
#       (a client only: a component has no roster).
#
# -- offering commands (the responder) ------------------------------------------
#
# The entity's own commands, each a node and a host callback, run one stage
# per round trip of an inbound `<command/>` iq set. A component reaches this
# through `tacky::xmpp::component adhoc H ...` (services/component/component-adhoc.tcl, which
# puts H in front of the host's callbacks); a client through the module, Tcl
# API only:
#
#   $E adhoc command NODE -name NAME -command CMD ?-allow ALLOW? ?-at AT? ?-features {VAR ..}?
#   $E adhoc forget NODE
#   $E adhoc items FROM TO                         -> {{jid TO name N node X} ..}
#   $E adhoc resume TICKET STAGE                   -> 1 | 0
#   $E adhoc fail TICKET CONDITION ?-type T? ?-text T? ?-app NODE?   -> 1 | 0
#   $E adhoc sessions                              -> the live sessions
#
#   {*}CMD REQ -> STAGE, once per stage, {*}ALLOW FROM NODE -> boolean
#   (FROM the requester's prepared bare JID; none allows everyone) and
#   {*}AT FROM NODE TO -> boolean (TO the prepared bare JID the request was
#   addressed to):
#
#   REQ   {node N sessionid S action execute|next|prev|complete|cancel
#          from JID to JID first 0|1 form FORMDICT|"" values {var {v ..} ..}
#          state X ticket T}             (`timeout 1` on a session timed out)
#
# Where a command lives: without -at, at the entity's own address alone (a
# component's D, a client's JID); with it, at every address AT admits, the
# entity's own included, so a component can offer commands on the entities
# it serves (a gateway's room@D: "leave the group", "invite link") and
# keep them off D. A command is run only where it lives (item-not-found
# elsewhere, as for an unknown node), REQ's `to` naming the address as it
# came, and a session is bound to that address as to its requester. The
# commands node lists, at D, the commands living there; `items FROM TO`
# answers the same list for another address, which the host's disco entity
# callback hands out for the commands node of TO (the disco module sends
# requests to other addresses to that callback, never here).
#   STAGE {status executing|completed|canceled|deferred
#          actions {next prev complete ..} default ACTION
#          form FORMDICT|"" notes {{type info|warn|error text T} ..}
#          data {CID ..} state X}
#
# component/README.md's "Ad-hoc commands" is the whole contract; in short:
# no sessionid is a fresh run (`first 1`), gated by the node's registration
# (item-not-found) and ALLOW (forbidden; one that throws or answers no
# boolean denies, logged at warn); a sessionid must name a live session of
# the same requester (prepared bare JID) on the same node, else
# bad-request <bad-sessionid/>, or not-allowed <session-expired/> for one of
# theirs that ended within -session-timeout (at most -max-sessions
# remembered); an action outside the five is bad-request
# <malformed-action/>, one the last stage did not offer (or a fresh one but
# execute or cancel) bad-request <bad-action/>; within a session execute is
# the last stage's default. `cancel` always reaches CMD and its reply is
# canceled whatever CMD returns. The session id is 16 random bytes in hex,
# `state` is opaque and handed back with the next REQ, a session silent for
# -session-timeout ms calls CMD with action cancel and `timeout 1` and sends
# nothing, and a fresh execute past -max-sessions live sessions in all or
# -max-sessions-per-jid of one requester is resource-constraint. A STAGE the
# wire cannot carry (an unknown status or action, execute among the actions
# or as the default of real ones, a default it does not list, a note type
# outside info/warn/error, a form that is not a form dict, a cid in `data`
# the entity's bob module does not serve) is the host's bug: a Tcl error,
# which the entity's iq router answers internal-server-error.
#
# The reply is <command node sessionid status> with <actions execute=DEFAULT>
# when the stage named real actions (none for a single-stage command), the
# form through ::tacky::forms::offer, one <note/> per note, and after them one
# XEP-0231 <data/> per cid in `data` ($E bob data CID, the blobs the
# entity's bob module serves: a QR code the form's media points at). A
# canceled reply carries no form and no data, its notes kept.
#
# Deferred stages: a CMD returns {status deferred} and answers REQ's
# `ticket` later with `resume` (the same checks, as if CMD had returned
# STAGE) or `fail` (that iq error; a condition outside RFC 6120 is a Tcl
# error leaving the ticket open). Until then nothing is sent; past
# -defer-timeout ms the request is answered remote-server-timeout. A
# continuing session with a ticket open is busy: its timeout is suspended,
# any action but cancel is bad-request, cancel answers the open request
# canceled first. Open fresh tickets count against both session limits.
#
# Disco, through the entity's disco module: the commands node
# (http://jabber.org/protocol/commands) gets identity automation/command-list,
# its own feature and items (one per command the asker's ALLOW admits, jid
# the entity's own), and the entity's root the commands feature, all from the
# first command registered until the last is forgotten; each command's node
# gets identity automation/command-node and the features commands,
# jabber:x:data and its own -features. Timers go through `$E after`, so
# destroying the entity leaves none; destroy drops open tickets unanswered.

tacky::type tacky_adhoc {
    variable client

    option -client -readonly yes
    # The responder's limits (component/README.md); a component passes its own.
    option -session-timeout -default 600000
    option -max-sessions -default 1000
    option -max-sessions-per-jid -default 10
    option -defer-timeout -default 30000

    typevariable NS_ITEMS http://jabber.org/protocol/disco#items
    typevariable NS_COMMANDS http://jabber.org/protocol/commands
    typevariable NS_DATA jabber:x:data
    typevariable NS_BOB urn:xmpp:bob
    typevariable NS_STANZAS urn:ietf:params:xml:ns:xmpp-stanzas
    typevariable ACTIONS {execute next prev complete cancel}
    # XEP-0050 4.4, the command-specific conditions.
    typevariable COMMAND_CONDITIONS {
        bad-sessionid session-expired bad-action bad-locale bad-payload malformed-action
    }
    # The most a form's inline media may be (a gateway's QR code, a CAPTCHA):
    # more than a thumbnail, and still bounded.
    typevariable MEDIA_MAX 1048576

    # The responder's state:
    #   commands  node -> {name NAME cmd CMD allow ALLOW at AT features {VAR ..}}
    #   sessions  sid -> {node N requester BARE from JID to JID at BARE timer T
    #                     actions {..} default A state X cmd CMD busy TICKET|""}
    #   tickets   ticket -> {request IQ sid S cnode N cmd CMD bare B from F
    #                        fresh 0|1 timer T}
    #   ended     sid -> {requester BARE node N at MS}, oldest first
    # `cmd` is copied into a session when it opens, so a session already
    # open keeps running when its node is forgotten.
    variable commands {}
    variable sessions {}
    variable tickets {}
    variable ended {}
    variable routed 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
    }

    destructor {
        # Open tickets are dropped unanswered, like pending requests; the
        # entity cancels its own timers when it goes, these go first.
        catch {
            dict for {sid sess} $sessions { $self Cancel [Get $sess timer] }
            dict for {t rec} $tickets { $self Cancel [dict get $rec timer] }
        }
        if {$routed} { catch {$client iq unhandler set $NS_COMMANDS} }
    }

    # ====================================================================
    # Running another entity's commands
    # ====================================================================

    method list {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client adhoc list $opts(-command) $opts(-onerror)]
        set service [dict get $args -jid]
        $client iq request -type get -to $service \
            -payload [j query -ns $NS_ITEMS -node $NS_COMMANDS] \
            -command [mymethod OnList $service $opts(-command) $opts(-onerror)]
    }

    method OnList {service command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            $self Refusal $onerror $stanza "The service lists no commands"
            return
        }
        set commands_ {}
        xsearch $stanza query item -script it {
            set node [xsearch $it -get @node]
            if {$node eq ""} continue
            set name [xsearch $it -get @name]
            if {$name eq ""} { set name $node }
            set ij [xsearch $it -get @jid]
            if {$ij eq ""} { set ij $service }
            # A responder reports its own command nodes only; one naming
            # another entity is suspicious and left out (XEP-0050 5).
            if {[catch {expr {[jid compared $ij] eq [jid compared $service]}} same]
                || !$same} continue
            lappend commands_ [dict create node $node name $name jid $ij]
        }
        if {$command ne ""} { {*}$command $commands_ }
    }

    method execute {args} {
        array set opts {-command "" -onerror "" -sessionid "" -action "" -values {} -form ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client adhoc execute $opts(-command) $opts(-onerror)]
        set to [dict get $args -jid]
        set node [dict get $args -node]
        set attrs [list -node $node]
        if {$opts(-sessionid) ne ""} { lappend attrs -sessionid $opts(-sessionid) }
        if {$opts(-action) ne ""} { lappend attrs -action $opts(-action) }
        set x ""
        if {$opts(-action) ni {cancel prev}} {
            if {$opts(-form) ne ""} {
                set filled [::tacky::forms::apply $opts(-form) $opts(-values)]
                # What the service would refuse is said here, before the
                # round trip (XEP-0004 3.2's required fields and the rest).
                set why [::tacky::forms::validate $filled]
                if {$why ne ""} {
                    if {$opts(-onerror) ne ""} { {*}$opts(-onerror) $why }
                    return
                }
                set x [::tacky::forms::serialize $filled]
            } elseif {[llength $opts(-values)]} {
                set x [j x -ns $NS_DATA -type submit {
                    foreach {var val} $opts(-values) {
                        j field -var $var { j value -body $val }
                    }
                }]
            }
        }
        $client iq request -type set -to $to \
            -payload [j command -ns $NS_COMMANDS {*}$attrs {
                if {$x ne ""} { j #as-is $x }
            }] \
            -command [mymethod OnStage $to $opts(-command) $opts(-onerror)]
    }

    method OnStage {to command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            $self Refusal $onerror $stanza "The command failed"
            return
        }
        set cmd [xsearch $stanza command -ns $NS_COMMANDS -get node]
        if {$cmd eq ""} {
            $self Refusal $onerror "" "The service answered without a command"
            return
        }
        set status [xsearch $cmd -get @status]
        set stage [dict create \
            status $status \
            sessionid [xsearch $cmd -get @sessionid] \
            node [xsearch $cmd -get @node] \
            actions {} default "" form "" notes {} media {}]
        set actionsNode [xsearch $cmd actions -get node]
        if {$actionsNode ne ""} {
            set actions {}
            foreach child [dict get $actionsNode children] {
                lappend actions [dict get $child tag]
            }
            dict set stage actions $actions
            # XEP-0050 3.4: without an execute attribute the default is next.
            set default [xsearch $actionsNode -get @execute]
            if {$default eq ""} { set default next }
            dict set stage default $default
        } elseif {$status eq "executing"} {
            # XEP-0050 3.4: no <actions/> means a single-stage command whose
            # only move is execute, which then completes it.
            dict set stage actions {execute}
            dict set stage default execute
        }
        set notes {}
        xsearch $cmd note -script n {
            set ntype [xsearch $n -get @type]
            if {$ntype eq ""} { set ntype info }
            set ntext [xsearch $n -get body]
            lappend notes [dict create type $ntype text $ntext body $ntext]
        }
        dict set stage notes $notes
        set x [xsearch $cmd x -ns $NS_DATA -get node]
        if {$x ne ""} {
            set form [::tacky::forms::parse $x]
            dict set stage form $form
            # Inline images the form refers to by cid, decoded once here. The
            # <data/> sits inside <command/> or, as XEP-0231 has it, beside
            # it in the iq; both are looked at.
            set mediaFields [::tacky::forms::mediaMap $form]
            set media {}
            foreach d [concat [xsearch $cmd data -ns $NS_BOB] [xsearch $stanza data -ns $NS_BOB]] {
                set cid [xsearch $d -get @cid]
                if {[dict exists $mediaFields $cid]} {
                    # Only bytes that hash to their cid, strictly base64 and
                    # capped, go to the host; anything else is dropped,
                    # never an error.
                    if {[catch {::tacky::bob::check $cid [dict get $d body] $MEDIA_MAX} bytes]} {
                        $self Log warn "adhoc: <data cid='$cid'> dropped: $bytes"
                        continue
                    }
                    # Raster pictures only.
                    set type [string tolower [string trim [xsearch $d -get @type]]]
                    if {$type ni {image/png image/jpeg image/gif image/webp}} {
                        $self Log warn "adhoc: <data cid='$cid'> of type '$type' dropped"
                        continue
                    }
                    dict set media [dict get $mediaFields $cid] \
                        [dict create type $type data [binary encode base64 $bytes]]
                }
            }
            dict set stage media $media
        }
        if {$status eq "completed" && [dict get $stage node] eq "register"} {
            $self GatewayRegistered $to
        }
        if {$command ne ""} { {*}$command $stage }
    }

    # A gateway's registration completed: the gateway will ask for our
    # presence (XEP-0100 4.1). Put it in the roster and ask for its presence
    # first, so its request lands on an item we already hold instead of a
    # stranger's knock, and the item becomes mutual without a question. Only
    # for a service the discovery walk knows as a gateway; anything else's
    # `register` command is its own business. A component has no roster.
    method GatewayRegistered {service} {
        # XEP-0100 4.1's roster steps, as after a jabber:iq:register one
        # (search.tcl Linked); a component has no roster.
        if {[$client kind] ne "client"} return
        $client search Linked $service
    }

    # The refusal as one line of text: the server's <text/>, else the
    # fallback, then the stanza condition in parentheses, whatever the text
    # (issue #150: a host tells "no commands here" from "could not ask" by
    # it, not by the server's words), then the XEP-0050 one in its own. An
    # <error/> that names no condition adds none.
    method Refusal {onerror stanza fallback} {
        set text $fallback
        if {$stanza ne ""} {
            set err [$self CommandError $stanza]
            if {[dict get $err text] ne ""} { set text [dict get $err text] }
            if {[dict get $err condition] ne "unknown"} { append text " ([dict get $err condition])" }
            if {[dict get $err command] ne ""} { append text " ([dict get $err command])" }
        }
        if {$onerror ne ""} { {*}$onerror $text }
    }

    # {condition C command K text T}: the stanza condition (RFC 6120 8.3),
    # the XEP-0050 4.4 condition when the <error/> carries one, and the
    # text. stanza_error (tacky/xmpp/client/installation.tcl) reads the first child only; here every
    # child is looked at, since the application condition follows the
    # stanza one in the same element.
    method CommandError {stanza} {
        set err [dict create condition unknown command "" text ""]
        set errNode [xsearch $stanza error -get node]
        if {$errNode eq ""} { return $err }
        foreach child [dict get $errNode children] {
            set tag [dict get $child tag]
            set ns [dict get $child ns]
            if {$tag eq "text"} {
                dict set err text [dict get $child body]
            } elseif {$ns eq $NS_COMMANDS || $tag in $COMMAND_CONDITIONS} {
                if {[dict get $err command] eq ""} { dict set err command $tag }
            } elseif {[dict get $err condition] eq "unknown"} {
                dict set err condition $tag
            }
        }
        return $err
    }

    # ====================================================================
    # Offering commands: the responder
    # ====================================================================

    method command {node args} {
        if {$node eq ""} { Arg "adhoc command: NODE is required" }
        if {[llength $args] % 2} {
            Arg "wrong # args: should be \"adhoc command NODE -name NAME -command CMD ?-allow CMD? ?-at CMD? ?-features {VAR ..}?\""
        }
        array set opts {-name "" -command "" -allow "" -at "" -features {}}
        foreach {k v} $args {
            if {$k ni {-name -command -allow -at -features}} { Arg "adhoc command: unknown option $k" }
            set opts($k) $v
        }
        if {$opts(-name) eq ""} { Arg "adhoc command: -name is required" }
        if {$opts(-command) eq ""} { Arg "adhoc command: -command is required" }
        set old [expr {[dict exists $commands $node] ? [dict get $commands $node] : ""}]
        set first [expr {![dict size $commands]}]
        dict set commands $node [dict create \
            name $opts(-name) cmd $opts(-command) allow $opts(-allow) at $opts(-at) \
            features $opts(-features)]
        if {!$routed} {
            $client iq handler set $NS_COMMANDS [mymethod Handler]
            set routed 1
        }
        if {$old ne ""} {
            # A command registered again: its node keeps its identity and the
            # two features every command has; its own -features are replaced.
            foreach f [Get $old features] {
                if {$f ni [list $NS_COMMANDS $NS_DATA]} { $self Disco feature-remove $node $f }
            }
            foreach f $opts(-features) { $self Disco feature-add $node $f }
            return
        }
        if {$first} {
            $self Disco identity-add $NS_COMMANDS automation command-list
            $self Disco feature-add $NS_COMMANDS $NS_COMMANDS
            $self Disco items-set $NS_COMMANDS [mymethod Items]
            $self Disco feature-add "" $NS_COMMANDS
        }
        $self Disco identity-add $node automation command-node
        $self Disco feature-add $node $NS_COMMANDS
        $self Disco feature-add $node $NS_DATA
        foreach f $opts(-features) { $self Disco feature-add $node $f }
        return
    }

    method forget {node} {
        if {![dict exists $commands $node]} return
        set reg [dict get $commands $node]
        dict unset commands $node
        $self Disco identity-remove $node automation command-node
        $self Disco feature-remove $node $NS_COMMANDS
        $self Disco feature-remove $node $NS_DATA
        foreach f [Get $reg features] {
            if {$f ni [list $NS_COMMANDS $NS_DATA]} { $self Disco feature-remove $node $f }
        }
        if {![dict size $commands]} {
            $self Disco identity-remove $NS_COMMANDS automation command-list
            $self Disco feature-remove $NS_COMMANDS $NS_COMMANDS
            $self Disco items-set $NS_COMMANDS ""
            $self Disco feature-remove "" $NS_COMMANDS
        }
        return
    }

    # The live sessions (a component's `status` counts them).
    method sessions {} { return [dict size $sessions] }

    # disco#items of the commands node, for one asker (FROM, as it came):
    # the commands living at the entity's own address that its ALLOW admits.
    method Items {from args} {
        return [$self items $from [$client cget -jid]]
    }

    # items FROM TO: the commands living at TO that FROM may run there, as
    # disco#items of TO's commands node, jid TO as given.
    method items {from to} {
        set bare [Bare $from]
        set at [$self Address $to]
        set out {}
        dict for {cnode reg} $commands {
            if {![$self LivesAt $reg $bare $cnode $at] || ![$self Allowed $reg $bare $cnode]} continue
            lappend out [dict create jid $to name [dict get $reg name] node $cnode]
        }
        return $out
    }

    # The address a request went to, as sessions and AT compare it: its
    # prepared bare JID, the entity's own when it names none.
    method Address {to} {
        set at [Bare $to]
        if {$at eq ""} { set at [Bare [$client cget -jid]] }
        return $at
    }

    # Whether REG at CNODE lives at AT (a prepared bare JID) for FROM: at
    # the entity's own address without -at, wherever -at admits with it. An
    # AT that throws, or answers anything but a boolean, denies (logged).
    method LivesAt {reg from cnode at} {
        set where [Get $reg at]
        if {$where eq ""} { return [expr {$at eq [Bare [$client cget -jid]]}] }
        if {[catch {{*}$where $from $cnode $at} ok] || ![string is boolean -strict $ok]} {
            $self Log warn "the -at of command \"$cnode\" failed or answered no boolean: denied"
            return 0
        }
        return [expr {$ok ? 1 : 0}]
    }

    # Whether FROM (a prepared bare JID) may run REG at CNODE. An ALLOW that
    # throws, or answers anything but a boolean, denies (and is logged): one
    # broken callback must not open a command, nor break the others' listing.
    method Allowed {reg from cnode} {
        set allow [dict get $reg allow]
        if {$allow eq ""} { return 1 }
        if {[catch {{*}$allow $from $cnode} ok] || ![string is boolean -strict $ok]} {
            $self Log warn "the -allow of command \"$cnode\" failed or answered no boolean: denied"
            return 0
        }
        return [expr {$ok ? 1 : 0}]
    }

    # -- the entity's other parts ---------------------------------------------

    method Log {level text} { $client log $level $text }

    method After {ms script} { return [$client after $ms $script] }

    method Cancel {token} {
        if {$token ne ""} { $client cancel $token }
    }

    # One registration on the entity's disco module under NODE ("" the
    # entity itself): identity-add, identity-remove, feature-add,
    # feature-remove, items-set (CMD, or "" to drop the listing).
    method Disco {verb node args} {
        switch -- $verb {
            identity-add    { $client disco identity {*}$args -node $node }
            identity-remove { $client disco remove identity {*}$args -node $node }
            feature-add     { $client disco feature {*}$args -node $node }
            feature-remove  { $client disco remove feature {*}$args -node $node }
            items-set {
                if {[lindex $args 0] eq ""} {
                    $client disco remove listing -node $node
                } else {
                    $client disco listing -command [lindex $args 0] -node $node
                }
            }
        }
    }

    # -- sessions, ended sessions, the limits ---------------------------------

    # The session SID goes, remembered as ended.
    method DropSession {sid} {
        if {![dict exists $sessions $sid]} return
        set sess [dict get $sessions $sid]
        dict unset sessions $sid
        $self Tombstone $sid [dict get $sess requester] [dict get $sess node]
    }

    # A sessionid handed out that names no live session any more (or never
    # did: a single-stage run, a fresh cancel) is remembered for
    # -session-timeout ms, at most -max-sessions of them, oldest dropped first.
    method Tombstone {sid requester node} {
        $self PruneEnded
        dict unset ended $sid
        dict set ended $sid [dict create requester $requester node $node at [tacky::clock milliseconds]]
        while {[dict size $ended] > $options(-max-sessions)} {
            dict unset ended [lindex [dict keys $ended] 0]
        }
    }

    method PruneEnded {} {
        set oldest [expr {[tacky::clock milliseconds] - $options(-session-timeout)}]
        dict for {sid rec} $ended {
            if {[dict get $rec at] >= $oldest} break
            dict unset ended $sid
        }
    }

    # Whether SID is a session of REQUESTER on NODE that has ended.
    method Expired {sid requester node} {
        $self PruneEnded
        if {![dict exists $ended $sid]} { return 0 }
        set rec [dict get $ended $sid]
        return [expr {[dict get $rec requester] eq $requester && [dict get $rec node] eq $node}]
    }

    # The live sessions of one requester, a fresh run deferred and not yet
    # answered counted too (it has no session until it is resumed).
    method CountOf {bare} {
        set n 0
        dict for {sid sess} $sessions {
            if {[dict get $sess requester] eq $bare} { incr n }
        }
        dict for {t rec} $tickets {
            if {[dict get $rec fresh] && [dict get $rec bare] eq $bare} { incr n }
        }
        return $n
    }

    method FreshTickets {} {
        set n 0
        dict for {t rec} $tickets {
            if {[dict get $rec fresh]} { incr n }
        }
        return $n
    }

    # -session-timeout ms of silence: CMD cleans up (action cancel, timeout
    # 1), nothing is sent.
    method SessionTimeout {sid} {
        if {![dict exists $sessions $sid]} return
        set sess [dict get $sessions $sid]
        $self DropSession $sid
        set req [dict create node [dict get $sess node] sessionid $sid action cancel \
            from [dict get $sess from] to [dict get $sess to] first 0 form "" values {} \
            state [dict get $sess state] timeout 1]
        {*}[dict get $sess cmd] $req
        return
    }

    # -- the reply ----------------------------------------------------------------

    # The <data/> nodes of STAGE's `data`, each a blob the entity's bob
    # module serves; a cid it does not serve is the host's bug.
    method StageData {stage} {
        set cids [Get $stage data]
        if {$cids eq ""} { return {} }
        if {[catch {llength $cids}]} { error "adhoc: STAGE's data is not a list of cids" }
        set out {}
        foreach cid $cids {
            if {[catch {$client bob data $cid} node] || $node eq ""} {
                error "adhoc: STAGE's data names \"$cid\", which the entity's bob module does not serve"
            }
            lappend out $node
        }
        return $out
    }

    # The <command/> reply: ACTIONS (wire-shaped) as <actions execute=DEFAULT>,
    # left out when empty; STAGE's form (offered), its notes and its data.
    # The form first: XEP-0050 prescribes no order, and Cheogram and Monocles
    # draw the first of the two alone, so a note before it hid the form, and
    # their Next then sent none.
    # A canceled command reads no more input: no form, no data.
    method SendStage {request sid cnode status actions default stage {data {}}} {
        set notes [Get $stage notes]
        set form [expr {$status eq "canceled" ? "" : [Get $stage form]}]
        if {$status eq "canceled"} { set data {} }
        set payload [j command -ns $NS_COMMANDS -node $cnode -sessionid $sid -status $status {
            if {[llength $actions]} {
                j actions -execute $default {
                    foreach a $actions { j $a }
                }
            }
            if {$form ne ""} { j #as-is [::tacky::forms::offer $form] }
            foreach n $notes {
                j note -type [Get $n type info] -body [Get $n text]
            }
            foreach d $data { j #as-is $d }
        }]
        $client iq respond -for $request -type result -payload $payload
    }

    # The open REQUEST answered with an iq error. CONDITION and its options
    # are checked by ::tacky::xmpp::fail::error_node: one outside RFC 6120 is
    # a Tcl error here ({TACKY XMPP ARG}) and nothing is sent.
    method SendError {request condition args} {
        set err [::tacky::xmpp::fail::error_node $condition {*}$args]
        $client iq respond -for $request -type error -payload $err
    }

    # A STAGE (checked) applied: the session opened, moved on or closed, its
    # timer restarted, the reply sent. OLDTIMER is the continuing session's
    # timer to cancel ("" for none).
    method Apply {request sid cnode cmd bare from stage oldTimer} {
        set to [xsearch $request -get @to]
        set status [dict get $stage status]
        set data [expr {$status eq "canceled" ? {} : [$self StageData $stage]}]
        $self Cancel $oldTimer
        if {$status eq "executing"} {
            lassign [NormalizeActions $stage] xmlActions xmlDefault validActions validDefault
            set timer [$self After $options(-session-timeout) [mymethod SessionTimeout $sid]]
            dict set sessions $sid [dict create node $cnode requester $bare from $from \
                to $to at [$self Address $to] timer $timer \
                actions $validActions default $validDefault state [Get $stage state] cmd $cmd busy ""]
        } else {
            set xmlActions {}
            set xmlDefault ""
            # Remembered as ended (session-expired) either way.
            if {[dict exists $sessions $sid]} {
                $self DropSession $sid
            } else {
                $self Tombstone $sid $bare $cnode
            }
        }
        $self SendStage $request $sid $cnode $status $xmlActions $xmlDefault $stage $data
    }

    # -- deferred stages ------------------------------------------------------

    method TakeTicket {ticket} {
        if {![dict exists $tickets $ticket]} { return "" }
        set rec [dict get $tickets $ticket]
        dict unset tickets $ticket
        $self Cancel [dict get $rec timer]
        return $rec
    }

    method Defer {ticket request sid cnode cmd bare from fresh} {
        set timer [$self After $options(-defer-timeout) [mymethod DeferTimeout $ticket]]
        dict set tickets $ticket [dict create request $request sid $sid cnode $cnode cmd $cmd \
            bare $bare from $from fresh $fresh timer $timer]
        if {!$fresh} {
            set sess [dict get $sessions $sid]
            $self Cancel [dict get $sess timer]
            dict set sess timer ""
            dict set sess busy $ticket
            dict set sessions $sid $sess
        }
    }

    # A continuing session whose ticket is gone without a new stage: back at
    # its last stage, with its -session-timeout running again.
    method Unbusy {sid} {
        if {![dict exists $sessions $sid]} return
        set sess [dict get $sessions $sid]
        dict set sess busy ""
        dict set sess timer [$self After $options(-session-timeout) [mymethod SessionTimeout $sid]]
        dict set sessions $sid $sess
    }

    method DeferTimeout {ticket} {
        set rec [$self TakeTicket $ticket]
        if {$rec eq ""} return
        $self Log warn "ad-hoc command [dict get $rec cnode]: a deferred stage was not\
            resumed in $options(-defer-timeout) ms: answered remote-server-timeout"
        $self SendError [dict get $rec request] remote-server-timeout
        if {![dict get $rec fresh]} { $self Unbusy [dict get $rec sid] }
    }

    # resume TICKET STAGE -> 1, or 0 for a ticket unknown, answered,
    # cancelled or timed out (nothing is sent). A STAGE the wire cannot
    # carry answers the request internal-server-error and is a Tcl error.
    method resume {ticket stage} {
        set rec [$self TakeTicket $ticket]
        if {$rec eq ""} { return 0 }
        dict with rec {}
        if {[catch {
            if {[Get $stage status] eq "deferred"} { error "adhoc: a resumed STAGE cannot be deferred again" }
            CheckStage $stage
            if {[Get $stage status] ne "canceled"} { $self StageData $stage }
        } err]} {
            $self SendError $request internal-server-error
            if {!$fresh} { $self Unbusy $sid }
            error $err
        }
        $self Apply $request $sid $cnode $cmd $bare $from $stage ""
        return 1
    }

    # fail TICKET CONDITION ?-type T? ?-text T? ?-app NODE? -> 1 | 0: the open
    # request answered with that iq error; a continuing session stays at its
    # last stage. A bad condition is checked before the ticket is spent.
    method fail {ticket condition args} {
        if {![dict exists $tickets $ticket]} { return 0 }
        set rec [dict get $tickets $ticket]
        $self SendError [dict get $rec request] $condition {*}$args
        $self TakeTicket $ticket
        if {![dict get $rec fresh]} { $self Unbusy [dict get $rec sid] }
        return 1
    }

    # -- the handler of <command/> iq sets ----------------------------------------

    method Handler {iq} {
        set from [xsearch $iq -get @from]
        set bare [Bare $from]
        set to [xsearch $iq -get @to]
        set at [$self Address $to]
        set cmdNode [xsearch $iq command -ns $NS_COMMANDS -get node]
        if {$cmdNode eq ""} { Refuse bad-request }

        set cnode [xsearch $cmdNode -get @node]
        set sessionid [xsearch $cmdNode -get @sessionid]
        set action [xsearch $cmdNode -get @action]
        if {$action eq ""} { set action execute }
        if {$action ni $ACTIONS} { Refuse bad-request -app [AppCondition malformed-action] }

        lassign [ParseForm $cmdNode] form values

        if {$sessionid eq ""} {
            # A fresh run: the command's own registration (and ALLOW) gates it.
            if {![dict exists $commands $cnode]} { Refuse item-not-found }
            set reg [dict get $commands $cnode]
            if {![$self LivesAt $reg $bare $cnode $at]} { Refuse item-not-found }
            if {![$self Allowed $reg $bare $cnode]} { Refuse forbidden }
            if {$action ni {execute cancel}} { Refuse bad-request -app [AppCondition bad-action] }

            set sid [NewId]
            set cmd [dict get $reg cmd]

            if {$action eq "cancel"} {
                set req [dict create node $cnode sessionid "" action cancel from $from to $to \
                    first 1 form $form values $values state ""]
                set stage [{*}$cmd $req]
                if {![llength [info commands $self]]} return
                CheckStage $stage
                $self Tombstone $sid $bare $cnode
                $self SendStage $iq $sid $cnode canceled {} "" $stage
                return
            }

            # One requester may not take every session, nor all of them
            # together more than -max-sessions; a fresh run deferred and not
            # yet answered counts as a session.
            if {[dict size $sessions] + [$self FreshTickets] >= $options(-max-sessions)
                    || [$self CountOf $bare] >= $options(-max-sessions-per-jid)} {
                Refuse resource-constraint
            }

            set ticket [NewId]
            set req [dict create node $cnode sessionid "" action execute from $from to $to \
                first 1 form $form values $values state "" ticket $ticket]
            set stage [{*}$cmd $req]
            if {![llength [info commands $self]]} return
            if {[Get $stage status] eq "deferred"} {
                $self Defer $ticket $iq $sid $cnode $cmd $bare $from 1
                return
            }
            CheckStage $stage
            $self Apply $iq $sid $cnode $cmd $bare $from $stage ""
            return
        }

        # Continuing: the sessionid must name a live session of this
        # requester on this node; one of theirs that ended is not-allowed
        # <session-expired/>, anything else bad-request <bad-sessionid/>.
        set sess [expr {[dict exists $sessions $sessionid] ? [dict get $sessions $sessionid] : ""}]
        if {$sess eq "" || [dict get $sess node] ne $cnode || [dict get $sess requester] ne $bare
                || [dict get $sess at] ne $at} {
            if {$sess eq "" && [$self Expired $sessionid $bare $cnode]} {
                Refuse not-allowed -text "This command has ended. Run it again." -app [AppCondition session-expired]
            }
            Refuse bad-request -text "This command is not running. Run it again." -app [AppCondition bad-sessionid]
        }
        set cmd [dict get $sess cmd]
        set sid $sessionid

        set busy [dict get $sess busy]
        if {$action eq "cancel"} {
            if {$busy ne ""} {
                # The open request is answered canceled first; a later
                # resume of its ticket finds nothing and sends nothing.
                set rec [$self TakeTicket $busy]
                if {$rec ne ""} {
                    $self SendStage [dict get $rec request] $sid $cnode canceled {} "" {}
                }
            }
            $self Cancel [dict get $sess timer]
            $self DropSession $sid
            set req [dict create node $cnode sessionid $sid action cancel from $from to $to \
                first 0 form $form values $values state [dict get $sess state]]
            set stage [{*}$cmd $req]
            if {![llength [info commands $self]]} return
            CheckStage $stage
            $self SendStage $iq $sid $cnode canceled {} "" $stage
            return
        }

        if {$busy ne ""} {
            Refuse bad-request -text "this session's last request is still being answered"
        }

        # XEP-0050 3.4: `execute` is the default action, which <actions
        # execute=DEFAULT/> named; CMD hears the action it stands for.
        if {$action eq "execute" && "execute" ni [dict get $sess actions]} {
            set action [dict get $sess default]
        }
        # Every other action must be one the last stage offered (4.4).
        if {$action ni [dict get $sess actions]} { Refuse bad-request -app [AppCondition bad-action] }

        set ticket [NewId]
        set req [dict create node $cnode sessionid $sid action $action from $from to $to \
            first 0 form $form values $values state [dict get $sess state] ticket $ticket]
        set stage [{*}$cmd $req]
        if {![llength [info commands $self]]} return
        if {[Get $stage status] eq "deferred"} {
            if {![dict exists $sessions $sid]} { Refuse item-not-found }
            $self Defer $ticket $iq $sid $cnode $cmd $bare $from 0
            return
        }
        CheckStage $stage
        $self Apply $iq $sid $cnode $cmd $bare $from $stage [dict get $sess timer]
    }

    # -- helpers --------------------------------------------------------------------

    # One key of any dict, DEFAULT when absent.
    proc Get {d key {default ""}} {
        if {[dict exists $d $key]} { return [dict get $d $key] }
        return $default
    }

    proc Arg {msg} {
        return -code error -level 2 -errorcode {TACKY XMPP ARG} $msg
    }

    # The prepared bare JID, "" for nothing or something that is not a JID.
    proc Bare {j} {
        if {$j eq "" || ![jid valid $j]} { return "" }
        if {[catch {jid compared [jid bare $j]} bare]} { return "" }
        return $bare
    }

    proc NewId {} {
        package require tacky::crypto
        return [binary encode hex [tacky::crypto::random 16]]
    }

    # Raised from the handler: the entity's router answers with this error.
    proc Refuse {condition args} {
        tailcall ::tacky::xmpp::fail $condition {*}$args
    }

    proc AppCondition {name} {
        return [j $name -ns $NS_COMMANDS]
    }

    # The submitted form ("" when there is none) and its values as
    # {var {v ..} ..}, fields without a var left out.
    proc ParseForm {cmdNode} {
        set formNode [xsearch $cmdNode x -ns $NS_DATA -get node]
        if {$formNode eq ""} { return [list "" {}] }
        set form [::tacky::forms::parse $formNode]
        set values {}
        foreach f [dict get $form fields] {
            if {[dict get $f var] ne ""} { dict set values [dict get $f var] [dict get $f value] }
        }
        return [list $form $values]
    }

    # A STAGE the wire cannot carry is a bug in the host, not a refusal: a
    # plain Tcl error, which the router answers internal-server-error.
    proc CheckStage {stage} {
        if {[catch {dict size $stage}] || ![dict exists $stage status]} {
            error "adhoc: CMD must return a STAGE dict with a status"
        }
        if {[Get $stage status] ni {executing completed canceled}} {
            error "adhoc: CMD returned an unknown status \"[Get $stage status]\""
        }
        set actions [Get $stage actions]
        if {[catch {llength $actions}]} { error "adhoc: CMD returned actions that are not a list" }
        foreach a $actions {
            if {$a eq "execute"} {
                error "adhoc: CMD returned execute among its actions; execute is implicit (it means the default), name next, prev or complete"
            }
            if {$a ni {next prev complete}} {
                error "adhoc: CMD returned an unknown action \"$a\""
            }
        }
        set default [Get $stage default]
        if {$default eq "execute" && [llength $actions]} {
            error "adhoc: CMD returned default execute with actions; execute is implicit, the default must be one of the actions"
        }
        if {$default ne "" && $default ni $actions && !($default eq "execute" && ![llength $actions])} {
            error "adhoc: CMD's default action \"$default\" is not one of its actions"
        }
        foreach n [Get $stage notes] {
            if {[catch {dict size $n}] || [Get $n type info] ni {info warn error}} {
                error "adhoc: CMD returned a note that is not {type info|warn|error text T}"
            }
        }
        # A form dict has fields, or (a result built by hand) only its table.
        set form [Get $stage form]
        if {$form ne "" && ([catch {dict size $form}]
                || !([dict exists $form fields] || [dict exists $form reported] || [dict exists $form items]))} {
            error "adhoc: CMD returned a form that is not a form dict"
        }
        if {[catch {llength [Get $stage data]}]} { error "adhoc: CMD returned data that is not a list of cids" }
    }

    # From an executing STAGE: {xmlActions xmlDefault validActions
    # validDefault}, what the wire gets (no <actions/> at all for a stage
    # naming none, XEP-0050 3.4) and what the next action is checked against
    # ({execute} in that case).
    proc NormalizeActions {stage} {
        set raw [Get $stage actions]
        if {![llength $raw]} {
            return [list {} "" {execute} execute]
        }
        set xmlDefault [Get $stage default]
        if {$xmlDefault eq ""} { set xmlDefault [lindex $raw 0] }
        return [list $raw $xmlDefault $raw $xmlDefault]
    }
}
