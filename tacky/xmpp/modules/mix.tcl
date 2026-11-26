if 0 {
    tacky_mix - the MIX family (Mediated Information eXchange): channels
    joined through the account's own server, since 1.3.0 (a skeleton of
    reserved methods from 1.1.6).

    Specifications, as fetched from xmpp.org on 2026-10-27:
        XEP-0369 MIX-CORE           0.14.6 (2020-12-01, Experimental)
        XEP-0403 MIX-PRESENCE       0.3.2  (2020-12-01, Deferred)
        XEP-0404 MIX-ANON           0.3.1  (2020-12-01, Deferred)
        XEP-0405 MIX-PAM            0.5.3  (2022-07-15, Experimental)
        XEP-0406 MIX-ADMIN          0.3.1  (2022-03-22, Deferred)
        XEP-0407 MIX-MISC           0.1.2  (2020-11-03, Deferred)
        XEP-0408 MIX-MUC interop    0.2.0  (2021-03-09, Deferred)

    The wire shapes are the files under mix/ (namespace ::tacky::mix:
    builders answering node dicts, parsers answering plain dicts); this
    module sends them, checks who answered and keeps the state.

    A channel is joined and left through the account's own server
    (XEP-0405 <client-join/> and <client-leave/> to our bare JID), which
    keeps it in the roster; a roster get carries <annotate/> once the
    account's disco#info has named urn:xmpp:mix:pam:2 (RosterAnnotate),
    and an item marked <channel participant-id/> is a channel
    (RosterItems, RosterPush). The channels, our participant id, nick and
    subscribed nodes in each, and what the information node last said are
    the module's state (module_state `mix`, key `channels`; key `pam` the
    server's PAM answer), so a versioned roster get that changes nothing
    keeps them.

    A channel's chat is `channel?join`, the shape of a room's (message.tcl
    treats both as group chats: one author per nick, the channel's archive
    id as the stanza-id, its MAM archive the history); the chat list says
    kind `mix` (chatlist.tcl). A message from a channel (type groupchat,
    a <mix xmlns=urn:xmpp:mix:core:1/>) is put in the room shape before
    it is filed (Normalize): from=channel/NICK, the participant id as
    its XEP-0421 occupant-id (the channel's word, any sent one dropped),
    its id as a <stanza-id by=channel/> (any other one by the channel
    dropped), a XEP-0407 <retract/> as XEP-0424's. Ours is the copy
    carrying our <submission-id/> or our participant id. A <mix/> from a
    JID that is no channel of ours is dropped (OnMessage).

    Tacky API:
        tacky mix list -acc $acc                          -> list of MixChannel
        tacky mix join -acc $acc -channel $c ?-nick $n? ?-presence 0|1?
                                                          -> MixChannel
        tacky mix leave -acc $acc -channel $c
        tacky mix create -acc $acc -service $s ?-channel $name?  -> the JID
        tacky mix destroy -acc $acc -channel $c
        tacky mix info -acc $acc -channel $c              -> MixChannel
        tacky mix participants -acc $acc -channel $c      -> list of MixParticipant
        tacky mix messages -acc $acc -channel $c ?-before $id? ?-max $n?
                                                          -> list of Message
        tacky mix set_nick -acc $acc -channel $c -nick $n -> the nick taken
        tacky mix register_nick -acc $acc -service $s -nick $n -> the nick
        tacky mix config -acc $acc -channel $c            -> DataForm
        tacky mix set_config -acc $acc -channel $c -form $f
        tacky mix access -acc $acc -channel $c -list allowed|banned -> list of JIDs
        tacky mix set_access -acc $acc -channel $c -list allowed|banned -jid $j -add 0|1
        tacky mix invite -acc $acc -channel $c -invitee $jid
        tacky mix retract -acc $acc -channel $c -id $id

    Events:
        tacky listen mix <Changed>               ;# -acc: joined, left, info
        tacky listen mix <ParticipantsChanged>   ;# -acc -channel
        tacky listen mix <PresenceChanged>       ;# -acc -channel -participant ...
        tacky listen mix <Invited>               ;# -acc -inviter -channel -token -text

    Advertised: urn:xmpp:mix:core:1 and urn:xmpp:mix:pam:2 (the client's
    side of PAM).
}

source [file join [file dirname [info script]] mix core.tcl]
source [file join [file dirname [info script]] mix presence.tcl]
source [file join [file dirname [info script]] mix pam.tcl]
source [file join [file dirname [info script]] mix admin.tcl]
source [file join [file dirname [info script]] mix misc.tcl]
source [file join [file dirname [info script]] mix muc.tcl]
source [file join [file dirname [info script]] mix anon.tcl]

tacky::type tacky_mix {
    option -client -readonly yes

    variable client
    # channel bare JID -> {participant_id P nick N nodes {..} name N
    # description D contact {..}}: the channels the account is in.
    variable Channels {}
    variable Loaded 0
    # 1 when the account's disco#info named urn:xmpp:mix:pam:2, 0 when an
    # answer did not, "" before any (kept with the channels).
    variable Pam ""
    # channel -> {id {jid J nick N} ..}: the participants node as read or
    # told this session.
    variable Participants {}
    # channel -> {proxy full JID -> presence dict}: who is online in it
    # (XEP-0403), this session.
    variable Online {}
    # channel -> the <mix/> namespace it stamps its messages in, learnt from
    # a message of it carrying one namespace alone (mix/core.tcl mix_of),
    # for a channel the account is not in; a channel it is in keeps it in
    # its Channels entry (`stamp`), in the store (since 1.3.0, R13-XEP-8:
    # relearnt after every restart, a sender's <mix/> in the other
    # namespace was read first until then).
    variable Stamp {}

    typevariable MODULE mix
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable NS_EVENT http://jabber.org/protocol/pubsub#event
    typevariable NS_RETRACT urn:xmpp:message-retract:1
    # The most channels kept, participants per channel and online clients
    # per channel: what a server or a channel can make us hold.
    typevariable MaxChannels 1000
    typevariable MaxParticipants 5000
    typevariable MaxOnline 5000

    constructor args {
        $self configurelist $args
        set client $options(-client)
        if {[$client kind] ne "client"} return
        $client caps addFeature $::tacky::mix::NS_CORE
        $client caps addFeature $::tacky::mix::NS_PAM
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self pubsub:<OwnInfo> [mymethod OnOwnInfo]
        $client bus subscribe $self presence:<Own> [mymethod OnOwnPresence]
    }

    destructor {
        catch {$client bus unsubscribe $self}
    }

    # -- state ----------------------------------------------------------

    method Load {} {
        if {$Loaded} return
        set acc [$client account_id]
        if {[catch {[$client store] module_get_text $acc $MODULE channels} raw]} return
        set Loaded 1
        if {$raw ne "" && ![catch {dict size $raw}]} { set Channels $raw }
        if {![catch {[$client store] module_get_text $acc $MODULE pam} p] && $p in {0 1}} {
            set Pam $p
        }
    }

    method Save {} {
        set acc [$client account_id]
        [$client store] commit [list \
            [::tacky::core::storage::op_module_put_text $acc $MODULE channels $Channels] \
            [::tacky::core::storage::op_module_put_text $acc $MODULE pam $Pam]]
    }

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    method Changed {} { $client emit mix <Changed> -acc [$self Me] }

    # Whether $jid (a bare JID, any case) is a channel the account is in.
    method IsChannel {jid} {
        $self Load
        if {[catch {jid norm [jid bare $jid]} bare]} { return 0 }
        dict exists $Channels $bare
    }

    method Entry {channel} {
        set e [dict merge {participant_id "" nick "" nodes {} name "" description "" contact {}} \
            [dict getdef $Channels $channel {}]]
        dict create jid $channel name [dict get $e name] description [dict get $e description] \
            contact [dict get $e contact] nick [dict get $e nick] nodes [dict get $e nodes] \
            participant_id [dict get $e participant_id]
    }

    # Our nick and participant id in a channel ("" when not in it): what
    # message.tcl's MyNickFor and MyOccupantIdFor ask for a channel's chat.
    method NickOf {channel} {
        $self Load
        dict getdef [dict getdef $Channels [jid norm $channel] {}] nick ""
    }

    method ParticipantIdOf {channel} {
        $self Load
        dict getdef [dict getdef $Channels [jid norm $channel] {}] participant_id ""
    }

    # Add or update a channel; 1 when anything changed.
    method Put {channel fields} {
        set old [dict getdef $Channels $channel {}]
        if {$old eq "" && [dict size $Channels] >= $MaxChannels} {
            jlog warn "mix: $channel not kept, $MaxChannels channels already"
            return 0
        }
        set new [dict merge {participant_id "" nick "" nodes {} name "" description "" contact {}} \
            $old $fields]
        if {$new eq $old} { return 0 }
        dict set Channels $channel $new
        $self Save
        $self Trust $channel
        return 1
    }

    method Drop {channel} {
        if {![dict exists $Channels $channel]} { return 0 }
        dict unset Channels $channel
        dict unset Participants $channel
        dict unset Online $channel
        $self Save
        return 1
    }

    # The channel's stanza-ids are its own: Normalize writes them from the
    # channel's message id after taking out any other by the channel, so
    # message.tcl's SidTrust may take them (OnMucRoomInfo is how it learns
    # a room's features).
    method Trust {channel} {
        catch {$client message OnMucRoomInfo -jid $channel \
            -info [dict create fetched 1 features {urn:xmpp:sid:0 urn:xmpp:mam:2}]}
    }

    # -- the session ----------------------------------------------------

    method OnReady {args} {
        $self Load
        set Participants {}
        set Online {}
        dict for {channel e} $Channels {
            $self Trust $channel
            catch {$client message DoMucCatchup ${channel}?join}
            if {$::tacky::mix::NODE_PRESENCE in [dict get $e nodes]} {
                $self SendPresence $channel
            }
        }
    }

    method OnDisconnect {args} {
        set Participants {}
        set Online {}
    }

    # The account's disco#info (pubsub.tcl): whether the server is a PAM
    # one. When it becomes one (Pam, kept in the store, was not 1), every
    # roster get so far went without <annotate/>, so the roster is fetched
    # again whole with it: once per store, not at each sign-in, where the
    # get already carried it and roster versioning stands.
    method OnOwnInfo {args} {
        $self Load
        set features [dict getdef $args -features {}]
        if {![llength $features]} return
        set was $Pam
        set Pam [expr {$::tacky::mix::NS_PAM in $features}]
        if {$Pam ne $was} { $self Save }
        if {$Pam && $was ne "1"} {
            catch {$client roster request -full 1}
        }
    }

    # roster.tcl's get: whether it carries <annotate/>, and noted so.
    method RosterAnnotate {} {
        $self Load
        expr {$Pam eq "1"}
    }

    # A whole roster as the server answered it (roster.tcl StoreResult):
    # its marked items are the channels; with <annotate/> asked, an item
    # not marked is none.
    method RosterItems {annotated items} {
        $self Load
        set marked {}
        foreach item $items {
            set c [::tacky::mix::roster_channel $item]
            if {$c eq ""} continue
            set raw [xsearch $item -get @jid]
            if {![jid valid $raw] || [jid username $raw] eq ""} continue
            dict set marked [jid norm [jid bare $raw]] [dict get $c participant_id]
        }
        set changed 0
        if {$annotated} {
            foreach channel [dict keys $Channels] {
                if {![dict exists $marked $channel]} { incr changed [$self Drop $channel] }
            }
        }
        dict for {channel pid} $marked {
            set f [dict create]
            if {$pid ne ""} { dict set f participant_id $pid }
            incr changed [$self Put $channel $f]
        }
        if {$changed} { $self Changed }
    }

    # One pushed roster item (roster.tcl OnPush): a channel marked, or one
    # removed.
    method RosterPush {item} {
        $self Load
        set raw [xsearch $item -get @jid]
        if {![jid valid $raw]} return
        set channel [jid norm [jid bare $raw]]
        if {[xsearch $item -get @subscription] eq "remove"} {
            if {[$self Drop $channel]} { $self Changed }
            return
        }
        set c [::tacky::mix::roster_channel $item]
        if {$c eq ""} return
        set f [dict create]
        if {[dict get $c participant_id] ne ""} { dict set f participant_id [dict get $c participant_id] }
        if {[$self Put $channel $f]} { $self Changed }
    }

    # -- answers --------------------------------------------------------

    # A request's answer: a result to $command, a refusal to $onerror in
    # words.
    method Ask {iqtype to payload command onerror fallback} {
        $client iq request -type $iqtype -to $to -payload $payload \
            -command [mymethod OnAnswer $to $command $onerror $fallback]
    }

    method OnAnswer {to command onerror fallback stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set err [stanza_error $stanza]
            set text [dict get $err text]
            if {$text eq ""} { set text "$fallback ([dict get $err condition])" }
            $self Refuse $onerror $text
            return
        }
        if {$command ne ""} { {*}$command $stanza }
    }

    method Refuse {onerror text} {
        if {$onerror ne ""} { {*}$onerror $text } else { jlog warn "mix: $text" }
    }

    proc Opts {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        array get opts
    }

    # A channel's bare JID as an argument: local@service.
    proc ChannelArg {verb jid} {
        if {![jid valid $jid] || [jid username $jid] eq "" || [jid resource $jid] ne ""} {
            error "mix $verb: -channel is a channel's bare JID (local@service)"
        }
        jid norm $jid
    }

    proc ServiceArg {verb jid} {
        if {![jid valid $jid] || [jid username $jid] ne "" || [jid resource $jid] ne ""} {
            error "mix $verb: -service is a MIX service's JID (a domain)"
        }
        jid norm $jid
    }

    # -- list, join, leave (XEP-0405) -------------------------------------

    tackymethod list {args} {
        $self Load
        lmap channel [lsort [dict keys $Channels]] { $self Entry $channel }
    }

    method join {args} {
        array set opts [Opts -nick "" -presence 1 {*}$args]
        set opts(-onerror) [tacky_onerror $client mix join $opts(-command) $opts(-onerror)]
        set channel [ChannelArg join $opts(-channel)]
        $self Load
        if {$Pam eq "0"} {
            error "mix join: the account's server does not offer MIX-PAM (XEP-0405)"
        }
        set nodes [list $::tacky::mix::NODE_MESSAGES $::tacky::mix::NODE_PARTICIPANTS \
            $::tacky::mix::NODE_INFO]
        set presence [string is true -strict $opts(-presence)]
        if {$presence} { lappend nodes $::tacky::mix::NODE_PRESENCE }
        $self Ask set [$self Me] [::tacky::mix::client_join $channel $nodes $opts(-nick)] \
            [mymethod OnJoined $channel $opts(-nick) $opts(-command)] $opts(-onerror) \
            "The channel did not take us in"
    }

    method OnJoined {channel nick command stanza} {
        set cj [xsearch $stanza client-join -ns $::tacky::mix::NS_PAM -get node]
        # ejabberd 26.09's answer names its <client-join/> urn:xmpp:mix:core:1.
        if {$cj eq ""} { set cj [xsearch $stanza client-join -ns $::tacky::mix::NS_CORE -get node] }
        set d [expr {$cj eq "" ? {} : [::tacky::mix::parse_client_join $cj]}]
        set pid ""
        set proxy [::tacky::mix::parse_proxy_jid [dict getdef $d jid ""]]
        if {$proxy ne "" && [jid norm [dict get $proxy channel]] eq $channel} {
            set pid [dict get $proxy id]
        }
        set f [dict create nodes [dict getdef $d nodes {}]]
        if {$pid ne ""} { dict set f participant_id $pid }
        set taken [dict getdef $d nick ""]
        dict set f nick [expr {$taken ne "" ? $taken : $nick}]
        $self Put $channel $f
        $self Changed
        $self AfterJoin $channel
        if {$command ne ""} { {*}$command [$self Entry $channel] }
    }

    # What follows a join: the channel's history, its information and
    # participants, and our presence where it takes it.
    method AfterJoin {channel} {
        catch {$client message DoMucCatchup ${channel}?join}
        $self FetchInfo $channel
        $self FetchParticipants $channel "" ""
        if {$::tacky::mix::NODE_PRESENCE in [dict get $Channels $channel nodes]} {
            $self SendPresence $channel
        }
    }

    method leave {args} {
        array set opts [Opts {*}$args]
        set opts(-onerror) [tacky_onerror $client mix leave $opts(-command) $opts(-onerror)]
        set channel [ChannelArg leave $opts(-channel)]
        $self Load
        set shared [expr {[dict exists $Channels $channel]
            && $::tacky::mix::NODE_PRESENCE in [dict get $Channels $channel nodes]}]
        $self Ask set [$self Me] [::tacky::mix::client_leave $channel] \
            [mymethod OnLeft $channel $shared $opts(-command)] $opts(-onerror) \
            "The channel did not let us go"
    }

    method OnLeft {channel shared command stanza} {
        if {$shared} {
            $client write [j presence -to $channel -type unavailable]
        }
        if {[$self Drop $channel]} { $self Changed }
        if {$command ne ""} { {*}$command "" }
    }

    # -- create, destroy, info, participants, nick (XEP-0369) -----------

    method create {args} {
        array set opts [Opts -channel "" {*}$args]
        set opts(-onerror) [tacky_onerror $client mix create $opts(-command) $opts(-onerror)]
        set service [ServiceArg create $opts(-service)]
        set name $opts(-channel)
        if {$name ne "" && ![jid valid $name@$service]} {
            error "mix create: \"$name\" is no channel name"
        }
        $self Ask set $service [::tacky::mix::create $name] \
            [mymethod OnCreated $service $name $opts(-command)] $opts(-onerror) \
            "The service made no channel"
    }

    method OnCreated {service name command stanza} {
        set given [xsearch $stanza create -ns $::tacky::mix::NS_CORE -get @channel]
        if {$given eq ""} { set given $name }
        if {$given eq "" || ![jid valid $given@$service]} {
            jlog warn "mix: $service created a channel and named none"
            return
        }
        if {$command ne ""} { {*}$command [jid norm $given@$service] }
    }

    method destroy_channel {args} {
        array set opts [Opts {*}$args]
        set opts(-onerror) [tacky_onerror $client mix destroy $opts(-command) $opts(-onerror)]
        set channel [ChannelArg destroy $opts(-channel)]
        $self Ask set [jid domain $channel] [::tacky::mix::destroy [jid username $channel]] \
            [mymethod Done $opts(-command)] $opts(-onerror) "The channel was not destroyed"
    }

    method Done {command stanza} {
        if {$command ne ""} { {*}$command "" }
    }

    # The items of a channel's node, to $command as the <items/> node.
    method Items {channel node command onerror fallback} {
        $self Ask get $channel [j pubsub -ns $NS_PUBSUB { j items -node $node }] \
            [mymethod OnItems $command] $onerror $fallback
    }

    method OnItems {command stanza} {
        set items [xsearch $stanza pubsub -ns $NS_PUBSUB items -get node]
        if {$items eq ""} { set items [j items] }
        {*}$command $items
    }

    method describe {args} {
        array set opts [Opts {*}$args]
        set opts(-onerror) [tacky_onerror $client mix info $opts(-command) $opts(-onerror)]
        set channel [ChannelArg info $opts(-channel)]
        $self Load
        $client iq request -type get -to $channel \
            -payload [j pubsub -ns $NS_PUBSUB { j items -node $::tacky::mix::NODE_INFO }] \
            -command [mymethod OnInfo $channel $opts(-command) $opts(-onerror)]
    }

    # The information node's answer. A channel of ours whose service keeps
    # no information node (ejabberd 26.09: service-unavailable) is
    # answered with what we know of it.
    method OnInfo {channel command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set err [stanza_error $stanza]
            if {[dict exists $Channels $channel]
                    && [dict get $err condition] in {service-unavailable feature-not-implemented item-not-found}} {
                if {$command ne ""} { {*}$command [$self Entry $channel] }
                return
            }
            set text [dict get $err text]
            if {$text eq ""} { set text "The channel told nothing of itself ([dict get $err condition])" }
            $self Refuse $onerror $text
            return
        }
        set info [::tacky::mix::parse_info [xsearch $stanza pubsub -ns $NS_PUBSUB items -get node]]
        if {$info ne "" && [dict exists $Channels $channel]} {
            if {[$self Put $channel $info]} { $self Changed }
        }
        if {$command eq ""} return
        set e [$self Entry $channel]
        if {$info ne ""} { set e [dict merge $e $info] }
        {*}$command $e
    }

    method FetchInfo {channel} {
        $client iq request -type get -to $channel \
            -payload [j pubsub -ns $NS_PUBSUB { j items -node $::tacky::mix::NODE_INFO }] \
            -command [mymethod OnInfo $channel "" ""]
    }

    method participants {args} {
        array set opts [Opts {*}$args]
        set opts(-onerror) [tacky_onerror $client mix participants $opts(-command) $opts(-onerror)]
        set channel [ChannelArg participants $opts(-channel)]
        $self FetchParticipants $channel $opts(-command) $opts(-onerror)
    }

    method FetchParticipants {channel command onerror} {
        $self Items $channel $::tacky::mix::NODE_PARTICIPANTS \
            [mymethod OnParticipants $channel $command] $onerror \
            "The channel listed no participants"
    }

    method OnParticipants {channel command items} {
        set list {}
        foreach p [::tacky::mix::parse_participants $items] {
            if {[dict getdef $p retracted 0] || [dict get $p id] eq ""} continue
            if {[llength $list] >= 2 * $MaxParticipants} break
            lappend list [dict get $p id] [dict create jid [dict get $p jid] nick [dict get $p nick]]
        }
        if {[dict exists $Channels $channel]} {
            dict set Participants $channel $list
        }
        if {$command ne ""} { {*}$command [$self ParticipantList $channel $list] }
    }

    method ParticipantList {channel list} {
        set out {}
        set online [dict getdef $Online $channel {}]
        dict for {id p} $list {
            set e [dict create id $id nick [dict get $p nick]]
            set real [dict get $p jid]
            if {$real ne "" && [jid valid $real]} { dict set e jid [jid norm [jid bare $real]] }
            set avail 0
            dict for {full pres} $online {
                if {[dict get $pres participant] eq $id && [dict get $pres type] eq "available"} {
                    set avail 1
                    break
                }
            }
            dict set e available $avail
            lappend out $e
        }
        return $out
    }

    method set_nick {args} {
        array set opts [Opts {*}$args]
        set opts(-onerror) [tacky_onerror $client mix set_nick $opts(-command) $opts(-onerror)]
        set channel [ChannelArg set_nick $opts(-channel)]
        $self Ask set $channel [::tacky::mix::setnick $opts(-nick)] \
            [mymethod OnNick $channel $opts(-nick) $opts(-command)] $opts(-onerror) \
            "The channel did not take the nick"
    }

    method OnNick {channel asked command stanza} {
        set node [xsearch $stanza setnick -ns $::tacky::mix::NS_CORE -get node]
        set nick [expr {$node eq "" ? "" : [::tacky::mix::parse_setnick $node]}]
        if {$nick eq ""} { set nick $asked }
        if {[dict exists $Channels $channel] && [$self Put $channel [dict create nick $nick]]} {
            $self Changed
        }
        if {$command ne ""} { {*}$command $nick }
    }

    # -- messages: the channel's archive (XEP-0369 §6.2) ------------------

    method messages {args} {
        array set opts [Opts -max 50 {*}$args]
        set opts(-onerror) [tacky_onerror $client mix messages $opts(-command) $opts(-onerror)]
        set channel [ChannelArg messages $opts(-channel)]
        set max $opts(-max)
        if {![string is integer -strict $max] || $max < 1} { set max 50 }
        set max [expr {min($max, 250)}]
        set before [expr {[info exists opts(-before)] ? $opts(-before) : ""}]
        $client mam queryChat ${channel}?join -max $max -before $before \
            -command [mymethod OnMessages $channel $opts(-command) $opts(-onerror)]
    }

    method OnMessages {channel command onerror result} {
        if {[dict exists $result error] && [dict get $result error] ne ""} {
            set cond [dict getdef $result error_condition ""]
            $self Refuse $onerror "The channel's archive was not read ([expr {$cond eq "" ? [dict get $result error] : $cond}])"
            return
        }
        set chat ${channel}?join
        set message [list $client message]
        lassign [{*}$message IngestMamBatch $chat $result] parsed toStore
        set stamps {}
        if {[llength $toStore]} {
            set stored [{*}$message messagestore store $toStore]
            lappend stamps {*}[dict get $stored inserted]
            if {[llength [dict get $stored inserted]]} { catch {{*}$message EmitTail $chat} }
        }
        foreach r $parsed {
            if {[dict get $r verdict] eq "duplicate"} { lappend stamps [dict get $r stored_ts] }
        }
        set rows {}
        if {[llength $stamps]} {
            set rows [{*}$message messagestore get ids $chat [lsort -integer -unique $stamps]]
        }
        if {$command ne ""} { {*}$command $rows }
    }

    # -- what a channel sends us ------------------------------------------

    # The message chain (client.tcl MessageChain, before muc): 1 when the
    # stanza was the module's.
    method OnMessage {stanza} {
        set from [xsearch $stanza -get @from]
        if {$from eq "" || ![jid valid $from]} { return 0 }
        set bare [jid norm [jid bare $from]]
        set type [xsearch $stanza -get @type]
        set hasMix [expr {[llength [::tacky::mix::mix_namespaces $stanza]] > 0}]
        if {![$self IsChannel $bare]} {
            # A sender in a channel's shape that is no channel of ours.
            if {$type eq "groupchat" && $hasMix} {
                jlog debug "mix: a channel message from $from, no channel of ours, dropped"
                return 1
            }
            return 0
        }
        set event [xsearch $stanza event -ns $NS_EVENT -get node]
        if {$event ne "" && [jid resource $from] eq ""} {
            $self OnNodeEvent $bare $event
            return 1
        }
        switch -- $type {
            groupchat {
                set norm [$self Normalize $bare $stanza]
                if {$norm ne ""} {
                    lassign $norm node own ownId
                    $client message ingestLive ${bare}?join $node $own $ownId
                }
                return 1
            }
            error {
                # A send of ours the channel refused.
                set id [xsearch $stanza -get @id]
                if {$id ne ""} {
                    set err [stanza_error $stanza]
                    set cond [dict get $err condition]
                    if {$cond eq "unknown"} { set cond delivery }
                    catch {$client message MarkOutgoingFailed ${bare}?join $id $cond 1 [dict get $err text]}
                }
                return 1
            }
        }
        return 0
    }

    # A channel's message in the room shape message.tcl files (the
    # header): {NODE IS_OWN OWN_ID}, or "" for one that is no chat row (no
    # <mix/>, no one to name). $archived 1 for an archive's copy, whose
    # ownership message.tcl judges by the occupant id (ArchivedOwnIdOf).
    method Normalize {channel node {archived 0}} {
        $self Load
        set nss [::tacky::mix::mix_namespaces $node]
        if {[llength $nss] == 1} {
            # A channel stamps every message it relays: a lone namespace is
            # its own.
            set ns [lindex $nss 0]
            if {[dict exists $Channels $channel]} {
                if {[dict getdef [dict get $Channels $channel] stamp ""] ne $ns} {
                    $self Put $channel [list stamp $ns]
                }
            } elseif {[dict size $Stamp] < $MaxChannels} {
                dict set Stamp $channel $ns
            }
        }
        set stamp [dict getdef [dict getdef $Channels $channel {}] stamp \
            [dict getdef $Stamp $channel ""]]
        set sender [::tacky::mix::parse_mix_sender $node $stamp]
        if {$sender eq ""} { return "" }
        set from [xsearch $node -get @from]
        set pid [jid resource $from]
        set nick [string trim [dict get $sender nick]]
        if {$pid eq ""} {
            # A channel naming its sender by JID alone: its participant id
            # as the participants node gave it.
            set real [dict get $sender jid]
            dict for {id p} [dict getdef $Participants $channel {}] {
                if {$real ne "" && [jid matches-bare [dict get $p jid] $real]} { set pid $id; break }
            }
        }
        set name [expr {$nick ne "" ? $nick : $pid}]
        if {$name eq "" || [catch {jid norm $channel/$name} full] || ![jid valid $full]} {
            jlog debug "mix: a message of $channel names no sender, dropped"
            return ""
        }
        set id [xsearch $node -get @id]
        set mix [::tacky::mix::mix_of $node $stamp]
        set submission [xsearch $mix submission-id -get body]
        set kids {}
        foreach c [dict get $node children] {
            set tag [dict get $c tag]
            set ns [dict get $c ns]
            if {$tag eq "occupant-id" && $ns eq "urn:xmpp:occupant-id:0"} continue
            if {$tag eq "stanza-id" && $ns eq "urn:xmpp:sid:0"
                    && [jid matches-bare [xsearch $c -get @by] $channel]} continue
            if {$tag eq "retract" && $ns eq $::tacky::mix::NS_MISC} {
                set target [xsearch $c -get @id]
                if {$target ne ""} {
                    lappend kids [j retract -ns $NS_RETRACT -id $target]
                }
                continue
            }
            if {$tag eq "retracted" && $ns eq $::tacky::mix::NS_MISC} {
                # The archive's tombstone of a retracted message: the
                # retraction of that message, by its author.
                if {$id ne ""} { lappend kids [j retract -ns $NS_RETRACT -id $id] }
                set id ""
                continue
            }
            lappend kids $c
        }
        if {$pid ne ""} { lappend kids [j occupant-id -ns urn:xmpp:occupant-id:0 -id $pid] }
        if {$id ne ""} { lappend kids [j stanza-id -ns urn:xmpp:sid:0 -by $channel -id $id] }
        dict set node children $kids
        dict set node attrs from $full
        # Ours only from our own participant id, the channel's: a
        # <submission-id/> picks which pending send it confirms, never
        # whose message it is (another participant can write one).
        set mine [$self ParticipantIdOf $channel]
        set own 0
        set ownId ""
        if {$pid ne "" && $mine ne "" && $pid eq $mine} {
            set own 1
            if {!$archived && $submission ne ""} {
                set ownId $submission
            } else {
                set ownId [xsearch $node origin-id -ns urn:xmpp:sid:0 -get @id]
                if {$ownId eq ""} { set ownId $id }
            }
        }
        list $node $own $ownId
    }

    # message.tcl ParseResultNode: an archived message of a channel's
    # chat in the room shape, or "" to drop it.
    method NormalizeArchived {channel node} {
        set r [$self Normalize [jid norm $channel] $node 1]
        if {$r eq ""} { return "" }
        lindex $r 0
    }

    # A pubsub event of a channel's node: participants (XEP-0369 §7.2),
    # information, presence.
    method OnNodeEvent {channel event} {
        foreach items [xsearch $event items] {
            set node [xsearch $items -get @node]
            switch -- $node {
                urn:xmpp:mix:nodes:participants {
                    set parsed [::tacky::mix::parse_participants $items]
                    set list [dict getdef $Participants $channel {}]
                    # Changed in place: with Participants' reference
                    # still on it, each event copied the whole list.
                    # An error in between puts back the list as far as it
                    # got (each change whole), never the empty one.
                    if {[dict exists $Participants $channel]} { dict set Participants $channel {} }
                    try {
                        foreach p $parsed {
                            set id [dict get $p id]
                            if {$id eq ""} continue
                            if {[dict getdef $p retracted 0]} {
                                dict unset list $id
                            } elseif {[dict size $list] < $MaxParticipants || [dict exists $list $id]} {
                                dict set list $id [dict create jid [dict get $p jid] nick [dict get $p nick]]
                            }
                        }
                    } finally {
                        dict set Participants $channel $list
                    }
                    $client emit mix <ParticipantsChanged> -acc [$self Me] -channel $channel
                }
                urn:xmpp:mix:nodes:info {
                    set info [::tacky::mix::parse_info $items]
                    if {$info ne "" && [$self Put $channel $info]} { $self Changed }
                }
                urn:xmpp:mix:nodes:presence {
                    foreach p [::tacky::mix::parse_presence_items $items] {
                        $self NotePresence $channel $p
                    }
                }
            }
        }
    }

    # -- presence (XEP-0403) ----------------------------------------------

    # The presence chain (client.tcl, before muc): 1 when it was a
    # channel's relayed presence, or a channel's answer to ours.
    method OnPresence {stanza} {
        set from [xsearch $stanza -get @from]
        if {$from eq "" || ![jid valid $from]} { return 0 }
        set bare [jid norm [jid bare $from]]
        if {[$self IsChannel $bare]} {
            # The channel itself: an error to our presence, nothing more.
            return 1
        }
        set proxy [::tacky::mix::parse_proxy_jid $bare]
        if {$proxy eq ""} { return 0 }
        set channel [jid norm [dict get $proxy channel]]
        if {![$self IsChannel $channel]} { return 0 }
        set p [::tacky::mix::parse_presence $stanza]
        if {$p eq ""} { return 0 }
        dict set p resource [jid resource $from]
        $self NotePresence $channel $p
        return 1
    }

    method NotePresence {channel p} {
        if {[dict get $p participant] eq "" || [dict get $p channel] eq ""
                || [jid norm [dict get $p channel]] ne $channel} return
        set key [dict get $p participant]/[dict get $p resource]
        set avail [expr {[dict get $p type] eq "available"}]
        if {$avail && ![dict exists $Online $channel $key]
                && [dict size [dict getdef $Online $channel {}]] >= $MaxOnline} return
        # Changed in place: a local copy of the channel's presences with
        # Online's reference still on it copied them all for each one.
        if {$avail} {
            dict set Online $channel $key $p
        } elseif {[dict exists $Online $channel]} {
            dict unset Online $channel $key
        } else {
            dict set Online $channel {}
        }
        $client emit mix <PresenceChanged> -acc [$self Me] -channel $channel \
            -participant [dict get $p participant] -available $avail \
            -jid [dict get $p jid] -nick [dict get $p nick] -resource [dict get $p resource] \
            -show [dict get $p show] -status [dict get $p status]
    }

    # Our presence to a channel that shares it (its presence node among
    # our subscriptions): at the join, each sign-in, each change of ours.
    method SendPresence {channel} {
        if {[catch {$client presence ownStanza} p]} return
        dict set p attrs to $channel
        catch {$client write $p}
    }

    method OnOwnPresence {args} {
        if {[catch {$client conn state} st] || $st ne "connected"} return
        dict for {channel e} $Channels {
            if {$::tacky::mix::NODE_PRESENCE in [dict get $e nodes]} { $self SendPresence $channel }
        }
    }

    # -- nick registration, retraction, invitations (XEP-0407) -----------

    method register_nick {args} {
        array set opts [Opts {*}$args]
        set opts(-onerror) [tacky_onerror $client mix register_nick $opts(-command) $opts(-onerror)]
        set service [ServiceArg register_nick $opts(-service)]
        $self Ask set $service [::tacky::mix::register_nick $opts(-nick)] \
            [mymethod OnRegistered $opts(-nick) $opts(-command)] $opts(-onerror) \
            "The service did not register the nick"
    }

    method OnRegistered {asked command stanza} {
        set node [xsearch $stanza register -ns $::tacky::mix::NS_MISC -get node]
        set nick [expr {$node eq "" ? "" : [::tacky::mix::parse_register $node]}]
        if {$nick eq ""} { set nick $asked }
        if {$command ne ""} { {*}$command $nick }
    }

    # A retraction is a message to the channel (XEP-0407 §5); the channel's
    # copy of it turns the row into "Message retracted" (Normalize, as
    # XEP-0424's), the row and its history kept.
    method retract {args} {
        array set opts [Opts {*}$args]
        set opts(-onerror) [tacky_onerror $client mix retract $opts(-command) $opts(-onerror)]
        set channel [ChannelArg retract $opts(-channel)]
        if {$opts(-id) eq ""} { error "mix retract: -id names the message" }
        if {![$self IsChannel $channel]} { error "mix retract: not in $channel" }
        set rid [tacky::clock microseconds]
        $client write [j message -to $channel -type groupchat -id $rid {
            j #as-is [::tacky::mix::retract $opts(-id)]
            j store -ns urn:xmpp:hints
        }]
        if {$opts(-command) ne ""} { {*}$opts(-command) "" }
        return
    }

    # The channel is asked for an invitation, which goes to the invitee in
    # a message of ours in their chat (XEP-0407 §6).
    method invite {args} {
        array set opts [Opts {*}$args]
        set opts(-onerror) [tacky_onerror $client mix invite $opts(-command) $opts(-onerror)]
        set channel [ChannelArg invite $opts(-channel)]
        set invitee $opts(-invitee)
        if {![jid valid $invitee] || [jid username $invitee] eq ""} {
            error "mix invite: -invitee is a user's bare JID"
        }
        set invitee [jid norm [jid bare $invitee]]
        $self Ask get $channel [::tacky::mix::invite_request $invitee] \
            [mymethod OnInvitation $channel $invitee $opts(-command) $opts(-onerror)] \
            $opts(-onerror) "The channel gave no invitation"
    }

    method OnInvitation {channel invitee command onerror stanza} {
        set inv [::tacky::mix::parse_invitation [xsearch $stanza invite -ns $::tacky::mix::NS_MISC -get node]]
        if {$inv eq "" || [dict get $inv token] eq ""} {
            $self Refuse $onerror "The channel gave no invitation"
            return
        }
        if {[dict get $inv channel] eq ""} { dict set inv channel $channel }
        if {[dict get $inv inviter] eq ""} { dict set inv inviter [$self Me] }
        if {[dict get $inv invitee] eq ""} { dict set inv invitee $invitee }
        set node [::tacky::mix::invitation $inv $::tacky::mix::NS_MISC]
        if {[catch {
            $client message send -chat $invitee -body "xmpp:$channel?join" \
                -content [dict create nodes [list $node]]
        } err]} {
            $self Refuse $onerror $err
            return
        }
        if {$command ne ""} { {*}$command "" }
    }

    # message.tcl OnMessage, on every message it files from someone else
    # (a decrypted one too): an <invitation/> is told (<Invited>), the
    # message is a row of the inviter's chat as any other.
    method Invitation {stanza} {
        set node [xsearch $stanza invitation -ns $::tacky::mix::NS_MISC -get node]
        if {$node eq ""} return
        set inv [::tacky::mix::parse_invitation $node]
        set channel [dict get $inv channel]
        if {[dict get $inv token] eq "" || ![jid valid $channel] || [jid username $channel] eq ""
                || [jid resource $channel] ne ""} {
            jlog debug "mix: an invitation naming no channel dropped"
            return
        }
        set from [xsearch $stanza -get @from]
        set inviter [expr {[jid valid $from] ? [jid norm [jid bare $from]] : ""}]
        if {$inviter eq "" || $inviter eq [$self Me]} return
        set text [xsearch $stanza body -get body]
        set token [dict get $inv token]
        $client emit mix <Invited> -acc [$self Me] -channel [jid norm $channel] \
            -inviter $inviter -token $token -text $text
    }

    # -- administration (XEP-0406) ----------------------------------------

    method config {args} {
        array set opts [Opts {*}$args]
        set opts(-onerror) [tacky_onerror $client mix config $opts(-command) $opts(-onerror)]
        set channel [ChannelArg config $opts(-channel)]
        $self Items $channel $::tacky::mix::NODE_CONFIG [mymethod OnConfig $opts(-command) $opts(-onerror)] \
            $opts(-onerror) "The channel gave no configuration"
    }

    method OnConfig {command onerror items} {
        set form [::tacky::mix::parse_config $items]
        if {$form eq ""} {
            $self Refuse $onerror "The channel gave no configuration"
            return
        }
        if {$command ne ""} { {*}$command $form }
    }

    method set_config {args} {
        array set opts [Opts {*}$args]
        set opts(-onerror) [tacky_onerror $client mix set_config $opts(-command) $opts(-onerror)]
        set channel [ChannelArg set_config $opts(-channel)]
        set form $opts(-form)
        if {[catch {dict size $form}]} { error "mix set_config: -form is a data form" }
        dict set form type submit
        set x [::tacky::forms::serialize $form]
        $self Ask set $channel [j pubsub -ns $NS_PUBSUB {
            j publish -node $::tacky::mix::NODE_CONFIG {
                j item { j #as-is $x }
            }
        }] [mymethod Done $opts(-command)] $opts(-onerror) "The channel kept its configuration"
    }

    proc ListNode {verb list} {
        switch -- $list {
            allowed { return $::tacky::mix::NODE_ALLOWED }
            banned { return $::tacky::mix::NODE_BANNED }
        }
        error "mix $verb: -list is allowed or banned"
    }

    method access {args} {
        array set opts [Opts {*}$args]
        set opts(-onerror) [tacky_onerror $client mix access $opts(-command) $opts(-onerror)]
        set channel [ChannelArg access $opts(-channel)]
        set node [ListNode access $opts(-list)]
        $self Items $channel $node [mymethod OnAccess $opts(-command)] $opts(-onerror) \
            "The channel gave no $opts(-list) list"
    }

    method OnAccess {command items} {
        if {$command ne ""} { {*}$command [::tacky::mix::parse_jid_list $items] }
    }

    method set_access {args} {
        array set opts [Opts -add 1 {*}$args]
        set opts(-onerror) [tacky_onerror $client mix set_access $opts(-command) $opts(-onerror)]
        set channel [ChannelArg set_access $opts(-channel)]
        set node [ListNode set_access $opts(-list)]
        set who $opts(-jid)
        if {![jid valid $who] || [jid resource $who] ne ""} {
            error "mix set_access: -jid is a bare JID or a domain"
        }
        set who [jid norm $who]
        set payload [expr {[string is true -strict $opts(-add)]
            ? [::tacky::mix::access_add $node $who] : [::tacky::mix::access_remove $node $who]}]
        $self Ask set $channel $payload [mymethod Done $opts(-command)] $opts(-onerror) \
            "The channel did not change its $opts(-list) list"
    }
}
