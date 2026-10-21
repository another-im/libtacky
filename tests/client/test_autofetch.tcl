# Tests for the auto-download hosts (autofetch.tcl, pte_seal.tcl): the
# list added to and taken from, host names kept canonical and what is none
# refused, the list kept across a restart, and its sync through the
# account's private PEP node sealed and signed as a draft is: published on
# every change, never in clear, a newer list from another own device
# applied, an older, unsigned or unsealed one not, and nothing published
# without an OMEMO identity.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_AF urn:tacky:autofetch:0

proc af_log {record} { lappend ::af_log [dict get $record -text] }

set af_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::af_log {}
    set ::af_savedLogproc [jlog cget -logproc]
    set ::af_savedLevel [jlog cget -defaultlevel]
    jlog configure -logproc af_log -defaultlevel debug
    set ::af_events {}
    tacky listen autofetch <Changed> {apply {{ev} {
        lappend ::af_events [dict get $ev -hosts]
    }}}
} -extra-cleanup {
    jlog configure -logproc $::af_savedLogproc -defaultlevel $::af_savedLevel
    ::drafts_h::cleanup
    unset -nocomplain ::af_events ::af_log ::af_savedLogproc ::af_savedLevel
}]

# The list the fake server holds for the account, "" for none.
proc af_stored {} { ::drafts_srv item $::acc $::NS_AF current }

# Whether $text appears anywhere in what went over the wire.
proc af_on_wire {text} {
    foreach st [$::_client conn get_written] {
        if {[string first $text [::tacky::core::xml::write $st]] >= 0} { return 1 }
    }
    return 0
}

# The <hosts/> another device publishes for $hosts, sealed to this client
# and to that device $o and signed by it, stamped $ts.
proc af_from_other {o ts hosts} {
    set xml [::tacky::core::xml::write [j hosts -ns $::NS_AF {
        foreach h $hosts { j host -name $h }
    }]]
    return [::drafts_h::pteFromOther $::_client $o $::NS_AF current $ts $xml]
}

proc af_publishes {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] eq $::NS_AF} { incr n }
    }
    return $n
}

# -- the list -----------------------------------------------------------------

test autofetch-starts-empty {no host is listed until one is added} \
    {*}$af_env -body {
        tacky autofetch hosts
    } -result {}

test autofetch-add-and-remove {add appends a host and says so, adding it again changes nothing; remove takes it off and says so, removing an unlisted one changes nothing} \
    {*}$af_env -body {
        set a [tacky autofetch add -host files.example.org]
        set b [tacky autofetch add -host upload.example.net]
        set c [tacky autofetch add -host files.example.org]
        set d [tacky autofetch remove -host files.example.org]
        set e [tacky autofetch remove -host nowhere.example]
        list $a $b $c $d $e $::af_events
    } -result {files.example.org {files.example.org upload.example.net} {files.example.org upload.example.net} upload.example.net upload.example.net {files.example.org {files.example.org upload.example.net} upload.example.net}}

test autofetch-host-names-are-canonical {a host is kept trimmed, lowercase and without a trailing dot, so its spellings are one entry; remove takes any of them} \
    {*}$af_env -body {
        tacky autofetch add -host "  Files.Example.ORG. "
        tacky autofetch add -host files.example.org
        tacky autofetch add -host 192.0.2.7
        set before [tacky autofetch hosts]
        tacky autofetch remove -host FILES.example.org.
        list $before [tacky autofetch hosts]
    } -result {{files.example.org 192.0.2.7} 192.0.2.7}

test autofetch-refuses-what-is-no-host-name {an empty host, a URL, a host with a port, a path, a space or an empty label is refused, and nothing is listed} \
    {*}$af_env -body {
        set errs {}
        foreach h {"" "   " https://files.example.org files.example.org:443 files.example.org/x "a b.example" a..example .example} {
            lappend errs [catch {tacky autofetch add -host $h}]
        }
        list $errs [catch {tacky autofetch add}] [tacky autofetch hosts] $::af_events
    } -result {{1 1 1 1 1 1 1 1} 1 {} {}}

test autofetch-list-is-kept-across-a-restart {the list is the installation's setting, read back by a fresh module} \
    {*}$af_env -body {
        tacky autofetch add -host files.example.org
        tacky autofetch add -host upload.example.net
        set fresh [tacky_autofetch %AUTO% -owner [$::_client cget -owner]]
        set hosts [$fresh hosts]
        $fresh destroy
        set hosts
    } -result {files.example.org upload.example.net}

# -- the sync -----------------------------------------------------------------

test autofetch-change-is-published-sealed {a change goes to the node as one private item, sealed to this device and a trusted own device and signed, never in clear} \
    {*}$af_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        $::_client conn clear
        tacky autofetch add -host secret-files.example
        ::drafts_h::settle $acc
        set item [af_stored]
        set me [::drafts_h::self $::_client]
        set opened [::drafts_h::open $NS_AF $item $other]
        list [dict get [::drafts_h::inner $item] ns] [af_on_wire secret-files] \
            [expr {[::drafts_h::rids $item] eq [lsort -integer [list [dict get $me dev] 777]]}] \
            [string match "*<hosts xmlns=?urn:tacky:autofetch:0?><host name=?secret-files.example?/></hosts>*" $opened] \
            [expr {[::drafts_h::stamp $item] == [tacky setting get -key autofetch_hosts_ts]}]
    } -result {urn:tacky:sealed:1 0 1 1 1}

test autofetch-publish-is-private {the item goes with XEP-0223's publish-options: whitelist, persistent, one item} \
    {*}$af_env -body {
        ::drafts_h::up $::_client $acc laptop
        $::_client conn clear
        tacky autofetch add -host files.example.org
        set found ""
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub publish -get @node] eq $NS_AF} { set found $st }
        }
        set fields {}
        xsearch $found pubsub publish-options x field -script f {
            lappend fields [xsearch $f -get @var] [xsearch $f value -get body]
        }
        list [xsearch $found pubsub publish item -get @id] \
            [dict get $fields pubsub#access_model] [dict get $fields pubsub#persist_items] \
            [dict get $fields pubsub#max_items]
    } -result {current whitelist true 1}

test autofetch-newer-list-from-another-device-is-applied {a newer list another own device sealed to this one and signed replaces the list here, whole, and is announced} \
    {*}$af_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        tacky autofetch add -host mine.example
        set ::af_events {}
        set ts [expr {[tacky setting get -key autofetch_hosts_ts] + 5000000}]
        ::drafts_h::event $::_client $acc $NS_AF current \
            [af_from_other $other $ts {phone.example Upload.Example.NET}]
        list [tacky autofetch hosts] $::af_events \
            [expr {[tacky setting get -key autofetch_hosts_ts] == $ts}]
    } -result {{phone.example upload.example.net} {{phone.example upload.example.net}} 1}

test autofetch-list-from-an-own-device-not-verified-is-ignored {a newer list signed by an own device that blind trust alone takes (one the server may have added to our device list) is ignored, said at debug, and changes nothing; once the user verified that device, the same list applies} \
    {*}$af_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        tacky autofetch add -host mine.example
        set before [tacky setting get -key autofetch_hosts_ts]
        set ::af_events {}
        set ts [expr {$before + 5000000}]
        set item [::drafts_h::pteFromOther $::_client $other $NS_AF current $ts \
            [::tacky::core::xml::write [j hosts -ns $NS_AF { j host -name planted.example }]]]
        ::drafts_h::event $::_client $acc $NS_AF current $item
        set ignored [list [tacky autofetch hosts] $::af_events \
            [expr {[tacky setting get -key autofetch_hosts_ts] == $before}] \
            [llength [lsearch -all -glob $::af_log "pte_seal: a host list on the server was ignored: signed by a device of ours the user has not verified"]]]
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::event $::_client $acc $NS_AF current $item
        list $ignored [tacky autofetch hosts]
    } -result {{mine.example {} 1 1} planted.example}

test autofetch-older-list-from-another-device-is-ignored {a list stamped no newer than ours changes nothing} \
    {*}$af_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        tacky autofetch add -host mine.example
        set ::af_events {}
        set ts [tacky setting get -key autofetch_hosts_ts]
        ::drafts_h::event $::_client $acc $NS_AF current [af_from_other $other [expr {$ts - 1}] {old.example}]
        ::drafts_h::event $::_client $acc $NS_AF current [af_from_other $other $ts {same.example}]
        list [tacky autofetch hosts] $::af_events
    } -result {mine.example {}}

test autofetch-unsigned-list-is-refused {a sealed list without a signature -- the server's own, say -- is refused and logged, never applied} \
    {*}$af_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [expr {[clock seconds] * 1000000 + 60000000}]
        ::drafts_h::event $::_client $acc $NS_AF current \
            [::drafts_h::unsigned [af_from_other $other $ts {planted.example}]]
        list [tacky autofetch hosts] \
            [llength [lsearch -all -glob $::af_log "pte_seal: a host list on the server was refused: not signed"]]
    } -result {{} 1}

test autofetch-list-in-clear-is-refused {a list put on the node in clear -- which the server could write -- is refused and logged, never applied} \
    {*}$af_env -body {
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::event $::_client $acc $NS_AF current \
            [j hosts -ns $NS_AF { j host -name planted.example }]
        list [tacky autofetch hosts] \
            [llength [lsearch -all -glob $::af_log "pte_seal: a host list on the server was refused: not sealed"]]
    } -result {{} 1}

test autofetch-remote-junk-is-left-out {from another device: a name that is no host name is left out and a repeated one kept once} \
    {*}$af_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set ts [expr {[clock seconds] * 1000000 + 60000000}]
        ::drafts_h::event $::_client $acc $NS_AF current \
            [af_from_other $other $ts {good.example "bad host" https://x.example good.example GOOD.example. {}}]
        tacky autofetch hosts
    } -result good.example

test autofetch-server-list-is-read-on-ready {connecting reads the node, and a newer list there is the one in front} \
    {*}$af_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set ts [expr {[clock seconds] * 1000000 + 60000000}]
        ::drafts_srv put $acc $NS_AF current [af_from_other $other $ts {phone.example}]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        list [tacky autofetch hosts] [expr {[tacky setting get -key autofetch_hosts_ts] == $ts}]
    } -result {phone.example 1}

test autofetch-local-list-goes-up-when-the-server-has-an-older-one {connecting with a newer list here than the node holds publishes ours} \
    {*}$af_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        tacky autofetch add -host new.example
        ::drafts_h::settle $acc
        ::drafts_srv put $acc $NS_AF current [af_from_other $other 1000000 {old.example}]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        set opened [::drafts_h::open $NS_AF [af_stored] $other]
        list [tacky autofetch hosts] [string match "*new.example*" $opened] [string match "*old.example*" $opened]
    } -result {new.example 1 0}

test autofetch-stays-local-without-an-identity {without an OMEMO identity nothing is published, said once, and the list is kept here} \
    {*}$af_env -body {
        $::_client conn configure -bound-jid $acc/laptop
        $::_client conn fire_ready 0
        update
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq $NS_AF} {
                $::_client conn feed [j iq -type error -id [xsearch $st -get @id] {
                    j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            }
        }
        update
        $::_client conn clear
        tacky autofetch add -host a.example
        tacky autofetch add -host b.example
        update
        list [tacky autofetch hosts] [af_publishes] \
            [llength [lsearch -all -glob $::af_log "pte_seal: auto-download hosts stay on this device: no OMEMO identity*"]]
    } -result {{a.example b.example} 0 1}
