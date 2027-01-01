# ask.tcl - tacky_client_ask, how the core asks what it may not name:
# the client's part `ask` (`$client ask ...`).
#
# The core (messages, rooms, files, calls, people, the client) knows no
# other network and no optional encryption by its module's name. Where one
# of them has something to say about a chat or a stanza, it has enrolled
# for a question, and the core asks the question in its own words:
#
#   $ask answer QUESTION OWNER CMD   OWNER answers QUESTION by {*}CMD ARG ..
#                                    (a module's constructor)
#   $ask forget OWNER                all of OWNER's, and its namespaces
#                                    (its destructor)
#   $ask of QUESTION ARG ..          the answer, by the question's row below
#   $ask owners QUESTION             who answers it, in order
#   $ask asked QUESTION              whether anybody answers it: what a
#                                    part that asks in a loop keeps as a
#                                    flag of its own, told again by the
#                                    bus event ask:<Enrolled> -question Q
#                                    whenever it changes
#   $ask owns NAMESPACE OWNER CMD    OWNER takes the elements of NAMESPACE,
#                                    one of https://ns.another.im/; a
#                                    namespace has one owner
#   $ask element NAMESPACE ARG ..    {*}CMD ARG .. of its owner, "" with none
#
# A question is a row of QUESTIONS: how several answers become one, what
# nobody's answer is, and what an answer that failed stands for. Answers
# are asked in the order their owners enrolled.
#
#   rule   first  the first owner that says yes (a boolean): its name
#          any    yes when any owner says yes
#          all    yes unless an owner says no
#          pass   each owner is given the last argument as the one before
#                 left it, and answers what it leaves of it; "" ends it
#          value  the first answer that is not "" (an owner says "" to
#                 what is not its own)
#          join   every owner's list, one after another
#   none   the answer with no owner enrolled
#   failed what an answer that raised an error, was no boolean where one
#          is asked, or came from an owner that is gone, counts as. The
#          word `error` there: the question itself fails, {ASK CLOSED
#          question owner code words}, and its asker lets nothing go; CODE
#          and WORDS are the owner's own error, for one who has to know a
#          failure of the store from a fault (messagestore StorageError)
#
# Whatever its row says, a question that decides whether a stanza that has
# just come is filed (FILING) raises when its owner's STORE failed: no
# answer of the table is true then, and the server is to deliver it again.
#
# The rule of the table: for a question whose answer decides whether
# something leaves in the clear, neither silence nor a failure may mean
# "in the clear". Silence is `none`, safe because nobody enrolled means the
# module is not in this client at all (a chat it once sealed is the
# asker's to remember: message.tcl writers carrier); a failure is `failed`, the
# closed side. A failed answer is logged, once per question and owner.
package require tacky::core::type

tacky::type tacky_client_ask {
    option -client -readonly yes

    typevariable QUESTIONS {
        carries   {rule first none ""  failed error}
        mustSeal  {rule any   none 0   failed error}
        modeKnown {rule all   none 1   failed 0}
        opens     {rule any   none 0   failed 1}
        admits    {rule pass           failed error}
        opened    {rule pass           failed error}
        writes    {rule first none ""  failed error}
        holds     {rule first none ""  failed error}
        stamps    {rule first none ""  failed error}
        privately {rule any   none 0   failed 0}
        sealsNow  {rule any   none 0   failed 0}
        sealedWith {rule any  none 0   failed 1}
        sealUnsaid {rule any  none 0   failed 1}
        sealedEdit {rule any  none 0   failed 1}
        sealer    {rule value none ""  failed ""}
        untrusted {rule value none ""  failed ""}
        secret    {rule any   none 0   failed 0}
        offArchive {rule any  none 0   failed 0}
        takesArchived {rule any none 0 failed 0}
        knows     {rule any   none 0   failed 0}
        relaysMail {rule any  none 0   failed 0}
        isRoom    {rule any   none 0   failed 0}
        partOf    {rule any   none 0   failed 0}
        roomServices {rule join none {} failed {}}
        ownNick   {rule value none ""  failed ""}
        ownOccupant {rule value none "" failed ""}
        thumbs    {rule value none ""  failed error}
        fileSource {rule value none "" failed ""}
        pcOf      {rule value none ""  failed ""}
        groupWay  {rule value none ""  failed error}
        holdsJoin {rule any   none 0   failed 0}
        beingLeft {rule any   none 0   failed 0}
        roomSeen  {rule any   none 0   failed 0}
        everClear {rule any   none 0   failed 0}
        listsFromOutside {rule any   none 0   failed 0}
        takesFromOutside {rule any   none 0   failed 0}
        unjoinable {rule value none ""  failed ""}
        roomWay   {rule value none ""  failed error}
        openedIn  {rule pass           failed error}
        tellsMembers {rule any none 0  failed 0}
        marksGuests {rule any none 0   failed 0}
        takesMention {rule any none 0  failed 0}
        sealsAsChannel {rule any none 0 failed error}
        vouchesItems {rule any none 0   failed 0}
        modeUnsaid {rule any  none 0   failed error}
        onlyUnheard {rule any none 0   failed 0}
        sealedUnknown {rule any none 0 failed 0}
        lobbyChoice {rule value none ""  failed error}
        bindsDevices {rule any none 0   failed 0}
        boundDevice {rule value none "" failed ""}
        rowFields {rule join  none {}  failed {}}
        rings     {rule value none ""  failed error}
        offersSecret {rule any none 0  failed 0}
        secretChats {rule join none {} failed {}}
        secretRow {rule value none ""  failed error}
        secretPeer {rule value none "" failed ""}
        keepsNick {rule any   none 0   failed 1}
        mayBeOurs {rule any   none 0   failed 0}
    }
    # Asked of a stanza that has just come, before it is filed. There an
    # owner whose store failed has not answered at all: the closed side would
    # drop the stanza or file it as what it is not, and it would be acked. The
    # question raises, whatever `failed` says, and the server delivers it again
    # (client.tcl StoreFailed). (StorageError is the messages' store's, a proc
    # that reads no store; who asks one of these has the message module.)
    typevariable FILING {opens admits secret takesArchived}
    #   carries CHAT         who carries the chat its own way: nothing of
    #                        it is sent as an XMPP message of ours
    #   mustSeal CHAT        nothing goes to the chat in the clear. A failure
    #                        is the asker's to read: the message module
    #                        takes a room's chat as sealed then, and lets a
    #                        contact's go as it would
    #   modeKnown CHAT       the chat's room has said whether it is
    #                        encrypted: what waits to hear may go
    #   opens NODE           the stanza is sealed by something an owner
    #                        opens: nothing of it is read as it stands
    #   admits CHAT NODE     the stanza as it may be read at all, live or
    #                        from an archive; "" for nothing left of it. A
    #                        failure raises: the stanza is filed unopened,
    #                        nothing of it read (message.tcl AdmitFailed)
    #   opened TS NODE       the stanza opened by whoever sealed it: as it
    #                        reads, unchanged where it is nobody's, a
    #                        placeholder while its key is not here, "" for
    #                        what is no message. A failure fails the filing
    #                        of this one stanza, which is kept as it came
    #   writes CHAT          whose own events what is written to the chat
    #                        goes out as (its Send, Edit, React .. are
    #                        called): nothing of it as a message of ours
    #   holds CHAT           whose chat it is, able to write there or not
    #   stamps ENC           who writes the rows whose encryption is ENC
    #   privately VERB NAME  the secret chats' module NAME has a VERB of its
    #                        own; else what the message module does of it
    #                        for any secret chat holds (refused, or nothing)
    #   sealsNow ENC         rows stamped ENC can be written here now
    #   sealedWith ENC BARE  the chat is sealed with ENC by what an owner
    #                        knows of it: with nobody to write so, nothing
    #                        goes there
    #   sealUnsaid CHAT      the chat's network has yet to say whether it is
    #                        encrypted, and is asked: what would go there in
    #                        the clear waits (message SealSaid). A failure is
    #                        a yes
    #   sealedEdit CHAT OWN  a correction of our line OWN that is to go
    #                        encrypted or not at all still waits with an
    #                        owner. A failure is a yes: the line stays held
    #   sealer ENC           the command that seals a chat's messages in ENC
    #                        where the user chose it ("" : it is off, and
    #                        the message ends there, never in the clear)
    #   untrusted KIND FROM FP   1 or 0 for a signer (KIND pgp) or a device
    #                        (KIND device) an owner knows
    #   secret NODE          an archived stanza is a secret chat's: never
    #                        stored here. A failure stores it, sealed as it
    #                        is: nothing is lost
    #   offArchive ENCRYPTION   rows written under ENCRYPTION have no copy in
    #                        any archive: a walk looks for none. A failure
    #                        looks for one: the walk starts earlier
    #   takesArchived KIND NODE ..   an archived stanza of KIND (to-device,
    #                        mention) is an owner's to take, no message
    #   knows BARE STANZA    the sender is a service an owner knows: no stranger
    #   relaysMail DOMAIN    the domain is a mail gateway
    #   isRoom BARE          the address is a room's, by more than muc knows
    #   partOf ROOM JID      JID is ROOM or one of its channels
    #   roomServices         the services whose rooms we are in
    #   ownNick ROOM, ownOccupant ROOM   ours there, where muc has none
    #   thumbs CHAT ATTS ..  the attachments with the small pictures an
    #                        owner holds for them
    #   fileSource URL       the handle of whoever fetches and opens a url
    #                        of a scheme of its own, a command the file
    #                        module calls with refusesAuto FROM, source CMD,
    #                        open PART ANSWER, isPlain DATA
    #                        (files/downloads.tcl); "": an unsupported
    #                        scheme, nothing is fetched
    #   pcOf SID             the handle of whoever has the peer connection
    #                        SID that is no call's; "": the page's report
    #                        is dropped
    #   sealsAsChannel CHAT  the chat is a channel encrypted with OMEMO
    #                        whatever the user chose: it has no switch. A
    #                        failure is the asker's to read: a yes, but for
    #                        a room that itself said it is an ordinary one
    #   vouchesItems ADDRESS   it is such a channel, whose service puts the
    #                        sender's real JID beside a message: a yes takes
    #                        that JID as the sender's. A failure is a no
    #   modeUnsaid CHAT      the chat's room has yet to say whether it is
    #                        encrypted: what is written waits. A failure is
    #                        the asker's to read: a yes, but for a room
    #                        that itself said it is an ordinary one. Not
    #                        modeKnown turned round: that one also says no
    #                        while a choice of the user's is required
    #   onlyUnheard ROOM     it has only not said what it is: a yes lets the
    #                        user switch its encryption off meanwhile. A
    #                        failure is a no: no switch
    #   sealedUnknown CHAT   it is encrypted in a way nobody here knows, and
    #                        nothing can be written there. On a failure a
    #                        line goes on under OMEMO, never in the clear
    #   lobbyChoice CHAT     whether to go on encrypting is the user's to
    #                        choose: "" (no), ask, or required (nothing goes
    #                        before). A failure is the asker's to read as
    #                        `required`, and so is any other word
    #   bindsDevices BARE    an owner may have devices of its own bound to
    #                        BARE's OMEMO devices: a yes has each asked for
    #                        (boundDevice). A failure is a no
    #   boundDevice BARE ID  the one bound to OMEMO device ID, "" for none,
    #                        and for a failure
    #   groupWay JID KIND    the command of the way a group call at JID goes
    #                        when it is not Muji (its verbs: groupcall.tcl
    #                        Way); "": Muji. KIND is `voice` where an invite
    #                        says JID is a voice channel, else "", and no
    #                        other. A way that cannot say fails the verb: it
    #                        does not go by another way instead. `each
    #                        groupWay ""` for all of them
    #   unjoinable ROOM      why no join of ours enters ROOM as a room is
    #                        entered, in words for the host's error; "": it is
    #                        joined like any (and may refuse us itself)
    #   takesFromOutside ROOM   ROOM takes a line of ours without a join. A
    #                        failure is a no: the line waits for the join
    #   listsFromOutside ROOM   ROOM's service answers a member's question for
    #                        its lists out of ROOM too: its readers are known
    #                        without a join. A failure is a no: not known
    #   everClear ROOM       ROOM was made in the clear for good: nothing in
    #                        it waits to hear what it is. A failure is a no
    #   roomSeen ROOM        an owner has a record of ROOM from ROOM itself:
    #                        it is not new to us
    #   holdsJoin ROOM       an owner joins ROOM itself once it knows whether
    #                        we still belong there: no autojoin before it.
    #                        A failure is a no: it is joined, and may refuse
    #   beingLeft ROOM       the user is leaving what ROOM belongs to, and the
    #                        answer is out: a join of the library's own that
    #                        has not gone yet ends, and the owner joins ROOM
    #                        itself if we stay. A failure is a no, as above
    #   roomWay ROOM         the handle of whoever may have a way of its own
    #                        into ROOM beside XEP-0045's; "": there is none.
    #                        The row finds whom to ask, its verbs decide:
    #                          accept ROOM JID PASSWORD RELAYED PLAIN REFUSED
    #                          invite ROOM INVITE SEND
    #                          byLink ROOM TOKEN NICK COMMAND ONERROR PLAIN
    #                          rejoin ROOM NICK
    #                        A call has exactly one end: 1, the matter is taken
    #                        for good; 0, it goes XEP-0045's way now; or 1 and,
    #                        once the room has said that it is an ordinary one,
    #                        {*}PLAIN ({*}SEND {*}INVITE); or 1 and, once, what
    #                        was taken is refused: {*}REFUSED TEXT, and nothing
    #                        after it. A verb that throws has failed the
    #                        command, it is no 0. So has a row that cannot say,
    #                        but for rejoin: a plain join loses nothing there.
    #                        One owner today, which says yes to any address: a
    #                        second makes this `each`, and the first verb that
    #                        takes it
    #   openedIn ROOM NODE   the live twin of `opened`: a groupchat stanza of
    #                        ROOM opened by whoever sealed it, before anything
    #                        of it is read. "": nothing to show. A failure
    #                        raises, the stanza is not read sealed: it is
    #                        filed unopened (message.tcl Unopened), or with
    #                        the store at fault not taken in at all, and the
    #                        server delivers it again. (The message module's carriers
    #                        still open theirs in a loop beside this; they are
    #                        to enrol here)
    #   tellsMembers ROOM    ROOM says itself who joined, left or was renamed
    #                        (an element of its own): no notice is made of its
    #                        presences. A failure may tell one twice
    #   marksGuests ROOM     ROOM's mark of a guest counts; by any other it is
    #                        anybody's word. A yes has what is written there
    #                        sealed for the devices of the marked without the
    #                        user's say. A failure is a no: they are a member
    #                        whose devices the user decides about
    #   takesMention ROOM STANZA NOTICE   a notice that somebody named us in
    #                        ROOM is filed as the message by an owner. A
    #                        failure is a no: it is told as a mention
    #   rowFields CHATS ONLINE   what an owner says in the rows of its own
    #                        chats among CHATS, {CHAT {FIELD VALUE ..} ..};
    #                        ONLINE has a key for each contact's chat of them
    #                        that may have a device available. To look at and
    #                        no more: no send and no gate reads a field of it.
    #                        A failure leaves the owner's fields out
    #   rings BARE           1 or 0 where an owner decides whether the chat
    #                        can be called, "" for what is not its own: the
    #                        contact's caps say. The asker takes an error, or
    #                        what is neither, for 0: a chat sealed another way
    #                        is not offered as an ordinary call
    #   offersSecret BARE    a device of the contact's online offers secret
    #                        chats (asked at each presence)
    #   secretChats          the secret chats held here, by their addresses.
    #                        A failure leaves the owner's out of the list
    #   secretRow CHAT       the fields of a secret chat's row in the list of
    #                        chats, its `source`, `kind` and `peer` (whose it
    #                        is) among them; "": held by nobody here, no row.
    #                        An error makes no row: never a contact's instead
    #   secretPeer CHAT      whose the secret chat is, where its address is
    #                        not that contact's own; "": the address itself.
    #                        For the name shown: nothing is sent by it
    #   keepsNick ROOM       ROOM's service has our nick from the room itself:
    #                        no subscribe of ours follows a nick change. A
    #                        failure is a yes: nothing is sent, the
    #                        subscription may stay under the old nick
    #   mayBeOurs ROOM       by its address ROOM may be a channel of a room we
    #                        are a member of. A yes has its service asked for
    #                        our subscriptions, whatever server it is on, and
    #                        our archive's event of ROOM held for the answer.
    #                        A failure is a no: nobody is asked

    # question -> {owner cmd ...}, in the order of enrolment.
    variable Answers {}
    # namespace -> {owner cmd}
    variable Owners {}
    # {question owner} -> the words its failures were logged with: each once,
    # and LOGGED_MAX different ones a pair (the words may carry a JID or an
    # id), then silence.
    variable Logged {}
    typevariable LOGGED_MAX 4

    method answer {question owner cmd} {
        if {![dict exists $QUESTIONS $question]} { error "ask: no question \"$question\"" }
        set first [expr {![$self asked $question]}]
        dict set Answers $question $owner $cmd
        if {$first} { $self Tell $question }
    }

    method owns {namespace owner cmd} {
        if {[dict exists $Owners $namespace] && [lindex [dict get $Owners $namespace] 0] ne $owner} {
            error "ask: $namespace is [lindex [dict get $Owners $namespace] 0]'s, not $owner's"
        }
        dict set Owners $namespace [list $owner $cmd]
    }

    method forget {owner} {
        dict for {question answers} $Answers {
            if {![dict exists $answers $owner]} continue
            dict unset Answers $question $owner
            if {![$self asked $question]} { $self Tell $question }
        }
        dict for {namespace o} $Owners {
            if {[lindex $o 0] eq $owner} { dict unset Owners $namespace }
        }
    }

    # Who answers QUESTION, in the order they are asked.
    method owners {question} { dict keys [dict getdef $Answers $question {}] }

    method asked {question} {
        expr {[dict exists $Answers $question] && [dict size [dict get $Answers $question]] > 0}
    }

    method Tell {question} {
        catch {$options(-client) bus publish ask:<Enrolled> -question $question}
    }

    method element {namespace args} {
        if {![dict exists $Owners $namespace]} { return "" }
        {*}[lindex [dict get $Owners $namespace] 1] {*}$args
    }

    method of {question args} {
        set row [dict get $QUESTIONS $question]
        set rule [dict get $row rule]
        set answers [dict getdef $Answers $question {}]
        if {![dict size $answers]} {
            return [if {$rule eq "pass"} {lindex $args end} else {dict get $row none}]
        }
        set failed [dict get $row failed]
        set passed [lindex $args end]
        set joined {}
        dict for {owner cmd} $answers {
            if {$rule eq "pass"} { lset args end $passed }
            set raised [catch {{*}$cmd {*}$args} a why]
            if {$raised || ($rule in {first any all} && ![string is boolean -strict $a])} {
                $self Failed $question $owner $a
                if {$raised && $question in $FILING && [::tacky_messagestore::StorageError $a $why]} {
                    return -code error -errorcode [list ASK CLOSED $question $owner [dict getdef $why -errorcode NONE] $a] \
                        "the store failed while $owner answered `$question`: the stanza is not taken in"
                }
                if {$failed eq "error"} {
                    return -code error -errorcode [list ASK CLOSED $question $owner [dict getdef $why -errorcode NONE] $a] \
                        "$owner did not answer `$question`, and nothing is taken for granted: nothing is sent in the clear"
                }
                set a $failed
            }
            switch $rule {
                first { if {$a} { return $owner } }
                any   { if {$a} { return 1 } }
                all   { if {!$a} { return 0 } }
                pass  { if {$a eq ""} { return "" }; set passed $a }
                value { if {$a ne ""} { return $a } }
                join  { lappend joined {*}$a }
            }
        }
        switch $rule {
            first { return "" }
            any   { return 0 }
            all   { return 1 }
            pass  { return $passed }
            value { return "" }
            join  { return $joined }
        }
    }

    # Every owner's answer to QUESTION, {owner answer ...} in the order of
    # enrolment: for a caller that walks all of them (a list over every way
    # of a group call). One that fails is logged and left out.
    method each {question args} {
        if {![dict exists $QUESTIONS $question]} { error "ask: no question \"$question\"" }
        set out {}
        dict for {owner cmd} [dict getdef $Answers $question {}] {
            if {[catch {{*}$cmd {*}$args} a]} { $self Failed $question $owner $a; continue }
            lappend out $owner $a
        }
        return $out
    }

    method Failed {question owner what} {
        set said [dict getdef $Logged [list $question $owner] {}]
        if {$what in $said || [llength $said] >= $LOGGED_MAX} return
        dict lappend Logged [list $question $owner] $what
        jlog error "ask: $owner did not answer $question: $what"
    }
}
