# Tests for tacky_pubsub (XEP-0060 events, XEP-0163 own PEP service,
# XEP-0223 private publishing): how events reach node handlers, what our own
# bare JID's disco#info says, and publishing that keeps a node private.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set ps_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res -extra-setup {
    set ::ps_seen {}
    foreach n {test:a test:b} {
        c pubsub handler $n [list apply {{node stanza} {
            lappend ::ps_seen [list $node [xsearch $stanza -get @from] \
                [lmap e [xsearch $stanza event *] {
                    list [dict get $e tag] [xsearch $e item -gather @id]
                }]]
        }} $n]
    }
    c pubsub handler test:own -own-only {apply {{stanza} {
        lappend ::ps_seen [list test:own [xsearch $stanza -get @from]]
    }}}
}]

set NS_EVENT http://jabber.org/protocol/pubsub#event

# The disco#info pubsub.tcl asks of our own bare JID: the first one written
# (pubsub is the first module on <Ready>).
proc own_disco_iq {} {
    foreach iq [c.conn get_written] {
        if {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $iq -get @to] eq "user@test.example.com"} {
            return $iq
        }
    }
    return ""
}

proc own_disco_answer {pep features} {
    set iq [own_disco_iq]
    c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from user@test.example.com {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category account -type registered
            if {$pep} { j identity -category pubsub -type pep }
            foreach f $features { j feature -var $f }
        }
    }]
}

proc answer_last {type {script {}}} {
    set req [lindex [c.conn get_written] end]
    c.conn feed [j iq -type $type -id [xsearch $req -get @id] $script]
    update
}

proc precondition_error {} {
    return {
        j error -type cancel {
            j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
            j precondition-not-met -ns http://jabber.org/protocol/pubsub#errors
        }
    }
}

set PRIVATE {pubsub#persist_items true pubsub#max_items max pubsub#access_model whitelist}
# A server's own features as ejabberd, Prosody and Openfire since OF-3416
# name them: publish-options, and max_items "max" taken (config-node-max).
set OPTIONS_MAX {http://jabber.org/protocol/pubsub#publish-options
    http://jabber.org/protocol/pubsub#config-node-max}

# -- events -------------------------------------------------------------

test pubsub-event-with-items-for-two-nodes-reaches-each-handler-alone \
    {one <event/> carrying <items/> for two nodes hands each handler its own items only} \
    {*}$ps_common -body {
        c.conn feed [j message -from alice@example.com {
            j event -ns $::NS_EVENT {
                j items -node test:a { j item -id a1; j item -id a2 }
                j items -node test:b { j item -id b1 }
            }
        }]
        set ::ps_seen
    } -result {{test:a alice@example.com {{items {a1 a2}}}} {test:b alice@example.com {{items b1}}}}

test pubsub-two-event-elements-are-both-dispatched \
    {a message with two <event/> elements delivers both, not just the first} \
    {*}$ps_common -body {
        c.conn feed [j message -from alice@example.com {
            j event -ns $::NS_EVENT { j items -node test:a { j item -id a1 } }
            j event -ns $::NS_EVENT { j items -node test:a { j item -id a2 } }
        }]
        set ::ps_seen
    } -result {{test:a alice@example.com {{items a1}}} {test:a alice@example.com {{items a2}}}}

test pubsub-purge-and-delete-reach-the-node-handler \
    {<purge/> and <delete/> events are handed to the node's handler as event purge and event delete} \
    {*}$ps_common -body {
        c.conn feed [j message -from alice@example.com {
            j event -ns $::NS_EVENT { j purge -node test:a }
        }]
        c.conn feed [j message -from alice@example.com {
            j event -ns $::NS_EVENT { j delete -node test:b }
        }]
        c.conn feed [j message -from alice@example.com {
            j event -ns $::NS_EVENT { j configuration -node test:b }
        }]
        set ::ps_seen
    } -result {{test:a alice@example.com {{purge {}}}} {test:b alice@example.com {{delete {}}}} {test:b alice@example.com {{configuration {}}}}}

test pubsub-event-without-from-is-our-own \
    {an event with no from is our account's (RFC 6120), handed on with our bare JID, and passes -own-only} \
    {*}$ps_common -body {
        c.conn feed [j message {
            j event -ns $::NS_EVENT {
                j items -node test:a { j item -id a1 }
                j items -node test:own { j item -id o1 }
            }
        }]
        set ::ps_seen
    } -result {{test:a user@test.example.com {{items a1}}} {test:own user@test.example.com}}

test pubsub-own-only-event-from-another-jid-is-dropped \
    {an -own-only node's event from another bare JID reaches no handler, but the stanza is claimed} \
    {*}$ps_common -body {
        set claimed [c pubsub OnMessage [j message -from mallory@example.com {
            j event -ns $::NS_EVENT { j items -node test:own { j item -id o1 } }
        }]]
        list $claimed $::ps_seen
    } -result {1 {}}

# N1 (the audit of 2026-10-08): a handler that unregisters another node
# while its part is handled takes that node's filter with it; the later part
# is skipped, not read from a filter that is gone (which threw and lost the
# rest of the dispatch).
test pubsub-handler-gone-with-an-earlier-part-is-skipped \
    {a node unregistered by an earlier part's handler is skipped, and the dispatch ends normally} \
    {*}$ps_common -body {
        c pubsub handler test:a {apply {{stanza} {
            lappend ::ps_seen test:a
            c pubsub unhandler test:b
        }}}
        set r [catch {c pubsub OnMessage [j message -from alice@example.com {
            j event -ns $::NS_EVENT {
                j items -node test:a { j item -id a1 }
                j items -node test:b { j item -id b1 }
            }
        }]} claimed]
        list $r $claimed $::ps_seen
    } -result {0 1 test:a}

# A bounce of a notification our service sent (MongooseIM's, to a resource
# gone offline, comes from that full JID; a bare one would have filed our
# items as the contact's) is claimed and reaches no handler.
test pubsub-bounced-event-is-ignored \
    {an error-type message carrying an event, from a bare or a full JID, is claimed and reaches no handler} \
    {*}$ps_common -body {
        set claimed {}
        foreach from {alice@example.com alice@example.com/phone} {
            lappend claimed [c pubsub OnMessage [j message -from $from -type error {
                j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                j event -ns $::NS_EVENT { j items -node test:a { j item -id a1 } }
            }]]
        }
        list $claimed $::ps_seen
    } -result {{1 1} {}}

test pubsub-event-for-an-unhandled-node-is-not-claimed \
    {an event for a node nobody handles is left to the rest of the chain} \
    {*}$ps_common -body {
        c pubsub OnMessage [j message -from alice@example.com {
            j event -ns $::NS_EVENT { j items -node test:nobody { j item -id x } }
        }]
    } -result 0

# -- our own PEP service --------------------------------------------------

test pubsub-own-disco-reads-pep-identity-and-features \
    {<Ready> asks our bare JID's disco#info; a pubsub/pep identity and its features are what pep and ownFeature answer} \
    {*}$ps_common -body {
        set before [list [c pubsub pep] [c pubsub ownFeature \
            http://jabber.org/protocol/pubsub#publish-options]]
        own_disco_answer 1 $::OPTIONS_MAX
        list $before [c pubsub pep] \
            [c pubsub ownFeature http://jabber.org/protocol/pubsub#publish-options] \
            [c pubsub ownFeature urn:xmpp:pep-vcard-conversion:0]
    } -result {{unknown unknown} supported supported unsupported}

test pubsub-own-disco-without-pep-identity-is-unsupported \
    {an answer with no pubsub/pep identity says the server has no PEP} \
    {*}$ps_common -body {
        own_disco_answer 0 {}
        c pubsub pep
    } -result unsupported

test pubsub-publish-refused-without-pep \
    {once the server is known to have no PEP, a publish writes nothing and answers an error} \
    {*}$ps_common -body {
        own_disco_answer 0 {}
        c.conn clear
        set ::ans ""
        c pubsub publishItem test:a [j item -id x] {} {apply {{s} { set ::ans $s }}}
        update
        list [llength [c.conn get_written]] [xsearch $::ans -get @type] \
            [dict get [stanza_error $::ans] condition]
    } -result {0 error feature-not-implemented}

test pubsub-private-publish-refused-without-publish-options \
    {XEP-0223: a server with PEP but no publish-options stores no private data} \
    {*}$ps_common -body {
        own_disco_answer 1 {}
        c.conn clear
        set ::ans ""
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {apply {{s} { set ::ans $s }}}
        update
        list [llength [c.conn get_written]] [dict get [stanza_error $::ans] condition]
    } -result {0 feature-not-implemented}

# The publishes of the tests' nodes written so far: {node item} each.
proc answer_condition {} {
    if {$::ans eq ""} { return none }
    dict get [stanza_error $::ans] condition
}

proc publishes_written {} {
    set out {}
    foreach iq [c.conn get_written] {
        set n [xsearch $iq pubsub publish -get @node]
        if {[string match test:* $n]} { lappend out [list $n [xsearch $iq pubsub publish item -get @id]] }
    }
    return $out
}

test pubsub-private-publish-waits-for-publish-options-to-be-known \
    {XEP-0223: a private publish made before our own disco#info answered writes nothing until it says publish-options, then goes out once, in order} \
    {*}$ps_common -body {
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {}
        c pubsub publishPrivate test:b [j item -id y] $::PRIVATE {}
        update
        set before [publishes_written]
        own_disco_answer 1 $::OPTIONS_MAX
        update
        list $before [publishes_written]
    } -result {{} {{test:a x} {test:b y}}}

test pubsub-private-publish-waiting-is-refused-without-publish-options \
    {XEP-0223: a private publish waiting for our disco#info is refused, nothing written, when it names no publish-options} \
    {*}$ps_common -body {
        set ::ans ""
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {apply {{s} { set ::ans $s }}}
        own_disco_answer 1 {}
        update
        list [publishes_written] [answer_condition]
    } -result {{} feature-not-implemented}

test pubsub-private-publish-refused-while-publish-options-stays-unknown \
    {XEP-0223: when our disco#info fails with no answer to read (a timeout, an odd error) private data is not published that session: the publish waiting and a later one are refused, an open item still goes} \
    {*}$ps_common -body {
        set ::ans ""
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {apply {{s} { set ::ans $s }}}
        set iq [own_disco_iq]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from user@test.example.com {
            j error -type wait { j internal-server-error -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        set first [answer_condition]
        set ::ans ""
        c pubsub publishPrivate test:b [j item -id y] $::PRIVATE {apply {{s} { set ::ans $s }}}
        update
        set second [answer_condition]
        c pubsub publishItem test:b [j item -id open] {} {}
        list [c pubsub ownFeature http://jabber.org/protocol/pubsub#publish-options] $first $second [publishes_written]
    } -result {unknown feature-not-implemented feature-not-implemented {{test:b open}}}

# A resumed stream (XEP-0198) is the same session on the same server: what
# our disco#info said holds again, and a private publish made while the
# stream was down goes out at the resume. Until 1.4.0-rc3 only a fresh
# <Ready> asked, so after a resume every private publish waited a minute
# for an answer never asked for and was refused.
test pubsub-resumed-stream-keeps-own-features \
    {after a drop and a resume, publish-options is known again without a new disco#info, and a private publish made while down goes out once} \
    {*}$ps_common -body {
        own_disco_answer 1 $::OPTIONS_MAX
        c bus publish <Disconnect>
        set down [c pubsub ownFeature http://jabber.org/protocol/pubsub#publish-options]
        c.conn clear
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {}
        update
        set before [publishes_written]
        c bus publish <Resumed>
        update
        list $down $before \
            [c pubsub ownFeature http://jabber.org/protocol/pubsub#publish-options] \
            [c pubsub pep] [publishes_written]
    } -result {unknown {} supported supported {{test:a x}}}

test pubsub-resumed-before-own-disco-answered-asks-again \
    {a stream that dropped before our disco#info answered asks it again at the resume, and the private publish waiting goes out on the answer} \
    {*}$ps_common -body {
        c bus publish <Disconnect>
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {}
        c bus publish <Resumed>
        update
        set before [list [c pubsub ownFeature http://jabber.org/protocol/pubsub#publish-options] [publishes_written]]
        own_disco_answer 1 $::OPTIONS_MAX
        update
        list $before [c pubsub ownFeature http://jabber.org/protocol/pubsub#publish-options] [publishes_written]
    } -result {{unknown {}} supported {{test:a x}}}

test pubsub-fresh-ready-after-a-drop-forgets-what-the-old-session-knew \
    {a fresh <Ready> after a drop asks our disco#info anew; the old session's features are not carried over} \
    {*}$ps_common -body {
        own_disco_answer 1 $::OPTIONS_MAX
        c bus publish <Disconnect>
        c.conn clear
        c bus publish <Ready>
        c bus publish <Resumed>
        update
        list [c pubsub ownFeature http://jabber.org/protocol/pubsub#publish-options] [expr {[own_disco_iq] ne ""}]
    } -result {unknown 1}

test pubsub-private-publish-carries-its-options \
    {a private publish goes out with the publish-options form, FORM_TYPE first} \
    {*}$ps_common -body {
        own_disco_answer 1 $::OPTIONS_MAX
        c.conn clear
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {}
        set iq [lindex [c.conn get_written] end]
        list [xsearch $iq pubsub publish -get @node] [xsearch $iq pubsub publish item -get @id] \
            [xsearch $iq pubsub publish-options x field -gather @var] \
            [xsearch $iq pubsub publish-options x field @var pubsub#access_model value -get body]
    } -result {test:a x {FORM_TYPE pubsub#persist_items pubsub#max_items pubsub#access_model} whitelist}

# The node's form as a server answers `configure`: max_items as a list the
# server offers (no `max`), access_model at the default.
proc config_form_answer {} {
    answer_last result {
        j pubsub -ns http://jabber.org/protocol/pubsub#owner {
            j configure -node test:a {
                j x -ns jabber:x:data -type form {
                    j field -var FORM_TYPE -type hidden {
                        j value -body http://jabber.org/protocol/pubsub#node_config
                    }
                    j field -var pubsub#persist_items -type boolean { j value -body 0 }
                    j field -var pubsub#max_items -type list-single {
                        j value -body 10
                        j option { j value -body 10 }
                        j option { j value -body 250 }
                    }
                    j field -var pubsub#access_model -type list-single {
                        j value -body presence
                        j option { j value -body presence }
                        j option { j value -body whitelist }
                    }
                }
            }
        }
    }
}

test pubsub-private-precondition-configures-the-node-and-republishes \
    {precondition-not-met: the node is configured to whitelist with the largest max_items offered, and the item is published again with the options the node now has} \
    {*}$ps_common -body {
        own_disco_answer 1 $::OPTIONS_MAX
        set ::ans ""
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {apply {{s} { set ::ans $s }}}
        answer_last error [precondition_error]
        set get [lindex [c.conn get_written] end]
        config_form_answer
        set set_ [lindex [c.conn get_written] end]
        set form [xsearch $set_ pubsub configure x -get node]
        answer_last result
        set again [lindex [c.conn get_written] end]
        answer_last result
        list [xsearch $get -get @type] [xsearch $get pubsub configure -get @node] \
            [xsearch $set_ -get @type] \
            [xsearch $form field @var pubsub#access_model value -get body] \
            [xsearch $form field @var pubsub#max_items value -get body] \
            [xsearch $form field @var pubsub#persist_items value -get body] \
            [xsearch $again pubsub publish item -get @id] \
            [xsearch $again pubsub publish-options x field @var pubsub#max_items value -get body] \
            [xsearch $again pubsub publish-options x field @var pubsub#access_model value -get body] \
            [xsearch $::ans -get @type]
    } -result {get test:a set whitelist 250 1 x 250 whitelist result}

# MongooseIM (mod_pubsub_old) refuses publish-options on any node that
# exists, even one just configured to them: once the server has taken our
# configuration, the item goes out bare.
test pubsub-private-precondition-after-our-configuration-publishes-bare \
    {publish-options refused again after the server took our configuration: the item is published without options, and the caller hears that answer} \
    {*}$ps_common -body {
        own_disco_answer 1 $::OPTIONS_MAX
        set ::ans ""
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {apply {{s} { set ::ans $s }}}
        answer_last error [precondition_error]
        config_form_answer
        answer_last result
        answer_last error [precondition_error]
        set bare [lindex [c.conn get_written] end]
        answer_last result
        list [xsearch $bare pubsub publish item -get @id] \
            [llength [xsearch $bare pubsub publish-options]] [xsearch $::ans -get @type]
    } -result {x 0 result}

# #104: Openfire refused every XEP-0490 publish's options against the node
# it had configured a moment before, so every read configured the node
# again and every device got its configuration form. What the node took
# on this stream is what the next publish of it carries.
proc configures_written {} {
    llength [lmap st [c.conn get_written] {
        if {[xsearch $st pubsub -ns http://jabber.org/protocol/pubsub#owner configure] eq ""} continue
        set st
    }]
}

test pubsub-private-second-publish-goes-as-the-node-took-the-first \
    {a node configured on this stream whose publish then went with the options it now has: the next publish of it carries those options, and the node is not configured again} \
    {*}$ps_common -body {
        own_disco_answer 1 $::OPTIONS_MAX
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {}
        answer_last error [precondition_error]
        config_form_answer
        answer_last result
        answer_last result
        set before [configures_written]
        c pubsub publishPrivate test:a [j item -id y] $::PRIVATE {}
        set second [lindex [c.conn get_written] end]
        answer_last result
        list [expr {[configures_written] - $before}] [xsearch $second pubsub publish item -get @id] \
            [xsearch $second pubsub publish-options x field @var pubsub#max_items value -get body]
    } -result {0 y 250}

test pubsub-private-second-publish-goes-bare-where-the-first-had-to \
    {publish-options refused again after our configuration and the bare publish taken: the next publish of the node on this stream goes bare at once, the node not configured again} \
    {*}$ps_common -body {
        own_disco_answer 1 $::OPTIONS_MAX
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {}
        answer_last error [precondition_error]
        config_form_answer
        answer_last result
        answer_last error [precondition_error]
        answer_last result
        set before [configures_written]
        set ::ans ""
        c pubsub publishPrivate test:a [j item -id y] $::PRIVATE {apply {{s} { set ::ans $s }}}
        set second [lindex [c.conn get_written] end]
        answer_last result
        list [expr {[configures_written] - $before}] [xsearch $second pubsub publish item -get @id] \
            [llength [xsearch $second pubsub publish-options]] [xsearch $::ans -get @type]
    } -result {0 y 0 result}

test pubsub-private-a-fresh-stream-publishes-with-the-options-again \
    {what the node took is this stream's: after a fresh <Ready> the publish carries the asked options again} \
    {*}$ps_common -body {
        own_disco_answer 1 $::OPTIONS_MAX
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {}
        answer_last error [precondition_error]
        config_form_answer
        answer_last result
        answer_last error [precondition_error]
        answer_last result
        c bus publish <Disconnect>
        c.conn clear
        c bus publish <Ready>
        update
        own_disco_answer 1 $::OPTIONS_MAX
        c pubsub publishPrivate test:a [j item -id y] $::PRIVATE {}
        update
        set second ""
        foreach st [c.conn get_written] {
            if {![catch {xsearch $st pubsub publish item -get @id} id] && $id eq "y"} { set second $st }
        }
        list [xsearch $second pubsub publish item -get @id] \
            [xsearch $second pubsub publish-options x field @var pubsub#max_items value -get body]
    } -result {y max}

# MongooseIM (6.10, mod_pubsub_old) at times answers a fetch of a node's
# configuration with undefined-condition: the configuration is then
# submitted as our fields alone, which a service merges into the node's.
proc undefined_condition {} {
    return {
        j error -type wait {
            j undefined-condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
            j text -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }
    }
}

# Clear what was written, then answer $req (written before the clear).
proc clear_and_answer {type script} {
    set req [lindex [c.conn get_written] end]
    c.conn clear
    c.conn feed [uplevel 1 [list j iq -type $type -id [xsearch $req -get @id] $script]]
    update
}

proc field_values {x} {
    set out {}
    foreach f [xsearch $x field] {
        lappend out [xsearch $f -get @var] [xsearch $f value -get body]
    }
    return $out
}

test pubsub-private-precondition-never-publishes-bare \
    {a node the server will not configure stays unwritten: its own form refused, then our fields alone, the caller hears the refusal, and no publish without options goes out} \
    {*}$ps_common -body {
        own_disco_answer 1 $::OPTIONS_MAX
        set ::ans ""
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {apply {{s} { set ::ans $s }}}
        answer_last error [precondition_error]
        config_form_answer
        clear_and_answer error {
            j error -type cancel { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        set alone [lindex [c.conn get_written] end]
        clear_and_answer error {
            j error -type cancel { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        list [field_values [lindex [xsearch $alone pubsub configure x] 0]] \
            [llength [c.conn get_written]] [xsearch $::ans error precondition-not-met -get tag]
    } -result {{FORM_TYPE http://jabber.org/protocol/pubsub#node_config pubsub#persist_items true pubsub#max_items 250 pubsub#access_model whitelist} 0 precondition-not-met}

# Openfire 5.1 refuses its own node form sent back (an empty
# pubsub#collection it offers is looked up as a collection): the node is
# configured with our fields alone, and the item published again.
test pubsub-own-form-refused-submits-our-fields-alone \
    {the node's own form refused back: a form of our fields alone goes up, and once taken the item is published with the options} \
    {*}$ps_common -body {
        set ::ans ""
        c pubsub publishItem test:o [j item -id x] {pubsub#access_model open} {apply {{s} { set ::ans $s }}}
        answer_last error [precondition_error]
        answer_last result {
            j pubsub -ns http://jabber.org/protocol/pubsub#owner {
                j configure -node test:o {
                    j x -ns jabber:x:data -type form {
                        j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/pubsub#node_config }
                        j field -var pubsub#collection -type text-single
                        j field -var pubsub#access_model -type list-single { j value -body presence }
                    }
                }
            }
        }
        set full [lindex [xsearch [lindex [c.conn get_written] end] pubsub configure x] 0]
        answer_last error { j error -type modify { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas } }
        set alone [lindex [xsearch [lindex [c.conn get_written] end] pubsub configure x] 0]
        answer_last result
        set again [lindex [c.conn get_written] end]
        answer_last result
        list [expr {"pubsub#collection" in [field_values $full]}] [field_values $alone] \
            [xsearch $again pubsub publish-options x field @var pubsub#access_model value -get body] \
            [xsearch $::ans -get @type]
    } -result {1 {FORM_TYPE http://jabber.org/protocol/pubsub#node_config pubsub#access_model open} open result}

test pubsub-private-precondition-with-a-text-max-items-falls-back-to-a-number \
    {a server that refuses max_items=max in the configuration form is asked again with a number} \
    {*}$ps_common -body {
        own_disco_answer 1 $::OPTIONS_MAX
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {}
        answer_last error [precondition_error]
        answer_last result {
            j pubsub -ns http://jabber.org/protocol/pubsub#owner {
                j configure -node test:a {
                    j x -ns jabber:x:data -type form {
                        j field -var pubsub#max_items -type text-single { j value -body 10 }
                        j field -var pubsub#access_model -type list-single { j value -body presence }
                    }
                }
            }
        }
        set first [xsearch [lindex [c.conn get_written] end] pubsub configure x field @var pubsub#max_items value -get body]
        answer_last error {
            j error -type modify { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        set second [xsearch [lindex [c.conn get_written] end] pubsub configure x field @var pubsub#max_items value -get body]
        answer_last result
        set again [lindex [c.conn get_written] end]
        list $first $second \
            [xsearch $again pubsub publish-options x field @var pubsub#max_items value -get body]
    } -result {max 1000 1000}

test pubsub-private-form-fetch-refused-submits-our-fields-alone \
    {a refused configuration fetch: the node is configured with a form of our fields alone, whitelist among them, and after the server took it a publish refused again goes out bare} \
    {*}$ps_common -body {
        own_disco_answer 1 $::OPTIONS_MAX
        set ::ans ""
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {apply {{s} { set ::ans $s }}}
        answer_last error [precondition_error]
        answer_last error [undefined_condition]
        set set_ [lindex [c.conn get_written] end]
        answer_last result
        set again [lindex [c.conn get_written] end]
        answer_last error [precondition_error]
        set bare [lindex [c.conn get_written] end]
        answer_last result
        list [xsearch $set_ -get @type] \
            [field_values [lindex [xsearch $set_ pubsub configure x] 0]] \
            [llength [xsearch $again pubsub publish-options]] \
            [llength [xsearch $bare pubsub publish-options]] [xsearch $::ans -get @type]
    } -result {set {FORM_TYPE http://jabber.org/protocol/pubsub#node_config pubsub#persist_items true pubsub#max_items max pubsub#access_model whitelist} 1 0 result}

test pubsub-private-never-bare-when-the-fields-alone-are-refused \
    {the form of our fields alone refused (max_items max, then a number): nothing goes out bare, and the caller hears the first refusal} \
    {*}$ps_common -body {
        own_disco_answer 1 $::OPTIONS_MAX
        set ::ans ""
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {apply {{s} { set ::ans $s }}}
        answer_last error [precondition_error]
        answer_last error [undefined_condition]
        answer_last error { j error -type modify { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas } }
        set second [lindex [c.conn get_written] end]
        clear_and_answer error { j error -type modify { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas } }
        list [xsearch $second pubsub configure x field @var pubsub#max_items value -get body] \
            [llength [c.conn get_written]] [xsearch $::ans error precondition-not-met -get tag]
    } -result {1000 0 precondition-not-met}

test pubsub-private-form-without-access-model-submits-our-fields-alone \
    {a form that offers no access_model field is not trusted to make the node private: our fields alone go up, whitelist among them} \
    {*}$ps_common -body {
        own_disco_answer 1 $::OPTIONS_MAX
        c pubsub publishPrivate test:a [j item -id x] $::PRIVATE {}
        answer_last error [precondition_error]
        answer_last result {
            j pubsub -ns http://jabber.org/protocol/pubsub#owner {
                j configure -node test:a {
                    j x -ns jabber:x:data -type form {
                        j field -var pubsub#persist_items -type boolean { j value -body 0 }
                        j field -var pubsub#max_items -type text-single { j value -body 10 }
                    }
                }
            }
        }
        set x [lindex [xsearch [lindex [c.conn get_written] end] pubsub configure x] 0]
        list [xsearch $x -get @type] [dict get [field_values $x] pubsub#access_model]
    } -result {submit whitelist}

test pubsub-open-item-goes-out-bare-when-the-configuration-is-refused \
    {publishItem asking access_model open (OMEMO's keys): the node will not be configured, so the item goes out without options all the same} \
    {*}$ps_common -body {
        set ::ans ""
        c pubsub publishItem test:a [j item -id x] {pubsub#access_model open pubsub#max_items max} \
            {apply {{s} { set ::ans $s }}}
        answer_last error [precondition_error]
        answer_last error [undefined_condition]
        # Refused with max_items max, then with a number.
        answer_last error { j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas } }
        answer_last error { j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas } }
        set bare [lindex [c.conn get_written] end]
        answer_last result
        list [xsearch $bare pubsub publish item -get @id] \
            [llength [xsearch $bare pubsub publish-options]] [xsearch $::ans -get @type]
    } -result {x 0 result}

test pubsub-presence-item-never-bare-when-the-configuration-is-refused \
    {publishItem asking a narrower access model than open is not published bare to a node the server would not configure} \
    {*}$ps_common -body {
        set ::ans ""
        c pubsub publishItem test:a [j item -id x] {pubsub#access_model presence} \
            {apply {{s} { set ::ans $s }}}
        answer_last error [precondition_error]
        answer_last error [undefined_condition]
        clear_and_answer error { j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas } }
        list [llength [c.conn get_written]] [xsearch $::ans error precondition-not-met -get tag]
    } -result {0 precondition-not-met}

# Openfire before OF-3416 (the report of 2026-12-09, a bot on 5.2.0 Alpha):
# names no config-node-max and never answers a publish or configure asking
# max_items "max", so OMEMO 2's bundle was never stored.
proc max_items_written {} {
    set iq [lindex [c.conn get_written] end]
    xsearch $iq pubsub publish-options x field @var pubsub#max_items value -get body
}

test pubsub-max-items-max-only-to-a-server-naming-config-node-max \
    {publishItem and publishPrivate ask max_items "max" of a server naming config-node-max, the fallback number of one naming publish-options alone} \
    {*}$ps_common -body {
        own_disco_answer 1 {http://jabber.org/protocol/pubsub#publish-options}
        c.conn clear
        c pubsub publishItem test:a [j item -id x] {pubsub#access_model open pubsub#max_items max} {}
        set open [max_items_written]
        c pubsub publishPrivate test:b [j item -id y] $::PRIVATE {}
        set private [max_items_written]
        c pubsub publishItem test:a [j item -id z] {pubsub#access_model open pubsub#max_items 5} {}
        list $open $private [max_items_written]
    } -result {1000 1000 5}

test pubsub-max-items-max-kept-when-config-node-max-named \
    {a server naming config-node-max is asked "max"} \
    {*}$ps_common -body {
        own_disco_answer 1 $::OPTIONS_MAX
        c.conn clear
        c pubsub publishItem test:a [j item -id x] {pubsub#access_model open pubsub#max_items max} {}
        max_items_written
    } -result max

test pubsub-max-items-max-unanswered-before-disco-goes-again-with-a-number \
    {a publish with max_items "max" sent before our disco#info answered and never answered (a timeout) goes once more with the fallback number, whose answer the caller hears} \
    {*}$ps_common -body {
        set ::ans ""
        c pubsub publishItem test:a [j item -id x] {pubsub#access_model open pubsub#max_items max} \
            {apply {{s} { set ::ans $s }}}
        set first [max_items_written]
        answer_last error {
            j error -type wait {
                j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }
        set second [max_items_written]
        answer_last result
        list $first $second [xsearch $::ans -get @type]
    } -result {max 1000 result}

test pubsub-max-items-max-unanswered-on-a-server-naming-it-reaches-the-caller \
    {a timeout on a server that names config-node-max is the caller's, nothing sent again} \
    {*}$ps_common -body {
        own_disco_answer 1 $::OPTIONS_MAX
        set ::ans ""
        c pubsub publishItem test:a [j item -id x] {pubsub#access_model open pubsub#max_items max} \
            {apply {{s} { set ::ans $s }}}
        clear_and_answer error {
            j error -type wait {
                j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }
        list [llength [c.conn get_written]] [dict get [stanza_error $::ans] condition]
    } -result {0 remote-server-timeout}

test pubsub-item-other-refusal-reaches-the-caller \
    {publishItem refused otherwise than precondition-not-met by a service that may take publish-options: the caller hears it, nothing configured} \
    {*}$ps_common -body {
        set ::ans ""
        c pubsub publishItem test:a [j item -id x] {pubsub#access_model open} \
            {apply {{s} { set ::ans $s }}}
        clear_and_answer error { j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas } }
        list [llength [c.conn get_written]] [dict get [stanza_error $::ans] condition]
    } -result {0 forbidden}
