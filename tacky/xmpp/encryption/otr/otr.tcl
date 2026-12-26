# tacky_otr - OTR v3 secret chats, for one account: the XMPP side of
# tacky::xmpp::otr (tacky/xmpp/encryption/otr/otr-protocol.tcl, the protocol in Tcl), whose keys and
# secrets are tacky-crypto's behind handles.
#
# A secret chat is a chat of its own beside the contact's ordinary one,
# which it never touches: off the record, it does not sync between
# devices. Its chat JID is the peer's FULL
# JID, so it is bound to one device of theirs and to this device of ours,
# and its chat-list row is `kind secret` (chatlist.tcl asks this module).
#
# Off the record on the wire. Every stanza of it -- the query, the AKE, data
# messages, corrections, retractions, SMP and the TLV 1 that ends it -- goes
# `type='chat'` to that full JID with XEP-0334's <no-copy/>, <no-store/> and
# <no-permanent-store/>, XEP-0280's <private/> and XEP-0380's
# <encryption namespace='urn:xmpp:otr:0' name='OTR'/> beside the OTR body
# (XEP-0364) and https://ns.another.im/hints/0's <no-push kind='otr'/>, so no
# archive keeps it, no carbon copies it to our other devices and no push
# service hears of it. Nothing else is sent to it: no receipt, no chat marker, no chat
# state (message.tcl). XEP-0364 carries only the body inside OTR, so a chat
# state outside it would tell the server and the peer's other devices when
# we type into a secret chat, and one inside it would be text to every other
# OTR client: none is sent, either way. What comes back from elsewhere is
# dropped, never decrypted or stored: an OTR body in a carbon (another
# device's session, or our own copy), one in an archive result (message.tcl
# Classify asks `claimsArchived`).
#
# Off the record here. The plaintext is stored on this device only, under
# the full JID with `encryption otr`: the full-text index leaves those rows
# out (storage.tcl FTS_TRIGGERS), a backup leaves out every row and setting
# of a secret chat (backup.tcl), chatsync publishes no draft, mute or pinned
# message of one and chatlist no pin, a notification says "Secret message"
# (notify.tcl), and `forget` deletes the chat with its history. Sessions
# live in memory only: a restart leaves the entries in state plaintext.
#
# Public API (wire methods; schema module `otr`):
#   start      -jid FULL|BARE      the entry and the ?OTRv3? query; a bare JID
#                                  picks the most available resource that
#                                  announces OTR (urn:xmpp:otr:0), else the
#                                  most available one
#   accept     -jid FULL           a pending request answered
#   decline    -jid FULL           a pending request dropped, nothing sent; a
#                                  chat once had stays as it was
#   end        -jid FULL           TLV 1 when encrypted; the entry stays finished
#   forget     -jid FULL           end, then the entry and its history deleted
#   state      -jid FULL           -> OtrStateReply
#   fingerprint ?-jid FULL?        ours, or the peer's, 40 hex in five groups
#   verify     -jid FULL -fingerprint F -value B
#                                  manual trust (smp stays smp) or untrusted,
#                                  for F, which must be the current fingerprint
#   smp_start  -jid FULL -secret S ?-question Q?
#   smp_respond -jid FULL -secret S
#   smp_abort  -jid FULL
#   resources  -jid BARE           the contact's online full JIDs, best first
#   pull       -event State -jid FULL
# Advertised: XEP-0378's urn:xmpp:otr:0 (since 1.4.0) in disco#info and
# the caps hash while otr_enabled is on, so a peer's front end can tell
# before it asks that this device takes the ?OTRv3? query. Our
# https://ns.another.im/otr/0 is neither advertised nor read since 1.4.0
# (docs/protocol/otr-0.md).
# Events: otr <Request> -jid -name, <State> -jid -state -fingerprint -emoji
# -trust -ssid -ssid_bold -by -fingerprint_changed -smp -smp_question, <Smp>
# -jid -phase -question,
# <Error> -jid -text.
#
# Internal (message.tcl, chatlist.tcl, mute.tcl, notify.tcl, backup.tcl,
# client.tcl's message chain):
#   OnMessage STANZA       1 when the stanza is OTR's (claimed)
#   claimsArchived NODE    1 when an archived message is an OTR body to drop
#   isSecretChat JID       1 for a secret chat's JID (pending ones too)
#   chats                  the secret chats' JIDs
#   entryState JID         {state S trust T peer BARE resource R
#                           fingerprint_changed B}
#   Send -chat JID -body T ?...?   the routed message send: row, then wire
#   Edit -chat JID -timestamp TS -body T / Retract -chat JID -timestamp TS
#   Resend MSG             message.tcl RetrySend for a secret chat
#   RefuseWrite WHAT       raises {OTR REFUSED secret}
#   OnSetting KEY VALUE    installation.tcl SettingChanged: otr_enabled 0 ends sessions
#                          and withdraws the feature, 1 advertises it
#   capable BARE           1 when a device of the contact online has
#                          urn:xmpp:otr:0 in its caps (ChatEntry.otr_capable)
#   tagged BARE            1 when a message of the contact carried OTR's
#                          whitespace tag offering v3 (ChatEntry.otr_tagged)
#
# Storage: the DSA key in otr_key (op_otr_key_put), per account and device;
# peer fingerprints and their trust in otr_fingerprint
# (op_otr_fingerprint_put), keyed by the peer's bare JID; module_state
# `otr` keys instance_tag and chats (the JIDs of the secret chats the user
# started or accepted, a pending request on one of them included),
# fingerprints (each such chat's last peer fingerprint and whether rule 4
# holds it, {FULLJID {FP 0|1} ...}, since 1.2.0) and
# tagged (the bare JIDs whose messages carried a v3 whitespace tag: a fact
# about the contact, kept until the account goes, whatever its chats do).
#
# Rules kept:
#   1. Nothing of a secret chat goes on the wire in clear: `send` stores the
#      row first and refuses (row failed, fail_reason otr) unless the session
#      is encrypted; message.tcl hands every outbound write for a secret
#      chat here, and what OTR cannot carry is refused, never sent in clear.
#   2. Nothing starts on its own: an OTR query, a v3 whitespace tag or a D-H
#      Commit from a contact's resource with no session opens a pending
#      entry (otr <Request>) the user accepts or declines; the engine holds
#      the offer meanwhile (tacky::xmpp::otr -accept 0). The same holds for a
#      chat we have with no session (ended, or after a restart): every
#      session is -accept 0 until `start` or `accept` arms it, so an offer of
#      any framing, a fragmented D-H Commit too, is held and is a request;
#      what offers nothing leaves the chat as it was. A chat once started or
#      accepted is never deleted but by `forget`, and message.tcl takes a
#      chat holding `otr` rows for a secret chat whatever this module says
#      (RefuseOutside). A room occupant's, a
#      bare sender's, a carbon's and our own OTR bodies are dropped; a
#      stranger's (no roster subscription and no chat history), and a data
#      message from a device with no secret chat, go on as any message
#      (the stranger rule, the foreign-encryption notice). With the installation
#      setting otr_enabled at 0 the module claims nothing: an OTR message is
#      the foreign-encryption notice (omemo.tcl). Turning it to 0
#      ends every live session (OnSetting), and nothing is sent while it is.
#   3. Trust is per fingerprint: untrusted, smp (an SMP run succeeded) or
#      manual (`verify -value 1`), smp > manual > untrusted: an SMP success writes smp
#      over manual; manual is written only over untrusted; -value 0 writes
#      untrusted from either. A row from before the two were told apart
#      says `verified`, read as manual.
#   4. A key exchange on a chat that brings another fingerprint than the one
#      the chat last saw (a re-key while encrypted is answered as the spec
#      says) sets fingerprint_changed on <State> and holds the chat: a send
#      stores its row failed (fail_reason otr_fingerprint_changed), an edit
#      or retraction or a retry is refused, until the user `verify`s the new
#      fingerprint (either value) or an SMP run with it succeeds. Our own
#      rows carry in sender_fp the fingerprint they were encrypted to, as
#      the peer's carry the one they came from.
#   5. OTR is a build option (protocols.mk WITH_OTR, since 1.3.0). A build
#      without it has no engine (tacky::xmpp::otr over tacky::otr is not
#      loaded): the module stays, for the message path calls it, and is
#      off whatever otr_enabled says (Enabled): nothing advertised, an OTR
#      message the foreign-encryption notice, every host method refused
#      {TACKY NOT_BUILT otr} (installation.tcl _routeToClient).

if {[::tacky::core::build::has otr]} {
    package require tacky::xmpp::otr
}

namespace eval ::tacky::xmpp::client::otr {
    variable NS_HINTS   urn:xmpp:hints
    variable NS_CARBONS urn:xmpp:carbons:2
    variable NS_EME     urn:xmpp:eme:0
    variable NS_OTR     urn:xmpp:otr:0
    # <silent/> and <no-push/> (hints-0.md).
    variable NS_OWN_HINTS https://ns.another.im/hints/0
    # The disco feature that says a device takes OTR: XEP-0378's
    # urn:xmpp:otr:0. Ours, https://ns.another.im/otr/0, is gone since 1.4.0
    # (otr-0.md): a 1.3.10 peer advertises both.
    variable NS_CAPS    {urn:xmpp:otr:0}
    variable HINTS {no-copy no-store no-permanent-store}
    variable MODULE otr
    variable KEY_TAG instance_tag
    variable KEY_CHATS chats
    variable KEY_TAGGED tagged
    # full JID -> {FP CHANGED}: each chat's last fingerprint and its hold
    # (rule 4), so neither is forgotten across a restart.
    variable KEY_FPS fingerprints

    # 40 hex -> five groups of eight, as every OTR client shows one.
    proc format_fingerprint {hex} {
        if {$hex eq ""} { return "" }
        return [join [regexp -all -inline {.{1,8}} $hex] " "]
    }

    # The peer's fingerprint as the seven SAS emoji the calls use
    # (encryption/sas.tcl), over this one key.
    proc emoji_of {hex} {
        if {$hex eq ""} { return "" }
        return [join [calls_sas_emoji [calls_sas $hex]] " "]
    }

    proc trust_name {stored} {
        switch -- $stored {
            smp - manual { return $stored }
            verified     { return manual }
        }
        return untrusted
    }

    # A body the protocol owns. The prefix is the literal four characters:
    # `?` is a glob wildcard to `string match`.
    proc is_otr_body {body} {
        return [string equal -length 4 $body {?OTR}]
    }

    # A body the engine itself would take as the protocol's: an encoded
    # message, a fragment, an error message, or a query (one that names
    # versions, or the bare v1 `?OTR?`); not every text that begins with
    # "?OTR" (claimsArchived).
    proc engine_body {body} {
        expr {[string equal -length 5 $body {?OTR:}]
            || [string equal -length 5 $body {?OTR|}]
            || [string equal -length 11 $body {?OTR Error:}]
            || [::tacky::xmpp::otr::QueryOffer $body] >= 0}
    }

    # A body that may open a secret chat with a resource we have none with:
    # a query, or a v3 D-H Commit (base64 of 00 03 02: "AAMC").
    proc opens_session {body} {
        return [expr {[string equal -length 5 $body {?OTR?}]
                   || [string equal -length 5 $body {?OTRv}]
                   || [string equal -length 9 $body {?OTR:AAMC}]}]
    }

    # Our TLVs in a Data Message (the spec's types are 0 to 8; an OTR
    # client skips a type it does not know, libotr among them): the
    # message's own id, and the id a correction or retraction is for. They
    # ride inside the encryption, so neither the server nor anyone else on
    # the path can point a correction or retraction at another message;
    # the <replace/> and <retract/> beside a body are not sent, and are
    # ignored when they come.
    variable TLV_ID      0x7400
    variable TLV_REPLACE 0x7401
    variable TLV_RETRACT 0x7402

    proc id_tlv {type id} {
        list $type [encoding convertto utf-8 $id]
    }

    # Pending requests: at most REQUESTS_PER_PEER per bare JID and
    # REQUESTS_MAX in all, the oldest dropped for a new one, and each
    # dropped after REQUEST_TTL_MS unanswered: a server minting resources
    # makes no more than a few rows.
    variable REQUESTS_PER_PEER 3
    variable REQUESTS_MAX 32
    variable REQUEST_TTL_MS 600000
    # How long `start` or `accept` waits for the key exchange to finish
    # before it gives up (AwaitExpired): the session goes, the chat is left
    # with none (plaintext) and otr <Error> says AWAIT_TEXT. A device that
    # does not take the query (secret chats turned off there, an older
    # client, a request nobody looked at) never answers at all, and the chat
    # would say "waiting for their device" for good. An
    # answer that comes later is an offer again: a request here.
    variable AWAIT_TTL_MS 60000
    variable AWAIT_TEXT "no answer from the device"
    # otr <Error>'s text when the server bounced our OTR message (a
    # <message type='error'/> from the chat's device): the device is gone.
    variable BOUNCE_TEXT "the device could not be reached"

    # The order in which `start` picks a bare JID's resource.
    variable SHOW_RANK {chat 0 available 1 away 2 xa 3 dnd 4}
}

tacky::type tacky_otr {
    option -client -readonly yes

    variable client
    variable store
    variable accountId
    # The DSA key's handle (tacky::otr), made or loaded on first use.
    variable Key ""
    variable InstanceTag 0
    # full JID -> {s SESSION pending 0|1 awaiting 0|1 ended ""|us|peer fp HEX
    #              known 0|1 armed 0|1}
    #   s        the engine session, "" until one is needed
    #   pending  a request the user has not answered
    #   awaiting an AKE we started or accepted is under way
    #   ended    who ended the session last ("" while it is not finished)
    #   fp       the peer's fingerprint as last seen encrypted
    #   known    the user once started or accepted the chat: it is
    #            persisted, and nothing the peer sends deletes it (a
    #            request on it that comes to nothing, or is declined,
    #            leaves it as it was); only `forget` does
    #   armed    the session may answer an offer: set by `start` and
    #            `accept`, cleared when the session ends. A session made
    #            while it is 0 is -accept 0, so an offer of any framing (a
    #            query, a tag, a D-H Commit whole or in fragments) is held
    #            and becomes a request, judged on the reassembled message
    #   asked    when a pending request came (clock milliseconds), for the
    #            caps and the expiry (ExpireRequests)
    #   since    when the chat was last started, accepted or asked for
    #            (clock microseconds; 0 for one loaded from the store): a
    #            row with no message yet is listed by it (last_activity),
    #            not at the foot of the list
    #   waitgen  counts the waits for a key exchange (AwaitExpired), so a
    #            timer of an earlier one does nothing
    #   fpchanged a key exchange brought another fingerprint than `fp`: the
    #            chat holds every send until the user acknowledges it
    #            (`verify` of the new one, or an SMP success)
    variable Chats
    variable Seq 0
    # The `after` of the next ExpireRequests, "" while none is due.
    variable ExpireTimer ""
    # The `after idle` of SweepForeign, "" once run.
    variable SweepTimer ""
    # full JID -> the `after` of its AwaitExpired, while one is due.
    variable AwaitTimers -array {}
    # When this module was made (clock microseconds): a pending row of ours
    # stamped before it is a previous run's (Resend).
    variable Started 0
    # bare JID -> 1: a contact whose messages carried OTR's whitespace tag
    # offering v3 (WhitespaceOffer), kept in module_state `tagged`.
    variable Tagged

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set store [$client store]
        set accountId [$client account_id]
        set Chats [dict create]
        set Started [tacky::clock microseconds]
        set Tagged [dict create]
        $client ask answer secret otr [mymethod claimsArchived]
        $client bus subscribe $self installation:<Setting> [mymethod OnInstallationSetting]
        $client ask answer offArchive otr [list string equal otr]
        $client ask answer rowFields otr [mymethod AskRowFields]
        $client ask answer offersSecret otr [mymethod capable]
        $client ask answer secretChats otr [mymethod chats]
        $client ask answer secretRow otr [mymethod AskSecretRow]
        $self LoadChats
        # The rows a 0.8.1 store filed in a secret chat that are not OTR's
        # leave it once the store is up (SweepForeign).
        if {[dict size $Chats]} { set SweepTimer [tacky::clock after idle [mymethod SweepForeign]] }
        if {[$self Enabled]} {
            foreach f $::tacky::xmpp::client::otr::NS_CAPS { $client caps addFeature $f }
        }
    }

    destructor {
        catch {$client ask forget otr}
        catch {$client bus unsubscribe $self}
        if {$ExpireTimer ne ""} { tacky::clock after cancel $ExpireTimer }
        foreach t [array names AwaitTimers] { tacky::clock after cancel $AwaitTimers($t) }
        if {$SweepTimer ne ""} { tacky::clock after cancel $SweepTimer }
        dict for {jid c} $Chats {
            if {[dict get $c s] ne ""} { catch {::tacky::xmpp::otr::close [dict get $c s]} }
        }
        if {$Key ne ""} { catch {::tacky::otr::dsa_free $Key} }
    }

    # =====================================================================
    # Persistence and the key
    # =====================================================================

    method Fresh {} {
        dict create s "" pending 0 awaiting 0 ended "" fp "" known 0 armed 0 fpchanged 0 asked 0 \
            since 0 waitgen 0
    }

    method LoadChats {} {
        $self LoadTagged
        set text ""
        catch {set text [$store module_get_text $accountId \
            $::tacky::xmpp::client::otr::MODULE $::tacky::xmpp::client::otr::KEY_CHATS]}
        set fps {}
        catch {set fps [$store module_get_text $accountId \
            $::tacky::xmpp::client::otr::MODULE $::tacky::xmpp::client::otr::KEY_FPS]}
        if {[catch {dict size $fps}]} { set fps {} }
        foreach jid $text {
            set c [dict merge [$self Fresh] {known 1}]
            if {[dict exists $fps $jid]} {
                lassign [dict get $fps $jid] fp changed
                dict set c fp $fp
                dict set c fpchanged [expr {$changed eq "1"}]
            }
            dict set Chats $jid $c
        }
    }

    # Every known secret chat's non-OTR rows moved to the archive table
    # (messagestore archiveForeign: hidden from its page, preview and
    # counts, nothing deleted); a row that changed is said again.
    method SweepForeign {} {
        set SweepTimer ""
        dict for {jid c} $Chats {
            if {![catch {$client message messagestore archiveForeign $jid} n] && $n > 0} {
                jlog inform "OTR: $n rows that were not OTR's left the secret chat $jid"
                catch {$client chatlist EmitEntry $jid}
            }
        }
    }

    method LoadTagged {} {
        set text ""
        catch {set text [$store module_get_text $accountId \
            $::tacky::xmpp::client::otr::MODULE $::tacky::xmpp::client::otr::KEY_TAGGED]}
        foreach bare $text { dict set Tagged $bare 1 }
    }

    # A contact's message carried the v3 whitespace tag: remembered once,
    # and the chat-list row said again for its otr_tagged.
    method NoteTagged {bare} {
        if {[dict exists $Tagged $bare]} return
        dict set Tagged $bare 1
        $store commit [list [::tacky::core::storage::op_module_put_text $accountId \
            $::tacky::xmpp::client::otr::MODULE $::tacky::xmpp::client::otr::KEY_TAGGED \
            [lsort [dict keys $Tagged]]]]
        catch {$client chatlist EmitEntry $bare}
    }

    method tagged {bare} {
        catch {set bare [jid norm [jid bare $bare]]}
        dict exists $Tagged $bare
    }

    # The contact's online full JIDs whose caps carry urn:xmpp:otr:0
    # (XEP-0378), best first as Ranked orders them.
    method CapableResources {bare} {
        set bare [jid norm [jid bare $bare]]
        if {[catch {$client presence resources -jid $bare} rs]} { return {} }
        set out {}
        foreach full [$self Ranked $bare] {
            if {[catch {jid resource $full} resource] || $resource eq ""} continue
            set info [dict getdef [dict getdef $rs $resource {}] client {}]
            set feats [dict getdef $info features {}]
            foreach f $::tacky::xmpp::client::otr::NS_CAPS {
                if {$f in $feats} { lappend out $full; break }
            }
        }
        return $out
    }

    # A contact with a device online announcing OTR (ChatEntry.otr_capable).
    method capable {bare} {
        if {![$self Enabled]} { return 0 }
        expr {[llength [$self CapableResources $bare]] > 0}
    }

    # The chats the user started or accepted, a request on one of them
    # included; a first request is this run's only.
    method SaveChats {} {
        set keep {}
        set fps {}
        dict for {jid c} $Chats {
            if {![dict get $c known]} continue
            lappend keep $jid
            if {[dict get $c fp] ne "" || [dict get $c fpchanged]} {
                dict set fps $jid [list [dict get $c fp] [dict get $c fpchanged]]
            }
        }
        $store commit [list [::tacky::core::storage::op_module_put_text $accountId \
            $::tacky::xmpp::client::otr::MODULE $::tacky::xmpp::client::otr::KEY_CHATS $keep] \
            [::tacky::core::storage::op_module_put_text $accountId \
            $::tacky::xmpp::client::otr::MODULE $::tacky::xmpp::client::otr::KEY_FPS $fps]]
    }

    # A known chat's fingerprint or hold moved: saved (KEY_FPS).
    method SaveFp {jid fp changed} {
        if {![dict exists $Chats $jid] || ![dict get $Chats $jid known]} return
        if {$fp ne [dict get $Chats $jid fp] || $changed != [dict get $Chats $jid fpchanged]} {
            $self SaveChats
        }
    }

    # The installation setting otr_enabled: "0" turns the module off, unset
    # or anything else is on.
    method Enabled {} {
        if {![::tacky::core::build::has otr]} { return 0 }
        set v ""
        catch {set v [tacky_setting_get $client otr_enabled 1]}
        expr {$v ne "0"}
    }

    # The installation setting changed (installation.tcl SettingChanged):
    # otr_enabled turned to 0 ends every live session as `end` does (TLV 1
    # to an encrypted peer), so none goes on sending while the peer's
    # replies, no longer claimed (OnMessage), become the ordinary chat's
    # foreign-encryption notice. Send, edit, retract, SMP and `accept` are
    # refused while it is 0 ({OTR REFUSED disabled}).
    method OnInstallationSetting {args} { $self OnSetting [dict get $args -key] [dict get $args -value] }
    method OnSetting {key value} {
        if {$key ne "otr_enabled"} return
        if {[$self Enabled]} {
            foreach f $::tacky::xmpp::client::otr::NS_CAPS { $client caps addFeature $f }
            return
        }
        foreach f $::tacky::xmpp::client::otr::NS_CAPS { $client caps removeFeature $f }
        set live {}
        dict for {jid c} $Chats {
            if {[dict get $c armed] || [$self StateOf $jid] eq "encrypted"} { lappend live $jid }
        }
        foreach jid $live {
            set s [dict get $Chats $jid s]
            if {$s ne "" && [$self StateOf $jid] eq "encrypted"} {
                $self WireAll $jid [::tacky::xmpp::otr::disconnect $s]
            }
            $self DropSession $jid
            dict set Chats $jid ended us
            dict set Chats $jid awaiting 0
            dict set Chats $jid armed 0
            $self EmitState $jid
        }
    }

    method EnsureKey {} {
        if {$Key ne ""} return
        # A read that fails raises: a key is made only where the store said
        # there is none, never over one it could not read (the device's
        # long-term identity, which its peers have verified).
        set row [$store otr_key $accountId]
        if {$row ne "" && [dict get $row dsa_private] ne ""
                && ![catch {::tacky::otr::dsa_import [dict get $row dsa_private]} h]} {
            set Key $h
        } else {
            set Key [::tacky::otr::dsa_generate]
            $store commit [list [::tacky::core::storage::op_otr_key_put $accountId \
                [::tacky::otr::dsa_export $Key] [tacky::clock seconds]]]
            jlog debug "OTR: made this device's long-term key"
        }
        set tag ""
        catch {set tag [$store module_get_text $accountId \
            $::tacky::xmpp::client::otr::MODULE $::tacky::xmpp::client::otr::KEY_TAG]}
        if {[::tacky::xmpp::isint $tag] && $tag >= 0x100} { set InstanceTag $tag }
    }

    # The engine session of a chat, made on first use with the account's
    # key and instance tag; -accept 0 unless the user armed it (`start`,
    # `accept`): an offer to a chat with no session is held, a request.
    method Session {jid} {
        set s [dict get $Chats $jid s]
        if {$s ne ""} { return $s }
        $self EnsureKey
        set s [::tacky::xmpp::otr::new -key $Key -tag $InstanceTag \
            -accept [dict get $Chats $jid armed]]
        if {$InstanceTag == 0} {
            set InstanceTag [dict get [::tacky::xmpp::otr::describe $s] tag]
            $store commit [list [::tacky::core::storage::op_module_put_text $accountId \
                $::tacky::xmpp::client::otr::MODULE $::tacky::xmpp::client::otr::KEY_TAG $InstanceTag]]
        }
        dict set Chats $jid s $s
        return $s
    }

    method DropSession {jid} {
        set s [dict get $Chats $jid s]
        if {$s ne ""} { catch {::tacky::xmpp::otr::close $s} }
        dict set Chats $jid s ""
    }

    # =====================================================================
    # Fingerprints and trust
    # =====================================================================

    method FingerprintRow {bare fp} {
        foreach row [$store otr_fingerprints $accountId $bare] {
            if {[dict get $row fingerprint] eq $fp} { return $row }
        }
        return ""
    }

    method TrustOf {jid fp} {
        if {$fp eq ""} { return untrusted }
        set row ""
        catch {set row [$self FingerprintRow [jid bare $jid] $fp]}
        if {$row eq ""} { return untrusted }
        return [::tacky::xmpp::client::otr::trust_name [dict get $row trust]]
    }

    # The peer's fingerprint as seen now: a known one keeps its trust and
    # first-seen stamp unless $trust says otherwise (rule 3).
    method RecordFingerprint {jid fp {trust ""}} {
        if {$fp eq ""} return
        set bare [jid bare $jid]
        set now [tacky::clock seconds]
        set first $now
        set row [$self FingerprintRow $bare $fp]
        if {$row ne ""} {
            set first [dict get $row first_seen_ts]
            set was [::tacky::xmpp::client::otr::trust_name [dict get $row trust]]
            if {$trust eq ""} { set trust $was }
            if {$trust eq "manual" && $was eq "smp"} { set trust smp }
        }
        if {$trust eq ""} { set trust untrusted }
        $store commit [list [::tacky::core::storage::op_otr_fingerprint_put $accountId \
            $bare $fp $trust $first $now]]
        dict set Chats $jid fp $fp
    }

    # Whether $fp is not trusted for the bare JID of $jid while another of
    # its fingerprints is (smp or manual).
    method OtherKeyTrusted {jid fp} {
        if {[$self TrustOf $jid $fp] ne "untrusted"} { return 0 }
        set rows {}
        catch {set rows [$store otr_fingerprints $accountId [jid bare $jid]]}
        foreach row $rows {
            if {[dict get $row fingerprint] eq $fp} continue
            set t [::tacky::xmpp::client::otr::trust_name [dict get $row trust]]
            if {$t in {smp manual}} { return 1 }
        }
        return 0
    }

    method PeerFp {jid} {
        if {![dict exists $Chats $jid]} { return "" }
        set s [dict get $Chats $jid s]
        if {$s ne ""} {
            set fp [dict get [::tacky::xmpp::otr::describe $s] fingerprint]
            if {$fp ne ""} { return $fp }
        }
        return [dict get $Chats $jid fp]
    }

    # =====================================================================
    # State
    # =====================================================================

    method StateOf {jid} {
        if {![dict exists $Chats $jid]} { return plaintext }
        set c [dict get $Chats $jid]
        if {[dict get $c pending]} { return pending }
        if {[dict get $c ended] ne ""} { return finished }
        set s [dict get $c s]
        if {$s eq ""} { return plaintext }
        set es [::tacky::xmpp::otr::state $s]
        if {$es eq "encrypted"} { return encrypted }
        if {$es eq "finished"} { return finished }
        return [expr {[dict get $c awaiting] ? "awaiting" : "plaintext"}]
    }

    method StateReply {jid} {
        set fp [$self PeerFp $jid]
        set ssid ""
        set bold ""
        set smp none
        set question ""
        set state [$self StateOf $jid]
        if {$state eq "encrypted"} {
            set d [::tacky::xmpp::otr::describe [dict get $Chats $jid s]]
            set ssid [dict get $d ssid]
            set bold [dict get $d ssid_bold]
            # Where SMP stands, so a host that missed the <Smp> (a page
            # reloaded) still finds a question waiting for its answer.
            switch -- [dict get $d smp] {
                expect1 {}
                asked { set smp asked; set question [dict get $d smp_question] }
                default { set smp running }
            }
        }
        set by [expr {[dict exists $Chats $jid] && $state eq "finished" ? [dict get $Chats $jid ended] : ""}]
        dict create state $state \
            fingerprint [::tacky::xmpp::client::otr::format_fingerprint $fp] \
            emoji [::tacky::xmpp::client::otr::emoji_of $fp] \
            trust [$self TrustOf $jid $fp] ssid $ssid ssid_bold $bold by $by \
            fingerprint_changed [$self FpChanged $jid] smp $smp smp_question $question
    }

    method FpChanged {jid} {
        expr {[dict exists $Chats $jid] && [dict get $Chats $jid fpchanged]}
    }

    method EmitState {jid} {
        set r [$self StateReply $jid]
        $client emit otr <State> -jid $jid -state [dict get $r state] \
            -fingerprint [dict get $r fingerprint] -emoji [dict get $r emoji] \
            -trust [dict get $r trust] -ssid [dict get $r ssid] \
            -ssid_bold [dict get $r ssid_bold] -by [dict get $r by] \
            -fingerprint_changed [dict get $r fingerprint_changed] \
            -smp [dict get $r smp] -smp_question [dict get $r smp_question]
        $client chatlist EmitEntry $jid
    }

    method entryState {jid} {
        set fp [$self PeerFp $jid]
        dict create state [$self StateOf $jid] trust [$self TrustOf $jid $fp] \
            peer [jid bare $jid] resource [jid resource $jid] \
            fingerprint_changed [$self FpChanged $jid] \
            since [expr {[dict exists $Chats $jid] ? [dict get $Chats $jid since] : 0}]
    }

    # A secret chat's row in the list of chats. One with nothing said yet is
    # dated by when it was started, accepted or asked for, so it is listed
    # among the newest and not at the foot of the list, where neither the one
    # who started it nor the one asked would find it.
    method AskSecretRow {jid} {
        if {![$self isSecretChat $jid]} { return "" }
        set st [$self entryState $jid]
        dict create source secret kind secret peer [jid norm [jid bare $jid]] \
            otr_state [dict get $st state] otr_trust [dict get $st trust] \
            otr_fingerprint_changed [dict get $st fingerprint_changed] last_activity [dict get $st since]
    }

    # Whether a contact announced OTR: a device online with urn:xmpp:otr:0 in
    # its caps (capable), or a message of theirs that carried OTR's whitespace
    # tag (tagged).
    method AskRowFields {chats online} {
        set out {}
        foreach chat $chats {
            if {[string first / $chat] >= 0 || [string first @ $chat] < 0 || [string match {*\?join} $chat]} continue
            set fields {}
            if {[dict exists $online $chat] && [$self capable $chat]} { dict set fields otr_capable 1 }
            if {[dict size $Tagged] && [$self tagged $chat]} { dict set fields otr_tagged 1 }
            if {$fields ne ""} { lappend out $chat $fields }
        }
        return $out
    }

    method isSecretChat {jid} {
        dict exists $Chats $jid
    }

    method chats {} {
        dict keys $Chats
    }

    # =====================================================================
    # The wire (XEP-0364)
    # =====================================================================

    method Wire {jid body {id ""} {silent 0}} {
        if {$id eq ""} { set id otr[incr Seq]-[tacky::clock microseconds] }
        $client write [j message -to $jid -type chat -id $id {
            # Sent quietly (hints-0.md): the marker beside the OTR body,
            # which no server can read.
            if {$silent} { j silent -ns $::tacky::xmpp::client::otr::NS_OWN_HINTS }
            j body -body $body
            j encryption -ns $::tacky::xmpp::client::otr::NS_EME \
                -namespace $::tacky::xmpp::client::otr::NS_OTR
            foreach hint $::tacky::xmpp::client::otr::HINTS {
                j $hint -ns $::tacky::xmpp::client::otr::NS_HINTS
            }
            j private -ns $::tacky::xmpp::client::otr::NS_CARBONS
            # No push for any of it (hints-0.md, kind otr): a push
            # would tell the account's push service, and through it the
            # platform's, when a secret chat talks. A device asleep reads
            # it when its stream resumes.
            j no-push -ns $::tacky::xmpp::client::otr::NS_OWN_HINTS -kind otr
        }]
    }

    method WireAll {jid bodies} {
        foreach b $bodies { $self Wire $jid $b }
    }

    # =====================================================================
    # Inbound
    # =====================================================================

    # Whether a full JID may have a secret chat at all, or why not: muc (a
    # room, one of its occupants, a bookmark), bare_jid, self.
    method RefusalFor {jid} {
        if {[string match {*\?join} $jid]} { return muc }
        if {[catch {jid explode $jid e}]} { return bare_jid }
        set bare [jid norm [jid bare $jid]]
        if {$bare eq [$client bare]} { return self }
        if {![catch {$client muc is_joined -jid $bare} joined] && $joined} { return muc }
        if {![catch {$client message IsKnownRoom $bare} known] && $known} { return muc }
        if {[jid resource $jid] eq ""} { return bare_jid }
        return ""
    }

    # A contact: a roster subscription, or a chat we have with the bare JID.
    method KnownPeer {jid} {
        set bare [jid norm [jid bare $jid]]
        set sub ""
        catch {set sub [$client roster subscription -jid $bare]}
        if {$sub ni {"" none}} { return 1 }
        set n 0
        catch {set n [$client message messagestore count $bare]}
        return [expr {$n > 0}]
    }

    # From client.tcl's message chain, before omemo and message: 1 when the
    # stanza is OTR's, whatever came of it.
    method OnMessage {stanza} {
        if {[dict get $stanza tag] ne "message"} { return 0 }
        if {![$self Enabled]} { return 0 }
        # The server's bounce of what we sent a device whose key exchange
        # we await (our query or our key, echoed, or with no body at all):
        # the device is gone, said and the wait over, rather than "waiting
        # for their device" for good. A bounce
        # echoing other text is the ordinary chat's.
        set body [xsearch $stanza body -get body]
        if {[xsearch $stanza -get @type] eq "error"
                && ($body eq "" || [::tacky::xmpp::client::otr::is_otr_body $body])} {
            set from [xsearch $stanza -get @from]
            if {$from ne "" && [dict exists $Chats $from]
                    && [$self StateOf $from] eq "awaiting"} {
                $self Unanswered $from $::tacky::xmpp::client::otr::BOUNCE_TEXT
                return 1
            }
        }
        if {![::tacky::xmpp::client::otr::is_otr_body $body]} {
            $self WhitespaceOffer $stanza $body
            return 0
        }
        set from [xsearch $stanza -get @from]
        set type_ [xsearch $stanza -get @type]
        if {![catch {$client IsCarbon} carbon] && $carbon ne ""} {
            jlog debug "OTR drop: $carbon carbon with an OTR body"
            return 1
        }
        if {$type_ in {groupchat headline error}} { return 1 }
        if {$from eq "" || [jid resource $from] eq ""} { return 1 }
        if {$from eq [$client cget -jid]} { return 1 }
        if {[$self RefusalFor $from] ne ""} { return 1 }
        set known [dict exists $Chats $from]
        # From a device we have no secret chat with, only a contact's offer
        # (a query or a D-H Commit) is ours: it opens a request. Anything
        # else -- a stranger's offer, a data message, an error or a fragment
        # -- goes on down the chain as it did before secret chats (the
        # stranger rule, the foreign-encryption notice), so nothing a peer
        # sent vanishes unseen and no flood becomes a list of entries.
        if {!$known && (![$self KnownPeer $from]
                || ![::tacky::xmpp::client::otr::opens_session $body])} {
            return 0
        }
        $self Receive $from $body [xsearch $stanza -get @id] [IsSilent $stanza]
        return 1
    }

    # A plaintext message with OTR's whitespace tag offering version 3 from
    # a contact's device: the contact is remembered as speaking OTR
    # (`tagged`), and from a device we have no secret chat with it is a
    # pending request, the message itself left to the ordinary chat.
    method WhitespaceOffer {stanza body} {
        set tag [::tacky::xmpp::otr::whitespace_tag $body]
        if {$tag eq "" || ![dict get $tag offers3]} return
        set from [xsearch $stanza -get @from]
        if {[xsearch $stanza -get @type] in {groupchat headline error}} return
        if {![catch {$client IsCarbon} carbon] && $carbon ne ""} return
        if {$from eq "" || [jid resource $from] eq ""} return
        if {[$self RefusalFor $from] ne "" || ![$self KnownPeer $from]} return
        $self NoteTagged [jid norm [jid bare $from]]
        if {[dict exists $Chats $from]} return
        $self Receive $from "?OTRv3?"
    }

    # The chat becomes a pending request: whatever it was stays beside it
    # (known, ended, fp) for `decline` to fall back to.
    method Request {jid} {
        set bare [jid norm [jid bare $jid]]
        set all {}
        dict for {j c} $Chats {
            if {$j ne $jid && [dict get $c pending]} { lappend all [list $j [dict get $c asked]] }
        }
        set all [lsort -integer -index 1 $all]
        set peer {}
        foreach e $all {
            if {[jid norm [jid bare [lindex $e 0]]] eq $bare} { lappend peer $e }
        }
        while {[llength $peer] >= $::tacky::xmpp::client::otr::REQUESTS_PER_PEER} {
            set j [lindex $peer 0 0]
            set peer [lrange $peer 1 end]
            set all [lsearch -all -inline -exact -index 0 -not $all $j]
            $self DropRequest $j
        }
        while {[llength $all] >= $::tacky::xmpp::client::otr::REQUESTS_MAX} {
            $self DropRequest [lindex $all 0 0]
            set all [lrange $all 1 end]
        }
        dict set Chats $jid pending 1
        dict set Chats $jid asked [tacky::clock milliseconds]
        dict set Chats $jid since [tacky::clock microseconds]
        if {$ExpireTimer eq ""} {
            set ExpireTimer [tacky::clock after $::tacky::xmpp::client::otr::REQUEST_TTL_MS [mymethod ExpireRequests]]
        }
        set name ""
        catch {set name [$client author ResolveBareName [jid bare $jid]]}
        if {$name eq [jid bare $jid]} { set name "" }
        $client emit otr <Request> -jid $jid -name $name
    }

    # Every request unanswered for REQUEST_TTL_MS dropped as `decline`
    # drops one; the timer set again for the next one due. NOW (clock
    # milliseconds) for the tests.
    method ExpireRequests {{now ""}} {
        if {$now eq ""} { set now [tacky::clock milliseconds] }
        if {$ExpireTimer ne ""} { tacky::clock after cancel $ExpireTimer }
        set ExpireTimer ""
        set ttl $::tacky::xmpp::client::otr::REQUEST_TTL_MS
        set due {}
        set next ""
        dict for {j c} $Chats {
            if {![dict get $c pending]} continue
            set at [expr {[dict get $c asked] + $ttl}]
            if {$at <= $now} {
                lappend due $j
            } elseif {$next eq "" || $at < $next} {
                set next $at
            }
        }
        foreach j $due {
            if {[dict exists $Chats $j] && [dict get $Chats $j pending]} { $self DropRequest $j }
        }
        if {$next ne ""} {
            set ExpireTimer [tacky::clock after [expr {max(1, $next - $now)}] [mymethod ExpireRequests]]
        }
    }

    # A request dropped (`decline`): its session and the offer it held go;
    # a chat the user once had stays as it was, a first request goes.
    method DropRequest {jid} {
        $self DropSession $jid
        if {[dict get $Chats $jid known]} {
            dict set Chats $jid pending 0
            dict set Chats $jid armed 0
            $self EmitState $jid
            return
        }
        dict unset Chats $jid
        $client chatlist EmitEntry $jid
    }

    # One body through the engine, with every side effect. A chat the
    # user has not armed holds whatever offer arrives (Session -accept 0),
    # so what makes a request is the engine's word on the reassembled
    # message (`offer`), not the body's first characters; a body that
    # offers nothing leaves a chat as it was.
    method Receive {jid body {id ""} {silent 0}} {
        set fresh [expr {![dict exists $Chats $jid]}]
        if {$fresh} { dict set Chats $jid [$self Fresh] }
        set before [$self StateOf $jid]
        set fpBefore [$self PeerFp $jid]
        if {[catch {$self Session $jid} s]} {
            jlog warn "OTR: no session for a secret chat: $s"
            if {$fresh} { dict unset Chats $jid }
            return
        }
        set r [::tacky::xmpp::otr::receive $s $body]
        $self WireAll $jid [dict get $r send]
        if {[dict get $r state] eq "encrypted"} {
            dict set Chats $jid awaiting 0
            dict set Chats $jid ended ""
            # Another key than the one this chat last saw: no trust carries
            # over (rule 3), and nothing more goes to it until the user
            # has seen the change (FpChanged).
            # A chat that holds no fingerprint (a restart, another resource
            # of the JID) asks the store: a key neither SMP- nor manually
            # trusted where another of the JID is, is a change too.
            set fp [dict get [::tacky::xmpp::otr::describe $s] fingerprint]
            set was [dict get $Chats $jid fp]
            set heldBefore [dict get $Chats $jid fpchanged]
            if {$fp ne "" && $fp ne $was
                    && ($was ne "" || [$self OtherKeyTrusted $jid $fp])} {
                dict set Chats $jid fpchanged 1
                jlog warn "OTR: the fingerprint of $jid changed"
            }
            $self RecordFingerprint $jid $fp
            $self SaveFp $jid $was $heldBefore
        } elseif {[llength [dict get $r send]] && [dict get $r status] ne "error"
                && [dict get $Chats $jid armed]} {
            dict set Chats $jid awaiting 1
            dict set Chats $jid ended ""
        }
        switch -- [dict get $r status] {
            plaintext {
                # Only what the session decrypted is the peer's: a ?OTR body
                # that is none of the protocol's comes out unencrypted, and
                # anyone on the path can write one. It is dropped. What a
                # decrypted message corrects or retracts, and its own id,
                # are its TLVs' (TLV_*), never the stanza's elements.
                if {[dict get $r encrypted]} {
                    set text [dict get $r text]
                    set replaceId ""
                    set retractId ""
                    foreach tlv [dict get $r tlvs] {
                        lassign $tlv type value
                        set value [encoding convertfrom -profile replace utf-8 $value]
                        if {$type == $::tacky::xmpp::client::otr::TLV_ID} {
                            set id $value
                        } elseif {$type == $::tacky::xmpp::client::otr::TLV_REPLACE} {
                            set replaceId $value
                        } elseif {$type == $::tacky::xmpp::client::otr::TLV_RETRACT} {
                            set retractId $value
                        }
                    }
                    if {$retractId ne ""} {
                        $self ApplyPeerRetract $jid $retractId
                    } elseif {$replaceId ne "" && [$self ApplyPeerEdit $jid $replaceId $text]} {
                    } elseif {$text ne ""} {
                        $self StoreInbound $jid $text $id $silent
                    }
                }
            }
            error {
                if {[llength [dict get $r send]]} {
                    set text "an unreadable encrypted message arrived; the peer was told"
                } else {
                    set text [dict get $r text]
                    if {$text eq ""} { set text "the peer reported an OTR error" }
                    $self FailPending $jid
                }
                $client emit otr <Error> -jid $jid -text $text
            }
        }
        set smp [dict get $r smp]
        if {$smp ne ""} { $self OnSmp $jid $smp }
        if {[dict get $r ended]} {
            # The session is over: it answers no further offer on its own.
            dict set Chats $jid ended peer
            dict set Chats $jid awaiting 0
            dict set Chats $jid armed 0
            $self DropSession $jid
        }
        set requested 0
        if {[dict get $r offer] && ![dict get $Chats $jid pending]} {
            $self Request $jid
            set requested 1
        }
        if {$fresh && !$requested} {
            # A first contact that offered nothing to hold (a query for
            # versions we do not speak, a commit that does not parse): no
            # request, no entry.
            $self DropSession $jid
            dict unset Chats $jid
            return
        }
        if {$requested} { $client chatlist EmitEntry $jid }
        if {$requested || $before ne [$self StateOf $jid] || [dict get $r changed]
                || $fpBefore ne [$self PeerFp $jid]} {
            $self EmitState $jid
        }
    }

    method OnSmp {jid smp} {
        set phase [dict get $smp event]
        if {$phase eq "succeeded"} {
            set held [dict get $Chats $jid fpchanged]
            set was [dict get $Chats $jid fp]
            $self RecordFingerprint $jid [$self PeerFp $jid] smp
            dict set Chats $jid fpchanged 0
            $self SaveFp $jid $was $held
        }
        $client emit otr <Smp> -jid $jid -phase $phase -question [dict get $smp question]
        # <State> carries where SMP stands (smp, smp_question) besides the
        # trust an SMP success changes.
        $self EmitState $jid
    }

    # The decrypted text as a row of the secret chat, stored straight
    # through the message store and announced as message.tcl announces its
    # own (HandleInsertion: <New>, <Tail>, the chat list, the alert). The
    # stanza id is the row's origin_id: the sender's own id for it, which a
    # later <replace/> or <retract/> names.
    method StoreInbound {jid text {id ""} {silent 0}} {
        set msg [dict create \
            timestamp [tacky::clock microseconds] \
            chat_jid $jid \
            from_jid [jid norm [jid bare $jid]] \
            from_resource [jid resource $jid] \
            body $text \
            server_id "" own_id "" origin_id $id \
            reply_id "" reply_to "" \
            raw_xml "" \
            server_status "" \
            encryption otr \
            sender_fp [$self PeerFp $jid] \
            fail_reason "" \
            silent $silent]
        set result [$client message messagestore store [list $msg]]
        $client message HandleInsertion $jid [dict get $result inserted]
    }

    # The peer's own row a correction or retraction may touch.
    method PeerRow {jid targetId} {
        if {$targetId eq ""} { return "" }
        set row ""
        catch {set row [$client message messagestore rowByTarget $jid $targetId]}
        if {$row eq "" || [dict get $row kind] ne "message"} { return "" }
        if {[dict get $row own_id] ne "" || [dict get $row from_jid] ne [jid norm [jid bare $jid]]} {
            return ""
        }
        return $row
    }

    method ApplyPeerEdit {jid targetId text} {
        set row [$self PeerRow $jid $targetId]
        if {$row eq "" || $text eq ""} { return 0 }
        set ts [$client message messagestore applyEdit $jid $targetId $text "" \
            [tacky::clock microseconds] [dict create encryption otr sender_fp [$self PeerFp $jid]]]
        if {$ts ne ""} { $client message EmitMessagePatch $jid $ts }
        return 1
    }

    method ApplyPeerRetract {jid targetId} {
        set row [$self PeerRow $jid $targetId]
        if {$row eq ""} return
        set ts [$client message messagestore applyRetract $jid $targetId]
        if {$ts ne ""} { $client message EmitRetracted $jid $ts }
    }

    method FailPending {jid} {
        foreach row [$client message messagestore pendingSends otr $jid] {
            $client message MarkOutgoingFailed $jid [dict get $row own_id] otr
        }
    }

    # An archived message (message.tcl Classify): an OTR body is a secret
    # chat's, whose keys are gone, and is never stored in the ordinary chat.
    # Only what the engine owns is one: a person's text that happens to
    # begin with "?OTR" is kept.
    method claimsArchived {node} {
        if {![::tacky::core::build::has otr]} { return 0 }
        # The body first: the setting is a store read, and nearly no body
        # is OTR's.
        if {![::tacky::xmpp::client::otr::engine_body [xsearch $node body -get body]]} { return 0 }
        $self Enabled
    }

    # =====================================================================
    # Outbound (routed here by message.tcl)
    # =====================================================================

    method RefuseWrite {what} {
        return -code error -errorcode {OTR REFUSED secret} \
            "$what is not available in a secret chat: OTR carries text only"
    }

    # A write message.tcl routed here for a chat that holds a secret chat's
    # rows and is none now: refused as RefuseWrite refuses, never sent by
    # the ordinary path (rule 1).
    method RefuseOutside {jid} {
        if {[dict exists $Chats $jid]} return
        return -code error -errorcode {OTR REFUSED secret} \
            "$jid held a secret chat: nothing is sent to it outside one"
    }

    # send -chat JID -body TEXT: the row first (rule 1), then the wire.
    method Send {args} {
        array set opts {-forward "" -silent 0}
        array set opts $args
        set silent [expr {[string is true -strict $opts(-silent)] && $opts(-silent) ? 1 : 0}]
        foreach o {-location -sticker} {
            if {[info exists opts($o)] && $opts($o) ne ""} { $self RefuseWrite "a [string range $o 1 end]" }
        }
        set jid $opts(-chat)
        $self RefuseOutside $jid
        set body $opts(-body)
        set ts [tacky::clock microseconds]
        set oid $ts
        set state [$self StateOf $jid]
        set bodies {}
        set err ""
        set reason otr
        set code {OTR NOT_ENCRYPTED}
        if {![$self Enabled]} {
            set err "secret chats are turned off (otr_enabled 0)"
            set code {OTR REFUSED disabled}
        } elseif {[$self FpChanged $jid]} {
            set err "the fingerprint of $jid changed: verify it first"
            set reason otr_fingerprint_changed
            set code {OTR FINGERPRINT_CHANGED}
        } elseif {$state eq "encrypted"} {
            if {[catch {::tacky::xmpp::otr::send [$self Session $jid] $body \
                    [list [::tacky::xmpp::client::otr::id_tlv $::tacky::xmpp::client::otr::TLV_ID $oid]]} bodies]} {
                set err $bodies
                set bodies {}
            }
        } else {
            set err "the secret chat is $state, not encrypted"
        }
        set ok [expr {$err eq ""}]
        set me [$client cget -jid]
        # A fingerprint (hex) is a string, never an expr result (one of
        # digits and an E would come out as a number).
        set senderFp ""
        if {$ok} { set senderFp [$self PeerFp $jid] }
        set msg [dict create \
            timestamp $ts \
            chat_jid $jid \
            from_jid [jid norm [jid bare $me]] \
            from_resource [jid resource $me] \
            body $body \
            server_id "" own_id $oid origin_id $oid \
            reply_id "" reply_to "" \
            raw_xml "" \
            server_status [expr {$ok ? "pending" : "failed"}] \
            encryption otr \
            sender_fp $senderFp \
            fail_reason [if {!$ok} {string cat $reason}] \
            silent $silent]
        set result [$client message messagestore store [list $msg]]
        $client message HandleInsertion $jid [dict get $result inserted] 1
        if {!$ok} {
            return -code error -errorcode $code $err
        }
        $self WireBodies $jid $oid $bodies 1 $silent
        return $ts
    }

    # The bodies of one row (`row` 1) or of a correction or retraction (0):
    # the first carries the id, so the SM ack confirms a row as it confirms
    # any other send. On a stream without SM nothing will ack it and no
    # archive keeps a copy to judge it by, so the row is settled once
    # written and never sent again on its own (Resend); a correction's
    # or retraction's id is no row's and is never marked in flight.
    method WireBodies {jid oid bodies {row 1} {silent 0}} {
        set held [expr {$row && [$client message WriteHeld]}]
        if {$held} { $client message MarkWired $oid }
        set first 1
        foreach b $bodies {
            $self Wire $jid $b [if {$first} {string cat $oid} else {string cat ""}] $silent
            set first 0
        }
        if {$row && !$held} { $client message ConfirmOwnIds [list $oid] }
    }

    method OwnRowId {jid targetTs} {
        set row ""
        catch {set row [$client message messagestore rowAt $jid $targetTs]}
        if {$row eq "" || [dict get $row kind] ne "message" || [dict get $row own_id] eq ""} {
            return ""
        }
        if {[dict get $row origin_id] ne ""} { return [dict get $row origin_id] }
        return [dict get $row own_id]
    }

    method RequireEncrypted {jid} {
        $self Known $jid
        if {![$self Enabled]} { $self Refuse disabled $jid }
        set st [$self StateOf $jid]
        if {$st ne "encrypted"} {
            return -code error -errorcode {OTR NOT_ENCRYPTED} \
                "the secret chat is $st, not encrypted"
        }
        return [$self Session $jid]
    }

    # A correction or retraction waits, as a send does, for the user to
    # see a changed fingerprint.
    method RequireSame {jid} {
        if {[$self FpChanged $jid]} {
            return -code error -errorcode {OTR FINGERPRINT_CHANGED} \
                "the fingerprint of $jid changed: verify it first"
        }
    }

    # edit -chat JID -timestamp TS -body T: the new text through the session
    # with the target in TLV_REPLACE (XEP-0308's correction, carried inside
    # OTR), then the row.
    method Edit {args} {
        array set opts $args
        set jid $opts(-chat)
        $self RefuseOutside $jid
        set targetId [$self OwnRowId $jid $opts(-timestamp)]
        if {$targetId eq ""} return
        set s [$self RequireEncrypted $jid]
        $self RequireSame $jid
        set bodies [::tacky::xmpp::otr::send $s $opts(-body) \
            [list [::tacky::xmpp::client::otr::id_tlv $::tacky::xmpp::client::otr::TLV_REPLACE $targetId]]]
        $self WireBodies $jid [tacky::clock microseconds] $bodies 0
        set ts [$client message messagestore applyEdit $jid $targetId $opts(-body) "" \
            [tacky::clock microseconds] [dict create encryption otr sender_fp [$self PeerFp $jid]]]
        if {$ts ne ""} { $client message EmitMessagePatch $jid $ts }
    }

    # retract -chat JID -timestamp TS: XEP-0424's fallback text through the
    # session with the target in TLV_RETRACT, then the tombstone.
    method Retract {args} {
        array set opts $args
        set jid $opts(-chat)
        $self RefuseOutside $jid
        set targetId [$self OwnRowId $jid $opts(-timestamp)]
        if {$targetId eq ""} return
        set s [$self RequireEncrypted $jid]
        $self RequireSame $jid
        set bodies [::tacky::xmpp::otr::send $s "This message was retracted." \
            [list [::tacky::xmpp::client::otr::id_tlv $::tacky::xmpp::client::otr::TLV_RETRACT $targetId]]]
        $self WireBodies $jid [tacky::clock microseconds] $bodies 0
        set ts [$client message messagestore applyRetract $jid $targetId]
        if {$ts ne ""} { $client message EmitRetracted $jid $ts }
    }

    # message.tcl's RetrySend for a secret chat's pending row. The user's
    # retry (`user` 1) goes through the session if it is up, and fails
    # otherwise; never the plain path. An automatic one (a fresh <Ready>)
    # never sends: a row of this run was written (the session replayed
    # what SM held onto a stream without it), so it is settled; one of a
    # previous run died with that run's session, so it fails.
    method Resend {msg} {
        set jid [dict get $msg chat_jid]
        set oid [dict get $msg own_id]
        if {![dict getdef $msg user 0]} {
            set ts [dict getdef $msg timestamp 0]
            if {[::tacky::xmpp::isint $ts] && $ts >= $Started} {
                $client message ConfirmOwnIds [list $oid]
            } else {
                $client message MarkOutgoingFailed $jid $oid otr
            }
            return
        }
        if {[$self FpChanged $jid]} {
            $client message MarkOutgoingFailed $jid $oid otr_fingerprint_changed
            return
        }
        if {![$self Enabled] || ![dict exists $Chats $jid] || [$self StateOf $jid] ne "encrypted"
                || [catch {::tacky::xmpp::otr::send [$self Session $jid] [dict get $msg body] \
                    [list [::tacky::xmpp::client::otr::id_tlv $::tacky::xmpp::client::otr::TLV_ID $oid]]} bodies]} {
            $client message MarkOutgoingFailed $jid $oid otr
            return
        }
        set row ""
        catch {set row [$client message messagestore rowByOwnId $jid $oid]}
        $self WireBodies $jid $oid $bodies 1 \
            [expr {$row ne "" && [dict getdef $row silent 0] == 1}]
    }

    # =====================================================================
    # Public API
    # =====================================================================

    method Known {jid} {
        if {![dict exists $Chats $jid]} {
            return -code error -errorcode {OTR NO_CHAT} "no secret chat with $jid"
        }
    }

    method Refuse {why jid} {
        return -code error -errorcode [list OTR REFUSED $why] "no secret chat with $jid: $why"
    }

    # The online resources of a bare JID, best first: by show, then priority.
    method Ranked {bare} {
        set out {}
        if {[catch {$client presence resources -jid $bare} res]} { return {} }
        dict for {r p} $res {
            # A presence from the bare JID itself (a room's own, a gateway's)
            # is no device: there is no full JID to speak to.
            if {$r eq ""} continue
            set show [dict getdef $p show available]
            if {$show eq "offline"} continue
            set rank [dict getdef $::tacky::xmpp::client::otr::SHOW_RANK $show 5]
            lappend out [list $r $rank [dict getdef $p priority 0]]
        }
        # lsort is stable: by priority, then by show.
        set out [lsort -integer -decreasing -index 2 $out]
        set out [lsort -integer -index 1 $out]
        lmap e $out { string cat $bare / [lindex $e 0] }
    }

    tackymethod start {args} {
        set jid [dict get $args -jid]
        if {![$self Enabled]} { $self Refuse disabled $jid }
        if {[jid resource $jid] eq "" && ![string match {*\?join} $jid]} {
            set why [$self RefusalFor $jid/x]
            if {$why ne ""} { $self Refuse $why $jid }
            # A device that announces OTR first (urn:xmpp:otr:0): the
            # most available one may be a client that would show the
            # query as text.
            set bare [jid norm [jid bare $jid]]
            set best [lindex [$self CapableResources $bare] 0]
            if {$best eq ""} { set best [lindex [$self Ranked $bare] 0] }
            if {$best eq ""} { $self Refuse offline $jid }
            set jid $best
        }
        set why [$self RefusalFor $jid]
        if {$why ne ""} { $self Refuse $why $jid }
        if {![dict exists $Chats $jid] && ![$self KnownPeer $jid]} { $self Refuse stranger $jid }
        if {[dict exists $Chats $jid] && [dict get $Chats $jid pending]} {
            return [$self accept -jid $jid]
        }
        set fresh [expr {![dict exists $Chats $jid]}]
        if {!$fresh} { $self DropSession $jid }
        set changed [$self FpChanged $jid]
        dict set Chats $jid [dict merge [$self Fresh] [dict create fp [$self PeerFp $jid] fpchanged $changed]]
        dict set Chats $jid awaiting 1
        dict set Chats $jid known 1
        dict set Chats $jid armed 1
        dict set Chats $jid since [tacky::clock microseconds]
        $self SaveChats
        $self Wire $jid [::tacky::xmpp::otr::query [$self Session $jid]]
        $self AwaitAnswer $jid
        $self EmitState $jid
        return $jid
    }

    tackymethod accept {args} {
        set jid [dict get $args -jid]
        if {![dict exists $Chats $jid] || ![dict get $Chats $jid pending]} {
            return -code error -errorcode {OTR NO_REQUEST} "no secret chat request from $jid is pending"
        }
        if {![$self Enabled]} { $self Refuse disabled $jid }
        dict set Chats $jid pending 0
        dict set Chats $jid awaiting 1
        dict set Chats $jid ended ""
        dict set Chats $jid known 1
        dict set Chats $jid armed 1
        dict set Chats $jid since [tacky::clock microseconds]
        $self SaveChats
        $self WireAll $jid [::tacky::xmpp::otr::accept [$self Session $jid]]
        $self AwaitAnswer $jid
        $self EmitState $jid
        return $jid
    }

    # The key exchange `start` or `accept` began is given AWAIT_TTL_MS to
    # finish (AwaitExpired); a later start or accept waits afresh.
    method AwaitAnswer {jid} {
        if {[info exists AwaitTimers($jid)]} { tacky::clock after cancel $AwaitTimers($jid) }
        set gen [expr {[dict get $Chats $jid waitgen] + 1}]
        dict set Chats $jid waitgen $gen
        set AwaitTimers($jid) [tacky::clock after $::tacky::xmpp::client::otr::AWAIT_TTL_MS \
            [mymethod AwaitExpired $jid $gen]]
    }

    # No answer: a chat still awaiting the wait GEN began gives up (Unanswered).
    method AwaitExpired {jid gen} {
        unset -nocomplain AwaitTimers($jid)
        if {![dict exists $Chats $jid] || [dict get $Chats $jid waitgen] != $gen} return
        if {[$self StateOf $jid] ne "awaiting"} return
        $self Unanswered $jid $::tacky::xmpp::client::otr::AWAIT_TEXT
    }

    # A key exchange that will not finish: its session goes and nothing is
    # armed (a late answer is a request, rule 2), the chat is left with no
    # session, and otr <Error> says why before the <State>.
    method Unanswered {jid text} {
        if {[info exists AwaitTimers($jid)]} {
            tacky::clock after cancel $AwaitTimers($jid)
            unset AwaitTimers($jid)
        }
        $self DropSession $jid
        dict set Chats $jid awaiting 0
        dict set Chats $jid armed 0
        $self FailPending $jid
        $client emit otr <Error> -jid $jid -text $text
        $self EmitState $jid
    }

    tackymethod decline {args} {
        set jid [dict get $args -jid]
        if {![dict exists $Chats $jid] || ![dict get $Chats $jid pending]} {
            return -code error -errorcode {OTR NO_REQUEST} "no secret chat request from $jid is pending"
        }
        $self DropRequest $jid
        return $jid
    }

    tackymethod end {args} {
        set jid [dict get $args -jid]
        $self Known $jid
        set s [dict get $Chats $jid s]
        if {$s ne "" && [$self StateOf $jid] eq "encrypted"} {
            $self WireAll $jid [::tacky::xmpp::otr::disconnect $s]
        }
        $self DropSession $jid
        dict set Chats $jid ended us
        dict set Chats $jid awaiting 0
        dict set Chats $jid pending 0
        dict set Chats $jid armed 0
        dict set Chats $jid known 1
        $self SaveChats
        $self EmitState $jid
        return finished
    }

    # End and wipe: the session ended as `end` does, then the chat's every
    # row, its draft, mute and pins here, and its entry. The fingerprint's
    # trust stays: it is the peer's, not the chat's.
    tackymethod forget {args} {
        set jid [dict get $args -jid]
        $self Known $jid
        set s [dict get $Chats $jid s]
        if {$s ne "" && [$self StateOf $jid] eq "encrypted"} {
            $self WireAll $jid [::tacky::xmpp::otr::disconnect $s]
        }
        $self DropSession $jid
        dict unset Chats $jid
        $self SaveChats
        $client message messagestore clearChat $jid
        catch {$client chatsync forgetChat $jid}
        catch {$client chatlist forgetChat $jid}
        $client emit message <Cleared> -jid $jid
        $client chatlist EmitEntry $jid
        return $jid
    }

    tackymethod state {args} {
        return [$self StateReply [dict get $args -jid]]
    }

    tackymethod fingerprint {args} {
        if {[dict exists $args -jid] && [dict get $args -jid] ne ""} {
            return [::tacky::xmpp::client::otr::format_fingerprint [$self PeerFp [dict get $args -jid]]]
        }
        $self EnsureKey
        return [::tacky::xmpp::client::otr::format_fingerprint \
            [::tacky::xmpp::otr::hex [::tacky::otr::dsa_fingerprint $Key]]]
    }

    tackymethod verify {args} {
        set jid [dict get $args -jid]
        $self Known $jid
        set fp [$self PeerFp $jid]
        if {$fp eq ""} {
            return -code error -errorcode {OTR NO_FINGERPRINT} "no fingerprint of $jid is known yet"
        }
        # The fingerprint the user compared, which must be the one current:
        # a key exchange since may have brought another.
        set compared [string toupper [regsub -all {\s} [dict get $args -fingerprint] ""]]
        if {$compared ne $fp} {
            return -code error -errorcode {OTR FINGERPRINT_MISMATCH} \
                "the fingerprint of $jid is not the one compared: it is now [::tacky::xmpp::client::otr::format_fingerprint $fp]"
        }
        set v [expr {!![string is true -strict [dict get $args -value]]}]
        set held [dict get $Chats $jid fpchanged]
        set was [dict get $Chats $jid fp]
        $self RecordFingerprint $jid $fp [expr {$v ? "manual" : "untrusted"}]
        # The user has seen this fingerprint: a change is acknowledged.
        dict set Chats $jid fpchanged 0
        $self SaveFp $jid $was $held
        $self EmitState $jid
        return [$self TrustOf $jid $fp]
    }

    tackymethod smp_start {args} {
        set jid [dict get $args -jid]
        set s [$self RequireEncrypted $jid]
        set q [dict getdef $args -question ""]
        $self WireAll $jid [::tacky::xmpp::otr::smp_start $s [dict get $args -secret] $q]
        $client emit otr <Smp> -jid $jid -phase progress -question ""
        $self EmitState $jid
        return ""
    }

    tackymethod smp_respond {args} {
        set jid [dict get $args -jid]
        set s [$self RequireEncrypted $jid]
        if {[dict get [::tacky::xmpp::otr::describe $s] smp] ne "asked"} {
            return -code error -errorcode {OTR NO_SMP} "no SMP question from $jid is waiting"
        }
        $self WireAll $jid [::tacky::xmpp::otr::smp_respond $s [dict get $args -secret]]
        $client emit otr <Smp> -jid $jid -phase progress -question ""
        $self EmitState $jid
        return ""
    }

    tackymethod smp_abort {args} {
        set jid [dict get $args -jid]
        set s [$self RequireEncrypted $jid]
        $self WireAll $jid [::tacky::xmpp::otr::smp_abort $s]
        $client emit otr <Smp> -jid $jid -phase aborted -question ""
        $self EmitState $jid
        return ""
    }

    tackymethod resources {args} {
        return [$self Ranked [jid norm [jid bare [dict get $args -jid]]]]
    }

    tackymethod pull {args} {
        set event [string trim [dict get $args -event] <>]
        if {$event ne "State"} {
            return -code error "otr pull: event $event is not pullable"
        }
        $self EmitState [dict get $args -jid]
        return ""
    }
}
