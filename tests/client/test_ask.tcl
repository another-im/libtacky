# What the core asks of the modules it does not name (tacky/xmpp/client/ask.tcl):
# how several answers become one, what silence means, and that an answer
# which fails never means "in the clear".
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

# An answerer of its own, to be destroyed in the middle.
if {[info commands ask_answerer] eq ""} {
    tacky::type ask_answerer {
        option -says 1
        method say {args} { return $options(-says) }
    }
}

set ask_bare {-setup { tacky_client_ask a } -cleanup { a destroy }}

test ask-nobody-enrolled \
    {with nobody enrolled a question has its row's answer, and a stanza passes as it came} \
    {*}$ask_bare -body {
        list [a of carries x] [a of mustSeal x] [a of modeKnown x] [a of opens x] [a of admits chat node] [a asked carries]
    } -result {{} 0 1 0 node 0}

test ask-the-rules \
    {first: the first owner saying yes, by its name, in the order of enrolment; any; all; pass: each is given what the one before left, and nothing ends it} \
    {*}$ask_bare -body {
        a answer carries one {apply {{chat} { expr {$chat eq "mine"} }}}
        a answer carries two {apply {{chat} { return 1 }}}
        a answer mustSeal one {apply {{chat} { return 0 }}}
        a answer mustSeal two {apply {{chat} { expr {$chat eq "sealed"} }}}
        a answer modeKnown one {apply {{chat} { return 1 }}}
        a answer modeKnown two {apply {{chat} { expr {$chat ne "pending"} }}}
        a answer admits one {apply {{chat node} { string cat $node 1 }}}
        a answer admits two {apply {{chat node} { if {$chat eq "shut"} return; string cat $node 2 }}}
        list [a of carries mine] [a of carries other] [a owners carries] \
            [a of mustSeal sealed] [a of mustSeal open] [a of modeKnown pending] [a of modeKnown said] \
            [a of admits chat n] [a of admits shut n]
    } -result {one two {one two} 1 0 0 1 n12 {}}

proc ask_log_capture {record} { lappend ::ask_log [dict get $record -text] }

test ask-a-failure-is-logged-once-by-its-words-and-a-few-a-pair \
    {an owner that fails is logged once for each thing it says, so a first failure does not hide another; the words may carry a JID or an id, so after a few different ones the pair is silent; another owner's are its own} \
    {*}$ask_bare -body {
        set ::ask_log {}
        set saved [list [jlog cget -logproc] [jlog cget -defaultlevel]]
        jlog configure -logproc ask_log_capture -defaultlevel debug
        a answer offersSecret bad {apply {{what} { error $what }}}
        a answer offersSecret worse {apply {{what} { error "worse: $what" }}}
        set answers [lmap what {one one two one three four five six two} { a of offersSecret $what }]
        jlog configure -logproc [lindex $saved 0] -defaultlevel [lindex $saved 1]
        list [lsort -unique $answers] \
            [lmap line [lsearch -all -inline $::ask_log {ask: bad did not answer offersSecret: *}] { lindex $line end }] \
            [llength [lsearch -all -inline $::ask_log {ask: worse did not answer offersSecret: *}]]
    } -result {0 {one two three four} 4}

test ask-a-value-and-a-list \
    {value: the first answer that is not empty, an owner saying nothing of what is not its own, one that fails passed over; join: every owner's list in turn, a failed one's left out} \
    {*}$ask_bare -body {
        a answer untrusted one {apply {{kind from fp} { if {$kind eq "pgp"} { return 1 } }}}
        a answer untrusted bad {apply {{args} { error "no store" }}}
        a answer untrusted two {apply {{kind from fp} { if {$kind eq "device"} { return 0 } }}}
        a answer roomServices one {apply {{} { list a.example b.example }}}
        a answer roomServices bad {apply {{} { error "no store" }}}
        a answer roomServices two {apply {{} { list c.example }}}
        list [a of untrusted pgp x y] [a of untrusted device x y] [a of untrusted other x y] [a of roomServices]
    } -result {1 0 {} {a.example b.example c.example}}

test ask-a-failure-of-the-store-is-known-as-one \
    {an owner that could not answer because the store failed: the error of the question is a failure of the store too, for whoever must raise on and not file; an owner's own fault is none} \
    {*}$ask_bare -body {
        lmap how {{error "disk I/O error"} {return -code error -errorcode {TACKY store COMMIT} "not saved"} {error "a fault"}} {
            a answer opened bad [list apply [list {ts node} $how]]
            catch {a of opened 1 node} err opts
            ::tacky_messagestore::StorageError $err $opts
        }
    } -result {1 1 0}

test ask-a-failing-store-is-no-answer-while-a-stanza-is-taken-in \
    {the questions asked of a stanza that has just come: an owner that could not answer because the store failed is no closed side and no "no", the question raises as the store's failure, for the server to deliver the stanza again; an owner's own fault is what the table says} \
    {*}$ask_bare -body {
        lmap q {opens admits secret takesArchived} {
            list $q {*}[lmap how {"disk I/O error" "a fault"} {
                a answer $q bad [list apply [list {args} [list error $how]]]
                set code [catch {a of $q x y} err opts]
                list $code [if {$code} {::tacky_messagestore::StorageError $err $opts} else {set err}]
            }]
        }
    } -result {{opens {1 1} {0 1}} {admits {1 1} {1 0}} {secret {1 1} {0 0}} {takesArchived {1 1} {0 0}}}

test ask-an-opening-that-fails-fails \
    {a stanza whose opener fails is not taken for opened, nor for nothing: the question fails, and its asker keeps the stanza as it came} \
    {*}$ask_bare -body {
        a answer opened bad {apply {{ts node} { error "no keys" }}}
        list [catch {a of opened 1 node} err opts] [lrange [dict get $opts -errorcode] 0 2]
    } -result {1 {ASK CLOSED opened}}

test ask-forget \
    {an owner that leaves answers no more, and a question with nobody left is not asked} \
    {*}$ask_bare -body {
        a answer mustSeal one {apply {{chat} { return 1 }}}
        a owns https://ns.another.im/x/0 one {apply {{node} { return took }}}
        set out [list [a of mustSeal x] [a asked mustSeal] [a element https://ns.another.im/x/0 n]]
        a forget one
        lappend out [a of mustSeal x] [a asked mustSeal] [a element https://ns.another.im/x/0 n]
    } -result {1 1 took 0 0 {}}

test ask-a-namespace-has-one-owner \
    {a second owner of a namespace is an error when it enrols} \
    {*}$ask_bare -body {
        a owns https://ns.another.im/x/0 one {list}
        list [catch {a owns https://ns.another.im/x/0 two {list}} err] $err
    } -result {1 {ask: https://ns.another.im/x/0 is one's, not two's}}

foreach {how cmd} {
    throws {apply {{args} { error "store is locked" }}}
    answers-nonsense {apply {{args} { return perhaps }}}
    is-gone {::ask_gone say}
} {
    test ask-an-answerer-that-$how-is-the-closed-side \
        "an answerer that $how: whether the chat must be sealed is an error for the asker to read, its mode is not known, the stanza is sealed, whether it is admitted is an error, and who carries the chat is an error, never nobody; the others' answers do not mend it" \
        {*}$ask_bare -body [string map [list @CMD@ [list $cmd]] {
            ask_answerer ::ask_gone
            ::ask_gone destroy
            foreach q {carries mustSeal modeKnown opens admits} {
                a answer $q good [expr {$q eq "admits" ? {apply {{chat node} { return $node }}}
                    : [list apply {{v args} { return $v }} [expr {$q eq "modeKnown"}]]}]
                a answer $q bad @CMD@
            }
            list [catch {a of carries x} err opts] [lrange [dict get $opts -errorcode] 0 2] \
                [catch {a of mustSeal x} err opts] [lrange [dict get $opts -errorcode] 0 2] \
                [a of modeKnown x] [a of opens x] \
                [catch {a of admits chat node} got opts] \
                [expr {[dict exists $opts -errorcode] ? [lrange [dict get $opts -errorcode] 0 2] : $got}]
        }] -result [list 1 {ASK CLOSED carries} 1 {ASK CLOSED mustSeal} 0 1 \
            {*}[expr {$how eq "answers-nonsense" ? {0 perhaps} : {1 {ASK CLOSED admits}}}]]
}

test ask-a-handle-for-a-url-a-connection-and-a-group-call \
    {fileSource, pcOf and groupWay answer the handle of the first owner that says the thing is its own, "" with nobody; an owner of a url or a connection that fails is passed over, a way of a group call that fails is an error and no other way is taken; each gives every owner's answer} \
    {*}$ask_bare -body {
        set out [list [a of fileSource mxc://x/y] [a of pcOf sid1] [a of groupWay room@x] [a each groupWay ""]]
        foreach q {fileSource pcOf groupWay} {
            a answer $q one [list apply {{q what} { expr {[string match *1* $what] ? "::one.$q" : ""} }} $q]
            a answer $q two [list apply {{q what} { return ::two.$q }} $q]
        }
        lappend out [a of fileSource u1] [a of fileSource u2] [a of pcOf s1] [a of pcOf s2] \
            [a of groupWay r1] [a of groupWay r2] [a each groupWay r2]
        foreach q {fileSource pcOf groupWay} { a answer $q one {apply {{what} { error "no store" }}} }
        lappend out [a of fileSource u1] [a of pcOf s1] [catch {a of groupWay r1} err opts] \
            [lrange [dict get $opts -errorcode] 0 2] [a each groupWay r1]
    } -result {{} {} {} {} ::one.fileSource ::two.fileSource ::one.pcOf ::two.pcOf ::one.groupWay ::two.groupWay {one {} two ::two.groupWay} ::two.fileSource ::two.pcOf 1 {ASK CLOSED groupWay} {two ::two.groupWay}}

# -- through the message module: nothing leaves in the clear ---------------

set ask_env [tacky_env -mock conn -account user@test.example.com -extra-setup {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    set ::c $::_client
    set ::acc user@test.example.com
    # A chat in the clear, and the account's archive read: a line goes at once.
    catch {$::c omemo set_enabled -jid peer@example.com -value 0}
    for {set n 0} {$n < 8} {incr n} {
        update
        set iq [tacky_account_query]
        if {$iq eq "" || [tacky_mam_answered $iq]} break
        tacky_mam_answer $iq {} true $::c
    }
    update
    $::c conn clear
}]
# The words that left in the clear.
proc ask_clear {} {
    lmap s [$::c conn get_written] {
        if {[dict get $s tag] ne "message" || [xsearch $s body -get body] eq ""} continue
        xsearch $s body -get body
    }
}

foreach {how cmd} {
    throws {apply {{args} { error "store is locked" }}}
    answers-nonsense {apply {{args} { return perhaps }}}
    is-gone {::ask_gone say}
} {
    test ask-who-carries-a-chat-$how-nothing-in-the-clear \
        "a module that carries chats its own way and $how when asked whether this chat is its own: the line is refused, and nothing of it is written" \
        {*}$ask_env -body [string map [list @CMD@ [list $cmd]] {
            ask_answerer ::ask_gone
            ::ask_gone destroy
            $c ask answer carries other @CMD@
            set out [list [catch {$c message send -chat peer@example.com -body "the secret"} err]]
            update
            lappend out [ask_clear]
        }] -cleanup "catch {\$c ask forget other}; [dict get $ask_env -cleanup]" -result {1 {}}

    test ask-whether-a-chat-must-be-sealed-$how-nothing-in-the-clear \
        "a module that $how when asked whether a chat takes anything in the clear: a room's chat takes nothing, and a line to it is not written in the clear, whatever becomes of it; a contact's chat goes as it would (test_omemo_muc omemo-muc-no-answer-is-no-permission-to-send-in-the-clear)" \
        {*}$ask_env -body [string map [list @CMD@ [list $cmd]] {
            ask_answerer ::ask_gone
            ::ask_gone destroy
            $c ask answer mustSeal other @CMD@
            set out [list [$c message MustEncrypt room@muc.example.com?join] [$c message MustEncrypt peer@example.com]]
            catch {$c message send -chat room@muc.example.com?join -body "the secret"}
            update
            lappend out [ask_clear]
        }] -cleanup "catch {\$c ask forget other}; [dict get $ask_env -cleanup]" -result {1 0 {}}
}

test ask-nobody-asked-a-line-goes \
    {with nobody enrolled for either, a line to a contact goes as ever} \
    {*}$ask_env -body {
        $c message send -chat peer@example.com -body "plain words"
        update
        ask_clear
    } -result {{plain words}}

test ask-a-send-no-archive-holds-is-not-looked-for \
    {a pending send written under an encryption whose module keeps its rows out of every archive sets no start for the walk; with nobody to say so, or an answerer that throws, it is looked for; the secret chats' own modules say it of their own name alone} \
    -constraints mtprotoBuilt {*}$ask_env -body {
        $c message messagestore store [list [dict create timestamp 5000000 chat_jid peer@example.com \
            from_jid user@test.example.com from_resource res body "veiled words" server_id "" \
            own_id v-1 origin_id v-1 raw_xml "<message/>" encryption veiled server_status pending]]
        set out [list [$c message walkstarts oldestPending]]
        $c ask answer offArchive other [list string equal veiled]
        lappend out [$c message walkstarts oldestPending]
        $c ask answer offArchive other {apply {{args} { error "store is locked" }}}
        lappend out [$c message walkstarts oldestPending]
        $c ask forget other
        lappend out [lmap enc {otr mtproto omemo ""} {
            expr {[$c has $enc] || $enc in {omemo ""} ? [$c ask of offArchive $enc] : "-"}
        }]
    } -cleanup "catch {\$c ask forget other}; [dict get $ask_env -cleanup]" -result {5000000 {} 5000000 {1 1 0 0}}

cleanupTests
