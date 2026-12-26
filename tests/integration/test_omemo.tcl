# OMEMO 0.3 end-to-end cover against a real peer implementation.
#
# Backported from legacy-tacky/tests/tacky_integration on 2026-09-18. Test
# names, descriptions, constraints and intent are the originals; what the
# current backend changed underneath them:
#
#   - The front end has to trust the launcher's certificate: tacky_env takes
#     `-backend-args [server_args backend]`, and the one test that builds its own
#     `tacky` goes through server_tacky.
#   - There is no sqlite. Sessions, identities and trust are the omemo
#     module's (its Session, trust_list, SetBundle, trustOf); message rows
#     are read back through the messagestore (rowWithBody, chatRows); the
#     persisted ratchet is a module_state row named session/legacy/<jid>/<dev>
#     in the account's store (sessionRecord). Every SQL assertion is
#     re-expressed against those.
#   - `Heal` takes a profile (`legacy`), and `DoPublishDevicelist` is now
#     `PublishDevicelist legacy ...`.
#   - The store is transient by default, so every test is a fresh identity
#     with an empty archive that MAM refills from the server. Two things
#     follow: failure counts look at this test's rows only (the replayed
#     archive is ciphertext for devices that no longer exist), and the
#     persistence test runs on a profile directory of its own.
#   - Each fresh identity leaves the previous one's id on our own device
#     list, and its bundle stays on PEP. The library counts our own devices
#     as recipients, so a send with every bot device blocked would still go
#     out to those ghosts; the tests that assert a refused send block them
#     first (blockOwnStaleDevices). See the report on whether the library
#     should refuse a send with no *peer* recipient on its own.
#   - omemo-int-compromised-drops used to rewrite the identity key by SQL.
#     The library has no lever to corrupt a key, but it has the path a real
#     key change takes: a bundle with a different identity key flips the
#     device to compromised (omemo SetBundle raises UNTRUSTED). That is
#     what the test now feeds it, and what the distrust test uses to force
#     the sticky state.
#
# Wires a `test@example.local` account against the containerised omemo-bot
# (`bot@example.local`, decrypt+echo) running alongside Prosody. The
# bot is started by with_bot.sh - it publishes its device_list and bundle
# to PEP via slixmpp-omemo before signalling ready, so prepare_chat()
# from our side resolves on the first round-trip.
# protocols: omemo

package require tcltest
package require tacky::testhelpers
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::omemoharness

namespace import ::tcltest::*

namespace eval ::test::omemo_int {

    variable HOST "example.local"
    variable TIMEOUT 10000

    variable TESTER "test@example.local"
    variable BOT    "bot@example.local"

    variable _awaitCounter 0

    proc awaitEvent {args} {
        variable TIMEOUT
        set script [lindex $args end]
        set listenerArgs [lrange $args 0 end-1]
        set var [namespace current]::_await_[incr [namespace current]::_awaitCounter]
        set $var ""
        # <New> fires for our own sends too, synchronously, so without
        # this guard the await settles on the message we just sent.
        set tag [tacky listen {*}$listenerArgs [list apply {{var argsL} {
            if {[dict exists $argsL -message]
                && [dict get $argsL -message is_outgoing]} return
            # Nor on tacky's notice of an OMEMO 0.3 session it started.
            if {[dict exists $argsL -message]
                && [dict getdef [dict get $argsL -message] content type ""] eq "omemo_session"} return
            set $var $argsL
        }} $var]]
        uplevel 1 $script
        try {
            wait_var $var $TIMEOUT
        } on error {msg} {
            tacky unlisten $tag
            error "awaitEvent timeout waiting for [lrange $listenerArgs 0 1]: $msg"
        }
        tacky unlisten $tag
        return [set $var]
    }

    # Register the account and wait for the stream to come up + initial MAM
    # catchup. Stops short of warming OMEMO, so the bot's device_list is
    # NOT cached (the bot isn't in our roster, so no PEP +notify warms
    # it either). The cold-send test relies on this.
    proc coldSetup {} {
        variable HOST
        variable TESTER
        tacky account add -acc $TESTER -password testpass \
            -domain $HOST -username test
        tacky account enable -acc $TESTER
        wait_events {
            {conn <State> -acc test@example.local -state connected}
            {message <CatchupDone> -acc test@example.local -jid ""}
        }
    }

    # Post-tacky setup shared by most tests: coldSetup, then warm OMEMO
    # state against the bot (device_list + bundles cached) so the first
    # encrypt is a hot path. Re-invoked from the persistence test, which
    # tears down and re-creates tacky mid-body.
    proc extraSetup {} {
        variable BOT
        variable TESTER
        coldSetup
        # prepare_chat is async - wait for it explicitly at the test top
        # level (vwait here is fine; the rule is no vwait inside the
        # business path).
        set client [tacky client $TESTER]
        set ::test::omemo_int::_prepDone 0
        $client omemo prepare_chat -jid $BOT -command [list apply {args {
            set ::test::omemo_int::_prepDone 1
        }}]
        if {!$::test::omemo_int::_prepDone} {
            vwait ::test::omemo_int::_prepDone
        }
    }

    proc sendOmemo {body} {
        variable BOT
        variable TESTER
        set ev [awaitEvent message <New> -acc $TESTER -jid $BOT {
            tacky message send -acc $TESTER -chat $BOT -body $body
        }]
        return $ev
    }

    # ---- the account's OMEMO state, as the module holds it ----------------

    # Every device of $jid the account has a key for.
    proc knownDevices {client jid} {
        return [lmap row [$client omemo trust_list -jid $jid] {dict get $row device}]
    }

    # A bot device we hold a session with, or "".
    proc sessionDevice {client jid} {
        foreach dev [knownDevices $client $jid] {
            if {[$client omemo Session $jid $dev] ne ""} { return $dev }
        }
        return ""
    }

    # A well-formed legacy bundle from an identity nobody has: a throwaway
    # device's. Fed to SetBundle for a device whose key is already known,
    # it is exactly what a changed identity key looks like to the module.
    proc foreignBundle {jid} {
        set h [omemo_peer $jid 1]
        try {
            return [$h bundle legacy]
        } finally {
            $h destroy
        }
    }

    # Flip every known device of $jid to compromised through the identity
    # change path. SetBundle raises UNTRUSTED as it does so; that error is
    # the flip, not a failure.
    proc compromiseDevices {client jid} {
        set bundle [foreignBundle $jid]
        foreach dev [knownDevices $client $jid] {
            catch {$client.omemo.bundling SetBundle $jid $dev $bundle}
        }
        return [lsort -unique [lmap dev [knownDevices $client $jid] {
            $client omemo trustOf $jid $dev
        }]]
    }

    # The ids earlier tests left on our own device list are still reachable
    # (their bundles outlive them on PEP) and the library encrypts to our
    # own devices too, so a send with every bot device blocked would still
    # find recipients among those ghosts. Block them, so "no usable
    # recipients" means what the test says: the bot's trust. The list is the
    # union of trust rows and the published device_list, so it also carries
    # ids with no key at all (an id whose bundle never arrived): those are
    # no recipient and have no trust row to flip, and `omemo trust` refuses
    # them (TRUST_NO_DEVICE). Our own current device is listed with the
    # fingerprint of the session every send keeps with it, and its trust is
    # not settable (TRUST_TRANSITION).
    proc blockOwnStaleDevices {client} {
        variable TESTER
        set own [jid bare $TESTER]
        set self [$client omemo device_id]
        foreach row [$client omemo trust_list -jid $own] {
            if {[dict get $row device] == $self} continue
            if {[dict get $row fingerprint] eq ""} continue
            if {[dict get $row trust] eq "compromised"} continue
            $client omemo trust -jid $own -device [dict get $row device] \
                -state untrusted
        }
    }

    # The persisted ratchet for (bot, dev) under profile $p (legacy or v2;
    # the bot speaks legacy): the module_state row the module commits,
    # session/<legacy|v2>/<jid>/<dev> since sessions are kept per profile,
    # "" when there is none. Heal forgets and rebuilds the session inside
    # the library, so a rebuilt session shows as this record changing.
    proc sessionRecord {client bot dev {p legacy}} {
        set rows [[$client store] module_prefix [$client account_id] omemo \
            session/$p/$bot/$dev]
        # A prefix: device 12's scan also finds 123's row.
        return [dict getdef $rows session/$p/$bot/$dev ""]
    }

    # Poll until the session record for (bot, dev) is present and differs
    # from $before. Used to await an async Heal: omemo:<SessionReady> is
    # internal-bus only (not exposed to `tacky listen`), so the record being
    # rewritten is our readiness signal, as the DB row reappearing was.
    proc waitSessionRebuilt {client bot dev before} {
        variable TIMEOUT
        set deadline [expr {[clock milliseconds] + $TIMEOUT}]
        while {[clock milliseconds] < $deadline} {
            set now [sessionRecord $client $bot $dev]
            if {$now ne "" && $now ne $before} { return 1 }
            set ::test::omemo_int::_tick 0
            after 100 [list set ::test::omemo_int::_tick 1]
            vwait ::test::omemo_int::_tick
        }
        return 0
    }

    # ---- message rows, as the messagestore hands them out -----------------

    # The newest rows of $chat, oldest first, as enriched dicts (content,
    # server_status, fail_reason, own_id, encryption, is_outgoing).
    proc chatRows {client chat {limit 200}} {
        return [dict get [$client message messagestore get latest $chat $limit] messages]
    }

    # The newest row of $chat whose text is $body, or "".
    proc rowWithBody {client chat body} {
        foreach m [lreverse [chatRows $client $chat]] {
            if {[::test::helpers::msgText $m] eq $body} { return $m }
        }
        return ""
    }

    # Whether a row is an outgoing message the outbox gave up on: failed,
    # because OMEMO could not produce ciphertext for it.
    proc failedToEncrypt {row} {
        expr {$row ne "" && [dict get $row server_status] eq "failed"
              && [dict getdef $row fail_reason ""] eq "encrypt"}
    }

    # Run $script (which fires sends) and collect inbound bot bodies in
    # arrival order until $want arrive or the timeout elapses. Unlike
    # sendOmemo, the script may pipeline many sends before any echo lands.
    proc collectReceived {want script {timeout 0}} {
        variable TIMEOUT
        variable BOT
        variable TESTER
        if {$timeout == 0} { set timeout $TIMEOUT }
        set acc [namespace current]::_collect_[incr [namespace current]::_awaitCounter]
        set $acc [list]
        set ::test::omemo_int::_collectDone 0
        set tag [tacky listen message <New> -acc $TESTER -jid $BOT \
            [list apply {{accVar want ev} {
                set m [dict get $ev -message]
                if {[dict get $m is_outgoing]} return
                if {[dict getdef $m content type ""] eq "omemo_session"} return
                lappend $accVar [string trimright \
                    [::test::helpers::msgText $m]]
                if {[llength [set $accVar]] >= $want} {
                    set ::test::omemo_int::_collectDone 1
                }
            }} $acc $want]]
        uplevel 1 $script
        if {[llength [set $acc]] < $want} {
            catch {wait_var ::test::omemo_int::_collectDone $timeout}
        }
        tacky unlisten $tag
        return [set $acc]
    }

    # Count rows that represent a failed inbound decrypt (synthesised
    # placeholder body) or a failed send, for the bot chat. Only rows from
    # $since (microseconds) on: the archive MAM replays into this fresh
    # store is ciphertext for devices earlier tests owned, and those
    # placeholders are not this test's failures.
    proc decryptFailures {client since} {
        variable BOT
        set n 0
        foreach m [chatRows $client $BOT 500] {
            if {[dict get $m timestamp] < $since} continue
            if {[string match {\[OMEMO\]*} [::test::helpers::msgText $m]]
                || [dict getdef $m fail_reason ""] ne ""} { incr n }
        }
        return $n
    }

    variable BURST_N 50

    set common [concat {-constraints withServer} \
        [tacky_env -backend-args [server_args backend] \
            -extra-setup { ::test::omemo_int::extraSetup }]]

    set coldCommon [concat {-constraints withServer} \
        [tacky_env -backend-args [server_args backend] \
            -extra-setup { ::test::omemo_int::coldSetup }]]

    # 1. Basic roundtrip.
    test omemo-int-roundtrip {encrypt-send + decrypt-receive against bot} \
        {*}$common -body {
            set ev [sendOmemo "hello bot"]
            set msg [dict get $ev -message]
            string trimright [::test::helpers::msgText $msg]
        } -result {hello bot}

    # 1b. Cold-cache optimistic send: no prepare_chat warming. The first
    # send finds no cached device_list, so encrypt throws NOT_READY and
    # the row is persisted pending (not on the wire). Warming runs in the
    # background; <SessionReady> drives the retry; the bot decrypts and
    # echoes back. Proves the outbox queue->auto-deliver path end to end.
    test omemo-int-cold-send-pends-then-delivers \
        {unwarmed send pends, warms in background, then delivers} \
        {*}$coldCommon -body {
            set client [tacky client $::test::omemo_int::TESTER]
            set bot $::test::omemo_int::BOT
            set ev [awaitEvent message <New> -acc $::test::omemo_int::TESTER \
                    -jid $bot {
                tacky message send -acc $::test::omemo_int::TESTER \
                    -chat $bot -body "cold hello"
                # Synchronous post-send: encrypt threw NOT_READY, so the
                # row is pending and has no wire stanza yet.
                set row [::test::omemo_int::rowWithBody $client $bot "cold hello"]
                set ::test::omemo_int::_coldStatus [dict get $row server_status]
                set oid [dict get $row own_id]
                set ::test::omemo_int::_coldRaw \
                    [expr {![$client message IsWired $oid]}]
            }]
            set recv [string trimright [::test::helpers::msgText [dict get $ev -message]]]
            list pending $::test::omemo_int::_coldStatus \
                no_wire $::test::omemo_int::_coldRaw \
                delivered $recv
        } -result {pending pending no_wire 1 delivered {cold hello}}

    # 2. Multiple messages, same session - exercises non-prekey ratchet.
    test omemo-int-multi {ten messages, ten echoes} {*}$common -body {
        set bodies [list]
        for {set i 0} {$i < 10} {incr i} {
            set ev [sendOmemo "msg $i"]
            lappend bodies [string trimright \
                [::test::helpers::msgText [dict get $ev -message]]]
        }
        set bodies
    } -result {{msg 0} {msg 1} {msg 2} {msg 3} {msg 4} {msg 5} {msg 6} {msg 7} {msg 8} {msg 9}}

    # 2a. Bot-driven inbound burst: on a `BURST:N` body the bot sends N
    # unprompted encrypted messages. Asserts a one-sided inbound flood off
    # a single receiving chain all decrypts, with no placeholder rows. The
    # chain is built first by one ordinary echo: this case is about the
    # flood, not about the bot's first contact with a device it has never
    # seen (its device-list and bundle fetches for the account's every
    # device, which a whole-suite run has made many of), which the roundtrip
    # and cold cases above cover -- in the whole-suite runs of 2026-10-05 the
    # burst sometimes brought nothing within 10 s where the same case alone
    # passed 10 of 10, and the flood itself is then given 30 s.
    test omemo-int-inbound-burst \
        {bot sends BURST_N unprompted messages, all decrypt} {*}$common -body {
            set client [tacky client $TESTER]
            set N $::test::omemo_int::BURST_N
            sendOmemo "burst warm-up"
            set since [clock microseconds]
            set bodies [collectReceived $N {
                tacky message send -acc $::test::omemo_int::TESTER \
                    -chat $::test::omemo_int::BOT \
                    -body "BURST:$::test::omemo_int::BURST_N"
            } 30000]
            set want [lmap i [lseq 0 [expr {$N - 1}]] {string cat "burst " $i}]
            list received [llength $bodies] \
                all_present [expr {[lsort $bodies] eq [lsort $want]}] \
                failures [decryptFailures $client $since]
        } -result {received 50 all_present 1 failures 0}

    # 2c. Non-ASCII body. The payload codec wants UTF-8 bytes, so encrypt
    # convertto-utf-8's and decrypt convertfrom-utf-8's. CJK exercises
    # 3-byte sequences, the \U-escaped emoji a 4-byte one.
    test omemo-int-unicode-roundtrip {non-ASCII body survives encrypt + decrypt} \
        {*}$common -body {
            set msg "你好 \U0001F44B"
            set ev [sendOmemo $msg]
            expr {[string trimright [::test::helpers::msgText [dict get $ev -message]]] eq $msg}
        } -result 1

    # 4. Heal convergence against a real peer. The echo bot only replies
    # to our sends and can't be driven to desync, so we can't provoke a
    # natural inbound decrypt failure - instead we invoke Heal directly.
    # The library forgets the session and starts over from the bundle the
    # module fetched afresh (it refuses the one that built the session
    # being healed), so the persisted session record changes under our
    # feet: that is the "dropped and rebuilt" the DB row used to show.
    # This checks the two things the unit tests can't: (a) the re-key
    # works from a REAL fetched bundle, and (b) the peer adopts our prekey
    # KeyTransport so traffic resumes on the healed session. sendOmemo is
    # wrapped so a convergence failure reports `converged timeout` rather
    # than erroring the whole test.
    test omemo-int-heal-converges \
        {dropped session: Heal rebuilds from a real bundle + peer re-syncs} \
        {*}$common -body {
            set client [tacky client $::test::omemo_int::TESTER]
            set bot $::test::omemo_int::BOT
            sendOmemo "warmup"
            set dev [::test::omemo_int::sessionDevice $client $bot]
            set before [::test::omemo_int::sessionRecord $client $bot $dev]
            $client omemo Heal $bot $dev legacy
            set rebuilt [::test::omemo_int::waitSessionRebuilt $client $bot $dev $before]
            set converged timeout
            if {![catch {sendOmemo "after heal"} ev]} {
                set converged [string trimright [::test::helpers::msgText [dict get $ev -message]]]
            }
            list rebuilt $rebuilt converged $converged
        } -result {rebuilt 1 converged {after heal}}

    # 5. Persistence: destroy + recreate, ensure the saved session
    # carries forward. No new prekey establishment required.
    #
    # The default front end is transient, and a transient store is gone
    # with the instance, so this test alone gets a profile directory of its
    # own. server_tacky pins -transient 1; the later option wins in the
    # constructor's configurelist, and -config-dir is what makes the
    # account list and the per-account stores land on disk.
    proc persistentTacky {} {
        variable PERSIST_DIR
        server_tacky -transient 0 -config-dir $PERSIST_DIR \
            -data-dir [file join $PERSIST_DIR data] \
            -cache-dir [file join $PERSIST_DIR cache]
    }

    test omemo-int-persistence \
        {session blob from DB drives the next send/recv} \
        -constraints withServer -setup {
            set ::test::omemo_int::PERSIST_DIR [file tempdir tacky-omemo-int]
            ::test::omemo_int::persistentTacky
            ::test::omemo_int::extraSetup
        } -body {
            sendOmemo "first"
            catch {tacky destroy}
            ::test::omemo_int::persistentTacky
            ::test::omemo_int::extraSetup
            set ev [sendOmemo "second"]
            string trimright [::test::helpers::msgText [dict get $ev -message]]
        } -cleanup {
            catch {tacky destroy}
            catch {file delete -force $::test::omemo_int::PERSIST_DIR}
        } -result {second}

    # 6. Reflected message guard: a stanza whose @from is our own bare
    # JID and whose <header sid> is our own device id must be dropped
    # without raising or re-injecting.
    test omemo-int-reflected-guard \
        {self-from + self-sid drops without side effects} \
        {*}$common -body {
            set client [tacky client $::test::omemo_int::TESTER]
            set dev [$client omemo device_id]
            set msg [j message -from $::test::omemo_int::TESTER \
                -type chat {
                    j encrypted -ns eu.siacs.conversations.axolotl {
                        j header -sid $dev {
                            j key -rid $dev -body Zm9v
                            j iv -body AAAAAAAAAAAAAAAA
                        }
                        j payload -body Zm9v
                    }
                }]
            $client omemo OnMessage $msg
        } -result {1}

    # 8. Compromised key: the bot's devices come to claim another identity
    # key (a bundle from a stranger's identity, through the path a real key
    # change takes), so the library flips them to compromised. Confirm the
    # send direction refuses: every recipient is unusable, so the row lands
    # failed.
    test omemo-int-compromised-drops {compromised devices refuse send + receive} \
        {*}$common -body {
            set client [tacky client $::test::omemo_int::TESTER]
            # Force a baseline send so the bot's devices have their keys pinned.
            sendOmemo "warmup"
            set bot $::test::omemo_int::BOT
            ::test::omemo_int::blockOwnStaleDevices $client
            # The strict case: under blind trust a key change on a device
            # never verified is taken (AutoAcceptKey), so blind trust is off
            # while the change comes, and back on for the tests after.
            $client omemo set_blind_trust -value 0
            set states [::test::omemo_int::compromiseDevices $client $bot]
            # Every recipient is refused, so the row lands failed.
            tacky message send -acc $::test::omemo_int::TESTER \
                -chat $bot -body "should fail"
            set failed [::test::omemo_int::failedToEncrypt \
                [::test::omemo_int::rowWithBody $client $bot "should fail"]]
            $client omemo set_blind_trust -value 1
            list devices $states send_failed $failed
        } -result {devices compromised send_failed 1}

    # 9. Manual distrust round-trip + sticky compromised assertions.
    test omemo-int-manual-distrust {user distrust + flip back; a changed key keeps the user's trust and is recorded} \
        {*}$common -body {
            set client [tacky client $::test::omemo_int::TESTER]
            set bot $::test::omemo_int::BOT
            sendOmemo "warmup"
            ::test::omemo_int::blockOwnStaleDevices $client

            # Use one specific bot device id for the sticky checks at
            # the end, but mark EVERY bot device untrusted up front so
            # the encrypt below has zero usable recipients regardless
            # of how many devices the bot publishes.
            set botDevs [::test::omemo_int::knownDevices $client $bot]
            set botDev [lindex $botDevs 0]
            foreach d $botDevs {
                $client omemo trust -jid $bot -device $d -state untrusted
            }
            # Send does not throw on encrypt failure - the outbox absorbs
            # the failure and persists the row with server_status='failed'
            # so the GUI can surface a tap-to-retry indicator. Verify by
            # reading back the row.
            tacky message send -acc $::test::omemo_int::TESTER \
                -chat $bot -body "while untrusted"
            set sendFailed [::test::omemo_int::failedToEncrypt \
                [::test::omemo_int::rowWithBody $client $bot "while untrusted"]]
            # Flip back to trusted; send works again.
            foreach d $botDevs {
                $client omemo trust -jid $bot -device $d -state trusted
            }
            set ev [sendOmemo "after re-trust"]
            set recv [string trimright [::test::helpers::msgText [dict get $ev -message]]]
            # trust -> compromised refused via API.
            set comprRefused 0
            if {[catch {$client omemo trust -jid $bot -device $botDev -state compromised} \
                    _ opts]} {
                set ecode [dict get $opts -errorcode]
                if {$ecode eq {OMEMO TRUST_TRANSITION}} {
                    set comprRefused 1
                }
            }
            # A changed identity key on a device the user trusted keeps the
            # user's choice and records the new key for accept_identity
            # (KeyChanged since 2026-10-07; only an undecided device turns
            # compromised, which test_omemo.tcl covers).
            set states [::test::omemo_int::compromiseDevices $client $bot]
            set newKey 0
            foreach row [$client omemo trust_list -jid $bot] {
                if {[dict get $row device] == $botDev
                        && [dict get $row new_fingerprint] ne ""} { set newKey 1 }
            }
            list send_failed_when_untrusted $sendFailed \
                roundtrip_after_retrust $recv \
                api_refuses_compromised $comprRefused \
                changed_key_keeps_trust $states new_key_recorded $newKey
        } -result {send_failed_when_untrusted 1 roundtrip_after_retrust {after re-trust} api_refuses_compromised 1 changed_key_keeps_trust trusted new_key_recorded 1}

    # 10. A new device of the account, whose archive holds only messages
    # encrypted for the device before it, lists the chat all the same
    # (anotherim-js #26): every message is in an unreadable run, so the row
    # has no last_message, and the run's stamp is its last_activity.
    test omemo-int-unreadable-only-chat-listed \
        {a chat whose archive this new device cannot read is still in the chat list} \
        {*}$common -body {
            sendOmemo "for the device before"
            catch {tacky destroy}
            server_tacky
            ::test::omemo_int::coldSetup
            set client [tacky client $::test::omemo_int::TESTER]
            set row ""
            foreach e [$client chatlist get] {
                if {[dict get $e jid] eq $::test::omemo_int::BOT} { set row $e }
            }
            set runs 0
            foreach m [::test::omemo_int::chatRows $client $::test::omemo_int::BOT 500] {
                if {[dict getdef $m unreadable ""] ne ""} { incr runs }
            }
            list listed [expr {$row ne ""}] \
                dated [expr {$row ne "" && [dict get $row last_activity] > 0}] \
                preview [expr {$row ne "" && [dict exists $row last_message]}] \
                unreadable_rows [expr {$runs > 0}]
        } -result {listed 1 dated 1 preview 0 unreadable_rows 1}
}
