# Every request the Swift client sends gets a reply.
#
# The twin of test_qt_surface.tcl for the Swift client (TACKY-MIGRATION.md
# 8.5): a request carries a token and `TackyBackend` waits for that token
# (with a timeout that only names the frame), so a method that returns
# without calling back leaves a screen spinning. Every request the app makes
# (ios_surface.tcl, re-derived from the Swift by tools/ios-surface.py) is
# dispatched here through the JSON dispatcher against a taco with no
# connection, and must come back as a result or an error. Notifies are
# checked for existing.

package require tcltest
namespace import ::tcltest::*
package require json
package require taco
package require tackywire
package require tacky::iossurface

# ---------------------------------------------------------------------------
# The environment. Not tacky_env: that installs libtacky's `tacky` front end,
# and what is under test here is the JSON dispatcher that the Qt client's
# transport drives, which needs tackywire's `tacky` instead.
# ---------------------------------------------------------------------------

set ::isAcc  alice@example.com
set ::isPeer bob@example.com
set ::isRoom room@conference.example.com

# Every frame the backend produced, newest last.
set ::isFrames {}
proc isSink {json} { lappend ::isFrames $json }

proc isSetup {} {
    set ::isDir [file join [temporaryDirectory] ios-surface-[pid]]
    file delete -force $::isDir
    file mkdir $::isDir
    # Install the emit sink before taco exists: the constructor emits for
    # accounts it already knows about.
    ::tacky::wire::install_emit isSink
    taco_type create ::taco -media-backend remote -transient 1 \
        -config-dir $::isDir -data-dir $::isDir -cache-dir $::isDir
    # Added but deliberately not enabled. The modules a request routes to are
    # built the moment an account is named, and none of them needs a stream to
    # owe the caller an answer -- which is the point: "not connected" is the
    # state every one of these has to answer in, and the one the client is in
    # while it waits for the first connection.
    taco account add -acc $::isAcc -password secret
    # An offline request waits out `iq -offline-timeout` before it answers,
    # which is two minutes by design (one worst-case reconnect) and would make
    # this suite take half an hour. Shorten it to something the event loop can
    # get through; what is under test is that the answer comes at all.
    [taco client $::isAcc] iq configure -offline-timeout 300
}

proc isCleanup {} {
    catch {taco destroy}
    catch {rename ::tacky {}}
    catch {namespace delete ::tacky::wire::out}
    catch {file delete -force $::isDir}
    set ::isFrames {}
}

# ---------------------------------------------------------------------------
# What the client sends with each request. Keys are the client's own, read off
# the call sites; values are whatever is well-formed, since no method here is
# expected to succeed. `avatar/publish` must carry real base64: the argument
# schema decodes it before taco sees it.
# ---------------------------------------------------------------------------
proc isArgs {module method} {
    set A $::isAcc
    set P $::isPeer
    set R $::isRoom
    switch -- $module/$method {
        account/add_from_uri        { return {uri xmpp:someone@example.com?register} }
        account/certificates        { return [list acc $A] }
        account/change_password     { return [list acc $A password newsecret] }
        account/ignore_certificate_errors { return [list acc $A host example.com] }
        account/trust_certificate   { return [list acc $A host example.com sha256 [string repeat AB 32]] }
        account/untrust_certificate { return [list acc $A host example.com] }
        account/exists              { return [list acc $A] }
        account/get                 { return [list acc $A] }
        account/invalidate_fast_token { return [list acc $A] }
        account/link_device         { return [list acc $A timeout 500] }
        account/list                { return [list enabled 1] }
        account/oauth_begin         { return {acc carol@127.0.0.1 client_name Tacky} }
        account/oauth_finish        { return [list acc $A code c0de state st4te] }
        account/unregister          { return [list acc $A] }
        adhoc/execute               { return [list acc $A jid sip.example.com node register] }
        adhoc/list                  { return [list acc $A jid sip.example.com] }
        author/get                  { return [list acc $A chat $P] }
        avatar/data                 { return [list acc $A hash 0123456789abcdef] }
        avatar/disable              { return [list acc $A] }
        avatar/publish              { return [list acc $A type image/png \
                                                   width 16 height 16 \
                                                   data [binary encode base64 "not a png"]] }
        blocking/block              { return [list acc $A jid $P] }
        blocking/list               { return [list acc $A] }
        blocking/report             { return [list acc $A jid spam@example.com reason spam text hi] }
        blocking/supported          { return [list acc $A] }
        blocking/unblock            { return [list acc $A jid $P] }
        blocking/unblock_all        { return [list acc $A] }
        bookmarks/pin               { return [list acc $A jid $R pinned 1] }
        calls/hide                  { return [list acc $A chat $P timestamp 1] }
        calls/history               { return [list acc $A limit 50] }
        calls/list                  { return [list acc $A] }
        calls/set_hold              { return [list acc $A sid nosuchcall on 1] }
        calls/set_mute              { return [list acc $A sid nosuchcall on 1 media audio] }
        calls/set_screen_share      { return [list acc $A sid nosuchcall enabled 1] }
        calls/start                 { return [list acc $A to $P video 0] }
        caps/server_features        { return [list acc $A] }
        caps/server_identities      { return [list acc $A] }
        caps/software_version       { return [list acc $A to example.com] }
        captcha/answer              { return [list acc $A id nosuchchallenge values {ocr abc}] }
        chatlist/get                { return [list acc $A] }
        chats/drafts                { return [list acc $A] }
        chats/pin_message           { return [list acc $A jid $P timestamp 1] }
        chats/pinned_messages       { return [list acc $A jid $P] }
        chats/unpin_message         { return [list acc $A jid $P timestamp 1] }
        clients/list                { return [list acc $A] }
        clients/revoke              { return [list acc $A id nosuchclient] }
        ephemeral/get_timer         { return [list acc $A jid $P] }
        ephemeral/set_timer         { return [list acc $A jid $P seconds 86400] }
        gateway/prompt              { return [list acc $A jid sms.example.com] }
        gateway/translate           { return [list acc $A jid sms.example.com address +15550100] }
        http/download               { return {id d1 url http://127.0.0.1:1/x} }
        http/request                { return {method GET url http://127.0.0.1:1/x} }
        http/upload                 { return [list id u1 url http://127.0.0.1:1/x data [binary encode base64 abc]] }
        jinglefile/proxies          { return [list acc $A] }
        jinglefile/proxy            { return [list acc $A] }
        jinglefile/set_proxy        { return [list acc $A jid proxy.test.example.com] }
        jinglefile/set_transports   { return [list acc $A transports {datachannel socks5 ibb}] }
        jinglefile/transports       { return [list acc $A] }
        log/get_file                 { return {} }
        media/backend               { return {} }
        message/clear_history       { return [list acc $A chat $P] }
        message/goto                { return [list acc $A chat $P limit 50 \
                                                   tag $P/goto date 1 source local] }
        message/goto_reply          { return [list acc $A chat $P limit 50 \
                                                   tag $P/goto reply_id abc reply_to 1] }
        message/history             { return [list acc $A chat $P limit 50 tag $P/init] }
        message/media               { return [list acc $A chat $P kind media limit 60] }
        message/media_counts        { return [list acc $A chat $P] }
        message/react               { return [list acc $A chat $P timestamp 1 emoji \U0001F44D] }
        message/raw_xml              { return [list acc $A chat $P timestamp 1] }
        message/search              { return [list acc $A chat $P query hello limit 30 \
                                                   tag search source local] }
        message/send_contact        { return [list acc $A jid $P contact_jid carol@example.com name Carol] }
        message/send_location       { return [list acc $A jid $P lat 52.52 lon 13.40 accuracy 20 text Berlin] }
        message/upload_slot         { return [list acc $A chat $P name a.png size 10 mime image/png] }
        microblog/comment           { return [list acc $A jid $P id post1 content Agreed] }
        microblog/comments          { return [list acc $A jid $P id post1 max 20] }
        microblog/posts             { return [list acc $A jid $P max 20] }
        microblog/publish           { return [list acc $A title {Hello, world}] }
        microblog/retract           { return [list acc $A id post1] }
        microblog/subscribe         { return [list acc $A jid $P] }
        microblog/unsubscribe       { return [list acc $A jid $P] }
        muc/create_invite_link      { return [list acc $A jid $R expires 3600 reusable 1] }
        muc/join_by_link            { return [list acc $A uri "xmpp:$R?join;token=t0k" nick me] }
        muc/revoke_invite_link      { return [list acc $A jid $R token t0k] }
        mucsub/subscribe            { return [list acc $A jid $R nick Alice] }
        mucsub/subscribe_user       { return [list acc $A jid $R user_jid $P nick Bob] }
        mucsub/subscribed           { return [list acc $A jid $R] }
        mucsub/subscribers          { return [list acc $A jid $R] }
        mucsub/subscriptions        { return [list acc $A] }
        mucsub/supported            { return [list acc $A jid $R] }
        mucsub/unsubscribe          { return [list acc $A jid $R] }
        mucsub/unsubscribe_user     { return [list acc $A jid $R user_jid $P] }
        nick/get                    { return [list acc $A jid $P] }
        nick/publish                { return [list acc $A nick Alice] }
        nick/set                    { return [list acc $A nick Alice] }
        omemo/auto_trust            { return [list acc $A] }
        omemo/blind_trust           { return [list acc $A] }
        omemo/device_id             { return [list acc $A] }
        omemo/device_label          { return [list acc $A jid $A device 1] }
        omemo/is_enabled            { return [list acc $A jid $P] }
        omemo/mode                  { return [list acc $A jid $P] }
        omemo/own_fingerprint       { return [list acc $A] }
        omemo/reset_sessions        { return [list acc $A jid $P] }
        omemo/set_auto_trust        { return [list acc $A enabled 1] }
        omemo/set_mode              { return [list acc $A jid $P mode auto] }
        omemo/trust_list            { return [list acc $A jid $P] }
        otr/end                     { return [list acc $A jid $P/phone] }
        otr/fingerprint             { return [list acc $A] }
        otr/forget                  { return [list acc $A jid $P/phone] }
        otr/resources               { return [list acc $A jid $P] }
        otr/smp_abort               { return [list acc $A jid $P/phone] }
        otr/smp_answer              { return [list acc $A jid $P/phone secret s3cret] }
        otr/smp_start               { return [list acc $A jid $P/phone secret s3cret question {Our first city?}] }
        otr/start                   { return [list acc $A jid $P/phone] }
        otr/state                   { return [list acc $A jid $P/phone] }
        otr/verify                  { return [list acc $A jid $P/phone value 1] }
        payment/dismiss             { return [list acc $A session inv1] }
        payment/get_invoice         { return [list acc $A jid $P service chat target $P] }
        payment/invoices            { return [list acc $A] }
        payment/pay                 { return [list acc $A session inv1 proof_type lightning-preimage proof abc] }
        polls/close                 { return [list acc $A jid $P id p1] }
        polls/send                  { return [list acc $A jid $P question Lunch? options {pizza sushi} multiple 0] }
        polls/vote                  { return [list acc $A jid $P id p1 choices 1] }
        presence/get                { return [list acc $A jid $P] }
        presence/is_online          { return [list acc $A jid $P] }
        presence/own                { return [list acc $A] }
        presence/resources          { return [list acc $A jid $P] }
        presence/set                { return [list acc $A show available status "at work"] }
        push/supported              { return [list acc $A] }
        register/form               { return {token 1} }
        register/invite             { return [list acc $A] }
        register/media              { return {token 1 var url} }
        roster/accept_invite        { return [list acc $A uri "xmpp:someone@example.com?roster;preauth=abc"] }
        roster/preapprove           { return [list acc $A jid $P] }
        roster/get                  { return [list acc $A] }
        roster/invite               { return [list acc $A] }
        roster/last_activity        { return [list acc $A jid $P] }
        search/form                 { return [list acc $A service vjud.example.com] }
        search/services             { return [list acc $A] }
        search/submit               { return [list acc $A service vjud.example.com \
                                                   form {type submit fields {}} values {}] }
        setting/certificates        { return {} }
        setting/get                 { return {key sso_broker_url} }
        setting/ignore_certificate_errors { return {host sso.example.com} }
        setting/trust_certificate   { return [list host sso.example.com sha256 [string repeat AB 32]] }
        setting/untrust_certificate { return {host sso.example.com} }
        spaces/create               { return [list acc $A name Friends] }
        spaces/join                 { return [list acc $A jid space@example.com] }
        spaces/leave                { return [list acc $A jid space@example.com] }
        spaces/list                 { return [list acc $A] }
        stickers/import_pack        { return [list acc $A uri "xmpp:pubsub.example.com?;node=stickers"] }
        stickers/packs              { return [list acc $A] }
        stickers/remove_pack        { return [list acc $A id pack1] }
        stickers/send               { return [list acc $A jid $P pack_id pack1 sticker_id s1] }
        storage/cancel_pending      { return {} }
        storage/clear_device_key    { return {} }
        storage/clear_pin           { return {} }
        storage/decrypt             { return {} }
        storage/destroy             { return {} }
        storage/encrypt             { return {pin 123456} }
        storage/export              { return [list path $::isDir/export.aimbak passphrase hunter2 format sealed] }
        storage/import              { return [list path $::isDir/export.aimbak passphrase hunter2] }
        storage/inspect_backup      { return [list path $::isDir/export.aimbak] }
        storage/lock                { return {} }
        storage/info                { return {} }
        storage/request_decrypt     { return {} }
        storage/request_encrypt     { return {} }
        storage/set_autolock        { return {seconds 0} }
        storage/set_device_key      { return [list key [binary encode base64 [string repeat k 32]]] }
        storage/set_pin             { return [list pin 123456 deviceKey [binary encode base64 [string repeat k 32]]] }
        storage/status              { return {} }
        storage/unlock              { return [list pin 123456 deviceKey [binary encode base64 [string repeat k 32]]] }
        stories/delete              { return [list acc $A id s1] }
        stories/list                { return [list acc $A jid $P] }
        stories/mark_viewed         { return [list acc $A jid $P id s1] }
        stories/publish             { return [list acc $A path $::isDir/story.jpg caption hi expires 60] }
        vcard/clear_name            { return [list acc $A] }
        vcard/fetch                 { return [list acc $A jid $P] }
        vcard/get                   { return [list acc $A] }
        vcard/set_name              { return [list acc $A fn "Alice A" given Alice family A nickname Alice] }
        webxdc/send_app             { return [list acc $A jid $P path $::isDir/app.xdc] }
        webxdc/send_update          { return [list acc $A jid $P app_id m1 payload {{"a":1}}] }
        webxdc/updates              { return [list acc $A jid $P app_id m1 since 0] }
        # What the Swift client calls since 2026-10-05 (every call the web
        # client makes; the schema's hosts lists followed the sources).
        account/server_info         { return [list acc $A] }
        account/xml_console         { return [list acc $A enabled 1] }
        audio/engine                { return {} }
        audio/enumerate_devices     { return {} }
        audio/get_preferred_device  { return {kind capture} }
        audio/get_volume            { return {kind capture} }
        bookmarks/get               { return [list acc $A] }
        caps/time                   { return [list acc $A to $P] }
        color/batch                 { return [list jids [list $P] nicks {Bob} texts {Bob} lightness 0.5 saturation 0.5] }
        color/of                    { return {text Bob lightness 0.5 saturation 0.5} }
        file/describe               { return [list acc $A path $::isDir/f.bin url https://example.com/f.bin] }
        file/get_thumbnail          { return [list acc $A path $::isDir/f.bin url https://example.com/f.bin] }
        file/read                   { return [list acc $A path $::isDir/f.bin url https://example.com/f.bin offset 0 length 16] }
        log/get_level               { return {obj taco} }
        log/get_native_level        { return {source xmpp} }
        log/read                    { return {lines 10 bytes 4096} }
        mam/fulltext_supported      { return [list acc $A chat $P] }
        message/p2p_target          { return [list acc $A chat $P size 1024] }
        message/pending_uploads     { return [list acc $A] }
        message/thread_id           { return [list acc $A chat $P timestamp 1700000000000000] }
        message/threads             { return [list acc $A chat $P] }
        muc/get_config              { return [list acc $A jid $R] }
        muc/get_subject             { return [list acc $A jid $R] }
        muc/is_joined               { return [list acc $A jid $R] }
        muc/my_nick                 { return [list acc $A jid $R] }
        muc/occupants               { return [list acc $A jid $R] }
        omemo/chat_state            { return [list acc $A jid $P] }
        omemo/forget_inactive       { return [list acc $A jid $P] }
        omemo/own_devices           { return [list acc $A] }
        omemo/room_status           { return [list acc $A jid $R] }
        omemo/wipe_own_device       { return [list acc $A device 4242 profile legacy] }
        tags/active                 { return {} }
        tags/list                   { return {} }
        tags/match                  { return [list acc $A id all] }
        tags/remove                 { return {id custom-1} }
        tags/select                 { return {id all} }
        tags/set                    { return {id custom-1 name Work filter {kinds {chat}}} }
        video/enumerate_cameras     { return {} }
        video/get_preferred_camera  { return {} }
    }
    # Deliberately not a silent default: an unargued request is usually a new
    # entry in qt_surface.tcl that nobody taught this file about, and guessing
    # {} would test it against arguments the client never sends.
    error "no test arguments recorded for $module/$method"
}

# The modules taco answers itself (its -public components, and conn's fan-out)
# rather than routing to an account's client.
proc isHostModules {} {
    return {account setting media audio video register transfer http
        directory debugtap log color storage}
}

# Requests whose reply is a scalar or nothing, and so need no reply schema: an
# unregistered result goes out as one JSON string. Anything that answers with
# a dict or a list must have a schema in tackywire.tcl, or the host gets the
# Tcl dict as text (how `storage lock_info` and `chats drafts` shipped broken).
# A new request lands here only after someone looked at what it returns.
proc isScalarReplies {} {
    return {
        account/change_password account/unregister avatar/disable avatar/publish
        blocking/block blocking/unblock blocking/unblock_all calls/hide
        calls/set_hold calls/set_mute message/react omemo/device_label
        message/clear_history nick/publish nick/set presence/set push/supported
        setting/get
        jinglefile/proxy jinglefile/set_proxy jinglefile/set_transports
        otr/end otr/fingerprint otr/forget otr/smp_abort otr/smp_answer otr/smp_start
        otr/start otr/verify payment/dismiss payment/pay
        storage/cancel_pending storage/clear_device_key storage/clear_pin
        storage/decrypt storage/encrypt storage/lock storage/request_decrypt
        storage/request_encrypt storage/set_autolock storage/set_device_key
        storage/set_pin storage/status storage/unlock storage/destroy
        vcard/clear_name
        omemo/set_auto_trust blocking/report bookmarks/pin calls/set_screen_share
        clients/revoke ephemeral/set_timer message/send_contact
        message/send_location muc/create_invite_link muc/join_by_link
        muc/revoke_invite_link mucsub/subscribe mucsub/subscribe_user
        mucsub/unsubscribe mucsub/unsubscribe_user omemo/mode omemo/set_mode
        polls/close polls/send polls/vote register/invite spaces/create
        spaces/join spaces/leave stickers/import_pack stickers/remove_pack
        stickers/send stories/delete stories/mark_viewed stories/publish
        webxdc/send_app webxdc/send_update
        microblog/comment microblog/publish microblog/retract
        microblog/subscribe microblog/unsubscribe
        log/get_native_level message/p2p_target tags/active tags/remove tags/select
    }
}

# The two that rewrite every store on disk, so they run after the reads;
# destroy, which Forgot PIN sends, takes every store with it and runs last.
proc isMutates {module method} {
    expr {$module eq "storage" && $method in {
        encrypt set_pin set_device_key set_autolock clear_device_key clear_pin
        export inspect_backup import lock unlock decrypt
        request_encrypt request_decrypt cancel_pending destroy}}
}

# The storage verbs in an order where each can find the state the one before
# left, so the run exercises the real paths rather than only the refusals.
proc isStorageOrder {} {
    return {encrypt set_pin set_device_key set_autolock clear_device_key clear_pin
        export inspect_backup import lock unlock decrypt
        request_encrypt request_decrypt cancel_pending destroy}
}

# ---------------------------------------------------------------------------
# Driving one request: hand the dispatcher the frame the client would send and
# wait, bounded, for a frame carrying our token back.
# ---------------------------------------------------------------------------

proc isJsonArgs {d} {
    set pairs {}
    dict for {k v} $d {
        if {[string is entier -strict $v]} {
            lappend pairs $k $v
        } else {
            lappend pairs $k [::json::write string $v]
        }
    }
    return [::json::write object {*}$pairs]
}

# Returns "" when no reply arrived inside $ms, else the frame.
proc isRequest {module method token {ms 3000}} {
    set frame [::json::write array \
        [::json::write string $module] \
        [::json::write string $method] \
        [isJsonArgs [isArgs $module $method]] \
        $token]
    # A throw out of dispatch is a reply as far as the host is concerned only
    # if something answered the token first, so record it and look anyway.
    set threw ""
    if {[catch {::tacky::wire::dispatch $frame} err]} { set threw $err }

    set deadline [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $deadline} {
        foreach f $::isFrames {
            set parts [::json::json2dict $f]
            if {[lindex $parts 0] in {result error} && [lindex $parts 1] == $token} {
                return $parts
            }
        }
        # An async method answers off the event loop, so the loop has to run.
        # `update` alone spins without ever advancing a timer, which is what a
        # reconnect backoff or a request timeout sits on.
        set ::isTick 0
        after 20 {set ::isTick 1}
        vwait ::isTick
    }
    if {$threw ne ""} { return [list threw $token $threw] }
    return ""
}

# ---------------------------------------------------------------------------
# The tests
# ---------------------------------------------------------------------------

test ios-surface-requests-all-answered \
    {every request the Swift client sends is answered, with a result or an error} \
    -setup isSetup -cleanup isCleanup -body {
        set silent {}
        set answered 0
        set token 0
        # Reads first, then the two that rewrite the stores.
        set order {}
        foreach e [::iossurface::entries request] {
            lassign $e _ m me
            if {![isMutates $m $me]} { lappend order $e }
        }
        foreach me [isStorageOrder] {
            set e [list request storage $me]
            if {$e in [::iossurface::entries request]} { lappend order $e }
        }
        foreach e $order {
            lassign $e _ module method
            set reply [isRequest $module $method [incr token]]
            if {$reply eq ""} {
                lappend silent $module/$method
            } elseif {[lindex $reply 0] eq "threw"} {
                lappend silent "$module/$method (threw with no reply:\
                    [lindex $reply 2])"
            } else {
                incr answered
            }
        }
        if {[llength $silent]} {
            return "unanswered: [join $silent {, }]"
        }
        return "all $answered answered"
    } -result {all 211 answered}

test ios-surface-no-internal-errors \
    {an error reply names a condition, not a Tcl internal} \
    -setup isSetup -cleanup isCleanup -body {
        # A reply satisfies the host either way, so these hide easily; but an
        # error reply is shown to the user and read by whoever is debugging,
        # and "can't read opts(-query)" or "invalid command name ::another_rtc::video::..."
        # sends both to the wrong place. Two real ones were found this way: a
        # missing argument dereferenced straight out of the opts array, and the
        # a/v stubs refusing through their ensemble only, so every qualified
        # call raised "invalid command name" instead of the refusal they were
        # written to give (ROBOTS.md 2.4).
        set leaks {
            {*can't read "*} {*invalid command name*} {*no such element in array*}
            {*no such variable*} {*expected integer but got*}
            {*called "*" with too many arguments*}
        }
        set bad {}
        set token 0
        foreach e [::iossurface::entries request] {
            lassign $e _ module method
            if {[isMutates $module $method]} continue
            set reply [isRequest $module $method [incr token]]
            if {[lindex $reply 0] ne "error"} continue
            set msg [lindex $reply 2]
            foreach pat $leaks {
                if {[string match $pat $msg]} {
                    lappend bad "$module/$method: $msg"
                    break
                }
            }
        }
        join $bad "\n"
    } -result {}

test ios-surface-notifies-all-exist \
    {every notify the Swift client sends reaches a method that exists} \
    -setup isSetup -cleanup isCleanup -body {
        # snit reports an unknown method or a rejected option this way; any
        # other error is the method running and failing for want of a
        # connection, which is not what this checks.
        set shapes {
            {*bad option*} {*is not a valid*} {*unknown method*}
            {*invalid command name*} {*wrong # args*} {*no such method*}
        }
        set broken {}
        foreach e [::iossurface::entries notify] {
            lassign $e _ module method
            # A per-account module is reached through the account's client,
            # and without -acc the frame fails in the routing, before the
            # method is looked up -- which checks nothing.
            set args [expr {$module in [isHostModules] ? {} : [list acc $::isAcc]}]
            set frame [::json::write array \
                [::json::write string $module] \
                [::json::write string $method] \
                [isJsonArgs $args]]
            if {![catch {::tacky::wire::dispatch $frame} err]} { continue }
            foreach pat $shapes {
                if {[string match $pat $err]} {
                    lappend broken "$module/$method: $err"
                    break
                }
            }
        }
        join $broken "\n"
    } -result {}

test ios-surface-structured-replies-have-schemas \
    {every request the Swift client sends has a reply schema, or is known to answer a scalar} \
    -body {
        set bare {}
        foreach e [::iossurface::entries request] {
            lassign $e _ module method
            if {[::tacky::wire::jsonify has_schema $module/$method]} continue
            if {"$module/$method" in [isScalarReplies]} continue
            lappend bare $module/$method
        }
        join $bare " "
    } -result {}

test ios-surface-omemo-pull-as-sent {omemo pull with the event the app names reaches the method and runs} \
    -setup isSetup -cleanup isCleanup -body {
        set errs {}
        foreach ev {TrustList Enabled BlindTrust} {
            set frame [::json::write array \
                [::json::write string omemo] [::json::write string pull] \
                [isJsonArgs [list acc $::isAcc jid $::isPeer event $ev]]]
            if {[catch {::tacky::wire::dispatch $frame} err]} { lappend errs "$ev: $err" }
        }
        join $errs "\n"
    } -result {}
