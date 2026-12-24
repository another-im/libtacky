# Registering with a service, a gateway above all: XEP-0077 jabber:iq:register
# towards a JID (search.tcl GatewayRegistration, GatewayRegister,
# GatewayUnregister) and XEP-0100 4.1 and 4.3's roster steps around it.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set gwreg_common [tacky_env -mock conn \
    -account user@example.com \
    -bound-jid user@example.com/res1 \
    -extra-setup {$::_client.conn clear}]

set ::GW tg.example.com

# The last iq written, of the given namespace.
proc gwreg_last_iq {ns} {
    set found ""
    foreach st [$::_client.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st query -ns $ns -get tag] ne ""} { set found $st }
    }
    return $found
}

# Answer the last jabber:iq:register iq with BODY (a j script) as its
# result, or as an error when ERROR names a condition.
proc gwreg_answer {body {error ""} {text ""}} {
    set iq [gwreg_last_iq jabber:iq:register]
    if {$error eq ""} {
        $::_client.conn feed [j iq -type result -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] $body]
    } else {
        set err [list j $error -ns urn:ietf:params:xml:ns:xmpp-stanzas]
        if {$text ne ""} { append err "\n" [list j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text] }
        $::_client.conn feed [j iq -type error -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] \
            "$body\n[list j error -type modify $err]"]
    }
    update idletasks
    return $iq
}

# Answer every disco#info question to JIDs in GATEWAYS as a gateway's.
proc gwreg_answer_disco {gateways} {
    foreach st [$::_client.conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st query -ns http://jabber.org/protocol/disco#info -get tag] eq ""} continue
        set to [xsearch $st -get @to]
        $::_client.conn feed [j iq -type result -id [xsearch $st -get @id] -from $to [list j query -ns http://jabber.org/protocol/disco#info \
            [list j identity -category [expr {$to in $gateways ? "gateway" : "server"}] -type [expr {$to in $gateways ? "telegram" : "im"}]]]]
    }
    update idletasks
}

# What was written: {tag type to} of each presence, and of each roster set's item {jid subscription}.
proc gwreg_written {} {
    set out {}
    foreach st [$::_client.conn get_written] {
        switch -- [dict get $st tag] {
            presence { lappend out [list presence [xsearch $st -get @type] [xsearch $st -get @to]] }
            iq {
                set item [xsearch $st query -ns jabber:iq:roster item -get node]
                if {$item ne ""} { lappend out [list roster [xsearch $item -get @jid] [xsearch $item -get @subscription]] }
            }
        }
    }
    return $out
}

proc gwreg_put {jid sub} {
    [$::_client roster S] commit [list [::tacky::core::storage::op_roster_put \
        [$::_client roster A] $jid -name "" -subscription $sub -ask "" -groups {} -approved 0]]
}

# -- registration: the get ------------------------------------------------------

test gateway-registration-reads-a-data-form {registration asks jabber:iq:register of the service and answers its data form, instructions and an inline image by field} \
    {*}$gwreg_common \
    -body {
        set ::got ""
        $_client gateway registration -jid $::GW -command {apply {{r} { set ::got $r }}}
        set png "not really a png"
        set cid [::tacky::bob::cid $png]
        set iq [gwreg_answer [list j query -ns jabber:iq:register [string map [list @CID@ $cid @B64@ [binary encode base64 $png]] {
            j instructions -body "Link your Telegram account."
            j x -ns jabber:x:data -type form {
                j field -var FORM_TYPE -type hidden { j value -body jabber:iq:register }
                j field -var step -type hidden { j value -body qr }
                j field -var qr -type fixed -label "QR code" {
                    j media -ns urn:xmpp:media-element { j uri -type image/png -body cid:@CID@ }
                }
                j field -var phone -type text-single -label "Phone number"
            }
            j data -ns urn:xmpp:bob -cid @CID@ -type image/png -body @B64@
        }]]]
        list [xsearch $iq -get @type] [xsearch $iq -get @to] [dict get $::got registered] \
            [dict get $::got instructions] [lmap f [dict get $::got form fields] { dict get $f var }] \
            [dict exists $::got form legacy] [dict keys [dict get $::got media]] \
            [binary decode base64 [dict get $::got media qr data]]
    } -result {get tg.example.com 0 {Link your Telegram account.} {FORM_TYPE step qr phone} 0 qr {not really a png}}

test gateway-registration-asked-together-is-one-request {callers asking one service while its answer is out share one jabber:iq:register get, and each is answered} \
    {*}$gwreg_common \
    -body {
        set ::got {}
        foreach who {a b c} {
            $_client gateway registration -jid $::GW \
                -command [list apply {{who r} { lappend ::got [list $who [dict get $r registered]] }} $who]
        }
        set asked [llength [lmap st [$::_client.conn get_written] {
            expr {[xsearch $st query -ns jabber:iq:register -get tag] ne "" ? $st : [continue]}
        }]]
        gwreg_answer {j query -ns jabber:iq:register { j registered; j username -body u }}
        $_client gateway registration -jid $::GW -command {apply {{r} {}}}
        set again [llength [lmap st [$::_client.conn get_written] {
            expr {[xsearch $st query -ns jabber:iq:register -get tag] ne "" ? $st : [continue]}
        }]]
        list $asked $::got $again
    } -result {1 {{a 1} {b 1} {c 1}} 2}

test gateway-registration-says-registered {a <registered/> in the answer is registered 1, with the fields it still carries} \
    {*}$gwreg_common \
    -body {
        set ::got ""
        $_client gateway registration -jid $::GW -command {apply {{r} { set ::got $r }}}
        gwreg_answer {j query -ns jabber:iq:register {
            j registered
            j instructions -body "Linked to Telegram as Ann."
            j username -body ann
        }}
        list [dict get $::got registered] [dict get $::got instructions] [dict get $::got form legacy] \
            [lmap f [dict get $::got form fields] { list [dict get $f var] [dict get $f value] }]
    } -result {1 {Linked to Telegram as Ann.} 1 {{username ann}}}

test gateway-registration-legacy-fields-only {a legacy answer is the 3.1 fields made into a form; <registered/>, <remove/> and unknown elements are no fields} \
    {*}$gwreg_common \
    -body {
        set ::got ""
        $_client gateway registration -jid $::GW -command {apply {{r} { set ::got $r }}}
        gwreg_answer {j query -ns jabber:iq:register {
            j instructions -body "Your ICQ number and password"
            j username
            j password
            j key -body k1
            j frobnicate
        }}
        list [dict get $::got registered] \
            [lmap f [dict get $::got form fields] { list [dict get $f var] [dict get $f type] }]
    } -result {0 {{username text-single} {password text-private} {key hidden}}}

test gateway-registration-without-fields-has-no-form {an answer that asks nothing has no form, and a web redirect is its url} \
    {*}$gwreg_common \
    -body {
        set ::got ""
        $_client gateway registration -jid $::GW -command {apply {{r} { set ::got $r }}}
        gwreg_answer {j query -ns jabber:iq:register {
            j instructions -body "Register on the web"
            j x -ns jabber:x:oob { j url -body https://example.com/join }
        }}
        list [dict exists $::got form] [dict get $::got url] [dict get $::got instructions]
    } -result {0 https://example.com/join {Register on the web}}

test gateway-registration-error-goes-to-onerror {a service that refuses the get reaches -onerror with its words} \
    {*}$gwreg_common \
    -body {
        set ::err ""
        $_client gateway registration -jid $::GW -command {apply {{r} {}}} -onerror {apply {{m} { set ::err $m }}}
        gwreg_answer {} service-unavailable
        set ::err
    } -result {The service does not register accounts (service-unavailable)}

test gateway-registration-drops-an-image-that-is-not-its-cid {an inline image whose bytes do not hash to its cid is not handed on} \
    {*}$gwreg_common \
    -body {
        set ::got ""
        $_client gateway registration -jid $::GW -command {apply {{r} { set ::got $r }}}
        set cid [::tacky::bob::cid other]
        gwreg_answer [list j query -ns jabber:iq:register [string map [list @CID@ $cid @B64@ [binary encode base64 "not it"]] {
            j x -ns jabber:x:data -type form {
                j field -var qr -type fixed {
                    j media -ns urn:xmpp:media-element { j uri -type image/png -body cid:@CID@ }
                }
                j field -var phone -type text-single
            }
            j data -ns urn:xmpp:bob -cid @CID@ -type image/png -body @B64@
        }]]
        dict get $::got media
    } -result {}

test gateway-registration-hands-on-only-a-web-redirect \
    {AUDIT 2026-10-25 #21: a redirect url that is not http(s) (javascript:, file:) is not handed to the host} \
    {*}$gwreg_common \
    -body {
        lmap u {javascript:alert(1) file:///etc/passwd HTTP://example.com/ok} {
            set ::got ""
            $_client gateway registration -jid $::GW -command {apply {{r} { set ::got $r }}}
            gwreg_answer [list j query -ns jabber:iq:register [string map [list @U@ $u] {
                j x -ns jabber:x:oob { j url -body {@U@} }
            }]]
            dict get $::got url
        }
    } -result {{} {} HTTP://example.com/ok}

test gateway-registration-hands-on-only-a-raster-image \
    {AUDIT 2026-10-25 #21: an inline image labelled image/svg+xml is not handed on, even when its bytes hash to its cid} \
    {*}$gwreg_common \
    -body {
        set ::got ""
        $_client gateway registration -jid $::GW -command {apply {{r} { set ::got $r }}}
        set svg {<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>}
        set cid [::tacky::bob::cid $svg]
        gwreg_answer [list j query -ns jabber:iq:register [string map [list @CID@ $cid @B64@ [binary encode base64 $svg]] {
            j x -ns jabber:x:data -type form {
                j field -var qr -type fixed {
                    j media -ns urn:xmpp:media-element { j uri -type image/svg+xml -body cid:@CID@ }
                }
                j field -var phone -type text-single
            }
            j data -ns urn:xmpp:bob -cid @CID@ -type image/svg+xml -body @B64@
        }]]
        dict get $::got media
    } -result {}

# -- register: the set ----------------------------------------------------------

test gateway-register-sends-a-data-form-back {register sends the form filled from values as a submit data form, and a result is registered 1} \
    {*}$gwreg_common \
    -body {
        set ::form ""
        $_client gateway registration -jid $::GW -command {apply {{r} { set ::form [dict get $r form] }}}
        gwreg_answer {j query -ns jabber:iq:register {
            j x -ns jabber:x:data -type form {
                j field -var FORM_TYPE -type hidden { j value -body jabber:iq:register }
                j field -var phone -type text-single -required 1
            }
        }}
        set ::got ""
        $_client gateway register -jid $::GW -form $::form -values {phone +3725551234} \
            -command {apply {{r} { set ::got $r }}}
        set iq [gwreg_answer {}]
        set x [xsearch $iq query -ns jabber:iq:register x -ns jabber:x:data -get node]
        list [xsearch $iq -get @type] [xsearch $x -get @type] \
            [lmap f [xsearch $x field] { list [xsearch $f -get @var] [xsearch $f value -get body] }] \
            $::got
    } -result {set submit {{FORM_TYPE jabber:iq:register} {phone +3725551234}} {registered 1}}

test gateway-register-sends-legacy-fields-back {a legacy form goes back as the 3.1 elements, the key as it came} \
    {*}$gwreg_common \
    -body {
        set ::form ""
        $_client gateway registration -jid $::GW -command {apply {{r} { set ::form [dict get $r form] }}}
        gwreg_answer {j query -ns jabber:iq:register { j username; j password; j key -body k1 }}
        $_client gateway register -jid $::GW -form $::form -values {username 1234 password secret} \
            -command {apply {{r} {}}}
        set iq [gwreg_last_iq jabber:iq:register]
        lmap c [dict get [xsearch $iq query -ns jabber:iq:register -get node] children] {
            list [dict get $c tag] [dict get $c body]
        }
    } -result {{username 1234} {password secret} {key k1}}

# Issue #145: a data form without a FORM_TYPE went back as the 3.1 elements,
# a field outside them dropped.
test gateway-register-sends-a-form-without-form-type-back {a data form that names no FORM_TYPE goes back as a data form with every field, also when legacy elements stand beside it, and its image still arrives} \
    {*}$gwreg_common \
    -body {
        set cid [::tacky::bob::cid png]
        lmap beside {{} {j username; j phone}} {
            set ::got ""
            $_client gateway registration -jid $::GW -command {apply {{r} { set ::got $r }}}
            gwreg_answer [list j query -ns jabber:iq:register "$beside\n[string map [list @CID@ $cid @B64@ [binary encode base64 png]] {
                j x -ns jabber:x:data -type form {
                    j field -var username -type text-single { j required }
                    j field -var qr -type fixed {
                        j media -ns urn:xmpp:media-element { j uri -type image/png -body cid:@CID@ }
                    }
                    j field -var colour -type text-single { j required }
                }
                j data -ns urn:xmpp:bob -cid @CID@ -type image/png -body @B64@
            }]"]
            $_client gateway register -jid $::GW -form [dict get $::got form] -values {username alice colour red} \
                -command {apply {{r} {}}}
            set q [xsearch [gwreg_last_iq jabber:iq:register] query -ns jabber:iq:register -get node]
            list [dict exists $::got form legacy] [dict keys [dict get $::got media]] \
                [lmap c [dict get $q children] { dict get $c tag }] \
                [lmap f [xsearch $q x field] { list [xsearch $f -get @var] [xsearch $f value -get body] }]
        }
    } -result {{0 qr x {{username alice} {colour red}}} {0 qr x {{username alice} {colour red}}}}

test gateway-register-refuses-a-value-without-its-field {a value for a field the form does not have is an error naming it, for a data form and a legacy one, and nothing is sent; an empty one is passed over, and a host's `true` for legacy is one} \
    {*}$gwreg_common \
    -body {
        set out {}
        set form {type form fields {{var phone type text-single label Phone required 0 desc "" value {}}}}
        foreach f [list $form [dict create {*}$form legacy true]] {
            $_client.conn clear
            lappend out [catch {$_client gateway register -jid $::GW -form $f -values {phone 1 colour red}} msg] $msg \
                [gwreg_last_iq jabber:iq:register]
            $_client gateway register -jid $::GW -form $f -values {phone 1 colour {}} -command {apply {{r} {}}}
            lappend out [lmap c [dict get [xsearch [gwreg_last_iq jabber:iq:register] query -get node] children] { dict get $c tag }]
        }
        set out
    } -result {1 {gateway register: the form has no field named colour; nothing was sent} {} x 1 {gateway register: the form has no field named colour; nothing was sent} {} phone}

test gateway-register-refuses-an-empty-required-field {a required field left empty is refused before anything is sent} \
    {*}$gwreg_common \
    -body {
        set form {type form fields {{var code type text-single label Code required 1 desc "" value {}}}}
        $_client.conn clear
        list [catch {$_client gateway register -jid $::GW -form $form -command {apply {{r} {}}}} msg] $msg \
            [gwreg_last_iq jabber:iq:register]
    } -result {1 {gateway register: Code is required} {}}

test gateway-register-takes-the-next-form-from-an-error {an error carrying a form in its query (XEP-0077 3.3's shape) is registered 0 with the next form and the error's text, not a failure} \
    {*}$gwreg_common \
    -body {
        set ::got ""
        set ::err ""
        set form {type form fields {{var FORM_TYPE type hidden label "" required 0 desc "" value jabber:iq:register} {var phone type text-single label Phone required 0 desc "" value {}}}}
        $_client gateway register -jid $::GW -form $form -values {phone +3725551234} \
            -command {apply {{r} { set ::got $r }}} -onerror {apply {{m} { set ::err $m }}}
        gwreg_answer {j query -ns jabber:iq:register {
            j instructions -body "Telegram sent you a login code."
            j x -ns jabber:x:data -type form {
                j field -var FORM_TYPE -type hidden { j value -body jabber:iq:register }
                j field -var step -type hidden { j value -body code }
                j field -var code -type text-single -label Code -required 1
            }
        }} not-authorized "Enter the code Telegram sent."
        list [dict get $::got registered] [dict get $::got error] [dict get $::got instructions] \
            [lmap f [dict get $::got form fields] { dict get $f var }] $::err
    } -result {0 {Enter the code Telegram sent.} {Telegram sent you a login code.} {FORM_TYPE step code} {}}

test gateway-register-plain-error-goes-to-onerror {an error without a form reaches -onerror with the service's text} \
    {*}$gwreg_common \
    -body {
        set ::got NONE
        set ::err ""
        set form {type form fields {{var FORM_TYPE type hidden label "" required 0 desc "" value jabber:iq:register}}}
        $_client gateway register -jid $::GW -form $form \
            -command {apply {{r} { set ::got $r }}} -onerror {apply {{m} { set ::err $m }}}
        gwreg_answer {} not-acceptable "Linking failed: wrong code"
        list $::got $::err
    } -result {NONE {Linking failed: wrong code}}

test gateway-register-adds-the-gateway-and-expects-its-subscribe {once registered with a gateway it is added to the roster and asked for its presence; no pre-approval goes to the server even where it is offered (XEP-0100 4.1 steps 10, 11)} \
    {*}$gwreg_common \
    -body {
        $_client.conn set_features {urn:xmpp:features:pre-approval}
        set form {type form fields {{var FORM_TYPE type hidden label "" required 0 desc "" value jabber:iq:register}}}
        $_client gateway register -jid $::GW -form $form -command {apply {{r} {}}}
        gwreg_answer {}
        gwreg_answer_disco [list $::GW]
        gwreg_written
    } -result {{roster tg.example.com {}} {presence subscribe tg.example.com}}

test gateway-register-with-pre-approval-approves-the-delivered-subscribe-once {where the server offers pre-approval Expect still sends none (ejabberd would mark the item approved and leave it at to); the gateway's delivered subscribe is approved once, no question to the host, so it ends at both} \
    {*}$gwreg_common \
    -body {
        $_client.conn set_features {urn:xmpp:features:pre-approval}
        set form {type form fields {{var FORM_TYPE type hidden label "" required 0 desc "" value jabber:iq:register}}}
        $_client gateway register -jid $::GW -form $form -command {apply {{r} {}}}
        gwreg_answer {}
        gwreg_answer_disco [list $::GW]
        set before [lsearch -all -inline -index 1 [gwreg_written] subscribed]
        set ::evs {}
        tacky listen roster <Subscribe> {apply {{ev} { lappend ::evs [list [dict get $ev -jid] [dict get $ev -preauth]] }}}
        $_client.conn clear
        $_client.conn feed [j presence -type subscribe -from $::GW]
        update idletasks
        list $before [gwreg_written] $::evs
    } -result {{} {{presence subscribed tg.example.com}} {{tg.example.com 1}}}

test gateway-register-without-pre-approval-approves-the-gateway-on-arrival {without pre-approval the gateway's own subscribe is approved when it comes, and a stranger's is still asked} \
    {*}$gwreg_common \
    -body {
        set form {type form fields {{var FORM_TYPE type hidden label "" required 0 desc "" value jabber:iq:register}}}
        $_client gateway register -jid $::GW -form $form -command {apply {{r} {}}}
        gwreg_answer {}
        gwreg_answer_disco [list $::GW]
        set ::evs {}
        tacky listen roster <Subscribe> {apply {{ev} { lappend ::evs [list [dict get $ev -jid] [dict get $ev -preauth]] }}}
        $_client.conn clear
        $_client.conn feed [j presence -type subscribe -from $::GW]
        $_client.conn feed [j presence -type subscribe -from eve@example.com]
        update idletasks
        list [gwreg_written] $::evs
    } -result {{{presence subscribed tg.example.com}} {{tg.example.com 1} {eve@example.com 0}}}

test gateway-register-with-a-service-that-is-no-gateway-leaves-the-roster {registering with a service that is no gateway touches no roster} \
    {*}$gwreg_common \
    -body {
        set form {type form fields {{var FORM_TYPE type hidden label "" required 0 desc "" value jabber:iq:register}}}
        $_client gateway register -jid muc.example.com -form $form -command {apply {{r} {}}}
        gwreg_answer {}
        gwreg_answer_disco {}
        gwreg_written
    } -result {}

test gateway-register-already-subscribed-adds-nothing {a gateway already subscribed to is not added again} \
    {*}$gwreg_common \
    -body {
        $_client.conn set_features {urn:xmpp:features:pre-approval}
        gwreg_put $::GW both
        set form {type form fields {{var FORM_TYPE type hidden label "" required 0 desc "" value jabber:iq:register}}}
        $_client gateway register -jid $::GW -form $form -command {apply {{r} {}}}
        gwreg_answer {}
        gwreg_answer_disco [list $::GW]
        gwreg_written
    } -result {}

# -- unregister: <remove/> -----------------------------------------------------

test gateway-unregister-sends-remove-and-clears-the-gateways-items {unregister sends <remove/>; on the result the gateway and its users leave the roster, nobody else (XEP-0100 4.3 step 6)} \
    {*}$gwreg_common \
    -body {
        gwreg_put $::GW both
        gwreg_put 123@tg.example.com none
        gwreg_put alice@example.com both
        gwreg_put bob@xtg.example.com both
        set ::got NONE
        $_client gateway unregister -jid $::GW -command {apply {{r} { set ::got $r }}}
        set iq [gwreg_last_iq jabber:iq:register]
        set sent [lmap c [dict get [xsearch $iq query -ns jabber:iq:register -get node] children] { dict get $c tag }]
        gwreg_answer {}
        gwreg_answer_disco [list $::GW]
        list [xsearch $iq -get @type] $sent $::got [lsort [gwreg_written]]
    } -result {set remove {} {{roster 123@tg.example.com remove} {roster tg.example.com remove}}}

test gateway-unregister-refused-keeps-the-roster {a refused <remove/> reaches -onerror and the roster stays} \
    {*}$gwreg_common \
    -body {
        gwreg_put $::GW both
        set ::err ""
        $_client gateway unregister -jid $::GW -command {apply {{r} {}}} -onerror {apply {{m} { set ::err $m }}}
        gwreg_answer {} not-allowed
        gwreg_answer_disco [list $::GW]
        list $::err [gwreg_written]
    } -result {{The service did not remove the registration (not-allowed)} {}}

# -- the target: a remote service, never the account's own server or an account (AUDIT 2026-10-25 #2)

test gateway-methods-refuse-the-accounts-own-server-and-accounts {registration, register and unregister refuse the account's own domain, its bare and full JID, any JID with a localpart, and an empty one, before anything is written} \
    {*}$gwreg_common \
    -body {
        set form {type form fields {{var username type text-single label User required 0 desc "" value {}}}}
        $_client.conn clear
        set out {}
        foreach target {example.com EXAMPLE.com user@example.com user@example.com/res1 someone@tg.example.com "" "not a jid@"} {
            lappend out [catch {$_client gateway unregister -jid $target -command {apply {{r} {}}}}] \
                [catch {$_client gateway register -jid $target -form $form -command {apply {{r} {}}}}] \
                [catch {$_client gateway registration -jid $target -command {apply {{r} {}}}}]
        }
        list [lsort -unique $out] [gwreg_last_iq jabber:iq:register]
    } -result {1 {}}

test gateway-unregister-still-reaches-a-remote-service {the guard leaves a remote service's domain JID alone} \
    {*}$gwreg_common \
    -body {
        $_client.conn clear
        $_client gateway unregister -jid TG.example.com -command {apply {{r} {}}}
        xsearch [gwreg_last_iq jabber:iq:register] -get @to
    } -result tg.example.com
