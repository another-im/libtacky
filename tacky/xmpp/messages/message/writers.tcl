if 0 {
    tacky_message_writers - who writes a chat's messages: the message
    module's part `writers`.

    Nearly every chat is written by the message module itself. Three kinds
    are not, and nothing of ours goes there past their module:
      private   a secret chat beside the contact's own (`private`);
      written   a chat whose lines leave as another module's own events
                (`of`; client/ask.tcl `writes`);
      carried   a chat a module carries its own way (`carrier`): below.

    The face:
      private CHAT        the module of a secret chat, "" for none
      isPrivate CHAT      whether it is one
      of CHAT             the module whose events the chat's lines are, or ""
      routed CHAT         whether there is one
      carrier CHAT        the module that carries it, or ""; an error,
                          {MESSAGE CARRIER_OFF MODULE}, while that is off or
                          not ready: nothing is written then
      closed CHAT         why nothing in the clear goes there though no
                          module of a carried chat has it, "" when it may:
                          the chat is encrypted with Megolm, on here or not
      asks CHAT           whether its network is still to say if the chat is
                          encrypted: what goes in the clear waits (message
                          SealSaid)
      other CHAT          `of`, else `carrier`: who gets a line written there
      by CHAT VERB        the same for a file, a secret chat's module too
      carried CHAT        whether the chat is one's, or was: never an error
      carriers            the modules that carry chats
      mark CHAT MODULE    it seals the chat: kept in the store
      marked CHAT         the module that did, ""
      refuse CHAT WHAT    the error of the chat's module for WHAT, if it has
                          one of the three; else nothing

    Secret chats (OTR v3, otr.tcl).
    A secret chat's JID is the peer's full JID, and every write to one is
    otr.tcl's: `send`, `edit` and `retract` go through its session, a
    retry too (RetrySend), and what OTR cannot carry -- a file, an album,
    a reaction, a forward in or out -- is refused with {OTR REFUSED
    secret}, never sent in clear. No marker, MDS read point or chat state
    goes out for one (the read point stays on this device), and an OTR
    body in the archive is a secret chat's, never stored here (Classify).

    An MTProto secret chat (mtproto.tcl) is a private chat
    too, keyed <peer>+e2e-<id>@D: `send`, a retry, `send_file` (its own
    encrypted files), `retract`, `mark_displayed` (the read to the peer,
    the self-destruct timers) and `chat_state` (typing) go to it, and
    `edit`, reactions, forwards and albums are refused {MTPROTO REFUSED
    <what>}. `private` names the module, `client privateChat`'s answer.

    Carriers. A module may carry some chats its own way: another message format,
    with its own encryption, over the same stream. It is no secret chat (a
    second one beside the contact's) but the chat itself, and message.tcl
    knows it only by what it answers here. The module enrols for the
    questions `carries`, `opens` and `admits` (client/ask.tcl; its
    Routes, Sealed and Admit below) in its constructor and leaves in its
    destructor; `client MODULE METHOD` then gets, of a chat it carries:

      Routes CHAT              1 when what is written there goes through it
      Send / SendFile / Edit / Retract ARGS   as the API's verbs have them
      React CHAT TS OLD NEW    our set on the row, applied here already
      Forward CHAT HEADER TEXT SHARE
      Resend MSG / RetryUpload CHAT TS        (RetrySend, retry_upload)
      Displayed CHAT TS        read up to there, beside what XEP-0333 says
      RefuseWrite WHAT         an error for what it cannot carry ("a poll")
      OnMessage STANZA         1 when it took a live 1:1 one (client.tcl)
      decryptRoom ROOM STANZA / decryptForwarded NODE TS {CHAT IDS CLOCK}
                               opened, unchanged, or "" for no row; a node
                               with carrier_waits 1 is a placeholder to be
                               opened later (OpenWaiting), which stands,
                               and once opened moves, where carrier_at
                               (microseconds, our clock) says (CarrierAt);
                               one with
                               carrier_author the stable id of who wrote a
                               room's message, never ourselves
      Sealed NODE              1 for a stanza decryptForwarded would open
      Admit CHAT NODE          NODE as it may be read at all, live or from an
                               archive, before anything of it is: "" for
                               nothing left of it
      Passes STANZA            1 for a <message/> of ours that may be
                               written to a chat of its own (client.tcl write)
      Vouches BARE             1 for a sender it knows (IsStranger)
      Admitted NODE TS {CHAT IDS CLOCK}  1 when a stranger's archived message
                               was one of a group's, and is filed there; 2
                               when it is to be filed as no stranger's
      senderUntrusted FROM FP OCCUPANT  1, 0, or "" when it is no signer of
                               its own

    A chat it ever sealed (`mark`, kept in the store) takes nothing
    in the clear when the module is off, or does not know the chat for its
    own yet: `carrier` is then an error, {MESSAGE CARRIER_OFF MODULE}.

    Asked of the store: whether a chat holds rows of an encryption. In the
    store: `carried` (the marks).
}

tacky::type tacky_message_writers {
    option -client -readonly yes
    option -message -readonly yes
    option -store -readonly yes

    variable client
    variable message
    variable store

    # What the store has written on a secret chat's rows (their encryption):
    # data, and no module's name. With the module off nobody answers a
    # question (client/ask.tcl), and the chat has to stay shut all the same.
    typevariable SECRET_ROWS {otr mtproto}
    # The same on the rows of a chat encrypted with Megolm.
    typevariable MEGOLM_ROWS matrix

    # chat -> module, the chats ever sealed; read once from the store.
    variable Marks ""

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    method private {chatJid} {
        set private [$client privateChat $chatJid]
        if {$private ne ""} { return $private }
        # Defence in depth: a chat keyed by a full JID that holds a secret
        # chat's rows is one even should its module not know it (any more),
        # so its writes still go there and are refused (RefuseOutside,
        # NotReady), never the ordinary path's cleartext. A room's chat is
        # none. So is a bare JID of mtproto/1's chat shape (<peer>+e2e-<n>@D)
        # that holds its rows: a chat ended, its transport's subscription
        # gone or its domain's feature not said, is still no chat to write
        # to in clear (FR13 C4).
        if {[string match {*\?join} $chatJid] || ([string first / $chatJid] < 0
                && ![regexp {^[^@/]+\+e2e--?[0-9]{1,11}@[^@/]+$} $chatJid])} { return "" }
        foreach enc $SECRET_ROWS {
            if {[$store hasEncryption $chatJid $enc]} { return $enc }
        }
        return ""
    }

    method isPrivate {chatJid} {
        expr {[$self private $chatJid] ne ""}
    }

    # The module whose own events what is written to the chat goes out as
    # (client/ask.tcl `writes`), "" for a chat of XMPP's own messages.
    method of {chatJid} { $client ask of writes $chatJid }

    method routed {chatJid} {
        expr {[$self of $chatJid] ne ""}
    }

    # The module that carries the chat, "" for none.
    method carrier {chatJid} {
        set mod [$client ask of carries $chatJid]
        if {$mod ne ""} { return $mod }
        set mod [$self marked $chatJid]
        if {$mod ne ""} {
            return -code error -errorcode [list MESSAGE CARRIER_OFF $mod] \
                "this chat is encrypted by $mod, which is off or not ready here: nothing is sent in the clear"
        }
        if {[$self Shut $chatJid]} { $self ShutError }
        return ""
    }

    method ShutError {} {
        if {[::tacky::core::build::has olm]} {
            return -code error -errorcode [list MESSAGE CARRIER_OFF $MEGOLM_ROWS] \
                "this chat is encrypted with Megolm, which is off here (olm_enabled): nothing is sent in the clear"
        }
        ::tacky::core::build::refuse "this chat is encrypted with Megolm, nothing is sent in the clear" olm
    }

    # Asked of a line made as a message of ours before the chat was known as
    # encrypted, or whose user asks for it in the clear.
    method closed {chatJid} {
        if {[catch {$self of $chatJid} writer]} { return $writer }
        if {$writer ne ""} {
            return "this chat is encrypted: a message made for it in the clear is not sent, write it again"
        }
        if {![$self Shut $chatJid]} { return "" }
        catch {$self ShutError} why
        return $why
    }

    method asks {chatJid} { $client ask of sealUnsaid $chatJid }

    # The module a line written there is handed to, a secret chat's apart: one
    # whose events it is, else its carrier; "" for none. Raises as `carrier`.
    method other {chatJid} {
        set writer [$self of $chatJid]
        if {$writer ne ""} { return $writer }
        $self carrier $chatJid
    }

    # The same for VERB (SendFile, RetryUpload), a secret chat's module too
    # where it does that its own way.
    method by {chatJid verb} {
        set private [$self private $chatJid]
        if {$private ne "" && [$client ask of privately $verb $private]} { return $private }
        $self other $chatJid
    }

    # Whether the chat is a carrier's, or was: what a caller asks that only
    # leaves something out there.
    method carried {chatJid} {
        expr {[catch {$self carrier $chatJid} mod] || $mod ne ""}
    }

    method carriers {} { $client ask owners carries }

    method refuse {chatJid what} {
        set private [$self private $chatJid]
        if {$private ne ""} { $client $private RefuseWrite $what }
        # An encrypted Matrix chat carries text, replies, edits, retractions
        # and, since phase 2, files (matrix.tcl SendFile, routed before this
        # is asked): a reaction or a forward is refused rather than sent
        # beside the Megolm events.
        set writer [$self of $chatJid]
        if {$writer ne ""} { $client $writer RefuseWrite $what }
        set carrier [$self carrier $chatJid]
        if {$carrier ne ""} { $client $carrier RefuseWrite $what }
    }

    method mark {chatJid mod} {
        $self ReadMarks
        set key [CarriedKey $chatJid]
        if {$key eq "" || [dict getdef $Marks $key ""] eq $mod} return
        dict set Marks $key $mod
        [$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] carried $key $mod]]
    }

    method marked {chatJid} {
        $self ReadMarks
        dict getdef $Marks [CarriedKey $chatJid] ""
    }

    method ReadMarks {} {
        if {$Marks ne ""} return
        set Marks [dict create]
        foreach {k v} [[$client store] module_prefix [$client account_id] carried] {
            dict set Marks $k [encoding convertfrom utf-8 $v]
        }
    }

    # Whether the chat is encrypted with Megolm, by what the store kept of
    # it, and nothing here can write there: this build has no Olm
    # (protocols.mk WITH_OLM=0, the default since 1.5.0), or the module is
    # off (olm_enabled 0). The matrix module routes nothing then, and
    # a line went on as in any chat, in the clear. Asked of the store once a
    # chat while it is so: nothing is written meanwhile that would change it.
    variable ShutKnown {}
    method Shut {chatJid} {
        set word $MEGOLM_ROWS
        if {[$client ask of sealsNow $word]} {
            set ShutKnown {}
            return 0
        }
        set bare [regsub {\?join$} $chatJid {}]
        if {$bare eq ""} { return 0 }
        if {![dict exists $ShutKnown $bare]} {
            set shut [expr {[$store wasEncrypted $bare $word] || [$store wasEncrypted $bare?join $word]}]
            dict set ShutKnown $bare $shut
        }
        # (a channel's mode is told by its room, at any time)
        expr {[dict get $ShutKnown $bare] || [$client ask of sealedWith $word $bare]}
    }

    proc CarriedKey {chatJid} {
        regsub {\?join$} $chatJid {} bare
        if {[catch {jid norm $bare} bare]} { return "" }
        return $bare
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_writers { namespace path [list ::tacky_message {*}[namespace path]] }
