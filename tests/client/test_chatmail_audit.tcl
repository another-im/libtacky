# Findings of the audit of 2026-12-24 (notes/review-15-audit.md, M2 and M3)
# in the Delta Chat module, as cases: a SecureJoin step taken once is not
# taken again after a restart, and a change of ours that cannot be sent is
# refused, not shown as done.
# protocols: openpgp chatmail
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::chatmailfixture
namespace eval ::cs {}
set ::mf::common [::mf::makeEnv]
namespace eval ::cs {
    variable NS https://ns.another.im/mail/0
    proc bob {} { ::mf::contact c bob@example.org }
    proc ann {} { ::mf::contact e ann@example.net }
}
proc ::cs::written {cl} { lmap m $::mf::Mails { if {[lindex $m 0] ne $cl} continue; lindex $m 1 } }
proc ::cs::replay {} {
    foreach m [::cs::written e] {
        set mail [xsearch $m mail -get node]
        c conn feed [j message -type chat -from [::cs::bob] -to ann@example.net -id [xsearch $m -get @id] {
            j mail -ns $::cs::NS -id [xsearch $mail -get @id] -from bob@example.org {
                j header -name Autocrypt -body [::tacky::xmpp::chatmail::autocrypt header bob@example.org [e ox public]]
                foreach h [xsearch $mail header -gather node] { j #as-is $h }
                foreach h [xsearch $mail encrypted -gather node] { j #as-is $h }
            }
        }]
    }
    ::mf::pump
}

test audit-a-removed-joiner-does-not-come-back-by-a-replayed-step {
    bob joined ann's group by her invite and was removed; his steps handed to her client again, byte for byte, in the same session and after her client started anew (what remembers a mail read is memory): he is not a member again and no "member added" goes to the group; after the restart his first request is answered as any request of a live invite is (one mail, our key and nothing else), the step with the secret is not taken
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    c chatmail Put group/abcdefghijk [dict create id abcdefghijk name Team members {ann@example.net}]
    set code [dict get [c chatmail invite -room abcdefghijk@delta.example.net] code]
    e chatmail join -code $code
    ::mf::pump
    set out [list [lsort [dict get [c chatmail Group abcdefghijk] members]]]
    c chatmail remove_member -room abcdefghijk@delta.example.net -jid [::cs::bob]
    ::mf::pump
    lappend out [lsort [dict get [c chatmail Group abcdefghijk] members]]
    # the same session: nothing
    set n [llength [::cs::written c]]
    ::cs::replay
    lappend out same-session [lsort [dict get [c chatmail Group abcdefghijk] members]] [expr {[llength [::cs::written c]] - $n}]
    # a new module object, as after a restart
    c setting set -key chatmail_enabled -value 0
    c setting set -key chatmail_enabled -value 1
    c chatmail OnReady
    ::mf::pump
    set n [llength [::cs::written c]]
    ::cs::replay
    lappend out restarted [lsort [dict get [c chatmail Group abcdefghijk] members]] [expr {[llength [::cs::written c]] - $n}]
} -result {{ann@example.net bob@example.org} ann@example.net same-session ann@example.net 0 restarted ann@example.net 1}

test audit-a-finished-join-is-not-taken-again-after-a-restart {
    bob was verified by ann's invite; her client starts anew and his steps come again: his request is answered as any request of a live invite is, but no second confirm goes out and he is not told verified a second time
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    e chatmail join -code [dict get [c chatmail invite] code]
    ::mf::pump
    c setting set -key chatmail_enabled -value 0
    c setting set -key chatmail_enabled -value 1
    c chatmail OnReady
    ::mf::pump
    set n [llength [::cs::written c]]
    set ev [llength [::mf::events chatmail <Verified>]]
    ::cs::replay
    list [expr {[llength [::cs::written c]] - $n}] [expr {[llength [::mf::events chatmail <Verified>]] - $ev}]
} -result {1 0}
cleanupTests
