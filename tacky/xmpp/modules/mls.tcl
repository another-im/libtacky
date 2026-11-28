# tacky_mls - Messaging Layer Security (RFC 9420) for a group chat's
# messages (https://ns.another.im/mls/0, docs/protocol/mls-0.md). One per account.
# Experimental, since 1.3.0, and only in a build made with WITH_MLS=1.
#
# OMEMO wraps a message's key once per device, so a room's message grows
# with the room. MLS keeps one group secret that every member derives, and a
# message costs nothing per member. This module runs an MLS group beside a
# room: the room stays an ordinary XEP-0045 room (members-only and
# non-anonymous, as OMEMO's), the server sees ordinary groupchat stanzas,
# and a client that does not speak this sees a line saying so in place of
# each message.
#
# The state is tacky::mls's (ext/mls over OpenMLS): this device's signature
# key, its key packages, its groups. One group per room, its id the room's
# bare JID. Saved through the account's module store after every change.
#
# Who a member is. An MLS credential here states
#     <bare JID>/<OMEMO device id>/<base64 signature>
# the signature the device's OMEMO identity made over
#     NS 0x00 <bare JID> 0x00 <device id> 0x00 <MLS signature key>
# so whoever pinned that device's OMEMO identity can check that the MLS key
# is its own. A credential that does not check is never added, and a
# message from one is not shown. A device is added only when OMEMO would
# encrypt to it (omemo Usable: trusted, or undecided under blind trust),
# and removed once OMEMO would not (untrusted, compromised, off its JID's
# device list), once its JID loses its affiliation, or once it said
# `leave`. Rows it opens are `encryption` mls, `sender_fp` the sender's
# OMEMO fingerprint, and untrusted_sender as OMEMO's.
#
# Whoever speaks next. Before a message is sealed the sending device
# reconciles the group with the room: its members (muc members) x their
# devices' key packages x OMEMO's trust -> devices to add (at most ADD_MAX a
# commit, the group at most DEVICES_MAX) and leaves to remove. Either is a
# commit to the room, applied when the room hands it back; the message then
# goes. Not more than once a SYNC_GAP_MS unless a marker came. One commit
# removes and adds (by value, OpenMLS's commit builder).
#
# Key packages. One package per item of the PEP node NS (open, max items,
# persistent): `kp-<16 hex of its reference>`, KP_COUNT of them, and the
# last-resort one `kp-last-<device>` (last='1'), used when no other is
# left and replaced weekly. An adder takes a random one-time item; the
# joiner retracts the item its welcome used and tops up.
#
# In the room, a groupchat message carries
#     <mls xmlns=NS type='application|commit'>B64 MLS message</mls>
# beside a <body/> that says what it is, for a client that cannot read it,
# a XEP-0380 hint and <store/>. An application message's plaintext is a
# XEP-0420 envelope (urn:xmpp:sce:1: <content/>, <rpad/> to a 256-byte
# bucket, <from/>, <to/> the room, <time/>) holding the message's own
# children; what the server or room needs stays outside (OUTSIDE). A
# reader checks the envelope's <from/>, the credential's JID and the real
# JID the room names for the occupant all agree.
#
# Markers, bodyless groupchat messages with <store/>:
#     <mls xmlns=NS type='hello|rejoin|leave' device='D'/>
# hello: a device of a member that has no group for the room and wants in;
# rejoin: a device out of step (an epoch it never saw); leave: a device that
# turned MLS off for the room. Whoever speaks next acts on them.
#
# A welcome goes to each added member's bare JID as a chat message,
#     <mls xmlns=NS type='welcome' room='ROOM'>B64</mls>
# which every device of theirs tries and the one it is for can open. One is
# taken only for a room this client is in, when its group is the room's,
# when the member whose signature its group info carries is the account
# that sent it and has an affiliation in the room, and when this device
# asked for one: it holds no group for the room, or made one whose first
# commit is not applied yet, or said rejoin lately and the welcome carries
# its group on (OnWelcome, Asked).
#
# Order. The room relays every message to everyone in one order, and that
# order decides between two commits made for the same epoch: the one the
# room relayed first counts. A device sends its commit, keeps it pending,
# and applies it when the room hands it back; if another device's commit
# for that epoch comes first and applies, its own is dropped and its change
# made again. A commit that does not apply drops nothing. Two devices that
# made the room's group at once: the one whose first commit came second
# meets a first-epoch commit it cannot apply, drops that first commit (not
# its group) and says hello; the other's welcome then replaces its group,
# and with none in HELLO_RETRY_MS (the commit was garbage) its first commit
# goes again (Contested).
#
# Tacky API (mls):
#   available                  -> whether this build carries MLS
#   enable -jid ROOM           turn it on for a room (refused: not_available,
#                              not_private, members_without_mls,
#                              members_untrusted, too_many_devices)
#   disable -jid ROOM          this device sends in the clear again, says leave
#   status -jid ROOM           -> MlsStatus
#   members -jid ROOM          -> {MlsMember ...}
#   <Status> -jid ROOM -on -ready -members -people -epoch -strangers -full
#
# A MUX channel with MLS (https://ns.another.im/mls/1, docs/protocol/
# mls-1.md, since 1.3.0-rc1) is the component Ds's (mlschannel.tcl):
#   channel_join -jid C        into its group (external commit)
#   channel_leave -jid C       out of it (a SelfRemove)
#   channel_status -jid C      -> MlsChannelStatus
#   channel_members -jid C     -> {MlsChannelDevice ...}
#   channel_enable -jid C ?-on 1|0?   an owner turns MLS on or off
#   channel_remove -jid C -leaf N ?-reason R?   ask the service to remove a device
#   channel_set -jid C -history_from_members 0|1
#   channel_unlock -jid C      the user confirms a downgrade (state locked)
#   channel_invite -jid C -to JID ?-reason R?   an invitation (the only way in)
#   <ChannelStatus> -jid C -state ... (MlsChannelStatus's fields)
# outgoing, seals and decryptForwarded hand a channel's business to it.

catch {package require tacky::xmpp::sce}
package require tacky::crypto

# A ciphertext's SHA-256 as lowercase hex, what the replay and own-echo
# memories key by (the same text tcllib's sha2::sha256 -hex gave, so the
# memories kept in the store still match): tacky::crypto's native digest,
# since the pure-Tcl one cost 0.8 ms a KiB on a desktop, on every MLS
# message sent, reflected and received (mlschannel.tcl too).
proc ::tacky::MlsCtHash {bytes} {
    binary encode hex [::tacky::crypto::digest sha-256 $bytes]
}

tacky::type tacky_mls {
    option -client -readonly yes

    typevariable NS https://ns.another.im/mls/0
    # A MUX channel's profile, the service as Delivery Service (since
    # 1.3.0-rc1): mlschannel.tcl, this module's component Ds.
    typevariable NS1 https://ns.another.im/mls/1
    typevariable MODULE mls
    # One-time key packages kept published.
    typevariable KP_COUNT 10
    # How long the members of a room are not looked up again.
    typevariable SYNC_GAP_MS 60000
    # Key packages in one commit; devices in a group (§4.11 of the design).
    typevariable ADD_MAX 32
    typevariable DEVICES_MAX 128
    # The epochs back a message still opens (tacky-mls PAST_EPOCHS).
    typevariable PAST_EPOCHS 8
    # Messages opened that are remembered, against a replay.
    typevariable REPLAY_KEEP 64
    typevariable HELLO_RETRY_MS 120000
    typevariable HELLO_HOURLY_MS 3600000
    typevariable REJOIN_GAP_MS 120000
    # A commit of ours the room has not handed back is written again after
    # each of these, the same bytes, then dropped and its change made again.
    typevariable RESEND_MS {30000 60000 120000 240000 480000}
    typevariable DAY_MS 86400000
    # A one-time key package is replaced once this old: half of OpenMLS's
    # default lifetime (84 days, which `validate` enforces), so an adder
    # never finds only expired ones and falls back to the last-resort one.
    typevariable KP_REFRESH_MS [expr {42 * 86400000}]
    # A group of more devices than this updates weekly, not daily.
    typevariable UPDATE_SLOW_OVER 50
    typevariable TICK_MS 3600000
    # How long a lookup waits for the members' OMEMO keys to be pinned.
    typevariable PIN_WAIT_MS 10000
    # A leaf's key fetch that ended with no key (its server slow or away,
    # its bundle not published yet) is made again after this long, doubled
    # each time up to PIN_RETRY_MAX_MS, a little jitter on top: a fetch
    # that failed is no fact about the device.
    typevariable PIN_RETRY_MS 30000
    typevariable PIN_RETRY_MAX_MS 600000
    # A device off its JID's device list as held here has that list read
    # again before it is judged (Reread), at most once this long a device.
    typevariable LIST_REREAD_MS 600000
    typevariable FALLBACK "This message is encrypted with MLS, which this app cannot read."
    # Children of a message that stay beside the ciphertext: what the
    # server, the room or the archive needs to see, and the signals with no
    # content of their own (chat states, markers, call invites).
    typevariable OUTSIDE {
        origin-id urn:xmpp:sid:0  stanza-id urn:xmpp:sid:0
        store urn:xmpp:hints  no-store urn:xmpp:hints  no-copy urn:xmpp:hints
        no-permanent-store urn:xmpp:hints  no-notify urn:xmpp:hints
        delay urn:xmpp:delay  addresses http://jabber.org/protocol/address
        occupant-id urn:xmpp:occupant-id:0
        x http://jabber.org/protocol/muc#user  subject jabber:client
        mls https://ns.another.im/mls/0  encryption urn:xmpp:eme:0
        active http://jabber.org/protocol/chatstates
        composing http://jabber.org/protocol/chatstates
        paused http://jabber.org/protocol/chatstates
        inactive http://jabber.org/protocol/chatstates
        gone http://jabber.org/protocol/chatstates
        markable urn:xmpp:chat-markers:0  received urn:xmpp:chat-markers:0
        displayed urn:xmpp:chat-markers:0  acknowledged urn:xmpp:chat-markers:0
        request urn:xmpp:receipts  received urn:xmpp:receipts
        invite urn:xmpp:call-invites:0  accept urn:xmpp:call-invites:0
        reject urn:xmpp:call-invites:0  retract urn:xmpp:call-invites:0
        left urn:xmpp:call-invites:0
    }
    # What an envelope's content may not say: the server's side of a stanza.
    typevariable SERVER_SIDE {
        stanza-id urn:xmpp:sid:0  origin-id urn:xmpp:sid:0  delay urn:xmpp:delay
        occupant-id urn:xmpp:occupant-id:0  x http://jabber.org/protocol/muc#user
    }

    variable client
    # The MUX channels' profile (tacky_mls_channel).
    variable Ds ""
    # The tacky::mls handle, "" until first needed.
    variable Dev ""
    # room -> its state (Fresh)
    variable Rooms {}
    variable Published 0
    # Whether this session's key packages were held against the node.
    variable Reconciled 0
    # Messages this device sealed: sha256 hex -> what they held, for the
    # room's reflection (its row takes the stanza-id from it).
    variable Sent {}
    variable TickId ""
    # Bundle fetches a lookup waits for: token -> {room roster items left timer}
    variable Pins {}
    variable PinSerial 0
    # Welcomes to a room this client is not in yet (offline storage comes
    # before the joins): {room sender} -> {msgNode mls bytes}, the latest
    # of each sender for each room; WAIT_PER_SENDER rooms a sender (its
    # oldest out first) and WAIT_MAX in all (the room unknown,
    # nobody's membership can be checked yet, so one sender naming many
    # rooms evicts only its own).
    variable Waiting {}
    # Bundle fetches for a group's leaves whose OMEMO key is not pinned
    # here: JID/device -> pending (with its timer) or done (the fetch ended
    # with no key: the credential cannot check yet; `tries` so far, `timer`
    # the retry's, `room` the group asking).
    variable LeafPins {}
    # JID/device -> {at MS left N commands {...} serial S}: its JID's
    # device list read again for it at MS, it being off the list as held
    # (Reread); N profiles' reads still out, the commands called once none
    # is.
    variable ListReread {}
    # Messages opened from a leaf whose key was not pinned yet, held until
    # the fetch ends: ciphertext hash -> {got room node jid dev mam}. A
    # live one is not shown meanwhile and read again by the room's path
    # (LeafPinned); the archive's (mam 1) is a sealed placeholder row
    # (Held) read again in its turn (message.tcl SettleSealed), which comes
    # back here and finds the plaintext. Bounded: a catch-up page of a new
    # member's messages all wait for one key.
    variable Unpinned {}
    typevariable UNPINNED_MAX 256
    typevariable WAIT_MAX 64
    typevariable WAIT_PER_SENDER 4
    # Welcomes whose signer's OMEMO key is being fetched (mls-0 §3.4 rule
    # 3: a key not here yet is no fact against it): {jid/dev} -> list of
    # {room msgNode mls bytes tries}, looked at again when the fetch ends
    # (LeafPinned), at most WELCOME_PIN_TRIES fetches, WAIT_MAX in all.
    variable SignerWait {}
    typevariable WELCOME_PIN_TRIES 4
    # Application messages of a room this device holds no group for, come
    # while its welcome may be on the way (WelcomeDue: a commit of the room
    # seen, or a welcome to it waiting or being looked at), kept to be read
    # once the welcome is taken (PreWelcomed): ciphertext hash -> {room
    # node mam at}. The committer sends the welcome and the message it held
    # in one go (§3.7), so the message that caused the add reaches the new
    # device while it looks the welcome over; and a
    # device added while away finds the commit and the messages after it in
    # the room's archive before it takes the welcome from its own. A live
    # one is not shown meanwhile, the archive's is a sealed placeholder row
    # (PreHeld); none is kept past PREWELCOME_MS (then it is the sender's
    # line marked unreadable, ExpirePre), nor more than PREWELCOME_MAX at
    # once (the oldest goes so).
    variable PreWelcome {}
    # room -> the `after` of its next ExpirePre.
    variable PreTimers {}
    typevariable PREWELCOME_MS 60000
    typevariable PREWELCOME_MAX 256
    # A welcome due within this long before a restart is due again after
    # it (Restore): the archive hands the room's messages over again.
    typevariable WELCOME_DUE_RESTART_MS 600000
    # How long a device a commit added is remembered (`added`): a hello of
    # its is weighed by the hello's own time against the add (OnMarker), so
    # one the archive hands over again later is weighed as it was then.
    typevariable ADDED_KEEP_MS 86400000

    constructor args {
        $self configurelist $args
        set client $options(-client)
        # Said only by a build that carries it.
        if {![catch {package require tacky::mls}]} {
            $client caps addFeature $NS
            $client caps addFeature $NS1
        }
        set Ds [tacky_mls_channel ${selfns}::ds -client $client -mls $self]
        $client bus subscribe $self <Ready> [mymethod OnSession]
        # The OMEMO identity the credential is signed with may come later.
        $client bus subscribe $self omemo:<SelfReady> [mymethod OnReady]
        # A change of who belongs is reconciled at the next speak.
        $client bus subscribe $self muc:<MembersChanged> [mymethod OnMembersChanged]
        # A welcome that came before the room was joined is looked at then.
        $client bus subscribe $self muc:<Joined> [mymethod OnJoined]
        # Devices of ours wiped off every OMEMO list: their packages go.
        $client bus subscribe $self omemo:<Wiped> [mymethod OnWiped]
        $self Restore
    }

    # The rooms' state as stored (SaveRooms): what a restart keeps, the
    # commit of ours the room has not handed back and its welcome included.
    method Restore {} {
        set Rooms {}
        set kept [$self Stored rooms]
        if {[catch {dict size $kept}]} return
        dict for {room v} $kept {
            if {[catch {dict size $v}]} continue
            set r [$self Fresh]
            foreach k {on disabled left joined last_commit seen pending kind removing adding welcome
                    added raced applied_at welcome_due} {
                if {[dict exists $v $k]} { dict set r $k [dict get $v $k] }
            }
            # A welcome due when the process stopped (a commit of the room
            # seen, a welcome looked at) may still come: what the room's
            # archive hands over again meanwhile is kept for it afresh.
            set due [dict get $r welcome_due]
            if {$due > 0 && [$self Now] - $due < $WELCOME_DUE_RESTART_MS && [dict get $r joined] < 0} {
                dict set r welcome_due [$self Now]
            }
            dict set Rooms $room $r
        }
    }

    destructor {
        catch {$Ds destroy}
        catch {$client bus unsubscribe $self}
        if {$TickId ne ""} { catch {tacky::clock after cancel $TickId} }
        dict for {t p} $Pins { catch {tacky::clock after cancel [dict get $p timer]} }
        dict for {k p} $LeafPins { catch {tacky::clock after cancel [dict get $p timer]} }
        dict for {room t} $PreTimers { catch {tacky::clock after cancel $t} }
        foreach room [dict keys $Rooms] {
            catch {tacky::clock after cancel [dict get $Rooms $room hello_timer]}
            catch {tacky::clock after cancel [dict get $Rooms $room contest_timer]}
            catch {tacky::clock after cancel [dict get $Rooms $room await_timer]}
            catch {tacky::clock after cancel [dict get $Rooms $room commit_timer]}
        }
        if {$Dev ne ""} { catch {tacky::mls::call free $Dev} }
    }

    method Fresh {} {
        dict create on 0 disabled 0 creating 0 created 0 pending "" kind "" removing {} adding {} added {} \
            held {} synced 0 gathering 0 cache {} welcome "" joined -1 last_commit 0 \
            left {} hellos {} rejoins {} strangers 0 noticed {} full 0 \
            hello_n 0 hello_at 0 hello_timer "" rejoin_at 0 waiters {} \
            contested 0 contest_timer "" suspects {} seen 0 awaiting 0 await_timer "" \
            commit_timer "" welcome_due 0 applied_at 0 raced {}
    }

    # Now, in ms, on the process's clock (tacky::clock, which a suite
    # stops and moves; until 2026-11-26 this module's own SetClock).
    method Now {} { tacky::clock milliseconds }

    # $us, a stamp on $clock (`server`: our server's, `local`: ours), on
    # this device's clock: less the server's offset from ours as the
    # message module last measured it (VerdictOffset, the freshest; none
    # learnt, as it is).
    method OurClock {us {clock server}} {
        if {$clock ne "server" || ![$client has message]
                || [catch {$client message VerdictOffset} off]
                || ![string is wide -strict $off]} { return $us }
        expr {$us - $off}
    }

    # For the suites: the device and the rooms read back from the store, as
    # after a restart (what this run sealed is forgotten with it).
    method Reload {} {
        if {$Dev ne ""} { catch {tacky::mls::call free $Dev} }
        set Dev ""
        set Sent {}
        dict for {room r} $Rooms {
            foreach t {hello_timer contest_timer await_timer commit_timer} {
                catch {tacky::clock after cancel [dict get $r $t]}
            }
        }
        # What was kept for a welcome is gone with the process too: the
        # archive hands it over again (Restore's welcome_due).
        dict for {room t} $PreTimers { catch {tacky::clock after cancel $t} }
        set PreTimers {}
        set PreWelcome {}
        $self Restore
        catch {$Ds Restore}
    }

    # -- the store -------------------------------------------------------------

    method Stored {key} {
        if {[catch {[$client store] module_get [$client account_id] $MODULE $key} v]} { return "" }
        return $v
    }

    method Store {key value} {
        [$client store] commit [list \
            [::tacky::core::storage::op_module_put [$client account_id] $MODULE $key $value]]
    }

    # Everything the device holds, written after each change to it.
    method Save {} {
        if {$Dev eq ""} return
        $self Store state [lindex [tacky::mls::call save $Dev] 0]
    }

    method SaveRooms {} {
        set out {}
        dict for {room r} $Rooms {
            if {![dict get $r on] && ![dict get $r disabled] && [dict get $r joined] < 0
                    && ![dict get $r seen] && [dict get $r pending] eq ""} continue
            dict set out $room [dict filter $r key on disabled left joined last_commit seen \
                pending kind removing adding welcome added raced applied_at welcome_due]
        }
        catch {$self Store rooms $out}
    }

    # -- this device -----------------------------------------------------------

    # What the build and the client can do, not whether the account is
    # ready this moment: a host asks once, often before the OMEMO identity
    # this needs is there, and a "no" then would hide the switch for good.
    # `enable` says so when the identity is still missing.
    tackymethod available {args} {
        expr {![catch {package require tacky::mls}] && ![catch {$client store} store] && $store ne ""}
    }

    # The binding in the build, an OMEMO identity to vouch for this device,
    # and a store to keep the state in (a client without one, a call tier's,
    # has no MLS).
    method Usable {} {
        expr {![catch {package require tacky::mls}] && ![catch {$client omemo handle} h] && $h ne ""
            && ![catch {$client store} store] && $store ne ""}
    }

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    method MyDev {} { [$client omemo handle] device_id }

    proc BindMessage {jid dev key} {
        binary format a*ca*ca*ca* $NS 0 $jid 0 $dev 0 $key
    }

    # The handle, made or loaded on first use; an error where the build
    # has no MLS or the account no OMEMO identity yet.
    method Device {} {
        if {$Dev ne ""} { return $Dev }
        package require tacky::mls
        set h [$client omemo handle]
        set state [$self Stored state]
        if {$state ne ""} {
            lassign [tacky::mls::call load $state] Dev
            return $Dev
        }
        lassign [tacky::mls::call new ""] Dev
        set me [$self Me]
        set dev [$h device_id]
        set key [lindex [tacky::mls::call signature_key $Dev] 0]
        set sig [$h sign [BindMessage $me $dev $key]]
        tacky::mls::call set_identity $Dev "$me/$dev/[binary encode base64 $sig]"
        $self Save
        return $Dev
    }

    # Who an identity names, once its signature checks under the OMEMO
    # identity pinned for that device: {jid dev}, "" when it does not.
    method Bound {identity key} {
        if {[string length $identity] > 4096
                || ![regexp {^([^/]+)/([0-9]{1,10})/([A-Za-z0-9+/=]+)$} $identity -> jid dev sig]} { return "" }
        if {[catch {binary decode base64 -strict $sig} sig]} { return "" }
        if {[catch {jid norm $jid} jid]} { return "" }
        set h [$client omemo handle]
        if {$jid eq [$self Me] && $dev == [$h device_id]} {
            if {$key ne [lindex [tacky::mls::call signature_key [$self Device]] 0]} { return "" }
            return [list $jid $dev]
        }
        if {[catch {$h verify $jid $dev [BindMessage $jid $dev $key] $sig} verdict] || $verdict ne "ok"} {
            return ""
        }
        return [list $jid $dev]
    }

    # Why a leaf's credential binds or not: {ok JID DEV}; {unpinned JID DEV}
    # while the OMEMO key of the device it names is not pinned here and no
    # fetch of it has ended (it may well check once fetched); {unknown JID
    # DEV} when a fetch ended and found no key (its server slow or away,
    # the bundle not published): no fact either way, the fetch is made
    # again later (PinLeaf) and the device is never reported on it; {bad
    # JID DEV} only on a fact: it does not check under the key pinned here,
    # or it names no device at all (JID and DEV "").
    method Classify {identity key} {
        set who [$self Bound $identity $key]
        if {$who ne ""} { return [list ok {*}$who] }
        if {[string length $identity] > 4096
                || ![regexp {^([^/]+)/([0-9]{1,10})/[A-Za-z0-9+/=]+$} $identity -> jid dev]
                || [catch {jid norm $jid} jid]} { return {bad "" ""} }
        if {![catch {$client omemo Fingerprint $jid $dev} fp] && $fp ne ""} { return [list bad $jid $dev] }
        if {[dict exists $LeafPins $jid/$dev] && [dict get $LeafPins $jid/$dev state] eq "done"} {
            return [list unknown $jid $dev]
        }
        list unpinned $jid $dev
    }

    # The group's leaves as Classify says: {index state jid dev ...}.
    method LeavesWhy {room} {
        set out {}
        foreach {i identity key} [tacky::mls::call leaves $Dev $room] {
            lappend out $i {*}[$self Classify $identity $key]
        }
        return $out
    }

    # The OMEMO keys of the group's leaves not pinned here are fetched, so
    # their credentials can be checked (at a welcome, after a commit).
    method PinLeaves {room} {
        if {$Dev eq "" || ![$self Has $room]} return
        foreach {i state jid dev} [$self LeavesWhy $room] {
            if {$state in {unpinned unknown}} { $self PinLeaf $room $jid $dev }
        }
    }

    # Fetch the OMEMO key of $jid's device $dev for a leaf of $room: once
    # while a fetch is pending; a fetch that ended with no key is made
    # again when its retry is due (LeafPinned sets it), not before.
    method PinLeaf {room jid dev} {
        set k $jid/$dev
        set tries 0
        if {[dict exists $LeafPins $k]} {
            set p [dict get $LeafPins $k]
            if {[dict get $p state] ne "done" || [tacky::clock milliseconds] < [dict getdef $p retry_at 0]} return
            catch {tacky::clock after cancel [dict getdef $p timer ""]}
            set tries [dict getdef $p tries 0]
        }
        dict set LeafPins $k [dict create state pending room $room tries $tries \
            timer [tacky::clock after $PIN_WAIT_MS [list catch [mymethod LeafPinned $jid $dev]]]]
        $self PinLeafBy $jid $dev $::xmpp::client::omemo::PROFILES
    }

    # A fetch that ended with no key is due again: made again for the group
    # that asked (its end judges the group's leaves again, LeafPinned).
    method RetryPin {jid dev} {
        set k $jid/$dev
        if {![dict exists $LeafPins $k] || [dict get $LeafPins $k state] ne "done"} return
        if {$Dev eq ""} return
        $self PinLeaf [dict get $LeafPins $k room] $jid $dev
    }

    method PinLeafBy {jid dev profiles} {
        if {![llength $profiles] || [catch {$client omemo FetchBundle $jid $dev [lindex $profiles 0] \
                [mymethod OnLeafPin [lrange $profiles 1 end]]}]} {
            $self LeafPinned $jid $dev
        }
    }

    method OnLeafPin {rest jid dev p ok} {
        if {!$ok && [llength $rest]} {
            $self PinLeafBy $jid $dev $rest
            return
        }
        $self LeafPinned $jid $dev
    }

    # A leaf's fetch ended (or timed out): what was held for it is read
    # again, through the room's own path.
    method LeafPinned {jid dev} {
        set k $jid/$dev
        if {![dict exists $LeafPins $k] || [dict get $LeafPins $k state] ne "pending"} return
        catch {tacky::clock after cancel [dict get $LeafPins $k timer]}
        if {![catch {$client omemo Fingerprint $jid $dev} fp] && $fp ne ""} {
            dict unset LeafPins $k
        } else {
            # No key came: no fact about the device;
            # asked again later, doubling up to PIN_RETRY_MAX_MS.
            set tries [dict getdef [dict get $LeafPins $k] tries 0]
            set wait [expr {min($PIN_RETRY_MS * (1 << min($tries, 10)), $PIN_RETRY_MAX_MS)}]
            set wait [expr {$wait + int(rand() * ($wait / 4 + 1))}]
            dict set LeafPins $k [dict create state done room [dict get $LeafPins $k room] \
                tries [expr {$tries + 1}] retry_at [expr {[tacky::clock milliseconds] + $wait}] \
                timer [tacky::clock after $wait [list catch [mymethod RetryPin $jid $dev]]]]
        }
        set rooms {}
        dict for {hash u} $Unpinned {
            if {[dict get $u jid] ne $jid || [dict get $u dev] != $dev} continue
            set room [dict get $u room]
            if {[dict getdef $u mam 0]} {
                # The archive's: its sealed placeholder row is read again
                # below, through message.tcl, which finds the plaintext here.
                lappend rooms $room
                continue
            }
            set node [dict get $u node]
            if {[catch {jid resource [xsearch $node -get @from]} nick]} { set nick "" }
            if {[catch {$client muc OnGroupchatMessage $room $nick $node} err]} {
                jlog warn "mls: a message of $room held for its sender's key: $err"
            }
            dict unset Unpinned $hash
        }
        # The archive's messages held for this key (section 5,
        # bug 4: a device added while offline found a new member's messages
        # in the archive before that member's key, and left them unread).
        # A room whose walk is running is left to the walk's own settle.
        foreach room [lsort -unique $rooms] {
            if {[catch {$client message SettleSealed 1 $room?join} err]} {
                jlog warn "mls: the archive's messages of $room held for a key: $err"
            }
        }
        # Welcomes signed by this device, looked at again (OnWelcome waits
        # again while no key came, up to WELCOME_PIN_TRIES fetches).
        if {[dict exists $SignerWait $k]} {
            set ws [dict get $SignerWait $k]
            dict unset SignerWait $k
            foreach w $ws {
                lassign $w room node mls bytes tries
                if {[catch {$self OnWelcome $node $mls $bytes $tries} err]} {
                    jlog warn "mls: a welcome to $room that waited for its signer's key: $err"
                }
            }
        }
        # A device a commit added, judged now its key fetch ended.
        dict for {room r} $Rooms {
            if {[dict size [dict get $r suspects]]} { catch {$self Recount $room} }
        }
        # A channel's leaf (mlschannel.tcl): its joiner or its group.
        if {[catch {$Ds LeafPinned $jid $dev} err]} { jlog warn "mls: a channel's leaf key: $err" }
    }

    # Whether a device may be in a group of ours: OMEMO would encrypt to it
    # (Usable: trusted, or undecided under blind trust with no device of
    # that JID verified) and it is still on its JID's device list.
    method Allowed {jid dev} {
        if {$jid eq [$self Me] && $dev == [$self MyDev]} { return 1 }
        if {[catch {$client omemo Usable $jid $dev [$client omemo AnyVerified $jid]} ok] || !$ok} { return 0 }
        return [expr {![$self Gone $jid $dev]}]
    }

    # A device OMEMO knows and whose JID's list, as last fetched, no longer
    # names it.
    method Gone {jid dev} {
        if {[catch {$client omemo Devices $jid} devices]} { return 0 }
        set listed 0
        set gone 0
        foreach d $devices {
            if {[dict get $d active]} { set listed 1 }
            if {[dict get $d device] == $dev && ![dict get $d active]} { set gone 1 }
        }
        expr {$gone && $listed}
    }

    method OnSession {args} {
        set Reconciled 0
        $self OnReady
    }

    method OnReady {args} {
        if {![$self Usable]} return
        # A commit of ours kept over a restart: written again until the room
        # hands it back.
        dict for {room r} $Rooms {
            if {[dict get $r pending] ne "" && [dict get $r commit_timer] eq ""} { $self Resend $room 0 }
        }
        if {!$Reconciled} {
            set Reconciled 1
            set step Reconcile
        } else {
            set step TopUp
        }
        if {[catch {$self $step} err]} { jlog inform "mls: the key packages were not published: $err" }
        if {$TickId eq ""} { set TickId [tacky::clock after $TICK_MS [mymethod Tick]] }
    }

    method OnJoined {args} {
        set room [jid norm [dict getdef $args -jid ""]]
        # A commit of ours pending (kept over a restart, or written while
        # the room was gone): sent now that the room takes it.
        if {[dict exists $Rooms $room] && [dict get $Rooms $room pending] ne "" && [$self Usable]} {
            jlog inform "mls: $room: joined; our pending commit goes again"
            catch {$self WriteCommit $room}
            $self ArmResend $room 0
        }
        set ws [dict filter $Waiting script {k v} { expr {[lindex $k 0] eq $room} }]
        if {![dict size $ws]} return
        foreach k [dict keys $ws] { dict unset Waiting $k }
        if {![$self Usable] || [catch {$self Device}]} return
        dict for {k w} $ws { $self OnWelcome {*}$w }
    }

    method OnMembersChanged {args} {
        set room [dict getdef $args -jid ""]
        if {[dict exists $Rooms $room]} { dict set Rooms $room synced 0 }
    }

    # Hourly: each room's daily update, when it is due.
    method Tick {} {
        if {$TickId ne ""} { catch {tacky::clock after cancel $TickId} }
        set TickId [tacky::clock after $TICK_MS [mymethod Tick]]
        dict for {room r} $Rooms {
            if {[dict get $r on] && [$self Has $room] && [$self UpdateDue $room]} {
                catch {$self Sync $room}
            }
        }
    }

    # -- key packages: the PEP node ----------------------------------------------

    method Kps {} {
        set v [$self Stored kps]
        if {[catch {dict size $v}]} { return {} }
        return $v
    }

    method Publish {} { $self TopUp }

    # KP_COUNT one-time packages published and a last-resort one under a
    # week old; a replaced last-resort package is forgotten a day later, so
    # a welcome made with it in flight still opens. A one-time package
    # older than KP_REFRESH_MS is retracted from the node and
    # replaced, and forgotten a day later alike. TopUp runs once a session
    # (Reconcile) and after a welcome spent one.
    method TopUp {} {
        set d [$self Device]
        set dev [$self MyDev]
        set kps [$self Kps]
        set now [$self Now]
        set once 0
        set last ""
        dict for {ref e} $kps {
            if {[dict exists $e retire]} {
                if {$now >= [dict get $e retire]} {
                    catch {tacky::mls::call forget_key_package $d [binary decode hex $ref]}
                    dict unset kps $ref
                }
                continue
            }
            if {[dict get $e last]} {
                set last $ref
            } elseif {$now - [dict getdef $e made $now] >= $KP_REFRESH_MS} {
                dict set kps $ref retire [expr {$now + $DAY_MS}]
                catch {$client pubsub retract -jid [$self Me] -node $NS -id [dict get $e id] -notify 0}
            } else {
                incr once
            }
        }
        set items {}
        for {} {$once < $KP_COUNT} {incr once} {
            lassign [tacky::mls::call key_package $d 0] kp ref
            set hex [binary encode hex $ref]
            set id kp-[string range $hex 0 15]
            dict set kps $hex [dict create id $id last 0 made $now kp [binary encode base64 $kp]]
            lappend items $id 0 $kp
        }
        if {$last eq "" || $now - [dict get $kps $last made] >= 7 * $DAY_MS} {
            if {$last ne ""} { dict set kps $last retire [expr {$now + $DAY_MS}] }
            lassign [tacky::mls::call key_package $d 1] kp ref
            set hex [binary encode hex $ref]
            dict set kps $hex [dict create id kp-last-$dev last 1 made $now kp [binary encode base64 $kp]]
            lappend items kp-last-$dev 1 $kp
        }
        $self Save
        $self Store kps $kps
        set Published 1
        foreach {id isLast kp} $items { $self PublishItem $id $isLast $kp }
    }

    method PublishItem {id isLast kp} {
        set attrs [list -ns $NS -id [$self MyDev]]
        if {$isLast} { lappend attrs -last 1 }
        $client pubsub publishItem $NS [j item -id $id {
            j device {*}$attrs { j kp -body [binary encode base64 $kp] }
        }] {pubsub#access_model open pubsub#persist_items true pubsub#max_items max} \
            [list apply {{args} {}}]
    }

    # Once a session: the node is read back and made what this device
    # holds. A live item it lacks (a publish that failed, an item the
    # server evicted, a node purged) is published again; an item of this
    # device it holds no more (a retract that failed) is retracted.
    method Reconcile {} {
        $self TopUp
        $self Packages [$self Me] [mymethod OnOwnNode]
    }

    method OnOwnNode {items} {
        if {$Dev eq ""} return
        set dev [$self MyDev]
        set onNode {}
        foreach it $items {
            if {[dict get $it dev] == $dev} { dict set onNode [dict get $it id] 1 }
        }
        set kps [$self Kps]
        set live {}
        set dropped 0
        dict for {hex e} $kps {
            if {[dict exists $e retire]} continue
            set id [dict get $e id]
            dict set live $id 1
            if {[dict exists $onNode $id]} continue
            if {![dict exists $e kp]} {
                # Kept without its bytes: replaced by a new one.
                catch {tacky::mls::call forget_key_package $Dev [binary decode hex $hex]}
                dict unset kps $hex
                set dropped 1
                continue
            }
            $self PublishItem $id [dict get $e last] [binary decode base64 [dict get $e kp]]
        }
        foreach id [dict keys $onNode] {
            if {[dict exists $live $id]} continue
            catch {$client pubsub retract -jid [$self Me] -node $NS -id $id -notify 0}
        }
        if {$dropped} {
            $self Store kps $kps
            $self TopUp
        }
    }

    # omemo wipe_own_device (or wipe_own_devices) took these devices of
    # ours off every OMEMO list: every key-package item of
    # theirs on the account's node is retracted, `kp-last-D` by name and
    # the one-time ones by their <device id/>, so a member whose copy of
    # our device list is older adds no dead device to a new group.
    method OnWiped {args} {
        set devs [lmap d [dict getdef $args -devices {}] {
            if {![string is digit -strict $d]} continue
            expr {$d + 0}
        }]
        if {![llength $devs]} return
        $self Packages [$self Me] [mymethod RetractWiped $devs]
    }

    method RetractWiped {devs items} {
        set ids {}
        foreach d $devs { dict set ids kp-last-$d 1 }
        foreach it $items {
            if {[dict get $it dev] in $devs} { dict set ids [dict get $it id] 1 }
        }
        foreach id [dict keys $ids] {
            catch {$client pubsub retract -jid [$self Me] -node $NS -id $id -notify 0}
        }
    }

    # The welcome used one of our packages: its item goes, and another comes.
    method Spent {welcome} {
        if {[catch {tacky::mls::call welcome_refs $welcome} refs]} return
        set kps [$self Kps]
        set changed 0
        foreach ref $refs {
            set hex [binary encode hex $ref]
            if {![dict exists $kps $hex] || [dict get $kps $hex last]} continue
            set id [dict get $kps $hex id]
            dict unset kps $hex
            set changed 1
            catch {$client pubsub retract -jid [$self Me] -node $NS -id $id -notify 0}
        }
        if {!$changed} return
        $self Store kps $kps
        if {[catch {$self TopUp} err]} { jlog inform "mls: the key packages were not topped up: $err" }
    }

    # -- the seams: who is in a room, what they published, whether it is private

    # $command hears the bare JIDs of the room's members, ours included,
    # and 1 when all three affiliation lists answered, else 0 (a list
    # refused or not answered: who is missing from it is not known).
    method Roster {room command} {
        $client muc members -jid $room -withrefused 1 -command [list apply {{command members failed} {
            {*}$command [lsort -unique [lmap m $members { jid norm [jid bare [dict get $m jid]] }]] \
                [expr {$failed == 0}]
        }} $command] -onerror [list apply {{command args} { {*}$command {} 0 }} $command]
    }

    # $command hears the key-package items $jid published, each
    # {id ID dev D last 0|1 kp BYTES}.
    method Packages {jid command} {
        $client pubsub Items $jid $NS {} {} [list apply {{command result} {
            {*}$command [::tacky_mls::ItemsOf $result]
        }} $command] [list apply {{command args} { {*}$command {} }} $command]
    }

    # The key-package items of a pubsub items result (PubsubItems: each
    # payload XML text): the first 500, each at most 64 KiB, one <kp/> each
    # read; what is no <device xmlns=NS id=D><kp>B64</kp></device> is left
    # out.
    proc ItemsOf {result} {
        set out {}
        foreach item [lrange [dict getdef $result items {}] 0 499] {
            set xml [dict getdef $item payload ""]
            if {$xml eq "" || [string length $xml] > 65536
                    || [catch {::tacky::core::xml::parse $xml} node]} continue
            if {[dict get $node tag] ne "device" || [dict getdef $node ns ""] ne $NS} continue
            set dev [xsearch $node -get @id]
            if {![string is digit -strict $dev] || [string length $dev] > 10} continue
            set kp [lindex [xsearch $node kp -get body] 0]
            if {[catch {binary decode base64 -strict $kp} bytes] || $bytes eq ""} continue
            lappend out [dict create id [dict getdef $item id ""] dev $dev \
                last [expr {[xsearch $node -get @last] eq "1"}] kp $bytes]
        }
        return $out
    }

    # Whether the room is one MLS may run in: members-only and
    # non-anonymous, as OMEMO's rooms (muc RoomReasons).
    method Private {room} {
        expr {![catch {$client muc RoomReasons $room} reasons] && ![llength $reasons]}
    }

    # -- a room ----------------------------------------------------------------

    method Room {room} { dict getdef $Rooms $room [$self Fresh] }

    method Has {room} {
        expr {$Dev ne "" && [lindex [tacky::mls::call has $Dev $room] 0] eq "1"}
    }

    method Tell {room} {
        $client emit mls <Status> -jid $room {*}[$self StatusOf $room]
    }

    # The group's leaves, bound: {index jid dev ...}; jid "" for one whose
    # credential does not check.
    method Leaves {room} {
        set out {}
        foreach {i identity key} [tacky::mls::call leaves $Dev $room] {
            set who [$self Bound $identity $key]
            lappend out $i [lindex $who 0] [lindex $who 1]
        }
        return $out
    }

    method StatusOf {room} {
        set r [$self Room $room]
        # A group whose first commit another's may have beaten is not one to
        # seal to until that is settled (Contested).
        set ready [expr {[$self Has $room] && ![dict get $r contested]}]
        set members 0
        set people {}
        if {$ready} {
            foreach {i jid dev} [$self Leaves $room] {
                incr members
                if {$jid ne ""} { dict set people $jid 1 }
            }
        }
        list -on [expr {[dict get $r on] && !([dict get $r disabled])}] -ready $ready \
            -members $members -people [dict size $people] \
            -epoch [expr {$ready ? [lindex [tacky::mls::call epoch $Dev $room] 0] : 0}] \
            -strangers [dict get $r strangers] -full [dict get $r full]
    }

    tackymethod status {args} {
        set room [jid norm [dict get $args -jid]]
        catch {$self Device}
        set out {}
        foreach {k v} [$self StatusOf $room] { dict set out [string range $k 1 end] $v }
        return $out
    }

    tackymethod members {args} {
        set room [jid norm [dict get $args -jid]]
        if {[catch {$self Device}] || ![$self Has $room]} { return {} }
        set me [$self Me]
        set mine [$self MyDev]
        set out {}
        foreach {i jid dev} [$self Leaves $room] {
            if {$jid eq ""} continue
            if {$jid eq $me && $dev == $mine} {
                set fp [$client omemo Fingerprint $me $mine]
                set trust own
            } else {
                set fp [$client omemo Fingerprint $jid $dev]
                set trust [$client omemo trustOf $jid $dev]
            }
            lappend out [dict create jid $jid device $dev fingerprint $fp trust $trust]
        }
        return $out
    }

    # -- a MUX channel (https://ns.another.im/mls/1, mlschannel.tcl) -------------

    # channel_join -jid CHANNEL: this device into the channel's group (an
    # external commit from the GroupInfo the service serves, after the
    # whole tree checked; the service's conflict is tried again here);
    # <ChannelStatus> says how it went. A channel of a room joined natively
    # is joined by itself; this is for a host that opens one, or after a
    # failure, a leave or a removal.
    tackymethod channel_join {args} {
        set c [jid norm [dict get $args -jid]]
        if {![$self Usable]} {
            jlog warn "mls channel_join: $c: MLS is not usable on this device (no tacky::mls, OMEMO identity or store)"
            error "not_available"
        }
        if {[catch {$self Device} err]} {
            jlog warn "mls channel_join: $c: no MLS device: $err"
            error "not_available: $err"
        }
        if {!$Published} {
            if {[catch {$self TopUp} err]} { jlog warn "mls channel_join: key packages not published: $err" }
        }
        jlog inform "mls channel_join: $c"
        $Ds Discover $c [list apply {{ds c isMls} {
            if {$isMls} { $ds Join $c } else { $ds NotMls $c {none off failed} }
        }} $Ds $c]
        return ""
    }

    # channel_leave -jid CHANNEL: this device out of the channel's group
    # (a SelfRemove); what it sends there fails until it joins again.
    tackymethod channel_leave {args} {
        set c [jid norm [dict get $args -jid]]
        if {[$Ds IsChannel $c]} { $Ds Leave $c }
        return ""
    }

    # channel_unlock -jid CHANNEL: the user confirms a locked channel (its
    # encryption turned off by the owner, or its group replaced: the A7
    # review's H3): turned off, it is used in clear from now on; replaced,
    # the old group goes and the new one is joined. Refused not_locked.
    tackymethod channel_unlock {args} {
        set c [jid norm [dict get $args -jid]]
        $Ds Unlock $c
        return ""
    }

    # channel_status -jid CHANNEL -> MlsChannelStatus.
    tackymethod channel_status {args} {
        set c [jid norm [dict get $args -jid]]
        catch {$self Device}
        $Ds Status $c
    }

    # channel_members -jid CHANNEL -> list of MlsChannelDevice.
    tackymethod channel_members {args} {
        set c [jid norm [dict get $args -jid]]
        if {[catch {$self Device}]} { return {} }
        $Ds Members $c
    }

    # channel_enable -jid CHANNEL ?-on 1|0?: an owner turns MLS on (or
    # off) for an existing channel: https://ns.another.im/mls/1 added to
    # (taken out of) its requirements by mux update_channel -requires (on,
    # the service puts the channel's XEP-0045 occupants out); this device
    # joins once the service says it is on.
    method channel_enable {args} {
        set o [dict merge {-on 1 -command "" -onerror ""} $args]
        set c [jid norm [dict get $o -jid]]
        set on [expr {[string is true -strict [dict get $o -on]] ? 1 : 0}]
        set command [dict get $o -command]
        # The channel's requirements with mls/1 added or taken out
        # (mux-0 7.1: MLS is the requirement, no flag of its own).
        set req [$Ds Get $c requires]
        if {$on} {
            if {$NS1 ni $req} { lappend req $NS1 }
        } else {
            set req [lmap f $req { if {$f eq $NS1} continue; set f }]
        }
        $client mux update_channel -jid $c -requires $req -onerror [dict get $o -onerror] \
            -command [list apply {{ds c on command args} {
                if {$on} {
                    $ds Discover $c [list apply {{ds c isMls} { if {$isMls} { $ds Join $c } }} $ds $c]
                } else {
                    $ds Off $c
                }
                if {$command ne ""} { {*}$command "" }
            }} $Ds $c $on $command]
        return
    }

    # channel_remove -jid CHANNEL -leaf N ?-reason unvouched|gone?: ask the
    # service to remove a device (§5.4): one of our own JID's always,
    # another's with mute-members or as unvouched.
    method channel_remove {args} {
        set o [dict merge {-reason "" -command "" -onerror ""} $args]
        set c [jid norm [dict get $o -jid]]
        set leaf [dict get $o -leaf]
        if {![string is integer -strict $leaf] || $leaf < 0} { error "mls channel_remove: -leaf is a leaf index" }
        set onerror [tacky_onerror $client mls channel_remove [dict get $o -command] [dict get $o -onerror]]
        $Ds Remove $c $leaf [dict get $o -reason] [dict get $o -command] $onerror
        return
    }

    # channel_set -jid CHANNEL -history_from_members 0|1: the owner's
    # setting (§10), through the channel's form.
    method channel_set {args} {
        set o [dict merge {-command "" -onerror ""} $args]
        set c [jid norm [dict get $o -jid]]
        if {![dict exists $o -history_from_members]} { error "mls channel_set: nothing to change" }
        set v [expr {[string is true -strict [dict get $o -history_from_members]] ? 1 : 0}]
        $client mux update_channel -jid $c -history_from_members $v -onerror [dict get $o -onerror] \
            -command [list apply {{ds c command args} {
                $ds Discover $c [list apply {{ds c isMls} { $ds Tell $c }} $ds $c]
                if {$command ne ""} { {*}$command "" }
            }} $Ds $c [dict get $o -command]]
        return
    }

    # channel_invite -jid CHANNEL -to JID ?-reason R?: invite someone into an
    # MLS channel the only way one gets in (mls-1 §4:
    # nobody is added without knowing it): a token of the room scoped to the
    # channel (mux invite), sent as a XEP-0249 invitation naming the
    # channel, which their server keeps (and pushes) while they are away.
    # Accepting it (muc accept_invite) makes their own device join the room
    # and then the group by its own external commit. -command hears the
    # token's MuxInvite.
    method channel_invite {args} {
        set o [dict merge {-reason "" -command "" -onerror ""} $args]
        set c [jid norm [dict get $o -jid]]
        set to [dict get $o -to]
        if {![jid valid $to] || [jid username $to] eq ""} { error "mls channel_invite: -to is a user's JID" }
        set onerror [tacky_onerror $client mls channel_invite [dict get $o -command] [dict get $o -onerror]]
        set room [$client mux RoomOf $c]
        if {$room eq $c} {
            # The channel's room not learnt yet: its disco#info first.
            $Ds Discover $c [list apply {{self c o onerror isMls} {
                if {!$isMls} {
                    if {$onerror ne ""} { {*}$onerror "not_mls" }
                    return
                }
                if {[$self Client mux RoomOf $c] eq $c} {
                    if {$onerror ne ""} { {*}$onerror "The channel's room is not known" }
                    return
                }
                $self channel_invite {*}$o -onerror $onerror
            }} $self $c $o $onerror]
            return
        }
        $client mux invite -room $room -channel $c -uses 1 -onerror $onerror \
            -command [list apply {{client c to reason command invite} {
                $client muc direct_invite -jid $c -to $to -password [dict get $invite token] -reason $reason
                if {$command ne ""} { {*}$command $invite }
            }} $client $c [jid norm [jid bare $to]] [dict get $o -reason] [dict get $o -command]]
        return
    }

    method Client {args} { $client {*}$args }

    # For the suites: the channels' profile, or a call on it.
    method Ds {args} { if {![llength $args]} { return $Ds }; $Ds {*}$args }

    # voice_keys -jid VOICE-CHANNEL -> MlsVoiceKeys: a voice call's frame
    # keys over its channel's MLS group (mls-1 §12, muxvoice.tcl).
    tackymethod voice_keys {args} {
        set c [jid norm [dict get $args -jid]]
        if {[catch {$client muxvoice VoiceKeys $c} st]} {
            return [dict create jid $c state none index -1 missing {} error $st]
        }
        return $st
    }

    # muxvoice's: the voice channel's group ready (joined first), our frame
    # key sent in it.
    method VoiceGroup {c command} { $Ds WhenReady $c $command }
    # Why the voice channel's group did not take our join: the service's
    # words, "" when it did not refuse (VoiceGroup's 0 then is our own).
    method VoiceRefusal {c} { $Ds JoinRefusal $c }
    method SendFrameKey {c identity index key} { $Ds SendFrameKey $c $identity $index $key }

    # The MUX channels with MLS this account knows (chatlist).
    method Channels {} { $Ds Channels }

    # historyrelay.tcl's questions of a channel (mls-1 §10): the channels
    # whose members may fill each other's history, whether a device is a
    # vouched member of one, and its other accounts' vouched devices.
    method RelayChannels {} { if {![$self Usable]} { return {} }; $Ds RelayChannels }
    method ChannelHasMember {c jid dev} { expr {[$self Usable] && [$Ds HasMember $c $jid $dev]} }
    method ChannelOtherMembers {c} { if {![$self Usable]} { return {} }; $Ds OtherMembers $c }

    # Whether $jid is a MUX channel this module runs MLS for.
    method IsChannel {jid} { $Ds IsChannel $jid }

    # The message chain (client.tcl, before muc): a MUX MLS channel's
    # message, live; 1 when it was one.
    method OnChannelMessage {stanza} {
        if {![$self Usable]} {
            # No MLS here: an MLS channel's message is still none of muc's.
            return [expr {[llength [xsearch $stanza mls -ns $NS1]] > 0}]
        }
        $Ds OnMessage $stanza
    }

    # enable -jid ROOM ?-command C? ?-onerror E?: the members and their key
    # packages are looked up first; refused (onerror, the reason's word and
    # the JIDs it names, a line each) unless every other member has a device
    # with a key package that OMEMO would encrypt to, and the devices fit.
    method enable {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set onerror [tacky_onerror $client mls enable $opts(-command) $opts(-onerror)]
        set room [jid norm $opts(-jid)]
        if {![$self Usable]} {
            return [$self Refuse $onerror not_available {}]
        }
        if {![$self Private $room]} {
            return [$self Refuse $onerror not_private {}]
        }
        $self Device
        if {!$Published} { catch {$self TopUp} }
        set r [$self Room $room]
        if {[dict get $r disabled] && [$self Has $room]} {
            # It said leave: the others take its leaf out at their next
            # speak and add it back only after a hello. Sealing with the
            # group it held would be a group of its own (interop mls-6's
            # fork); it is dropped, and the device says hello and waits.
            jlog inform "mls: $room: on again after leave; asking to be added back"
            catch {tacky::mls::call delete $Dev $room}
            $self Save
            dict set r joined -1
            dict set r disabled 1
        }
        # Whether the room may have a group already: this device held one,
        # said hello, or saw the room's MLS traffic (Gate).
        set known [expr {[dict get $r joined] >= 0 || [dict get $r disabled]
            || [dict get $r hello_n] > 0 || [dict get $r seen]}]
        dict set r disabled 0
        dict set Rooms $room $r
        $self Gather $room [mymethod Gate $room $opts(-command) $onerror $known]
        return
    }

    method Refuse {onerror reason jids} {
        set text [join [list $reason {*}$jids] \n]
        if {$onerror ne ""} {
            tacky::clock after 0 [list {*}$onerror $text]
            return
        }
        return -code error $text
    }

    method Gate {room command onerror {known 0}} {
        if {[$self Has $room]} {
            $self TurnOn $room
            if {$command ne ""} { {*}$command "" }
            return
        }
        set g [dict get $Rooms $room cache]
        set me [$self Me]
        set without {}
        set untrusted {}
        set count 1
        foreach jid [dict get $g roster] {
            set items [dict getdef [dict get $g items] $jid {}]
            set devs {}
            foreach it $items { dict set devs [dict get $it dev] 1 }
            if {$jid eq $me} { dict unset devs [$self MyDev] }
            if {![dict size $devs]} {
                if {$jid ne $me} { lappend without $jid }
                continue
            }
            set ok 0
            foreach dev [dict keys $devs] {
                if {[$self Allowed $jid $dev] && [$self Pick $jid $dev $items] ne ""} { incr ok }
            }
            incr count $ok
            if {!$ok && $jid ne $me} { lappend untrusted $jid }
        }
        foreach {reason jids} [list members_without_mls $without members_untrusted $untrusted] {
            if {[llength $jids]} {
                if {$onerror ne ""} { {*}$onerror [join [list $reason {*}$jids] \n] }
                return
            }
        }
        if {$count > $DEVICES_MAX} {
            if {$onerror ne ""} { {*}$onerror too_many_devices }
            return
        }
        if {!$known} {
            dict set Rooms $room creating 1
            $self TurnOn $room
        } else {
            # A room that may have a group: a second one made at epoch 0
            # would split it for good (the others ignore its commit and
            # refuse its welcome). This device says hello and waits; the
            # group is made only when no welcome came (Unawaited).
            dict set Rooms $room creating 0
            $self TurnOn $room
            $self Await $room
        }
        if {$command ne ""} { {*}$command "" }
    }

    method Await {room} {
        set r [dict get $Rooms $room]
        catch {tacky::clock after cancel [dict get $r await_timer]}
        dict set r awaiting 1
        dict set r await_timer [tacky::clock after $HELLO_RETRY_MS [list catch [mymethod Unawaited $room]]]
        dict set r hello_n 0
        dict set Rooms $room $r
        $self HelloMaybe $room
    }

    # No welcome came while this device waited after `enable`: nobody holds
    # the room's group, and this device makes it.
    method Unawaited {room} {
        if {![dict exists $Rooms $room] || ![dict get $Rooms $room awaiting]} return
        catch {tacky::clock after cancel [dict get $Rooms $room await_timer]}
        if {[$self SignerAwaited $room]} {
            # A welcome came and waits for its signer's key: no group of
            # our own beside the room's meanwhile.
            dict set Rooms $room await_timer [tacky::clock after $HELLO_RETRY_MS [list catch [mymethod Unawaited $room]]]
            return
        }
        dict set Rooms $room await_timer ""
        dict set Rooms $room awaiting 0
        if {![dict get $Rooms $room on] || [$self Has $room]} return
        jlog inform "mls: $room: no welcome came; this device makes the room's group"
        dict set Rooms $room creating 1
        $self Decide $room
    }

    method TurnOn {room} {
        dict set Rooms $room on 1
        dict set Rooms $room disabled 0
        $self SaveRooms
        $self Decide $room
        $self Tell $room
    }

    # disable -jid ROOM: this device stops sealing, says `leave` (whoever
    # speaks next removes its leaf) and sends in the clear from then on;
    # what waited for the group goes as it would have without it.
    tackymethod disable {args} {
        set room [jid norm [dict get $args -jid]]
        if {![dict exists $Rooms $room]} { return "" }
        set held [dict get $Rooms $room held]
        dict set Rooms $room on 0
        dict set Rooms $room disabled 1
        dict set Rooms $room creating 0
        dict set Rooms $room held {}
        catch {tacky::clock after cancel [dict get $Rooms $room await_timer]}
        dict set Rooms $room awaiting 0
        dict set Rooms $room await_timer ""
        $self SaveRooms
        if {[$self Has $room]} { $self SendMarker $room leave }
        foreach stanza $held {
            # A file's share built for the envelope goes as a file in the
            # clear does (message.tcl InTheClear): no thumbnail, no hash.
            catch {set stanza [$client message InTheClear $stanza]}
            catch {$client write $stanza}
            # Our row of it said mls (message.tcl StoredEncMode): it went in
            # the clear after all, and its row says so.
            catch {$client message Unsealed $room [xsearch $stanza -get @id]}
        }
        $self Tell $room
        return ""
    }

    # -- reconcile: whoever speaks next --------------------------------------------

    # Look the room's members and their key packages up, then call $command.
    method Gather {room command} {
        set r [$self Room $room]
        dict set r gathering 1
        dict lappend r waiters $command
        dict set Rooms $room $r
        if {[llength [dict get $r waiters]] > 1} return
        $self Roster $room [mymethod OnRoster $room]
    }

    method OnRoster {room jids {whole 1}} {
        if {![dict exists $Rooms $room]} return
        set me [$self Me]
        if {$me ni $jids} { lappend jids $me }
        dict set Rooms $room gather [dict create left [llength $jids] roster $jids items {} whole $whole]
        foreach jid $jids { $self Packages $jid [mymethod OnPackages $room $jid] }
    }

    method OnPackages {room jid items} {
        if {![dict exists $Rooms $room gather]} return
        set g [dict get $Rooms $room gather]
        dict set g items $jid $items
        dict incr g left -1
        dict set Rooms $room gather $g
        if {[dict get $g left] > 0} return
        dict unset Rooms $room gather
        $self PinThen $room [dict get $g roster] [dict get $g items] [dict get $g whole]
    }

    # A device whose OMEMO key is not pinned here cannot be checked, so its
    # bundle is fetched first (each profile in turn), at most PIN_WAIT_MS.
    method PinThen {room roster items {whole 1}} {
        set me [$self Me]
        set mine [$self MyDev]
        set missing {}
        dict for {jid list} $items {
            foreach it $list {
                set dev [dict get $it dev]
                if {$jid eq $me && $dev == $mine} continue
                if {[catch {$client omemo Fingerprint $jid $dev} fp] || $fp ne ""} continue
                dict set missing [list $jid $dev] 1
            }
        }
        set token [incr PinSerial]
        dict set Pins $token [dict create room $room roster $roster items $items whole $whole \
            left [dict size $missing] timer [tacky::clock after $PIN_WAIT_MS [mymethod Pinned $token "" "" "" 1]]]
        # A device off its JID's list as last read here (Gone) is judged on
        # that list read again (Reread), which may be older than the device:
        # a member that is no contact of ours sends no +notify. Else a
        # device another member's commit added since (its bundle fetched
        # for its leaf) is taken out again, and one with key packages never
        # added.
        set judged {}
        dict for {jid list} $items {
            foreach it $list { dict set judged [list $jid [dict get $it dev]] 1 }
        }
        if {[$self Has $room]} {
            foreach {i state jid dev} [$self LeavesWhy $room] {
                if {$jid ne ""} { dict set judged [list $jid $dev] 1 }
            }
        }
        foreach key [dict keys $judged] {
            lassign $key jid dev
            if {$jid eq $me && $dev == $mine} continue
            if {[$self Reread $jid $dev [mymethod Pinned $token "" "" "" 0]]} {
                dict set Pins $token left [expr {[dict get $Pins $token left] + 1}]
            }
        }
        if {![dict get $Pins $token left]} {
            $self Pinned $token "" "" "" 1
            return
        }
        foreach key [dict keys $missing] {
            lassign $key jid dev
            $self PinOne $token $jid $dev $::xmpp::client::omemo::PROFILES
        }
    }

    # $jid's device $dev is off the list as held here (Gone): that list is
    # read again (each profile's), at most once a LIST_REREAD_MS for the
    # device, and $command called (at idle) once it was. 1 when a read
    # runs for it now (started here, or before and not ended: $command is
    # called at its end too), else 0: the device is listed, or its list
    # was read again lately and still leaves it out.
    method Reread {jid dev command} {
        if {![$self Gone $jid $dev]} { return 0 }
        $self ReadList $jid $dev $command
    }

    # Whether $jid's device $dev is not on $jid's device list as held here
    # (never read, or read without it): a member who is no contact sends
    # no +notify, and only a bundle of the device was fetched (since
    # 1.3.0-rc7).
    method Unlisted {jid dev} {
        if {[catch {$client omemo Devices $jid} devices]} { return 0 }
        foreach d $devices {
            if {[dict get $d device] == $dev && [dict get $d active]} { return 0 }
        }
        return 1
    }

    # $jid's device list read for its device $dev, which the list held
    # here does not name (Unlisted), so the device is listed and offered
    # for a trust decision (an MLS channel's gate holding our sends for it,
    # interop #57 run 201129); as Reread, at most once a LIST_REREAD_MS.
    method ListFor {jid dev command} {
        if {$jid eq "" || $jid eq [$self Me] || ![$self Unlisted $jid $dev]} { return 0 }
        $self ReadList $jid $dev $command
    }

    method ReadList {jid dev command} {
        set k $jid/$dev
        set now [tacky::clock milliseconds]
        set commands [list $command]
        if {[dict exists $ListReread $k]} {
            set e [dict get $ListReread $k]
            if {[dict get $e left] > 0} {
                if {$now - [dict get $e at] < $PIN_WAIT_MS} {
                    if {$command ni [dict get $e commands]} { dict lappend e commands $command }
                    dict set ListReread $k $e
                    return 1
                }
                # No answer came (the stream went meanwhile): read again,
                # for those that waited on it too.
                set commands [lsort -unique [concat [dict get $e commands] $commands]]
            } elseif {$now - [dict get $e at] < $LIST_REREAD_MS} {
                return 0
            }
        }
        dict for {key e} $ListReread {
            if {$now - [dict get $e at] >= $LIST_REREAD_MS} { dict unset ListReread $key }
        }
        set profiles $::xmpp::client::omemo::PROFILES
        set serial [incr PinSerial]
        dict set ListReread $k [dict create at $now left [llength $profiles] commands $commands serial $serial]
        foreach p $profiles {
            if {[catch {$client omemo FetchDevicelist $jid $p [mymethod Reread_ $k $serial]}]} { $self Reread_ $k $serial }
        }
        return 1
    }

    # One profile's read for Reread ended (a read made before this one
    # that ends late counts for nothing).
    method Reread_ {k serial args} {
        if {![dict exists $ListReread $k] || [dict get $ListReread $k left] <= 0
                || [dict get $ListReread $k serial] != $serial} return
        set e [dict get $ListReread $k]
        dict incr e left -1
        if {[dict get $e left] > 0} {
            dict set ListReread $k $e
            return
        }
        set commands [dict get $e commands]
        dict set e commands {}
        dict set ListReread $k $e
        foreach command $commands { tacky::clock after idle [list catch $command] }
    }

    method PinOne {token jid dev profiles} {
        if {![llength $profiles]} {
            $self Pinned $token $jid $dev "" 0
            return
        }
        if {[catch {$client omemo FetchBundle $jid $dev [lindex $profiles 0] \
                [mymethod OnPin $token [lrange $profiles 1 end]]}]} {
            $self Pinned $token $jid $dev "" 0
        }
    }

    method OnPin {token rest jid dev p ok} {
        if {!$ok && [llength $rest]} {
            $self PinOne $token $jid $dev $rest
            return
        }
        $self Pinned $token $jid $dev $p 0
    }

    method Pinned {token jid dev p all} {
        if {![dict exists $Pins $token]} return
        set t [dict get $Pins $token]
        if {!$all} {
            dict incr t left -1
            dict set Pins $token $t
            if {[dict get $t left] > 0} return
        }
        catch {tacky::clock after cancel [dict get $t timer]}
        dict unset Pins $token
        $self Gathered [dict get $t room] [dict get $t roster] [dict get $t items] [dict get $t whole]
    }

    # $whole 0: the roster was read in part, and a device is not taken out
    # for its JID missing from it (the next lookup reads it again).
    method Gathered {room roster items {whole 1}} {
        if {![dict exists $Rooms $room]} return
        set r [dict get $Rooms $room]
        dict set r cache [dict create roster $roster items $items whole $whole]
        dict set r synced [$self Now]
        dict set r gathering 0
        set waiters [dict get $r waiters]
        dict set r waiters {}
        dict set Rooms $room $r
        foreach command $waiters {
            if {[catch {{*}$command} err]} { jlog warn "mls: $room: $err" }
        }
    }

    # Reconcile now when the members were looked up lately, else look them
    # up first. Not while a commit is pending or a lookup runs.
    method Sync {room {force 0}} {
        set r [$self Room $room]
        if {![dict get $r on] || [dict get $r gathering] || [dict get $r pending] ne ""} return
        if {!$force && [dict get $r cache] ne "" && [$self Now] - [dict get $r synced] < $SYNC_GAP_MS} {
            $self Decide $room
            return
        }
        $self Gather $room [mymethod Decide $room]
    }

    # A device's key package to add it with: a random one-time item, else
    # its last-resort one; "" when it published none whose credential
    # checks for that device.
    method Pick {jid dev items} {
        set once {}
        set last {}
        foreach it $items {
            if {[dict get $it dev] != $dev} continue
            if {[dict get $it last]} { lappend last $it } else { lappend once $it }
        }
        foreach pool [list $once $last] {
            while {[llength $pool]} {
                set i [expr {int(rand() * [llength $pool])}]
                set it [lindex $pool $i]
                set pool [lreplace $pool $i $i]
                if {[catch {tacky::mls::call key_package_identity [dict get $it kp]} ik]} continue
                if {[$self Bound {*}$ik] eq [list $jid $dev]} { return [dict get $it kp] }
            }
        }
        return ""
    }

    # What the room's group should become: {remove {LEAF ...} add {KP ...}
    # to {JID ...} strangers N full 0|1}.
    method Plan {room} {
        set r [dict get $Rooms $room]
        set g [dict get $r cache]
        set roster [expr {$g eq "" ? "" : [dict get $g roster]}]
        set items [expr {$g eq "" ? {} : [dict get $g items]}]
        set me [$self Me]
        set mine [$self MyDev]
        set own [lindex [tacky::mls::call own_leaf $Dev $room] 0]
        set have {}
        set remove {}
        set strangers 0
        set count 0
        foreach {i state jid dev} [$self LeavesWhy $room] {
            incr count
            if {$i == $own} continue
            set key $jid/$dev
            if {$state in {unpinned unknown}} {
                # Not checked yet, for want of its key here (a fetch that
                # found none is made again): kept (and not added twice)
                # until the fetch says.
                $self PinLeaf $room $jid $dev
                dict set have $key 1
                continue
            }
            if {$state ne "ok"} {
                lappend remove $i
            } elseif {$g ne "" && [dict getdef $g whole 1] && $jid ni $roster} {
                incr strangers
                lappend remove $i
            } elseif {![$self Allowed $jid $dev] || [dict exists $r left $key]
                    || [dict exists $r rejoins $key] || [dict exists $r hellos $key]} {
                # A device that says hello holds no group: a leaf of it is
                # one whose welcome never opened, and goes; it is added
                # anew below, in the same commit (as for rejoin).
                lappend remove $i
            } else {
                dict set have $key 1
            }
        }
        set count [expr {$count - [llength $remove]}]
        set add {}
        set to {}
        set adding {}
        set full 0
        foreach jid $roster {
            set devs {}
            foreach it [dict getdef $items $jid {}] { dict set devs [dict get $it dev] 1 }
            foreach dev [dict keys $devs] {
                set key $jid/$dev
                if {[dict exists $have $key] || ($jid eq $me && $dev == $mine)
                        || [dict exists $r left $key]} continue
                if {![$self Allowed $jid $dev]} continue
                set kp [$self Pick $jid $dev [dict get $items $jid]]
                if {$kp eq ""} continue
                if {$count >= $DEVICES_MAX} { set full 1; break }
                if {[llength $add] >= $ADD_MAX} break
                lappend add $kp
                lappend adding $key
                dict set to $jid 1
                incr count
            }
        }
        dict create remove $remove add $add to [dict keys $to] adding $adding strangers $strangers full $full
    }

    # Whether this device's daily (weekly over UPDATE_SLOW_OVER devices)
    # empty commit is due: a day after its last commit, at a minute of the
    # day fixed for the room and the device.
    method UpdateDue {room} {
        set last [dict get [$self Room $room] last_commit]
        if {$last <= 0} { return 0 }
        set n [expr {[llength [tacky::mls::call leaves $Dev $room]] / 3}]
        set period [expr {$n > $UPDATE_SLOW_OVER ? 7 * $DAY_MS : $DAY_MS}]
        set now [$self Now]
        if {$now - $last < $period} { return 0 }
        set slot [expr {([zlib crc32 $room/[$self MyDev]] % 1440) * 60000}]
        expr {$now % $DAY_MS >= $slot}
    }

    # Make the room's group what Plan says, one commit at a time: 1 when a
    # commit went (what is sent waits for it), else 0, and with $flush what
    # waited goes now.
    method Decide {room {flush 1}} {
        if {![dict exists $Rooms $room]} { return 0 }
        set r [dict get $Rooms $room]
        if {![dict get $r on] || [dict get $r pending] ne "" || [dict get $r gathering]
                || [dict get $r contested]} { return 0 }
        set d [$self Device]
        if {![$self Has $room]} {
            if {![dict get $r creating]} { return 0 }
            tacky::mls::call create $d $room
            $self Save
            dict set Rooms $room creating 0
            dict set Rooms $room created 1
            dict set Rooms $room joined 0
            dict set Rooms $room last_commit [$self Now]
            $self SaveRooms
        }
        set plan [$self Plan $room]
        dict set Rooms $room strangers [dict get $plan strangers]
        dict set Rooms $room full [dict get $plan full]
        set remove [dict get $plan remove]
        set adds [dict get $plan add]
        if {[llength $remove] || [llength $adds]} {
            # One commit: the leaves out, the devices in (a device that asked
            # to be added again is both), the welcome for those added.
            set gone {}
            foreach {i jid dev} [$self Leaves $room] {
                if {$i in $remove} { lappend gone $jid/$dev }
            }
            lassign [tacky::mls::call commit $d $room [llength $adds] {*}$adds {*}$remove] commit welcome
            dict set Rooms $room removing $gone
            dict set Rooms $room adding [dict get $plan adding]
            if {[llength $adds]} {
                dict set Rooms $room welcome [list [binary encode base64 $welcome] [dict get $plan to]]
            }
            $self SendCommit $room [expr {[llength $adds] ? "add" : "remove"}] $commit
            return 1
        }
        if {[$self UpdateDue $room]} {
            lassign [tacky::mls::call commit $d $room 0] commit
            $self SendCommit $room update $commit
            return 1
        }
        if {$flush} {
            $self Flush $room
            $self Tell $room
        }
        return 0
    }

    # The commit is kept (OpenMLS's staged commit with the device's state,
    # pending and its welcome with the room's) before it is written, so a
    # restart before the room hands it back still finds it ours.
    method SendCommit {room what commit} {
        $self Save
        dict set Rooms $room pending [binary encode base64 $commit]
        dict set Rooms $room kind $what
        $self SaveRooms
        # Armed first: a write that raises is healed by the resend.
        $self ArmResend $room 0
        $self WriteCommit $room
    }

    # Whether this client is in $room now (its join answered): what we
    # write to the room before that bounces. A client with no MUC module
    # (a suite's) is taken to be in.
    method InRoom {room} {
        if {[catch {$client muc is_joined -jid $room} in]} { return 1 }
        expr {$in ? 1 : 0}
    }

    method WriteCommit {room} {
        if {![$self InRoom $room]} return
        set b64 [dict get $Rooms $room pending]
        $client write [j message -to $room -type groupchat -id mls-[binary encode hex [tacky::crypto::random 8]] {
            j mls -ns $NS -type commit -body $b64
            j store -ns urn:xmpp:hints
        }]
    }

    method ArmResend {room n} {
        catch {tacky::clock after cancel [dict get $Rooms $room commit_timer]}
        set ms [lindex $RESEND_MS [expr {min($n, [llength $RESEND_MS] - 1)}]]
        dict set Rooms $room commit_timer [tacky::clock after $ms [list catch [mymethod Resend $room $n]]]
    }

    # The room has not handed our commit back (lost on the way, or written
    # before a restart): the same bytes again, and past RESEND_MS it is
    # dropped and its change made again.
    method Resend {room n} {
        if {![dict exists $Rooms $room]} return
        dict set Rooms $room commit_timer ""
        if {[dict get $Rooms $room pending] eq ""} return
        if {![$self InRoom $room]} {
            # Not in the room (yet): it would bounce our commit ("only
            # occupants may send"), and the next copy would go a whole wait
            # later, past the minute its welcome's new device holds what
            # comes with it. Written
            # at the join (OnJoined), the waits from then on.
            jlog inform "mls: $room: our commit waits for the room's join before it is sent again"
            $self ArmResend $room $n
            return
        }
        if {$n >= [llength $RESEND_MS]} {
            jlog warn "mls: $room: the room never handed our commit back; it is dropped and made again"
            if {![catch {$self Device} d]} {
                catch {tacky::mls::call discard $d $room}
                $self Save
            }
            $self ClearPending $room
            tacky::clock after idle [list catch [mymethod Sync $room 1]]
            return
        }
        jlog inform "mls: $room: our commit is not back from the room; sent again"
        $self WriteCommit $room
        $self ArmResend $room [incr n]
    }

    # Our own commit came back from the room: it counts.
    method Merged {room {at ""}} {
        if {$at eq ""} { set at [$self Now] }
        set d [$self Device]
        if {[catch {tacky::mls::call merge $d $room} err]} {
            # Nothing of ours is staged any more (another commit merged over
            # it): sending must not wait on it; the change is made again.
            jlog warn "mls: $room: our commit came back but does not apply: $err"
            catch {tacky::mls::call discard $d $room}
            $self Save
            $self ClearPending $room
            tacky::clock after idle [list catch [mymethod Sync $room 1]]
            return
        }
        $self Save
        set r [dict get $Rooms $room]
        catch {tacky::clock after cancel [dict get $r commit_timer]}
        dict set r commit_timer ""
        set kind [dict get $r kind]
        dict set r pending ""
        dict set r kind ""
        dict set r created 0
        dict set r last_commit [$self Now]
        # A device taken out is no longer one a commit added: its hello
        # asks to be added anew.
        foreach key [dict get $r removing] {
            dict unset r rejoins $key
            dict unset r added $key
            dict unset r raced $key
        }
        dict set r removing {}
        if {$kind eq "add"} { dict set r hellos {} }
        dict set r applied_at [expr {max([dict get $r applied_at], $at)}]
        # Who this commit added: a hello from one of them said within
        # HELLO_RETRY_MS of it is its device seeing the commit before its
        # welcome (OnMarker weighs it by the hello's own time).
        set now [$self Now]
        dict for {key t} [dict get $r added] {
            if {$now - $t >= $ADDED_KEEP_MS} {
                dict unset r added $key
                dict unset r raced $key
            }
        }
        foreach key [dict get $r adding] {
            dict set r added $key $at
            dict unset r raced $key
        }
        dict set r adding {}
        set welcome [dict get $r welcome]
        dict set r welcome ""
        dict set Rooms $room $r
        $self SaveRooms
        if {$welcome ne ""} {
            lassign $welcome bytes jids
            foreach jid $jids {
                $client write [j message -to $jid -type chat -id mls-[binary encode hex [tacky::crypto::random 8]] {
                    j mls -ns $NS -type welcome -room $room -body $bytes
                    j store -ns urn:xmpp:hints
                }]
            }
        }
        # What the commit left to do (adds after removes, more than ADD_MAX)
        # is the next commit; what waited goes when there is none.
        if {$kind in {add remove}} {
            $self Decide $room
        } else {
            $self Flush $room
            $self Tell $room
        }
    }

    # Our commit is no longer pending: dropped, or not ours to apply.
    method ClearPending {room} {
        catch {tacky::clock after cancel [dict get $Rooms $room commit_timer]}
        foreach {k v} {pending "" kind "" removing {} adding {} welcome "" commit_timer ""} { dict set Rooms $room $k $v }
        $self SaveRooms
    }

    # What waited for the group, sealed and written now.
    method Flush {room} {
        if {![dict exists $Rooms $room] || ![$self Has $room] || [dict get $Rooms $room pending] ne ""
                || [dict get $Rooms $room contested]} return
        set held [dict get $Rooms $room held]
        dict set Rooms $room held {}
        foreach stanza $held {
            # One that does not seal is not sent, and its row says failed.
            if {[catch {$self Seal $room $stanza} sealed]} {
                jlog warn "mls: a message to $room that waited was not sealed: $sealed"
                catch {$client message MarkOutgoingFailed ${room}?join [xsearch $stanza -get @id] encrypt 0 $sealed}
                continue
            }
            if {[catch {$client write $sealed} err]} {
                jlog warn "mls: a message to $room that waited was not sent: $err"
            }
        }
    }

    method SendMarker {room kind} {
        $client write [j message -to $room -type groupchat -id mls-[binary encode hex [tacky::crypto::random 8]] {
            j mls -ns $NS -type $kind -device [$self MyDev]
            j store -ns urn:xmpp:hints
        }]
    }

    # A device of the room's that has no group for it says hello: once, again
    # after HELLO_RETRY_MS if no welcome came, then at most hourly.
    method HelloMaybe {room} {
        if {![$self Usable] || [$self Has $room]} return
        set r [$self Room $room]
        if {[dict get $r disabled]} return
        set now [$self Now]
        set n [dict get $r hello_n]
        set gap [expr {$n == 0 ? 0 : $n == 1 ? $HELLO_RETRY_MS : $HELLO_HOURLY_MS}]
        if {$n > 0 && $now - [dict get $r hello_at] < $gap} return
        if {!$Published} { catch {$self TopUp} }
        dict set r hello_n [incr n]
        dict set r hello_at $now
        catch {tacky::clock after cancel [dict get $r hello_timer]}
        dict set r hello_timer [tacky::clock after [expr {$n == 1 ? $HELLO_RETRY_MS : $HELLO_HOURLY_MS}] \
            [list catch [mymethod HelloMaybe $room]]]
        dict set Rooms $room $r
        $self SendMarker $room hello
    }

    # A message of $room for an epoch past ours. The epoch is read before
    # anything is checked, so it alone says nothing: rejoin only when the
    # message does not open and the room names an occupant whose JID is one
    # of the group's members as the sender. Anyone else's (an occupant out of
    # the group, one the room did not name) is left alone.
    method OutOfStep {room bytes msgNode isMam} {
        if {![catch {tacky::mls::call process $Dev $bytes}]} {
            $self Save
            return
        }
        if {[catch {$client omemo RoomSender $room $msgNode $isMam} real] || $real eq ""} {
            jlog inform "mls: $room: a message for a later epoch from an occupant the room did not name; not asking to be added again"
            return
        }
        foreach {i jid dev} [$self Leaves $room] {
            if {$jid eq $real} {
                $self Rejoin $room
                return
            }
        }
        jlog inform "mls: $room: a message for a later epoch from $real, who is in no leaf of the group; not asking to be added again"
    }

    # Out of step (a message of an epoch this device never saw): rejoin.
    method Rejoin {room} {
        set r [$self Room $room]
        set now [$self Now]
        if {[dict get $r rejoin_at] > 0 && $now - [dict get $r rejoin_at] < $REJOIN_GAP_MS} return
        dict set r rejoin_at $now
        dict set Rooms $room $r
        jlog inform "mls: $room is out of step; asking to be added again"
        $self SendMarker $room rejoin
    }

    # -- outgoing ---------------------------------------------------------------

    # Whether what is sent to $chatJid (a room, or room?join) is sealed by
    # MLS (message.tcl: then not by OMEMO too).
    method seals {chatJid} {
        if {[catch {jid norm [jid bare [regsub {\?join$} $chatJid ""]]} room]} { return 0 }
        if {[$Ds Handles $room]} { return 1 }
        expr {[dict exists $Rooms $room] && [dict get $Rooms $room on]}
    }

    # Whether what is sent to the room $chatJid is sealed by this module's
    # group beside the room (mls/0), not a MUX channel's: the stamp
    # message.tcl gives our own row (StoredEncMode).
    method RoomSeals {chatJid} {
        if {[catch {jid norm [jid bare [regsub {\?join$} $chatJid ""]]} room]} { return 0 }
        if {[$Ds Handles $room]} { return 0 }
        expr {[dict exists $Rooms $room] && [dict get $Rooms $room on]}
    }

    method IsOutsideChild {child} { IsOutside $child }

    proc IsOutside {child} {
        foreach {tag ns} $OUTSIDE {
            if {[dict get $child tag] eq $tag && [dict getdef $child ns jabber:client] eq $ns} { return 1 }
        }
        return 0
    }

    proc ServerSide {child} {
        foreach {tag ns} $SERVER_SIDE {
            if {[dict get $child tag] eq $tag && [dict getdef $child ns ""] eq $ns} { return 1 }
        }
        return 0
    }

    # A <message> on its way out (client.tcl write): as it is, unless it is
    # a groupchat message with content (any child not OUTSIDE, known to us
    # or not: what is not let out stays in) to a room MLS is on for -- then the
    # sealed one, or "" when it waits (for the group, or for a commit the
    # reconcile made first) and is written later.
    method outgoing {stanza} {
        if {[dict get $stanza tag] ne "message" || [xsearch $stanza -get @type] ne "groupchat"} { return $stanza }
        if {[catch {jid norm [jid bare [xsearch $stanza -get @to]]} room]} { return $stanza }
        if {[$Ds Handles $room]} { return [$Ds Outgoing $stanza] }
        if {![dict exists $Rooms $room] || ![dict get $Rooms $room on]} { return $stanza }
        set content 0
        foreach child [dict get $stanza children] {
            if {[dict get $child tag] eq "mls" && [dict getdef $child ns ""] eq $NS} { return $stanza }
            if {![IsOutside $child]} { set content 1 }
        }
        if {!$content} { return $stanza }
        set r [dict get $Rooms $room]
        set stale [expr {[dict get $r cache] eq "" || [$self Now] - [dict get $r synced] >= $SYNC_GAP_MS
            || [dict size [dict get $r hellos]] || [dict size [dict get $r rejoins]]}]
        if {![$self Has $room] || [dict get $r pending] ne "" || [dict get $r gathering] || $stale
                || [dict get $r contested]} {
            $self Hold $room $stanza
            $self Sync $room $stale
            return ""
        }
        if {[$self Decide $room 0]} {
            $self Hold $room $stanza
            return ""
        }
        return [$self Seal $room $stanza]
    }

    method Hold {room stanza} {
        set held [dict get $Rooms $room held]
        lappend held $stanza
        dict set Rooms $room held $held
    }

    # The XEP-0420 envelope of $stanza's content for $to: {PLAIN INSIDE
    # OUTSIDE}, the serialised envelope, the children it holds and the
    # ones that stay beside it (mls/0's and mls/1's alike); the tags in
    # INNER go inside whatever OUTSIDE says (a channel's subject).
    method Envelope {to stanza {inner {}}} {
        set inside {}
        set outside {}
        foreach child [dict get $stanza children] {
            if {[IsOutside $child] && [dict get $child tag] ni $inner} { lappend outside $child } else {
                # A child of <message/> inherits jabber:client on the wire;
                # inside the envelope each names its own.
                if {![dict exists $child ns] || [dict get $child ns] eq ""} { dict set child ns jabber:client }
                lappend inside $child
            }
        }
        set env [::tacky::xmpp::sce::wrap $inside -to $to -from [$self Me] -time 1 -rpad 0]
        # <rpad/> fills the envelope to a 256-byte bucket (RFC 9420 §15.1).
        set size [string length [::tacky::xmpp::sce::serialize $env]]
        set n [expr {(256 - ($size + 13) % 256) % 256}]
        if {$n == 0} { set n 256 }
        set pad [string range [binary encode base64 [tacky::crypto::random [expr {$n + 3}]]] 0 [expr {$n - 1}]]
        dict lappend env children [dict create tag rpad ns urn:xmpp:sce:1 attrs {} body $pad children {} tail {}]
        list [::tacky::xmpp::sce::serialize $env] $inside $outside
    }

    method Seal {room stanza} {
        lassign [$self Envelope $room $stanza] plain inside outside
        set ct [lindex [tacky::mls::call encrypt [$self Device] $room $plain] 0]
        $self Save
        $self RememberSent $ct $inside
        set attrs {}
        foreach a {to type id} {
            set v [xsearch $stanza -get @$a]
            if {$v ne ""} { lappend attrs -$a $v }
        }
        return [j message {*}$attrs {
            j mls -ns $NS -type application -body [binary encode base64 $ct]
            j body -body $FALLBACK
            j encryption -ns urn:xmpp:eme:0 -namespace $NS -name MLS
            j store -ns urn:xmpp:hints
            foreach c $outside { j #as-is $c }
        }]
    }

    method RememberSent {ct inside} {
        dict set Sent [::tacky::MlsCtHash $ct] $inside
        if {[dict size $Sent] > $REPLAY_KEEP} { set Sent [dict remove $Sent [lindex [dict keys $Sent] 0]] }
        set kept [$self Stored sent]
        lappend kept [::tacky::MlsCtHash $ct]
        catch {$self Store sent [lrange $kept end-[expr {$REPLAY_KEEP - 1}] end]}
    }

    # -- incoming ---------------------------------------------------------------

    # A message as it came (muc.tcl live, message.tcl Open from the archive
    # with its stamp $ts): as it is when it carries no <mls/>; the message it
    # held, put back together, for one this device opened; "" for one that
    # is no row (a commit, a welcome, a marker, a replay, one whose sender
    # does not check); for one it cannot open, the node marked
    # `unreadable:NS` (not in the group) or `not_for_us` (in it, but an
    # epoch it was not there for), whose body is the sender's line. $clock
    # is the clock $ts is on (message.tcl Classify's): `server`, the
    # archive's stamp, or `local`.
    method decryptForwarded {msgNode {ts 0} {clock server}} {
        set mls [lindex [xsearch $msgNode mls -ns $NS] 0]
        if {$mls eq ""} {
            # A MUX channel's (https://ns.another.im/mls/1): its archive's
            # copy, read in the archive's order by mlschannel.tcl's walk.
            if {[llength [xsearch $msgNode mls -ns $NS1]]} {
                if {![$self Usable] || [catch {$self Device}]} {
                    return [$Ds Unreadable $msgNode]
                }
                return [$Ds Decrypt $msgNode $ts]
            }
            return $msgNode
        }
        set type [xsearch $mls -get @type]
        set isMam [expr {$ts ne "" && $ts != 0}]
        # When it was said: the archive's stamp (microseconds) for the
        # archive's copy, else now. A marker is weighed by it (OnMarker), a
        # commit applied marks it (applied_at). On this device's clock, as
        # the add and every other time here are: the server's stamp less
        # its offset from ours (XEP-0202), so a device clock minutes off
        # the server's neither puts the archive's copy of a hello said just
        # after its add past HELLO_RETRY_MS (re-added), nor before a commit
        # it follows.
        set when [expr {$isMam && [string is wide -strict $ts]
            ? [$self OurClock $ts $clock] / 1000 : [$self Now]}]
        if {[catch {jid norm [jid bare [xsearch $msgNode -get @from]]} from]} { return "" }
        if {$type ne "welcome" && [xsearch $msgNode -get @type] eq "groupchat"} { $self Seen $from }
        if {$type in {hello rejoin leave}} {
            if {[$self Usable]} { $self OnMarker $from $type $mls $msgNode $isMam $when }
            return ""
        }
        if {$type ni {application commit welcome}} { return "" }
        if {![$self Usable] || [catch {$self Device} d]
                || [catch {binary decode base64 -strict [xsearch $mls -get body]} bytes]} {
            if {$type eq "application"} { return [$self Unreadable $msgNode] }
            return ""
        }
        if {$type eq "welcome"} {
            $self OnWelcome $msgNode $mls $bytes
            return ""
        }
        # What the bytes are decides, never the sender's `type`: a commit or
        # a proposal (peek's handshake flag) is the group's business, the
        # rest an application message. `type` is for a client that does not
        # open it (mls-0.md §3.3).
        if {[catch {tacky::mls::call peek $bytes} at]} {
            set handshake [expr {$type eq "commit"}]
        } else {
            set handshake [expr {[lindex $at 2] eq "1"}]
        }
        # A room's message comes from a room this client knows (joined,
        # joining, bookmarked): one from anywhere else, a user JID's chat
        # message among them, makes no room state and no hello (P2 L7).
        if {[catch {$client muc IsKnown $from} known] || !$known} {
            jlog debug "mls: an MLS $type from $from, no room of ours, not acted on"
            return [expr {$handshake ? "" : [$self Unreadable $msgNode]}]
        }
        if {$handshake} {
            $self OnCommit $from $bytes $msgNode $isMam $when
            return ""
        }
        set room $from
        if {![$self Has $room]} {
            if {!$isMam} { $self HelloMaybe $room }
            return [$self PreWelcome $room $bytes $msgNode $isMam]
        }
        if {[catch {tacky::mls::call peek $bytes} at] || [lindex $at 0] ne $room} {
            jlog inform "mls: a message of $room that is no MLS message of its group is the sender's line marked unreadable"
            return [$self Unreadable $msgNode]
        }
        set epoch [lindex $at 1]
        set hash [::tacky::MlsCtHash $bytes]
        # Our own, reflected: what it held.
        if {[dict exists $Sent $hash]} {
            return [$self Opened $msgNode [dict get $Sent $hash] [$self Me] [$self MyDev]]
        }
        if {$hash in [$self Stored sent]} { return "" }
        set key [list $room $epoch $hash]
        # Opened before, held for its sender's key (LeafPinned reads it
        # again once the fetch ended): a copy meanwhile is not shown.
        if {[dict exists $Unpinned $hash]} {
            set u [dict get $Unpinned $hash]
            set k [dict get $u jid]/[dict get $u dev]
            if {[dict exists $LeafPins $k] && [dict get $LeafPins $k state] eq "pending"} {
                # Still waiting: the archive's row stays sealed, a live copy is not shown.
                return [expr {$isMam ? [$self Held $msgNode] : ""}]
            }
            dict unset Unpinned $hash
            return [$self Read $room [dict get $u got] $msgNode $isMam 1]
        }
        if {$key in [$self Stored replay]} {
            jlog inform "mls: a message of $room opened before came again; not shown"
            return ""
        }
        set r [$self Room $room]
        set ours [lindex [tacky::mls::call epoch $d $room] 0]
        # What the group this device holds cannot open may be of the group a
        # welcome on its way brings (it said rejoin, or a welcome is being
        # looked at): kept for it as a device with no group keeps it
        # (Unopened; interop #39 mls-11's fA, which reached a device with a
        # stale group with the welcome that re-added it).
        if {$epoch > $ours} {
            $self OutOfStep $room $bytes $msgNode $isMam
            return [$self Unopened $room $hash $msgNode $isMam "of epoch $epoch, past this device's $ours"]
        }
        if {$epoch < [dict get $r joined]} {
            # Sealed for an epoch before the welcome that put this device in
            # the group: MLS gives a joiner no key of an earlier epoch, by
            # design (RFC 9420 §8). Counted as such, for the history relay.
            return [$self Unopened $room $hash $msgNode $isMam "of epoch $epoch, before this device joined at [dict get $r joined],"]
        }
        if {$epoch + $PAST_EPOCHS < $ours} {
            return [$self Unopened $room $hash $msgNode $isMam "of epoch $epoch, more than $PAST_EPOCHS before this device's $ours,"]
        }
        if {[catch {tacky::mls::call process $d $bytes} got]} {
            return [$self Unopened $room $hash $msgNode $isMam "that does not open ($got)"]
        }
        # Kept before the welcome and read now, in this group.
        dict unset PreWelcome $hash
        $self Save
        set replay [$self Stored replay]
        lappend replay $key
        catch {$self Store replay [lrange $replay end-[expr {$REPLAY_KEEP - 1}] end]}
        $self Read $room $got $msgNode $isMam 0 $hash
    }

    # An application message $msgNode of $room that `process` opened
    # ($got): the message it held, or "" (not shown), or held for its
    # sender's OMEMO key ($again: read again after that fetch ended).
    method Read {room got msgNode isMam again {hash ""}} {
        lassign $got kind sender plain
        if {$kind ne "application"} { return "" }
        set key ""
        foreach {identity k} [tacky::mls::call members $Dev $room] {
            if {$identity eq $sender} { set key $k; break }
        }
        lassign [$self Classify $sender $key] state jid dev
        if {$state in {unpinned unknown}} {
            # A member whose key this device has not fetched yet (it joined
            # by a welcome and has not spoken, or a commit from the same
            # archive page added it a moment ago): the message is kept and
            # read again once the key is here -- a live one not shown till
            # then, the archive's as a sealed placeholder row (Held) --
            # else counted as one this device could not read, for the
            # history relay.
            $self PinLeaf $room $jid $dev
            if {!$again && $hash ne ""} {
                dict set Unpinned $hash [dict create got $got room $room node $msgNode jid $jid dev $dev mam $isMam]
                if {[dict size $Unpinned] > $UNPINNED_MAX} {
                    set Unpinned [dict remove $Unpinned [lindex [dict keys $Unpinned] 0]]
                }
                return [expr {$isMam ? [$self Held $msgNode] : ""}]
            }
            jlog inform "mls: a message of $room from $jid ($dev), whose key is not here, is counted as unread"
            return [$self NotForUs $msgNode]
        }
        if {$state ne "ok"} {
            if {$again} {
                jlog inform "mls: a message of $room from $jid ($dev), whose key was not found, is counted as unread"
                return [$self NotForUs $msgNode]
            }
            jlog inform "mls: a message of $room from a member whose key does not check is not shown"
            return ""
        }
        # The room's word for who sent it (omemo's RoomSender: the occupant's
        # real JID live, the vouched occupant-id from the archive), never what
        # the occupant wrote.
        if {[catch {$client omemo RoomSender $room $msgNode $isMam} real] || $real eq ""} {
            jlog inform "mls: a message of $room from an occupant the room did not name; not shown"
            set node [$self NotForUs $msgNode]
            dict set node omemo_unreadable unknown_sender
            return $node
        }
        if {$real ne $jid} {
            jlog warn "mls: a message of $room the room gives to $real is signed by $jid; not shown"
            return ""
        }
        if {[catch {::tacky::xmpp::sce::unwrap $plain -from $jid -to $room -groupchat 1} env]} {
            jlog warn "mls: a message of $room from $jid has an envelope that does not check: $env"
            return ""
        }
        return [$self Opened $msgNode [dict get $env content] $jid $dev]
    }

    # The message $msgNode held: the envelope's $content (but what is the
    # server's to say) and the outer children that may stand in the clear.
    method Opened {msgNode content jid dev} {
        set children {}
        foreach c $content {
            if {[ServerSide $c]} continue
            lappend children $c
        }
        foreach child [dict get $msgNode children] {
            if {[dict get $child tag] in {mls encryption body} || ![IsOutside $child]} continue
            lappend children $child
        }
        dict set msgNode children $children
        dict set msgNode mls_decrypted 1
        dict set msgNode sender_fp [$client omemo Fingerprint $jid $dev]
        return $msgNode
    }

    # The room's MLS traffic was seen: it may have a group (enable, Gate).
    method Seen {room} {
        if {[dict exists $Rooms $room] && [dict get $Rooms $room seen]} return
        if {![dict exists $Rooms $room]} { dict set Rooms $room [$self Fresh] }
        dict set Rooms $room seen 1
        $self SaveRooms
    }

    # One this device cannot read, not being in the group (or having no MLS):
    # the sender's line, as `unreadable:NS` (XEP-0380).
    method Unreadable {msgNode} {
        # Every path that marks a line unreadable says so here, with the
        # method that decided it.
        if {[catch {lindex [self caller] 2} why]} { set why "" }
        jlog debug "mls: the line [xsearch $msgNode -get @id] from\
            [xsearch $msgNode -get @from] is marked unreadable ($why)"
        dict set msgNode children [lmap c [dict get $msgNode children] {
            if {[dict get $c tag] eq "mls"} continue
            set c
        }]
        dict set msgNode unreadable unreadable:$NS
        return $msgNode
    }

    # Whether $msgNode carries an MLS application message (message.tcl
    # Classify: a sealed stanza, whose placeholder row the walk and the
    # settle read again in its turn).
    method Sealed {msgNode} {
        set mls [lindex [xsearch $msgNode mls -ns $NS] 0]
        if {$mls eq ""} {
            set mls [lindex [xsearch $msgNode mls -ns $NS1] 0]
            return [expr {$mls ne "" && [xsearch $mls -get @type] eq "app"}]
        }
        expr {$mls ne "" && [xsearch $mls -get @type] eq "application"}
    }

    # The archive's message opened but held for its sender's key: the shape
    # of omemo's peek (`omemo_sealed`), which message.tcl stores as a sealed
    # placeholder with the stanza as it came -- no row the host sees, not
    # counted -- and reads again in its turn (SettleSealed: the run's end,
    # and LeafPinned once the key is here), when Unpinned has its plaintext.
    method Held {msgNode} {
        dict set msgNode children [lmap c [dict get $msgNode children] {
            if {[dict get $c tag] in {mls body}} continue
            set c
        }]
        dict set msgNode mls_decrypted 1
        dict set msgNode omemo_sealed mls_unpinned
        return $msgNode
    }

    # The archive's message kept for a welcome on its way (PreWelcome): a
    # sealed placeholder row as Held's, read again once the welcome is
    # taken (PreWelcomed) or the wait is over (ExpirePre).
    method PreHeld {msgNode} {
        dict set msgNode children [lmap c [dict get $msgNode children] {
            if {[dict get $c tag] in {mls body}} continue
            set c
        }]
        dict set msgNode mls_decrypted 1
        dict set msgNode omemo_sealed mls_prewelcome
        return $msgNode
    }

    # Whether a welcome to $room may be on its way to this device, which
    # holds no group for it: a commit of the room seen in the last
    # PREWELCOME_MS (it may be the one adding this device), or a welcome to
    # the room waiting for the join, for its signer's key or being looked
    # at (OnWelcome).
    method WelcomeDue {room} {
        if {[$self Now] - [dict getdef [$self Room $room] welcome_due 0] < $PREWELCOME_MS} { return 1 }
        foreach k [dict keys $Waiting] {
            if {[lindex $k 0] eq $room} { return 1 }
        }
        $self SignerAwaited $room
    }

    method WelcomeMaybe {room} {
        if {![dict exists $Rooms $room]} { dict set Rooms $room [$self Fresh] }
        dict set Rooms $room welcome_due [$self Now]
        # Kept over a restart (Restore): the archive hands the room's
        # messages over again then, to be kept for the welcome afresh.
        $self SaveRooms
    }

    # A welcome to $room was refused or did not join: none is due from
    # what was seen so far (what is kept already waits out its time).
    method WelcomeNone {room} {
        if {[dict exists $Rooms $room]} { dict set Rooms $room welcome_due 0 }
    }

    # An application message ($bytes, $msgNode) of $room, which this device
    # holds no group for: kept while a welcome may come (WelcomeDue), up to
    # PREWELCOME_MS, then the sender's line marked unreadable; at once that
    # when no welcome is due. A copy while it is kept is not shown (the
    # archive's: a placeholder too).
    method PreWelcome {room bytes msgNode isMam} {
        set hash [::tacky::MlsCtHash $bytes]
        set now [$self Now]
        if {[dict exists $PreWelcome $hash]} {
            if {$now - [dict get $PreWelcome $hash at] < $PREWELCOME_MS} {
                return [expr {$isMam ? [$self PreHeld $msgNode] : ""}]
            }
            dict unset PreWelcome $hash
            jlog inform "mls: a message of $room that came before this device's welcome is counted as unread: no welcome was taken in time"
            return [$self Unreadable $msgNode]
        }
        if {![$self WelcomeDue $room]} {
            jlog inform "mls: a message of $room, which this device holds no group for and expects no welcome to, is the sender's line marked unreadable"
            return [$self Unreadable $msgNode]
        }
        return [$self Keep $room $hash $msgNode $isMam]
    }

    # An application message of $room that the group this device holds
    # cannot open ($why says why, for the log): kept while a welcome to the
    # room may be on its way (StaleHold), as PreWelcome keeps one for a
    # device with no group, and read in the group the welcome brings
    # (PreWelcomed); else, or once its time is up, counted in the chat's
    # run of messages this device could not read (NotForUs).
    method Unopened {room hash msgNode isMam why} {
        if {[dict exists $PreWelcome $hash]} {
            if {[$self Now] - [dict get $PreWelcome $hash at] < $PREWELCOME_MS} {
                return [expr {$isMam ? [$self PreHeld $msgNode] : ""}]
            }
            dict unset PreWelcome $hash
            jlog inform "mls: a message of $room $why, kept for a welcome on its way, is counted as unread: no welcome was taken in time"
            return [$self NotForUs $msgNode]
        }
        if {[$self StaleHold $room]} {
            jlog inform "mls: a message of $room $why is kept: a welcome to the room may be on its way to this device"
            return [$self Keep $room $hash $msgNode $isMam]
        }
        jlog inform "mls: a message of $room $why cannot be read here"
        return [$self NotForUs $msgNode]
    }

    # Whether a welcome to $room may be on its way to this device, which
    # holds a group for it: it said rejoin lately, or a welcome to the room
    # is waiting or being looked at (WelcomeDue).
    method StaleHold {room} {
        set r [$self Room $room]
        set at [dict get $r rejoin_at]
        if {$at > 0 && [$self Now] - $at < $REJOIN_GAP_MS} { return 1 }
        $self WelcomeDue $room
    }

    # Keep the message $hash of $room for a welcome on its way: a live one
    # not shown, the archive's a sealed placeholder row (PreHeld), for at
    # most PREWELCOME_MS, PREWELCOME_MAX at once (the oldest goes as if its
    # time were up).
    method Keep {room hash msgNode isMam} {
        set now [$self Now]
        dict set PreWelcome $hash [dict create room $room node $msgNode mam $isMam at $now]
        set live [dict filter $PreWelcome script {h p} { expr {[dict get $p at] > 0} }]
        if {[dict size $live] > $PREWELCOME_MAX} {
            # The oldest goes as if its time were up.
            set old [lindex [dict keys $live] 0]
            dict set PreWelcome $old at 0
            set oroom [dict get $PreWelcome $old room]
            catch {tacky::clock after cancel [dict get $PreTimers $oroom]}
            dict set PreTimers $oroom [tacky::clock after idle [list catch [mymethod ExpirePre $oroom]]]
        }
        # Entries whose time is up and the archive never brought back are
        # dropped past twice the bound.
        while {[dict size $PreWelcome] > 2 * $PREWELCOME_MAX} {
            dict unset PreWelcome [lindex [dict keys $PreWelcome] 0]
        }
        if {![dict exists $PreTimers $room]} {
            dict set PreTimers $room [tacky::clock after [expr {$PREWELCOME_MS + 10}] [list catch [mymethod ExpirePre $room]]]
        }
        return [expr {$isMam ? [$self PreHeld $msgNode] : ""}]
    }

    # The messages of $room kept for its welcome (PreWelcome), read again:
    # $all 1 once the welcome is taken, else those whose time is up, which
    # then read as unreadable. A live one goes through the room's path
    # again, the archive's placeholder rows are read again (message.tcl
    # SettleSealed; a room whose walk is running is left to the walk).
    method ReadPre {room all} {
        set now [$self Now]
        set mam 0
        set next ""
        dict for {hash p} $PreWelcome {
            if {[dict get $p room] ne $room} continue
            set age [expr {$now - [dict get $p at]}]
            if {!$all && $age < $PREWELCOME_MS} {
                set left [expr {$PREWELCOME_MS - $age}]
                if {$next eq "" || $left < $next} { set next $left }
                continue
            }
            if {$all} { dict unset PreWelcome $hash }
            if {[dict get $p mam]} {
                set mam 1
                continue
            }
            set node [dict get $p node]
            if {[catch {jid resource [xsearch $node -get @from]} nick]} { set nick "" }
            if {[catch {$client muc OnGroupchatMessage $room $nick $node} err]} {
                jlog warn "mls: a message of $room kept for a welcome: $err"
            }
            # Read (or counted unread) by now: not kept further.
            dict unset PreWelcome $hash
        }
        if {$mam && [catch {$client message SettleSealed 1 $room?join} err]} {
            jlog warn "mls: the archive's messages of $room kept for a welcome: $err"
        }
        return $next
    }

    # The welcome to $room is taken: what came before it is read, in the
    # group it brought (one of an epoch before it is counted unread).
    method PreWelcomed {room} {
        if {[dict exists $PreTimers $room]} {
            catch {tacky::clock after cancel [dict get $PreTimers $room]}
            dict unset PreTimers $room
        }
        $self ReadPre $room 1
    }

    # The wait for $room's welcome is over for the messages kept longest.
    method ExpirePre {room} {
        dict unset PreTimers $room
        set next [$self ReadPre $room 0]
        if {$next ne ""} {
            dict set PreTimers $room [tacky::clock after [expr {$next + 10}] [list catch [mymethod ExpirePre $room]]]
        }
    }

    # One of an epoch this device was not there for: counted in the chat's
    # run of messages it could not read (message.tcl, absorbUnreadable), for
    # the history relay to ask another device of ours for.
    method NotForUs {msgNode} {
        dict set msgNode children [lmap c [dict get $msgNode children] {
            if {[dict get $c tag] eq "mls"} continue
            set c
        }]
        dict set msgNode mls_decrypted 1
        dict set msgNode omemo_unreadable not_for_us
        return $msgNode
    }

    method OnMarker {room kind mls msgNode isMam {at ""}} {
        if {$at eq ""} { set at [$self Now] }
        set dev [xsearch $mls -get @device]
        if {![string is digit -strict $dev] || [string length $dev] > 10} return
        if {[catch {$client omemo RoomSender $room $msgNode $isMam} jid] || $jid eq ""} return
        if {$jid eq [$self Me] && $dev == [$self MyDev]} return
        set key $jid/$dev
        set r [$self Room $room]
        # A marker said before a commit this device applied since was
        # answered by it (its committer saw it first, in the room's order):
        # only the archive's copy can be that old -- a page of history read
        # back, a catch-up over what came live -- and acting on it again
        # would take a working member out (the
        # app's re-add after the idle minutes), or out for a leave it took
        # back with a hello since.
        if {$at < [dict get $r applied_at]} {
            jlog debug "mls: $room: a $kind of $key from the archive, older than the last commit applied here, is answered already"
            return
        }
        switch -- $kind {
            hello {
                # A device a commit added, seeing that commit before its
                # welcome: not yet one whose welcome did not open (it says
                # hello again in HELLO_RETRY_MS if so). Weighed by when the
                # hello was said, so the archive's copy of it read later is
                # still that (one said before the add was answered by it).
                # And the first hello such a device says after the add is
                # that, however late it reaches us: a device whose welcome
                # did not open says hello again (at once on the failed join,
                # then after HELLO_RETRY_MS), which is acted on. A hello the
                # server held back (a client state indication's queue, a
                # stream resumed late) reached the app as committer after its
                # idle minutes and took its member out (interop #39 section
                # 11).
                if {[dict exists $r added $key]} {
                    set since [expr {$at - [dict get $r added $key]}]
                    if {$since < $HELLO_RETRY_MS || ![dict exists $r raced $key]} {
                        jlog debug "mls: $room: a hello of $key, said $since ms after the commit that added it, is its welcome on the way"
                        dict set r raced $key 1
                        dict set Rooms $room $r
                        $self SaveRooms
                        return
                    }
                }
                dict unset r left $key
                dict set r hellos $key 1
            }
            rejoin {
                # A device asking to be added again wants to be in, whatever
                # leave it said before.
                dict unset r left $key
                dict set r rejoins $key 1
            }
            leave {
                # Out of the group from now on: once its leaf is out, a hello
                # of its (it turned MLS on again) asks to be added anew, at
                # once, whenever the commit that added it before was (interop
                # #39 mls-11: its hello within two minutes of that add was
                # taken for a welcome on the way, and it made a group of its
                # own).
                dict set r left $key 1
                dict unset r added $key
                dict unset r raced $key
            }
        }
        dict set r synced 0
        dict set Rooms $room $r
        if {$kind ne "rejoin"} { $self SaveRooms }
    }

    # A welcome, as a chat message. Taken only when (a) the room is one this
    # client is in or joining (one that comes before, from offline storage,
    # waits for the join), (b) the welcome's group is the room's (tacky-mls
    # refuses another before anything changes), (c) the member whose
    # signature the welcome's group info carries is bound to their OMEMO
    # identity and is the account that sent it, (d) this device asked for
    # one (Asked), and (e) that account has an affiliation in the room.
    method OnWelcome {msgNode mls bytes {tries 0}} {
        set room [xsearch $mls -get @room]
        if {$room eq "" || [catch {jid norm $room} room]} return
        if {[catch {jid norm [jid bare [xsearch $msgNode -get @from]]} from]} return
        if {[catch {$client muc IsKnown $room} known] || !$known} {
            set k [list $room $from]
            dict unset Waiting $k
            dict set Waiting $k [list $msgNode $mls $bytes]
            set mine [lmap key [dict keys $Waiting] { if {[lindex $key 1] ne $from} continue; set key }]
            if {[llength $mine] > $WAIT_PER_SENDER} { dict unset Waiting [lindex $mine 0] }
            if {[dict size $Waiting] > $WAIT_MAX} { dict unset Waiting [lindex [dict keys $Waiting] 0] }
            return
        }
        if {[catch {tacky::mls::call welcome_sender $Dev $bytes $room} sender]} {
            jlog debug "mls: a welcome to $room from $from does not open: $sender"
            return
        }
        # Being looked at (the signer's key, the room's members): what the
        # room relays meanwhile is kept for it (PreWelcome).
        $self WelcomeMaybe $room
        lassign $sender identity key epoch
        set who [$self Bound $identity $key]
        if {$who eq ""} {
            # The signer's OMEMO key may just not be here yet (a device
            # added after this one last looked): fetched,
            # and the welcome looked at again when the fetch ends.
            lassign [$self Classify $identity $key] state jid dev
            if {$state in {unpinned unknown} && $jid eq $from && $tries < $WELCOME_PIN_TRIES} {
                $self AwaitSigner $room $jid $dev [list $msgNode $mls $bytes [incr tries]]
                return
            }
        }
        if {$who eq "" || [lindex $who 0] ne $from} {
            jlog warn "mls: a welcome to $room sent by $from, who did not make it, is not taken"
            $self WelcomeNone $room
            return
        }
        if {![$self Asked $room $who $epoch $bytes]} {
            jlog warn "mls: a welcome to $room from $from that this device did not ask for is not taken"
            $self WelcomeNone $room
            return
        }
        $self Roster $room [mymethod Welcomed $room $from $who $epoch $bytes]
    }

    # A welcome to $room ($w: {msgNode mls bytes tries}) made by $jid's
    # device $dev, whose OMEMO key is fetched first.
    method AwaitSigner {room jid dev w} {
        jlog inform "mls: a welcome to $room from $jid ($dev) waits for that device's key"
        dict lappend SignerWait $jid/$dev [list $room {*}$w]
        set n 0
        dict for {k ws} $SignerWait { incr n [llength $ws] }
        if {$n > $WAIT_MAX} { dict unset SignerWait [lindex [dict keys $SignerWait] 0] }
        $self PinLeaf $room $jid $dev
    }

    # Whether a welcome to $room waits for its signer's key.
    method SignerAwaited {room} {
        dict for {k ws} $SignerWait {
            foreach w $ws { if {[lindex $w 0] eq $room} { return 1 } }
        }
        return 0
    }

    # Whether this device takes a welcome to $room made by the member $who
    # ({jid dev}) at $epoch: it holds no group for the room; or it is making
    # one whose first commit is not applied yet (two devices made the group
    # at once); or it said rejoin within REJOIN_GAP_MS and the welcome
    # carries its group on (made by one of its leaves, for a later epoch). A
    # group shared with others is replaced in no other case.
    method Asked {room who epoch {bytes ""}} {
        if {![$self Has $room]} { return 1 }
        set r [$self Room $room]
        if {[dict get $r creating] || [dict get $r created] || [dict get $r contested]} { return 1 }
        set at [dict get $r rejoin_at]
        if {$at <= 0 || [$self Now] - $at >= $REJOIN_GAP_MS} { return 0 }
        if {$epoch <= [lindex [tacky::mls::call epoch $Dev $room] 0]} { return 0 }
        foreach {i jid dev} [$self Leaves $room] {
            if {[list $jid $dev] eq $who} { return 1 }
        }
        # Made by a device added after this one fell behind (a member's new
        # device): taken when the group it would join holds
        # a leaf of the group this device holds besides its own, at the
        # same index (a group carried on keeps its members' leaves where
        # they were), i.e. it carries that group on. A fresh group of the
        # signer's has the signer at leaf 0 and the members it added after
        # it, so it holds none of ours where ours has it.
        if {$bytes eq "" || [catch {tacky::mls::call welcome_members $Dev $bytes $room} theirs]} { return 0 }
        set own [lindex [tacky::mls::call own_leaf $Dev $room] 0]
        set ours {}
        foreach {i identity key} [tacky::mls::call leaves $Dev $room] {
            if {$i != $own} { dict set ours [list $i $identity $key] 1 }
        }
        foreach {i identity key} $theirs {
            if {[dict exists $ours [list $i $identity $key]]} { return 1 }
        }
        return 0
    }

    method Welcomed {room from who epoch bytes members {whole 1}} {
        if {$from ni $members} {
            jlog warn "mls: a welcome to $room from $from, who has no affiliation in it, is not taken"
            $self WelcomeNone $room
            return
        }
        if {![$self Asked $room $who $epoch $bytes]} {
            $self WelcomeNone $room
            return
        }
        if {[catch {tacky::mls::call join $Dev $bytes $room} err]} {
            jlog debug "mls: a welcome to $room from $from was not taken: $err"
            $self WelcomeNone $room
            # A member's welcome for us that does not open (its key package
            # used by another's welcome): the next speaker is asked at once.
            if {![$self Has $room]} {
                set r [$self Room $room]
                dict set r hello_n 0
                dict set Rooms $room $r
                $self HelloMaybe $room
            }
            return
        }
        $self Save
        set r [$self Room $room]
        catch {tacky::clock after cancel [dict get $r hello_timer]}
        dict set r hello_timer ""
        dict set r hello_n 0
        dict set r rejoin_at 0
        catch {tacky::clock after cancel [dict get $r commit_timer]}
        foreach {k v} {pending "" kind "" removing {} adding {} welcome "" commit_timer ""} { dict set r $k $v }
        dict set r creating 0
        dict set r created 0
        catch {tacky::clock after cancel [dict get $r contest_timer]}
        dict set r contest_timer ""
        dict set r contested 0
        catch {tacky::clock after cancel [dict get $r await_timer]}
        dict set r await_timer ""
        dict set r awaiting 0
        dict set r joined [lindex [tacky::mls::call epoch $Dev $room] 0]
        dict set r last_commit [$self Now]
        # The hellos and rejoins seen while this device held no group (or
        # an old one) are not its to answer: the group it joined is what
        # their answer made, and taking a leaf out for one of them would
        # remove a working member. One
        # still unanswered is said again.
        dict set r hellos {}
        dict set r rejoins {}
        # The welcome came: none is due any more (what was kept for it is
        # read below, PreWelcomed).
        dict set r welcome_due 0
        if {![dict get $r disabled]} { dict set r on 1 }
        dict set Rooms $room $r
        $self SaveRooms
        # The devices in the group we joined may have been added with us,
        # their welcomes on the way as ours was: a hello of theirs soon
        # after is that (Added).
        $self Added $room {}
        # The key package the welcome used up is replaced.
        $self Spent $bytes
        # The members' OMEMO keys, for their credentials (and messages).
        $self PinLeaves $room
        $self Flush $room
        $self Tell $room
        # What the room relayed while the welcome was on its way.
        $self PreWelcomed $room
    }

    method OnCommit {room bytes msgNode isMam {when ""}} {
        if {$when eq ""} { set when [$self Now] }
        if {![dict exists $Rooms $room]} { dict set Rooms $room [$self Fresh] }
        set d $Dev
        set pending [dict get $Rooms $room pending]
        if {$pending ne "" && $pending eq [binary encode base64 $bytes]} {
            $self Merged $room $when
            return
        }
        if {![$self Has $room]} {
            # It may be the commit that adds this device: what the room
            # relays after it is kept for the welcome (PreWelcome).
            $self WelcomeMaybe $room
            $self HelloMaybe $room
            return
        }
        if {[catch {tacky::mls::call peek $bytes} at] || [lindex $at 0] ne $room} return
        set epoch [lindex $at 1]
        set ours [lindex [tacky::mls::call epoch $d $room] 0]
        if {$epoch < $ours} return
        if {$epoch > $ours} {
            $self OutOfStep $room $bytes $msgNode $isMam
            return
        }
        # Applied before anything of ours is dropped: a commit that does not
        # apply (not one of this group's, or garbage) leaves our pending one
        # to come back from the room and count.
        set before [tacky::mls::call leaves $d $room]
        if {[catch {tacky::mls::call process $d $bytes} got]} {
            if {[catch {$client omemo RoomSender $room $msgNode $isMam} who] || $who eq ""} {
                set who "an occupant the room did not name"
            }
            if {[dict get $Rooms $room created]} {
                $self Contested $room $who
                return
            }
            jlog warn "mls: a commit of $room from $who does not apply: $got"
            return
        }
        $self Save
        lassign $got kind epoch active committer
        if {$kind ne "commit"} {
            # A proposal is kept by OpenMLS for a commit to take up; nothing
            # else here is a handshake message.
            if {$kind ne "proposal"} { jlog warn "mls: a handshake message of $room opened as $kind; dropped" }
            return
        }
        set redo 0
        if {$pending ne ""} {
            # Another device's commit for the epoch ours was made in came
            # first and applied (which dropped ours): the change is made
            # again after it.
            catch {tacky::mls::call discard $d $room}
            $self ClearPending $room
            set redo 1
        }
        dict set Rooms $room created 0
        dict set Rooms $room applied_at [expr {max([dict get $Rooms $room applied_at], $when)}]
        # A commit for our epoch applied: this device is in step after all.
        dict set Rooms $room rejoin_at 0
        # Its committer reconciled after the hellos and rejoins the room
        # relayed before it, as this device saw them (one order): they are
        # answered, and acting on them again would take the leaves it just
        # added out again, commit after commit. A device
        # whose welcome did not open says hello again.
        dict set Rooms $room hellos {}
        dict set Rooms $room rejoins {}
        if {!$active} {
            jlog inform "mls: this device was taken out of $room's group"
            catch {tacky::mls::call delete $d $room}
            $self Save
            dict set Rooms $room joined -1
            dict set Rooms $room hello_n 0
            $self HelloMaybe $room
            $self Tell $room
            return
        }
        $self Strangers $room $before $committer
        $self Removed $room $before
        $self Added $room $before $when
        $self SaveRooms
        $self PinLeaves $room
        if {$redo} { tacky::clock after idle [list catch [mymethod Sync $room 1]] }
        $self Flush $room
        $self Tell $room
    }

    # A commit for the first epoch of the group this device made that does
    # not apply: another device's, which made the room's group at once and
    # whose first commit the room relayed first, or garbage -- nothing tells
    # them apart, the other group's being closed to us. The group is kept;
    # our first commit is dropped (its welcome never goes) and we say hello,
    # so the other group's members add us and their welcome replaces ours
    # (Asked). With no welcome within HELLO_RETRY_MS the commit was garbage,
    # and our first commit is made again.
    method Contested {room who} {
        set r [dict get $Rooms $room]
        if {[dict get $r contested]} return
        jlog warn "mls: $room: a commit for the first epoch of our group from $who does not apply; asking to be added, making the group's first commit again if nobody does"
        if {[dict get $r pending] ne ""} {
            catch {tacky::mls::call discard $Dev $room}
            $self Save
        }
        catch {tacky::clock after cancel [dict get $r commit_timer]}
        foreach {k v} {pending "" kind "" removing {} adding {} welcome "" commit_timer "" contested 1} { dict set r $k $v }
        catch {tacky::clock after cancel [dict get $r contest_timer]}
        dict set r contest_timer [tacky::clock after $HELLO_RETRY_MS [list catch [mymethod Uncontested $room]]]
        dict set r hello_n 1
        dict set r hello_at [$self Now]
        dict set Rooms $room $r
        $self SaveRooms
        $self SendMarker $room hello
        $self Tell $room
    }

    # No welcome came after Contested: our first commit goes again.
    method Uncontested {room} {
        if {![dict exists $Rooms $room] || ![dict get $Rooms $room contested]} return
        catch {tacky::clock after cancel [dict get $Rooms $room contest_timer]}
        if {[$self SignerAwaited $room]} {
            dict set Rooms $room contest_timer [tacky::clock after $HELLO_RETRY_MS [list catch [mymethod Uncontested $room]]]
            return
        }
        dict set Rooms $room contest_timer ""
        dict set Rooms $room contested 0
        dict set Rooms $room hello_n 0
        if {![$self Has $room]} return
        jlog inform "mls: $room: no welcome came; our group's first commit goes again"
        $self Sync $room 1
    }

    # A commit added a device whose JID has no affiliation in the room, or
    # one whose credential does not check: it is applied (refusing it would
    # split the group), counted, told as a notice naming who added it, and
    # removed by whoever speaks next. A device whose OMEMO key is still
    # being fetched is judged once the fetch ends (Recount). $before is the
    # raw leaves before the commit; `by` is the committer's JID only when
    # its own credential checks.
    method Strangers {room before committer} {
        set had {}
        foreach {i identity key} $before { dict set had $i/$identity 1 }
        set by ""
        foreach {identity key} [tacky::mls::call members $Dev $room] {
            if {$identity ne $committer} continue
            lassign [$self Classify $identity $key] state jid
            if {$state eq "ok"} { set by $jid }
            break
        }
        set suspects [dict get $Rooms $room suspects]
        foreach {i identity key} [tacky::mls::call leaves $Dev $room] {
            if {![dict exists $had $i/$identity]} { dict set suspects $i/$identity $by }
        }
        dict set Rooms $room suspects $suspects
        $self Recount $room
    }

    # The devices another member's commit added (new leaves since $before):
    # a hello of theirs soon after is their seeing the commit first.
    method Added {room before {at ""}} {
        if {$at eq ""} { set at [$self Now] }
        set had {}
        foreach {i identity key} $before { dict set had $i/$identity 1 }
        foreach {i identity key} [tacky::mls::call leaves $Dev $room] {
            if {[dict exists $had $i/$identity]} continue
            lassign [$self Classify $identity $key] state jid dev
            if {$jid ne ""} {
                dict set Rooms $room added $jid/$dev $at
                dict unset Rooms $room raced $jid/$dev
            }
        }
    }

    # The devices another member's commit took out ($before: the raw leaves
    # before it): no longer ones a commit added, so a hello of theirs asks
    # to be added anew at once (a device taken out for
    # its leave, its hello within two minutes of its first add dropped).
    method Removed {room before} {
        set now {}
        foreach {i identity key} [tacky::mls::call leaves $Dev $room] { dict set now $i/$identity 1 }
        foreach {i identity key} $before {
            if {[dict exists $now $i/$identity]} continue
            lassign [$self Classify $identity $key] state jid dev
            if {$jid ne ""} {
                dict unset Rooms $room added $jid/$dev
                dict unset Rooms $room raced $jid/$dev
            }
        }
    }

    method Recount {room} {
        if {![dict exists $Rooms $room] || ![$self Has $room]} return
        set r [dict get $Rooms $room]
        set g [dict get $r cache]
        set suspects [dict get $r suspects]
        set left {}
        set n 0
        foreach {i identity key} [tacky::mls::call leaves $Dev $room] {
            set k $i/$identity
            lassign [$self Classify $identity $key] state jid dev
            if {$state in {unpinned unknown}} {
                if {[dict exists $suspects $k]} { dict set left $k [dict get $suspects $k] }
                continue
            }
            if {$state eq "ok" && $jid eq [$self Me] && $dev == [$self MyDev]} continue
            set stranger [expr {$state ne "ok" || ($g ne "" && [dict getdef $g whole 1]
                && $jid ni [dict get $g roster])}]
            if {$stranger} { incr n }
            if {$stranger && [dict exists $suspects $k]} {
                set by [dict get $suspects $k]
                if {$state ne "ok"} {
                    jlog warn "mls: [expr {$by eq "" ? "a member whose key does not check" : $by}] added to $room a device whose key does not check"
                    $self StrangerNotice $room "" 0 $by
                } else {
                    jlog warn "mls: [expr {$by eq "" ? "a member whose key does not check" : $by}] added $jid ($dev), who is no member of $room"
                    $self StrangerNotice $room $jid $dev $by
                }
            }
        }
        dict set Rooms $room suspects $left
        dict set Rooms $room strangers $n
        dict set Rooms $room synced 0
    }

    method StrangerNotice {room jid dev by} {
        set chat ${room}?join
        set notice [dict create type mls_stranger jid $jid device $dev by $by]
        set who [expr {$by eq "" ? "A member whose key does not check" : $by}]
        set body [expr {$jid eq ""
            ? "$who added a device whose key does not check to the encrypted group"
            : "$who added $jid, who is not a member, to the encrypted group"}]
        set msg [dict create timestamp [tacky::clock microseconds] chat_jid $chat from_jid "" \
            body $body server_status "" notice $notice]
        if {[catch {dict get [$client message messagestore store [list $msg]] inserted} inserted]} {
            jlog warn "mls: $room: a notice could not be filed: $inserted"
            return
        }
        if {![llength $inserted]} return
        $client emit message <New> -jid $chat \
            -message [lindex [$client message messagestore get ids $chat $inserted] 0]
    }
}
