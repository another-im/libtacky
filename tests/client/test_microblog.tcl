# XEP-0277 Microblogging over XMPP, reserved in the wire API and not
# implemented (tacky/xmpp/modules/microblog.tcl, reserved.tcl). Every method of
# the microblog module is on the wire and answers one error through the
# ordinary error path, the schema and the dispatch table name the same
# methods, and nothing is sent, emitted or advertised: no peer may be told
# through urn:xmpp:microblog:0+notify that we read posts we do not.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@example.com
set mbSchemaFile [file join [file dirname [file dirname \
    [file dirname [file normalize [info script]]]]] schema tacky.schema.json]

# method {wire arguments besides acc}
set mbCalls {
    publish     {title {Hello, world} content {A longer text} categories xmpp}
    retract     {id post1}
    posts       {jid bob@example.com max 20 before post9}
    comments    {jid bob@example.com id post1 max 20}
    comment     {jid bob@example.com id post1 content Agreed}
    retract_comment {jid bob@example.com id post1 comment c1}
    subscribe   {jid news@example.com}
    unsubscribe {jid news@example.com}
}

proc mb_reserved {method} {
    set at [expr {$method eq "retract_comment" ? "1.1.6" : "0.9.9-alpha6"}]
    return "not implemented: microblog $method (XEP-0277; reserved in the API at $at)"
}

# The schema's microblog module, read as the generators read it.
proc mb_schema {} {
    set f [open $::mbSchemaFile]
    fconfigure $f -encoding utf-8
    set doc [::tacky::core::json::parse [read $f]]
    close $f
    dict get $doc modules microblog
}

# The JSON frame a host sends for a call, every value a string.
proc mb_frame {method acc wargs token} {
    set obj [list "\"acc\":\"$acc\""]
    foreach {k v} $wargs { lappend obj "\"$k\":\"$v\"" }
    return "\[\"microblog\",\"$method\",{[join $obj ,]},$token\]"
}

# What a stub left behind: the stanzas the account's connection wrote and the
# events emitted, other than the callback replies.
proc mb_traces {} {
    set events [lmap e $::_emitted {
        if {[lindex $e 0] eq "callback"} continue
        set e
    }]
    list [llength [$::_client.conn get_written]] $events
}

set mbEnv [tacky_env -mock conn -account $acc]
# With emit captured, a call's own reply (the front end's one-shot callback
# token, tacky.tcl _callback) is captured too, so mb_deliver hands those on as
# the front end would.
set mbCaptured [tacky_env -mock conn -capture-emit 1 -account $acc \
    -extra-setup {interp alias {} ::tacky::backend {} ::tacky} \
    -extra-cleanup {interp alias {} ::tacky::backend {}}]

proc mb_deliver {keep} {
    set ns [info object namespace ::tacky]
    foreach e $::_emitted {
        if {[lindex $e 0] ne "callback" || [dict get [lrange $e 2 end] -token] eq $keep} continue
        ${ns}::my _callback {*}[lrange $e 1 end]
    }
}

foreach {method wargs} $mbCalls {
    test microblog-$method-answers-the-reserved-error-on-the-onerror \
        "microblog $method raises \"not implemented\" naming XEP-0277, to the caller's -onerror" \
        {*}$mbEnv -body {
            set opts [list -acc $acc]
            foreach {k v} $wargs { lappend opts -$k $v }
            wait_call_error tacky microblog $method {*}$opts
        } -result [mb_reserved $method]

    test microblog-$method-answers-the-reserved-error-on-the-frames-token \
        "a frame calling microblog $method gets the reserved error on its token, and nothing is sent or emitted" \
        {*}$mbCaptured -body {
            set before [mb_traces]
            ::tacky::core::wire::dispatch [mb_frame $method $acc $wargs 77]
            mb_deliver 77
            set reply [lsearch -inline -exact -index 3 $::_emitted 77]
            list [lrange $reply 1 end] [expr {[mb_traces] eq $before}]
        } -result [list [list <Error> -token 77 -result [mb_reserved $method]] 1]
}

test microblog-a-call-with-command-alone-reports-a-method-error \
    {without -onerror the reserved error is the <MethodError> every failing request raises, naming the module and method} \
    {*}$mbEnv -body {
        set ev [wait_call_methoderror tacky microblog posts -acc $acc]
        list [dict get $ev -module] [dict get $ev -method] [dict get $ev -message]
    } -result [list microblog posts [mb_reserved posts]]

test microblog-the-schema-the-dispatch-and-the-module-name-the-same-methods \
    {the schema's methods are the pairs the wire admits and the module's own public verbs (its capitalised hooks are private), and the suite calls every one} \
    {*}$mbEnv -body {
        set schema [lsort [dict keys [dict get [mb_schema] methods]]]
        set wire [lsort [dict get $::tacky::core::wire::methods microblog]]
        set own [lsort [lmap m [$::_client.microblog info methods] {
            if {$m in {cget configure configurelist destroy info}
                || [string is upper [string index $m 0]]} continue
            set m
        }]]
        set called [lsort [dict keys $::mbCalls]]
        list [expr {$schema eq $wire}] [expr {$schema eq $own}] \
            [expr {$schema eq $called}] $schema
    } -result {1 1 1 {comment comments posts publish retract retract_comment subscribe unsubscribe}}

test microblog-the-schemas-events-are-reserved \
    {Post, Retracted and Comment are in the schema marked dead: a host may subscribe, nothing emits them} \
    -body {
        set events [dict get [mb_schema] events]
        lmap name [lsort [dict keys $events]] {
            list $name [dict get $events $name dead]
        }
    } -result {{Comment true} {Post true} {Retracted true}}

test microblog-list-replies-and-post-events-are-typed-on-the-wire \
    {posts and comments answer list<MicroblogPost> and <Post>/<Comment> carry one, so tacky::core::wire types them rather than sending a Tcl dict as text} \
    -body {
        lmap key {microblog/posts microblog/comments microblog/<Post> microblog/<Comment>} {
            ::tacky::core::wire::jsonify has_schema $key
        }
    } -result {1 1 1 1}

test microblog-no-microblog-feature-is-advertised \
    {our caps name neither the node nor its +notify, so no contact pushes us posts we would drop} \
    {*}$mbEnv -body {
        set vars [xsearch [$::_client caps BuildQueryNode] feature -gather @var]
        set hits [lmap v $vars {
            if {[string match *microblog* $v]} { set v } else continue
        }]
        list [expr {[llength $vars] > 0}] $hits
    } -result {1 {}}

test microblog-the-module-is-installed-on-every-account \
    {microblog is a module of the account's client, as the schema's account-scoped modules are} \
    {*}$mbEnv -body {
        list [expr {[info commands $::_client.microblog] ne ""}] \
            [dict get [mb_schema] scope]
    } -result {1 account}
