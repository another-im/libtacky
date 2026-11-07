# Unit tests for tacky_muc: the muc#admin lists, the owner's cancel, room
# registration, the reserved nick, declines and in-room status.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set muc_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

proc muca_join {room nick} {
    c muc join -jid $room -nick $nick
    c.conn feed [j presence -from $room/$nick {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
}

# The last request written, and a way to answer it.
proc muca_req {} { lindex [c.conn get_written] end }
proc muca_answer {type script} {
    set req [muca_req]
    c.conn feed [uplevel 1 [list j iq -type $type -id [xsearch $req -get @id] \
        -from [xsearch $req -get @to] $script]]
}

# -- get_list ----------------------------------------------------------------

foreach {what attr val} {
    members      affiliation member
    outcasts     affiliation outcast
    admins       affiliation admin
    owners       affiliation owner
    moderators   role        moderator
    participants role        participant
    visitors     role        visitor
} {
    test muc-getlist-$what-asks-by-$attr "get_list -what $what asks the admin list by $attr=$val" \
        {*}$muc_common \
        -body [string map [list @WHAT@ $what @ATTR@ $attr] {
            c muc get_list -jid room@muc.example.com -what @WHAT@
            set q [muca_req]
            list [xsearch $q -get @type] \
                 [expr {[xsearch $q query -ns http://jabber.org/protocol/muc#admin] ne ""}] \
                 [xsearch $q query item -get @@ATTR@]
        }] -result [list get 1 $val]
}

test muc-getlist-takes-the-singular {get_list -what member asks as -what members does} \
    {*}$muc_common \
    -body {
        c muc get_list -jid room@muc.example.com -what member
        xsearch [muca_req] query item -get @affiliation
    } -result member

test muc-getlist-unknown-kind {get_list refuses a list kind it does not know} \
    {*}$muc_common \
    -body {
        list [catch {c muc get_list -jid room@muc.example.com -what friends} msg] $msg
    } -result {1 {Unknown list type: friends}}

test muc-getlist-parses-items {get_list delivers each item's jid, nick, role, affiliation and reason} \
    {*}$muc_common \
    -body {
        set ::got {}
        c muc get_list -jid room@muc.example.com -what outcasts \
            -command [list apply {{items} { set ::got $items }}]
        muca_answer result {
            j query -ns http://jabber.org/protocol/muc#admin {
                j item -jid troll@example.com -affiliation outcast {
                    j reason -body spam
                }
                j item -jid ok@example.com -nick okay -role none -affiliation outcast
            }
        }
        set a [lindex $::got 0]
        set b [lindex $::got 1]
        list [llength $::got] \
             [dict get $a jid] [dict get $a affiliation] [dict get $a reason] \
             [dict get $b nick] [dict exists $b reason]
    } -result {2 troll@example.com outcast spam okay 0}

test muc-getlist-error-to-onerror {a refused list query goes to -onerror, not -command} \
    {*}$muc_common \
    -body {
        set ::got none
        set ::err ""
        c muc get_list -jid room@muc.example.com -what admins \
            -command [list apply {{items} { set ::got $items }}] \
            -onerror [list apply {{m} { set ::err $m }}]
        muca_answer error {
            j error -type auth {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }
        list $::got $::err
    } -result {none {You do not have permission to do that}}

test muc-getlist-no-command-is-quiet {a list answer with no -command set is dropped quietly} \
    {*}$muc_common \
    -body {
        c muc get_list -jid room@muc.example.com -what members
        muca_answer result {
            j query -ns http://jabber.org/protocol/muc#admin {
                j item -jid a@example.com -affiliation member
            }
        }
    } -result {}

# -- cancel_config -------------------------------------------------------------

test muc-config-cancel-sends-cancel-form {cancel_config sends a muc#owner cancel form and answers "" once the room takes it} \
    {*}$muc_common \
    -body {
        set ::got NEVER
        c muc cancel_config -jid room@muc.example.com \
            -command [list apply {{st} { set ::got [list answered $st] }}]
        set q [muca_req]
        set shape [list [xsearch $q -get @type] \
            [xsearch $q query -ns http://jabber.org/protocol/muc#owner x -ns jabber:x:data -get @type]]
        muca_answer result {}
        list {*}$shape $::got
    } -result {set cancel {answered {}}}

# -- registration -------------------------------------------------------------

test muc-register-get-parses-form {get_registration asks jabber:iq:register and delivers the parsed form} \
    {*}$muc_common \
    -body {
        set ::got {}
        c muc get_registration -jid room@muc.example.com \
            -command [list apply {{f} { set ::got $f }}]
        set ns [xsearch [muca_req] query -get ns]
        muca_answer result {
            j query -ns jabber:iq:register {
                j x -ns jabber:x:data -type form {
                    j field -var FORM_TYPE -type hidden {
                        j value -body http://jabber.org/protocol/muc#register
                    }
                    j field -var muc#register_roomnick -type text-single {
                        j required
                    }
                }
            }
        }
        list $ns [dict get $::got type] \
             [lmap f [dict get $::got fields] {dict get $f var}] \
             [dict get [lindex [dict get $::got fields] 1] required]
    } -result {jabber:iq:register form {FORM_TYPE muc#register_roomnick} 1}

test muc-register-get-no-form {a registration answer without a form delivers an empty dict} \
    {*}$muc_common \
    -body {
        set ::got unset
        c muc get_registration -jid room@muc.example.com \
            -command [list apply {{f} { set ::got $f }}]
        muca_answer result { j query -ns jabber:iq:register }
        set ::got
    } -result {}

test muc-register-set-submits-form {set_registration submits the filled form inside jabber:iq:register} \
    {*}$muc_common \
    -body {
        set form [dict create type form fields [list \
            [dict create var FORM_TYPE type hidden value [list http://jabber.org/protocol/muc#register]] \
            [dict create var note type fixed value [list {Pick a nick}]] \
            [dict create var muc#register_roomnick type text-single value [list me]]]]
        set ::got NEVER
        c muc set_registration -jid room@muc.example.com -form $form \
            -command [list apply {{st} { set ::got [list answered $st] }}]
        set x [xsearch [muca_req] query -ns jabber:iq:register x -ns jabber:x:data -get node]
        set shape [list [xsearch $x -get @type] \
            [lmap f [xsearch $x field] {xsearch $f -get @var}] \
            [xsearch $x field @var muc#register_roomnick value -get body]]
        muca_answer result {}
        list {*}$shape $::got
    } -result {submit {FORM_TYPE muc#register_roomnick} me {answered {}}}

# -- reserved_nick -------------------------------------------------------------

test muc-reserved-nick-read {reserved_nick asks the x-roomuser-item node and delivers the identity name} \
    {*}$muc_common \
    -body {
        set ::got unset
        c muc reserved_nick -jid room@muc.example.com \
            -command [list apply {{n} { set ::got $n }}]
        set node [xsearch [muca_req] query -ns http://jabber.org/protocol/disco#info -get @node]
        muca_answer result {
            j query -ns http://jabber.org/protocol/disco#info -node x-roomuser-item {
                j identity -category conference -type text -name thirdwitch
            }
        }
        list $node $::got
    } -result {x-roomuser-item thirdwitch}

test muc-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused list query is an error <MethodError> naming the method and the account, never silence} \
    {*}$muc_common \
    -body {
        set ::got none
        set me [method_errors {
            c muc get_list -jid room@muc.example.com -what admins \
                -command [list apply {{items} { set ::got $items }}]
            muca_answer error { j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas } }
        }]
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [expr {[dict get $e -acc] ne ""}] [dict get $e -message]
    } -result {none 1 muc get_list 1 {You do not have permission to do that}}

test muc-reserved-nick-error-is-empty {a room that refuses the reserved-nick query delivers ""} \
    {*}$muc_common \
    -body {
        set ::got unset
        c muc reserved_nick -jid room@muc.example.com \
            -command [list apply {{n} { set ::got $n }}]
        muca_answer error {
            j error -type cancel {
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }
        set ::got
    } -result {}

test muc-reserved-nick-no-command {a reserved-nick answer with no -command is dropped} \
    {*}$muc_common \
    -body {
        c muc reserved_nick -jid room@muc.example.com
        muca_answer result { j query -ns http://jabber.org/protocol/disco#info }
    } -result {}

# -- decline ------------------------------------------------------------------

test muc-decline-with-reason {decline sends a muc#user decline to the room, with the reason} \
    {*}$muc_common \
    -body {
        c muc decline -jid room@muc.example.com -to inviter@example.com -reason busy
        set m [muca_req]
        list [dict get $m tag] [xsearch $m -get @to] \
             [xsearch $m x -ns http://jabber.org/protocol/muc#user decline -get @to] \
             [xsearch $m x decline reason -get body]
    } -result {message room@muc.example.com inviter@example.com busy}

test muc-decline-without-reason {decline without -reason carries no <reason/>} \
    {*}$muc_common \
    -body {
        c muc decline -jid room@muc.example.com -to inviter@example.com
        llength [xsearch [muca_req] x decline reason]
    } -result {0}

# -- status -------------------------------------------------------------------

test muc-status-sends-show-and-status {status sends presence with show and status to our occupant jid} \
    {*}$muc_common \
    -body {
        muca_join room@muc.example.com me
        c muc status -jid Room@muc.example.com -show away -status lunch
        set p [muca_req]
        list [xsearch $p -get @to] [xsearch $p show -get body] [xsearch $p status -get body]
    } -result {room@muc.example.com/me away lunch}

test muc-status-bare {status with neither -show nor -status sends a bare presence} \
    {*}$muc_common \
    -body {
        muca_join room@muc.example.com me
        c muc status -jid room@muc.example.com
        set p [muca_req]
        list [xsearch $p -get @to] [llength [xsearch $p show]] [llength [xsearch $p status]]
    } -result {room@muc.example.com/me 0 0}

test muc-status-not-joined-writes-nothing {status for a room we are not in writes nothing} \
    {*}$muc_common \
    -body {
        set before [llength [c.conn get_written]]
        c muc status -jid other@muc.example.com -show dnd
        expr {[llength [c.conn get_written]] - $before}
    } -result {0}

# -- The owner's and admin's calls answer a refusal as a refusal --------------

# Each owner or admin call against a room that refuses it: the refusal
# reaches -onerror as text, and -command never hears it as a success.
foreach {call extra} {
    set_config     {-form {type submit fields {}}}
    cancel_config  {}
    create_instant {}
    set_registration   {-form {type submit fields {}}}
    destroy_room   {}
    kick           {-nick troll}
    role           {-nick troll -role visitor}
    affiliation    {-target troll@example.com -affiliation outcast}
} {
    test muc-$call-refusal-goes-to-onerror "a refused $call answers -onerror, not -command" \
        {*}$muc_common \
        -body [string map [list @CALL@ $call @EXTRA@ $extra] {
            set ::got {}
            c muc @CALL@ -jid room@muc.example.com @EXTRA@ \
                -command [list apply {{r} { lappend ::got ok }}] \
                -onerror [list apply {{e} { lappend ::got error $e }}]
            muca_answer error {
                j error -type auth {
                    j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
                }
            }
            set ::got
        }] -result {error {You do not have permission to do that}}

    test muc-$call-success-goes-to-command "an accepted $call answers -command with \"\", not the room's stanza" \
        {*}$muc_common \
        -body [string map [list @CALL@ $call @EXTRA@ $extra] {
            set ::got {}
            c muc @CALL@ -jid room@muc.example.com @EXTRA@ \
                -command [list apply {{r} { lappend ::got ok $r }}] \
                -onerror [list apply {{e} { lappend ::got error $e }}]
            muca_answer result {}
            set ::got
        }] -result {ok {}}
}

# -- What each admin and owner call puts on the wire ---------------------------

test muc-kick-payload {kick asks the room for role none by nick, with the reason} \
    {*}$muc_common \
    -body {
        c muc kick -jid room@muc.example.com -nick troll -reason "be nice"
        set q [muca_req]
        list [xsearch $q -get @type] [xsearch $q -get @to] \
            [xsearch $q query -ns http://jabber.org/protocol/muc#admin item -get @nick] \
            [xsearch $q query item -get @role] [xsearch $q query item reason -get body] \
            [xsearch $q query item -get @jid] [xsearch $q query item -get @affiliation]
    } -result {set room@muc.example.com troll none {be nice} {} {}}

test muc-role-payload {role asks for the role by nick and carries no reason when none is given} \
    {*}$muc_common \
    -body {
        c muc role -jid room@muc.example.com -nick newbie -role participant
        set q [muca_req]
        list [xsearch $q -get @type] \
            [xsearch $q query -ns http://jabber.org/protocol/muc#admin item -get @nick] \
            [xsearch $q query item -get @role] [llength [xsearch $q query item reason]]
    } -result {set newbie participant 0}

test muc-affiliation-payload {affiliation asks for the affiliation by bare JID, with the nick and the reason} \
    {*}$muc_common \
    -body {
        c muc affiliation -jid room@muc.example.com -target troll@example.com \
            -affiliation outcast -nick troll -reason spam
        set q [muca_req]
        list [xsearch $q -get @type] [xsearch $q -get @to] \
            [xsearch $q query -ns http://jabber.org/protocol/muc#admin item -get @jid] \
            [xsearch $q query item -get @affiliation] [xsearch $q query item -get @nick] \
            [xsearch $q query item reason -get body] [xsearch $q query item -get @role]
    } -result {set room@muc.example.com troll@example.com outcast troll spam {}}

test muc-destroy-payload {destroy_room sends a muc#owner <destroy/> with the alternative room, reason and password} \
    {*}$muc_common \
    -body {
        c muc destroy_room -jid room@muc.example.com -altRoom new@muc.example.com \
            -reason moved -password pw
        set q [muca_req]
        list [xsearch $q -get @type] [xsearch $q -get @to] \
            [xsearch $q query -ns http://jabber.org/protocol/muc#owner destroy -get @jid] \
            [xsearch $q query destroy reason -get body] \
            [xsearch $q query destroy password -get body]
    } -result {set room@muc.example.com new@muc.example.com moved pw}

test muc-destroy-bare-payload {destroy_room with nothing else sends an empty <destroy/>} \
    {*}$muc_common \
    -body {
        c muc destroy_room -jid room@muc.example.com
        set q [muca_req]
        list [xsearch $q query -ns http://jabber.org/protocol/muc#owner destroy -get @jid] \
            [llength [xsearch $q query destroy *]]
    } -result {{} 0}

test muc-config-set-payload {set_config submits the form inside a muc#owner query} \
    {*}$muc_common \
    -body {
        set form [dict create type submit fields [list \
            [dict create var FORM_TYPE type hidden value [list http://jabber.org/protocol/muc#roomconfig]] \
            [dict create var muc#roomconfig_roomname type text-single value [list Lobby]] \
            [dict create var muc#roomconfig_membersonly type boolean value [list 1]]]]
        c muc set_config -jid room@muc.example.com -form $form
        set q [muca_req]
        list [xsearch $q -get @type] \
            [xsearch $q query -ns http://jabber.org/protocol/muc#owner x -ns jabber:x:data -get @type] \
            [lmap f [xsearch $q query x field] {xsearch $f -get @var}] \
            [xsearch $q query x field @var muc#roomconfig_roomname value -get body] \
            [xsearch $q query x field @var muc#roomconfig_membersonly value -get body]
    } -result {set submit {FORM_TYPE muc#roomconfig_roomname muc#roomconfig_membersonly} Lobby 1}

test muc-create-instant-payload {create_instant submits an empty form, which takes the room's defaults} \
    {*}$muc_common \
    -body {
        c muc create_instant -jid room@muc.example.com
        set q [muca_req]
        list [xsearch $q -get @type] [xsearch $q -get @to] \
            [xsearch $q query -ns http://jabber.org/protocol/muc#owner x -ns jabber:x:data -get @type] \
            [llength [xsearch $q query x field]]
    } -result {set room@muc.example.com submit 0}
