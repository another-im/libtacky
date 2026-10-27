if 0 {
    tacky_mix - the MIX family (Mediated Information eXchange), a skeleton
    since 1.1.6; nothing is implemented.

    Specifications, as fetched from xmpp.org on 2026-10-27:
        XEP-0369 MIX-CORE           0.14.6 (2020-12-01, Experimental)
        XEP-0403 MIX-PRESENCE       0.3.2  (2020-12-01, Deferred)
        XEP-0404 MIX-ANON           0.3.1  (2020-12-01, Deferred)
        XEP-0405 MIX-PAM            0.5.3  (2022-07-15, Experimental)
        XEP-0406 MIX-ADMIN          0.3.1  (2022-03-22, Deferred)
        XEP-0407 MIX-MISC           0.1.2  (2020-11-03, Deferred)
        XEP-0408 MIX-MUC interop    0.2.0  (2021-03-09, Deferred)

    What exists: the wire shapes, one file per XEP under mix/ (namespace
    ::tacky::mix: the namespaces, builders answering node dicts and
    parsers answering plain dicts, each file's header listing them), this
    module's methods on the wire, and the hooks below as empty procs.

    What it will do: a channel is joined and left through the account's own
    server (XEP-0405 client-join and client-leave to our bare JID), which
    keeps it in the roster (a roster get with <annotate/> marks it with our
    participant id); its participants, information and presence are pubsub
    nodes of the channel (XEP-0369, XEP-0403), its history the channel's
    MAM archive, its messages <message type='groupchat'/> carrying the
    sender's <mix/>. Rooms of a service that mirrors MUC (XEP-0408) stay
    MUC rooms.

    Tacky API (every method answers the error
    "not implemented: mix <method> (XEP-NNNN; reserved in the API at 1.1.6)"
    through -onerror, or <MethodError> without one):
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
        tacky mix set_nick -acc $acc -channel $c -nick $n
        tacky mix register_nick -acc $acc -service $s -nick $n
        tacky mix config -acc $acc -channel $c            -> DataForm
        tacky mix set_config -acc $acc -channel $c -form $f
        tacky mix access -acc $acc -channel $c -list allowed|banned -> list of JIDs
        tacky mix set_access -acc $acc -channel $c -list allowed|banned -jid $j -add 0|1
        tacky mix invite -acc $acc -channel $c -invitee $jid
        tacky mix retract -acc $acc -channel $c -id $id

    Events (reserved; never emitted yet):
        tacky listen mix <Changed>               ;# -acc
        tacky listen mix <ParticipantsChanged>   ;# -acc -channel
        tacky listen mix <PresenceChanged>       ;# -acc -channel -participant ...
        tacky listen mix <Invited>               ;# -acc -inviter -channel -token ...

    The skeleton sends nothing, stores nothing, emits nothing and
    advertises no disco feature (no urn:xmpp:mix:core:1, no
    urn:xmpp:mix:pam:2): a client of 1.1.6 is a client of 1.1.5 on the
    wire. Its hooks are registered nowhere.
}

source [file join [file dirname [info script]] mix core.tcl]
source [file join [file dirname [info script]] mix presence.tcl]
source [file join [file dirname [info script]] mix pam.tcl]
source [file join [file dirname [info script]] mix admin.tcl]
source [file join [file dirname [info script]] mix misc.tcl]
source [file join [file dirname [info script]] mix muc.tcl]
source [file join [file dirname [info script]] mix anon.tcl]

snit::type tacky_mix {
    option -client -readonly yes

    constructor args {
        $self configurelist $args
    }

    # The reserved error, naming the XEP the call will follow.
    proc Reserved {method ref} {
        tacky_not_implemented "mix $method" $ref 1.1.6
    }

    tackymethod list {args}          { Reserved list XEP-0405 }
    tackymethod join {args}          { Reserved join XEP-0405 }
    tackymethod leave {args}         { Reserved leave XEP-0405 }
    tackymethod create {args}        { Reserved create XEP-0369 }
    # `mix destroy` and `mix info` on the wire: snit keeps `destroy` and
    # `info` for every instance, so tacky_client delegates them here, as it
    # does `disco info`.
    tackymethod destroy_channel {args} { Reserved destroy XEP-0369 }
    tackymethod describe {args}      { Reserved info XEP-0369 }
    tackymethod participants {args}  { Reserved participants XEP-0369 }
    tackymethod messages {args}      { Reserved messages XEP-0369 }
    tackymethod set_nick {args}      { Reserved set_nick XEP-0369 }
    tackymethod register_nick {args} { Reserved register_nick XEP-0407 }
    tackymethod config {args}        { Reserved config XEP-0406 }
    tackymethod set_config {args}    { Reserved set_config XEP-0406 }
    tackymethod access {args}        { Reserved access XEP-0406 }
    tackymethod set_access {args}    { Reserved set_access XEP-0406 }
    tackymethod invite {args}        { Reserved invite XEP-0407 }
    tackymethod retract {args}       { Reserved retract XEP-0407 }

    # The hooks the protocol will hang on, empty and registered nowhere: no
    # bus handler, no pubsub node, no disco feature.

    # A message from a channel (type groupchat, a <mix/> of urn:xmpp:mix:
    # core:1; ::tacky::mix::parse_mix_sender), or one carrying a XEP-0407
    # <invitation/> or <retract/>. Will check the channel is one the
    # account's roster marks, store the row and emit message's events.
    method OnMessage {node} {
        return
    }

    # A presence from a participant's proxy JID with a <mix/> of urn:xmpp:
    # mix:presence:0 (::tacky::mix::parse_presence). Will keep the
    # channel's online participants and emit <PresenceChanged>.
    method OnPresence {node} {
        return
    }

    # A pubsub event of a channel's node (participants, info, presence,
    # config, allowed, banned). Will refresh the store and emit
    # <ParticipantsChanged> or <Changed>.
    method OnNodeEvent {channel node items} {
        return
    }

    # A roster item, as the roster module reads it (::tacky::mix::
    # roster_channel). Will remember which roster entries are channels and
    # our participant id in each. The roster get carries no <annotate/>
    # until the module is written, so nothing reaches here yet.
    method OnRosterItem {item} {
        return
    }

    # The module's rows in the account's store (module_state of module
    # `mix`): the channels, their participants and our subscriptions. Will
    # load at <Ready> and save in the commit that stores what changed them.
    method Load {} {
        return
    }

    method Save {} {
        return
    }
}
