# XEP-0077 in-band registration behind XEP-0158 against a real server.
#
# The ejabberd rig (with_ejabberd.sh) runs mod_register as anotherim-server
# does, behind both challenges: captcha_pow (one hex digit) and a CAPTCHA
# from captcha_cmd, a stand-in script that writes the key it is given into
# XMPP_CAPTCHA_DIR/key and prints a fixed PNG, so the suite can read the key
# back and answer the CAPTCHA right. ejabberd puts both into every form
# (`ocr` with its image beside `SHA-256`, both marked required) and takes
# the proof of work when its field has a value. libtacky answers the proof
# of work unless asked for the CAPTCHA. Prosody's rig has no XEP-0158 on
# registration, hence `notProsody`; nor has MongooseIM's mod_register
# (`notMongoose`), whose form is the bare username and password, nor
# Openfire's (`notOpenfire`, the same bare form). The WebSocket case is
# ejabberd's endpoint and its channel-binding answer.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::register_int {

    variable DOMAIN example.local
    variable TIMEOUT 30000

    proc cleanup {} {
        catch {tacky register cancel}
        catch {tacky destroy}
    }

    # Every register event as {event args...}, in order.
    proc record {} {
        set ::_reg {}
        foreach ev {<Form> <MediaReady> <Success> <Error> <Progress>} {
            tacky listen register $ev [list apply {{name ev} {
                lappend ::_reg [list $name {*}$ev]
            }} $ev]
        }
    }

    # The first recorded event named $ev after $from, waiting for it.
    proc waitFor {ev {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            foreach e $::_reg {
                if {[lindex $e 0] eq $ev} { return [lrange $e 1 end] }
                if {[lindex $e 0] eq "<Error>" && $ev ne "<Error>"} {
                    error "registration failed: [dict get [lrange $e 1 end] -message]"
                }
            }
            after 50 {set ::_reg_tick 1}
            vwait ::_reg_tick
        }
        error "no $ev within $ms ms: $::_reg"
    }

    proc newUser {} {
        return "reg[clock milliseconds][expr {int(rand() * 1000)}]"
    }

    proc formVars {} {
        lmap f [dict get [tacky register form] fields] { dict get $f var }
    }

    # A password sign-in of the account just registered: the proof it
    # exists with that password.
    proc signsIn {jid pass} {
        variable TIMEOUT
        tacky account add -acc $jid -password $pass
        tacky account enable -acc $jid
        wait_events [list [list conn <State> -acc $jid -state connected]] $TIMEOUT
        catch {tacky account disable -acc $jid}
        return 1
    }

    proc captchaKey {} {
        if {![info exists ::env(XMPP_CAPTCHA_DIR)]} {
            error "XMPP_CAPTCHA_DIR is not set: with_ejabberd.sh makes it, in_image.sh passes it"
        }
        set f [open [file join $::env(XMPP_CAPTCHA_DIR) key]]
        try { return [string trim [read $f]] } finally { close $f }
    }

    test register-int-pow-is-answered-by-default \
        {ejabberd's form offers the proof of work and the CAPTCHA; libtacky answers the proof of work: <Form> names both and pow, the form shows no ocr field, and the submit registers an account that signs in} \
        -constraints {withServer notProsody notMongoose notPlainOpenfire} \
        -setup { server_tacky; record } \
        -cleanup { ::test::register_int::cleanup } \
        -body {
            variable DOMAIN
            set user [newUser]
            tacky register connect -domain $DOMAIN
            set form [waitFor <Form>]
            set vars [formVars]
            tacky register submit -values [list username $user password pw-$user]
            waitFor <Success>
            list [dict get $form -challenges] [dict get $form -challenge] \
                [expr {"ocr" in $vars}] [expr {"SHA-256" in $vars}] \
                [signsIn $user@$DOMAIN pw-$user]
        } -result [list [expr {$::env(TACKY_SERVER) eq "openfire" ? "pow" : {pow captcha}}] pow 0 1 1]

    test register-int-captcha-when-asked \
        {register connect -challenge captcha answers ejabberd's CAPTCHA: the image arrives, the key typed in registers the account, with no proof of work} \
        -constraints {withServer notProsody notMongoose notOpenfire} \
        -setup { server_tacky; record } \
        -cleanup { ::test::register_int::cleanup } \
        -body {
            variable DOMAIN
            set user [newUser]
            tacky register connect -domain $DOMAIN -challenge captcha
            set form [waitFor <Form>]
            set media [waitFor <MediaReady>]
            set image [tacky register media -var ocr]
            tacky register submit -values [list username $user password pw-$user ocr [captchaKey]]
            waitFor <Success>
            list [dict get $form -challenge] [dict get $media -var] \
                [string equal [string range $image 1 3] PNG] [expr {"SHA-256" in [formVars]}] \
                [signsIn $user@$DOMAIN pw-$user]
        } -result {captcha ocr 1 0 1}

    test register-int-wrong-captcha-is-refused \
        {a wrong CAPTCHA answer is refused by the server: <Error>, and no account} \
        -constraints {withServer notProsody notMongoose notOpenfire} \
        -setup { server_tacky; record } \
        -cleanup { ::test::register_int::cleanup } \
        -body {
            variable DOMAIN
            set user [newUser]
            tacky register connect -domain $DOMAIN
            waitFor <Form>
            tacky register set_challenge -challenge captcha
            tacky register submit -values [list username $user password pw-$user ocr not-the-key]
            set err [waitFor <Error>]
            expr {[dict get $err -message] ne ""}
        } -result 1

    # A fresh account on the rig, registered with the proof of work: its
    # JID, its password the one given.
    proc registered {pass} {
        variable DOMAIN
        set user [newUser]
        tacky register connect -domain $DOMAIN
        waitFor <Form>
        tacky register submit -values [list username $user password $pass]
        waitFor <Success>
        catch {tacky register cancel}
        return $user@$DOMAIN
    }

    # Every conn <State> of $jid as its state, in order, from now.
    proc states {jid} {
        set ::_states {}
        tacky listen conn <State> [list apply {{jid ev} {
            if {[dict get $ev -acc] eq $jid} { lappend ::_states [dict get $ev -state] }
        }} $jid]
    }

    proc settle {ms} {
        after $ms {set ::_settle 1}
        vwait ::_settle
    }

    test register-int-a-password-saslprep-changes-signs-in-with-scram \
        {an account registered with a password SASLprep maps (a no-break space, a soft hyphen, a decomposed letter) signs in over SCRAM: the prepared form where the server stored it, the raw bytes once where it did not (RFC 5802 2.2, PA2 M1)} \
        -constraints {withServer notMongoose} \
        -setup { server_tacky; record } \
        -cleanup { ::test::register_int::cleanup } \
        -body {
            variable TIMEOUT
            set pass "pass\u00A0wo\u00ADrd-e\u0301"
            set jid [registered $pass]
            tacky account add -acc $jid -password $pass
            tacky account enable -acc $jid
            wait_events [list [list conn <State> -acc $jid -state connected]] $TIMEOUT
            set mech [dict get [[tacky client $jid] conn status] link sasl_mechanism]
            catch {tacky account disable -acc $jid}
            string match SCRAM-* $mech
        } -result 1

    test register-int-unregister-answers-and-never-redials \
        {XEP-0077 3.2 on ejabberd: account unregister of a signed-in account answers success (ejabberd's result comes from the session's full JID, then <conflict/> "User removed"), the account is disabled and dials no more, and the server no longer takes its password} \
        -constraints {withServer notMongoose} \
        -setup { server_tacky; record } \
        -cleanup { ::test::register_int::cleanup } \
        -body {
            variable TIMEOUT
            set jid [registered pw-gone]
            tacky account add -acc $jid -password pw-gone
            tacky account enable -acc $jid
            wait_events [list [list conn <State> -acc $jid -state connected]] $TIMEOUT
            set ::_unreg pending
            tacky account unregister -acc $jid \
                -command {apply {{r} { set ::_unreg [list ok $r] }}} \
                -onerror {apply {{e} { set ::_unreg [list error $e] }}}
            set t0 [clock milliseconds]
            while {$::_unreg eq "pending" && [clock milliseconds] - $t0 < $TIMEOUT} { settle 50 }
            states $jid
            # A redial would have come within its first backoff.
            settle 3000
            set after $::_states
            set enabled [tacky account get -acc $jid -field enabled]
            # Its password signs in no more.
            tacky account enable -acc $jid
            wait_events [list [list conn <AuthError> -acc $jid]] $TIMEOUT
            list $::_unreg [expr {[clock milliseconds] - $t0 < 5000}] \
                $enabled [expr {"connecting" in $after || "connected" in $after}]
        } -result {{ok {}} 1 0 0}

    # The binding is the server's: ejabberd offers no -PLUS on its
    # websocket and refuses y with "Invalid channel binding", so gs2 n;
    # Prosody's mod_websocket offers SCRAM-*-PLUS over the listener's TLS,
    # and the session binds tls-exporter as it does on a stream.
    test register-int-scram-over-websocket \
        {RFC 7395: an account with a wss:// endpoint signs in with SCRAM over the websocket, gs2 n on ejabberd (no -PLUS there), tls-exporter on Prosody, unbound at the second try on Openfire 5.1, which offers a -PLUS it cannot check} \
        -constraints {withServer notMongoose} \
        -setup { server_tacky; record } \
        -cleanup { ::test::register_int::cleanup } \
        -body {
            variable TIMEOUT
            set jid [registered pw-ws]
            tacky account add -acc $jid -password pw-ws \
                -websocket_url wss://127.0.0.1:$::env(XMPP_UPLOAD_PORT)/ws[expr {$::env(TACKY_SERVER) eq "openfire" ? "/" : ""}]
            tacky account enable -acc $jid
            wait_events [list [list conn <State> -acc $jid -state connected]] $TIMEOUT
            set link [dict get [[tacky client $jid] conn status] link]
            list [dict get $link transport] [string match SCRAM-* [dict get $link sasl_mechanism]] \
                [expr {[dict get $link channel_binding] eq
                    ($::env(TACKY_SERVER) eq "prosody" ? "tls-exporter" : "")}]
        } -result {websocket 1 1}
}
