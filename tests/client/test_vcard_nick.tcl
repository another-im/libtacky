# Tests for tacky_vcard's cached NICKNAME: empty before the own vCard is
# fetched, read from it once it is, and gone with the connection.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set vcard_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

proc vcn_fetch_iq {} {
    set found ""
    foreach iq [c.conn get_written] {
        if {[xsearch $iq -get @type] eq "get" && [xsearch $iq vCard -ns vcard-temp] ne ""} {
            set found $iq
        }
    }
    return $found
}

# Bring the session up, which fetches the own vCard, and answer it.
proc vcn_ready_with {script} {
    c.conn configure -bound-jid user@test.example.com/res
    c.conn fire_ready 0
    set iq [vcn_fetch_iq]
    c.conn feed [j iq -type result -id [xsearch $iq -get @id] \
        [list j vCard -ns vcard-temp $script]]
}

test vcard-nick-before-fetch {nick is empty before the own vCard arrives} \
    {*}$vcard_common \
    -body { c vcard nick } -result {}

test vcard-nick-from-fetched-vcard {nick reads NICKNAME from the fetched own vCard} \
    {*}$vcard_common \
    -body {
        vcn_ready_with { j FN -body {Full Name}; j NICKNAME -body nicky }
        c vcard nick
    } -result {nicky}

test vcard-nick-vcard-without-nickname {a fetched vCard with no NICKNAME reads empty} \
    {*}$vcard_common \
    -body {
        vcn_ready_with { j FN -body {Full Name} }
        c vcard nick
    } -result {}

test vcard-nick-forgotten-on-disconnect {the cached vCard goes with the connection} \
    {*}$vcard_common \
    -body {
        vcn_ready_with { j NICKNAME -body nicky }
        set before [c vcard nick]
        c.conn fire_disconnect gone
        list $before [c vcard nick]
    } -result {nicky {}}
