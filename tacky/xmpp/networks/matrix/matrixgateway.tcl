if 0 {
    tacky_matrixgateway - the chats of Matrix users and rooms through a
    gateway: the client's module `matrixgateway`.

    What a Matrix gateway is and has, and nothing of keys: which domains are
    one, which is the account's own, its rooms' facts, whether and how a chat
    of its can be called. Its messages are Megolm's (../../encryption/olm),
    which knows no gateway: this module enrols there as the bridge
    (bridge.tcl, whose table says what is asked and what silence means) and
    answers by `answer VERB ARG ..`. It makes the key backup
    (matrixbackup.tcl) and the call driver (matrixcall.tcl).

    An account has one Matrix gateway, never two. A domain is one by its
    disco#info alone, asked of the server's items and, where it lists none,
    of the transports the user is registered with; the one chosen is pinned
    (`account.gw`, a row of the module `matrix`): what is its is known at
    once, with no network too, and what another domain says of itself
    changes nothing. It is replaced only when the gateway moves
    (GatewayMoves). An <event/> with a gateway's attributes (an id, a room),
    a <sent/> and a u%srv@ address count from that one alone (FromGateway);
    an event with neither attribute is one between XMPP accounts.

    What it calls in the encryption: Settled, Rebind, Unbind,
    RoomTaken, Stale, SessionEnd, EmitState, what an event in the clear
    says (RoomEncrypts, MemberIs, Redaction, VerificationEvent, MessageOf,
    ShareOf), and the questions AskedAt, RoomOf, RoomJids, ChatWasEncrypted.

    In the store: gw, gw_old and gw_gone of the row `account` of the module
    `matrix` (../../encryption/olm/rows.tcl's head).
}

tacky::type tacky_matrixgateway {
    option -client -readonly yes
    # The encryption's module, the client's own unless a test says otherwise.
    option -matrix -default "" -readonly yes

    # The events of a MatrixRTC ring or decline.
    typevariable RTC_EVENTS {
        m.call.notify m.rtc.notification org.matrix.msc4075.rtc.notification
        org.matrix.msc4075.call.notify org.matrix.msc4310.rtc.decline
    }

    # The account's gateway counts as gone by an error that may pass once it
    # says so in another session this long after the first (PinAnswer).
    typevariable GW_GONE_MS 600000

    variable client
    variable matrix
    # The account's gateway, "" for none yet: a domain, as `account.gw` keeps
    # it (SetPin). An account has one, never two.
    variable Pin ""
    # Its features, "" until its disco#info or the server's walk said them.
    variable Feats ""
    # The gateways the account's server lists, as the services walk of this
    # session found them, in its order: domain -> features; and 1 once that
    # walk has answered.
    variable ServerGw {}
    variable Walked 0
    # With no gateway yet: the roster's transports that are one, domain ->
    # features. The account's may be one of them only when the server lists
    # none (ChooseGateway).
    variable Found {}
    # 1 once this session logged the pinned gateway against the server's.
    variable PinWarned 0
    # 1 once this session knows the account's gateway (GatewayKnown); 1 when
    # it was first pinned by this process.
    variable GwSettled 0
    variable GwNew 0
    variable Live 0
    # 1 or 0: the gateway's users not in an encrypted chat announce XEP-0353
    # (their disco#info); "" while the first is asked, `unasked` before
    # (Jingles).
    variable UsersJingle unasked
    # room id -> 1 while a members refresh is due (OnRoomPresence)
    variable MembersDue {}
    # The `after` ids still to run (Later), cancelled with the module.
    variable Afters {}
    # The key backup, and the call driver ("" on a client with no calls).
    variable Backup ""
    variable Driver ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix [if {$options(-matrix) ne ""} {string cat $options(-matrix)} else {string cat $client.matrix}]
        set Backup [tacky_matrixbackup %AUTO% -client $client -matrix $matrix -gateway $self]
        set Pin [$self A1 gw]
        $matrix bridge enrol [mymethod answer]
        # What a build without this module kept of the seeds' entry.
        lassign [$matrix bridge kept] ts node
        if {$ts ne ""} { $Backup TakeSealed $ts $node }
        $Backup HealStamp
        if {[$client has calls]} {
            set Driver [tacky_matrixcall %AUTO% -client $client -matrix $matrix -gateway $self]
            $client calls AddDriver matrix $Driver Matrix
        }
        # What the core asks of a chat (client/ask.tcl).
        $client ask answer rings matrixgateway [mymethod AskRings]
        $client ask answer groupWay matrixgateway [mymethod AskGroupWay]
        $client ask answer sealUnsaid matrixgateway [mymethod AskUnsaid]
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Resumed> [mymethod OnResumed]
        $client bus subscribe $self <Message> [mymethod OnStanza]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self search:<Services> [mymethod OnServices]
        $client bus subscribe $self muc:<Joined> [mymethod OnRoomJoined]
        # A Matrix room's joins and leaves reach the device as MUC presence
        # (the gateway forwards m.room.member in DMs only): the members are
        # asked again at the next send, and a leave rotates (AUDIT-B B5).
        foreach ev {<Presence> <Unavailable> <Kicked> <Banned>} {
            $client bus subscribe $self muc:$ev [mymethod OnRoomPresence $ev]
        }
    }

    destructor {
        catch {$client ask forget matrixgateway}
        catch {$client bus unsubscribe $self}
        catch {$matrix bridge leave}
        if {$Driver ne ""} {
            catch {$client calls RemoveDriver matrix}
            catch {$Driver destroy}
        }
        catch {$Backup destroy}
        foreach id $Afters { tacky::clock after cancel $id }
    }

    # A field of the account's row that names a domain, "" for none.
    method A1 {f} {
        if {[catch {jid norm [$matrix A $f]} d]} { return "" }
        return $d
    }

    method Later {args} {
        set Afters [lmap id $Afters { if {$id ni [tacky::clock after info]} continue; set id }]
        lappend Afters [tacky::clock after idle [list {*}[mymethod {*}$args]]]
    }

    # The bridge's questions (bridge.tcl VERBS).
    method answer {verb args} {
        switch -- $verb {
            claims     { return [$self GatewaysChat {*}$args] }
            userOf     { return [JidMxid {*}$args] }
            jidOf      { return [::tacky::xmpp::megolm::gateway_jid {*}$args [$self OwnGateway]] }
            from       { return [$self FromGateway {*}$args] }
            shut       { return [$self Shut {*}$args] }
            domains    { return [if {$Pin ne ""} {list $Pin}] }
            domain     { return [$self OwnGateway] }
            present    { return [$self HasGateway] }
            start      { return [$self Start] }
            advertise  { catch {$client matrixrtc Advertise}; return }
            roomFacts  { return [$self RoomFacts {*}$args] }
            begins     { return [$self Begins {*}$args] }
            begin      { return [$self Begin {*}$args] }
            callEvent  { return [$self CallEvent {*}$args] }
            callKey    { if {[$client has matrixrtc]} { $client matrixrtc OnKey {*}$args }; return }
            sent       { return [$self Sent {*}$args] }
            eventId    { return [$self EventId {*}$args] }
            takeBack   { return [$self TakeBack {*}$args] }
            fileOut    { return [$self FileOut {*}$args] }
            fileIn     { return [$self FileIn {*}$args] }
            sendPlain  { return [$self SendPlain {*}$args] }
            authorOf   { return [$self AuthorOf {*}$args] }
            mayRedact  { return [$self MayRedact {*}$args] }
            plainEvent { return [$self PlainEvent {*}$args] }
            keyFiled   { return [$Backup Noted {*}$args] }
            keyWanted  { return [$Backup Wanted {*}$args] }
            sealedTs   { return [$Backup SealedTs] }
            sealedNode { return [$Backup SealedNode] }
            sealedTake { return [$Backup TakeSealed {*}$args] }
            backup     { return [$Backup {*}$args] }
        }
        return -code error "no answer to $verb"
    }

    method OnReady {args} {
        set Live 1
        set ServerGw {}
        set Walked 0
        set PinWarned 0
        set GwSettled 0
        set Said {}
        set Asking {}
        # With Megolm off too: which chats are a gateway's, and which of them
        # are encrypted, is known all the same (Start, AskUnsaid).
        # The domains to ask: the account's gateway, or while it has none the
        # roster's transports (our server's items come as <Services>). A
        # gateway is only one of these whose disco#info says so, never a
        # domain merely seen in an <event/> or named by a chat we keep
        # (AUDIT-B B8: a stranger's domain could be registered with, and its
        # <room-info/> answers rewrote real rooms).
        set Found {}
        set old [$matrix A gw_old]
        set ask [if {$Pin ne ""} {if {$Feats eq ""} {list $Pin}} else {$self Transports}]
        foreach d [lsort -unique $ask] {
            if {$d ni $old} { ::tacky::disco::ask $client $d [mymethod OnDisco $d] }
        }
        $self Start
    }

    method OnDisconnect {args} {
        set Live 0
        set InfoOut {}
        set UsersJingle unasked
        set MembersDue {}
        set Said {}
        set Asking {}
    }

    # =====================================================================
    # Which domain is a gateway, and which the account's
    # =====================================================================

    method SetPin {domain} {
        $matrix SetA gw $domain
        set Pin $domain
        set Feats ""
    }

    # Whether the account's Matrix gateway counts: on, and there is one
    # (megolm/0 itself is in our caps without one, Advertise). MatrixRTC's
    # feature follows (matrixrtc Advertise).
    method Advertised {} { expr {[$matrix Enabled] && $Pin ne ""} }
    method HasGateway {} { expr {$Pin ne ""} }
    method OwnGateway {} { return $Pin }

    # Whose CHAT is: 1 at the account's gateway, known at once and with no
    # network; `wait`, for ever, at one that was (GatewayMoves); 0 elsewhere,
    # whatever another domain says of itself.
    method GatewaysChat {chat} {
        # (Asked for every chat and presence.)
        if {$Pin eq "" || $chat eq "" || [catch {Bare $chat} b] || [string first @ $b] < 0} { return 0 }
        set d [jid domain $b]
        if {$d eq $Pin} { return 1 }
        if {$d in [$matrix A gw_old]} { return wait }
        return 0
    }
    # Why nothing is sent to CHAT, for one that `claims` says no more of.
    method Shut {chat} {
        if {[$self GatewaysChat $chat] ne "wait"} { return "" }
        string cat "this chat was at the account's former Matrix gateway; it goes on at $Pin"
    }

    # Whether a stanza with an <event/> is the gateway's: by its sender's
    # domain (for our own copy, a carbon or the archive's, its addressee's).
    method FromGateway {stanza} {
        set peer [xsearch $stanza -get @from]
        if {[$matrix OwnStanza $stanza]} { set peer [xsearch $stanza -get @to] }
        if {$Pin eq "" || $peer eq "" || [catch {jid norm [jid domain $peer]} d]} { return 0 }
        expr {$d eq $Pin}
    }

    # Whether the account's gateway is DOMAIN and advertises FEATURE (since
    # 1.3.0: https://ns.another.im/matrix-rtc/0, matrixrtc.tcl).
    method GatewayHas {domain feature} {
        if {[catch {jid norm $domain} d]} { return 0 }
        expr {$Pin ne "" && $d eq $Pin && $feature in $Feats}
    }
    # Whether it takes calls as events (https://ns.another.im/megolm/0#calls).
    method CarriesCalls {} { expr {"$::tacky::xmpp::client::matrix::NS#calls" in $Feats} }

    # The server's services, as the search module's walk found them (the
    # same walk every <Ready> starts): a gateway/matrix among them with the
    # feature is a Matrix gateway.
    method OnServices {args} {
        set Walked 1
        set ServerGw [dict create]
        foreach svc [dict getdef $args -services {}] {
            set feat [expr {$::tacky::xmpp::client::matrix::NS in [dict getdef $svc features {}]}]
            set ident 0
            foreach i [dict getdef $svc identities {}] {
                if {[dict getdef $i category ""] eq "gateway" && [dict getdef $i type ""] eq "matrix"} { set ident 1 }
            }
            if {$feat && $ident} { dict set ServerGw [jid norm [dict get $svc jid]] [dict getdef $svc features {}] }
        }
        if {[dict exists $ServerGw $Pin]} { $self TakeFeatures [dict get $ServerGw $Pin] }
        # The walk is in: a gateway may be chosen now (the server's, or with
        # none listed a roster transport's).
        $self Start
    }

    # The gateway of an account that has none yet: the first the server
    # lists; only when its walk this session listed none, a roster transport
    # that is one (the Fable review of r13, H3: since Matrix is on by
    # default, any bare domain the user was ever subscribed to could
    # otherwise become the account's gateway ahead of the server's and get
    # its keys, to-device messages and backup). {DOMAIN FEATURES}, {} while
    # there is none (or the walk has not answered).
    method ChooseGateway {} {
        if {[dict size $ServerGw]} { return [lrange $ServerGw 0 1] }
        if {!$Walked} { return {} }
        foreach d [$self Transports] {
            if {![catch {jid norm $d} n] && [dict exists $Found $n]} { return [list $n [dict get $Found $n]] }
        }
        return {}
    }

    # The roster's transports we are registered with (subscription to or
    # both, as roster transportUser has it): a domain only at `from`, or none,
    # vouches for nobody and is not asked anything.
    method Transports {} {
        set out {}
        if {[catch {$client roster get} items]} { return {} }
        foreach it $items {
            set j [dict getdef $it jid ""]
            if {$j eq "" || [string first @ $j] >= 0 || [string first / $j] >= 0} continue
            if {[dict getdef $it subscription none] ni {to both}} continue
            lappend out $j
        }
        return $out
    }

    # DOMAIN's disco#info: of the account's gateway, or of a transport while
    # it has none.
    method OnDisco {domain stanza} {
        lassign [GatewayIn $stanza] is feats
        if {$is ne "1"} return
        if {$domain eq $Pin} {
            $self TakeFeatures $feats
        } elseif {$Pin eq ""} {
            dict set Found $domain $feats
        } else {
            jlog inform "matrix: $domain says it is a Matrix gateway; the account's is $Pin, and it has one"
            return
        }
        $self Start
    }

    # The account's gateway announces FEATS: its chats are callable now (or
    # not), as their rows say.
    method TakeFeatures {feats} {
        set Feats $feats
        foreach jid [$self ChatsOn $Pin] { catch {$client chatlist EmitIfChat $jid} }
        $matrix Advertise
    }

    # The 1:1 chats on DOMAIN this device knows: the rooms' JIDs and the
    # roster's contacts there.
    method ChatsOn {domain} {
        set out {}
        foreach j [$matrix RoomJids] {
            if {![catch {jid domain $j} d] && $d eq $domain} { lappend out $j }
        }
        catch {
            foreach item [$client roster get] {
                set j [dict get $item jid]
                if {![catch {jid domain $j} d] && $d eq $domain} { lappend out $j }
            }
        }
        lsort -unique $out
    }

    # The queue and what else needs a gateway, once the account has one and
    # the session is up. With Megolm off only which gateway it is: no key,
    # no list and no backup is asked for or said.
    method Start {} {
        if {!$Live} return
        # A gateway only translates (megolm-0 §10): nothing is registered
        # with it and no key is given to it. What is kept is which one is
        # the account's.
        if {$Pin eq ""} {
            lassign [$self ChooseGateway] gw feats
            if {$gw eq ""} return
            # The account's from now on (megolm-0 §10.1): what comes from
            # it is known as a gateway's before any disco answers, at the
            # next start too.
            $self SetPin $gw
            set Found {}
            $self TakeFeatures $feats
            set GwNew 1
            $self AskJoined
        } elseif {!$PinWarned && [dict size $ServerGw] && ![dict exists $ServerGw $Pin]} {
            set PinWarned 1
            jlog warn "matrix: the account's Matrix gateway $Pin is not the one its server lists ([join [dict keys $ServerGw] {, }]); asked whether it still is one"
            ::tacky::disco::ask $client $Pin [mymethod PinAnswer $Pin [incr Session]] -fresh 1
        }
        if {![$matrix Enabled]} {
            # What is read until it is on is read as before a gateway was
            # known: put right then (GatewayKnown).
            if {$GwNew} {
                $matrix SetA gw_off 1
                set GwNew 0
            }
            return
        }
        # A gateway speaks Matrix: the account's old lists are moved (InUse).
        $matrix WantLists
        $self GatewayKnown
        $matrix Settled
    }

    # What the account's gateway GW, which its server does not list any more,
    # says of itself. The account's gateway moves only when the server lists
    # another and this one says that it is none, or that there is no such
    # server: by an error that may pass (a server just started) not at once
    # but when it says so again in another session. Silence moves nothing.
    # Whom a move trusts is the account's own server: it lists the other
    # gateway, and what the old one says comes through it.
    method PinAnswer {gw session stanza} {
        if {$session ne $Session || $gw ne $Pin || ![dict size $ServerGw] || [dict exists $ServerGw $gw]} return
        lassign [GatewayIn $stanza] is
        if {$is eq "1"} {
            if {[$matrix A gw_gone] ne ""} { $matrix SetA gw_gone "" }
            return
        }
        if {$is eq ""} {
            if {[lindex [$matrix ErrorOf $stanza] 0] ni {remote-server-not-found item-not-found service-unavailable gone}} return
            set now [tacky::clock milliseconds]
            set since [$matrix A gw_gone]
            if {$since eq ""} { $matrix SetA gw_gone $now; return }
            if {$now - $since < $GW_GONE_MS} return
        }
        $self GatewayMoves $gw {*}[lrange $ServerGw 0 1]
    }
    # The sessions in which the pin was asked, counted.
    variable Session 0

    # {1 FEATURES} for a disco#info answer of a Matrix gateway, 0 for one of
    # anything else, "" for none (an error).
    proc GatewayIn {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} { return {{}} }
        set feats [xsearch $stanza query feature -gather @var]
        set ident 0
        xsearch $stanza query identity -script n {
            if {[xsearch $n -get @category] eq "gateway" && [xsearch $n -get @type] eq "matrix"} { set ident 1 }
        }
        if {!$ident || $::tacky::xmpp::client::matrix::NS ni $feats} { return 0 }
        list 1 $feats
    }

    # The account's gateway is NEW (its FEATS) from now on, and OLD never
    # again. What the person keeps: every message and key, whom and which
    # devices they verified (all by user id), the key backup's version and
    # key. The chats at OLD stay to be read and take nothing (Shut); nothing
    # more is asked of OLD, and the same rooms go on in the chats at NEW
    # (Unbind). The hosts' rows of both are said again.
    method GatewayMoves {old new feats} {
        jlog warn "matrix: the account's Matrix gateway is $new from now on; $old is none any more"
        set was [$self ChatsOn $old]
        $matrix SetA gw_gone "" gw_old [lsort -unique [concat \
            [lsearch -all -inline -not -exact [$matrix A gw_old] $new] [list $old]]]
        $self SetPin $new
        $matrix Unbind $old
        set UsersJingle unasked
        set GwNew 1
        set GwSettled 0
        foreach jid $was { catch {$client chatlist EmitIfChat $jid} }
        $self TakeFeatures $feats
        $self Start
    }

    # The account's gateway is known this session (once a session): what
    # was taken before it was -- a chat at its domain read as one between
    # XMPP accounts, from our own copies in the archive at a fresh start,
    # which name no id and no room -- is put right, and the key backup,
    # which waited for a gateway, starts.
    method GatewayKnown {} {
        if {$GwSettled} return
        set GwSettled 1
        set off [expr {[$matrix A gw_off] ne ""}]
        $matrix Rebind [expr {$GwNew || $off}]
        if {$off} { $matrix SetA gw_off "" }
        # (Whether or not the seeds are here yet: asking what the gateway
        # has needs none, and a gateway with no backup is known so now.)
        catch {$Backup OnOwnKeysReady}
    }

    # =====================================================================
    # Rooms: <room-info/>, <encryption/>
    # =====================================================================

    # The room of CHAT, asked of the gateway; CMD hears {ok ROOM} | {missing}
    # | {error TEXT}.
    method RoomFacts {chat cmd} {
        dict incr InfoOut [Bare $chat]
        $self Iq get [Bare $chat] [j room-info -ns $::tacky::xmpp::client::matrix::NS] \
            [mymethod OnRoomInfo $chat $cmd]
    }
    # bare chat -> <room-info/> iqs of it awaiting their answer
    variable InfoOut {}

    method OnRoomInfo {chat cmd verdict answer} {
        set b [Bare $chat]
        if {[dict getdef $InfoOut $b 0] > 1} { dict incr InfoOut $b -1 } else { dict unset InfoOut $b }
        if {$verdict ne "ok"} {
            if {[lindex $answer 0] eq "item-not-found"} {
                {*}$cmd missing
            } else {
                {*}$cmd error [ErrorText $answer]
            }
            return
        }
        set ri [xsearch $answer room-info -ns $::tacky::xmpp::client::matrix::NS -get node]
        set id [$self TakeRoomInfo $chat $ri]
        if {$id eq ""} { {*}$cmd error "no room id"; return }
        {*}$cmd ok $id
    }

    # The room's facts in a <room-info/>, kept by the encryption (RoomTaken);
    # answers the id, "" for none. An answer with no <room-info/> at all (a
    # gateway that answers <encryption/> with an empty result) names no room,
    # as one with no id does.
    method TakeRoomInfo {chat ri} {
        if {$ri eq ""} { return "" }
        set id [xsearch $ri -get @id]
        if {$id eq ""} { return "" }
        set members [dict create]
        set powers [dict create]
        xsearch $ri member -script m {
            set mx [xsearch $m -get @id]
            if {$mx ne ""} {
                dict set members $mx [xsearch $m -get @membership]
                set p [xsearch $m -get @power]
                if {[string is entier -strict $p]} { dict set powers $mx $p }
            }
        }
        set redact [xsearch $ri -get @redact]
        if {![string is entier -strict $redact]} { set redact "" }
        $matrix RoomTaken $chat $id [dict create direct [expr {[xsearch $ri -get @direct] eq "1"}] \
            version [xsearch $ri -get @version] algorithm [xsearch $ri -get @encryption] \
            rotation_period_ms [xsearch $ri -get @rotation_period_ms] \
            rotation_period_msgs [xsearch $ri -get @rotation_period_msgs] \
            power [xsearch $ri -get @power] members $members powers $powers redact $redact]
    }

    # Whether a chat that the gateway knows no room of is begun encrypted by
    # our first message (matrix_encrypt_dms): a DM; a room is never begun.
    method Begins {chat} {
        if {[string match {*\?join} $chat] || [RoomShaped [Bare $chat]]} { return 0 }
        $self EncryptDms
    }

    method EncryptDms {} {
        set v ""
        catch {set v [tacky_setting_get $client matrix_encrypt_dms 1]}
        expr {$v ne "0"}
    }

    method Begin {chat cmd} {
        $self Iq set [Bare $chat] [j encryption -ns $::tacky::xmpp::client::matrix::NS \
            -algorithm $::tacky::xmpp::client::matrix::MEGOLM] [mymethod OnRoomInfo $chat $cmd]
    }

    # A Matrix room joined that this device has not heard of: its
    # <room-info/> asked now, so the first message sent into it is Megolm
    # when the room is encrypted (Routes knows a room only from its facts or
    # its events, and an unknown room's message would go the plain way,
    # which the gateway refuses with <not-encrypted/>). With Megolm off it is
    # asked once a session, the row's word being an old one by then.
    method OnRoomJoined {args} {
        set jid [dict getdef $args -jid ""]
        if {$jid eq "" || [$self GatewaysChat $jid] ne "1"} return
        if {![$matrix Enabled]} {
            $self AskUnsaid $jid
            return
        }
        if {[$matrix RoomOf $jid] ne ""} return
        $self RoomFacts $jid [mymethod OnJoinedRoomInfo $jid]
    }

    method OnJoinedRoomInfo {jid verdict {room ""}} {
        if {$verdict ne "ok"} return
        $matrix EmitState [Bare $jid]
    }

    # The rooms we were in before the gateway was known.
    method AskJoined {} {
        if {![$client has muc] || [catch {$client muc rooms} rooms]} return
        foreach jid $rooms {
            if {![catch {$client muc is_joined -jid $jid} in] && $in} { $self OnRoomJoined -jid $jid }
        }
    }

    # =====================================================================
    # Megolm off, or not in the build: whether a chat is encrypted
    # =====================================================================

    # bare chat -> 1: the gateway said this session what it is; and those
    # asked, 1, or 0 for one whose answer the lost stream took with it.
    variable Said {}
    variable Asking {}

    # client/ask.tcl `sealUnsaid`: 1 while the gateway has yet to say whether
    # CHAT is encrypted, which it is then asked. Asked once a session, before
    # the first thing written there, for a room's encryption may have been
    # turned on since. With Megolm on the module asks by itself (Plan).
    method AskUnsaid {chat} {
        if {[$matrix Enabled] || [$self GatewaysChat $chat] ne "1"} { return 0 }
        set b [Bare $chat]
        if {[dict exists $Said $b] || [$matrix KeptSealed $b]} { return 0 }
        if {$Live && ![dict exists $Asking $b]} {
            dict set Asking $b 1
            $self RoomFacts $b [mymethod OnSaid $b]
        }
        return 1
    }

    # A chat it knows no room of is not begun by us encrypted (Megolm is
    # off): in the clear. An error lets nothing go: what waits fails with it.
    method OnSaid {b verdict {x ""}} {
        if {![dict exists $Asking $b]} return
        if {$verdict eq "error"} {
            # No stream: asked again on the next.
            if {[catch {$client conn state} st] || $st ne "connected"} {
                dict set Asking $b 0
                return
            }
            dict unset Asking $b
            jlog inform "matrix: whether $b is encrypted could not be learnt: $x"
            $client message SealSaid $b "the gateway did not say whether this chat is encrypted ($x)"
            return
        }
        dict unset Asking $b
        dict set Said $b 1
        $client message SealSaid $b
    }

    method OnResumed {args} {
        foreach b [dict keys $Asking] {
            if {[dict get $Asking $b]} continue
            dict unset Asking $b
            $self AskUnsaid $b
        }
    }

    # A message of ours that came back <not-encrypted/> (megolm-0 §10): its
    # chat is encrypted, from now on and whatever is on here. Heard before
    # the message's row is failed by it. (Before the gateway is known by the
    # shape of the address, and only for a line of ours in that chat: else
    # anybody could have a chat marked, and a row kept, for each address he
    # makes up.)
    method OnStanza {stanza} {
        if {[xsearch $stanza -get @type] ne "error"
                || ![llength [xsearch $stanza error not-encrypted -ns $::tacky::xmpp::client::matrix::NS]]} return
        if {[catch {Bare [xsearch $stanza -get @from]} b] || [string first @ $b] < 0} return
        if {[$self GatewaysChat $b] ne "1"
                && ($Pin ne "" || !([RoomShaped $b] || [JidMxid $b] ne "")
                    || ![$self OurLine $b $stanza])} return
        jlog inform "matrix: $b refused a message in the clear: the chat is encrypted"
        $matrix ChatEncrypts $b
        $client message SealSaid $b
    }

    # Whether the error STANZA is for a message of ours in the chat or room at
    # the bare JID B, or in a private chat there.
    method OurLine {b stanza} {
        set id [xsearch $stanza -get @id]
        foreach chat [list $b $b?join [jid norm [xsearch $stanza -get @from]]] {
            if {[$client message messagestore rowByOwnId $chat $id] ne ""} { return 1 }
        }
        return 0
    }

    # An occupant of a Matrix room came, changed or went: the room's
    # <room-info/> is due at the next send; one gone (left, kicked, banned)
    # also ends our outbound session, so what follows is under a key the
    # departed member's devices never get.
    method OnRoomPresence {ev args} {
        set jid [dict getdef $args -jid ""]
        if {$jid eq "" || [$self GatewaysChat $jid] ne "1"} return
        set room [$matrix RoomOf $jid]
        if {$room eq ""} return
        $matrix Stale $room
        if {$ev ne "<Presence>"} {
            $matrix SessionEnd $room
        }
        # The members asked again now, once for a burst of presences (a
        # join's roster, a mass leave), so the room's member list follows a
        # join or leave at once (RoomTaken -> MembersMoved emits
        # <Members>), not only at our next send (MG-DV: a Matrix user who
        # joined was missing from the list until then).
        if {$Live && [$matrix Enabled] && ![dict exists $MembersDue $room]} {
            dict set MembersDue $room 1
            $self Later RefreshMembers [Bare $jid] $room
        }
    }

    method RefreshMembers {chat room} {
        dict unset MembersDue $room
        # Asked already since the presence (a send's Plan): nothing more.
        if {!$Live || [$matrix AskedAt $room] || [dict exists $InfoOut $chat]} return
        $self RoomFacts $chat ::tacky_matrix::Ignore
    }

    # =====================================================================
    # Our events: their ids, and taking one back
    # =====================================================================

    # {OID EVENT ROOM} of the gateway's <sent/>, {} for anybody else's.
    method Sent {stanza} {
        if {$Pin eq "" || [catch {jid norm [jid bare [xsearch $stanza -get @from]]} f] || $f ne $Pin} { return {} }
        set s [xsearch $stanza sent -ns $::tacky::xmpp::client::matrix::NS -get node]
        list [xsearch $s -get @id] [xsearch $s -get @event] [xsearch $s -get @room]
    }

    method EventId {oid cmd} {
        $self Iq get $Pin [j event-id -ns $::tacky::xmpp::client::matrix::NS -id $oid] [mymethod OnEventId $cmd]
    }
    method OnEventId {cmd verdict answer} {
        if {$verdict ne "ok"} { {*}$cmd error [ErrorText $answer]; return }
        {*}$cmd ok [xsearch $answer event-id -get @event]
    }

    method TakeBack {chat evid cmd} {
        $self Iq set [Bare $chat] [j redact -ns $::tacky::xmpp::client::matrix::NS -event $evid] [mymethod OnTakenBack $cmd]
    }
    method OnTakenBack {cmd verdict answer} {
        if {$verdict ne "ok"} { {*}$cmd error [ErrorText $answer]; return }
        {*}$cmd ok ""
    }

    # A room's occupant is named by his nick, the user id without its @; the
    # writer of a 1:1 chat by the address made of his id.
    method AuthorOf {chat from nick} {
        if {[string match {*\?join} $chat] || [RoomShaped [Bare $chat]]} {
            if {[string first : $nick] > 0} { return @$nick }
            return ""
        }
        if {[catch {jid norm [jid bare $from]} b]} { return "" }
        JidMxid $b
    }

    # By the room's power levels: USER's against the one a redaction takes, as
    # the facts of the last five minutes have them.
    method MayRedact {room user asked} {
        set r [$matrix Get room/$room]
        set level [dict getdef $r redact ""]
        set fresh [expr {$r ne "" && [tacky::clock milliseconds] - [$matrix AskedAt $room] < 300000}]
        if {($level eq "" || !$fresh) && !$asked} { return ask }
        if {$level eq ""} { return 0 }
        expr {[dict getdef [dict getdef $r powers {}] $user 0] >= $level}
    }

    # =====================================================================
    # Files: Matrix's mxc addresses
    # =====================================================================

    # The mxc of a file up at URL, minted by the gateway.
    method FileOut {url cmd} {
        $self Iq get $Pin [j media-id -ns $::tacky::xmpp::client::matrix::NS -url $url -mime application/octet-stream] \
            [mymethod OnFileOut $cmd]
    }
    method OnFileOut {cmd verdict answer} {
        if {$verdict ne "ok"} {
            {*}$cmd error "the gateway gave the file no address: [ErrorText $answer]"
            return
        }
        set mxc [xsearch $answer media-id -get @mxc]
        if {[::tacky::xmpp::matrix::media_parse $mxc] eq ""} {
            {*}$cmd error "the gateway answered no mxc address"
            return
        }
        {*}$cmd ok $mxc
    }

    # Where the file of MXC is, fetched by the gateway.
    method FileIn {mxc cmd} {
        if {![$self Advertised]} {
            {*}$cmd error "no Matrix gateway serves this account"
            return
        }
        $self Iq get $Pin [j media-fetch -ns $::tacky::xmpp::client::matrix::NS -mxc $mxc] [mymethod OnFileIn $cmd]
    }
    method OnFileIn {cmd verdict answer} {
        if {$verdict ne "ok"} {
            {*}$cmd error "the gateway could not fetch the file: [ErrorText $answer]"
            return
        }
        set u [xsearch $answer media-fetch -get @url]
        if {![string match -nocase https://* $u] && ![string match -nocase http://* $u]} {
            {*}$cmd error "the gateway answered no http(s) url"
            return
        }
        set size [xsearch $answer media-fetch -get @size]
        {*}$cmd ok [list $u [expr {[string is entier -strict $size] ? $size : 0}]]
    }

    # =====================================================================
    # In the clear: a room that is not encrypted
    # =====================================================================

    # JOB (sendqueue.tcl's queue) as the gateway's plain mapping; 1.
    method SendPlain {chat job} {
        lassign [$matrix Addressing $chat] type to
        set oid [dict get $job oid]
        if {[dict get $job kind] eq "event"} {
            $client write [j message -to $to -type $type -id $oid {
                j event -ns $::tacky::xmpp::client::matrix::NS -type [dict get $job type] \
                    -body [::tacky::xmpp::matrix::jtext [dict get $job content]]
                j store -ns urn:xmpp:hints
            }]
            return 1
        }
        # (A location goes as its body, the geo: URI the gateway maps.)
        $client write [j message -to $to -type $type -id $oid {
            j body -body [dict get $job body]
            j origin-id -ns urn:xmpp:sid:0 -id $oid
        }]
        return 1
    }

    # CMD hears {ok ANSWER} | {error {CONDITION OURS TEXT}} (ErrorText).
    method Iq {kind to payload cmd} {
        $client iq request -type $kind -to $to -payload $payload -command [mymethod OnIqAnswer $cmd]
    }
    method OnIqAnswer {cmd stanza} {
        if {[xsearch $stanza -get @type] eq "result"} { {*}$cmd ok $stanza; return }
        {*}$cmd error [$matrix ErrorOf $stanza]
    }

    # The peer's MXID in a DM: the room's other member when the room is
    # known, else read off the chat's JID, which the gateway makes of the
    # MXID (u%srv@G, megolm-0 §1.1);
    # "" for a JID of no such shape.
    method PeerMxid {chat} {
        set b [Bare $chat]
        set room [$matrix RoomOf $b]
        if {$room ne ""} {
            set own [$matrix OwnMxid]
            foreach {m ms} [dict getdef [$matrix Get room/$room] members {}] {
                if {$m ne $own} { return $m }
            }
        }
        JidMxid $b
    }

    # =====================================================================
    # Calls: whether and how a chat of a gateway's can be called
    # =====================================================================

    # A call in a Matrix 1:1 chat goes one of two ways. In an encrypted chat
    # it is the m.call.* events inside Megolm (matrixcall.tcl), which a
    # gateway announces with the feature `https://ns.another.im/megolm/0#calls`. In
    # one that is not, it is XEP-0353 and Jingle as with any contact (since
    # 1.5.0), the gateway translating; but a gateway that announces the events
    # and whose user announces no XEP-0353 (disco#info) is one that knows
    # the events alone, and gets them, in the clear as that chat is.

    # Whether CHAT can be rung, for the chat list's `callable`: on a client
    # with the call module and a media backend that carries audio calls, a
    # Matrix 1:1 chat whose gateway announces the events, or, not encrypted,
    # whose user announces calls (Jingles).
    method Callable {chat} {
        if {$Driver eq "" || [$self GatewaysChat $chat] ne "1"} { return 0 }
        set b [Bare $chat]
        if {[string match {*\?join} $chat] || [RoomShaped $b]} { return 0 }
        if {[catch {::tacky::media capability audioCalls} a] || !$a} { return 0 }
        if {[$matrix Enabled] && [$self CarriesCalls]} { return 1 }
        if {[$matrix ChatWasEncrypted $b]} { return 0 }
        expr {[$client caps callable $b] || [$self Jingles $b]}
    }

    # Whether the user of the unencrypted chat B announces calls. The users
    # of a gateway are alike in this, so one is asked for all, and their
    # rows are said again when it answers yes.
    method Jingles {b} {
        if {$UsersJingle ne "unasked"} { return [string is true -strict $UsersJingle] }
        set r [$matrix Get room/[$matrix RoomOf $b]]
        if {!$Live || ![$matrix Enabled] || $r eq "" || ![dict getdef $r direct 0]} { return 0 }
        set UsersJingle ""
        $self Later AskJingles $b
        return 0
    }

    method AskJingles {b} {
        ::tacky::disco::ask $client $b [mymethod OnJingles $b]
    }

    method OnJingles {b stanza} {
        # No answer (a timeout): asked again when a row next asks.
        if {[xsearch $stanza -get @type] ne "result" && [xsearch $stanza error -get @type] ne "cancel"} {
            set UsersJingle unasked
            return
        }
        set UsersJingle [AnnouncesJmi $stanza]
        if {$UsersJingle} { foreach jid [$self ChatsOn $Pin] { catch {$client chatlist EmitIfChat $jid} } }
    }

    proc AnnouncesJmi {stanza} {
        expr {"urn:xmpp:jingle-message:0" in [xsearch $stanza query feature -gather @var]}
    }

    # A gateway's chat rings as Callable says, which reads the caps too: an
    # encrypted chat's calls are not Jingle's.
    method AskRings {bare} {
        if {[$self GatewaysChat $bare] ne "1"} { return "" }
        $self Callable $bare
    }

    # The group calls of a gateway's chats are MatrixRTC's (matrixrtc.tcl). In a
    # build without it (protocols.mk WITH_MATRIXRTC=0) they go nowhere: the verbs
    # that would make one are refused {TACKY NOT_BUILT matrixrtc} rather than
    # make a Muji call the gateway cannot carry; nothing is there to be said of.
    method AskGroupWay {jid {kind ""}} {
        if {$jid eq "" || $kind eq "voice" || [$client has matrixrtc]
                || [::tacky::core::build::has matrixrtc] || [$self GatewaysChat $jid] ne "1"} { return "" }
        list $self NoGroupCall
    }
    method NoGroupCall {verb args} {
        switch -- $verb {
            Start          { ::tacky::core::build::refuse "groupcall start" matrixrtc }
            JoinVerb       { ::tacky::core::build::refuse "groupcall join" matrixrtc }
            SetScreenShare { ::tacky::core::build::refuse "groupcall set_screen_share" matrixrtc }
            WatchStream - Deafen - Listen - Invite { ::tacky::core::build::refuse "a group call here" matrixrtc }
            InCall - LiveCount - Decline { return 0 }
            Status         { return {active 0 joined 0 count 0 mode mesh} }
        }
        return ""
    }

    # Whether a call to CHAT is known to have no way: the chat is encrypted
    # and its gateway does not carry the events.
    method CallRefused {chat} {
        set b [Bare $chat]
        expr {[$matrix ChatWasEncrypted $b]
            && (![$matrix Enabled] || ![$self CarriesCalls])}
    }

    # The way of a call to CHAT: {*}CMD jingle | event, or {*}CMD "" WHY when
    # there is none; at once when it is known. A chat not known encrypted is
    # asked of the gateway first, as a message to it is (Plan), so that a
    # call never goes in the clear in an encrypted chat.
    method CallWay {chat cmd} {
        set b [Bare $chat]
        set room [$matrix RoomOf $b]
        if {[$matrix ChatWasEncrypted $b]} {
            $self CallByEvents $b $cmd
        } elseif {![$matrix Enabled] || ($room ne ""
                && [tacky::clock milliseconds] - [$matrix AskedAt $room] < 300000)} {
            $self CallInClear $b $cmd
        } else {
            $self RoomFacts $b [mymethod OnCallRoom $b $cmd]
        }
    }

    method OnCallRoom {b cmd verdict {room ""}} {
        if {[$matrix ChatWasEncrypted $b]} {
            $self CallByEvents $b $cmd
        } elseif {$verdict eq "ok" || ($verdict eq "missing" && ![$self EncryptDms])} {
            $self CallInClear $b $cmd
        } elseif {$verdict eq "missing"} {
            # A chat not begun is begun encrypted, by the first event (PlanRoom).
            $self CallByEvents $b $cmd
        } else {
            {*}$cmd "" "the room: $room"
        }
    }

    # Whether the room CHAT is now is encrypted, for a MatrixRTC call:
    # {*}CMD 1 | 0, or {*}CMD "" WHY. The gateway is asked each time: it may
    # have been switched on since, and a chat known encrypted may be another
    # room by now, one without. {*}CMD missing for a room the
    # gateway has us not in (yet: a join may be on its way), and for a chat
    # not begun, unless BEGIN: it is begun here then, encrypted, before the
    # call writes anything to it, or, where chats are begun in the clear, 0.
    method CallSealed {chat begin cmd} {
        set b [Bare $chat]
        $self RoomFacts $b [mymethod OnCallSealed $b $begin $cmd]
    }

    method OnCallSealed {b begin cmd verdict {room ""}} {
        if {$verdict eq "error"} { {*}$cmd "" "the room: $room"; return }
        if {$verdict eq "missing"} {
            if {!$begin || [RoomShaped $b]} { {*}$cmd missing; return }
            if {[$self Begins $b]} {
                $self Begin $b [mymethod OnCallSealed $b 0 $cmd]
                return
            }
            {*}$cmd 0
            return
        }
        {*}$cmd [$matrix RoomSaysSealed $room]
    }

    method CallByEvents {b cmd} {
        if {[$matrix Enabled] && [$self CarriesCalls]} { {*}$cmd event; return }
        {*}$cmd "" "the gateway takes no calls in an encrypted chat"
    }

    method CallInClear {b cmd} {
        if {![$matrix Enabled] || ![$self CarriesCalls] || [$client caps callable $b]} {
            {*}$cmd jingle
            return
        }
        ::tacky::disco::ask $client $b [mymethod OnCallUser $cmd]
    }

    method OnCallUser {cmd stanza} {
        {*}$cmd [expr {[AnnouncesJmi $stanza] ? "jingle" : "event"}]
    }

    # The call driver's entry (calls.tcl's seam: `matrix Calls Jmi|Jingle|
    # Refused|GatheringDone`).
    method Calls {args} {
        if {$Driver eq ""} { error "matrix calls: this client has no call module" }
        $Driver {*}$args
    }

    # A room event of the driver's (an m.call.* event): queued to the chat,
    # Megolm-encrypted when the room is, the plain <event/> otherwise. SHUT
    # hears why, when it does not go for the peer's changed identity.
    method SendEvent {chat etype content {shut ""}} {
        $matrix Enqueue [Bare $chat] [dict create kind event oid [tacky::clock microseconds] \
            type $etype content $content shut $shut]
    }

    # An event the gateway sent in the clear, F its facts: the message it is
    # in STANZA's place, or "" for what is no line (a verification, a
    # redaction, the room's news, a call).
    method PlainEvent {chat room f stanza ctx} {
        set etype [dict get $f type]
        set content [dict get $f content]
        switch -glob -- $etype {
            m.room.message { return [$self PlainMessage $chat $room $f $stanza $ctx] }
            m.room.redaction { $matrix Redaction $chat $f }
            m.room.encryption {
                if {$room eq ""} { return "" }
                set periods {}
                foreach k {rotation_period_ms rotation_period_msgs} {
                    set v [::tacky::xmpp::matrix::jval $content $k]
                    if {$v ne ""} { dict set periods $k $v }
                }
                $matrix RoomEncrypts $room [::tacky::xmpp::matrix::jval $content algorithm] $periods
            }
            m.room.member {
                if {$room eq "" || $content eq ""} { return "" }
                set who [::tacky::xmpp::matrix::jval $content state_key]
                if {$who eq ""} { set who [dict get $f sender] }
                set ms [::tacky::xmpp::matrix::jval $content membership]
                if {$who ne "" && $ms ne ""} { $matrix MemberIs $room $who $ms }
            }
            m.key.verification.* {
                if {$ctx ne "archive"} { $matrix VerificationEvent $chat $room $f $etype $content }
            }
            m.call.* {
                # A call's signalling in the clear in an encrypted chat is
                # no peer's: its SDP would name whoever wrote it (the
                # gateway) as the call's other end.
                if {[$matrix ChatWasEncrypted $chat]} {
                    jlog inform "matrix: a call event in the clear in the encrypted $chat ignored"
                    return ""
                }
                if {$content ne ""} { $self CallEvent $chat $room $f $etype $content $stanza $ctx }
            }
        }
        return ""
    }

    # An m.room.message in the clear: a verification's request; a media
    # event whose file is encrypted, or whose mxc the gateway did not
    # re-host, forwarded as its JSON and opened here as the share it is; else
    # the gateway's plain mapping, its event id the row's origin-id, so a
    # redaction and an edit can name it.
    method PlainMessage {chat room f stanza ctx} {
        set content [dict get $f content]
        set type [if {$content ne ""} {::tacky::xmpp::matrix::jval $content msgtype}]
        if {$type eq "m.key.verification.request"} {
            if {$ctx ne "archive"} { $matrix VerificationEvent $chat $room $f m.room.message $content }
            return ""
        }
        set evid [dict get $f id]
        if {$type in {m.image m.file m.audio m.video} && [set m [::tacky::xmpp::matrix::media_of $content]] ne ""} {
            set said [dict get $m [if {[dict get $m caption] ne ""} {string cat caption} else {string cat url}]]
            set n [$matrix MessageOf $stanza [list [$matrix ShareOf $m] [Child body {} $said] \
                {*}[if {$evid ne ""} {list [OriginId $evid]}]]]
            # Made here, never read off the wire: what lets message.tcl take
            # the share's Matrix thumbnail (MergeThumbnail).
            dict set n matrix_media 1
            if {[dict exists $stanza archived]} { dict set n archived [dict get $stanza archived] }
            return $n
        }
        if {$evid eq ""} { return $stanza }
        dict set stanza children [concat \
            [lmap c [dict get $stanza children] { if {[dict get $c tag] eq "origin-id"} continue; set c }] \
            [list [OriginId $evid]]]
        return $stanza
    }
    proc Child {tag attrs body {ns ""}} {
        dict create tag $tag attrs $attrs children {} body $body tail {} ns $ns
    }
    proc OriginId {evid} { Child origin-id [dict create id $evid] "" urn:xmpp:sid:0 }

    # An m.call.* event opened (plain or out of Megolm) handed to the call
    # driver; the archive's and a decryption in place are history, not a
    # ring.
    method CallEvent {chat room f etype content stanza ctx} {
        if {$etype in $RTC_EVENTS} {
            # A MatrixRTC ring or decline (matrixrtc.tcl), as Element may
            # send one sealed in an encrypted room.
            if {[$client has matrixrtc]} { $client matrixrtc OnRoomEvent $chat $room $f $etype $content $ctx }
            return
        }
        if {$Driver eq "" || $ctx in {archive inplace}} return
        if {[string match {*\?join} $chat]} {
            jlog debug "matrix: a call event in a room ignored (1:1 calls only)"
            return
        }
        $Driver OnEvent [Bare $chat] $room [dict get $f sender] $etype $content $stanza
    }
}
namespace eval ::tacky_matrixgateway { namespace path [list ::tacky_matrix {*}[namespace path]] }
