package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client

# How an account connects, through a backup and back (tacky/xmpp/store/backup.tcl
# RouteOut, RouteIn): its proxy, Tor and I2P, its sign-in protocol and pin.
# The restored accounts connect as the restore ends, so what the account goes
# through is in its row by then, and nothing dials around it.

set ::br_argon2 $::tacky_backup::Argon2
set ::tacky_backup::Argon2 {m 8 t 1 p 1}
set br_acc me@capulet.lit
set br_events {}

proc ::tacky {verb args} {
    if {$verb eq "emit"} { lappend ::br_events $args }
}

# An install under ROOT/TAG.
proc br_install {root tag} {
    set at [file join $root $tag]
    tacky_type create ::$tag -media-backend remote -transient 0 -config-dir [file join $at c] \
        -data-dir [file join $at d] -cache-dir [file join $at k]
}

# What ::T's account says of its way to the server.
proc br_way {t} {
    set row [$t account Row $::br_acc]
    lmap k {host port tls proxy tor i2p sasl2 resource} { dict get $row $k }
}

# Export from a fresh install whose account has FIELDS, restore into ::new.
# With NEXT the document is a plain one, put through that script first.
proc br_restore {root fields {export {-passphrase pw}} {next ""}} {
    br_install $root old
    old account add -acc $::br_acc -password s3cret -enabled 0
    old account set -acc $::br_acc {*}$fields
    set path [file join $root backup]
    old storage export -path $path {*}$export
    if {$next ne ""} {
        set f [open $path r+]; fconfigure $f -encoding utf-8
        set text [{*}$next [read $f]]
        seek $f 0; puts -nonewline $f $text; chan truncate $f; close $f
    }
    br_install $root new
    new storage import -path $path -passphrase pw
}

proc br_enabled {text} { string map {{enabled='false'} {enabled='true'}} $text }

proc br_accept {name sock args} {
    incr ::br_hits($name)
    fconfigure $sock -translation binary -blocking 0
    lappend ::br_open $sock
    fileevent $sock readable [list br_read $name $sock]
}
# A SOCKS5 proxy's first two answers: a login is wanted, and none is good.
proc br_read {name sock} {
    set bytes [read $sock]
    if {[eof $sock]} { close $sock; return }
    if {$name ne "proxy"} return
    lappend ::br_heard $bytes
    puts -nonewline $sock [expr {[llength $::br_heard] % 2 ? "\x05\x02" : "\x01\x01"}]
    flush $sock
}

set br_setup {
    set root [file tempdir]
    array unset ::br_hits; array set ::br_hits {direct 0 proxy 0}
    set ::br_events {}; set ::br_heard {}; set ::br_open {}
    set direct [socket -server {br_accept direct} -myaddr 127.0.0.1 0]
    set proxy [socket -server {br_accept proxy} -myaddr 127.0.0.1 0]
    set dport [lindex [fconfigure $direct -sockname] 2]
    set pport [lindex [fconfigure $proxy -sockname] 2]
}
set br_cleanup {
    foreach t {old new} { catch {::$t destroy} }
    foreach s [list $direct $proxy {*}$::br_open] { catch {close $s} }
    file delete -force $root
}

# Wait for the first refusal the restored account's connection meets.
proc br_wait_error {} {
    set until [expr {[clock milliseconds] + 10000}]
    while {[clock milliseconds] < $until} {
        foreach e $::br_events { if {[lindex $e 1] eq "<ConnError>"} { return 1 } }
        after 20 {set ::br_tick 1}; vwait ::br_tick
    }
    return 0
}

test backup-route-is-restored {proxy, tor, i2p, sasl2, the endpoint and the chosen resource come back as they were, each its own way} \
    -setup $br_setup -cleanup $br_cleanup -body {
        set out {}
        foreach fields {
            {-proxy socks5://u:p:w@10.0.0.1:1080 -sasl2 1}
            {-tor 1 -host x.onion -port 5223 -tls direct}
            {-i2p 1 -proxy socks5://[::1]:4447 -sasl2 0}
            {-resource mine}
        } {
            br_restore $root $fields
            lappend out [expr {[br_way old] eq [br_way new] ? "same" : [br_way new]}] \
                [new account ChosenResource $br_acc]
            old destroy; new destroy
            file delete -force $root/old $root/new $root/backup
        }
        set out
    } -result {same {} same {} same {} same mine}

test backup-route-keeps-the-sign-in-pin {what the account signed in with before is held to by the restored one; a pin of unknown words is recorded afresh} \
    -setup $br_setup -cleanup $br_cleanup -body {
        br_install $root old
        old account add -acc $br_acc -password s3cret -enabled 0
        old account StoreSaslPin $br_acc {sasl2 1 mechanism plus cb tls-exporter ssdp 1}
        old storage export -path $root/b -format plain
        br_install $root new
        new storage import -path $root/b -passphrase pw
        set out [list [new account PinOf [new account Row $br_acc]]]
        new destroy; file delete -force $root/new
        set f [open $root/b r]; set text [read $f]; close $f
        set f [open $root/b2 w]; puts -nonewline $f [string map {{mechanism plus} {mechanism zzz}} $text]; close $f
        br_install $root new
        new storage import -path $root/b2 -passphrase pw
        lappend out [new account PinOf [new account Row $br_acc]]
    } -result {{sasl2 1 mechanism plus cb tls-exporter ssdp 1} {}}

test backup-route-tor-first-dial {a restored account that went through Tor makes its first connection there, and none to the server itself, also when Tor refuses it} \
    -setup $br_setup -cleanup $br_cleanup -body {
        br_restore $root [list -tor 1 -proxy socks5://127.0.0.1:$pport -host 127.0.0.1 -port $dport] {-format plain} br_enabled
        list error=[br_wait_error] direct=$::br_hits(direct) proxy=[expr {$::br_hits(proxy) > 0}]
    } -result {error=1 direct=0 proxy=1}

test backup-route-unreachable-proxy {a restored proxy, Tor or I2P nothing listens at is a connection error, never a direct connection} \
    -setup $br_setup -cleanup $br_cleanup -body {
        close $proxy
        set out {}
        foreach extra {{} {-tor 1} {-i2p 1}} {
            set ::br_events {}
            br_restore $root [list -proxy socks5://127.0.0.1:$pport -host 127.0.0.1 -port $dport {*}$extra] \
                {-format plain} br_enabled
            lappend out [br_wait_error] $::br_hits(direct)
            old destroy; new destroy
            file delete -force $root/old $root/new $root/backup
        }
        set out
    } -result {1 0 1 0 1 0}

test backup-route-proxy-password {the proxy's password is in a sealed backup's sealed part alone: not in the file as it lies, not in a plain one, not in one without passwords; the login's name stays, and the restored account is refused by its proxy and goes nowhere else} \
    -setup $br_setup -cleanup $br_cleanup -body {
        set url socks5://bob:pr0xypw@127.0.0.1:$pport
        set out {}
        foreach {name export} {sealed {-passphrase pw} bare {-passphrase pw -passwords 0} plain {-format plain}} {
            br_restore $root [list -proxy $url] $export
            set f [open $root/backup rb]; set bytes [read $f]; close $f
            lappend out $name [string match *pr0xypw* $bytes] \
                [string map [list $pport PORT] [lindex [br_way new] 3]]
            old destroy; new destroy
            file delete -force $root/old $root/new $root/backup
        }
        br_restore $root [list -proxy $url -host 127.0.0.1 -port $dport] {-format plain} br_enabled
        lappend out error=[br_wait_error] direct=$::br_hits(direct)
    } -result {sealed 0 socks5://bob:pr0xypw@127.0.0.1:PORT bare 0 socks5://bob@127.0.0.1:PORT plain 0 socks5://bob@127.0.0.1:PORT error=1 direct=0}

test backup-route-password-is-in-no-log {neither the export, the restore, the dial nor a refusal of the document says the proxy's password} \
    -setup $br_setup -cleanup {
        rename ::jlog {}; rename ::br_jlog ::jlog
        eval $br_cleanup
    } -body {
        rename ::jlog ::br_jlog
        set ::br_log {}
        proc ::jlog args { lappend ::br_log $args }
        br_restore $root [list -proxy socks5://bob:pr0xypw@127.0.0.1:$pport -host 127.0.0.1 -port $dport]
        new account enable -acc $br_acc
        br_wait_error
        new destroy; file delete -force $root/new
        br_install $root new
        set text [string map {PLAIN {}} "<?xml version='1.0'?><server-data xmlns='urn:xmpp:pie:0'><host jid='capulet.lit'><user name='me'><client xmlns='https://ns.another.im/pie/0'><account enabled='true' proxy='http://bob:pr0xypw@h:1'/></client></user></host></server-data>"]
        set f [open $root/bad w]; puts -nonewline $f $text; close $f
        catch {new storage import -path $root/bad -passphrase pw} err
        list logged=[expr {[llength $::br_log] > 0}] \
            [string match *pr0xypw* [list $::br_log $::br_events $err]] $err [new account list]
    } -result {logged=1 0 {the proxy of me@capulet.lit does not read} {}}

test backup-route-unreadable-refuses {a document whose route this build cannot take restores nothing, rather than an account that signs in directly} \
    -setup $br_setup -cleanup $br_cleanup -body {
        set out {}
        foreach attrs {{proxy='http://h:1'} {tor='maybe'} {tor='true' i2p='true'} {route-new='x'}} {
            set f [open $root/bad w]
            puts -nonewline $f "<server-data xmlns='urn:xmpp:pie:0'><host jid='capulet.lit'><user name='me' password='p'><client xmlns='https://ns.another.im/pie/0'><account enabled='true' host='127.0.0.1' port='$dport' $attrs/></client></user></host></server-data>"
            close $f
            br_install $root new
            lappend out [catch {new storage import -path $root/bad -passphrase pw}] [new storage status] [new account list]
            new destroy; file delete -force $root/new
        }
        lappend out $::br_hits(direct)
    } -result {1 plaintext {} 1 plaintext {} 1 plaintext {} 1 plaintext {} 0}

test backup-route-made-up-words {what a document says that the account's own `set` would not have kept is not kept: a resource too long, a pin of SASL2 beside sasl2 off} \
    -setup $br_setup -cleanup $br_cleanup -body {
        set out {}
        foreach attrs [list "chosen-resource='[string repeat a 300]'" "chosen-resource='mine'" \
                "sasl2='false' sasl-pin='sasl2 1 mechanism plus cb tls-exporter ssdp 1'"] {
            set f [open $root/doc w]
            puts -nonewline $f "<server-data xmlns='urn:xmpp:pie:0'><host jid='capulet.lit'><user name='me' password='p'><client xmlns='https://ns.another.im/pie/0'><account enabled='false' $attrs/></client></user></host></server-data>"
            close $f
            br_install $root new
            new storage import -path $root/doc -passphrase pw
            lappend out [new account ChosenResource $br_acc] [dict get [new account Row $br_acc] sasl_pin]
            new destroy; file delete -force $root/new
        }
        set out
    } -result {{} {} mine {} {} {}}

test backup-route-older-document {a document written before 1.5.0 says nothing of a proxy: its account restores as it did, with none} \
    -setup $br_setup -cleanup $br_cleanup -body {
        br_restore $root {-tor 1 -sasl2 1} {-format plain} {apply {text {
            regsub -all { (tor|sasl2)='[a-z]*'} $text {}
        }}}
        lrange [br_way new] 3 6
    } -result {{} 0 0 {}}

rename ::tacky {}
set ::tacky_backup::Argon2 $::br_argon2
cleanupTests
