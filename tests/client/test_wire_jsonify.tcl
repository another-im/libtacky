# ::tacky::core::wire::jsonify_type (wire.tcl) beyond the shared
# ::tacky::core::wire::jsonify instance: a private converter built from its own
# tables serialises by them, and going
# away takes only itself -- the daemon's shared converter keeps working.
package require tcltest
namespace import ::tcltest::*
package require tacky::core::wire

set private {
    -setup {
        ::tacky::core::wire::jsonify_type create ::jx \
            -types {pt {x int y int visible bool}} \
            -schemas {geo/point pt geo/points {list pt}} \
            -argschemas {geo/put {blob base64}}
    }
    -cleanup {
        catch {::jx destroy}
    }
}

test jsonify-private-converter-uses-its-own-tables {a private converter types fields by its own named types and schemas} \
    {*}$private -body {
        list [::jx convert geo/point {x 3 y 4 visible 1}] \
            [::jx convert geo/points {{x 1 y 2 visible 0}}] \
            [::jx has_schema geo/point] [::tacky::core::wire::jsonify has_schema geo/point]
    } -result [list {{"x":3,"y":4,"visible":true}} {[{"x":1,"y":2,"visible":false}]} 1 0]

test jsonify-private-converter-decodes-its-own-args {decode_args follows the private argument schemas} \
    {*}$private -body {
        list [::jx decode_args geo/put [list blob [binary encode base64 abc] n 1]] \
            [catch {::jx decode_args geo/put {blob !!}} err] [string match {argument blob is not valid base64*} $err]
    } -result {{blob abc n 1} 1 1}

test jsonify-destroy-removes-only-that-converter {destroying a private converter removes its command and leaves the shared jsonify serving} \
    {*}$private -body {
        ::jx destroy
        list [info commands ::jx] [catch {::jx convert geo/point {}}] \
            [::tacky::core::wire::jsonify convert color/batch {Romeo #dd00af}]
    } -result {{} 1 {{"Romeo":"#dd00af"}}}

test jsonify-destroyed-name-can-be-reused {a converter's name is free again once it is destroyed} \
    {*}$private -body {
        ::jx destroy
        ::tacky::core::wire::jsonify_type create ::jx -schemas {n/one {dict {n int}}}
        ::jx convert n/one {n 7}
    } -result {{"n":7}}

# A scalar the schema types int, double or bool is null (false for bool) when
# it is not a finite number of that kind, never a throw that loses the whole
# frame nor a bare Inf/NaN that is not JSON.
test jsonify-scalars-that-are-not-finite-numbers-become-null \
    {int and double write null for Inf, NaN and text, and bool writes false for text} \
    -body {
        set j ::tacky::core::wire::jsonify
        list [lmap v {1e999 -1e999 NaN abc 7 1.9 ""} { $j to_json $v int }] \
             [lmap v {1e999 NaN abc 0.25 3 ""} { $j to_json $v double }] \
             [lmap v {maybe 1 no ""} { $j to_json $v bool }]
    } -result {{null null null null 7 1 null} {null null null 0.25 3.0 null} {false true false false}}

# message thread_id answers a dict; typed "string" in the schema it crossed
# as the text "thread o1 parent {}", so the web client read no thread from
# any message and refused to open one (the user, 2026-10-02: "threads always
# show that message does not have an id").
test jsonify-message-thread-id-is-an-object {thread_id's reply crosses as {thread, parent}, not as a string} \
    -body {
        # `string` is the default a callback result is converted with when
        # its method has no entry (install_emit's <Result>).
        list [::tacky::core::wire::jsonify convert message/thread_id {thread o1 parent {}} string] \
             [::tacky::core::wire::jsonify convert message/thread_id {thread {} parent {}} string]
    } -result {{{"thread":"o1","parent":""}} {{"thread":"","parent":""}}}

test jsonify-file-thumbnail-get {a kept thumbnail crosses as an object, its bytes base64} \
    -body {
        list [::tacky::core::wire::jsonify convert file/get_thumbnail {data "\x00\n" mime image/webp width 4 height 3} string] \
             [::tacky::core::wire::jsonify convert file/get_thumbnail {data {} mime {} width 0 height 0} string]
    } -result {{{"data":"AAo=","mime":"image/webp","width":4,"height":3}} {{"data":"","mime":"","width":0,"height":0}}}

test jsonify-mux-guests-and-a-meetings-link {a room's and a card's guests cross as booleans, a meeting's invite as an object with numbers (since 1.3.0-rc1)} \
    -body {
        set c ::tacky::core::wire::jsonify
        list [$c convert mux/room {jid r@m guests 1} string] [$c convert mux/preview {name N guests 0 expire 5} string] \
             [$c convert mux/create {room r@m channels {} invite {id {} token T uri xmpp:r@m expire 7 counter 0 uses 0 revoked 0}} string]
    } -result {{{"jid":"r@m","guests":true}} {{"name":"N","guests":false,"expire":5}} {{"room":"r@m","channels":[],"invite":{"id":"","token":"T","uri":"xmpp:r@m","expire":7,"counter":0,"uses":0,"revoked":false}}}}

test jsonify-mux-invites-uses-left-is-a-number {an invite's uses_left crosses as a number where the room counts uses, and is absent where it does not (since 1.3.0-rc1)} \
    -body {
        ::tacky::core::wire::jsonify convert mux/invites {{id a counter 0 uses 1 uses_left 0} {id b counter 0 uses 2}} string
    } -result {[{"id":"a","counter":0,"uses":1,"uses_left":0},{"id":"b","counter":0,"uses":2}]}

test jsonify-storage-lock-info-is-an-object {lock_info, which storage info delegates to, crosses as the same object} \
    -body {
        ::tacky::core::wire::jsonify convert storage/lock_info {status unlocked slots {} autolock 0 hardware {}} string
    } -result {{"status":"unlocked","slots":[],"autolock":0,"hardware":[]}}

test jsonify-events-without-a-reply-entry-are-typed \
    {AUDIT 2026-10-25 #25: the events whose schema types an argument other than a string cross typed: stickers <CreateProgress>, storage <MigrateProgress>, file <Sweep>, notify <MissedCall>, otr <State>, muc <Invite>, conn <AuthError>, calls <Active> and <Outgoing>, author <Changed>'s authors} -body {
    list [::tacky::core::wire::jsonify convert stickers/<CreateProgress> [dict create name p done 2 total 5]] \
        [::tacky::core::wire::jsonify convert storage/<MigrateProgress> [dict create done 1 total 3]] \
        [::tacky::core::wire::jsonify convert file/<Sweep> [dict create mode unseal done 2 total 4]] \
        [::tacky::core::wire::jsonify convert notify/<MissedCall> [dict create from a@b timestamp 7 video 0]] \
        [::tacky::core::wire::jsonify convert otr/<State> [dict create jid a@b fingerprint_changed 0]] \
        [::tacky::core::wire::jsonify convert muc/<Invite> [dict create room r@m request 1]] \
        [::tacky::core::wire::jsonify convert conn/<AuthError> [dict create relink 0]] \
        [::tacky::core::wire::jsonify convert calls/<Active> [dict create sid s since 9]] \
        [::tacky::core::wire::jsonify convert calls/<Outgoing> [dict create sid s video 1]] \
        [::tacky::core::wire::jsonify convert author/<Changed> [dict create chat c authors [dict create a@b 0]]]
} -result {{{"name":"p","done":2,"total":5}} {{"done":1,"total":3}} {{"mode":"unseal","done":2,"total":4}} {{"from":"a@b","timestamp":7,"video":false}} {{"jid":"a@b","fingerprint_changed":false}} {{"room":"r@m","request":true}} {{"relink":false}} {{"sid":"s","since":9}} {{"sid":"s","video":true}} {{"chat":"c","authors":{"a@b":"0"}}}}

# A message <New> as the store hands it, every kind of field in it (strings
# unlisted and listed, ints, bools, a double, a map of named dicts, lists of
# named dicts, tuples, nested named types, a value no schema names): the
# whole event written exactly so (ToJson, the proc the converter recurses
# through since 1.2.0-beta1, writes what the method did).
test jsonify-message-new-every-kind-of-field {a message <New> with every kind of field crosses as it always did} -body {
    set msg [dict create timestamp 1793595380794550 chat_jid romeo@example.local from_jid romeo@example.local \
        body "he \"quoted\"\n:)" raw_xml {<message id='x'><body>h</body></message>} is_outgoing 0 edited 1 \
        edited_ts 1793595380800000 retracted no reactions [dict create +1 [dict create reactors {a@b c@d} mine 1]] \
        styled [list [dict create runs [list [dict create styles {bold} marker 0]] blocks {} depth 1 fence false]] \
        content [dict create type text body hi duration_ms 1e999 video yes matches {3 4 9 2} lat 1.5 lon abc \
            attachments [list [dict create url https://x/y name f size 12 downloaded 1 extra z]] \
            poll [dict create options [list [dict create count 2 voters {a b}]] votes [dict create a {0 1}] closed 0]] \
        mentions [list [dict create begin 0 end 2 noping 0]] unknown_field {x y}]
    ::tacky::core::wire::jsonify convert message/<New> [dict create jid romeo@example.local message $msg]
} -result {{"jid":"romeo@example.local","message":{"timestamp":1793595380794550,"chat_jid":"romeo@example.local","from_jid":"romeo@example.local","body":"he \"quoted\"\n:)","raw_xml":"<message id='x'><body>h</body></message>","is_outgoing":false,"edited":true,"edited_ts":1793595380800000,"retracted":false,"reactions":{"+1":{"reactors":["a@b","c@d"],"mine":true}},"styled":[{"runs":[{"styles":["bold"],"marker":false}],"blocks":[],"depth":1,"fence":false}],"content":{"type":"text","body":"hi","duration_ms":null,"video":true,"matches":[{"offset":3,"length":4},{"offset":9,"length":2}],"lat":1.5,"lon":null,"attachments":[{"url":"https://x/y","name":"f","size":12,"downloaded":true,"extra":"z"}],"poll":{"options":[{"count":2,"voters":["a","b"]}],"votes":{"a":[0,1]},"closed":false}},"mentions":[{"begin":0,"end":2,"noping":false}],"unknown_field":"x y"}}}

test jsonify-tag-filter-pick-accounts {a tag filter's chat_accounts and exclude_accounts cross as objects of chat to a list of accounts (since 1.3.0)} \
    -body {
        ::tacky::core::wire::jsonify convert tags/set {id t00000001 name W builtin 0 filter {chat_accounts {a@x.example {me@x.example you@y.example}} chats {a@x.example b@x.example} exclude b@x.example exclude_accounts {b@x.example me@x.example}}} string
    } -result {{"id":"t00000001","name":"W","builtin":false,"filter":{"chat_accounts":{"a@x.example":["me@x.example","you@y.example"]},"chats":["a@x.example","b@x.example"],"exclude":["b@x.example"],"exclude_accounts":{"b@x.example":["me@x.example"]}}}}

test jsonify-tag-filter-workspace-lists {a workspace's lists cross as arrays, one word too; its symbol, colour and notify as strings (since 1.3.0-rc1)} \
    -body {
        ::tacky::core::wire::jsonify convert tags/set {id t00000001 name W builtin 0 filter {auto {account me@x.example} color teal domains corp.example notify mentions skip_accounts {a@x.example b@x.example} skip_domains {gw.example *.spam.example} skip_types bots symbol ♥ types {people groups}}} string
    } -result {{"id":"t00000001","name":"W","builtin":false,"filter":{"auto":"account me@x.example","color":"teal","domains":["corp.example"],"notify":"mentions","skip_accounts":["a@x.example","b@x.example"],"skip_domains":["gw.example","*.spam.example"],"skip_types":["bots"],"symbol":"♥","types":["people","groups"]}}}

test jsonify-tag-filter-room-categories {a workspace's category rules cross as an array of {acc, room, categories} objects, a single heading as a one-element array (since 1.3.0-rc4)} \
    -body {
        ::tacky::core::wire::jsonify convert workspaces/list [list [dict create id t1 name D builtin 0 filter {room_categories {{acc me@x.example room desk@m.example categories New} {acc me@x.example room b@m.example categories {New {In progress}}}}}]] string
    } -result {[{"id":"t1","name":"D","builtin":false,"filter":{"room_categories":[{"acc":"me@x.example","room":"desk@m.example","categories":["New"]},{"acc":"me@x.example","room":"b@m.example","categories":["New","In progress"]}]}}]}

test jsonify-tag-filter-workspace-pins {a workspace's pins cross as an array of {acc, jid} objects, and an emptied list as [] (an absent key is no list of its own; since 1.3.0-rc1)} \
    -body {
        list [::tacky::core::wire::jsonify convert workspaces/list [list [dict create id t1 name W builtin 0 filter {pins {{acc me@x.example jid {r@m.example/Big Nick}} {acc me@x.example jid a@y.example}}}]] string] \
            [::tacky::core::wire::jsonify convert workspaces/list [list [dict create id t2 name E builtin 0 filter {pins {}}]] string] \
            [::tacky::core::wire::jsonify convert workspaces/pin {{acc me@x.example jid a@y.example}} string]
    } -result {{[{"id":"t1","name":"W","builtin":false,"filter":{"pins":[{"acc":"me@x.example","jid":"r@m.example/Big Nick"},{"acc":"me@x.example","jid":"a@y.example"}]}}]} {[{"id":"t2","name":"E","builtin":false,"filter":{"pins":[]}}]} {[{"acc":"me@x.example","jid":"a@y.example"}]}}
