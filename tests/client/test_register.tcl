package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client

# Sample registration query with XEP-0004 form, media element, and inline BOB data
set ::sample_reg_query [::tacky::core::xml::parse {<query xmlns='jabber:iq:register'>
 <x xmlns='jabber:x:data'
    type='form'>
  <instructions>Choose a username and password to register with this server
  </instructions>
  <field var='FORM_TYPE'
         type='hidden'>
   <value>jabber:iq:register</value>
  </field>
  <field var='username'
         type='text-single'
         label='User'>
   <required/>
  </field>
  <field var='password'
         type='text-private'
         label='Password'>
   <required/>
  </field>
  <field var='captcha-fallback-text'
         type='fixed'>
   <value>If you don't see the CAPTCHA image here, visit the web page.
   </value>
  </field>
  <field var='captcha-fallback-url'
         type='text-single'
         label='CAPTCHA web page'>
   <value>https://draugr.de:5281/captcha/11928599258038789393/image
   </value>
  </field>
  <field var='from'
         type='hidden'
         label="Attribute 'to' of stanza that triggered challenge">
   <value>draugr.de</value>
  </field>
  <field var='challenge'
         type='hidden'
         label='Challenge ID'>
   <required/>
   <value>11928599258038789393</value>
  </field>
  <field var='sid'
         type='hidden'
         label='Stanza ID'>
   <value>reg-1</value>
  </field>
  <field var='ocr'
         type='text-single'
         label='Enter the text you see'>
   <media xmlns='urn:xmpp:media-element'>
    <uri type='image/png'>cid:sha1+8c465d10547b1cf1d916ef4d937890b1a636e105@bob.xmpp.org
    </uri>
   </media>
   <required/>
  </field>
 </x>
 <data xmlns='urn:xmpp:bob'
       type='image/png'
       max-age='0'
       cid='sha1+8c465d10547b1cf1d916ef4d937890b1a636e105@bob.xmpp.org'>iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR42mM4ISf3Hx9mGBkKAFNGgMEu7XQKAAAAAElFTkSuQmCC
 </data>
 <instructions>You need a client that supports x:data and CAPTCHA to register
 </instructions>
</query>}]

tacky::type mock_bareconn {
    variable written
    variable writtenRaw

    # The session's WebSocket endpoint, as the real bareconn takes it.
    option -url -default ""
    option -proxy -default ""
    option -onready -default ""
    option -ondisconnect -default ""
    option -onstanza -default ""
    option -starttls -default true
    option -ondebugstanza -default ""
    # The connection options the real bareconn takes from backend connOptions.
    option -tls-ca -default ""
    option -connect-host -default ""
    option -allow-plain -default 0
    # Where to dial (register.tcl Endpoint), as the real bareconn's.
    option -port -default ""
    option -tls -default starttls
    # The certificate answers held for the domain and the refusal callback
    # (register.tcl's CERTPIN; driven in test_certificates.tcl).
    option -tls-overrides -default {}
    option -oncertificate -default ""

    constructor {args} {
        $self configurelist $args
        set written {}
        set writtenRaw {}
        set ::_mock_conn $self
        # One per dial: a dial again reuses the name, so tests count.
        incr ::_mock_made
    }

    method connect {host {port ""}} {
        if {$options(-onready) ne ""} {
            {*}$options(-onready)
        }
    }

    method writeStanza {stanza} {
        lappend written $stanza
    }

    method write {data} {
        lappend writtenRaw $data
    }

    method close {} {}

    # The session's status as register.tcl reads it: the link's protection,
    # ::_mock_trust's (encrypted 1 and no exception unless a test says).
    method status {args} {
        if {![info exists ::_mock_trust]} { return {encrypted 1 cert_exception 0} }
        return $::_mock_trust
    }

    # -- test helpers --

    method inject {stanza} {
        if {$options(-onstanza) ne ""} {
            {*}$options(-onstanza) $stanza
        }
    }

    method fire_disconnect {msg} {
        if {$options(-ondisconnect) ne ""} {
            {*}$options(-ondisconnect) $msg
        }
    }

    method get_written {} {
        return $written
    }

    method get_written_raw {} {
        return $writtenRaw
    }

    method clear {} {
        set written {}
        set writtenRaw {}
    }
}

proc make_reg_features {} {
    j features {
        j register -ns http://jabber.org/features/iq-register
    }
}

proc make_noreg_features {} {
    j features {
        j mechanisms -ns urn:ietf:params:xml:ns:xmpp-sasl {
            j mechanism -body PLAIN
        }
    }
}

proc make_reg_result {} {
    j iq -type result -id reg-1 {
        j #as-is $::sample_reg_query
    }
}

proc make_reg_success {} {
    j iq -type result -id reg-2
}

proc make_reg_error {txt} {
    j iq -type error -id reg-2 {
        j error -type cancel {
            j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas
            j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $txt
        }
    }
}

proc make_reg_error_bare {} {
    j iq -type error -id reg-1 {
        j error -type cancel {
            j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }
    }
}

proc drive_to_form {} {
    $::_mock_conn inject [make_reg_features]
    $::_mock_conn inject [make_reg_result]
}

# A data form with no FORM_TYPE. The var here is the server's to choose.
proc make_reg_result_untyped {var} {
    j iq -type result -id reg-1 {
        j query -ns jabber:iq:register {
            j x -ns jabber:x:data -type form {
                j field -var username -type text-single {j required}
                j field -var $var -type text-single {j required}
            }
        }
    }
}

proc drive_to_untyped_form {var} {
    $::_mock_conn inject [make_reg_features]
    $::_mock_conn inject [make_reg_result_untyped $var]
}

set common {
    -setup {
        rename bareconn _real_bareconn
        rename mock_bareconn bareconn
        tacky_driver create ::tacky -media-backend remote
        set ::_events {}
        tacky listen register <Form>       {apply {{ev} {lappend ::_events [list <Form> {*}$ev]}}}
        tacky listen register <MediaReady> {apply {{ev} {lappend ::_events [list <MediaReady> {*}$ev]}}}
        tacky listen register <Success>    {apply {{ev} {lappend ::_events [list <Success> {*}$ev]}}}
        tacky listen register <Error>      {apply {{ev} {lappend ::_events [list <Error> {*}$ev]}}}
    }
    -cleanup {
        tacky destroy
        rename bareconn mock_bareconn
        rename _real_bareconn bareconn
    }
}

# -- Connection & features -------------------------------------------------

# The stream header is the connection layer's (Phase 2); what registration
# does on ready is wait for the features, so nothing is written yet.
test reg-connect-writes-nothing-before-features {connect writes nothing until the features arrive} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        list [llength [$::_mock_conn get_written_raw]] [llength [$::_mock_conn get_written]]
    } -result {0 0}

test reg-connect-uses-the-backend-connection-options {a registration dials with the user's CA, the dial override and allow-plain, as an account's connection does} \
    -setup {
        rename bareconn _real_bareconn
        rename mock_bareconn bareconn
        set ::reg_ca [makeFile "" reg-ca.pem]
        tacky_driver create ::tacky -media-backend remote \
            -tls-ca $::reg_ca -connect-host 127.0.0.1 -allow-plain 1
    } \
    -cleanup {
        tacky destroy
        rename bareconn mock_bareconn
        rename _real_bareconn bareconn
        removeFile reg-ca.pem
    } \
    -body {
        tacky register connect -host example.com
        list [expr {[$::_mock_conn cget -tls-ca] eq [list $::reg_ca]}] \
             [$::_mock_conn cget -connect-host] [$::_mock_conn cget -allow-plain]
    } -result {1 127.0.0.1 1}

# The same over the real bareconn, with the session recorded: what it is
# told to dial.
package require tacky::mocksession

set realconn {
    -setup {
        mocksession::install
        set ::_events {}
    }
    -cleanup {
        catch {tacky destroy}
        mocksession::uninstall
    }
}

proc dialled {} {
    set cfg [mocksession::config [mocksession::last]]
    set out {}
    foreach k {-domain -host -port -tls -url} {
        if {[dict exists $cfg $k]} { lappend out $k [dict get $cfg $k] }
    }
    return $out
}

test reg-connect-backend-port-override-reaches-the-dial {a backend whose -connect-port is set registers through that port, as its accounts dial it} \
    {*}$realconn \
    -body {
        tacky_driver create ::tacky -media-backend remote \
            -connect-host 127.0.0.1 -connect-port 5299
        tacky listen register <Error> {apply {{ev} {lappend ::_events [list <Error> {*}$ev]}}}
        tacky register connect -host example.com
        list [dialled] $::_events
    } -result {{-domain example.com -host 127.0.0.1 -port 5299 -tls starttls} {}}

# Where a registration dials is an account's choice (account add's host,
# port and tls, account.tcl endpointOptions): nothing named is the domain's
# SRV records, a host or a port is that endpoint, -tls direct is XEP-0368.
proc reg_backend {args} {
    tacky_driver create ::tacky -media-backend remote {*}$args
    tacky listen register <Error> {apply {{ev} {lappend ::_events [list <Error> {*}$ev]}}}
}

test reg-connect-domain-alone-looks-the-server-up {-domain alone hands the session no endpoint, so it looks up the domain's SRV records} \
    {*}$realconn \
    -body {
        reg_backend
        tacky register connect -domain example.com
        list [dialled] $::_events
    } -result {{-domain example.com} {}}

test reg-connect-host-and-port-dial-there {with -domain, -host and -port name the endpoint; the stream is still the domain's} \
    {*}$realconn \
    -body {
        reg_backend
        tacky register connect -domain example.com -host 192.0.2.7 -port 5223
        dialled
    } -result {-domain example.com -host 192.0.2.7 -port 5223 -tls starttls}

test reg-connect-own-endpoint-outranks-the-backends {the registration's own host and port outrank the backend's -connect-host and -connect-port, as an account's row does} \
    {*}$realconn \
    -body {
        reg_backend -connect-host 127.0.0.1 -connect-port 5299
        tacky register connect -domain example.com -host 192.0.2.7 -port 5223
        dialled
    } -result {-domain example.com -host 192.0.2.7 -port 5223 -tls starttls}

test reg-connect-tls-direct-passes-through {-tls direct dials the domain with TLS from the first byte, on 5223 unless a port is named} \
    {*}$realconn \
    -body {
        reg_backend
        tacky register connect -domain example.com -tls direct
        dialled
    } -result {-domain example.com -host example.com -port 5223 -tls direct}

test reg-connect-host-alone-is-the-domain {-host without -domain is the old spelling of the domain: looked up alone, dialled on the port given} \
    {*}$realconn \
    -body {
        reg_backend
        tacky register connect -host example.com -token a
        set one [dialled]
        tacky register connect -host example.com -port 5222 -token b
        list $one [dialled]
    } -result {{-domain example.com} {-domain example.com -host example.com -port 5222 -tls starttls}}

test reg-connect-through-a-proxy {-proxy and -tor reach the registration's dial as an account's would, Tor on a login of the domain's own; a proxy that is none is refused} \
    {*}$realconn \
    -body {
        reg_backend
        tacky register connect -domain example.com -proxy socks5://u:p@127.0.0.1:1080 -token a
        set p [dict get [mocksession::config [mocksession::last]] -proxy]
        tacky register connect -domain Example.com -tor 1 -token b
        set t [dict get [mocksession::config [mocksession::last]] -proxy]
        set bad [catch {[set [info object namespace ::tacky]::Backend] register connect -domain example.com \
            -proxy http://127.0.0.1:8080 -token c} err]
        list $p [dict get $t host] [dict get $t port] \
            [expr {[dict get $t username] eq [dict get [::tacky::xmpp::proxy::route "" 1 example.com] username]}] \
            $bad $err
    } -result {{host 127.0.0.1 port 1080 username u password p} 127.0.0.1 9050 1 1 {Invalid proxy: it must start with socks5://}}

test reg-connect-through-i2p {-i2p reaches the registration's dial as an account's would: 127.0.0.1:4447, or the proxy given, with no login made; not beside -tor} \
    {*}$realconn \
    -body {
        reg_backend
        tacky register connect -domain example.i2p -i2p 1 -token a
        set i [dict get [mocksession::config [mocksession::last]] -proxy]
        tacky register connect -domain example.i2p -i2p 1 -proxy socks5://i2p.lan:4448 -token b
        set p [dict get [mocksession::config [mocksession::last]] -proxy]
        set bad [catch {[set [info object namespace ::tacky]::Backend] register connect -domain example.i2p \
            -i2p 1 -tor 1 -token c} err]
        list $i $p $bad $err
    } -result {{host 127.0.0.1 port 4447 username {} password {}} {host i2p.lan port 4448 username {} password {}} 1 {Invalid i2p: an account goes through Tor or through I2P, not both}}

test reg-connect-needs-a-domain {connect without -domain (or -host) is refused} \
    {*}$realconn \
    -body {
        reg_backend
        list [catch {tacky register connect -port 5222} msg] $msg
    } -result {1 {register connect: -domain is required}}

test reg-connect-refuses-an-unknown-tls {-tls is starttls or direct, as an account's} \
    {*}$realconn \
    -body {
        reg_backend
        list [catch {tacky register connect -domain example.com -tls none} msg] $msg
    } -result {1 {Invalid tls: none (starttls or direct)}}

test reg-features-sends-query {features stanza triggers registration query} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn clear
        $::_mock_conn inject [make_reg_features]
        set written [$::_mock_conn get_written]
        set iq [lindex $written 0]
        list [xsearch $iq -get @type] [xsearch $iq query -get ns]
    } -result {get jabber:iq:register}

test reg-no-register-fires-error {missing register feature fires <Error>} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_noreg_features]
        set ev [lindex $::_events 0]
        list [lindex $ev 0] [dict get [lrange $ev 1 end] -message]
    } -result {<Error> {Server does not support in-band registration}}

# -- Form parsing ----------------------------------------------------------

test reg-form-event {drive_to_form fires <Form> before <MediaReady>} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        drive_to_form
        set found 0
        foreach ev $::_events {
            if {[lindex $ev 0] eq "<Form>"} {
                set found 1
                break
            }
            if {[lindex $ev 0] eq "<MediaReady>"} {
                break
            }
        }
        set found
    } -result 1

test reg-form-fields {form returns expected field list} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        drive_to_form
        set form [tacky register form]
        lmap field [dict get $form fields] {dict get $field var}
    } -result {FORM_TYPE username password captcha-fallback-text captcha-fallback-url from challenge sid ocr}

test reg-form-instructions {form contains instructions} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        drive_to_form
        set form [tacky register form]
        expr {[dict exists $form instructions] && [dict get $form instructions] ne ""}
    } -result 1

# -- Media -----------------------------------------------------------------

test reg-media-ready-event {drive_to_form fires <MediaReady> for ocr field} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        drive_to_form
        set found 0
        foreach ev $::_events {
            if {[lindex $ev 0] eq "<MediaReady>"} {
                set found [dict get [lrange $ev 1 end] -var]
                break
            }
        }
        set found
    } -result ocr

test reg-media-returns-bytes {media returns decoded image bytes, not base64} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        drive_to_form
        set data [tacky register media -var ocr]
        string range $data 1 3
    } -result {PNG}

test reg-media-refuses-bytes-that-are-not-their-cid {a <data/> whose bytes do not hash to its cid, or that is not strict base64, gives no media} \
    {*}$common \
    -body {
        set orig $::sample_reg_query
        try {
            set out {}
            foreach body {AAAAAAAA iVBORw0K*** } {
                set q $orig
                set kids {}
                foreach k [dict get $q children] {
                    if {[dict get $k tag] eq "data"} { dict set k body $body }
                    lappend kids $k
                }
                dict set q children $kids
                set ::sample_reg_query $q
                set ::_events {}
                tacky register connect -host example.com
                drive_to_form
                set ready 0
                foreach ev $::_events {
                    if {[lindex $ev 0] eq "<MediaReady>"} { incr ready }
                }
                lappend out $ready [string length [tacky register media -var ocr]]
            }
            set out
        } finally {
            set ::sample_reg_query $orig
        }
    } -result {0 0 0 0}

# -- Submit ----------------------------------------------------------------

test reg-submit-sends-iq {submit sends IQ set with registration query} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        drive_to_form
        $::_mock_conn clear
        tacky register submit -values {username alice password secret}
        set written [$::_mock_conn get_written]
        set iq [lindex $written 0]
        list [xsearch $iq -get @type] [xsearch $iq query -get ns]
    } -result {set jabber:iq:register}

test reg-submit-refused-over-an-unprotected-stream \
    {a registration with a password goes over no stream that is not encrypted, or whose certificate only an exception lets through: <Error> says why, nothing is written (XEP-0077 3.3 and 11, PA2 M2)} \
    {*}$common \
    -body {
        set out {}
        foreach trust {{encrypted 0 cert_exception 0} {encrypted 1 cert_exception 1}} {
            tacky register connect -host example.com
            drive_to_form
            $::_mock_conn clear
            set ::_mock_trust $trust
            set ::_events {}
            tacky register submit -values {username alice password secret}
            set ev [lsearch -inline -index 0 $::_events <Error>]
            lappend out [llength [$::_mock_conn get_written]] \
                [string match "Registration refused: *" [dict get [lrange $ev 1 end] -message]]
            unset ::_mock_trust
            tacky register cancel
        }
        set out
    } -result {0 1 0 1}

test reg-submit-form-var-not-a-tag \
    {a server-chosen field var cannot become an element in the submit} \
    {*}$common \
    -body {
        set evil {q></query></iq><message to='victim@example.com' type='chat'><body>pwned</body></message><iq><x }
        tacky register connect -host example.com
        drive_to_untyped_form $evil
        $::_mock_conn clear
        tacky register submit -values [list username alice $evil x]
        set iq [lindex [$::_mock_conn get_written] 0]
        set raw [::tacky::core::xml::write $iq]
        list [string match "*<message*" $raw] [string match "*<body>pwned*" $raw] \
            [xsearch $iq query x field @var username value -get body]
    } -result {0 0 alice}

# Issue #145: such a form went back as the XEP-0077 3.1 elements, a field
# outside them dropped.
proc reg_sent {} {
    set q [xsearch [lindex [$::_mock_conn get_written] end] query -ns jabber:iq:register -get node]
    list [lmap c [dict get $q children] { dict get $c tag }] \
        [lmap f [xsearch $q x -ns jabber:x:data field] { list [xsearch $f -get @var] [xsearch $f value -get body] }]
}

test reg-submit-data-form-without-form-type {a data form that names no FORM_TYPE goes back as a data form with every field} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        drive_to_untyped_form colour
        $::_mock_conn clear
        tacky register submit -values {username alice colour red}
        list [reg_sent] [dict exists [tacky register form] legacy]
    } -result {{x {{username alice} {colour red}}} 0}

test reg-submit-form-beside-legacy-elements {a server sending both the legacy elements and a data form is answered in the form} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [j iq -type result -id reg-1 {
            j query -ns jabber:iq:register {
                j username
                j password
                j x -ns jabber:x:data -type form {
                    j field -var username -type text-single
                    j field -var colour -type text-single
                }
            }
        }]
        $::_mock_conn clear
        tacky register submit -values {username alice colour red}
        reg_sent
    } -result {x {{username alice} {colour red}}}

test reg-submit-a-value-without-its-field-is-an-error {a value for a field the server's form does not have is an <Error> naming the field alone, nothing sent, and the form can be submitted again; an empty one is passed over} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        drive_to_untyped_form colour
        $::_mock_conn clear
        set ::_events {}
        tacky register submit -values [list username alice colour red size "a\{b"]
        set out [list [llength [$::_mock_conn get_written]] [dict get [lrange [lindex $::_events 0] 1 end] -message]]
        tacky register submit -values {username alice colour red size {}}
        lappend out [reg_sent]
    } -result {0 {The registration form has no field named size; nothing was sent} {x {{username alice} {colour red}}}}

test reg-submit-success {IQ result after submit fires <Success>} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        drive_to_form
        tacky register submit -values {username alice password secret}
        set ::_events {}
        $::_mock_conn inject [make_reg_success]
        set ev [lindex $::_events 0]
        lindex $ev 0
    } -result {<Success>}

test reg-submit-error-text {IQ error after submit fires <Error> with message} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        drive_to_form
        tacky register submit -values {username alice password secret}
        set ::_events {}
        $::_mock_conn inject [make_reg_error "Username taken"]
        set ev [lindex $::_events 0]
        list [lindex $ev 0] [dict get [lrange $ev 1 end] -message]
    } -result {<Error> {Username taken}}

test reg-error-says-the-condition-apart {<Error> on a refusal has the stanza error's condition, type and the server's text in fields of their own; on anything else none of them} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        drive_to_form
        tacky register submit -values {username alice password secret}
        set ::_events {}
        $::_mock_conn inject [make_reg_error "Username taken"]
        set ev [lrange [lindex $::_events 0] 1 end]
        set refused [lmap k {-condition -type -text} { dict get $ev $k }]
        set ::_events {}
        tacky register submit -values {username alice nosuchfield x}
        set ev [lrange [lindex $::_events 0] 1 end]
        list $refused [dict exists $ev -message] [dict exists $ev -condition]
    } -result {{not-allowed cancel {Username taken}} 1 0}

# -- Error paths -----------------------------------------------------------

test reg-iq-error-bare {IQ error without text uses child tag name} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        set ::_events {}
        $::_mock_conn inject [make_reg_error_bare]
        set ev [lindex $::_events 0]
        list [lindex $ev 0] [dict get [lrange $ev 1 end] -message]
    } -result {<Error> not-allowed}

test reg-disconnect {disconnect fires <Error> with message} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn fire_disconnect "conn lost"
        set ev [lindex $::_events 0]
        list [lindex $ev 0] [dict get [lrange $ev 1 end] -message]
    } -result {<Error> {conn lost}}

test reg-form-not-ready {form before connect errors} \
    {*}$common \
    -body {
        tacky register form
    } -returnCodes error -match glob -result {No registration session*}

# -- Cancel ----------------------------------------------------------------

test reg-cancel {cancel destroys session so form errors} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        tacky register cancel
        tacky register form
    } -returnCodes error -match glob -result {No registration session*}

# -- XEP-0158 SHA-256 hashcash (mod_register_pow) ---------------------------

# The form a server behind mod_register_pow hands out: username and password,
# the captcha form's hidden from/challenge/sid, and the SHA-256 field whose
# label is the hex suffix to hit. One hex digit here, so the solve is instant.
proc make_reg_result_pow {label} {
    j iq -type result -id reg-1 {
        j query -ns jabber:iq:register {
            j x -ns jabber:x:data -type form {
                j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:captcha }
                j field -var username -type text-single -label User { j required }
                j field -var password -type text-private -label Password { j required }
                j field -var from -type hidden { j value -body example.com }
                j field -var challenge -type hidden { j value -body 9876543210 }
                j field -var sid -type hidden { j value -body reg-1 }
                j field -var SHA-256 -type text-single -label $label { j required }
            }
        }
    }
}

test reg-pow-field-is-hidden-from-the-form {the SHA-256 field is ours to answer: the form hands it out hidden} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [make_reg_result_pow a]
        set form [tacky register form]
        set out {}
        foreach f [dict get $form fields] {
            if {[dict get $f var] eq "SHA-256"} { lappend out [dict get $f type] [dict get $f required] }
        }
        set out
    } -result {hidden 0}

test reg-pow-submit-solves-and-sends {submit finds sha256(<server-jid><counter>) ending with the label and sends it with the answers} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [make_reg_result_pow a]
        $::_mock_conn clear
        tacky register submit -values {username alice password secret}
        # Solved in event-loop slices: wait for the iq to go out.
        set deadline [expr {[clock milliseconds] + 5000}]
        while {[llength [$::_mock_conn get_written]] == 0 && [clock milliseconds] < $deadline} {
            set ::_pow_tick 0; after 10 {set ::_pow_tick 1}; vwait ::_pow_tick
        }
        set iq [lindex [$::_mock_conn get_written] end]
        set vals {}
        xsearch $iq query x field -script f {
            dict set vals [xsearch $f -get @var] [xsearch $f value -get body]
        }
        set solution [dict get $vals SHA-256]
        list [xsearch $iq -get @type] [dict get $vals username] [dict get $vals challenge] \
            [string match "example.com*" $solution] \
            [string match "*a" [::sha2::sha256 -hex $solution]]
    } -result {set alice 9876543210 1 1}

test reg-pow-refused-over-an-unprotected-stream-before-solving {a registration that cannot go over the stream is refused at the submit, before any proof of work is solved: no "Solving" <Progress>, <Error> says why, nothing is written (RV26 L5)} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [make_reg_result_pow a]
        $::_mock_conn clear
        set ::_mock_trust {encrypted 0 cert_exception 0}
        set ::_events {}
        tacky register submit -values {username alice password secret}
        set ev [lsearch -inline -index 0 $::_events <Error>]
        set out [list [llength [lsearch -all -index 0 $::_events <Progress>]] \
            [string match "Registration refused: *" [dict get [lrange $ev 1 end] -message]] \
            [llength [$::_mock_conn get_written]]]
        unset ::_mock_trust
        set out
    } -result {0 1 0}

test reg-pow-prefix-must-be-the-server {a proof of work whose form names another JID in `from` (the prefix the digest proves) is someone else's to solve: <Error> and no form; the server's own name in any case is taken, a resource after it too, hashed as it came} \
    {*}$common \
    -body {
        set out {}
        foreach from {victim.example.net Example.COM example.com/x7 victim.example.net/x7 someone@example.com} {
            tacky register connect -host example.com
            $::_mock_conn inject [make_reg_features]
            set r [make_reg_result_pow a]
            set ::_events {}
            $::_mock_conn inject [string map [list "body example.com" "body $from"] $r]
            lappend out [lsearch -inline -index 0 -all -subindices $::_events <Error>] \
                [expr {![catch {tacky register form} f] && $f ne ""}]
            catch {tacky register cancel}
        }
        set out
    } -result {<Error> 0 {} 1 {} 1 <Error> 0 <Error> 0}

test reg-pow-no-field-no-solving {a form without the field submits at once, as before} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        drive_to_form
        $::_mock_conn clear
        tacky register submit -values {username alice password secret ocr abc}
        llength [$::_mock_conn get_written]
    } -result 1

# With the tackycrypto extension the solve is native: a five-digit label, which
# pure Tcl would take a minute over, goes through in a slice or two.
::tcltest::testConstraint hasTackycrypto [expr {![catch {package require tacky::crypto}]}]

test reg-pow-native-solves-a-real-difficulty {a five-hex-digit label is solved natively within the submit} \
    -constraints hasTackycrypto {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [make_reg_result_pow 0abcd]
        $::_mock_conn clear
        set t0 [clock milliseconds]
        tacky register submit -values {username alice password secret}
        set deadline [expr {[clock milliseconds] + 20000}]
        while {[llength [$::_mock_conn get_written]] == 0 && [clock milliseconds] < $deadline} {
            set ::_pow_tick 0; after 10 {set ::_pow_tick 1}; vwait ::_pow_tick
        }
        set iq [lindex [$::_mock_conn get_written] end]
        set solution ""
        xsearch $iq query x field -script f {
            if {[xsearch $f -get @var] eq "SHA-256"} { set solution [xsearch $f value -get body] }
        }
        list [expr {$iq ne ""}] [string match "example.com*" $solution] \
            [string match "*0abcd" [::sha2::sha256 -hex $solution]] \
            [expr {[clock milliseconds] - $t0 < 15000}]
    } -result {1 1 1 1}

# -- Both challenges in one form: the proof of work preferred ----------------
#
# ejabberd 26.09 with captcha_pow and captcha_cmd: the ocr field with its
# image and the SHA-256 field, both marked required; the server takes the
# proof of work when its field has a value.

set ::sample_both_query [::tacky::core::xml::parse {<query xmlns='jabber:iq:register'>
 <x xmlns='jabber:x:data'
    type='form'>
  <instructions>Choose a username and password to register with this server
  </instructions>
  <field var='FORM_TYPE'
         type='hidden'>
   <value>jabber:iq:register</value>
  </field>
  <field var='username'
         type='text-single'
         label='User'>
   <required/>
  </field>
  <field var='password'
         type='text-private'
         label='Password'>
   <required/>
  </field>
  <field var='captcha-fallback-text'
         type='fixed'>
   <value>If you don't see the CAPTCHA image here, visit the web page.
   </value>
  </field>
  <field var='captcha-fallback-url'
         type='text-single'
         label='CAPTCHA web page'>
   <value>https://draugr.de:5281/captcha/11928599258038789393/image
   </value>
  </field>
  <field var='from'
         type='hidden'
         label="Attribute 'to' of stanza that triggered challenge">
   <value>draugr.de</value>
  </field>
  <field var='challenge'
         type='hidden'
         label='Challenge ID'>
   <required/>
   <value>11928599258038789393</value>
  </field>
  <field var='sid'
         type='hidden'
         label='Stanza ID'>
   <value>reg-1</value>
  </field>
  <field var='SHA-256'
         type='text-single'
         label='a'>
   <required/>
  </field>
  <field var='ocr'
         type='text-single'
         label='Enter the text you see'>
   <media xmlns='urn:xmpp:media-element'>
    <uri type='image/png'>cid:sha1+8c465d10547b1cf1d916ef4d937890b1a636e105@bob.xmpp.org
    </uri>
   </media>
   <required/>
  </field>
 </x>
 <data xmlns='urn:xmpp:bob'
       type='image/png'
       max-age='0'
       cid='sha1+8c465d10547b1cf1d916ef4d937890b1a636e105@bob.xmpp.org'>iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR42mM4ISf3Hx9mGBkKAFNGgMEu7XQKAAAAAElFTkSuQmCC
 </data>
 <instructions>You need a client that supports x:data and CAPTCHA to register
 </instructions>
</query>}]

proc drive_to_both_form {} {
    $::_mock_conn inject [make_reg_features]
    $::_mock_conn inject [j iq -type result -id reg-1 { j #as-is $::sample_both_query }]
}

proc form_vars {} {
    lmap f [dict get [tacky register form] fields] { dict get $f var }
}

# Waits for the submit's iq and answers its fields as a dict.
proc submitted {} {
    set deadline [expr {[clock milliseconds] + 5000}]
    while {[llength [$::_mock_conn get_written]] == 0 && [clock milliseconds] < $deadline} {
        set ::_pow_tick 0; after 10 {set ::_pow_tick 1}; vwait ::_pow_tick
    }
    set vals {}
    xsearch [lindex [$::_mock_conn get_written] end] query x field -script f {
        dict set vals [xsearch $f -get @var] [xsearch $f value -get body]
    }
    return $vals
}

test reg-both-challenges-pow-by-default {a form offering a proof of work and a CAPTCHA answers the proof of work: <Form> names both and pow, the ocr field, its image and the fallback fields are left out, no <MediaReady>, and the submit carries the solution and no ocr} \
    {*}$common \
    -body {
        tacky register connect -host draugr.de
        drive_to_both_form
        set form [lindex $::_events 0]
        set vars [form_vars]
        set media [llength [lsearch -all -index 0 $::_events <MediaReady>]]
        $::_mock_conn clear
        tacky register submit -values {username alice password secret}
        set vals [submitted]
        list [lrange $form 0 0] [dict get [lrange $form 1 end] -challenges] [dict get [lrange $form 1 end] -challenge] \
            [expr {"ocr" in $vars}] [expr {"captcha-fallback-url" in $vars}] [expr {"SHA-256" in $vars}] $media \
            [dict exists $vals ocr] [string match "*a" [::sha2::sha256 -hex [dict get $vals SHA-256]]] \
            [dict get $vals challenge]
    } -result {<Form> {pow captcha} pow 0 0 1 0 0 1 11928599258038789393}

test reg-both-challenges-captcha-when-asked {connect -challenge captcha answers the CAPTCHA: the SHA-256 field is left out, the image arrives, and the submit is the typed answer with no proof of work} \
    {*}$common \
    -body {
        tacky register connect -host draugr.de -challenge captcha
        drive_to_both_form
        set form [lrange [lindex $::_events 0] 1 end]
        set vars [form_vars]
        set media [lsearch -all -inline -index 0 $::_events <MediaReady>]
        $::_mock_conn clear
        tacky register submit -values {username alice password secret ocr 7k3x}
        set vals [submitted]
        list [dict get $form -challenges] [dict get $form -challenge] \
            [expr {"SHA-256" in $vars}] [expr {"ocr" in $vars}] [llength $media] \
            [string length [tacky register media -var ocr]] \
            [dict get $vals ocr] [dict exists $vals SHA-256]
    } -result {{pow captcha} captcha 0 1 1 75 7k3x 0}

test reg-set-challenge-switches {set_challenge rebuilds the form for the other challenge and fires <Form> again (and <MediaReady> for the image); back to pow, the proof of work is solved again} \
    {*}$common \
    -body {
        tacky register connect -host draugr.de
        drive_to_both_form
        set ::_events {}
        tacky register set_challenge -challenge captcha
        set ev1 [lmap e $::_events {lindex $e 0}]
        set c1 [dict get [lrange [lindex $::_events 0] 1 end] -challenge]
        set v1 [expr {"ocr" in [form_vars]}]
        set ::_events {}
        tacky register set_challenge -challenge pow
        set c2 [dict get [lrange [lindex $::_events 0] 1 end] -challenge]
        $::_mock_conn clear
        tacky register submit -values {username alice password secret}
        set vals [submitted]
        list $ev1 $c1 $v1 $c2 [expr {"ocr" in [form_vars]}] [dict exists $vals ocr] \
            [string match "*a" [::sha2::sha256 -hex [dict get $vals SHA-256]]]
    } -result {{<Form> <MediaReady>} captcha 1 pow 0 0 1}

test reg-set-challenge-refusals {set_challenge refuses a challenge the form does not offer, a word that is no challenge, and a session with no form; connect refuses an unknown -challenge} \
    {*}$common \
    -body {
        set out {}
        lappend out [catch {tacky register connect -host example.com -challenge audio} err] $err
        tacky register connect -host example.com
        lappend out [catch {tacky register set_challenge -challenge captcha} err] $err
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [make_reg_result_pow a]
        lappend out [dict get [lrange [lindex $::_events 0] 1 end] -challenges]
        lappend out [catch {tacky register set_challenge -challenge captcha} err] $err
        lappend out [catch {tacky register set_challenge -challenge maybe} err] $err
    } -result {1 {register connect: -challenge is pow or captcha, not "audio"} 1 {No registration form available} pow 1 {The server's form offers no CAPTCHA} 1 {set_challenge: the challenge is pow or captcha, not "maybe"}}

test reg-captcha-only-form-answers-the-captcha {a form with a CAPTCHA alone answers it, whatever -challenge asked: <Form> names captcha only} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        drive_to_form
        set form [lrange [lindex $::_events 0] 1 end]
        list [dict get $form -challenges] [dict get $form -challenge] [expr {"ocr" in [form_vars]}]
    } -result {captcha captcha 1}

# -- The challenge is the server's to pick; the caps are ours ---------------

# A label no digest could end with, or one past the difficulty any client
# would finish, is refused when the form arrives: <Error>, no <Form>, and
# nothing to submit.
test reg-captcha-form-without-form-type {a CAPTCHA and a proof of work in a form that names no FORM_TYPE: the challenge fields go back with the answer, the image arrives, and an answer to the challenge not chosen is no unknown field} \
    {*}$common \
    -body {
        set query $::sample_both_query
        dict set query children [lmap c [dict get $query children] {
            if {[dict get $c tag] eq "x"} {
                dict set c children [lmap f [dict get $c children] {
                    if {[xsearch $f -get @var] eq "FORM_TYPE"} continue
                    set f
                }]
            }
            set c
        }]
        set out {}
        foreach {challenge values} {captcha {ocr 7k3x} pow {ocr 7k3x}} {
            tacky register connect -host draugr.de -challenge $challenge
            $::_mock_conn inject [make_reg_features]
            set ::_events {}
            $::_mock_conn inject [j iq -type result -id reg-1 { j #as-is $query }]
            $::_mock_conn clear
            tacky register submit -values [concat {username alice password secret} $values]
            set vals [submitted]
            lappend out [llength [lsearch -all -index 0 $::_events <MediaReady>]] \
                [llength [lsearch -all -index 0 $::_events <Error>]] \
                [dict exists $vals FORM_TYPE] [dict get $vals challenge] [dict getdef $vals ocr -] [dict exists $vals SHA-256]
            tacky register cancel
        }
        set out
    } -result {1 0 0 11928599258038789393 7k3x 0 0 0 0 11928599258038789393 - 1}

test reg-pow-label-too-long-is-refused {a label over 256 characters is malformed: <Error> and no form} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [make_reg_result_pow [string repeat a 300]]
        list [lsearch -index 0 $::_events <Form>] \
            [string match {*proof-of-work challenge is malformed: the label is 300 characters*} [lindex $::_events end]] \
            [catch {tacky register form}]
    } -result {-1 1 1}

test reg-pow-label-must-be-hex {a label that is not hex can never match a digest: <Error> and no form} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [make_reg_result_pow "*zz"]
        list [lsearch -index 0 $::_events <Form>] \
            [string match {*proof-of-work challenge is malformed: the label is not hexadecimal*} [lindex $::_events end]]
    } -result {-1 1}

test reg-pow-difficulty-is-capped {a 21-digit label is past the difficulty a client accepts: <Error> and no form} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [make_reg_result_pow 0123456789abcdef01234]
        list [lsearch -index 0 $::_events <Form>] \
            [string match {*proof-of-work challenge is too hard: 21 hex digits, at most 20*} [lindex $::_events end]]
    } -result {-1 1}

test reg-pow-headroom-over-our-servers {a 20-digit label, well past the 6 our public server asks, is still taken as a form} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [make_reg_result_pow 0123456789abcdef0123]
        list [lsearch -index 0 $::_events <Form>] [lsearch -index 0 $::_events <Error>]
    } -result {0 -1}

# The solve is bounded in time as well: a label within the caps that is
# not hit before the deadline fails the registration with a clear error,
# and the form is never sent.
test reg-pow-deadline-fails-the-registration {a solve that outlasts the deadline is abandoned with <Error>; nothing is sent} \
    {*}$common \
    -body {
        set saved $::tacky_register_session::PowDeadlineMs
        set ::tacky_register_session::PowDeadlineMs 30
        try {
            tacky register connect -host example.com
            $::_mock_conn inject [make_reg_features]
            $::_mock_conn inject [make_reg_result_pow 0123456789ab]
            $::_mock_conn clear
            tacky register submit -values {username alice password secret}
            set deadline [expr {[clock milliseconds] + 5000}]
            while {[lsearch -index 0 $::_events <Error>] < 0 && [clock milliseconds] < $deadline} {
                set ::_pow_tick 0; after 10 {set ::_pow_tick 1}; vwait ::_pow_tick
            }
            list [llength [$::_mock_conn get_written]] \
                [string match {*proof of work was not solved within*registration abandoned*} [lindex $::_events end]]
        } finally {
            set ::tacky_register_session::PowDeadlineMs $saved
        }
    } -result {0 1}

# -- answers are matched to what was asked (XEP-0077 over RFC 6120 8.2) -------

test reg-stray-result-is-not-success {a result whose id is not the submit's does not count as <Success>; the submit's own does} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        drive_to_form
        tacky register submit -values {username alice password secret}
        set ::_events {}
        $::_mock_conn inject [j iq -type result -id something-else]
        $::_mock_conn inject [j iq -type result -id reg-1]
        set before [lmap e $::_events { lindex $e 0 }]
        $::_mock_conn inject [make_reg_success]
        list $before [lmap e $::_events { lindex $e 0 }]
    } -result {{} <Success>}

test reg-answer-from-another-entity-is-ignored {the submit's id from someone other than the server is not its answer} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        drive_to_form
        tacky register submit -values {username alice password secret}
        set ::_events {}
        $::_mock_conn inject [j iq -type result -id reg-2 -from evil.example]
        set a [llength $::_events]
        $::_mock_conn inject [j iq -type result -id reg-2 -from Example.com]
        list $a [lmap e $::_events { lindex $e 0 }]
    } -result {0 <Success>}

test reg-answer-from-the-idn-server-in-its-other-spelling-is-its-answer {a server dialled by its A-label answers from its U-label, and that is the server} \
    {*}$common \
    -body {
        tacky register connect -host xn--mnchen-3ya.de
        drive_to_form
        tacky register submit -values {username alice password secret}
        set ::_events {}
        $::_mock_conn inject [j iq -type result -id reg-2 -from münchen.de]
        lmap e $::_events { lindex $e 0 }
    } -result <Success>

test reg-register-feature-in-another-namespace-is-not-it {a <register/> stream feature outside http://jabber.org/features/iq-register is no in-band registration} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn clear
        $::_mock_conn inject [j features { j register -ns urn:example:not-ibr }]
        set ev [lindex $::_events 0]
        list [lindex $ev 0] [llength [$::_mock_conn get_written]]
    } -result {<Error> 0}

# -- XEP-0077 3.3: a password change the server answers with a form -----------

# -- XEP-0445 pre-authenticated registration -----------------------------------

# The features of a server that takes invitations: the ibr-token feature,
# with or without the iq-register one (a closed registration leaves it out).
proc make_preauth_features {{open 1}} {
    j features {
        if {$open} { j register -ns http://jabber.org/features/iq-register }
        j register -ns urn:xmpp:ibr-token:0
    }
}

# The server's answer to the iq written last, by its id.
proc answer_last {type {text ""}} {
    set iq [lindex [$::_mock_conn get_written] end]
    set id [xsearch $iq -get @id]
    if {$type eq "result"} {
        return [j iq -type result -from example.com -id $id]
    }
    j iq -type error -from example.com -id $id {
        j error -type cancel {
            j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            if {$text ne ""} { j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text }
        }
    }
}

proc the_form_result {} {
    set iq [lindex [$::_mock_conn get_written] end]
    j iq -type result -id [xsearch $iq -get @id] {
        j #as-is $::sample_reg_query
    }
}

test reg-preauth-sent-first-where-the-server-takes-it {with -preauth and urn:xmpp:ibr-token:0, the first IQ is a set to the domain carrying only <preauth xmlns='urn:xmpp:pars:0' token=.../>, and no form is asked for yet} \
    {*}$common \
    -body {
        tacky register connect -host example.com -preauth T0k3n+/=
        $::_mock_conn inject [make_preauth_features]
        set written [$::_mock_conn get_written]
        set iq [lindex $written 0]
        list [llength $written] [xsearch $iq -get @type] [xsearch $iq -get @to] \
            [llength [dict get $iq children]] \
            [xsearch $iq preauth -ns urn:xmpp:pars:0 -get @token] \
            [llength [xsearch $iq query]]
    } -result {1 set example.com 1 T0k3n+/= 0}

test reg-preauth-token-not-sent-over-an-unprotected-stream {the invitation's token stands for an account as a password does: over a stream that is not encrypted, or a certificate taken only by an exception, it is not sent, and <Error> says why} \
    {*}$common \
    -body {
        set out {}
        foreach trust {{encrypted 0 cert_exception 0} {encrypted 1 cert_exception 1}} {
            tacky register connect -host example.com -preauth tok
            set ::_mock_trust $trust
            set ::_events {}
            $::_mock_conn inject [make_preauth_features]
            set ev [lsearch -inline -index 0 $::_events <Error>]
            lappend out [llength [$::_mock_conn get_written]] \
                [string match "*not sent*" [dict getdef [lrange $ev 1 end] -message ""]]
            unset ::_mock_trust
            catch {tacky register cancel}
        }
        set out
    } -result {0 1 0 1}

test reg-preauth-accepted-then-the-form {the token's result asks for the form, which arrives as <Form>} \
    {*}$common \
    -body {
        tacky register connect -host example.com -preauth tok
        $::_mock_conn inject [make_preauth_features]
        $::_mock_conn inject [answer_last result]
        set get [lindex [$::_mock_conn get_written] end]
        $::_mock_conn inject [the_form_result]
        list [xsearch $get -get @type] [xsearch $get query -get ns] \
            [llength [xsearch $get preauth]] [lindex $::_events 0 0]
    } -result {get jabber:iq:register 0 <Form>}

test reg-preauth-closed-registration-opens-with-the-token {a server offering only the ibr-token feature (registration closed) is still asked, after the token} \
    {*}$common \
    -body {
        tacky register connect -host example.com -preauth tok
        $::_mock_conn inject [make_preauth_features 0]
        set first [lindex [$::_mock_conn get_written] 0]
        $::_mock_conn inject [answer_last result]
        set get [lindex [$::_mock_conn get_written] end]
        list [xsearch $first preauth -ns urn:xmpp:pars:0 -get @token] \
            [xsearch $get query -get ns] $::_events
    } -result {tok jabber:iq:register {}}

test reg-preauth-refused-is-the-servers-error {a refused token is <Error> in the server's words, and no form is asked for} \
    {*}$common \
    -body {
        tacky register connect -host example.com -preauth spent
        $::_mock_conn inject [make_preauth_features]
        $::_mock_conn inject [answer_last error "The provided token is invalid or expired"]
        set ev [lindex $::_events 0]
        list [lindex $ev 0] [dict get [lrange $ev 1 end] -message] \
            [llength [$::_mock_conn get_written]]
    } -result {<Error> {The provided token is invalid or expired} 1}

test reg-preauth-without-the-feature-goes-without {a server without urn:xmpp:ibr-token:0 is asked for the form at once and never sees the token} \
    {*}$common \
    -body {
        tacky register connect -host example.com -preauth tok
        $::_mock_conn inject [make_reg_features]
        set written [$::_mock_conn get_written]
        set raw [::tacky::core::xml::write [lindex $written 0]]
        list [llength $written] [xsearch [lindex $written 0] query -get ns] \
            [string match *preauth* $raw] [string match *tok* $raw]
    } -result {1 jabber:iq:register 0 0}

test reg-preauth-without-the-feature-the-error-is-the-servers {there, the server's refusal of the registration is the <Error>, as it said it} \
    {*}$common \
    -body {
        tacky register connect -host example.com -preauth tok
        drive_to_form
        tacky register submit -values {username alice password secret}
        set ::_events {}
        $::_mock_conn inject [make_reg_error "Registration is closed"]
        set ev [lindex $::_events 0]
        list [lindex $ev 0] [dict get [lrange $ev 1 end] -message]
    } -result {<Error> {Registration is closed}}

test reg-no-token-at-an-invite-only-server {a server offering only invitations, given none, is an <Error> saying so, and nothing is sent} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_preauth_features 0]
        set ev [lindex $::_events 0]
        list [lindex $ev 0] [dict get [lrange $ev 1 end] -message] \
            [llength [$::_mock_conn get_written]]
    } -result {<Error> {This server registers new accounts only by invitation} 0}

test reg-no-token-at-an-open-server-sends-no-preauth {without a token the ibr-token feature changes nothing: the form is asked for} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_preauth_features]
        set iq [lindex [$::_mock_conn get_written] 0]
        list [llength [$::_mock_conn get_written]] [xsearch $iq query -get ns] [llength [xsearch $iq preauth]]
    } -result {1 jabber:iq:register 0}

test reg-preauth-answer-from-elsewhere-ignored {an answer to the token from anyone but the server is not taken} \
    {*}$common \
    -body {
        tacky register connect -host example.com -preauth tok
        $::_mock_conn inject [make_preauth_features]
        set id [xsearch [lindex [$::_mock_conn get_written] end] -get @id]
        $::_mock_conn inject [j iq -type result -from evil.example -id $id]
        list [llength [$::_mock_conn get_written]] $::_events
    } -result {1 {}}

test reg-add-from-uri-holds-the-invitation {add_from_uri of a register link makes no account, answers the JID, and the next connect to that domain presents the token and fills the user name in} \
    {*}$common \
    -body {
        set answer [tacky account add_from_uri -uri "xmpp:juliet@Example.COM?register;preauth=abc%2Bd"]
        set accounts [tacky account list]
        tacky register connect -host example.com
        $::_mock_conn inject [make_preauth_features]
        set token [xsearch [lindex [$::_mock_conn get_written] 0] preauth -ns urn:xmpp:pars:0 -get @token]
        $::_mock_conn inject [answer_last result]
        $::_mock_conn inject [the_form_result]
        set user {}
        foreach f [dict get [tacky register form] fields] {
            if {[dict get $f var] eq "username"} { set user [dict get $f value] }
        }
        list $answer $accounts $token $user
    } -result {juliet@example.com {} abc+d juliet}

test reg-add-from-uri-server-only-link-answers-the-domain {a link naming only its server answers the domain; the token is held there, and a connect elsewhere carries none} \
    {*}$common \
    -body {
        set answer [tacky account add_from_uri -uri "xmpp:example.com?register;preauth=tok"]
        tacky register connect -host other.example -token b
        $::_mock_conn inject [make_preauth_features]
        set elsewhere [llength [xsearch [lindex [$::_mock_conn get_written] 0] preauth]]
        tacky register connect -host example.com -token a
        $::_mock_conn inject [make_preauth_features]
        list $answer $elsewhere \
            [xsearch [lindex [$::_mock_conn get_written] 0] preauth -ns urn:xmpp:pars:0 -get @token]
    } -result {example.com 0 tok}

test reg-held-invitation-spent-on-success {once a registration with the held token succeeds, the next connect to the domain carries none} \
    {*}$common \
    -body {
        tacky account add_from_uri -uri "xmpp:example.com?register;preauth=tok"
        tacky register connect -host example.com
        $::_mock_conn inject [make_preauth_features]
        $::_mock_conn inject [answer_last result]
        $::_mock_conn inject [the_form_result]
        tacky register submit -values {username alice password secret ocr x}
        $::_mock_conn inject [answer_last result]
        set ok [lindex $::_events end 0]
        tacky register connect -host example.com
        $::_mock_conn inject [make_preauth_features]
        list $ok [llength [xsearch [lindex [$::_mock_conn get_written] 0] preauth]]
    } -result {<Success> 0}

test reg-explicit-preauth-wins-over-the-held-one {-preauth given to connect is the one sent} \
    {*}$common \
    -body {
        tacky account add_from_uri -uri "xmpp:example.com?register;preauth=held"
        tacky register connect -host example.com -preauth given
        $::_mock_conn inject [make_preauth_features]
        xsearch [lindex [$::_mock_conn get_written] 0] preauth -ns urn:xmpp:pars:0 -get @token
    } -result given

test reg-add-from-uri-register-link-needs-a-token {a register link without a token, or with a malformed one, is refused and nothing is held} \
    {*}$common \
    -body {
        set out {}
        foreach uri {xmpp:example.com?register xmpp:example.com?register;preauth=
                     {xmpp:example.com?register;preauth=a%20b} xmpp:example.com?register;preauth=%zz} {
            catch {tacky account add_from_uri -uri $uri} m
            lappend out $m
        }
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        lappend out [llength [xsearch [lindex [$::_mock_conn get_written] 0] preauth]]
    } -result {{the registration link carries no invitation token (preauth)} {the link's invitation token is malformed} {the link's invitation token is malformed} {malformed percent-encoding in "%zz"} 0}

package require tacky::testhelpers
set pwform_common [tacky_env -mock conn -account user@test.example.com]

proc pwform_reply {args} {
    $::_client.conn feed [j iq -from test.example.com \
        -id [xsearch [lindex [$::_client.conn get_written] end] -get @id] {*}$args]
}

# The 3.3 refusal: not-authorized, and the form the server wants instead.
proc pwform_refusal {{extra ""}} {
    pwform_reply -type error [string map [list %EXTRA% $extra] {
        j query -ns jabber:iq:register {
            j x -ns jabber:x:data -type form {
                j title -body "Password Change"
                j field -type hidden -var FORM_TYPE { j value -body jabber:iq:register:changepassword }
                j field -type text-single -label Username -var username { j required }
                j field -type text-private -label "Old Password" -var old_password { j required }
                j field -type text-private -label "New Password" -var password { j required }
                %EXTRA%
            }
        }
        j error -type modify { j not-authorized -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
}

proc pwform_field {iq var} {
    foreach f [xsearch $iq query x field] {
        if {[xsearch $f -get @var] eq $var} { return [xsearch $f value -get body] }
    }
    return MISSING
}

test reg-password-change-form-is-filled-and-sent {a change refused with the changepassword form is sent again as that form, filled with the username, the old and the new password, and a result stores the new one} \
    {*}$pwform_common \
    -body {
        set ::pw_reply pending
        $::_client configure -password oldpass
        $::_client change_password -password newpass -command {apply {{m} { set ::pw_reply ok }}}
        pwform_refusal
        set iq [lindex [$::_client.conn get_written] end]
        set sent [list [xsearch $iq query x -get @type] [pwform_field $iq FORM_TYPE] \
            [pwform_field $iq username] [pwform_field $iq old_password] [pwform_field $iq password]]
        pwform_reply -type result
        list $sent $::pw_reply [$::_client cget -password]
    } -result {{submit jabber:iq:register:changepassword user oldpass newpass} ok newpass}

test reg-password-change-form-asking-more-is-an-error {a form asking for a field we cannot fill reaches -onerror and is not sent} \
    {*}$pwform_common \
    -body {
        set ::pw_err ""
        $::_client configure -password oldpass
        $::_client change_password -password newpass -onerror {apply {{m} { set ::pw_err $m }}}
        set n [llength [$::_client.conn get_written]]
        pwform_refusal { j field -type text-single -label "Mother's maiden name" -var secretq { j required } }
        list $::pw_err [expr {[llength [$::_client.conn get_written]] - $n}]
    } -result {{The server's password change form asks for more: Mother's maiden name is required} 0}

test reg-password-change-form-is-sent-once {a second form in answer to the filled one is an error, not a loop} \
    {*}$pwform_common \
    -body {
        set ::pw_err ""
        $::_client configure -password oldpass
        $::_client change_password -password newpass -onerror {apply {{m} { set ::pw_err $m }}}
        pwform_refusal
        set n [llength [$::_client.conn get_written]]
        pwform_refusal
        list $::pw_err [expr {[llength [$::_client.conn get_written]] - $n}]
    } -result {not-authorized 0}

# -- the server closes an idle registration stream (issue #1) ---------------
#
# Nothing goes on the wire between the form and the submit, and a server
# closes an unauthenticated stream after its negotiation timeout (ejabberd's
# 120 s): the close is no error while the form is merely open, and the
# submit dials again, asks for the form again and sends it, without the
# user, unless the new form needs them.

proc reg_until {script {ms 5000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {![uplevel 1 [list expr $script]] && [clock milliseconds] < $end} {
        set ::_reg_tick 0; after 10 {set ::_reg_tick 1}; vwait ::_reg_tick
    }
    uplevel 1 [list expr $script]
}

# The answer to the form query written last: a form of the user's two fields
# and the server's hidden challenge, with the SHA-256 field when a label is
# given.
proc answer_form {challenge {label ""}} {
    set iq [lindex [$::_mock_conn get_written] end]
    j iq -type result -id [xsearch $iq -get @id] {
        j query -ns jabber:iq:register {
            j x -ns jabber:x:data -type form {
                j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:captcha }
                j field -var username -type text-single -label User { j required }
                j field -var password -type text-private -label Password { j required }
                j field -var from -type hidden { j value -body example.com }
                j field -var challenge -type hidden { j value -body $challenge }
                if {$label ne ""} {
                    j field -var SHA-256 -type text-single -label $label { j required }
                }
            }
        }
    }
}

# The {var value ...} of the form the submit written last carries.
proc submitted {} {
    set iq [lindex [$::_mock_conn get_written] end]
    if {$iq eq "" || [xsearch $iq -get @type] ne "set"} { return {} }
    set vals {}
    xsearch $iq query x field -script f {
        dict set vals [xsearch $f -get @var] [xsearch $f value -get body]
    }
    return $vals
}

proc event_names {} { lmap e $::_events { lindex $e 0 } }

test reg-closed-while-the-form-is-open-is-no-error {the server closing the stream while the user fills the form is no <Error>, and the form is still there} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [answer_form c1]
        set ::_events {}
        $::_mock_conn fire_disconnect "stream error: connection-timeout: Idle connection"
        list [event_names] [llength [dict get [tacky register form] fields]]
    } -result {{} 5}

test reg-submit-after-the-server-closed-dials-again-and-sends {a submit on a closed stream dials again, asks for the form again and sends the answers with the new form's challenge, with no new <Form>} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [answer_form c1]
        $::_mock_conn fire_disconnect "stream error: connection-timeout: Idle connection"
        set old $::_mock_made
        set ::_events {}
        tacky register submit -values {username alice password secret challenge c1}
        set redialled [expr {$::_mock_made - $old}]
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [answer_form c2]
        set vals [submitted]
        $::_mock_conn inject [answer_last result]
        list $redialled [dict get $vals username] [dict get $vals password] \
            [dict get $vals challenge] [event_names]
    } -result {1 alice secret c2 <Success>}

test reg-closed-during-the-solve-solves-the-new-challenge {the stream closed while the proof of work is being solved: the solve stops, the session dials again and solves the new form's challenge} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [answer_form c1 0123456789ab]
        tacky register submit -values {username alice password secret}
        set ::_reg_tick 0; after 20 {set ::_reg_tick 1}; vwait ::_reg_tick
        set old $::_mock_made
        set ::_events {}
        $::_mock_conn fire_disconnect "stream error: connection-timeout: Idle connection"
        set redialled [expr {$::_mock_made - $old}]
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [answer_form c2 a]
        set sent [reg_until {[dict exists [submitted] SHA-256]}]
        set vals [submitted]
        list $redialled $sent [dict get $vals challenge] \
            [string match "example.com*" [dict get $vals SHA-256]] \
            [string match "*a" [::sha2::sha256 -hex [dict get $vals SHA-256]]] \
            [lsearch -inline -all [event_names] <Error>]
    } -result {1 1 c2 1 1 {}}

test reg-dialling-again-fails-with-a-plain-error {when the dial a submit makes after a close fails too, the <Error> says the server closed the connection, not the transport's words} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [answer_form c1]
        $::_mock_conn fire_disconnect "stream error: connection-timeout: Idle connection"
        set ::_events {}
        tacky register submit -values {username alice password secret}
        $::_mock_conn fire_disconnect "connect: connection refused"
        list [event_names] [dict get [lrange [lindex $::_events 0] 1 end] -message]
    } -result {<Error> {The server closed the connection, try again}}

test reg-closed-before-the-submit-is-answered-is-a-plain-error {a close while the submit waits for its answer is an <Error> in plain words, and the next submit dials again} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [answer_form c1]
        tacky register submit -values {username alice password secret}
        set ::_events {}
        $::_mock_conn fire_disconnect "stream error: connection-timeout: Idle connection"
        set first [list [event_names] [dict get [lrange [lindex $::_events 0] 1 end] -message]]
        set old $::_mock_made
        tacky register submit -values {username alice password secret}
        list $first [expr {$::_mock_made - $old}]
    } -result {{<Error> {The server closed the connection, try again}} 1}

test reg-new-form-with-a-captcha-is-asked-again {when the form fetched again carries a captcha image, the user is asked: <Form> and <MediaReady>, and nothing is sent} \
    {*}$common \
    -body {
        tacky register connect -host example.com
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [answer_form c1]
        $::_mock_conn fire_disconnect "stream error: connection-timeout: Idle connection"
        set old $::_mock_made
        set ::_events {}
        tacky register submit -values {username alice password secret}
        set redialled [expr {$::_mock_made - $old}]
        $::_mock_conn inject [make_reg_features]
        $::_mock_conn inject [the_form_result]
        list $redialled [event_names] [lmap iq [$::_mock_conn get_written] { xsearch $iq -get @type }]
    } -result {1 {<Form> <MediaReady>} get}
