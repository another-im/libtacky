# taco_adhoc - XEP-0050 Ad-Hoc Commands, the client half.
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
#       Media whose <data/> is not base64 is dropped. `cancel` and `prev` carry no form (3.2: prev goes back to
#       the previous stage's form, the current one's answers are dropped).
#       A note is {type text}; `body` repeats `text` for the hosts that
#       read the old key. A refusal reaches -onerror as text; a XEP-0050
#       condition in it (bad-sessionid, session-expired, bad-action,
#       bad-locale, bad-payload, malformed-action, 4.4) is named in
#       parentheses, else the stanza condition is when there is no text.
#       When the completed command was `register` on a service the search
#       module knows as a gateway (XEP-0100), the gateway is added to the
#       roster and asked for presence (`roster add`) so its own subscribe
#       back (XEP-0100 4.1) lands on a mutual item, not as a stranger's knock.

snit::type taco_adhoc {
    variable client

    option -client -readonly yes

    typevariable NS_ITEMS http://jabber.org/protocol/disco#items
    typevariable NS_COMMANDS http://jabber.org/protocol/commands
    typevariable NS_DATA jabber:x:data
    typevariable NS_BOB urn:xmpp:bob
    # XEP-0050 4.4, the command-specific conditions.
    typevariable COMMAND_CONDITIONS {
        bad-sessionid session-expired bad-action bad-locale bad-payload malformed-action
    }

    constructor args {
        $self configurelist $args
        set client $options(-client)
    }

    method list {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set service [dict get $args -jid]
        $client iq request -type get -to $service \
            -payload [j query -ns $NS_ITEMS -node $NS_COMMANDS] \
            -command [mymethod OnList $service $opts(-command) $opts(-onerror)]
    }

    method OnList {service command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            $self Fail $onerror $stanza "The service lists no commands"
            return
        }
        set commands {}
        xsearch $stanza query item -script it {
            set node [xsearch $it -get @node]
            if {$node eq ""} continue
            set name [xsearch $it -get @name]
            if {$name eq ""} { set name $node }
            set ij [xsearch $it -get @jid]
            if {$ij eq ""} { set ij $service }
            lappend commands [dict create node $node name $name jid $ij]
        }
        if {$command ne ""} { {*}$command $commands }
    }

    method execute {args} {
        array set opts {-command "" -onerror "" -sessionid "" -action "" -values {} -form ""}
        array set opts $args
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
            $self Fail $onerror $stanza "The command failed"
            return
        }
        set cmd [xsearch $stanza command -ns $NS_COMMANDS -get node]
        if {$cmd eq ""} {
            $self Fail $onerror "" "The service answered without a command"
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
                    # capped (bob_check, file.tcl), go to the host; anything
                    # else is dropped, never an error.
                    if {[catch {bob_check $cid "" [dict get $d body] [form_media_max]} bytes]} {
                        jlog warn "adhoc: <data cid='$cid'> dropped: $bytes"
                        continue
                    }
                    dict set media [dict get $mediaFields $cid] \
                        [dict create type [xsearch $d -get @type] data [binary encode base64 $bytes]]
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
    # `register` command is its own business.
    method GatewayRegistered {service} {
        set svc [$client search Service $service]
        if {$svc eq "" || [dict get $svc category] ne "gateway"} return
        if {[$client roster subscription -jid $service] in {to both}} return
        set nameArgs {}
        if {[dict get $svc name] ne ""} { lappend nameArgs -name [dict get $svc name] }
        $client roster add -jid $service {*}$nameArgs
    }

    # The refusal as one line of text: the server's <text/> when it sent
    # one, else the fallback; the condition in parentheses when it tells
    # more than the text does -- always the XEP-0050 one, the stanza one
    # only without text.
    method Fail {onerror stanza fallback} {
        set text $fallback
        if {$stanza ne ""} {
            set err [$self CommandError $stanza]
            set text [dict get $err text]
            if {$text eq ""} { set text $fallback }
            if {[dict get $err command] ne ""} {
                append text " ([dict get $err command])"
            } elseif {[dict get $err text] eq "" && [dict get $err condition] ne "unknown"} {
                append text " ([dict get $err condition])"
            }
        }
        if {$onerror ne ""} { {*}$onerror $text }
    }

    # {condition C command K text T}: the stanza condition (RFC 6120 8.3),
    # the XEP-0050 4.4 condition when the <error/> carries one, and the
    # text. stanza_error (tacky/xmpp/client/client.tcl) reads the first child only; here every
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
}
