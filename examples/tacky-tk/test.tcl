# The reference client's smoke test: the client comes up, takes an account,
# opens a chat and draws a message -- with no server. Run under a display:
#
#     xvfb-run -a wish9.0 examples/tacky-tk/test.tcl        (make test-tk-example)
#
# The account's domain is `.invalid`, which never resolves, so the session
# goes to `connecting` and then `waiting` on its own; a message sent while
# offline is stored first and drawn from its <New>, as any message is.

set here [file dirname [file normalize [info script]]]

proc check {cond what} {
    if {![uplevel 1 [list expr $cond]]} {
        puts stderr "FAIL: $what"
        catch {tacky destroy}
        exit 1
    }
}

# The client, as `wish9.0 tacky-tk.tcl -transient` would run it.
set argv {-transient}
set argc 1
source [file join $here tacky-tk.tcl]
update

check {[winfo exists .body.chats] && [winfo exists .body.conv.log]} "the window came up"
check {[.status cget -text] eq "No account yet: add one."} "a transient profile has no account"

# An account through the dialog, as a user adds one.
accounts::AddDialog
check {[winfo exists .addaccount]} "the account dialog opened"
.addaccount.jid insert 0 smoke@example.invalid
.addaccount.password insert 0 secret
accounts::Add .addaccount
update
check {![winfo exists .addaccount]} "the account dialog closed"
check {[.top.account get] eq "smoke@example.invalid"} "the account is selected"
check {$::accounts::current eq "smoke@example.invalid"} "the account is current"

# The session dials a domain that cannot resolve: connecting, then waiting.
after 3000 {
    set state [.top.state cget -text]
    check {[regexp {^(connecting|waiting|disconnected)} $state]} "the state is shown: '$state'"
    check {[llength [.body.chats children {}]] == 0} "the chat list is empty"

    # A new chat through its dialog: the conversation opens on the contact.
    chats::NewDialog
    check {[winfo exists .newchat]} "the new-chat dialog opened"
    .newchat.jid insert 0 friend@example.invalid
    chats::New .newchat
    update
    check {$::conversation::chat eq "friend@example.invalid"} "the conversation opened"

    # A message sent offline is stored, and drawn from its <New>.
    .body.conv.entry insert 0 "hello there"
    conversation::Send
    update
    set log [.body.conv.log get 1.0 end]
    check {[string match "*me: hello there*" $log]} "the sent message is drawn: '$log'"
    check {[.body.conv.entry get] eq ""} "the entry cleared"
    check {[.body.chats exists friend@example.invalid]} "the chat list gained the row"
    # The read watermark names the newest row by its id (-timestamp was
    # removed in 1.3.0; the example still passed it, FABLE-REVIEW L21).
    check {[lindex $::conversation::newest 1] ne ""} "the newest row is known by its id"
    set code [catch conversation::MarkRead err]
    check {$code == 0} "marking the chat read: $err"

    puts "tacky-tk smoke: ok"
    catch {tacky destroy}
    exit 0
}
