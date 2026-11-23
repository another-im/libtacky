# The group, account and call level features reserved in the wire API at
# 0.9.9-alpha6 and not implemented (reserved.tcl): XEP-0488 MUC token
# invites, XEP-0401 account invitations and XEP-0450 automatic trust
# management, all live since 1.2.0 (XEP-0012 last activity, once here, is
# asked since 1.1.5: test_content.tcl; XEP-0488: test_muc_token.tcl;
# XEP-0401: test_register_invite.tcl; XEP-0450: test_omemo_atm.tcl;
# XEP-0501 stories: test_stories.tcl; XEP-0503 spaces: test_spaces.tcl;
# XEP-0507 screen sharing: test_calls_category.tcl). Each
# method is on the wire and answers one error through the ordinary error
# path; none sends a stanza or advertises a disco feature.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@example.com

set stubs_env [tacky_env -mock conn -account $acc]

test stubs-a-failing-call-with-command-alone-reports-a-method-error \
    {without -onerror a refusal is the <MethodError> every failing request raises, naming the module and method (spaces, reserved here until 1.2.0, refusing a JID that names no space)} \
    {*}$stubs_env -body {
        set ev [wait_call_methoderror tacky spaces join -acc $acc -jid space@example.com]
        list [dict get $ev -module] [dict get $ev -method] [dict get $ev -message]
    } -result {spaces join {spaces: a space's JID is its service and node, SERVICE/NODE}}

test stubs-no-reserved-feature-is-advertised \
    {our caps carry none of the reserved features' namespaces, so no peer is told we do what we do not} \
    {*}$stubs_env -body {
        set vars [xsearch [$::_client caps BuildQueryNode] feature -gather @var]
        set reserved {
            urn:xmpp:emoji:0
            urn:xmpp:muc:token-invite:0 urn:xmpp:invite
            urn:xmpp:bookmarks-pinning:0 urn:xmpp:bookmarks-pinning:0+notify
            urn:xmpp:atm:1 urn:xmpp:tm:1
            urn:xmpp:pubsub-social-feed:1+notify
            urn:xmpp:spaces:0 urn:xmpp:spaces:0+notify
            urn:xmpp:jingle:apps:content-category:0 urn:xmpp:jingle:content-category:0
            jabber:iq:last
        }
        set hits [lmap v $vars {
            if {$v in $reserved
                || [regexp {token-invite|urn:xmpp:invite|pinning|atm|:tm:|social-feed:1\+notify|spaces|category|iq:last} $v]} {
                set v
            } else continue
        }]
        list [expr {[llength $vars] > 0}] $hits
    } -result {1 {}}

test stubs-the-reserved-modules-are-installed-on-every-account \
    {stickers, stories and spaces are modules of the account's client, as the schema's modules are} \
    {*}$stubs_env -body {
        lmap mod {stickers stories spaces} {
            expr {[info commands $::_client.$mod] ne ""}
        }
    } -result {1 1 1}

test stubs-a-contacts-last-seen-is-left-unset \
    {a stored contact's roster row carries no last_seen: the field is reserved, not filled} \
    {*}$stubs_env -body {
        [$::_client store] commit [list [::tacky::core::storage::op_roster_put \
            [$::_client account_id] bob@example.com -name Bob -subscription both \
            -ask "" -groups {} -approved 0]]
        lmap row [tacky roster get -acc $acc] { dict exists $row last_seen }
    } -result {0}
