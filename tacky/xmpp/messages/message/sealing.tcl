if 0 {
    tacky_message_sealing - which encryption a message of ours goes under, and
    who makes it: the message module's part `sealing`.

    It answers questions, by the chat as it is now: the user's switch, what
    the room or the contact says, a channel that takes nothing in the clear.
    A row keeps the stamp it was written under, and never leaves for less
    than that by itself; what may take it down is in one place each: the
    user (`byUser`), a room that turned out open (lobby.tcl), a contact shown
    to have no OMEMO (`rowMode`).

    The face:
      mode CHAT TYPE            what a new message goes under: omemo, openpgp, ""
      asksFirst CHAT            its first line waits for one more look at the
                                contact's OMEMO device lists: 1 meanwhile
      uploadMode CHAT TYPE      mode, for a file that is not up yet
      openpgpChosen CHAT        the user set the chat to OpenPGP
      notOpenpgp CHAT ENC       ENC may not go there for that
      mustEncrypt CHAT          nothing goes there in the clear
      saidOrdinary CHAT         the room said it is none of ours, for when nobody
                                can be asked
      encryptsNow CHAT OID      a line written in the clear goes under OMEMO now
      byUser OID ON             the user sent the row again without encryption
      raise CHAT OID TS ENC STATUS   what is left of a row goes under this; one
                                in the clear is stamped omemo where the chat is
                                encrypted since
      rowMode CHAT OID ROW ENC  what a waiting row goes under as its turn comes:
                                {ENC STAMP FAILED WORDS}
      stamp CHAT TS ENC STATUS ..  a row goes under ENC from now on; -down WHY
                                where that is the clear
      clearInto CHAT STANZA ?OID?  the last gate: words in the clear for a
                                chat that takes none
      refuses STANZA            the same at the stream, for OpenPGP
      sealerOf CHAT             omemo or ox
      can CHAT                  whether anything seals there
      sealer CHAT               it as a command prefix, for other modules
      openpgpOff WHAT ..        what `sealer` is while OpenPGP is off: it says yes to
                                being asked, and fails what is to be sealed
      as ENC METHOD CHAT ..     METHOD of the sealer of ENC
      beside ENC NODES ?FALLBACK?  the body and the marker beside ciphertexts
      marker ENCNODE            one ciphertext's XEP-0380 marker
      fallback ENCNODE          the body beside it
      upload ENC ?CHAT?         whether a file goes up encrypted
      uploadHide ENC ?CHAT?     how much of its name the slot hides
      uploadHideNow CHAT        the same by the chat's mode now
      uploadPeer CHAT ENC       the chat, where its gateway takes the file

    Asked of the module: writers (whose chat it is), lobby (a room that has
    not said), strangers knowsRoom, DeriveAddressing, PlainByDefault; of
    omemo IsEnabled, ExplicitChoice, PeerSupport and EnvelopeAlone.
}

tacky::type tacky_message_sealing {
    option -client -readonly yes
    option -message -readonly yes
    option -store -readonly yes

    variable client
    variable message
    variable store

    # own id -> 1: the rows the user sent again without encryption
    # (`resend -plaintext 1`).
    variable PlainByUser {}

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    # Intended encryption for a fresh outbound message to $chatJid:
    # 'openpgp' in a 1:1 chat the user set to it (OpenpgpChosen, openpgp.tcl),
    # 'omemo' when it's a 1:1 chat with OMEMO enabled for that peer, or a
    # room's groupchat with OMEMO on for the room (omemo.tcl: a
    # members-only, non-anonymous room, on unless switched off), else ''
    # (plaintext). The omemo module owns the per-chat toggle.
    # The chat with oneself (Saved messages) is no
    # exception: the omemo module seals every message for the sending
    # device too (its session with itself), so a device with no other
    # still encrypts a note to itself, and a send that cannot be sealed
    # fails -- never goes in clear on a guess: an error and a retry.
    #
    # A MUX room's own address whose mode is not known yet (lobby pending)
    # answers omemo: what is written then waits, and is judged again when
    # the room has said (lobby note, lobby rejudge).
    method mode {chatJid msgType} {
        if {$msgType eq "chat" && [$self openpgpChosen $chatJid]} { return openpgp }
        if {$msgType in {chat groupchat} && [$client omemo IsEnabled $chatJid]} {
            if {$msgType eq "groupchat"} { $message lobby note $chatJid }
            return omemo
        }
        return ""
    }

    # A one-to-one chat's first line of ours would go in the clear only since
    # the contact's device lists were read and name none: they are read once
    # more, and 1 while that is so (omemo AskBeforeClear). Asked before `mode`
    # by what makes a message, which then waits as for lists never read; and
    # of a waiting row whose lists have come (RetrySend). An error is no
    # reason to hold a line.
    method asksFirst {chatJid} {
        if {[IsRoomChatJid $chatJid] || [$self openpgpChosen $chatJid]
                || [catch {$client omemo AskBeforeClear $chatJid} asks]} { return 0 }
        return $asks
    }

    # The mode of a file still to go up. While the contact is asked about once
    # more that is not known: the row is stamped by what the chat is without
    # an answer, its upload waits for it (lobby away), and one that finds the
    # contact with OMEMO makes it an encrypted one (`raise`). An encrypted
    # file could not go in the clear after all: its url carries the key.
    method uploadMode {chatJid msgType} {
        if {![IsRoomChatJid $chatJid] && ![catch {$client omemo AskingFirst $chatJid} asks] && $asks
                && ![$self openpgpChosen $chatJid]} { return "" }
        $self mode $chatJid $msgType
    }

    # Whether the user set the 1:1 chat to OpenPGP (`ox set_enabled`, the
    # setting openpgp.chat.<bare JID>). Read here, not asked of the ox module:
    # while OpenPGP is off for the account, or left out of the build, what is
    # written there fails `encrypt` rather than go under anything else, until
    # the user chooses again. A contact's full JID follows the contact's
    # choice; a room's occupant, or a secret chat keyed by a full JID, has
    # none.
    method openpgpChosen {chatJid} {
        if {[IsRoomChatJid $chatJid] || [catch {jid norm [jid bare $chatJid]} bare]} { return 0 }
        if {[catch {$client setting get -key openpgp.chat.$bare} v] || $v ne "1"} { return 0 }
        if {[string first / $chatJid] < 0} { return 1 }
        expr {![$message strangers knowsRoom $bare] && [$message writers private $chatJid] eq ""}
    }

    # Whether something under $enc may not go to $chatJid because the chat
    # is set to OpenPGP: whatever is not OpenPGP's.
    method notOpenpgp {chatJid enc} {
        expr {$enc ne "openpgp" && [$self openpgpChosen $chatJid]}
    }

    # Whether nothing goes to the chat in the clear: a MUX channel (mux
    # MustEncrypt), its lobby and a clear channel not. No occupant's
    # private chat is one.
    method mustEncrypt {chatJid} {
        if {[string first / $chatJid] >= 0} { return 0 }
        # An answer that fails is no permission: a room's chat then takes
        # nothing in the clear, unless the room itself said it is an ordinary
        # one; a contact's goes as it would.
        if {[catch {$client ask of mustSeal $chatJid} must]} {
            jlog error "message: whether $chatJid takes a line in the clear is not known ($must)"
            return [expr {[IsRoomChatJid $chatJid] && ![$self saidOrdinary $chatJid]}]
        }
        return $must
    }

    # Whether the room said on this connection that it is an ordinary one, on
    # whose lines nobody but its own rules has a say (muc SaidOrdinary): asked
    # only where the question who has one has failed.
    method saidOrdinary {chatJid} {
        expr {![catch {$client muc SaidOrdinary [RoomOfChat $chatJid]} said] && $said}
    }

    # Whether the chat's lines go under OMEMO by what the chat is now,
    # whatever a row's stamp says (since 1.5.0-rc1): a pending row is
    # judged when it leaves, never by what was believed when it was
    # written. A row an older version left in the clear, one written
    # before the room said it is private or before OMEMO was switched on
    # there, is encrypted then (RetrySend; a stanza built before, made
    # again: WriteOrFail). Not one the user sent again without encryption
    # (`resend -plaintext 1`, PlainByUser). The other way is not taken
    # here: a row written as encrypted never leaves in the clear because
    # the room says otherwise now (omemo HeldEncrypted, lobby rejudge's
    # marks alone). An error asking is no permission.
    #
    # Since 1.5-rc3 a one-to-one chat's lines too: once a chat is encrypted
    # nothing of it leaves in the clear, whatever stamp the row has.
    method encryptsNow {chatJid oid} {
        if {[dict exists $PlainByUser $oid]} { return 0 }
        if {[IsRoomChatJid $chatJid]} { return [expr {[catch {$client omemo IsEnabled $chatJid} on] || $on}] }
        # Under OMEMO as soon as the chat is, for one that goes no other way.
        if {[$message sealedonly held $oid]} {
            return [expr {[catch {$self mode $chatJid [lindex [$message DeriveAddressing $chatJid] 0]} m] || $m eq "omemo"}]
        }
        # By the user's switch, or for a contact who has shown OMEMO; the
        # default for one not known yet makes no old line an encrypted one.
        expr {[catch {
            expr {[$self mode $chatJid [lindex [$message DeriveAddressing $chatJid] 0]] eq "omemo"
                && ([$client omemo ExplicitChoice $chatJid] eq "1" || [$client omemo PeerSupport $chatJid] eq "yes")
                && ![$message PlainByDefault $chatJid]}
        } sealed] || $sealed}
    }

    method byUser {oid on} {
        if {$on} { dict set PlainByUser $oid 1 } else { dict unset PlainByUser $oid }
    }

    # The mode what is left of the row OID goes under, written under
    # ENCMODE: `omemo`, and the row stamped and told so, where it was in the
    # clear and the chat is encrypted since.
    method raise {chatJid oid ts encMode status} {
        if {$encMode ne "" || ![$self encryptsNow $chatJid $oid]} { return $encMode }
        $self stamp $chatJid $ts omemo $status
        return omemo
    }

    # What the waiting row ROW ("" for one that is not stored) goes under as its
    # turn comes, ASKED what its caller has it under: {ENC STAMP FAILED WORDS}.
    # STAMP is not empty where the row's own stamp changes with it: the options
    # of `stamp`. FAILED 1: it may not go, WORDS why, if there are any to say.
    # It changes nothing itself. The table of it is test_row_mode.tcl.
    #
    # A row goes by its stamp, and by what the chat is now where that is more:
    #  - Written in the clear, for a MUX channel before it was known as an
    #    encrypted one, or for a chat where OMEMO is on by now (encryptsNow):
    #    under OMEMO. The other way (written as encrypted, the channel in the
    #    clear) it fails `encrypt` as it is built: the user may send it again.
    #  - Its file went up in the clear then: its link is not sent into a chat
    #    that encrypts, the row fails with a word and the user sends the file
    #    again. Not in the channel: the file is up already, and failing its line
    #    there brings nothing back.
    #  - Written before the user set the chat to OpenPGP: under that.
    #  - MLS, a row of a 1.3 beta that never left: not in this build, and what
    #    the user sent sealed never goes in the clear on its own; it fails (the
    #    user may send it again).
    #  - The one exception to "never downgrade": a row stamped `omemo` by the
    #    default alone, held while the peer's device lists were still to come,
    #    whose peer has since shown it has no OMEMO at all (omemo
    #    DefaultPlaintext: no choice of the user's for the chat, every list known
    #    and empty, no device ever on record). Such a chat is in the clear by
    #    default (omemo IsEnabled), and the message goes as the chat does instead
    #    of failing for good; the stamp moves with it, so the row is not drawn as
    #    encrypted. A chat the user switched on keeps failing closed. Never a row
    #    that carries an OMEMO file's aesgcm:// url (its own upload, or a
    #    forwarded share): in the clear that url and its key would reach both
    #    servers, and the forward's plain path (re-upload, ForwardPlainBody) ran
    #    only at the first send; the row fails instead.
    method rowMode {chatJid oid row asked} {
        set own [if {$row ne ""} {dict get $row encryption}]
        set enc [expr {"omemo" in [list $own $asked] ? "omemo" : "openpgp" in [list $own $asked] ? "openpgp" : ""}]
        set stamp ""
        set channel 0
        if {$enc eq "" && ([set channel [$self mustEncrypt $chatJid]] || [$self encryptsNow $chatJid $oid])} {
            if {[$message writers routed $chatJid]} {
                return [list "" "" 1 "the channel is encrypted with Megolm"]
            }
            if {!$channel && $row ne "" && [RowCarriesClearFile $row]} {
                return [list "" "" 1 \
                    "the chat is encrypted now, and the file was uploaded without encryption: send it again"]
            }
            set enc omemo
            set stamp {-down ""}
        }
        if {$own eq "mls"} { return [list $enc $stamp 1 ""] }
        if {[$self notOpenpgp $chatJid $enc]} {
            if {$enc eq "" && $row ne "" && [RowCarriesClearFile $row]} {
                return [list "" "" 1 \
                    "this chat is set to OpenPGP now, and the file was uploaded without encryption: send it again"]
            }
            set enc openpgp
            set stamp {-down ""}
        }
        if {$enc eq "omemo" && $row ne "" && ![catch {$client omemo DefaultPlaintext $chatJid} plain] && $plain} {
            if {[RowCarriesAesgcm $row]} { return [list $enc $stamp 1 ""] }
            return [list "" {-down noomemo} 0 ""]
        }
        list $enc $stamp 0 ""
    }

    # The row of ours at TS goes under ENC from here on, and its host is told
    # so with STATUS ("" for a caller that tells it itself): the one place
    # where the stamp of a row of ours changes, but for a correction's
    # (changes.tcl). Down to the clear only for a reason that is named:
    #   user      `resend -plaintext 1`
    #   openroom  the room said it is open, and the wait for its word alone
    #             had stamped the row (lobby.tcl)
    #   noomemo   the contact was shown to have none, in a chat that nobody
    #             switched on
    method stamp {chatJid ts enc status args} {
        array set opts {-down "" -fail_reason ""}
        array set opts $args
        if {($enc eq "") != ($opts(-down) in {user openroom noomemo})} {
            error "a row's stamp falls to the clear for a named reason alone: \"$opts(-down)\""
        }
        $store setEncryption $chatJid $ts $enc
        if {$status eq ""} return
        $client emit message <Status> -jid $chatJid -timestamp $ts \
            -server_status $status -fail_reason $opts(-fail_reason) -encryption $enc
    }

    # Whether STANZA is a line with its words in the clear for a chat that
    # takes none (MustEncrypt).
    # Since 1.5.0-rc1 also one with no body that carries anything a
    # channel refuses in the clear (ClearContent): an album's announcement,
    # a share, a place.
    #
    # And one for a chat where OMEMO is on now (EncryptsNow; $oid the
    # row's own id): built in the clear before the room was known for what
    # it is, it is made again by what the room is when it leaves.
    method clearInto {chatJid stanza {oid ""}} {
        if {![$self mustEncrypt $chatJid] && ($oid eq "" || ![$self encryptsNow $chatJid $oid])} { return 0 }
        ClearContent $stanza
    }

    # Whether STANZA, a <message/> of ours, may not be written: it says
    # something (ClearContent) to a contact whose chat is set to OpenPGP and
    # is under no encryption. The last gate (client.tcl write), whatever
    # path built it. A secret chat's own form (OTR) is no chat's, and an
    # encrypted Matrix chat's or a carrier's messages are theirs.
    method refuses {stanza} {
        if {[xsearch $stanza -get @type] in {error groupchat}} { return 0 }
        set to [dict getdef [dict get $stanza attrs] to ""]
        if {$to eq "" || ![$self openpgpChosen $to]
                || [$message writers routed [jid bare $to]] || [$message writers carried [jid bare $to]]} { return 0 }
        foreach n [dict get $stanza children] {
            # What starts or ends an OTR session is no envelope yet.
            if {[dict get $n tag] eq "body" && [string match {\?OTR*} [dict getdef $n body ""]]} { return 0 }
        }
        ClearContent $stanza
    }

    # The module that seals $chatJid's messages: ox for a chat under OpenPGP,
    # else omemo. Both answer encrypt_message, encrypt_bodiless,
    # last_left_out, EnvelopeAlone, CarriesContent, DefaultPlaintext and onV2.
    method sealerOf {chatJid} { expr {[$self openpgpChosen $chatJid] ? "ox" : "omemo"} }

    # Whether something here seals the chat's messages, or would and is off:
    # without OMEMO in this client, a chat set to OpenPGP is still sealed.
    method can {chatJid} { expr {[$client has omemo] || [$self openpgpChosen $chatJid]} }

    # sealerOf as a command prefix, for the modules that seal messages of
    # their own to a chat (chats, ephemeral, groupcall, meetings, webxdc):
    # IsEnabled, DefaultPlaintext, encrypt_bodiless, last_bodiless_legacy,
    # encrypt_envelope and envelope_check follow it. A chat set to OpenPGP
    # while that is off is encrypted and reaches nobody (OpenpgpOff).
    method sealer {chatJid} {
        if {![$self openpgpChosen $chatJid]} { return [list $client omemo] }
        set sealer [$client ask of sealer openpgp]
        if {$sealer ne ""} { return $sealer }
        list $client message OpenpgpOff
    }

    method openpgpOff {what args} {
        set why "this chat is set to OpenPGP, which is off: turn it on, or choose another encryption"
        switch -- $what {
            IsEnabled { return 1 }
            DefaultPlaintext { return 0 }
            envelope_check { return [list {TACKY_OMEMO_TERMINAL OPENPGP_OFF} $why] }
        }
        return -code error -errorcode {TACKY_OMEMO_TERMINAL OPENPGP_OFF} $why
    }

    # METHOD of the module that seals $encMode for $chatJid (encrypt_message,
    # encrypt_bodiless). OpenPGP off is an end for the message, said so.
    method as {encMode method chatJid args} {
        if {$encMode ne "openpgp"} { return [$client omemo $method $chatJid {*}$args] }
        set sealer [$client ask of sealer openpgp]
        if {$sealer eq ""} { return [$self openpgpOff $method] }
        {*}$sealer $method $chatJid {*}$args
    }

    # What stands beside the ciphertexts NODES of a message under ENC, for
    # whoever cannot open them: a body, FALLBACK instead of the usual one, and
    # the marker.
    method beside {enc nodes {fallback ""}} {
        set openpgp [expr {$enc eq "openpgp"}]
        # XEP-0384's fallback: a client that cannot read
        # OMEMO shows this text rather than nothing, and a server
        # or push service that only counts messages with a body
        # sees one. Our own reader never shows it: the decrypted
        # text replaces it, or a placeholder does when the payload
        # does not open (omemo.tcl SynthesisePlain). A message with
        # no payload -- a heal, a heartbeat, a key transport -- is
        # omemo.tcl's and has none.
        if {$fallback eq "" || $openpgp} {
            set fallback [if {$openpgp} {string cat $::tacky::xmpp::client::ox::FALLBACK_BODY} else {
                string cat $::xmpp::client::omemo::FALLBACK_BODY}]
        }
        # XEP-0380: the marker naming the method, OMEMO 2's whenever
        # the :2 element is there, else 0.3's. Our own reader goes
        # by the <encrypted/> and never reads the marker beside it
        # (omemo.tcl ForeignEncryption). No name: both namespaces
        # are XEP-0380's own, for which it says none is sent.
        set ns [if {$openpgp} {string cat $::tacky::xmpp::client::ox::NS} else {
            ::xmpp::client::omemo::ns [expr {
                "v2" in [lmap n $nodes {::xmpp::client::omemo::profileOf $n}] ? "v2" : "legacy"}]}]
        list [j body -body $fallback] [j encryption -ns urn:xmpp:eme:0 -namespace $ns]
    }

    # The XEP-0380 marker of $enc, one ciphertext Sealer's made.
    method marker {enc} { j encryption -ns urn:xmpp:eme:0 -namespace [SealedNs $enc] }

    # The body beside $enc, for a reader without its encryption.
    method fallback {enc} {
        expr {[dict get $enc tag] eq "openpgp" ? $::tacky::xmpp::client::ox::FALLBACK_BODY
            : $::xmpp::client::omemo::FALLBACK_BODY}
    }

    # Whether a file sent in a chat of $encMode goes up encrypted: as its
    # message is, under OMEMO or OpenPGP alone. A chat whose message goes in the clear
    # uploads in the clear (since 1.4.0; from 1.2.9 the installation
    # setting file_never_plain encrypted it there too, its aesgcm:// key
    # in the clear beside the link: it kept nothing from whoever reads
    # the message, the server's archive included, and other clients
    # showed a link they could not open).
    method upload {encMode {chatJid ""}} {
        Encrypts $encMode
    }

    # How much of an encrypted file's name and type its upload slot hides
    # (`file upload -hide`, upload_hidden_slot; since 1.3.0): `1` all of
    # it -- a random name with no
    # extension and application/octet-stream -- for a message of
    # OMEMO 2 alone (omemo EnvelopeAlone), whose envelope carries the name
    # and type; `name` the name alone, the random name keeping the file's
    # extension and the slot its type, for an OMEMO message any device gets
    # under 0.3 (or whose lists are not all known yet): 0.3 seals the body
    # alone, and Conversations and Gajim tell a picture only by the url's
    # extension and the type the server serves; `0` nothing, for a file
    # encrypted in a chat with neither (a host's aesgcm:// url), whose
    # message goes in the clear with the url as the file's only name.
    method uploadHide {encMode {chatJid ""}} {
        if {$encMode eq "openpgp"} { return 1 }
        if {$encMode ne "omemo"} { return 0 }
        if {$chatJid ne "" && ![catch {$client omemo EnvelopeAlone $chatJid} alone] && $alone} {
            return 1
        }
        return name
    }

    # UploadHide for a file sent to $chatJid by the chat's mode now (a
    # forward's, a sticker's fallback).
    method uploadHideNow {chatJid} {
        lassign [$message DeriveAddressing $chatJid] msgType
        $self uploadHide [$self mode $chatJid $msgType] $chatJid
    }

    # The chat `file upload -peer` is told, for a file that goes to the
    # chat's gateway's own upload service when it has one (since 1.2.11):
    # a chat with no encryption of its own. That upload is in the clear
    # -- the gateway is the recipient's
    # side, and nothing of the file lands on our server; an OMEMO chat's
    # file goes encrypted to our own service
    # as ever, since the gateway could not read the message that carries
    # its key.
    method uploadPeer {chatJid encMode} {
        if {$encMode eq ""} {string cat $chatJid}
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_sealing { namespace path [list ::tacky_message {*}[namespace path]] }
