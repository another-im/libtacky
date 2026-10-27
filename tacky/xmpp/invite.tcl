# invite.tcl - XEP-0401 Ad-hoc Account Invitation Generation (version
# 0.6.0, 2026-03-08, Experimental), as plain procs over node dicts. A
# skeleton since 1.1.6: the command nodes, the requests that run them
# (XEP-0050), and the reading of the server's answers. Nothing calls it:
# `register invite` and `register create_account` answer "not implemented"
# (register.tcl), no command is executed and nothing is advertised. Reading
# an invitation someone hands us is XEP-0445's and done
# (`account parse_uri`).
#
#   ::tacky::invite::available ITEMS -> the commands of ours a disco#items
#                                       answer on the commands node lists, a
#                                       subset of {invite create-account}
#   ::tacky::invite::execute DOMAIN COMMAND
#                                    -> <iq type='set' to=DOMAIN> executing
#                                       urn:xmpp:invite#COMMAND (invite or
#                                       create-account)
#   ::tacky::invite::submit DOMAIN SESSIONID ?-username U? ?-roster 0|1?
#                                    -> the create-account form's submission
#                                       (§3.2: a username for the account, and
#                                       whether the invitee and the inviter
#                                       subscribe to each other)
#   ::tacky::invite::result IQ       -> {status S sessionid I uri U landing_url L
#                                       expire E} of the server's answer: a
#                                       completed one with the invitation form
#                                       (FORM_TYPE urn:xmpp:invite#invitation)
#                                       carries uri (a XEP-0445 xmpp: URI),
#                                       landing_url and expire ("" when the
#                                       field is not there); an executing one,
#                                       the create-account form still to fill,
#                                       carries status executing and its
#                                       sessionid with the rest ""; an error
#                                       for an answer that is neither
#
# The hook (empty; documented for the implementation):
#
#   ::tacky::invite::Invited ACC RESULT   the server handed out an invitation:
#                                         the register module answers its
#                                         caller with RESULT's uri

namespace eval ::tacky {}
namespace eval ::tacky::invite {
    variable NS urn:xmpp:invite
    variable NODE_INVITE urn:xmpp:invite#invite
    variable NODE_CREATE urn:xmpp:invite#create-account
    variable FORM_TYPE urn:xmpp:invite#invitation
    variable NS_COMMANDS http://jabber.org/protocol/commands
    variable NS_ITEMS http://jabber.org/protocol/disco#items
    variable NS_DATA jabber:x:data
}

proc ::tacky::invite::CommandNode {command} {
    switch -- $command {
        invite         { return $::tacky::invite::NODE_INVITE }
        create-account { return $::tacky::invite::NODE_CREATE }
        default { error "bad command \"$command\": must be invite or create-account" }
    }
}

proc ::tacky::invite::available {items} {
    variable NODE_INVITE
    variable NODE_CREATE
    set nodes [xsearch $items item -gather @node]
    set out {}
    if {$NODE_INVITE in $nodes} { lappend out invite }
    if {$NODE_CREATE in $nodes} { lappend out create-account }
    return $out
}

proc ::tacky::invite::execute {domain command} {
    variable NS_COMMANDS
    set node [CommandNode $command]
    j iq -type set -to $domain {
        j command -ns $NS_COMMANDS -node $node -action execute
    }
}

proc ::tacky::invite::submit {domain sessionid args} {
    variable NS_COMMANDS
    variable NS_DATA
    variable NODE_CREATE
    set opts [dict merge {-username "" -roster ""} $args]
    foreach k [dict keys $opts] {
        if {$k ni {-username -roster}} { error "bad option \"$k\": must be -username or -roster" }
    }
    set roster [dict get $opts -roster]
    if {$roster ne "" && ![string is boolean -strict $roster]} { error "-roster must be a boolean" }
    set username [dict get $opts -username]
    j iq -type set -to $domain {
        j command -ns $NS_COMMANDS -node $NODE_CREATE -sessionid $sessionid {
            j x -ns $NS_DATA -type submit {
                if {$username ne ""} {
                    j field -var username { j value -body $username }
                }
                if {$roster ne ""} {
                    j field -var roster-subscription { j value -body [expr {$roster ? 1 : 0}] }
                }
            }
        }
    }
}

proc ::tacky::invite::result {iq} {
    variable NS_COMMANDS
    variable NS_DATA
    variable FORM_TYPE
    if {[xsearch $iq -get @type] ne "result"} { error "not a result" }
    set cmd [lindex [xsearch $iq command -ns $NS_COMMANDS] 0]
    if {$cmd eq ""} { error "no command in the answer" }
    set status [xsearch $cmd -get @status]
    set out [dict create status $status sessionid [xsearch $cmd -get @sessionid] \
                 uri "" landing_url "" expire ""]
    set form [lindex [xsearch $cmd x -ns $NS_DATA] 0]
    switch -- $status {
        executing {
            if {$form eq ""} { error "an executing command with no form" }
            return $out
        }
        completed {}
        default { error "a command answered with status \"$status\"" }
    }
    if {$form eq ""} { error "a completed command with no invitation" }
    set f [::tacky::forms::parse $form]
    set values {}
    foreach field [dict get $f fields] {
        dict set values [dict get $field var] [lindex [dict get $field value] 0]
    }
    if {[dict getdef $values FORM_TYPE ""] ne $FORM_TYPE} { error "a form that is no invitation" }
    if {[dict getdef $values uri ""] eq ""} { error "an invitation with no uri" }
    dict set out uri [dict get $values uri]
    dict set out landing_url [dict getdef $values landing-url ""]
    dict set out expire [dict getdef $values expire ""]
    return $out
}

# -- hook, empty until XEP-0401 is spoken ------------------------------------------

proc ::tacky::invite::Invited {acc result} { return }
