# A push target at a public App Server (push set_public_target, since 1.2.17)
# against a real server's stock XEP-0357: ejabberd's mod_push and Prosody's
# mod_cloud_notify, both in the rigs. The rig's external component
# (component.example.local, helpers.tcl server_component) stands in for
# apushd's public path: it offers the ad-hoc command https://ns.another.im/push/register/0
# and answers a secret bound to the module, node, tag and the requester's
# domain, as apushd does (AP-PROGRESS: "<keyid>.<HMAC>"), and it takes the
# publishes the server sends it (XEP-0357 §7). The account registers, its
# stream goes, a message comes for it, and the server's publish must carry
# the publish-options libtacky enabled with -- pushModule, secret, apushTag --
# and none of our own fields (the mute lists, the envelope key, apushCalls,
# apushRead), from the account's domain. remove_target withdraws it: the
# next message gives no publish.
#
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component

# A server with mod_apush refuses a stock registration at its own push.<domain>
# ("this push service takes apush registrations only"), which the component is
# on that rig unless XMPP_COMPONENT_DOMAIN says another.
::tcltest::testConstraint stockPush [expr {![info exists ::env(XMPP_APUSH)] || $::env(XMPP_APUSH) ne "1"
    || $::test::server::COMPONENT_DOMAIN ne "push.example.local"}]

namespace eval ::test::push_public_int {

    variable HOST "example.local"
    variable TIMEOUT 15000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable NODE_CMD "https://ns.another.im/push/register/0"
    variable C ""
    variable Events {}
    # Every publish the stand-in App Server took: {from node fields} each,
    # fields a dict var -> first value.
    variable Publishes {}
    # The command's requests, as {from values}.
    variable Registrations {}
    variable _counter 0

    proc onEvent {h ev} {
        variable Events
        lappend Events [list $h $ev]
        set [namespace current]::tick 1
    }

    proc secretFor {module node tag from} {
        set domain [lindex [split [lindex [split $from /] 0] @] end]
        return "1.[binary encode hex "$module|$node|$tag|$domain"]"
    }

    # apushd's registration command, stateless: the secret is the requester's.
    proc register {h req} {
        variable Registrations
        set values [dict get $req values]
        set v [lambda {values k} { expr {[dict exists $values $k] ? [lindex [dict get $values $k] 0] : ""} }]
        set module [{*}$v $values push-module]
        set node [{*}$v $values node]
        set tag [{*}$v $values tag]
        lappend Registrations [list [dict get $req from] $module $node $tag]
        if {$module eq "" || $node eq ""} {
            tacky::xmpp::component fail bad-request -text "push-module and node are required"
        }
        set form [dict create type result title "" instructions "" fields [list \
            [dict create var FORM_TYPE type hidden label "" required 0 desc "" value [list $::test::push_public_int::NODE_CMD]] \
            [dict create var secret type text-single label "" required 0 desc "" \
                value [list [secretFor $module $node $tag [dict get $req from]]]]]]
        return [dict create status completed form $form notes {} state done]
    }

    proc lambda {params body} { list apply [list $params $body] }

    # A XEP-0357 §7 publish: noted and answered.
    proc publish {h req} {
        variable Publishes
        set from [dict get $req attrs from]
        set node [xsearch $req pubsub publish -get @node]
        set fields [dict create]
        foreach f [xsearch $req pubsub publish-options x field] {
            dict set fields [xsearch $f -get @var] [xsearch $f value -get body]
        }
        lappend Publishes [list $from $node $fields]
        set [namespace current]::tick 1
        tacky::xmpp::component reply $h $req ""
    }

    proc componentUp {} {
        variable C
        variable Events
        variable NODE_CMD
        if {$C ne "" && [dict get [tacky::xmpp::component status $C] ready]} return
        if {$C eq ""} {
            set c [server_component]
            set C [tacky::xmpp::component new -domain [dict get $c domain] \
                -secret [dict get $c secret] -host [server_address] -port [dict get $c port] \
                -name "Push stand-in" -backoff {500} -command [namespace current]::onEvent]
            tacky::xmpp::component disco $C identity pubsub push -name "Push stand-in"
            tacky::xmpp::component adhoc $C command $NODE_CMD -name "Register" \
                -command [namespace current]::register
            tacky::xmpp::component handle $C iq set http://jabber.org/protocol/pubsub \
                [namespace current]::publish
        }
        set from [llength $Events]
        tacky::xmpp::component connect $C
        set end [expr {[clock milliseconds] + 10000}]
        while {![dict get [tacky::xmpp::component status $C] ready]} {
            if {[clock milliseconds] > $end} { error "the component never became ready" }
            after 50 [list set [namespace current]::tick 0]
            vwait [namespace current]::tick
        }
    }

    proc waitFor {script {timeout ""}} {
        variable TIMEOUT
        if {$timeout eq ""} { set timeout $TIMEOUT }
        set end [expr {[clock milliseconds] + $timeout}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $end} { return 0 }
            set id [after 50 [list set [namespace current]::tick 0]]
            vwait [namespace current]::tick
            after cancel $id
        }
        return 1
    }

    proc ask {script} {
        variable TIMEOUT
        set var [namespace current]::_ask_[incr [namespace current]::_counter]
        set $var ""
        set ok [list apply {{var args} { set $var [list ok [lindex $args 0]] }} $var]
        set err [list apply {{var args} { set $var [list error [lindex $args 0]] }} $var]
        uplevel 1 [string map [list %OK [list $ok] %ERR [list $err]] $script]
        wait_var $var $TIMEOUT
        set r [set $var]
        unset $var
        return $r
    }

    proc bringUp {} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable Publishes {}
        variable Registrations {}
        componentUp
        server_tacky
        foreach {acc user pass} [list $ROMEO romeo romeopass $JULIET juliet julietpass] {
            tacky account add -acc $acc -password $pass -domain $HOST -username $user
            tacky account enable -acc $acc
        }
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local -jid ""}
            {conn <State> -acc juliet@example.local -state connected}
            {message <CatchupDone> -acc juliet@example.local -jid ""}
        } 30000
        if {![waitFor {[[tacky client $ROMEO] push supported] ne "unknown"}]} {
            error "push supported never resolved -- does the rig enable XEP-0357?"
        }
    }

    proc cleanup {} {
        variable ROMEO
        catch {push_forget $ROMEO $::test::server::COMPONENT_DOMAIN int-public-tok int-public-gone}
        catch {server_tacky_destroy}
    }

    # Romeo's socket goes without a footer and without a word about push
    # (`conn suspend`, a phone put away): the server holds the session
    # (XEP-0198), and mod_push and mod_cloud_notify push for what reaches a
    # hibernated session.
    proc romeoAway {} {
        variable ROMEO
        # MongooseIM pushes for a held session only when its app had said it
        # was in the background (XEP-0352).
        if {![::tcltest::testConstraint notMongoose]} { tacky conn set_active -active 0 -acc $ROMEO }
        [tacky client $ROMEO] conn suspend
        waitFor {[[tacky client $ROMEO] conn state] eq "suspended"}
    }

    proc julietWrites {body} {
        variable ROMEO
        variable JULIET
        tacky message send -acc $JULIET -chat $ROMEO -body $body
    }

    set common {
        -constraints {withServer}
        -setup { ::test::push_public_int::bringUp }
        -cleanup { ::test::push_public_int::cleanup }
    }

    test push-public-int-standard-without-tacky \
        {the rig's account has standard XEP-0357 and no App Server of ours: push support says so} \
        {*}$common -body {
            variable ROMEO
            set s [[tacky client $ROMEO] push support]
            list [dict get $s standard] [dict get $s tacky]
        } -result {supported {}}

    test push-public-int-registered-and-pushed-with-our-fields-only \
        {set_public_target runs the register command and enables; with Romeo away, Juliet's message makes the server publish to the App Server from example.local with pushModule, the secret it handed out and apushTag, and nothing of ours} \
        {*}$common -constraints {withServer stockPush} -body {
            variable ROMEO
            variable Publishes
            variable Registrations
            set svc $::test::server::COMPONENT_DOMAIN
            catch {[tacky client $ROMEO] conn console_backlog 400}
            set r [ask {
                [tacky client $ROMEO] push set_public_target -serviceJid $svc \
                    -node int-public-tok -module webpush -tag rt1 -command %OK -onerror %ERR
            }]
            # A chat mute: a target of ours would carry it as apushMuted.
            [tacky client $ROMEO] chats mute -jid nobody@example.local
            waitFor 0 1000
            romeoAway
            julietWrites "a push for romeo"
            set got [waitFor {[llength $Publishes] > 0} 20000]
            if {!$got} {
                variable Events
                puts stderr "DIAG state=[[tacky client $ROMEO] conn state] targets=[[tacky client $ROMEO] push targets]"
                puts stderr "DIAG events=[lrange $Events end-5 end]"
                catch {foreach e [[tacky client $ROMEO] conn console 1] { if {[string match *push* [dict get $e xml]]} { puts stderr "DIAG [dict get $e dir] [dict get $e xml]" } }}
            }
            lassign [lindex $Publishes 0] from node fields
            set ours [lmap k [dict keys $fields] {
                if {![string match apush* $k] || $k eq "apushTag"} continue
                set k
            }]
            list $r [lrange [lindex $Registrations 0] 1 end] \
                [string match *@* [lindex $Registrations 0 0]] $got $from $node \
                [dict getdef $fields pushModule -] \
                [expr {[dict getdef $fields secret -] eq [secretFor webpush int-public-tok rt1 $ROMEO]}] \
                [dict getdef $fields apushTag -] $ours
        } -result {{ok {}} {webpush int-public-tok rt1} 1 1 example.local int-public-tok webpush 1 rt1 {}}

    test push-public-int-removed-gives-no-publish \
        {remove_target withdraws the registration: Romeo away, Juliet's message makes no publish} \
        {*}$common -constraints {withServer stockPush} -body {
            variable ROMEO
            variable Publishes
            set svc $::test::server::COMPONENT_DOMAIN
            set r [ask {
                [tacky client $ROMEO] push set_public_target -serviceJid $svc \
                    -node int-public-gone -module webpush -command %OK -onerror %ERR
            }]
            [tacky client $ROMEO] push remove_target -serviceJid $svc -node int-public-gone
            # The disable's answer, before the stream goes.
            waitFor 0 1000
            romeoAway
            julietWrites "no push for romeo"
            # Only this node's: a session an earlier case left hibernated
            # holds its own registration.
            set got [waitFor {[llength [lsearch -all -index 1 $Publishes int-public-gone]] > 0} 5000]
            list $r $got
        } -result {{ok {}} 0}

    test push-public-int-cleanup-component {the stand-in App Server goes} -body {
        variable C
        catch {tacky::xmpp::component destroy $C}
        set C ""
    } -result ""
}

cleanupTests
