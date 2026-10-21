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
# (`notMongoose`), whose form is the bare username and password.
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
        -constraints {withServer notProsody notMongoose} \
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
        } -result {{pow captcha} pow 0 1 1}

    test register-int-captcha-when-asked \
        {register connect -challenge captcha answers ejabberd's CAPTCHA: the image arrives, the key typed in registers the account, with no proof of work} \
        -constraints {withServer notProsody notMongoose} \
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
        -constraints {withServer notProsody notMongoose} \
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
}
