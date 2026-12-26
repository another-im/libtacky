# tacky_ox - OpenPGP for XMPP: the account's OpenPGP key and its contacts'
# (XEP-0373) and one-to-one messages under them (XEP-0374). Since 1.5.0 (a
# part of it was in the 1.3.0 betas). The cryptography is tacky::openpgp's
# (tacky-openpgp over rPGP, WITH_OPENPGP), the XML tacky::xmpp::ox's; this
# module is the keys, the trust, PEP and the store.
#
# An optional module (client.tcl OPTIONAL): made when the account's setting
# `openpgp_enabled` is "1", gone when it is not, so that an account that did
# not ask for it loads, advertises, publishes and fetches nothing of it.
# Turned off, it takes the account's key off PEP (Leave), and so does the
# first connect of an account whose key a 1.3 beta left there.
#
# PEP (XEP-0373 4.1-4.3, 5):
#   urn:xmpp:openpgp:0:public-keys:<FPR>  item id the key's date (XEP-0082),
#       <pubkey xmlns='urn:xmpp:openpgp:0' date='…'><data>base64</data></pubkey>,
#       access model open
#   urn:xmpp:openpgp:0:public-keys        item id `current`,
#       <public-keys-list xmlns='urn:xmpp:openpgp:0'>
#         <pubkey-metadata v4-fingerprint='FPR' date='…'/></public-keys-list>,
#       access model open; other clients' keys on it are kept
#   urn:xmpp:openpgp:0:secret-key         item id `current`,
#       <secretkey xmlns='urn:xmpp:openpgp:0'>base64</secretkey>: the secret key
#       under the backup code (tacky::openpgp secret_encrypt), access model
#       whitelist; written only by `ox backup`.
# No key comes from anywhere else: no key server, no WKD, no key in a message.
#
# One key per account, on every device of ours that has OpenPGP on. It
# travels between them in the sync store's secret tier (entry
# `openpgp-secret`, docs/protocol/sync-0.md 7.4), sealed to and signed by
# devices the user verified alone, as the Matrix cross-signing seeds do. The
# secret-key node and its code are for a device with no verified sibling, and
# for other XEP-0373 clients.
#
# Public API (wire methods; schema module `ox`):
#   status                       -> OxStatus {fpr state backup}, state
#       none (no key anywhere), ready (the key here, published),
#       unpublished (here, PEP not yet in step), elsewhere (PEP lists a key
#       this device has no secret for)
#   ensure ?-new 1? ?-command?   the key made and published when the account
#       has none -> its fingerprint; refused when PEP or the sync store has
#       another device's, unless -new 1: a second key beside it, for an
#       account whose secret key is lost
#   backup ?-command?            a new backup code, the secret key under it on
#       the secret-key node -> {code CODE fpr FPR}; shown once, never kept
#   restore -code CODE ?-command?  that node opened with CODE, the key taken
#       -> its fingerprint
#   is_enabled / set_enabled -jid J ?-value 0|1?   whether a chat's messages go
#       under OpenPGP: the user's word, per one-to-one chat, never a default
#   chat_state -jid J            -> OxChatState {jid enabled sendable reason keys}
#   trust_list -jid J ?-command? -> {OxTrust ...}: J's keys as known here,
#       read again from PEP when online
#   trust -jid J -fingerprint F -state trusted|undecided|untrusted
# Events: ox <State> -fpr -state, <Enabled> -jid -value, <TrustList> -jid
#   -trustList.
#
# Trust is OMEMO's rule per fingerprint (omemo.tcl): a contact's key is used
# as it comes (setting omemo.blind_trust) until the user trusted one of that
# contact's; from then on only the trusted ones are, for sending and for
# whose signature counts (Message.untrusted_sender). An untrusted key is never
# used. Another key of our own account (another client's, on our list) is
# sent copies only when the user trusted it: the server writes that list.
# A key its holder revoked is never used again, for sending or for whose
# signature counts, though a server serve the old copy later; an expired one,
# or one without an encryption subkey, is not sent to. The rest of a contact's
# keys go on; with none left the send fails and chat_state says
# `peer_key_unusable`, <TrustList> which key (revoked, encrypts).
#
# Sending: message.tcl's own path with encryption `openpgp` (sealing mode
# asks Chosen), so replies, corrections, reactions, retractions, receipts and
# files go as an OMEMO 2 message's do, all inside the <signcrypt/>:
#   encrypt_message CHAT BODY NODES   -> {<openpgp/>}
#   encrypt_bodiless CHAT NODES ?HINT? -> <openpgp/>
#     errorcode TACKY_OMEMO_NOT_READY while a key is being read (the message
#     waits, and goes on ox:<SessionReady> -jid), TACKY_OMEMO_TERMINAL with the
#     reason in words when it cannot be sent: message.tcl's two words for any
#     encryption. Never in the clear, never under another method.
#   EnvelopeAlone, CarriesContent, DefaultPlaintext, onV2, last_left_out: what
#     message.tcl asks of a chat's encryption, as OMEMO 2 alone answers
# Rooms and rooms' private messages are not covered (XEP-0374 says nothing of
# them), nor the chat with oneself, which stays OMEMO's.
#
# Receiving: any one-to-one <openpgp/>, whatever the chat is set to:
#   OnMessage STANZA                1 when claimed (client.tcl's chain)
#   decryptForwarded NODE ?TS?      an archived one opened (message.tcl)
# It is opened with our key, must name us (for our own copy, the peer) in
# <to/>, and hold a <time/> within a day of the archive's stamp, of our own
# server's on one it held for us, or of now; what does not is the
# notice `unreadable:urn:xmpp:openpgp:0`. A signed envelope is one message, the
# one it first came as (Seen): under another id, or again on a live stream, it
# is a replay and nothing. A correction, reaction or pin counts by its signed
# <time/>, not by when it came (message.tcl ParsePatch). What asks for a sealed
# message -- an app's update, a pin, a meeting taken back, a call's answer --
# gets it from a signature by a key we use alone (`openpgp_sealed`): encrypting
# to us is open to everybody. The signature is checked against the
# sender's keys as known here; of a contact whose key is not known yet they
# are read from PEP first (a live message waits for that, over a restart too;
# an archived row is told its signer after), at most once per FETCH_GAP and never of someone who
# is no contact, whom the reading would tell that we are here. A message
# nobody known signed is shown, untrusted_sender.
#
# Internal (Delta Chat's module, which has the same key):
#   fingerprint / public / secret   "" while there is no key here
#   ensure CMD ?ONERROR?            CMD FPR once the key is here and published
#   bus ox:<Published> -fpr
#
# Storage: module_state module `ox`: `key` -> {fpr created public secret
# published stamp backup ?unasked 1?}, the keys base64, in the account's
# encrypted store (unasked: taken from the sync store, the list not read yet);
# `peer.<bare JID>` -> {at SECONDS keys {FPR {key B64 date D trust T first
# SECONDS listed 0|1 ?revoked 1?}}} (key "" for one that was revoked before it
# was ever read); `seen.<digest>` -> {TIME IDS} of each signed envelope, ours
# and theirs, the newest SEEN_MAX; `wait.<n>` -> {bare us xml}, a live
# message waiting for its signer's keys; `old` -> <FPR> ?more?, `oldpos`, `oldmute`, `oldbad` (OpenOld). The secret key leaves the store only sealed to our own
# verified devices or under the backup code; it is never logged, never in an
# event. A backup of the account holds the contacts' keys and the trust in them,
# never our secret key (backup.tcl): that has its own code. Removing the account
# removes both here and leaves PEP as it is, as OMEMO's device list is left:
# another device may have the key. A host that wants it gone turns
# `openpgp_enabled` off first.

namespace eval ::tacky::xmpp::client::ox {
    variable NS urn:xmpp:openpgp:0
    # XEP-0374's feature: we read <signcrypt/> messages.
    variable NS_IM urn:xmpp:openpgp:im:0
    variable NODE_LIST urn:xmpp:openpgp:0:public-keys
    variable NODE_SECRET urn:xmpp:openpgp:0:secret-key
    variable NS_PUBSUB http://jabber.org/protocol/pubsub
    variable MODULE ox
    # The sync store's entry (secret tier).
    variable SYNC_KEY openpgp-secret
    # XEP-0373 5.4: 24 characters of this alphabet, in six groups of four.
    variable CODE_ALPHABET 123456789ABCDEFGHIJKLMNPQRSTUVWXYZ
    # A contact's key list is read again before a send this many seconds
    # after it last was (and at once when PEP says it changed).
    variable PEER_TTL 3600
    # An unknown signer has the list read again no sooner than this.
    variable FETCH_GAP 60
    # A contact's keys read from one list at most, and kept at most.
    variable PEER_KEYS_MAX 8
    variable PEER_KEYS_KEPT 32
    # The largest key of a contact taken, `minimal` having cut it down. A
    # GnuPG key of eight RSA-4096 subkeys and sixteen user ids is 23 KB, and
    # up to this tacky-openpgp remembers one it checked.
    variable PEER_KEY_BYTES 32768
    # Messages of one contact waiting for their keys, and archived rows
    # waiting to be told their signer, at most.
    variable WAIT_MAX 100
    # How long an `ensure` waits for the sync store to say whether another
    # device has the account's key, and how long a send's refusal for want of
    # our own key stands before the next send asks again.
    variable OWN_WAIT_MS 120000
    variable NO_KEY_S 60
    # Of the first kept in the store, all contacts' together, and the
    # characters of one: past either it waits in memory alone.
    variable WAIT_KEPT 500
    variable WAIT_BYTES 262144
    # Signed envelopes remembered (`seen.<digest>`, some 100 bytes each). A
    # forgotten one is older than a live message may be (TIME_WINDOW); in the
    # archive its replay would be a second row among those of its day.
    variable SEEN_MAX 20000
    variable FALLBACK_BODY "Encrypted message (OpenPGP)"
    # The text of a message filed before the key was here (omemo.tcl
    # SynthesiseUnreadable), a glob; one that did not open has FALLBACK_BODY.
    variable FOREIGN_GLOB {?* This message is encrypted in a way this client cannot read.}
    # Of those, opened a turn, and the archive's pages asked for in a session.
    variable OLD_SLICE 10
    # How long a pass waits for one answer (a contact's keys are two requests
    # of a minute): an error in whoever reads it would hold it for good.
    variable OLD_WAIT_MS 180000
    # How long the messages of a contact whose server does not answer wait
    # for the keys they were signed with.
    variable OLD_MUTE_S 86400
    # The times a message that raises an error is tried.
    variable OLD_TRIES 3
    variable OLD_ASKS_MAX 200
}

# A callback of the module's own (mymethod's words) for an answer or a turn
# that may come once OpenPGP was turned off and the module is gone: nothing
# then.
proc ::tacky::xmpp::client::ox::Here {args} { list ::tacky::xmpp::client::ox::WhileHere {*}$args }
proc ::tacky::xmpp::client::ox::WhileHere {my args} {
    if {[info commands $my] ne ""} { tailcall $my {*}$args }
}

# STANZA was filed as one this device cannot read: OpenOld has something to do
# again, when it is one it would open, a one-to-one <openpgp/> that is no mail
# gateway's.
proc ::tacky::xmpp::client::ox::Filed {client stanza} {
    variable MODULE
    variable NS
    if {[xsearch $stanza -get @type] in {groupchat error} || ![llength [xsearch $stanza openpgp -ns $NS]]
            || [xsearch $stanza mail -ns https://ns.another.im/mail/0 -get node] ne ""} return
    set acc [$client account_id]
    catch {
        set old [[$client store] module_get_text $acc $MODULE old]
        if {[llength $old] == 1} {
            [$client store] commit [list [::tacky::core::storage::op_module_put_text $acc $MODULE old [list {*}$old more]]]
        }
        # It may lie before where the reading stopped.
        if {[[$client store] module_get_text $acc $MODULE oldpos] ne ""} {
            [$client store] commit [list [::tacky::core::storage::op_module_delete $acc $MODULE oldpos]]
        }
    }
}

# The account's key off PEP: its key node deleted, the list published
# without it (deleted when nothing else is on it). For an account that has
# OpenPGP off while its store says a key of ours is published; nothing
# otherwise. Another device of ours that has it on puts it back.
proc ::tacky::xmpp::client::ox::Leave {client} {
    variable MODULE
    variable NODE_LIST
    variable NS_PUBSUB
    set acc [$client account_id]
    if {[catch {[$client store] module_get_text $acc $MODULE key} t] || $t eq ""
            || [catch {dict getdef $t published 0} p] || !$p} return
    set fpr [dict get $t fpr]
    set me [jid norm [jid bare [$client cget -jid]]]
    $client iq request -type get -to $me -payload [j pubsub -ns $NS_PUBSUB {
        j items -node $NODE_LIST -max_items 1
    }] -command [list ::tacky::xmpp::client::ox::LeaveList $client $fpr]
}

proc ::tacky::xmpp::client::ox::LeaveList {client fpr stanza} {
    variable NODE_LIST
    if {[xsearch $stanza -get @type] ne "result"
            && [dict get [stanza_error $stanza] condition] ne "item-not-found"} return
    set entries [ListEntries [xsearch $stanza pubsub items item public-keys-list -get node]]
    set left [lmap e $entries { if {[lindex $e 0] eq $fpr} continue; set e }]
    set done [list ::tacky::xmpp::client::ox::LeaveDone $client $fpr]
    if {[llength $left] == [llength $entries]} {
        {*}$done [j iq -type result]
    } elseif {[llength $left]} {
        $client pubsub publishItem $NODE_LIST [ListItem $left] {pubsub#access_model open} $done
    } else {
        $client iq request -type set -to [jid bare [$client cget -jid]] \
            -payload [j pubsub -ns http://jabber.org/protocol/pubsub#owner { j delete -node $NODE_LIST }] \
            -command $done
    }
}

proc ::tacky::xmpp::client::ox::LeaveDone {client fpr stanza} {
    variable MODULE
    variable NODE_LIST
    if {[xsearch $stanza -get @type] ne "result"
            && [dict get [stanza_error $stanza] condition] ne "item-not-found"} {
        jlog inform "ox: the OpenPGP key was not taken off the server: [stanza_error_text $stanza]"
        return
    }
    $client iq request -type set -to [jid bare [$client cget -jid]] \
        -payload [j pubsub -ns http://jabber.org/protocol/pubsub#owner { j delete -node $NODE_LIST:$fpr }] \
        -command [list apply {{args} {}}]
    set acc [$client account_id]
    catch {
        set k [[$client store] module_get_text $acc $MODULE key]
        dict set k published 0
        [$client store] commit [list [::tacky::core::storage::op_module_put_text $acc $MODULE key $k]]
    }
    jlog inform "ox: the account's OpenPGP key $fpr taken off the server, OpenPGP being off"
}

# The item of a <public-keys-list/> of ENTRIES, {FPR DATE} each.
proc ::tacky::xmpp::client::ox::ListItem {entries} {
    j item -id current {
        j public-keys-list -ns $::tacky::xmpp::client::ox::NS {
            foreach e $entries {
                lassign $e f d
                if {$d eq ""} {
                    j pubkey-metadata -v4-fingerprint $f
                } else {
                    j pubkey-metadata -v4-fingerprint $f -date $d
                }
            }
        }
    }
}

# Every valid entry of a <public-keys-list/>, {FPR DATE} each, newest first,
# one per fingerprint (XEP-0374: clients MUST expect several).
proc ::tacky::xmpp::client::ox::ListEntries {list} {
    if {$list eq ""} { return {} }
    set seen {}
    set out {}
    foreach m [xsearch $list pubkey-metadata -gather node] {
        set f [string toupper [xsearch $m -get @v4-fingerprint]]
        if {![regexp {^[0-9A-F]{40}$} $f] || [dict exists $seen $f]} continue
        dict set seen $f 1
        set d [xsearch $m -get @date]
        lappend out [list $f [if {[string length $d] <= 40} {set d}]]
    }
    lsort -decreasing -index 1 $out
}

tacky::type tacky_ox {
    option -client -readonly yes

    variable client
    variable store
    variable accountId
    # The `key` row ({} for none).
    variable Key {}
    # 1 while a session is up.
    variable Live 0
    # PEP's list as last read, {FPR DATE} each, newest first (another
    # client's key beside ours); 1 once read this session.
    variable PepList {}
    variable PepRead 0
    # Callbacks waiting for the key to be published ({cmd onerror new} each).
    variable Waiting {}
    # 1 while a publish is out.
    variable Publishing 0
    # bare JID -> its record (`peer.<bare>`), read from the store at need.
    variable Peers {}
    # bare JID -> seconds its list was last asked for this session;
    # bare JID -> {cmd ...} while its keys are being read.
    variable Asked {}
    variable Reading {}
    # token -> {bare listed left got}: key nodes being read.
    variable KeyReads {}
    variable Serial 0
    # bare JID -> {{STANZA AT KEY} ...}: live messages waiting for the
    # sender's keys, KEY where the store has it (WaitKeys, "" for nowhere);
    # bare JID -> {{CHAT ID NODE AT} ...}: archived rows with no signer yet.
    variable PeerWait {}
    variable WaitKeys {}
    variable Unsigned {}
    # bare JID -> 1: a send is held for this contact's keys, or ours.
    variable HeldFor {}
    # The digests of what Seal made and no stanza carried yet: ciphertext's
    # hash -> {TIME DIGEST}.
    variable Sealing {}
    # Envelopes noted since the last count of them.
    variable Noted 0
    # Why this session makes no key for a send (a refusal of ensure), "",
    # and when it said so: past NO_KEY_S a send asks again.
    variable NoKey ""
    variable NoKeyAt 0
    # The bound of a wait for the account's other devices (OWN_WAIT_MS).
    variable OwnTimer ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set store [$client store]
        set accountId [$client account_id]
        # What the core asks of this module (client/ask.tcl).
        foreach {question method} {sealer AskSealer opens Sealed opened AskOpened untrusted AskUntrusted} {
            $client ask answer $question ox [mymethod $method]
        }
        package require tacky::xmpp::ox
        $self Load
        $self ReadWaits
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Interrupted> [mymethod OnInterrupted]
        $client bus subscribe $self <Resumed> [mymethod OnResumed]
        $client bus subscribe $self <Disconnect> [mymethod OnDown]
        $client bus subscribe $self sync:<Settled> [mymethod OnSyncSettled]
        $client pubsub handler $::tacky::xmpp::client::ox::NODE_LIST [mymethod OnListEvent]
        $client pubsub old $::tacky::xmpp::client::ox::NODE_LIST ask
        $client caps addFeature $::tacky::xmpp::client::ox::NODE_LIST+notify
        $self Advertise
        if {![catch {$client sync tier secret} T]} {
            $T watch $::tacky::xmpp::client::ox::SYNC_KEY [mymethod OnSecretEntry]
            # Turned on after the entry came (a watch tells of later ones
            # alone): the account's key may be here already. Its publishing
            # and its messages wait for the list (AfterList).
            if {![dict size $Key] && ![catch {$T own_get $::tacky::xmpp::client::ox::SYNC_KEY} e]} {
                $self TakeEntry $e 0
            }
        }
        # Turned on in a session already up.
        if {![catch {$client conn state} st] && $st eq "connected"} { $self OnReady }
    }

    # XEP-0373 and XEP-0374 in disco#info only where the account turned
    # OpenPGP on itself: not for one that has this module because another
    # needs its key (chatmail). What comes under them is read all the same.
    # Answers whether that changed.
    method Advertise {} {
        set was [dict get [$client caps own] features]
        set how [if {![catch {$client setting get -key openpgp_enabled} v] && $v eq "1"} {string cat add} else {string cat remove}]
        foreach f [list $::tacky::xmpp::client::ox::NS $::tacky::xmpp::client::ox::NS_IM] {
            $client caps ${how}Feature $f
        }
        expr {[dict get [$client caps own] features] ne $was}
    }

    method AskSealer {enc} { if {$enc eq "openpgp"} { list $self } }
    method AskOpened {ts node} { $self decryptForwarded $node $ts }
    method AskUntrusted {kind from fp} { if {$kind eq "pgp"} { $self senderUntrusted $from $fp } }

    destructor {
        catch {$client ask forget ox}
        # What a host or another module still waits for: `ensure`, `backup`,
        # `restore`. A command of this module's own goes with it.
        set mine [lindex [mymethod Refused] 0]
        foreach onerror [concat [lmap w $Waiting { lindex $w 1 }] [lmap {n c} $Codes { lindex $c 1 }]] {
            if {$onerror ne "" && [lindex $onerror 0] ne $mine} {
                catch {$self Refused $onerror "OpenPGP was turned off for the account"}
            }
        }
        tacky::clock after cancel $OwnTimer
        tacky::clock after cancel $OldNextTurn
        tacky::clock after cancel $OldGuard
        if {$OldQuery ne ""} { catch {$client mam cancel $OldQuery} }
        catch {$client bus unsubscribe $self}
        catch {$client pubsub unhandler $::tacky::xmpp::client::ox::NODE_LIST}
        catch {$client caps removeFeature $::tacky::xmpp::client::ox::NODE_LIST+notify}
        catch {$client caps removeFeature $::tacky::xmpp::client::ox::NS}
        catch {$client caps removeFeature $::tacky::xmpp::client::ox::NS_IM}
        catch {[$client sync tier secret] unwatch [mymethod OnSecretEntry]}
    }

    # ------------------------------------------------------------ the store

    method Load {} {
        set Key {}
        set t ""
        catch {set t [$store module_get_text $accountId $::tacky::xmpp::client::ox::MODULE key]}
        if {$t eq "" || [catch {dict size $t}] || ![dict exists $t fpr]} return
        # A key a 1.3 beta made is this one; whatever else the row holds
        # must be a key this build uses, or there is none.
        if {[catch {::tacky::openpgp fingerprint [binary decode base64 [dict get $t secret]]} f]
                || [string toupper $f] ne [dict get $t fpr]} {
            jlog warn "ox: the OpenPGP key in the store does not read"
            return
        }
        set Key $t
    }

    method Put {key value} {
        $store commit [list [::tacky::core::storage::op_module_put_text $accountId \
            $::tacky::xmpp::client::ox::MODULE $key $value]]
    }

    method Save {k} {
        set Key $k
        $self Put key $k
    }

    method Usable {} { expr {[dict size $Key] > 0} }

    method fingerprint {} { dict getdef $Key fpr "" }
    method public {} {
        if {![dict size $Key]} { return "" }
        binary decode base64 [dict get $Key public]
    }
    method secret {} {
        if {![dict size $Key]} { return "" }
        binary decode base64 [dict get $Key secret]
    }

    # A short name for TEXT in this module's tables (a hash's first half).
    proc Short {text} { ::tacky::xmpp::ox::Digest [encoding convertto utf-8 $text] }

    proc Now {} { ::tacky::xmpp::ox stamp }
    proc Decode {data} {
        if {[catch {binary decode base64 -strict [string map {"\n" "" "\r" "" " " "" "\t" ""} $data]} b]} { return "" }
        return $b
    }

    proc Fail {name text} {
        return -code error -errorcode [list OX $name] $text
    }

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    method State {} {
        if {[dict size $Key]} {
            return [expr {[dict getdef $Key published 0] ? "ready" : "unpublished"}]
        }
        if {[llength $PepList]} { return elsewhere }
        return none
    }

    method ShownFpr {} {
        if {[dict size $Key]} { return [dict get $Key fpr] }
        lindex $PepList 0 0
    }

    method Emit {} { $client emit ox <State> -fpr [$self ShownFpr] -state [$self State] }

    # ------------------------------------------------------------ the session

    # A new session, the one before gone with its answers (<Interrupted>
    # alone comes before it when the session reconnects by itself).
    method OnReady {args} {
        # An anonymous account has no OpenPGP key.
        if {![catch {$client anonymous} anon] && $anon} return
        set Live 1
        set PepRead 0
        set Asked {}
        set NoKey ""
        $self DropAnswers
        $self ReadList [mymethod AfterList]
        # A live message still waiting for its sender's keys asks again.
        foreach bare [dict keys $PeerWait] { $self Fetch $bare [mymethod OnSignerKeys $bare] }
        # A send held while offline (its contact's keys, or ours).
        foreach bare [dict keys $HeldFor] { $self Wake $bare }
    }

    # The link dropped: a resume brings the answers still out, a new session
    # does not.
    method OnInterrupted {args} { set Live 0 }
    method OnResumed {args} {
        if {![catch {$client anonymous} anon] && $anon} return
        set Live 1
        foreach bare [dict keys $HeldFor] { $self Wake $bare }
        if {$OldAgain} { $self OldStart }
    }

    # What waited for an answer of a session that is gone, but a live
    # message (its caller's to deliver or ask for again), hears `error`.
    method DropAnswers {} {
        set Publishing 0
        set KeyReads {}
        set reading $Reading
        set Reading {}
        dict for {bare cmds} $reading {
            foreach cmd $cmds { if {"OnSignerKeys" ni $cmd} { {*}$cmd error } }
        }
    }

    # Offline: a live message goes in with the keys known, a request fails.
    method OnDown {args} {
        set Live 0
        $self DropAnswers
        $self FailWaiting "the connection went" OFFLINE
        foreach bare [dict keys $PeerWait] { $self OnSignerKeys $bare error }
    }

    # Our own list node: CMD once it is read.
    method ReadList {cmd} {
        $client iq request -type get -to [$self Me] -payload [j pubsub -ns $::tacky::xmpp::client::ox::NS_PUBSUB {
            j items -node $::tacky::xmpp::client::ox::NODE_LIST -max_items 1
        }] -command [::tacky::xmpp::client::ox::Here {*}[mymethod OnList $cmd]]
    }

    method OnList {cmd stanza} {
        if {[xsearch $stanza -get @type] eq "result"} {
            set PepList [::tacky::xmpp::client::ox::ListEntries \
                [xsearch $stanza pubsub items item public-keys-list -get node]]
            set PepRead 1
        } elseif {[dict get [stanza_error $stanza] condition] eq "item-not-found"} {
            set PepList {}
            set PepRead 1
        }
        {*}$cmd
    }

    # Whether PEP's list, as last read, names $fpr.
    method Listed {fpr} {
        expr {$fpr in [lmap e $PepList { lindex $e 0 }]}
    }

    # A list as PEP pushes it: ours, or a contact's.
    method OnListEvent {stanza} {
        set from [xsearch $stanza -get @from]
        if {$from ne "" && ![catch {jid norm [jid bare $from]} bare] && $bare ne [$self Me]} {
            # Read again at the next send, or now for one that waits, and
            # now too when a key we know of a contact's has another date than
            # we read it with: it may be revoked, which the host is to hear.
            # Not of anybody else: the reading would tell them we are here.
            dict unset Asked $bare
            set known [if {[$self IsContact $bare]} { $self PeerKeys $bare }]
            foreach e [::tacky::xmpp::client::ox::ListEntries \
                    [xsearch $stanza event items item public-keys-list -get node]] {
                lassign $e f d
                if {[dict exists $known $f] && [dict get $known $f date] ne $d} {
                    $self Fetch $bare [list apply {{how} {}}]
                    break
                }
            }
            if {[dict exists $HeldFor $bare]} { $self Wake $bare }
            return
        }
        set items [xsearch $stanza event items -get node]
        if {$items eq ""} return
        set list [xsearch $items item public-keys-list -get node]
        if {$list eq "" && [xsearch $items retract -get node] eq ""} return
        set PepList [::tacky::xmpp::client::ox::ListEntries $list]
        set PepRead 1
        if {[dict size $Key] && ![$self Listed [dict get $Key fpr]] && [dict getdef $Key published 0]} {
            # Our key off the list (another client replaced it, another
            # device of ours turned OpenPGP off): it goes back on, beside
            # the keys the list names. A list that names ours beside another
            # client's newer one is left as it is.
            dict set Key published 0
            $self Save $Key
            $self Publish
        }
        $self Emit
    }

    method AfterList {} {
        if {[dict size $Key]} {
            $self OldStart
            if {$PepRead && [dict exists $Key unasked]} {
                # Taken before the list was read (the constructor): one it
                # names was published by the device that made it.
                set taken [dict remove $Key unasked]
                foreach e $PepList {
                    if {[lindex $e 0] ne [dict get $Key fpr]} continue
                    dict set taken published 1
                    if {[lindex $e 1] ne ""} { dict set taken created [lindex $e 1] }
                }
                $self Save $taken
                if {[dict get $taken published]} { $client bus publish ox:<Published> -fpr [dict get $taken fpr] }
            }
            if {![$self Listed [dict get $Key fpr]] || ![dict getdef $Key published 0]} {
                $self Publish
            } else {
                $self Done
            }
        } elseif {[llength $Waiting]} {
            $self MakeOrRefuse
        }
        $self Emit
    }

    # ------------------------------------------------------------ ensure

    # Internal: `ensure CMD ?ONERROR?`, CMD FPR once the key exists and is
    # published, ONERROR TEXT on a refusal. The host's `ox ensure -acc A
    # ?-new B? ?-command C? ?-onerror E?` is the same with its options.
    method ensure {args} {
        set new 0
        if {[string index [lindex $args 0] 0] eq "-"} {
            set cmd [dict getdef $args -command ""]
            set onerror [tacky_onerror $client ox ensure $cmd [dict getdef $args -onerror ""]]
            if {$cmd eq ""} { set cmd [list apply {{f} {}}] }
            set new [string is true -strict [dict getdef $args -new 0]]
            # The host hears at once while offline; a module's call waits
            # for the next session (AfterList).
            if {!$Live && !([dict size $Key] && [dict getdef $Key published 0])} {
                $self Refused $onerror "not connected" OFFLINE
                return
            }
        } else {
            lassign $args cmd onerror
        }
        if {[dict size $Key] && [dict getdef $Key published 0]} {
            tacky::clock after idle [list {*}$cmd [dict get $Key fpr]]
            return
        }
        lappend Waiting [list $cmd $onerror $new]
        if {[dict exists $Key unasked] && !$PepRead} {
            # The list is being read, or will be (AfterList).
        } elseif {[dict size $Key]} {
            $self Publish
        } elseif {$Live && $PepRead} {
            $self MakeOrRefuse
        } elseif {$Live && [llength $Waiting] == 1} {
            $self ReadList [mymethod AfterList]
        }
    }

    # CODE: the fixed word a host that asked for it reads beside the text
    # ({OX CODE}, the error reply's fourth element), "" for none of ours.
    method Refused {onerror text {code ""}} {
        if {$onerror eq ""} { jlog inform "ox: $text"; return }
        if {$code ne ""} {
            tacky::clock after idle [list ::tacky::xmpp::refusal::coded [list OX $code] {*}$onerror $text]
        } else {
            tacky::clock after idle [list {*}[::tacky::xmpp::refusal::kept $onerror] $text]
        }
    }

    # What another device of ours put in the sync store is in: `yes` (and
    # no key was there, or it would be here), `wait` for this session's
    # read, or `no`: the store holds something this device cannot open or
    # its read failed, so a key may exist.
    method SyncRead {} {
        if {[catch {$client sync tier secret} T]} { return yes }
        if {![$T ready]} { return wait }
        if {[$T failed] || [$T blocked $::tacky::xmpp::client::ox::SYNC_KEY]} { return no }
        return yes
    }

    method OnSyncSettled {args} {
        if {[dict getdef $args -tier ""] ne "secret"} return
        set NoKey ""
        if {[dict size $Key]} {
            $self MirrorSecret
        } elseif {![catch {[$client sync tier secret] own_get $::tacky::xmpp::client::ox::SYNC_KEY} e]} {
            $self TakeEntry $e
        }
        if {$Live && $PepRead && [llength $Waiting] && ![dict size $Key]} { $self MakeOrRefuse }
    }

    method MakeOrRefuse {} {
        if {[dict size $Key]} { $self Publish; return }
        set new [expr {1 in [lmap w $Waiting { lindex $w 2 }]}]
        if {!$new} {
            if {[llength $PepList]} {
                $self FailWaiting [$self Elsewhere]
                $self Emit
                return
            }
            # With no answer a key may exist: none is made beside it.
            if {!$PepRead} {
                $self FailWaiting "whether the account has an OpenPGP key could not be read from the server: try again later"
                return
            }
            switch -- [$self SyncRead] {
                wait {
                    if {$OwnTimer eq ""} {
                        set OwnTimer [tacky::clock after $::tacky::xmpp::client::ox::OWN_WAIT_MS [mymethod OwnWaitOver]]
                    }
                    return
                }
                no {
                    $self FailWaiting "another device of the account may have an OpenPGP key:\
                        verify that device, or make a new key"
                    return
                }
            }
        }
        $self Make
    }

    method Elsewhere {} {
        return "the account's OpenPGP key [lindex $PepList 0 0] is on another device:\
            restore it with the backup code, or verify that device"
    }

    # The sync store never said whether another device has the key.
    method OwnWaitOver {} {
        set OwnTimer ""
        if {[dict size $Key] || ![llength $Waiting]} return
        $self FailWaiting "whether another device of the account has its OpenPGP key could not be read:\
            try again later, or make a new key"
    }

    method Make {} {
        set me [$self Me]
        # XEP-0373 4: the user id is the XMPP URI of the bare JID; no name,
        # which anyone could read off PEP.
        if {[catch {::tacky::openpgp keygen "" xmpp:$me} k]} {
            $self FailWaiting "no OpenPGP key made: $k"
            return
        }
        $self Save [dict create fpr [string toupper [dict get $k fpr]] created [Now] \
            public [binary encode base64 [dict get $k public]] \
            secret [binary encode base64 [dict get $k secret]] published 0 \
            stamp [tacky::clock microseconds]]
        jlog inform "ox: made the account's OpenPGP key [dict get $Key fpr]"
        $self MirrorSecret
        $self Publish
    }

    tackymethod status {args} {
        dict create fpr [$self ShownFpr] state [$self State] backup [dict getdef $Key backup 0]
    }

    # ------------------------------------------------------------ publishing

    method Publish {} {
        if {!$Live || $Publishing || ![dict size $Key]} return
        set Publishing 1
        set fpr [dict get $Key fpr]
        set date [dict get $Key created]
        set item [j item -id $date {
            j pubkey -ns $::tacky::xmpp::client::ox::NS -date $date {
                j data -body [dict get $Key public]
            }
        }]
        $client pubsub publishItem $::tacky::xmpp::client::ox::NODE_LIST:$fpr $item \
            {pubsub#access_model open} [::tacky::xmpp::client::ox::Here {*}[mymethod OnKeyPublished $fpr $date]]
    }

    method OnKeyPublished {fpr date stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set Publishing 0
            jlog warn "ox: the public key was not published: [stanza_error_text $stanza]"
            $self FailWaiting "the OpenPGP key was not published: [stanza_error_text $stanza]"
            return
        }
        # The list holds all of the account's keys (XEP-0373 4.2): read
        # first, and published again with ours beside what it names.
        $self ReadList [mymethod PublishList $fpr $date]
    }

    method PublishList {fpr date} {
        if {!$PepRead} {
            set Publishing 0
            $self FailWaiting "the OpenPGP key list could not be read"
            return
        }
        set entries [list [list $fpr $date]]
        foreach e $PepList {
            if {[lindex $e 0] ne $fpr} { lappend entries $e }
        }
        set PepList [lsort -decreasing -index 1 $entries]
        $client pubsub publishItem $::tacky::xmpp::client::ox::NODE_LIST \
            [::tacky::xmpp::client::ox::ListItem $entries] \
            {pubsub#access_model open} [::tacky::xmpp::client::ox::Here {*}[mymethod OnListPublished $fpr]]
    }

    method OnListPublished {fpr stanza} {
        set Publishing 0
        if {[xsearch $stanza -get @type] ne "result"} {
            jlog warn "ox: the key list was not published: [stanza_error_text $stanza]"
            $self FailWaiting "the OpenPGP key list was not published: [stanza_error_text $stanza]"
            return
        }
        if {![dict size $Key] || [dict get $Key fpr] ne $fpr} return
        dict set Key published 1
        $self Save $Key
        $self Emit
        $client bus publish ox:<Published> -fpr $fpr
        $self Done
    }

    method Done {} {
        set w $Waiting
        set Waiting {}
        foreach p $w { tacky::clock after idle [list {*}[lindex $p 0] [dict get $Key fpr]] }
        foreach bare [dict keys $HeldFor] { $self Wake $bare }
    }

    method FailWaiting {text {code ""}} {
        set w $Waiting
        set Waiting {}
        foreach p $w { $self Refused [lindex $p 1] $text $code }
    }

    # ------------------------------------------------------------ the account's other devices

    # The key put into the sync store's secret tier, unless it is there.
    method MirrorSecret {} {
        if {[catch {$client sync tier secret} T] || ![$T ready]} return
        set key $::tacky::xmpp::client::ox::SYNC_KEY
        set e [$T own_get $key]
        if {$e ne "" && ![dict get $e del] && [EntryFpr [dict get $e value]] ne ""} return
        set v [::tacky::core::json::object fpr [::tacky::core::json::string [dict get $Key fpr]] \
            created [::tacky::core::json::string [dict get $Key created]] \
            secret [::tacky::core::json::string [dict get $Key secret]]]
        if {[catch {$T own_set $key $v [dict get $Key stamp]} err]} {
            jlog inform "ox: the OpenPGP key was not synced: $err"
        }
    }

    proc EntryFpr {value} {
        if {[catch {::tacky::core::json::parse $value} v] || [catch {dict getdef $v fpr ""} f]} { return "" }
        return $f
    }

    method OnSecretEntry {key entry remote} { if {$remote} { $self TakeEntry $entry } }

    # Another device's key: taken when this one has none, checked against
    # its fingerprint. A deletion is ignored, as the Matrix seeds' is. $tell
    # 0: TakeSecret's.
    method TakeEntry {entry {tell 1}} {
        if {[catch {
            if {$entry eq "" || [dict get $entry del]} return
            set v [::tacky::core::json::parse [dict get $entry value]]
            $self TakeSecret [Decode [dict get $v secret]] [dict get $v fpr] [dict getdef $v created ""] \
                [dict get $entry ts] 0 $tell
        } err]} {
            jlog inform "ox: the OpenPGP key in the sync store was not taken: $err"
        }
    }

    # The account's secret key SEC, whose fingerprint must be FPR ("" for
    # any): 1 when it is the key here now. With $tell 0 it is kept and nothing
    # more: AfterList does the rest.
    method TakeSecret {sec fpr created stamp {backup 0} {tell 1}} {
        set f [string toupper [::tacky::openpgp fingerprint $sec]]
        if {$fpr ne "" && $f ne $fpr} { error "a key that is not its fingerprint's" }
        if {[dict size $Key]} {
            if {[dict get $Key fpr] eq $f} { return 1 }
            jlog warn "ox: another OpenPGP key of the account, $f, ignored: this device has [dict get $Key fpr]"
            return 0
        }
        if {[::tacky::xmpp::ox scantime $created] eq ""} {
            set created [::tacky::xmpp::ox stamp [dict get [::tacky::openpgp info $sec] created]]
        }
        foreach e $PepList { if {[lindex $e 0] eq $f && [lindex $e 1] ne ""} { set created [lindex $e 1] } }
        $self Save [dict create fpr $f created $created \
            public [binary encode base64 [::tacky::openpgp minimal $sec]] secret [binary encode base64 $sec] \
            published [$self Listed $f] stamp $stamp backup $backup {*}[if {!$tell} {list unasked 1}]]
        jlog inform "ox: took the account's OpenPGP key $f"
        if {!$tell} { return 1 }
        $self Emit
        $self OldStart
        if {[dict get $Key published]} {
            $client bus publish ox:<Published> -fpr $f
            $self Done
        } else {
            $self Publish
        }
        return 1
    }

    # ------------------------------------------------------------ messages read before the key was here

    # What a device files with OpenPGP off, or on and without the account's
    # key, is a notice (omemo.tcl SynthesiseUnreadable). Once the key is here
    # each is opened where it stands: a message in its row, an edit, a
    # reaction or a retraction on the message it names, a receipt gone. Chat
    # by chat, the oldest first, so that a change comes after what it changes,
    # OLD_SLICE of them a turn. Their signers first: the contact's keys are
    # read before the chat's rows are opened. The envelope is the row's own; for a row filed by a
    # version that did not keep it, the archive's, asked for from the row's
    # time on, a page serving the rows that follow it.
    #
    # The store's entry `old` is the fingerprint of the key all were gone
    # through with, so that a session with nothing to open reads nothing, and
    # `more` after it once a message was filed as a notice later (Filed). One
    # that does not open says so in its text and is not tried with that key
    # again; another key of the account goes over it once more. A server that
    # does not answer leaves its chat for the next session.
    #
    # Past OLD_ASKS_MAX pages the archive is asked no more in the session; what
    # keeps its envelope opens all the same, in this chat and the others. How
    # far each chat was gone through is kept (`oldpos`, {FPR {CHAT TS ...}}),
    # so that the next session goes on from there and it ends.
    variable OldPos {}
    # 1 once a row of the chat was left: its place in OldPos stands.
    variable OldHeld 0
    #
    # A device that holds a key keeps it: a backup of another one restored
    # there (OnBackupRead) opens what was sealed to that one, in memory for the
    # pass alone, and is told as refused all the same.
    #
    # A secret key or a backup code goes from step to step in a variable, never
    # as an argument of a script or a callback: the trace of an error prints
    # those (the log, `error <Background>`).
    variable OldSecret ""
    # A restored key whose pass is to come.
    variable OldQueued ""
    # 1 when a pass was asked for while one ran, or one was cut off with the
    # stream: it starts again when that is back.
    variable OldAgain 0
    # Chats whose contact's server did not answer, since when (`oldmute`).
    variable OldMute {}
    # 1 while the chat's rows are opened with no answer of it.
    variable OldBlind 0
    variable OldChats {}
    # The chat under way, its rows not yet gone through; what the archive's
    # last two pages brought of it, id -> stanza, up to when it was read (our
    # clock) and the archive's id to page on from.
    variable OldChat ""
    variable OldRows {}
    variable OldFound {}
    variable OldPageRows {}
    variable OldUpTo 0
    variable OldLast ""
    # 1 while a pass runs; 1 when it left something; its queries so far.
    variable OldRuns 0
    variable OldLeft 0
    variable OldAsks 0
    variable OldNextTurn ""
    variable OldQuery ""

    # A pass asked for, with this device's key or the one in OldQueued: now, or
    # after the one that runs, whose own turn (OldNextTurn) is left alone.
    method OldStart {} {
        if {$OldRuns} { set OldAgain 1; return }
        $self OldLater OpenOld
    }

    method OpenOld {} {
        if {$OldRuns} return
        set OldSecret $OldQueued
        set OldQueued ""
        set OldAgain 0
        set OldPos {}
        if {![$self Usable]} { set OldSecret ""; return }
        if {!$Live} { $self OldCut; return }
        set tried $::tacky::xmpp::client::ox::FALLBACK_BODY
        if {$OldSecret eq ""} {
            set old [$store module_get_text $accountId $::tacky::xmpp::client::ox::MODULE old]
            if {[lindex $old 0] eq [dict get $Key fpr]} {
                if {[llength $old] < 2} return
                set tried ""
            }
            set pos [$store module_get_text $accountId $::tacky::xmpp::client::ox::MODULE oldpos]
            if {[lindex $pos 0] eq [dict get $Key fpr]} { set OldPos [lindex $pos 1] }
        }
        set OldMute [$store module_get_text $accountId $::tacky::xmpp::client::ox::MODULE oldmute]
        set by [dict create]
        foreach {chat ts} [$client message messagestore foreignRows $::tacky::xmpp::client::ox::NS \
                $::tacky::xmpp::client::ox::FOREIGN_GLOB openpgp $tried] { dict lappend by $chat $ts }
        # The chat with the newest message first.
        set OldChats [lsort -integer -decreasing -stride 2 -index {1 end} $by]
        set OldRuns 1
        set OldLeft 0
        set OldAsks 0
        if {[dict size $by]} { jlog inform "ox: opening what was read before the OpenPGP key was here, [dict size $by] chat(s)" }
        $self OldNext
    }

    # The pass's next step (a method's name), a turn later.
    method OldLater {step} {
        tacky::clock after cancel $OldNextTurn
        set OldNextTurn [tacky::clock after idle [mymethod OldTurn $step]]
    }

    # The answer to a wait of the pass, a method's name, which gets what it
    # brings; or OldOver, once.
    variable OldWait 0
    variable OldGuard ""
    method OldAwait {step} {
        tacky::clock after cancel $OldGuard
        set n [incr OldWait]
        set OldGuard [tacky::clock after $::tacky::xmpp::client::ox::OLD_WAIT_MS [mymethod OldAnswer $n OldOver]]
        mymethod OldAnswer $n $step
    }
    method OldAnswer {n step args} {
        if {$n != $OldWait} return
        incr OldWait
        tacky::clock after cancel $OldGuard
        $self OldTurn $step {*}$args
    }
    method OldOver {} {
        set OldLeft 1
        $self OldLater OldNext
    }

    # The stream is gone: a restored key waits for it, unless another came.
    method OldCut {} {
        set OldRuns 0
        if {$OldQueued eq ""} { set OldQueued $OldSecret }
        set OldSecret ""
        set OldAgain 1
    }

    # An error ends the pass, which the next session starts again; one that
    # was to come after it does.
    method OldTurn {step args} {
        if {[catch {$self $step {*}$args} err opts]} {
            tacky::clock after cancel $OldGuard
            incr OldWait
            set OldRuns 0
            set OldSecret ""
            if {$OldAgain} { $self OldStart }
            return -options $opts $err
        }
    }

    # The next chat. A contact's keys first, as they are now.
    method OldNext {} {
        set OldFound {}
        set OldPageRows {}
        set OldUpTo 0
        set OldLast ""
        set OldHeld 0
        set OldBlind 0
        if {!$Live} { $self OldCut; return }
        if {![llength $OldChats]} {
            set OldRuns 0
            if {$OldSecret eq "" && !$OldLeft} {
                $self Put old [dict get $Key fpr]
                $store commit [lmap k {oldpos oldmute oldbad} {
                    ::tacky::core::storage::op_module_delete $accountId $::tacky::xmpp::client::ox::MODULE $k
                }]
            }
            set OldSecret ""
            if {$OldAgain} { $self OldStart }
            return
        }
        set OldChats [lassign $OldChats OldChat OldRows]
        if {![catch {jid norm [jid bare $OldChat]} bare] && $bare ne [$self Me] && [$self IsContact $bare]} {
            $self Fetch $bare [$self OldAwait OldKeys]
        } else {
            $self OldLater OldSlice
        }
    }
    # HOW `error`: the contact's server did not answer, or was not found. What
    # needs no key of theirs opens; the rest would stay without a signer for
    # good, an edit of theirs lost, so it has a day (OLD_MUTE_S) for the
    # server to be back.
    method OldKeys {how} {
        if {$how eq "error"} {
            if {!$Live} { $self OldOver; return }
            set now [tacky::clock seconds]
            if {![dict exists $OldMute $OldChat]} {
                dict set OldMute $OldChat $now
                $self Put oldmute $OldMute
            }
            set OldBlind [expr {$now - [dict get $OldMute $OldChat] < $::tacky::xmpp::client::ox::OLD_MUTE_S}]
        }
        $self OldLater OldSlice
    }

    method OldSlice {} {
        set said 0
        set n 0
        set pos [dict getdef $OldPos $OldChat 0]
        while {[llength $OldRows] && [incr n] <= $::tacky::xmpp::client::ox::OLD_SLICE} {
            set ts [lindex $OldRows 0]
            if {$ts <= [dict getdef $OldPos $OldChat 0]} {
                set OldRows [lrange $OldRows 1 end]
                continue
            }
            set row [$client message messagestore rowAt $OldChat $ts]
            set stanza [if {$row ne ""} { $self OldStanza $row }]
            if {$stanza eq "wait"} {
                if {$OldAsks < $::tacky::xmpp::client::ox::OLD_ASKS_MAX} break
                set OldLeft 1
                set OldHeld 1
                set OldRows [lrange $OldRows 1 end]
                continue
            }
            set OldRows [lrange $OldRows 1 end]
            if {$row eq ""} continue
            if {[catch {incr said [$self OpenRow $OldChat $ts $stanza]} err]} {
                # The trace would quote the opened message.
                jlog error "ox: a message read before the key was here was not opened: $err"
                if {[$self OldBad $OldChat $ts]} {
                    set OldLeft 1
                    set OldHeld 1
                }
            }
            if {!$OldHeld} { dict set OldPos $OldChat $ts }
        }
        # Without the archive a chat is soon gone through again.
        if {$OldSecret eq "" && $OldAsks && [dict getdef $OldPos $OldChat 0] ne $pos} {
            $self Put oldpos [list [dict get $Key fpr] $OldPos]
        }
        if {$said} { $client message OpenedSome $OldChat $said }
        if {![llength $OldRows]} {
            $self OldLater OldNext
        } elseif {$n > $::tacky::xmpp::client::ox::OLD_SLICE} {
            $self OldLater OldSlice
        } else {
            $self OldAsk $ts
        }
    }

    # The row at TS of CHAT raised an error: 1 when a later session is to try
    # it again, 0 from the OLD_TRIES'th time on, for it would hold its chat's
    # place for good.
    method OldBad {chat ts} {
        set bad [$store module_get_text $accountId $::tacky::xmpp::client::ox::MODULE oldbad]
        set n [expr {[dict getdef $bad [list $chat $ts] 0] + 1}]
        $self Put oldbad [dict replace $bad [list $chat $ts] $n]
        expr {$n < $::tacky::xmpp::client::ox::OLD_TRIES}
    }

    # The stanza ROW was filed for, its envelope in it: the row's own or the
    # archive's; "" for none anywhere, `wait` when the archive is to be asked.
    method OldStanza {row} {
        set node ""
        catch {
            set node [lindex [dict get [::tacky::core::xml::parse \
                "<w xmlns='jabber:client'>[dict get $row raw_xml]</w>"] children] 0]
        }
        if {$node ne "" && ([OxNode $node] ne "" || [IsMail $node])} { return $node }
        # In a room's private chat the account's archive cannot be asked so.
        if {[string first / [dict get $row chat_jid]] >= 0} { return "" }
        foreach col {server_id origin_id own_id wire_id} {
            set id [dict getdef $row $col ""]
            if {$id ne "" && [dict exists $OldFound $id]} { return [dict get $OldFound $id] }
        }
        # The archive's stamps may be whole seconds, a live row's time ours.
        expr {[dict get $row timestamp] < $OldUpTo - 60000000 ? "" : "wait"}
    }

    # The archive asked for the chat from the row at TS on.
    method OldAsk {ts} {
        incr OldAsks
        if {!$Live} {
            set OldLeft 1
            $self OldLater OldNext
            return
        }
        # On from the last page, or, a gap ahead, from past it.
        if {$OldLast ne "" && $ts < $OldUpTo + 3600000000} {
            set from [list -after $OldLast]
        } else {
            # A row filed live stands at our clock's time, a little off.
            set from [list -start [FormatTimestampISO [expr {[$client message ToServerClock $ts] - 60000000}]]]
        }
        set OldQuery [$client mam query -with $OldChat {*}$from -max 100 -command [$self OldAwait OldPage]]
    }

    method OldPage {page} {
        set OldQuery ""
        if {[dict getdef $page error 0]} {
            set OldLeft 1
            $self OldLater OldNext
            return
        }
        set found {}
        foreach r [dict get $page messages] {
            set fwd [lindex [xsearch $r forwarded -ns urn:xmpp:forward:0] 0]
            if {$fwd eq ""} continue
            set at [ParseTimestamp [xsearch $fwd delay -ns urn:xmpp:delay -get @stamp]]
            if {$at ne ""} { set OldUpTo [expr {max($OldUpTo, [$client message FromServerClock $at])}] }
            set node [$client ingressAddresses [lindex [xsearch $fwd message] 0]]
            if {$node eq "" || ([OxNode $node] eq "" && ![IsMail $node])} continue
            foreach id [list [xsearch $node -get @id] [xsearch $node origin-id -ns urn:xmpp:sid:0 -get @id] \
                    [xsearch $r -get @id]] {
                if {$id ne ""} { dict set found $id $node }
            }
        }
        set OldFound [dict merge $OldPageRows $found]
        set OldPageRows $found
        set OldLast [dict getdef $page last ""]
        if {[dict get $page complete] || $OldLast eq ""} {
            # Past every row there is.
            set OldUpTo [expr {[lindex $OldRows end] + 120000000}]
        }
        $self OldLater OldSlice
    }

    proc IsMail {stanza} { expr {[xsearch $stanza mail -ns https://ns.another.im/mail/0 -get node] ne ""} }

    # The key messages are opened with while OpenRow opens one, "" for ours.
    variable OpenWith ""

    # The notice at TS of CHAT opened: 1 when it is a message now.
    method OpenRow {chat ts stanza} {
        set store_ [list $client message messagestore]
        set ns $::tacky::xmpp::client::ox::NS
        if {$stanza ne ""} {
            # A mail gateway's is chatmail's, which reads its own.
            if {[IsMail $stanza]} { return 0 }
            dict set stanza archived 1
            set OpenWith $OldSecret
            try { set n [$self decryptForwarded $stanza $ts] } finally { set OpenWith "" }
            if {$OldBlind && $n ne "" && [dict getdef $n unsigned 0]} {
                set OldLeft 1
                set OldHeld 1
                return 0
            }
            if {$n eq "" || ![dict exists $n unreadable]} {
                {*}$store_ foreignWaits $chat $ts $ns
                return [expr {[$client message OpenWaiting $chat $ts $n 0] == 2}]
            }
        }
        if {[{*}$store_ foreignStays $chat $ts $ns $::tacky::xmpp::client::ox::FALLBACK_BODY]} {
            $client message EmitMessagePatch $chat $ts
        }
        return 0
    }

    # ------------------------------------------------------------ the backup of XEP-0373 5

    proc Code {} {
        set a $::tacky::xmpp::client::ox::CODE_ALPHABET
        set n [string length $a]
        set out ""
        while {[string length [string map {- ""} $out]] < 24} {
            binary scan [::tacky::crypto::random 1] cu b
            # Rejection sampling: no bias towards the first letters.
            if {$b >= 256 - (256 % $n)} continue
            if {[string length [string map {- ""} $out]] % 4 == 0 && $out ne ""} { append out - }
            append out [string index $a [expr {$b % $n}]]
        }
        return $out
    }

    method backup {args} {
        set cmd [dict getdef $args -command ""]
        set onerror [tacky_onerror $client ox backup $cmd [dict getdef $args -onerror ""]]
        if {![$self Usable] || !$Live} {
            set e [expr {$Live ? "there is no OpenPGP key on this device" : "not connected"}]
            set code [expr {$Live ? "NO_KEY" : "OFFLINE"}]
            if {$onerror ne ""} { tacky::clock after idle [list ::tacky::xmpp::refusal::coded [list OX $code] {*}$onerror $e]; return }
            Fail $code $e
        }
        set code [Code]
        if {[catch {::tacky::openpgp secret_encrypt [$self secret] $code} blob]} {
            if {$onerror ne ""} { tacky::clock after idle [list {*}$onerror $blob]; return }
            error $blob
        }
        set item [j item -id current {
            j secretkey -ns $::tacky::xmpp::client::ox::NS -body [binary encode base64 $blob]
        }]
        $client pubsub publishPrivate $::tacky::xmpp::client::ox::NODE_SECRET $item \
            {pubsub#access_model whitelist} [::tacky::xmpp::client::ox::Here {*}[mymethod OnBackedUp [$self KeepCode $code $onerror] $cmd $onerror]]
        return
    }

    # The code of a `backup` or a `restore` under way, under a number its
    # callback takes it by.
    variable Codes {}
    method KeepCode {code onerror} {
        dict set Codes [incr Serial] [list $code $onerror]
        return $Serial
    }
    method TakeCode {n} {
        set code [lindex [dict get $Codes $n] 0]
        dict unset Codes $n
        return $code
    }

    method OnBackedUp {n cmd onerror stanza} {
        set code [$self TakeCode $n]
        if {[xsearch $stanza -get @type] ne "result"} {
            if {!$Live} { $self Refused $onerror "not connected" OFFLINE; return }
            $self Refused $onerror "the key backup was not stored: [stanza_error_text $stanza]"
            return
        }
        dict set Key backup 1
        $self Save $Key
        if {$cmd ne ""} { {*}$cmd [dict create code $code fpr [dict get $Key fpr]] }
    }

    method restore {args} {
        set cmd [dict getdef $args -command ""]
        set onerror [tacky_onerror $client ox restore $cmd [dict getdef $args -onerror ""]]
        if {!$Live} { $self Refused $onerror "not connected" OFFLINE; return }
        # The code as it was shown, groups of four.
        set code [string toupper [string map {" " "" - ""} [dict getdef $args -code ""]]]
        set grouped [join [regexp -all -inline {.{1,4}} $code] -]
        $client iq request -type get -to [$self Me] -payload [j pubsub -ns $::tacky::xmpp::client::ox::NS_PUBSUB {
            j items -node $::tacky::xmpp::client::ox::NODE_SECRET -max_items 1
        }] -command [::tacky::xmpp::client::ox::Here {*}[mymethod OnBackupRead [$self KeepCode $grouped $onerror] $cmd $onerror]]
        return
    }

    method OnBackupRead {n cmd onerror stanza} {
        set code [$self TakeCode $n]
        # "There is none" only where the server says so.
        set ok [expr {[xsearch $stanza -get @type] eq "result"}]
        if {$ok ? ![llength [xsearch $stanza pubsub items item]] : [dict get [stanza_error $stanza] condition] eq "item-not-found"} {
            $self Refused $onerror "no key backup on the server" NO_BACKUP
            return
        }
        if {!$ok} {
            if {!$Live} { $self Refused $onerror "not connected" OFFLINE; return }
            $self Refused $onerror "the key backup could not be read from the server:\
                [stanza_error_text $stanza] ([dict get [stanza_error $stanza] condition])"
            return
        }
        set blob [Decode [xsearch $stanza pubsub items item secretkey -get body]]
        if {$blob eq ""} {
            $self Refused $onerror "what the server has as the key backup is none"
            return
        }
        if {[catch {::tacky::openpgp secret_decrypt $blob $code} sec opts]} {
            # What decrypts with the code but is no key this library takes:
            # another client's RSA key.
            if {[lindex [dict get $opts -errorcode] 2] eq "KEY"} {
                $self Refused $onerror "the backup holds a kind of OpenPGP key this library does not use (RSA)" KEY_KIND
            } else {
                $self Refused $onerror "the backup code does not open the key backup" BAD_CODE
            }
            return
        }
        # A device that holds another key keeps it: a backup over it would
        # leave messages neither of the two opens.
        if {[catch {$self TakeSecret $sec "" "" [tacky::clock microseconds] 1} took opts] || !$took} {
            # What was sealed to it opens all the same (OpenOld).
            if {![dict get $opts -code]} {
                $self Former [string toupper [::tacky::openpgp fingerprint $sec]]
                set OldQueued $sec
                $self OldStart
            }
            $self Refused $onerror "this device holds another OpenPGP key ([dict getdef $Key fpr ""])" OTHER_KEY
            return
        }
        $self MirrorSecret
        if {$cmd ne ""} { {*}$cmd [dict get $Key fpr] }
    }

    # FPR was the account's key: what it signed is our own.
    method Former {fpr} {
        set had [dict getdef $Key former {}]
        if {$fpr in $had} return
        $self Save [dict replace $Key former [lrange [linsert $had 0 $fpr] 0 7]]
    }

    # ------------------------------------------------------------ contacts' keys

    # A bare JID's record: {at SECONDS keys {FPR {...}}}, empty for none.
    method Peer {bare} {
        if {![dict exists $Peers $bare]} {
            set t ""
            catch {set t [$store module_get_text $accountId $::tacky::xmpp::client::ox::MODULE peer.$bare]}
            if {$t eq "" || [catch {dict size [dict get $t keys]}]} { set t {at 0 keys {}} }
            dict set Peers $bare $t
        }
        dict get $Peers $bare
    }

    method SavePeer {bare rec} {
        dict set Peers $bare $rec
        $self Put peer.$bare $rec
    }

    method PeerKeys {bare} { dict get [$self Peer $bare] keys }

    method AnyTrusted {bare} {
        dict for {f k} [$self PeerKeys $bare] { if {[dict get $k trust] eq "trusted"} { return 1 } }
        return 0
    }

    # Whether FPR of BARE is used: OMEMO's rule (omemo.tcl Usable).
    method KeyUsable {bare fpr} {
        if {$bare eq [$self Me] && $fpr eq [$self fingerprint]} { return 1 }
        if {[dict getdef [$self PeerKeys $bare] $fpr revoked 0]} { return 0 }
        switch -- [dict getdef [$self PeerKeys $bare] $fpr trust ""] {
            trusted { return 1 }
            undecided {
                if {$bare eq [$self Me] || [$self AnyTrusted $bare]} { return 0 }
                return [expr {[catch {$client omemo blind_trust} b] || $b}]
            }
        }
        return 0
    }

    # Whether a message can be encrypted to the key of record K now: its
    # holder has not revoked it, and it has an encryption subkey, neither
    # expired. Asked at each send: a key expires on its own.
    proc Encrypts {k} {
        if {[dict getdef $k revoked 0] || [dict get $k key] eq ""} { return 0 }
        expr {![catch {::tacky::openpgp info [binary decode base64 [dict get $k key]]} i] && [dict get $i encrypts]}
    }

    # The keys a message to BARE goes to: those its list names that are used
    # and can be encrypted to. One that cannot is left out, not the message.
    method SendKeys {bare} {
        set out {}
        dict for {f k} [$self PeerKeys $bare] {
            if {[dict get $k listed] && [$self KeyUsable $bare $f] && [Encrypts $k]} {
                lappend out [binary decode base64 [dict get $k key]]
            }
        }
        return $out
    }

    # Every key of BARE known here, for a signature: whose it is; whether it
    # is trusted is senderUntrusted's.
    method SignerKeys {bare} {
        set out {}
        if {$bare eq [$self Me] && [dict size $Key]} { lappend out [$self public] }
        if {$bare eq [$self Me] && $OpenWith ne ""} { lappend out [::tacky::openpgp minimal $OpenWith] }
        dict for {f k} [$self PeerKeys $bare] {
            if {[dict get $k key] ne ""} { lappend out [binary decode base64 [dict get $k key]] }
        }
        return $out
    }

    # Message.untrusted_sender of a row signed by FP (pgp:<FPR>) that FROM
    # sent: 1 or 0, "" when FP is no OpenPGP signer.
    method senderUntrusted {from fp} {
        if {![string match pgp:* $fp]} { return "" }
        set fpr [string range $fp 4 end]
        if {[catch {jid norm [jid bare $from]} bare]} { return 1 }
        if {$bare eq [$self Me] && ($fpr eq [$self fingerprint] || $fpr in [dict getdef $Key former {}])} { return 0 }
        expr {![$self KeyUsable $bare $fpr]}
    }

    # BARE's list and the keys on it that are new or changed read from PEP,
    # then CMD ok, none (no list, or no key on it) or error. One read at a
    # time per contact.
    method Fetch {bare cmd} {
        if {[dict exists $Reading $bare]} { dict lappend Reading $bare $cmd; return }
        if {!$Live} { {*}$cmd error; return }
        dict set Reading $bare [list $cmd]
        dict set Asked $bare [tacky::clock seconds]
        $client iq request -type get -to $bare -payload [j pubsub -ns $::tacky::xmpp::client::ox::NS_PUBSUB {
            j items -node $::tacky::xmpp::client::ox::NODE_LIST -max_items 1
        }] -command [::tacky::xmpp::client::ox::Here {*}[mymethod OnPeerList $bare]]
    }

    method Fetched {bare how} {
        set cmds [dict getdef $Reading $bare {}]
        dict unset Reading $bare
        foreach cmd $cmds { {*}$cmd $how }
    }

    method OnPeerList {bare stanza} {
        if {![dict exists $Reading $bare]} return
        set ok [expr {[xsearch $stanza -get @type] eq "result"}]
        # "They have none" only from an answer that says so: the node is
        # not there, or closed to us. Anything else is no news, a domain not
        # found with it: our own server says so of everybody while its
        # resolver or its link is down.
        if {!$ok && [dict get [stanza_error $stanza] condition] ni {item-not-found not-authorized
                forbidden not-allowed feature-not-implemented service-unavailable}} {
            $self Fetched $bare error
            return
        }
        set entries {}
        if {$ok} {
            set entries [lrange [::tacky::xmpp::client::ox::ListEntries \
                [xsearch $stanza pubsub items item public-keys-list -get node]] \
                0 [expr {$::tacky::xmpp::client::ox::PEER_KEYS_MAX - 1}]]
        }
        set known [$self PeerKeys $bare]
        set want [lmap e $entries {
            lassign $e f d
            if {[dict exists $known $f] && [dict get $known $f date] eq $d} continue
            set f
        }]
        set token [incr Serial]
        dict set KeyReads $token [dict create bare $bare listed $entries left [llength $want] got {}]
        if {![llength $want]} { $self PeerRead $token; return }
        foreach f $want {
            $client iq request -type get -to $bare -payload [j pubsub -ns $::tacky::xmpp::client::ox::NS_PUBSUB {
                j items -node $::tacky::xmpp::client::ox::NODE_LIST:$f -max_items 1
            }] -command [::tacky::xmpp::client::ox::Here {*}[mymethod OnPeerKey $token $f]]
        }
    }

    method OnPeerKey {token fpr stanza} {
        if {![dict exists $KeyReads $token]} return
        # Kept down to its holder's newest self-signatures (`minimal`), so
        # that no message pays again for what else a key carries.
        set k [Decode [xsearch $stanza pubsub items item pubkey data -get body]]
        if {$k ne ""} {
            if {![catch {::tacky::openpgp minimal $k} m opts]} {
                if {[string length $m] <= $::tacky::xmpp::client::ox::PEER_KEY_BYTES
                        && [string toupper [::tacky::openpgp fingerprint $m]] eq $fpr
                        && [NamesOwner $m [dict get $KeyReads $token bare]]} {
                    dict set KeyReads $token got $fpr $m
                }
            } elseif {[lindex [dict get $opts -errorcode] end] eq "REVOKED"
                    && ![catch {::tacky::openpgp fingerprint $k} f] && [string toupper $f] eq $fpr} {
                # Signed by the key itself, so nobody else can say it.
                dict set KeyReads $token revoked $fpr 1
            }
        }
        dict set KeyReads $token left [expr {[dict get $KeyReads $token left] - 1}]
        if {[dict get $KeyReads $token left] == 0} { $self PeerRead $token }
    }

    # Whether a user id of KEY is BARE's: XEP-0373's xmpp:<JID>, or the address
    # in the form mail writes it (a 1.3 beta's key, Delta Chat's).
    proc NamesOwner {key bare} {
        foreach u [dict get [::tacky::openpgp info $key] userids] {
            set u [string trim $u]
            if {![regexp {^xmpp:([^?]+)$} $u -> a] && ![regexp {<(?:xmpp:)?([^<>]+)>$} $u -> a]} { set a $u }
            if {![catch {jid norm $a} a] && $a eq $bare} { return 1 }
        }
        jlog inform "ox: a key on $bare's list names somebody else; not taken"
        return 0
    }

    method PeerRead {token} {
        set r [dict get $KeyReads $token]
        dict unset KeyReads $token
        set bare [dict get $r bare]
        set rec [$self Peer $bare]
        set keys [dict get $rec keys]
        set now [tacky::clock seconds]
        dict for {f k} $keys { dict set keys $f listed 0 }
        foreach e [dict get $r listed] {
            lassign $e f d
            if {[dict exists $r revoked $f]} {
                # For good, whatever copy of it is served later. The key
                # stays for the messages it signed; one never read before is
                # noted without it, for the host to be told why.
                jlog inform "ox: $bare revoked the OpenPGP key $f"
                dict set keys $f [dict merge [dict create key "" trust undecided first $now] \
                    [dict getdef $keys $f {}] [dict create date $d listed 1 revoked 1]]
            } elseif {[dict exists $r got $f]} {
                set k [dict getdef $keys $f [dict create trust undecided first $now]]
                dict set keys $f [dict merge $k [dict create key \
                    [binary encode base64 [dict get $r got $f]] date $d listed 1]]
            } elseif {[dict exists $keys $f]} {
                # Its node did not answer: the key as it was.
                dict set keys $f listed 1
            }
        }
        # Keys off the list are kept for the messages they signed, the
        # oldest nobody decided on dropped first.
        set over [expr {[dict size $keys] - $::tacky::xmpp::client::ox::PEER_KEYS_KEPT}]
        dict for {f k} $keys {
            if {$over <= 0} break
            if {![dict get $k listed] && [dict get $k trust] eq "undecided"} {
                dict unset keys $f
                incr over -1
            }
        }
        set new [dict create at $now keys $keys]
        set changed [expr {$keys ne [dict get $rec keys]}]
        $self SavePeer $bare $new
        if {$changed} { $self EmitTrust $bare }
        set listed 0
        dict for {f k} $keys { incr listed [dict get $k listed] }
        $self Fetched $bare [expr {$listed ? "ok" : "none"}]
    }

    # Held sends to BARE tried again (message.tcl OnOmemoSessionReady).
    method Wake {bare} {
        if {![dict exists $HeldFor $bare]} return
        dict unset HeldFor $bare
        $client bus publish ox:<SessionReady> -jid $bare
    }
    method WakeAfter {bare how} { $self Wake $bare }

    # ------------------------------------------------------------ trust

    method TrustRows {bare} {
        set out {}
        dict for {f k} [$self PeerKeys $bare] {
            set own [expr {$bare eq [$self Me] && $f eq [$self fingerprint]}]
            lappend out [dict create fingerprint $f trust [if {$own} {string cat trusted} else {dict get $k trust}] \
                usable [$self KeyUsable $bare $f] active [dict get $k listed] \
                revoked [dict getdef $k revoked 0] encrypts [expr {$own || [Encrypts $k]}] \
                created [dict get $k date] first_seen [dict get $k first]]
        }
        lsort -command {apply {{a b} {
            set d [expr {[dict get $b active] - [dict get $a active]}]
            if {$d} { return $d }
            string compare [dict get $b created] [dict get $a created]
        }}} $out
    }

    method EmitTrust {bare} { $client emit ox <TrustList> -jid $bare -trustList [$self TrustRows $bare] }

    method ChatOf {jid} {
        if {[catch {jid norm [jid bare $jid]} bare] || [string first @ $bare] < 0} {
            Fail JID "not a contact's address: $jid"
        }
        return $bare
    }

    method trust_list {args} {
        set bare [$self ChatOf [dict get $args -jid]]
        set cmd [dict getdef $args -command ""]
        if {$cmd eq ""} { return [$self TrustRows $bare] }
        if {!$Live} { tacky::clock after idle [list {*}$cmd [$self TrustRows $bare]]; return }
        $self Fetch $bare [mymethod TrustListRead $bare $cmd]
        return
    }
    method TrustListRead {bare cmd how} { {*}$cmd [$self TrustRows $bare] }

    tackymethod trust {args} {
        set bare [$self ChatOf [dict get $args -jid]]
        set fpr [string toupper [string map {" " "" : ""} [dict get $args -fingerprint]]]
        set state [dict get $args -state]
        if {$state ni {trusted undecided untrusted}} { Fail TRUST "no such trust: $state" }
        set rec [$self Peer $bare]
        if {![dict exists $rec keys $fpr]} { Fail NO_KEY "$bare has no OpenPGP key $fpr here" }
        dict set rec keys $fpr trust $state
        $self SavePeer $bare $rec
        $self EmitTrust $bare
        # A send that waited for a key to be trusted fails on its own; one
        # held for keys is tried with what the user just said.
        $self Wake $bare
        return $fpr
    }

    # ------------------------------------------------------------ a chat's choice

    tackymethod is_enabled {args} {
        $client message OpenpgpChosen [$self ChatOf [dict get $args -jid]]
    }

    tackymethod set_enabled {args} {
        set jid [dict get $args -jid]
        set v [expr {!![string is true -strict [dict get $args -value]]}]
        set bare [$self ChatOf $jid]
        if {$v} {
            # XEP-0374 is one to one: no room, no occupant of one, not
            # ourselves, no secret chat.
            if {[string match {*\?join} $jid] || [jid resource $jid] ne ""
                    || (![catch {$client muc is_joined -jid $bare} j] && $j)} {
                Fail ROOM "OpenPGP is for one-to-one chats: $jid"
            }
            if {$bare eq [$self Me]} { Fail SELF "OpenPGP is not used in the chat with oneself" }
        }
        $client setting set -key openpgp.chat.$bare -value $v
        $client emit ox <Enabled> -jid $bare -value $v
        if {$v} {
            if {$Live} {
                if {![dict size $Key]} { $self ensure [list apply {{f} {}}] }
                $self Fetch $bare [list apply {{how} {}}]
            }
            # What was written before and has not left goes under it too.
            $client bus publish ox:<SwitchedOn> -jid $bare
        } else {
            # What still waited to be sealed is not sent by another way.
            $client bus publish ox:<SwitchedOff> -jid $bare
        }
        return $v
    }

    # Whether a message to J would go now, and why not: `no_key` (this
    # device has none of the account's), `key_elsewhere`, `peer_unknown` (their
    # keys not read yet), `peer_no_key`, `peer_key_unusable` (all they have
    # are revoked or expired), `peer_untrusted`; "" when it would.
    tackymethod chat_state {args} {
        set bare [$self ChatOf [dict get $args -jid]]
        set n [llength [$self SendKeys $bare]]
        set why [$self WhyNot $bare]
        dict create jid $bare enabled [$client message OpenpgpChosen $bare] \
            sendable [expr {$why eq ""}] reason $why keys $n
    }

    method WhyNot {bare} {
        if {![dict size $Key]} { return [expr {[llength $PepList] ? "key_elsewhere" : "no_key"}] }
        if {[llength [$self SendKeys $bare]]} { return "" }
        set rec [$self Peer $bare]
        set listed 0
        dict for {f k} [dict get $rec keys] {
            if {![dict get $k listed]} continue
            if {[Encrypts $k]} { return peer_untrusted }
            set listed 1
        }
        if {$listed} { return peer_key_unusable }
        expr {[dict get $rec at] ? "peer_no_key" : "peer_unknown"}
    }

    # ------------------------------------------------------------ sending (message.tcl)

    proc NotReady {why} { return -code error -errorcode {TACKY_OMEMO_NOT_READY OPENPGP} $why }
    proc Terminal {what why} { return -code error -errorcode [list TACKY_OMEMO_TERMINAL $what] $why }

    # NODES (and BODY) for CHAT inside one <openpgp/>, to every used key of
    # the contact and ours.
    method Seal {chat nodes {check 0}} {
        set bare [$self ChatOf $chat]
        if {![dict size $Key]} {
            if {$NoKeyAt + $::tacky::xmpp::client::ox::NO_KEY_S < [tacky::clock seconds]} { set NoKey "" }
            if {!$Live || (![llength $PepList] && $NoKey eq "")} {
                # Made at the first send, once the session says none exists.
                # Heard by this send too when somebody else asked for it
                # first (set_enabled, the host's `ensure`), once a contact.
                set held [dict exists $HeldFor $bare]
                dict set HeldFor $bare 1
                if {!$held || ![llength $Waiting]} { $self ensure [mymethod KeyMade $bare] [mymethod KeyNotMade $bare] }
                NotReady "the account's OpenPGP key is not ready"
            }
            Terminal NO_KEY [if {$NoKey ne ""} {set NoKey} else {$self Elsewhere}]
        }
        set keys [$self SendKeys $bare]
        # The list as this session read it, within the hour.
        set asked [dict getdef $Asked $bare 0]
        if {[dict exists $Reading $bare] || $asked + $::tacky::xmpp::client::ox::PEER_TTL < [tacky::clock seconds]} {
            dict set HeldFor $bare 1
            # Under way already (set_enabled, trust_list and a list event
            # start one that wakes nobody), its answer wakes this send too.
            if {$Live} { $self Fetch $bare [mymethod WakeAfter $bare] }
            NotReady "reading the OpenPGP keys of $bare"
        }
        if {![llength $keys]} {
            if {!$Live} {
                dict set HeldFor $bare 1
                NotReady "not connected"
            }
            Terminal NO_PEER_KEY [dict get {
                peer_unknown   "their OpenPGP keys could not be read"
                peer_no_key    "they have no OpenPGP key"
                peer_key_unusable "their OpenPGP key is revoked or expired"
                peer_untrusted "none of their OpenPGP keys is trusted"
            } [$self WhyNot $bare]]
        }
        dict for {f k} [$self PeerKeys [$self Me]] {
            if {[dict get $k trust] eq "trusted" && $f ne [dict get $Key fpr] && [Encrypts $k]} {
                lappend keys [binary decode base64 [dict get $k key]]
            }
        }
        if {[catch {::tacky::xmpp::ox signcrypt [list $bare] $nodes [list {*}$keys [$self public]] [$self secret] digest} el]} {
            Terminal FAILED "the message was not encrypted: $el"
        }
        if {!$check} {
            dict set Sealing [Short [dict get $el body]] [list [tacky::clock seconds] $digest]
            if {[dict size $Sealing] > $::tacky::xmpp::client::ox::WAIT_MAX} {
                dict unset Sealing [lindex [dict keys $Sealing] 0]
            }
        }
        return $el
    }

    method KeyMade {bare fpr} { $self Wake $bare }
    # The rows held for a key that cannot be made here hear why at once.
    method KeyNotMade {bare why} {
        if {!$Live} return
        jlog inform "ox: no OpenPGP key to send with: $why"
        set NoKey $why
        set NoKeyAt [tacky::clock seconds]
        $self Wake $bare
    }

    method encrypt_message {chat body {nodes {}}} {
        set payload $nodes
        if {$body ne ""} { set payload [linsert $nodes 0 [j body -body $body]] }
        list [$self Seal $chat $payload]
    }
    method encrypt_bodiless {chat nodes args} { $self Seal $chat $nodes }

    # The verbs of a chat's sealer (message.tcl Sealer), beside those two.
    method encrypt_envelope {chat nodes} { $self Seal $chat $nodes }
    method envelope_check {chat} {
        # Sealing is all a check costs, and says what is missing.
        if {[catch {$self Seal $chat {} 1} err opts]} { return [list [dict get $opts -errorcode] $err] }
        return ""
    }
    method IsEnabled {chat} { return 1 }
    method last_bodiless_legacy {} { return 0 }
    method EnvelopeAlone {chat} { return 1 }
    method CarriesContent {chat} { expr {[$self WhyNot [$self ChatOf $chat]] eq ""} }
    method DefaultPlaintext {chat} { return 0 }
    method onV2 {chat} { return 1 }
    method last_left_out {} { return {} }

    # ------------------------------------------------------------ receiving

    proc OxNode {stanza} {
        lindex [xsearch $stanza openpgp -ns $::tacky::xmpp::client::ox::NS] 0
    }

    # The contact whose keys a message's signature is checked against, ""
    # for no usable from; ourselves for our own copy.
    method SignerOf {stanza} {
        set from [xsearch $stanza -get @from]
        if {$from eq "" || [catch {jid norm [jid bare $from]} bare]} { return "" }
        return $bare
    }

    # Whether BARE's keys are read for a signature nobody known made: a
    # contact's (asking tells them we are here), not read just now; being
    # read already, that answer will do.
    method MayFetch {bare} {
        if {!$Live || $bare in [list "" [$self Me]]} { return 0 }
        if {[dict exists $Reading $bare]} { return 1 }
        if {[dict getdef $Asked $bare 0] + $::tacky::xmpp::client::ox::FETCH_GAP > [tacky::clock seconds]} { return 0 }
        $self IsContact $bare
    }

    # Whether BARE is on our roster, subscribed either way.
    method IsContact {bare} {
        expr {![catch {$client roster subscription -jid $bare} sub] && $sub in {to from both}}
    }

    # Whether STANZA is one decryptForwarded opens.
    method Sealed {stanza} {
        expr {[$self Usable] && [xsearch $stanza -get @type] ni {error groupchat} && [OxNode $stanza] ne ""}
    }

    # ------------------------------------------------------------ replays

    # A stanza's own ids, what a copy of it (a carbon, the archive's) has too.
    proc IdsOf {stanza} {
        Short "[xsearch $stanza -get @id]\n[xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id]"
    }

    # A signed envelope DIGEST of the time TIME, come in a stanza of the ids
    # IDS: 1 when it is a replay. The first is noted and a message. After
    # it, one with other ids is not: whoever carries our messages can wrap
    # what was once said in a new stanza. Nor one with the same ids that
    # comes LIVE, whose first was handled; the archive's is, for its row's
    # archive id and for a store that lost the row.
    method Seen {digest time ids live} {
        set t [$store module_get_text $accountId $::tacky::xmpp::client::ox::MODULE seen.$digest]
        if {$t eq ""} {
            $self Note $digest $time $ids
            return 0
        }
        if {!$live && [lindex $t 1] eq $ids} { return 0 }
        jlog inform "ox: an OpenPGP message that came before is not taken again"
        return 1
    }

    method Note {digest time ids} {
        $self Put seen.$digest [list $time $ids]
        if {[incr Noted] == 1 || $Noted > $::tacky::xmpp::client::ox::SEEN_MAX / 10} {
            set Noted 1
            tacky::clock after idle [::tacky::xmpp::client::ox::Here {*}[mymethod PruneSeen]]
        }
    }

    # The oldest of the noted past SEEN_MAX, by their signed time, go.
    method PruneSeen {} {
        set all {}
        foreach {k v} [$store module_prefix $accountId $::tacky::xmpp::client::ox::MODULE seen.] {
            lappend all [list [lindex $v 0] $k]
        }
        set over [expr {[llength $all] - $::tacky::xmpp::client::ox::SEEN_MAX}]
        if {$over <= 0} return
        $store commit [lmap e [lrange [lsort -integer -index 0 $all] 0 $over-1] {
            ::tacky::core::storage::op_module_delete $accountId $::tacky::xmpp::client::ox::MODULE [lindex $e 1]
        }]
    }

    # STANZA was written (client.tcl write): the id our envelope went under,
    # so that a server cannot bring it back as another message of ours.
    method Wrote {stanza} {
        if {![dict size $Sealing]} return
        set el [OxNode $stanza]
        if {$el eq ""} return
        set k [Short [dict get $el body]]
        if {![dict exists $Sealing $k]} return
        lassign [dict get $Sealing $k] time digest
        dict unset Sealing $k
        $self Note $digest $time [IdsOf $stanza]
    }

    # The live chain: a 1:1 <openpgp/>. One with a mail gateway's <mail/>
    # beside it is not XEP-0374's.
    method OnMessage {stanza} {
        if {[xsearch $stanza -get @type] in {error groupchat}} { return 0 }
        if {[OxNode $stanza] eq "" || [xsearch $stanza mail -ns https://ns.another.im/mail/0 -get node] ne ""} {
            return 0
        }
        # With no key here it is the foreign-encryption notice (omemo.tcl).
        if {![$self Usable]} { return 0 }
        set bare [$self SignerOf $stanza]
        set us [$self LiveUs $bare $stanza]
        set at [expr {$us / 1000000}]
        # In the order they came: behind one that waits.
        if {[dict exists $PeerWait $bare]} {
            if {[llength [dict get $PeerWait $bare]] < $::tacky::xmpp::client::ox::WAIT_MAX} {
                $self Wait $bare $stanza $us
            } else {
                $self Deliver $stanza $at
            }
            return 1
        }
        if {[catch {$self Open $stanza $at 1} n opts]} { set n [$client message Unopened $stanza $n $opts] }
        if {$n eq ""} { return 1 }
        if {[dict getdef $n unsigned 0] && [$self MayFetch $bare]} {
            $self Wait $bare $stanza $us
            $self Fetch $bare [mymethod OnSignerKeys $bare]
            return 1
        }
        $client message OnMessage $n
        return 1
    }

    # When a live STANZA of BARE was sent as far as its <time/> is held to
    # it (Open), microseconds: our server's word on one it held for us
    # (message stamps trusted), else now. A <delay/> anybody else wrote is not
    # asked: the sender could bring an old envelope back with it.
    method LiveUs {bare stanza} {
        if {![catch {$client message stamps trusted $bare $stanza} us] && [string is entier -strict $us]} { return $us }
        tacky::clock microseconds
    }

    # STANZA waits for BARE's keys, in the store too (`wait.<n>`): a process
    # that ends meanwhile has acked it, and reads it again (ReadWaits).
    method Wait {bare stanza us} {
        set key ""
        set xml [::tacky::core::xml::write $stanza]
        if {[string length $xml] <= $::tacky::xmpp::client::ox::WAIT_BYTES
                && [dict size $WaitKeys] < $::tacky::xmpp::client::ox::WAIT_KEPT} {
            set key wait.[format %020ld-%06d [tacky::clock microseconds] [incr Serial]]
            $self Put $key [dict create bare $bare us $us xml $xml]
            dict set WaitKeys $key 1
        }
        dict lappend PeerWait $bare [list $stanza [expr {$us / 1000000}] $key]
    }

    # What an earlier run left waiting, in the order it came: asked for at
    # the next session (OnReady), with the time it came as our server's
    # <delay/>.
    method ReadWaits {} {
        set me [$client cget -jid]
        foreach key [lsort [dict keys [$store module_prefix $accountId $::tacky::xmpp::client::ox::MODULE wait.]]] {
            dict set WaitKeys $key 1
            if {[catch {
                set w [$store module_get_text $accountId $::tacky::xmpp::client::ox::MODULE $key]
                set stanza [lindex [dict get [::tacky::core::xml::parse \
                    "<w xmlns='jabber:client'>[dict get $w xml]</w>"] children] 0]
                if {[dict get $stanza tag] ne "message"} { error "no message" }
                set us [dict get $w us]
                set stanza [::tacky::callinbox::stamped $stanza $us [jid domain $me] $me]
                dict lappend PeerWait [dict get $w bare] [list $stanza [expr {$us / 1000000}] $key]
            } err]} {
                jlog warn "ox: a message that waited for its sender's keys does not read: $err"
                $self WaitOver $key
            }
        }
    }

    method WaitOver {key} {
        if {$key eq ""} return
        dict unset WaitKeys $key
        $store commit [list [::tacky::core::storage::op_module_delete $accountId \
            $::tacky::xmpp::client::ox::MODULE $key]]
    }

    method OnSignerKeys {bare how} {
        set waiting [dict getdef $PeerWait $bare {}]
        dict unset PeerWait $bare
        foreach w $waiting {
            lassign $w stanza at key
            $self Deliver $stanza $at
            $self WaitOver $key
        }
    }

    method Deliver {stanza at} {
        set n [$self Open $stanza $at 1]
        if {$n ne ""} { $client message OnMessage $n }
    }

    # An archived <openpgp/> (message.tcl Open): opened with the keys known
    # now, or the node. A contact's whose signer is not known yet is noted,
    # to be told once their keys are read (Sign). "" for a replay.
    method decryptForwarded {node {ts ""}} {
        if {[xsearch $node -get @type] in {error groupchat}} { return $node }
        if {[OxNode $node] eq "" || [xsearch $node mail -ns https://ns.another.im/mail/0 -get node] ne ""
                || ![$self Usable]} {
            return $node
        }
        set at [expr {[string is entier -strict $ts] && $ts > 0 ? $ts / 1000000 : ""}]
        set n [$self Open $node $at]
        if {$n eq ""} { return "" }
        set bare [$self SignerOf $node]
        if {[dict getdef $n unsigned 0] && [xsearch $node -get @id] ne ""
                && ([dict exists $Unsigned $bare] || [$self MayFetch $bare])} {
            set first [expr {![dict exists $Unsigned $bare]}]
            dict lappend Unsigned $bare [list $node $at $ts]
            dict set Unsigned $bare [lrange [dict get $Unsigned $bare] end-[expr {
                $::tacky::xmpp::client::ox::WAIT_MAX - 1}] end]
            if {$first} { $self Fetch $bare [mymethod OnUnsignedKeys $bare] }
        }
        return $n
    }

    method OnUnsignedKeys {bare how} {
        # After the page that brought them is stored.
        tacky::clock after idle [::tacky::xmpp::client::ox::Here {*}[mymethod Sign $bare]]
    }

    # The archived rows of BARE that had no signer checked again, the row
    # told whose it is.
    method Sign {bare} {
        set rows [dict getdef $Unsigned $bare {}]
        dict unset Unsigned $bare
        foreach r $rows {
            lassign $r node at ts
            set n [$self Open $node $at]
            set fp [dict getdef $n sender_fp ""]
            if {$fp eq ""} continue
            if {[catch {$client message SetSigner $bare [xsearch $node -get @id] $fp $node $ts} err]} {
                jlog warn "ox: an archived message not told its signer: $err"
            }
        }
    }

    # STANZA's <openpgp/> opened into a plaintext stanza (openpgp_decrypted,
    # sender_fp pgp:<signer> with openpgp_time, when it was signed, and
    # openpgp_sealed for a key we use; `unsigned` 1 when no key known here
    # signed it), its notice row when it does not open, or "" for a replay,
    # LIVE 1 for one that is not the archive's. AT: when it was sent by its
    # carrier's word (LiveUs, the archive's stamp), "" for now.
    method Open {stanza at {live 0}} {
        set bare [$self SignerOf $stanza]
        if {[catch {::tacky::xmpp::ox opencrypt [OxNode $stanza] [if {$OpenWith ne ""} {set OpenWith} else {$self secret}] [$self SignerKeys $bare] $at} r]} {
            jlog inform "ox: an OpenPGP message does not open: [lindex $::errorCode 1]"
            return [$self Unreadable $stanza]
        }
        # <to/> must name the addressee: us, or for our own copy the peer.
        set want [$self Me]
        if {$bare eq $want} { catch {set want [jid norm [jid bare [xsearch $stanza -get @to]]]} }
        if {$want ni [dict get $r to]} {
            jlog inform "ox: an OpenPGP message for someone else refused"
            return [$self Unreadable $stanza]
        }
        set signer [dict get $r signer]
        if {$signer ne "" && [$self Seen [dict get $r digest] [dict get $r time] [IdsOf $stanza] $live]} {
            return ""
        }
        set n [$self Outer $stanza [dict get $r payload]]
        dict lappend n children {*}[dict get $r payload]
        dict set n openpgp_decrypted 1
        if {$signer eq ""} {
            dict set n sender_fp ""
            dict set n unsigned 1
        } else {
            dict set n sender_fp pgp:$signer
            dict set n openpgp_time [dict get $r time]
            if {[$self KeyUsable $bare $signer]} { dict set n openpgp_sealed 1 }
        }
        return $n
    }

    # STANZA with none of its content: its attributes and what may stand
    # beside a whole envelope, the server's word (omemo.tcl's rule for OMEMO
    # 2), less what INSIDE says itself.
    method Outer {stanza {inside {}}} {
        set said [lmap c $inside { list [dict getdef $c ns ""] [dict get $c tag] }]
        set kids [lmap c [dict get $stanza children] {
            if {![::xmpp::client::omemo::outsideOk $c v2]
                    || [list [dict getdef $c ns ""] [dict get $c tag]] in $said} continue
            set c
        }]
        set n [dict create tag message attrs [dict get $stanza attrs] children $kids body "" tail {} \
            ns [dict getdef $stanza ns ""]]
        if {[dict exists $stanza archived]} { dict set n archived [dict get $stanza archived] }
        return $n
    }

    # The <openpgp/> stays in it, for another key of the account (OpenOld).
    method Unreadable {stanza} {
        set n [$self Outer $stanza]
        dict lappend n children [OxNode $stanza]
        dict lappend n children [j body -body $::tacky::xmpp::client::ox::FALLBACK_BODY]
        dict set n unreadable unreadable:urn:xmpp:openpgp:0
        return $n
    }
}
