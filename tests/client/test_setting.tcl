package require tcltest
namespace import ::tcltest::*
package require tacky::driver

set common {
    -setup   {tacky_driver create ::tacky -media-backend remote}
    -cleanup {tacky destroy}
}

proc ::_test_cb {result} {
    lappend ::_cb $result
}

# -- get -------------------------------------------------------------------

test setting-get-value {get returns stored value} \
    {*}$common \
    -body {
        tacky setting set -key theme -value dark
        tacky setting get -key theme
    } -result {dark}

test setting-get-missing {get returns empty string for missing key} \
    {*}$common \
    -body {
        tacky setting get -key nonexistent
    } -result {}

test setting-get-command {get with -command calls back result} \
    {*}$common \
    -body {
        tacky setting set -key lang -value en
        set ::_cb {}
        tacky setting get -key lang -command ::_test_cb
        set ::_cb
    } -result {en}

test setting-get-missing-command {get with -command calls back empty string for missing key} \
    {*}$common \
    -body {
        set ::_cb {}
        tacky setting get -key missing -command ::_test_cb
        set ::_cb
    } -result {{}}

# -- set -------------------------------------------------------------------

test setting-set-insert {set inserts a new key} \
    {*}$common \
    -body {
        tacky setting set -key color -value blue
        tacky setting get -key color
    } -result {blue}

test setting-set-overwrite {set overwrites an existing key} \
    {*}$common \
    -body {
        tacky setting set -key color -value blue
        tacky setting set -key color -value red
        tacky setting get -key color
    } -result {red}

# -- list ------------------------------------------------------------------

test setting-list-empty {list returns empty when no settings} \
    {*}$common \
    -body {
        tacky setting list
    } -result {}

test setting-list-populated {list returns all keys} \
    {*}$common \
    -body {
        tacky setting set -key a -value 1
        tacky setting set -key b -value 2
        lsort [tacky setting list]
    } -result {a b}

test setting-list-command {list with -command calls back result} \
    {*}$common \
    -body {
        tacky setting set -key x -value 1
        set ::_cb {}
        tacky setting list -command ::_test_cb
        set ::_cb
    } -result {x}

# -- event -----------------------------------------------------------------

test setting-event-changed {set emits setting <Changed> with correct args} \
    {*}$common \
    -body {
        set ::_events {}
        tacky listen setting <Changed> {apply {{ev} {
            lappend ::_events $ev
        }}}
        tacky setting set -key font -value mono
        set ::_events
    } -result {{-key font -value mono}}

# -- pull ------------------------------------------------------------------

test setting-pull-emits-current {pull emits <Changed> with current value} \
    {*}$common \
    -body {
        tacky setting set -key theme -value dark
        set ::_events {}
        tacky listen setting <Changed> {apply {{ev} {
            lappend ::_events $ev
        }}}
        tacky setting pull -key theme
        set ::_events
    } -result {{-key theme -value dark}}

test setting-pull-missing {pull emits <Changed> with empty value for absent key} \
    {*}$common \
    -body {
        set ::_events {}
        tacky listen setting <Changed> {apply {{ev} {
            lappend ::_events $ev
        }}}
        tacky setting pull -key nope
        set ::_events
    } -result {{-key nope -value {}}}

# -- observe ---------------------------------------------------------------

test setting-observe-initial {observe fires once with the current value on subscribe} \
    {*}$common \
    -body {
        tacky setting set -key theme -value dark
        set ::_events {}
        tacky observe setting <Changed> -key theme {apply {{ev} {
            lappend ::_events $ev
        }}}
        set ::_events
    } -result {{-key theme -value dark}}

test setting-observe-initial-missing {observe fires with empty value for unset key} \
    {*}$common \
    -body {
        set ::_events {}
        tacky observe setting <Changed> -key blank {apply {{ev} {
            lappend ::_events $ev
        }}}
        set ::_events
    } -result {{-key blank -value {}}}

test setting-observe-subsequent {observe continues to fire on later set} \
    {*}$common \
    -body {
        tacky setting set -key theme -value dark
        set ::_events {}
        tacky observe setting <Changed> -key theme {apply {{ev} {
            lappend ::_events $ev
        }}}
        tacky setting set -key theme -value light
        set ::_events
    } -result {{-key theme -value dark} {-key theme -value light}}

test setting-observe-filter {observe -key filter ignores other keys} \
    {*}$common \
    -body {
        tacky setting set -key theme -value dark
        set ::_events {}
        tacky observe setting <Changed> -key theme {apply {{ev} {
            lappend ::_events $ev
        }}}
        tacky setting set -key lang -value en
        tacky setting set -key theme -value light
        set ::_events
    } -result {{-key theme -value dark} {-key theme -value light}}

test setting-observe-unlisten {unlisten by tag stops further dispatches} \
    {*}$common \
    -body {
        tacky setting set -key theme -value dark
        set ::_events {}
        tacky observe -tag mytag setting <Changed> -key theme {apply {{ev} {
            lappend ::_events $ev
        }}}
        tacky unlisten mytag
        tacky setting set -key theme -value light
        set ::_events
    } -result {{-key theme -value dark}}

# -- tls_ca_file: the user's trust anchor -------------------------------------

test setting-tls-ca-file-reaches-every-connection {a readable tls_ca_file is handed to every client's conn beside -tls-ca} \
    {*}$common \
    -body {
        set pem [makeFile "-----BEGIN CERTIFICATE-----\nAAECAwQF\n-----END CERTIFICATE-----\n" corp.pem]
        set before [dict exists [[info object namespace ::tacky]::backend connOptions] -tls-ca]
        tacky setting set -key tls_ca_file -value $pem
        set after [dict get [[info object namespace ::tacky]::backend connOptions] -tls-ca]
        removeFile corp.pem
        list $before $after
    } -result [list 0 [list [file join [temporaryDirectory] corp.pem]]]

test setting-tls-ca-file-that-is-gone-is-left-out {a tls_ca_file that no longer reads is logged and the system's roots stand alone} \
    {*}$common \
    -body {
        set warned {}
        jlog configure -logproc {apply {{msg} {lappend ::warned $msg}}}
        tacky setting set -key tls_ca_file -value /nonexistent/corp.pem
        set opts [[info object namespace ::tacky]::backend connOptions]
        jlog configure -logproc {apply {{msg} {}}}
        list [dict exists $opts -tls-ca] [expr {[llength $::warned] > 0}]
    } -result {0 1}

test setting-tls-ca-file-configures-transfer {the setting reaches the transfer object's -ca-file as it is set, and "" takes it back} \
    {*}$common \
    -body {
        set pem [makeFile "-----BEGIN CERTIFICATE-----\nAAECAwQF\n-----END CERTIFICATE-----\n" corp.pem]
        set backend [info object namespace ::tacky]::backend
        tacky setting set -key tls_ca_file -value $pem
        set set [$backend transfer cget -ca-file]
        tacky setting set -key tls_ca_file -value ""
        set cleared [$backend transfer cget -ca-file]
        removeFile corp.pem
        list [expr {$set eq $pem}] $cleared
    } -result {1 {}}

test setting-tls-ca-file-reaches-built-clients {a client built before the setting learns it, and a withdrawn file leaves its conn} \
    {*}$common \
    -body {
        set pem [makeFile "-----BEGIN CERTIFICATE-----\nAAECAwQF\n-----END CERTIFICATE-----\n" corp.pem]
        tacky account add -acc user@example.com
        set backend [info object namespace ::tacky]::backend
        set client [$backend client user@example.com]
        set before [$client cget -tls-ca]
        tacky setting set -key tls_ca_file -value $pem
        set after [$client cget -tls-ca]
        tacky setting set -key tls_ca_file -value ""
        set cleared [$client cget -tls-ca]
        removeFile corp.pem
        list $before [expr {$after eq [list $pem]}] $cleared
    } -result {{} 1 {}}

# -- happy_eyeballs and iap: how a session dials -----------------------------

test setting-happy-eyeballs-and-iap-reach-conn-options {the options every client is built with carry both: unset, happy eyeballs on (since 1.3.0) and iap off; happy_eyeballs 0 and iap 1 turn them round, and a value no bool is refused (since the schema types it)} \
    {*}$common \
    -body {
        set backend [info object namespace ::tacky]::backend
        set unset [$backend connOptions]
        tacky setting set -key happy_eyeballs -value 0
        tacky setting set -key iap -value 1
        set set [$backend connOptions]
        set refused [catch {tacky setting set -key happy_eyeballs -value junk}]
        set junk [$backend connOptions]
        list [dict getdef $unset -happy-eyeballs ""] [dict getdef $unset -iap ""] \
            [dict getdef $set -happy-eyeballs ""] [dict getdef $set -iap ""] \
            $refused [dict getdef $junk -happy-eyeballs ""]
    } -result {1 0 0 1 1 0}

test setting-happy-eyeballs-and-iap-build-into-the-conn {a client built after the settings are set dials by them: iap 1 and happy_eyeballs 0 hold its conn at -happy-eyeballs 0 -iap 1, the off path of happy eyeballs} \
    {*}$common \
    -body {
        tacky setting set -key happy_eyeballs -value 0
        tacky setting set -key iap -value 1
        tacky account add -acc user@example.com
        set backend [info object namespace ::tacky]::backend
        set client [$backend client user@example.com]
        list [$client conn cget -happy-eyeballs] [$client conn cget -iap]
    } -result {0 1}

test setting-happy-eyeballs-and-iap-reach-built-clients {a client built before either setting learns it: happy eyeballs on until happy_eyeballs is 0 and on again once unset (since 1.3.0), iap on at 1 and off again once unset} \
    {*}$common \
    -body {
        tacky account add -acc user@example.com
        set backend [info object namespace ::tacky]::backend
        set client [$backend client user@example.com]
        set before [list [$client conn cget -happy-eyeballs] [$client conn cget -iap]]
        tacky setting set -key happy_eyeballs -value 0
        tacky setting set -key iap -value 1
        set set [list [$client conn cget -happy-eyeballs] [$client conn cget -iap]]
        tacky setting set -key happy_eyeballs -value ""
        tacky setting set -key iap -value ""
        set unset [list [$client conn cget -happy-eyeballs] [$client conn cget -iap]]
        list $before $set $unset
    } -result {{1 0} {0 1} {1 0}}

# -- get_many --------------------------------------------------------------

test setting-get-many-answers-what-each-get-does {get_many maps each key asked to what get answers for it: set, unset, cleared, text beyond ASCII, a key asked twice} \
    {*}$common \
    -body {
        tacky setting set -key theme -value dark
        tacky setting set -key name -value "Jos\u00e9 \U0001F600"
        tacky setting set -key gone -value x
        tacky setting set -key gone -value ""
        set keys {theme name gone never theme}
        set many [tacky setting get_many -keys $keys]
        list $many [expr {$many eq [dict create {*}[concat {*}[lmap k $keys { list $k [tacky setting get -key $k] }]]]}] \
            [tacky setting get_many -keys {}]
    } -result [list [list theme dark name "Jos\u00e9 \U0001F600" gone {} never {}] 1 {}]

test setting-get-many-with-acc-reads-that-account {get_many -acc reads the account's own settings as get -acc does, and answers a -command once} \
    {*}$common \
    -body {
        tacky account add -acc a@example.com
        tacky setting set -acc a@example.com -key k -value v
        tacky setting set -key k -value installation
        set ::_cb {}
        tacky setting get_many -acc a@example.com -keys {k j} -command ::_test_cb
        list [tacky setting get_many -acc a@example.com -keys {k j}] [tacky setting get_many -keys {k}] $::_cb
    } -result {{k v j {}} {k installation} {{k v j {}}}}

# -- per account through the installation's module ------------------------

test setting-acc-scopes-to-the-account {-acc reads and writes that account's own settings, apart from the installation's and each other's} \
    {*}$common \
    -body {
        tacky account add -acc a@example.com
        tacky account add -acc b@example.com
        tacky setting set -acc a@example.com -key profile_answered -value 1
        list [tacky setting get -acc a@example.com -key profile_answered] \
             [tacky setting get -acc b@example.com -key profile_answered] \
             [tacky setting get -key profile_answered]
    } -result {1 {} {}}

test setting-acc-get-command-answers-once {a -command get with -acc calls back exactly once} \
    {*}$common \
    -body {
        tacky account add -acc a@example.com
        tacky setting set -acc a@example.com -key k -value v
        set ::_cb {}
        tacky setting get -acc a@example.com -key k -command ::_test_cb
        set ::_cb
    } -result {v}

test setting-acc-unknown-account-is-an-error {-acc naming no account refuses} \
    {*}$common \
    -body {
        catch {tacky setting get -acc nobody@example.com -key k} msg
        set msg
    } -result {Account does not exist: nobody@example.com}

# -- tacky_setting_memo ----------------------------------------------------
#
# Inside the window tacky_setting_get reads each installation setting once
# (chatlist get's rows ask per row); a write clears it, and it ends with
# the outermost script, error or not.

proc ::_memo_owner {sub args} {
    incr ::_memo_reads
    if {$::_memo_value eq "!"} { error unreadable }
    return $::_memo_value
}
proc ::_memo_client {sub args} { return ::_memo_owner }

test setting-memo-reads-once {inside tacky_setting_memo a setting is read once, with its default applied each time; outside every get reads} \
    -body {
        set ::_memo_reads 0
        set ::_memo_value ""
        set in [tacky_setting_memo {
            list [tacky_setting_get ::_memo_client k d1] [tacky_setting_get ::_memo_client k d2] \
                [tacky_setting_memo { tacky_setting_get ::_memo_client k d3 }]
        }]
        set inReads $::_memo_reads
        set ::_memo_value v
        set out [list [tacky_setting_get ::_memo_client k d1] [tacky_setting_get ::_memo_client k d1]]
        list $in $inReads $out $::_memo_reads
    } -result {{d1 d2 d3} 1 {v v} 3}

test setting-memo-unreadable {an unreadable setting gives the default inside the window too, read once} \
    -body {
        set ::_memo_reads 0
        set ::_memo_value !
        list [tacky_setting_memo {
            list [tacky_setting_get ::_memo_client k d] [tacky_setting_get ::_memo_client k e]
        }] $::_memo_reads
    } -result {{d e} 1}

test setting-memo-ends-on-error {an error in the window ends it: the next get reads again} \
    -body {
        set ::_memo_reads 0
        set ::_memo_value a
        catch {tacky_setting_memo { tacky_setting_get ::_memo_client k; error boom }}
        set ::_memo_value b
        list [tacky_setting_get ::_memo_client k] $::_memo_reads $::tacky_setting::MemoDepth
    } -result {b 2 0}

proc ::_memo_tacky_client {sub args} { return ::tacky }

test setting-memo-cleared-by-set {a setting written inside the window is read anew} \
    {*}$common \
    -body {
        tacky setting set -key memo_k -value one
        tacky_setting_memo {
            set a [tacky_setting_get ::_memo_tacky_client memo_k]
            tacky setting set -key memo_k -value two
            list $a [tacky_setting_get ::_memo_tacky_client memo_k]
        }
    } -result {one two}

# -- the auto-download policies' older `everyone` (since 1.2.2) --------------
#
# `everyone` was the permissive value before 1.2.2; it is `contacts` now
# (the user, 2026-11-08), and a store holding it is rewritten as it opens,
# the installation's settings and an account's alike, once.

test setting-autofetch-everyone-rewritten-at-open {a store holding everyone for attachment_autofetch or attachment_autofetch_stickers holds contacts once a setting instance opens it, logged once at inform; other keys and values are left alone} \
    -setup {
        set dir [file tempdir tacky-afmig]
        set s [tacky_store ::afmig_store -path [file join $dir a.aps]]
        set acc [$s account_id a@example.com]
        $s commit [list \
            [::tacky::core::storage::op_app_put setting attachment_autofetch [encoding convertto utf-8 everyone]] \
            [::tacky::core::storage::op_app_put setting attachment_autofetch_stickers [encoding convertto utf-8 never]] \
            [::tacky::core::storage::op_app_put setting theme [encoding convertto utf-8 everyone]] \
            [::tacky::core::storage::op_module_put $acc setting attachment_autofetch_stickers [encoding convertto utf-8 Everyone]]]
        set ::informed {}
        set ::afmig_saved [list [jlog cget -logproc] [jlog cget -defaultlevel]]
        jlog configure -defaultlevel info -logproc {apply {{msg} {
            if {[string match *rewritten* $msg]} { lappend ::informed $msg }
        }}}
    } -cleanup {
        jlog configure -logproc [lindex $::afmig_saved 0] -defaultlevel [lindex $::afmig_saved 1]
        foreach o {::afmig_i ::afmig_a ::afmig_i2 ::afmig_a2} { catch {$o destroy} }
        catch {$s destroy}
        file delete -force $dir
    } -body {
        tacky_setting ::afmig_i -store $s
        tacky_setting ::afmig_a -store $s -account $acc
        set first [llength $::informed]
        tacky_setting ::afmig_i2 -store $s
        tacky_setting ::afmig_a2 -store $s -account $acc
        list [afmig_i Get attachment_autofetch] [afmig_i Get attachment_autofetch_stickers] \
            [afmig_i Get theme] [afmig_a Get attachment_autofetch_stickers] \
            logged=$first again=[expr {[llength $::informed] - $first}]
    } -result {contacts never everyone contacts logged=2 again=0}

# -- a setting renamed ---------------------------------------------------------

test setting-olm-enabled-was-matrix-e2e-enabled {olm_enabled is what matrix_e2e_enabled was: a store's row of before is read under the new name, a write goes to that row, the older name is still taken by set, get, get_many and pull, and <Changed>, list and the owner's -onchange say the new one} \
    -setup {
        set dir [file tempdir tacky-olmname]
        set s [tacky_store ::olmn_store -path [file join $dir a.aps]]
        $s commit [list [::tacky::core::storage::op_app_put setting matrix_e2e_enabled [encoding convertto utf-8 0]]]
        set ::olmn {}
        proc ::olmn_owner {emit module event args} { lappend ::olmn [dict get $args -key] [dict get $args -value] }
        proc ::olmn_change {key value} { lappend ::olmn change $key }
    } -cleanup {
        foreach o {::olmn_i ::olmn_store} { catch {$o destroy} }
        rename ::olmn_owner {}; rename ::olmn_change {}; unset -nocomplain ::olmn
        file delete -force $dir
    } -body {
        tacky_setting ::olmn_i -store $s -owner ::olmn_owner -onchange ::olmn_change
        set row {{} { ::olmn_store app_get_bytes setting matrix_e2e_enabled }}
        set out [list [olmn_i Get olm_enabled] [olmn_i list]]
        olmn_i set -key olm_enabled -value 1
        lappend out [apply $row] [olmn_i Get olm_enabled]
        olmn_i set -key matrix_e2e_enabled -value 0
        lappend out [apply $row] [olmn_i get_many -keys {olm_enabled matrix_e2e_enabled}] [olmn_i list]
        olmn_i pull -event <Changed> -key matrix_e2e_enabled
        lappend out $::olmn [catch {olmn_i set -key matrix_e2e_enabled -value sometimes}]
    } -result {0 olm_enabled 1 1 0 {olm_enabled 0 matrix_e2e_enabled 0} olm_enabled {olm_enabled 1 change olm_enabled olm_enabled 0 change olm_enabled olm_enabled 0} 1}

# -- the schema's bounds (setting set, since 1.3.x) ----------------------------

test setting-check-bounds {set refuses a value outside the schema's type, bounds or values with a clear error and writes nothing; in-bounds values, a clear and an untyped key pass} \
    {*}$common \
    -body {
        set out {}
        foreach {key value} {
            offer_timeout 9 offer_timeout 601 offer_timeout abc happy_eyeballs yes
            link_previews sometimes
        } {
            set code [catch {tacky setting set -key $key -value $value} msg opts]
            lappend out $code [lrange [dict getdef $opts -errorcode {}] 0 2] [tacky setting get -key $key]
        }
        lappend out [catch {tacky setting set -key offer_timeout -value 601} msg] $msg
        tacky setting set -key offer_timeout -value 600
        tacky setting set -key happy_eyeballs -value 0
        tacky setting set -key link_previews -value always
        tacky setting set -key some_host_key -value whatever
        lappend out [tacky setting get_many -keys {offer_timeout happy_eyeballs link_previews some_host_key}]
        tacky setting set -key offer_timeout -value ""
        lappend out [tacky setting get -key offer_timeout]
    } -result {1 {TACKY SETTING INVALID} {} 1 {TACKY SETTING INVALID} {} 1 {TACKY SETTING INVALID} {} 1 {TACKY SETTING INVALID} {} 1 {TACKY SETTING INVALID} {} 1 {setting offer_timeout: "601" is not an integer from 10 to 600} {offer_timeout 600 happy_eyeballs 0 link_previews always some_host_key whatever} {}}

test setting-check-account {an account setting is held to the same bounds through set -acc} \
    -body {
        list [catch {tacky_setting_check retract_hint 2} msg] $msg \
            [catch {tacky_setting_check retract_hint 0}] \
            [catch {tacky_setting_check xml_console_backlog 100001} msg] $msg
    } -result {1 {setting retract_hint: "2" is not 0 or 1} 0 1 {setting xml_console_backlog: "100001" is not an integer from 0 to 100000}}

test setting-check-table {every typed setting's default passes its own check} \
    -body {
        set bad {}
        dict for {key spec} $::tacky::core::wire::settings {
            if {[catch {tacky_setting_check $key [dict get $spec default]} msg]} { lappend bad $msg }
        }
        list [expr {[dict size $::tacky::core::wire::settings] > 30}] $bad
    } -result {1 {}}

test setting-of-the-installation-reaches-the-modules-the-core-does-not-name \
    {an installation setting written is said on each account's bus (installation:<Setting>): otr, mtproto and matrix take their features out of our caps at 0 and put them back; a subscriber that fails stops none of them} \
    -constraints {otrBuilt mtprotoBuilt olmBuilt} {*}[tacky_env -mock conn -account user@test.example.com -extra-cleanup {
        foreach key {otr_enabled mtproto_enabled olm_enabled} { catch {tacky setting set -key $key -value ""} }
    }] -body {
        $::_client bus subscribe ::bad installation:<Setting> {apply {{args} { error "no" }}}
        set has {f { expr {$f in [dict get [$::_client caps own] features]} }}
        set out {}
        foreach {key feature} [list otr_enabled urn:xmpp:otr:0 mtproto_enabled $::tacky::xmpp::client::mtproto::NS \
                olm_enabled $::tacky::xmpp::client::matrix::NSM] {
            lappend out [apply $has $feature]
            foreach v {0 1} {
                tacky setting set -key $key -value $v
                lappend out [apply $has $feature]
            }
        }
        set out
    } -result {1 0 1 1 0 1 1 0 1}

