# tacky_chatmail - Delta Chat (chatmail) on the device, through a gateway
# that is the mail edge of the XMPP domain and speaks https://ns.another.im/mail/0
# (docs/protocol/mail-0.md). The user's bare JID is their mail address; a
# Delta Chat contact bob@example.org is the JID bob\40example.org@D, a group
# the room <group id>@D. The gateway is a courier: this module composes and
# reads the chatmail MIME (tacky::xmpp::chatmail; its `decrypt` the rules
# of who signed a mail), encrypts and decrypts it with the account's OpenPGP
# key (openpgp.tcl, tacky::openpgp), keeps the
# Autocrypt peer state, runs SecureJoin and the groups' rules, and renders
# what a mail says into the ordinary message store as the XEPs would: a
# decrypted mail becomes a plaintext stanza (openpgp_decrypted, as matrix.tcl
# hands message.tcl a Megolm event) with XEP-0461 replies, XEP-0447 files,
# XEP-0444 reactions, XEP-0308 edits, XEP-0424 retractions ("never
# delete": tombstones), XEP-0333 displayed markers, XEP-0449 stickers,
# XEP-0080 places and XEP-0466 timers. Cleartext mail the gateway renders
# itself; the module only reads its Autocrypt header.
#
# A module of its own (since 1.5.0): built with WITH_CHATMAIL (which needs
# WITH_OPENPGP), made only for an account whose own setting
# chatmail_enabled is "1" (client.tcl OPTIONAL). Off, there is no object:
# nothing loaded, advertised, asked or published. message.tcl knows it as a
# carrier (its "Carriers"), by no name.
#
# Discovery: a gateway is a domain whose disco#info carries https://ns.another.im/mail/0,
# found among the server's items (search:<Services>) or asked of a subdomain
# of the account's own domain that a chat names; one found is remembered. A
# chat with a contact or room there is a mail chat. We advertise
# https://ns.another.im/mail/0 while the module is there.
#
# Public API (wire methods; schema module `chatmail`):
#   status                 -> ChatmailStatus {enabled fpr gateway key_state}
#   contact -jid           -> ChatmailContact {addr addrs fpr verified prefer source}
#   invite ?-room?         -> ChatmailInvite {code link fpr expires}: a SecureJoin
#                             code for the account (or for a group's room);
#                             announced to the gateway (<invite/>)
#   accept_key -jid -fpr   the user's word on a contact's other key
#   join -code ?-replace_key 1?  -> the contact's or room's JID: SecureJoin started
#   prefs ?-classic? ?-strangers? ?-mdn?   -> the gateway's settings for the
#                             account (<prefs/>), set when given, then read
#   create_group -name -members {JID ...}  -> the new room's JID
#   add_member -room -jid / remove_member -room -jid
#   rename_group -room -name / set_group_avatar -room ?-path?
# Events: chatmail <SecureJoin> -jid -step -role inviter|joiner -group,
#   chatmail <Verified> -jid -fpr (<NoKey> is in the schema and no longer
#   sent: nothing goes in the clear),
#   chatmail <KeyChanged> -jid -fpr -old -verified 0|1 (a contact's mail is
#   signed by another key than before; a verified contact's changes nothing
#   until SecureJoin is run again).
#
# Internal: a carrier's methods as message.tcl "Carriers" lists them. AT of
#   decryptForwarded, {CHAT IDS CLOCK}, is where the archive files the node.
#
# Storage: module_state module `chatmail`, text dicts:
#   peer/<addr>     the Autocrypt peer state (autocrypt.tcl's, keys base64),
#                   with name (the last From name hinted) and fpr
#   invite/<inv>    {auth A gid G group NAME expires T asked {{ADDR FPR} AT ...}}
#                   ours, 7 days; asked: the requests it answered (FPR "" for
#                   v3's, which names no key, until one comes back)
#   offer/<addr>    {key K fpr F at T gid G}: a verified contact who answered
#                   an invite of ours with another key, waiting for the user
#   join/<addr>     {fpr F inv I auth A gid G group NAME addrs {ADDR ...} step
#                   S at T} ours
#   group/<gid>     the group as its members' mails state it (GroupHeaders)
#   mdn/<msgid>     the address that asked for a receipt of this message
#   edit/<msgid>    the signed Date of the newest correction of it taken
#   avatar/<addr>   the hash of our profile picture last sent to ADDR (0:
#                   its removal), the spec's user_avatar_update_state
#   who/<FPR>       the address of the contact whose key it is, by a mail they
#                   signed or SecureJoin: one person, whichever of their
#                   addresses a mail is from (Person)
#   relays/<FPR>    {at T addrs {ADDR ...}}: the addresses the holder of a key
#                   kept here has, by the newest list they signed (Reach)
#   gw/<domain>     1: a gateway, as its disco#info last said
#   wait/<msgid>    {xml X kind live|room}: a live mail whose ciphertext is
#                   still fetched, read again after a restart
#   held/<msgid>    {chat C from ADDR size BYTES at MICROSECONDS}: a group's mail that
#                   waits for the one that says its signer is in (Hold)
#   late/<ts> <chat>  {n TRIES at T fpr OURS}: a placeholder whose ciphertext
#                   was asked for again and did not open (AskAgain)
#   turn            the stamp down to which the placeholders older than the
#                   newest had their turn (RetryWaiting)
#   old             done: nothing filed while the module was off is left to
#                   open (OpenOld); gone when the module is turned off (Off)
#   oldpos          {CHAT {from TS after ID} | {CHAT done}}: how far the chats'
#                   archives were read for it and their notices gone through
#   oldbad          {{CHAT TS} N}: the notices that raised an error, how often
#
# Rules kept:
#   1. A <mail> is taken only from a mail gateway (FromGateway): from it,
#      or ours to it. Another sender's <mail/> is an ordinary message.
#   2. No mail is composed in the clear but the legacy SecureJoin request
#      (`join`): a message to a contact with no key is refused before it is
#      written ({CHATMAIL NO_KEY addr}), or waits for the key a SecureJoin
#      under way brings (WaitForKey); a group
#      message goes encrypted to every member or not at all -- but for a
#      member of our own domain without a key, whom the gateway hands the
#      ciphertext over XMPP (listed in <to>, not encrypted to).
#   3. The signer must be the sender's known key for the lock (verified
#      only after SecureJoin); an unsigned or unknown signer leaves the row
#      encrypted and unverified, as Delta Chat shows it.
#   4. Peer text never reaches eval, subst or a command prefix; no body, key
#      or SecureJoin secret is logged.
#   5. No row is deleted: Chat-Delete is a retraction, its content kept.
#   6. What a mail teaches (keys, groups, a SecureJoin step) it teaches once
#      (Fresh, by its Message-ID) and in the order of the signed Dates,
#      whether it came live or from the archive: a mail replayed or read
#      late changes nothing that a newer one settled.
#   7. One mail is bounded everywhere: its bytes and MIME (mime.tcl), the
#      fetches at a time, the peers, groups and receipts kept.

namespace eval ::tacky::xmpp::client::chatmail {
    variable NS https://ns.another.im/mail/0
    variable NS_EME urn:xmpp:eme:0
    variable NS_OX urn:xmpp:openpgp:0
    variable NS_DISCO_INFO http://jabber.org/protocol/disco#info
    variable MODULE chatmail
    variable INLINE_MAX 65536
    # The largest ciphertext fetched by url.
    variable FETCH_MAX [expr {48 * 1024 * 1024}]
    # The largest plaintext opened of a stranger who may only be answering an
    # invite.
    variable STEP_MAX [expr {1024 * 1024}]
    # A ciphertext over LARGE is counted while it is opened (Open): one at
    # which the process ended TRIES times is given up.
    variable LARGE [expr {1024 * 1024}]
    variable TRIES 3
    # Fetches at a time, live mails waiting for theirs across a restart, and
    # placeholders tried again at a sign-in or when the key comes.
    variable FETCHES 3
    variable WAITS_MAX 200
    variable RETRY_MAX 200
    # A ciphertext by url asked for again: the first LATE_FREE times at once,
    # then after gaps that double from LATE_GAP_S to LATE_GAP_MAX_S; the
    # placeholder is the notice for good after LATE_TRIES (two weeks at
    # least).
    variable LATE_FREE 5
    variable LATE_GAP_S 3600
    variable LATE_GAP_MAX_S 86400
    variable LATE_TRIES 24
    # The archive's pages read again in a session for the account's own
    # mails of the time the module was off (OpenOld), and those of one chat
    # before the others have their turn.
    variable OLD_ASKS_MAX 200
    variable OLD_ASKS_CHAT 20
    # Notices filed while the module was off opened a turn.
    variable OLD_SLICE 10
    # The times one that raises an error is tried.
    variable OLD_TRIES 3
    variable FALLBACK_BODY "Encrypted message (Delta Chat)"
    variable INVITE_TTL [expr {7 * 86400}]
    variable INVITES_MAX 16
    # Addresses one mail is for at most, further ones of a member left out: a
    # gateway takes 512 children in a message.
    variable ENVELOPE_MAX 480
    # What strangers can make us keep: the peers known by nothing but a
    # header (the least lately seen go first), groups, a group's members,
    # receipts asked for.
    variable PEERS_MAX 5000
    variable GROUPS_MAX 2000
    variable MEMBERS_MAX 1000
    # The past members of a group kept (who was removed when).
    variable FORMER_MAX 200
    variable MDNS_MAX 1000
    # Strangers whose first mail the user was asked about (AskAbout): how many
    # are remembered (the oldest go first), how many new ones are asked about
    # in 24 hours, so a flood from many addresses is a handful of questions,
    # and how old an archived mail may be to be asked about.
    variable ASKED_MAX 500
    variable ASKED_PER_DAY 20
    # When this process last told each open question: "account\naddress" ->
    # seconds (AskNow). Not the client's own: a lock and unlock builds a new
    # one, and is no new start of the app.
    variable AskTold
    array set AskTold {}
    # What a domain that has not said yet what it is may say of its contacts
    # (Early): how many are kept, and for how long.
    variable EARLY_MAX 2000
    variable EARLY_MS 30000
    variable ASK_DAYS 30
    # First mails that wait for the one with their file (Halves).
    variable HALVES_MAX 500
    # Mails that wait for their signer to be named a member: how many, the
    # bytes of their ciphertext, the days; and of one sender's address, that
    # nobody takes the room of the others. Past any the oldest is given up.
    variable HELD_MAX 200
    variable HELD_BYTES [expr {64 * 1024 * 1024}]
    variable HELD_MAX_SENDER 20
    variable HELD_BYTES_SENDER [expr {8 * 1024 * 1024}]
    variable HELD_DAYS 14
    # Message-IDs remembered as read (Fresh).
    variable FRESH_MAX 4096
    # A SecureJoin request answered once in this time per joiner (seconds).
    variable ANSWER_AGAIN 20
    # The largest profile picture sent in Chat-User-Avatar (inside the
    # encryption; the spec recommends 20 KB, the host scales it).
    variable AVATAR_MAX 65536
    # How long a message waits for the key a SecureJoin under way is to
    # bring (seconds), from when it was written.
    variable KEY_WAIT_S 172800
    # Changes of ours (edits, retractions, reactions) kept until they went.
    variable OUT_MAX 200
}

# A callback into a module that may be gone by the time it comes (turned
# off): nothing then.
proc ::tacky::xmpp::client::chatmail::Back {obj method args} {
    if {[info commands $obj] eq ""} return
    $obj $method {*}$args
}

# The module was turned off on this device: what is filed from now on is
# for OpenOld when it is back.
proc ::tacky::xmpp::client::chatmail::Off {client} {
    variable MODULE
    set acc [$client account_id]
    set ops [list [::tacky::core::storage::op_module_delete $acc $MODULE old]]
    # A chat read to its end has more to read now; one still being read has
    # it before it.
    set pos [[$client store] module_get_text $acc $MODULE oldpos]
    if {$pos ne ""} {
        lappend ops [::tacky::core::storage::op_module_put_text $acc $MODULE oldpos \
            [dict filter $pos script {chat at} { expr {$at ne "done"} }]]
    }
    [$client store] commit $ops
}

tacky::type tacky_chatmail {
    option -client -readonly yes

    variable client
    variable store
    variable accountId
    variable Crypto 0
    # module_state key -> value (text dicts), the module's rows.
    variable St {}
    # domain -> 1 (a mail gateway) | 0 | asked
    variable Gw {}
    variable Live 0
    # url -> {{stanza ctx} ...} that wait for its bytes; the urls being
    # fetched (their http ids) and the ones in line.
    variable Fetching {}
    variable FetchIds {}
    variable FetchLine {}
    variable FetchSeq 0
    variable Afters {}
    # chat -> its jobs to send, oldest first; the first is under way when
    # SendBusy says so.
    variable SendQ {}
    variable SendBusy {}
    # Message-ID -> 1, read for what they teach (Fresh), oldest first.
    variable Read {}
    # addr -> {{AT FPR} ...}: its SecureJoin requests answered lately.
    variable Answered {}
    # {FPR CHAT ID} -> 1: the mails with a file whose words came, or may come,
    # in another, read since the start (Halves); their rows say it after.
    variable Posts {}
    # chat -> {ADDR MSGID TIMER}: the head of its line waits for ADDR's key.
    variable KeyWait {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set store [$client store]
        set accountId [$client account_id]
        package require tacky::xmpp::chatmail
        set Crypto [expr {![catch {package require tacky::openpgp}]
            && [info commands ::tacky::openpgp] ne ""}]
        $self Load
        foreach k [$self Keys gw/*] { dict set Gw [string range $k 3 end] 1 }
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDown]
        $client bus subscribe $self message:<Settled> [mymethod AskNow wait]
        $client bus subscribe $self search:<Services> [mymethod OnServices]
        $client bus subscribe $self ox:<State> [mymethod OnKeyState]
        # The chats of a mail gateway are carried here (message.tcl "Carriers").
        $client ask answer carries chatmail [mymethod Routes]
        $client ask answer opens chatmail [mymethod Sealed]
        $client ask answer admits chatmail [mymethod Admit]
        $client ask answer relaysMail chatmail [mymethod IsGateway]
        # A subscribe's <mail/>, and the user's no to one (roster.tcl).
        $client ask owns $::tacky::xmpp::client::chatmail::NS chatmail [mymethod NoteContact]
        $client bus subscribe $self roster:<Refused> [mymethod OnRefused]
        # Calls with a contact (deltachatcall.tcl), where the client has calls.
        if {$Crypto && [$client has calls]} {
            set Call [tacky_chatmailcall %AUTO% -client $client -mail $self]
        }
        if {$Crypto} { $client caps addFeature $::tacky::xmpp::client::chatmail::NS }
        # Turned on while the account is signed in: what <Ready> would do,
        # and the server's services as the search module has them.
        if {![catch {$client conn state} st] && $st eq "connected"} { $self Later OnReady }
    }

    variable Gone 0
    # The call driver, "" on a client with no calls.
    variable Call ""
    # Whether a host was told that mails are still being judged (`judged`).
    variable JudgeTold 0
    destructor {
        set Gone 1
        if {$Call ne ""} { catch {$Call destroy} }
        catch {$client ask forget chatmail}
        catch {$client bus unsubscribe $self}
        catch {$client caps removeFeature $::tacky::xmpp::client::chatmail::NS}
        foreach id $Afters { tacky::clock after cancel $id }
        if {$OldQuery ne ""} { catch {$client mam cancel $OldQuery} }
        dict for {url id} $FetchIds { catch {[$client cget -owner] http cancel -id $id} }
    }

    method Cb {args} { list ::tacky::xmpp::client::chatmail::Back $self {*}$args }

    # ================================================================ store

    method Load {} {
        set rows {}
        catch {set rows [$store module_prefix $accountId $::tacky::xmpp::client::chatmail::MODULE]}
        foreach {k v} $rows {
            if {[catch {encoding convertfrom utf-8 $v} text]} continue
            dict set St $k $text
        }
    }
    method Get {key {default ""}} { dict getdef $St $key $default }
    method PutOp {key value} {
        dict set St $key $value
        ::tacky::core::storage::op_module_put_text $accountId $::tacky::xmpp::client::chatmail::MODULE $key $value
    }
    method DelOp {key} {
        dict unset St $key
        ::tacky::core::storage::op_module_delete $accountId $::tacky::xmpp::client::chatmail::MODULE $key
    }
    method Put {key value} { $store commit [list [$self PutOp $key $value]] }
    method Del {key} { if {[dict exists $St $key]} { $store commit [list [$self DelOp $key]] } }
    method Keys {pattern} { lsort [dict keys $St $pattern] }
    # A group's row, keyed without case (a room JID's localpart is
    # case-folded; a group id is not): {id name members}, id as the
    # headers spell it.
    # A group's id has a case (chatmail spec: AbC and abc are two groups),
    # which neither a record's key nor a room's address may lose. The record
    # lies under the id's exact escape (jid escape_exact: a capital is \xx),
    # and the room's local part is that escape too (RoomLocal). Until
    # 1.5.0-rc1 both were the id in lower case, so that two ids differing
    # in case were one group: a record written so is still read, for the id
    # it names alone, and its room keeps the address its rows are under.
    method GroupKey {gid} {
        set k group/[jid escape_exact $gid]
        if {[dict exists $St $k]} { return $k }
        set old group/[string tolower $gid]
        if {$old ne $k && [dict getdef [$self Get $old] id ""] eq $gid} { return $old }
        return $k
    }
    method Group {gid} {
        set g [$self Get [$self GroupKey $gid]]
        # The lower-case key of an id without capitals may hold an older
        # record of another id: not this group's.
        if {$g ne "" && [dict getdef $g id $gid] ne $gid} { return "" }
        return $g
    }
    method PutGroup {gid g} {
        if {![dict exists $g id]} { dict set g id $gid }
        # A group stays at the domain it has (GroupDomain).
        if {[dict getdef $g domain ""] eq "" && [set d [$self GroupDomain $gid]] ne ""} { dict set g domain $d }
        $self Put [$self GroupKey $gid] $g
    }
    # The local part of the room of group GID.
    method RoomLocal {gid} {
        if {[$self GroupKey $gid] eq "group/[string tolower $gid]"} { return [string tolower $gid] }
        jid escape_exact $gid
    }
    method GroupId {gid} { dict getdef [$self Group $gid] id $gid }

    method Later {args} {
        set Afters [lmap id $Afters { if {$id ni [tacky::clock after info]} continue; set id }]
        lappend Afters [tacky::clock after idle [list {*}[mymethod {*}$args]]]
    }

    # A peer's Autocrypt state, its keys as bytes.
    method Peer {addr} {
        set st [dict merge [::tacky::xmpp::chatmail::autocrypt state] {name "" mdn "" first_fpr "" accepted_fpr ""} [$self Get peer/$addr]]
        foreach k {public_key gossip_key verified_key} {
            if {[dict get $st $k] ne ""} { dict set st $k [binary decode base64 [dict get $st $k]] }
        }
        return $st
    }
    method SavePeer {addr st} { $store commit [$self PeerOps $addr $st] }
    method PeerOps {addr st} {
        set ops {}
        # A new one past the bound: the least lately seen of those nobody
        # verified and no group needs goes (a stranger's mail makes one).
        if {![dict exists $St peer/$addr]} {
            set all [dict keys $St peer/*]
            if {[llength $all] >= $::tacky::xmpp::client::chatmail::PEERS_MAX} {
                set needed {}
                foreach k [dict keys $St group/*] {
                    foreach m [dict getdef [$self Get $k] members {}] { dict set needed $m 1 }
                }
                set old {}
                foreach k $all {
                    set p [$self Get $k]
                    if {[dict getdef $p verified_key ""] ne "" || [dict exists $needed [string range $k 5 end]]} continue
                    lappend old [list [dict getdef $p last_seen 0] $k]
                }
                foreach o [lrange [lsort -integer -index 0 $old] 0 99] { lappend ops [$self DelOp [lindex $o 1]] }
            }
        }
        # The first key ever seen of them (KnownKey).
        if {[dict getdef $st first_fpr ""] eq "" && [dict get $st public_key] ne ""} {
            set f [Fpr [dict get [$self Peer $addr] public_key]]
            dict set st first_fpr [if {$f ne ""} {string cat $f} else {Fpr [dict get $st public_key]}]
        }
        # The keys kept, by their fingerprints, and their holders' addresses.
        set fprs {}
        foreach k {verified_key public_key gossip_key} {
            if {[dict get $st $k] eq "" || [set f [Fpr [dict get $st $k]]] eq "" || $f in $fprs} continue
            lappend fprs $f
            lappend ops {*}[$self RelayOps $f [dict get $st $k]]
        }
        dict set st fprs $fprs
        foreach k {public_key gossip_key verified_key} {
            if {[dict get $st $k] ne ""} { dict set st $k [binary encode base64 [dict get $st $k]] }
        }
        lappend ops [$self PutOp peer/$addr $st]
        if {[dict size $KeyWait]} { $self KeyMaybe $addr }
        return $ops
    }

    # -- one person, several addresses ------------------------------------
    #
    # A person is a key. A contact here is the address they were first known
    # by; a mail from another one is theirs when it is signed by their key, and
    # by nothing else: an address in a key's list is its holder's claim, good
    # for mailing them and no proof of who writes from it.

    # The contact whose key FPR is, "" for none.
    method Holder {fpr} {
        set w [$self Get who/$fpr]
        if {$w ne "" && [$self HasKey $w $fpr]} {string cat $w}
    }
    # Whom we join by a code with the key FPR, ADDR being one the code names:
    # it is its author's text. "" for nobody.
    method JoinOf {fpr addr} {
        foreach k [concat join/$addr [$self Keys join/*]] {
            set j [$self Get $k]
            if {$j ne "" && [dict get $j fpr] eq $fpr
                    && ($k eq "join/$addr" || $addr in [dict getdef $j addrs {}])} { return [string range $k 5 end] }
        }
        return ""
    }

    # Whose the mail from ADDR signed by FPR is: the contact with that key, or
    # who a code we join by names with it, else ADDR's own.
    method Person {fpr addr} {
        set w [$self Holder $fpr]
        if {$w ne ""} { return $w }
        set w [$self JoinOf $fpr $addr]
        if {$w ne ""} { return $w }
        return $addr
    }
    # Whether FPR is ADDR's key: the verified one, else the one they sign with.
    method HasKey {addr fpr} {
        set st [$self Peer $addr]
        set key [dict get $st verified_key]
        if {$key eq ""} { set key [dict get $st public_key] }
        expr {$key ne "" && [Fpr $key] eq $fpr}
    }
    # ADDR proved to have the key FPR (a mail signed by it, which the domain
    # does not deny).
    method ProvenOps {addr fpr} {
        set w [$self Get who/$fpr]
        if {$w eq $addr || ($w ne "" && [$self HasKey $w $fpr])} { return {} }
        list [$self PutOp who/$fpr $addr]
    }

    # What KEY, of fingerprint FPR, says of its holder's addresses, when it is
    # newer than what we have: its own direct signature, checked by PeerKey.
    method RelayOps {fpr key} {
        set new [Relays $key]
        set old [$self Get relays/$fpr]
        if {$old ne "" && [dict get $new at] <= [dict get $old at]} { return {} }
        if {$old ne "" && [dict get $new addrs] ne [dict get $old addrs]} { $self Later RelaysMoved $fpr }
        list [$self PutOp relays/$fpr $new]
    }
    proc Relays {key} { ::tacky::xmpp::chatmail::autocrypt relays [PeerKey $key] }

    # A member has other addresses: the gateway hears of them.
    method RelaysMoved {fpr} {
        set addr [$self Get who/$fpr]
        if {$addr eq ""} return
        foreach k [$self Keys group/*] {
            set g [$self Get $k]
            if {[dict getdef $g by ""] ne "" || $addr ni [dict getdef $g members {}]} continue
            set room [$self RoomJid [dict get $g id]]
            if {$room ne ""} { $self HintMembers $room [dict get $g members] }
        }
    }

    # The addresses to mail the holder of KEY at, known as ADDR: the list of
    # their key, ADDR first where it is in it; ADDR alone without a list.
    method ReachKey {key addr} {
        if {$key eq ""} { return [list $addr] }
        set r [$self Get relays/[Fpr $key]]
        if {$r eq ""} { set r [Relays $key] }
        set addrs [lsearch -all -inline -not -exact [dict get $r addrs] [$client bare]]
        if {![llength $addrs]} { return [list $addr] }
        if {$addr in $addrs} { set addrs [list $addr {*}[lsearch -all -inline -not -exact $addrs $addr]] }
        return $addrs
    }
    # Where mail to ADDR goes: their key's list only once the key spoke for
    # them (`who`). One a header in the clear, somebody's gossip or a card
    # brought is anybody's, and its list would lead the mail away from them.
    method Reach {addr} {
        set key [dict getdef [::tacky::xmpp::chatmail::autocrypt key [$self Peer $addr]] key ""]
        if {$key eq "" || [$self Get who/[Fpr $key]] ne $addr} { return [list $addr] }
        $self ReachKey $key $addr
    }
    # The addresses of a mail to ADDRS: one of each first.
    method Envelope {addrs} {
        set to {}
        set more {}
        foreach a $addrs {
            set r [$self Reach $a]
            if {[lindex $r 0] ni $to} { lappend to [lindex $r 0] }
            lappend more {*}[lrange $r 1 end]
        }
        foreach a $more {
            if {[llength $to] >= $::tacky::xmpp::client::chatmail::ENVELOPE_MAX} break
            if {$a ni $to} { lappend to $a }
        }
        return $to
    }
    # Whether a key kept here lists ADDR, or ("") lists any.
    method Listed {{addr ""}} {
        foreach k [dict keys $St relays/*] {
            set addrs [dict get [dict get $St $k] addrs]
            if {$addr eq "" ? [llength $addrs] : $addr in $addrs} { return 1 }
        }
        return 0
    }

    # A keyupdate (chatmail core src/keyupdate.rs): the holder of a key tells
    # of new addresses in a mail nobody signed. The one thing such a mail may
    # teach, since the list is signed in the key: the newer addresses of a key
    # we hold already. The key stays as it is here, whatever is left out of
    # that copy or longer in it.
    method KeyUpdate {r} {
        set ac [::tacky::xmpp::chatmail::autocrypt parse [dict get $r autocrypt]]
        if {$ac eq "" || [set key [PeerKey [dict get $ac keydata]]] eq ""} return
        set fpr [Fpr $key]
        if {[$self Get relays/$fpr] eq ""} {
            jlog inform "chatmail: a keyupdate of a key not held here ignored"
            return
        }
        set ops [$self RelayOps $fpr $key]
        if {[llength $ops]} { $store commit $ops }
    }

    # 1 the first time a mail is read for what it teaches: its Message-ID,
    # kept in memory (a restart reads the Dates, which decide anyway).
    method Fresh {msgid} {
        if {$msgid eq ""} { return 1 }
        if {[dict exists $Read $msgid]} { return 0 }
        dict set Read $msgid 1
        if {[dict size $Read] > $::tacky::xmpp::client::chatmail::FRESH_MAX} {
            foreach k [lrange [dict keys $Read] 0 255] { dict unset Read $k }
        }
        return 1
    }

    # ================================================================ addresses

    # XEP-0106: the address in a JID's local part.
    proc Unescape {s} {
        set map {\\20 " " \\22 \" \\26 & \\27 ' \\2f / \\3a : \\3c < \\3e > \\40 @ \\5c \\}
        string map -nocase $map $s
    }
    # A backslash is escaped only where it would read as an escape (XEP-0106 4).
    proc Escape {s} {
        regsub -all -nocase {\\(?=(?:20|22|26|27|2f|3a|3c|3e|40|5c))} $s {\\5c} s
        string map {" " \\20 \" \\22 & \\26 ' \\27 / \\2f : \\3a < \\3c > \\3e @ \\40} $s
    }

    proc Bare {chat} {
        regsub {\?join$} $chat {} chat
        if {[catch {jid norm [jid bare $chat]} b]} { return "" }
        return $b
    }

    # The mail address of a contact JID of a gateway, "" for anything else.
    method AddrOf {jid} {
        set b [Bare $jid]
        if {$b eq "" || [string first @ $b] < 0} { return "" }
        set node [jid username $b]
        if {[string first \\40 [string tolower $node]] < 0} { return "" }
        if {![$self IsGateway [jid domain $b]]} { return "" }
        string tolower [Unescape $node]
    }
    proc JidOf {addr domain} { return "[Escape [string tolower $addr]]@$domain" }

    # A group's id of a room JID of a gateway, "" for anything else.
    method GidOf {jid} {
        set b [Bare $jid]
        if {$b eq ""} { return "" }
        set node [jid username $b]
        if {![$self IsGateway [jid domain $b]]} { return "" }
        # The id the local part stands for, in its one spelling (RoomLocal);
        # a room of before 1.5.0-rc1, whose address is its id in lower
        # case, is known by its record.
        if {[catch {jid unescape_exact $node} id] || [jid escape_exact $id] ne $node
                || ![::tacky::xmpp::chatmail::groups idOk $id]} { return "" }
        set was [dict getdef [$self Get group/$node] id ""]
        if {$was ne "" && [string tolower $was] eq $node} { set id $was }
        # Our rooms are at the account's own gateway; at another one only a
        # group recorded there (GroupDomain).
        set d [jid domain $b]
        set home [$self Home]
        if {$home ne "" && $d ne $home} {
            if {[$self Group $id] eq "" || [$self GroupDomain $id] ne $d} { return "" }
        }
        return $id
    }

    # ================================================================ gateways

    method IsGateway {domain} {
        if {$domain eq "" || [catch {jid norm $domain} d]} { return 0 }
        set v [dict getdef $Gw $d ""]
        # (The answer may be at hand: another module asked.)
        if {$v eq ""} { $self Disco $d; set v [dict getdef $Gw $d ""] }
        expr {$v eq "1"}
    }

    method Disco {domain} {
        if {[dict getdef $Gw $domain ""] ne ""} return
        # Only a service of our own server's domain is asked by itself;
        # others come from the server's items.
        set mine [jid domain [$client bare]]
        if {$domain eq $mine || ![string match *.$mine $domain]} {
            dict set Gw $domain 0
            return
        }
        if {!$Live} return
        dict set Gw $domain asked
        if {[catch {::tacky::disco::ask $client $domain [$self Cb OnDisco $domain]}]} { dict unset Gw $domain }
    }

    method OnDisco {domain stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            # No answer says nothing of the domain: asked again when next
            # named.
            if {[dict getdef $Gw $domain ""] eq "asked"} { dict unset Gw $domain }
            return
        }
        $self GatewaySaid $domain [expr {$::tacky::xmpp::client::chatmail::NS in [xsearch $stanza query feature -gather @var]}]
    }

    method OnServices {args} {
        set listed {}
        foreach svc [dict getdef $args -services {}] {
            set d [jid norm [dict get $svc jid]]
            if {$::tacky::xmpp::client::chatmail::NS in [dict getdef $svc features {}]} {
                $self GatewaySaid $d 1
                lappend listed $d
            } elseif {[dict getdef $Gw $d ""] eq "1" && [llength [dict getdef $svc features {}]]} {
                $self GatewaySaid $d 0
            }
        }
        $self ChooseHome [lsort -unique $listed]
        if {[llength [dict getdef $args -services {}]]} { set Served 1 }
        $self SubscribesAgain
    }

    # -- the account's own gateway ----------------------------------------
    #
    # A domain is a mail gateway when it says the feature: one our server
    # lists, or a name under our server's domain that a chat names (Disco).
    # That makes its contacts mail chats and its <mail/>s mail, and no more.
    # The account's OWN gateway is the one its own server lists (disco#items)
    # with the feature: it alone is where our rooms, joins and invites are,
    # and where hints about us go (our key, a room's members, name and
    # picture, a contact's name, the prefs). With two listed the choice is
    # made once, the first by name, and kept (module_state `home`) for as
    # long as the server lists it; `status` says it. A group keeps the
    # domain its record names (GroupDomain).
    method Home {} {
        set h [$self Get home]
        if {$h ne "" && [dict getdef $Gw $h ""] eq "1"} { return $h }
        return ""
    }

    # LISTED: the gateways our server's list names now.
    method ChooseHome {listed} {
        set h [$self Get home]
        if {$h ne "" && ($h in $listed || ![llength $listed])} return
        if {![llength $listed]} return
        set h [lindex $listed 0]
        $self Put home $h
        jlog inform "chatmail: the account's gateway is $h"
        if {[$client ox fingerprint] ne ""} { $self Hint $h [j key -ns $::tacky::xmpp::client::chatmail::NS] }
        $self StampGroups
    }

    # The domain the room of group GID is at: the one its record names; for
    # a record of before 1.5.0-rc1, which names none, the gateway a chat
    # of it is kept under; else the account's own, or FALLBACK while that
    # is not known.
    method GroupDomain {gid {fallback ""}} {
        set g [$self Group $gid]
        if {[dict getdef $g domain ""] ne ""} { return [dict get $g domain] }
        set home [$self Home]
        if {$g ne ""} {
            set local [$self RoomLocal $gid]
            foreach d [list {*}[if {$home ne ""} {list $home}] {*}[$self Gateways]] {
                foreach chat [list $local@$d $local@$d?join] {
                    if {![catch {$client message messagestore hasChat $chat} has] && $has} { return $d }
                }
            }
        }
        if {$home ne ""} { return $home }
        return $fallback
    }

    # Every group's record names its domain, once it can be told.
    method StampGroups {} {
        foreach k [$self Keys group/*] {
            set g [$self Get $k]
            if {[dict getdef $g domain ""] ne "" || ![dict exists $g id]} continue
            set d [$self GroupDomain [dict get $g id]]
            if {$d ne ""} { $self Put $k [dict replace $g domain $d] }
        }
    }

    # What DOMAIN's disco#info says of it, kept: a chat there is known for
    # a mail chat before the next session has asked again.
    method GatewaySaid {domain is} {
        dict set Gw $domain $is
        if {$is && [$self Get gw/$domain] eq ""} {
            $self Put gw/$domain 1
            # What was filed of its chats while the module was off.
            $self Del old
            $self Later OpenOld
        }
        if {!$is} { $self Del gw/$domain }
        $self EarlyOver $domain
    }

    # Every domain known as a mail gateway, the account's own first.
    method Gateways {} {
        set out {}
        set home [$self Home]
        if {$home ne ""} { lappend out $home }
        foreach d [lsort [dict keys $Gw]] {
            if {[dict get $Gw $d] eq "1" && $d ne $home} { lappend out $d }
        }
        return $out
    }

    # Rule 1: a stanza with a <mail/> is the gateway's when its sender's
    # domain is a gateway's -- or, for our own copy, its addressee's.
    method FromGateway {stanza} {
        set peer [xsearch $stanza -get @from]
        if {[$self OwnStanza $stanza]} { set peer [xsearch $stanza -get @to] }
        if {$peer eq "" || [catch {jid domain $peer} d]} { return 0 }
        $self IsGateway $d
    }
    method OwnStanza {stanza} {
        set from [xsearch $stanza -get @from]
        expr {$from ne "" && ![catch {jid norm [jid bare $from]} f] && $f eq [$client bare]}
    }

    method IsMailChat {chat} {
        expr {[$self AddrOf $chat] ne "" || [$self GidOf $chat] ne ""}
    }

    method Routes {chat} { expr {[$self IsMailChat $chat] || [$self Undecided $chat]} }

    # Whether CHAT may be a mail gateway's contact whose domain has not
    # answered yet (a moment after the first sign-in, before the server's
    # services or the domain itself said what it is): an address in the
    # local part, at a domain under the account's own that is neither known
    # as a gateway nor as none. Nothing is written to it meanwhile: as an
    # ordinary message it would leave in the clear (Writable).
    method Undecided {chat} {
        set b [Bare $chat]
        if {$b eq "" || [string first @ $b] < 0} { return 0 }
        if {[string first \\40 [string tolower [jid username $b]]] < 0} { return 0 }
        set d [jid domain $b]
        set mine [jid domain [$client bare]]
        if {$d eq $mine || ![string match *.$mine $d]} { return 0 }
        # Asked now, if it never was.
        $self IsGateway $d
        expr {[dict getdef $Gw $d ""] in {"" asked}}
    }

    # A <message/> of ours to a mail chat goes only as this module wrote it
    # (client.tcl write): one with a <mail/>.
    method Passes {stanza} { expr {[MailNode $stanza] ne ""} }

    # A contact whose key SecureJoin verified is no stranger (IsStranger),
    # though no roster names them yet; nor one the gateway says is ours
    # (NoteContact).
    method Vouches {bare} {
        if {$Turned ne "" && $bare eq $Turned} { return 1 }
        set addr [$self AddrOf $bare]
        expr {$addr ne "" && ([dict getdef [$self Get peer/$addr] verified_key ""] ne ""
            || [$self Get contact/$addr] ne "")}
    }

    # What the gateway says of a live mail's sender (<mail contact='true'/>,
    # since 1.5.0-rc2: nothing for a stranger, and from an older gateway),
    # kept: the mail once opened, a receipt, a call are judged by the
    # address alone. An archived mail is judged by its own word and changes
    # nothing here.
    # A server hands over what it kept at the sign-in before the domain has
    # said what it is: the word of such a sender (Undecided) waits for that
    # (Early, EarlyOver).
    method NoteContact {stanza mail} {
        set jid [Bare [xsearch $stanza -get @from]]
        set is [expr {[xsearch $mail -get @contact] in {true 1}}]
        set addr [$self AddrOf $jid]
        if {$addr eq ""} {
            if {[$self Undecided $jid] && ($is || [dict exists $Early $jid])
                    && ([dict size $Early] < $::tacky::xmpp::client::chatmail::EARLY_MAX || [dict exists $Early $jid])} {
                dict set Early $jid $is
                $self EarlySoon
            }
            return
        }
        $self ContactIs $jid $addr $is
    }
    method ContactIs {jid addr is} {
        if {$is == ([$self Get contact/$addr] ne "")} return
        if {!$is} { $self Del contact/$addr; return }
        $self Put contact/$addr 1
        $self Del ask/$addr
        # What was dropped while they were a stranger.
        if {[$client message StrangerDropped has $jid]} { $client message AskDropped $jid }
    }

    # bare JID -> 1|0, what was said of them before their domain was known.
    variable Early {}
    # Whether the server's services, or EARLY_MS without them, were seen in
    # this session: which gateway is the account's own is known then, or
    # that none is.
    variable Served 0
    variable EarlyTimer ""
    method EarlySoon {} {
        if {$EarlyTimer ne ""} return
        set EarlyTimer [tacky::clock after $::tacky::xmpp::client::chatmail::EARLY_MS [mymethod EarlyEnd]]
        lappend Afters $EarlyTimer
    }
    method EarlyEnd {} {
        set EarlyTimer ""
        set Served 1
        set Early {}
        $self SubscribesAgain
    }
    # DOMAIN said what it is: what waited for that is taken, or forgotten,
    # and the requests are judged again.
    method EarlyOver {domain} {
        dict for {jid is} $Early {
            if {[jid domain $jid] ne $domain} continue
            dict unset Early $jid
            set addr [$self AddrOf $jid]
            if {$addr ne ""} { $self ContactIs $jid $addr $is }
        }
        $self SubscribesAgain
    }

    # A mail of a stranger's was dropped (since 1.5.0-rc2). The gateway asks
    # nothing on a stranger's behalf, so the question is made here, of the
    # first mail: a contact request as anybody's (roster StrangerAsks), once
    # a sender -- refused, it is not asked again -- and once the sync that
    # brought the mail is over, which may show that we wrote to them.
    # ask/<addr> {state wait|open|done nick N}; an open one is told again
    # once a start of the app, and where that runs on, once a day: at a
    # sign-in or with their next mail, whichever comes first after it.
    method AskAbout {stanza} {
        set addr [$self AddrOf [xsearch $stanza -get @from]]
        if {$addr eq ""} return
        if {[set known [$self Get ask/$addr]] ne ""} {
            if {[dict get $known state] eq "open"} { $self Later AskNow open }
            return
        }
        # Past the day's share nothing is kept of them: their next mail, once
        # there is room again, asks.
        set now [tacky::clock seconds]
        set ats [lsort -integer -index 0 [lmap k [$self Keys ask/*] { list [dict getdef [$self Get $k] at 0] $k }]]
        set today 0
        foreach a $ats { if {[lindex $a 0] > $now - 86400} { incr today } }
        if {$today >= $::tacky::xmpp::client::chatmail::ASKED_PER_DAY} {
            jlog debug "chatmail: $today strangers asked about in a day, $addr is not"
            return
        }
        foreach a [lrange $ats 0 end-[expr {$::tacky::xmpp::client::chatmail::ASKED_MAX - 1}]] { $self Del [lindex $a 1] }
        $self Put ask/$addr [dict create state wait at $now nick [string range [string trim \
            [xsearch $stanza nick -ns http://jabber.org/protocol/nick -get body]] 0 127]]
        $self Later AskNow wait
    }
    method AskNow {state args} {
        if {!$Live} return
        foreach k [$self Keys ask/*] {
            set a [$self Get $k]
            if {[dict get $a state] ne $state} continue
            set addr [string range $k 4 end]
            set jid [$self ContactJid $addr]
            if {$jid eq "" || ($state eq "wait" && [$client message Quiet $jid])} continue
            # Written to, a contact by now, or strangers are let in.
            if {![$self KeptOut $addr]} { $self Del $k; continue }
            set told ::tacky::xmpp::client::chatmail::AskTold([jid norm [jid bare [$client cget -jid]]]\n$addr)
            set now [tacky::clock seconds]
            if {$state eq "open" && [info exists $told] && $now - [set $told] < 86400} continue
            set $told $now
            if {$state eq "wait"} { $self Put $k [dict replace $a state open] }
            $client roster StrangerAsks $jid [dict get $a nick]
        }
    }
    # Whether the stranger's mail just opened is their own word to us, not
    # one in a group of ours: a member's that could not be read may be that.
    method Theirs {fellow} {
        expr {!$fellow || ($OpenedGid ne "?" && ($OpenedGid eq "" || [$self Group $OpenedGid] eq ""))}
    }
    # The user refused BARE (roster deny).
    method OnRefused {args} { $self Refused [dict get $args -jid] }
    method Refused {bare} {
        set addr [$self AddrOf $bare]
        if {$addr eq "" || [set a [$self Get ask/$addr]] eq ""} return
        $self Put ask/$addr [dict replace $a state done]
    }

    # The JIDs of those a locked device may tell of (client.tcl
    # CallInboxHints): the contacts Vouches knows, and the members of our
    # groups, whose mail comes as theirs and names no group outside.
    method Familiar {} {
        set home [$self Home]
        if {$home eq ""} { return {} }
        set out {}
        foreach k [$self Keys contact/*] { lappend out [string range $k 8 end] }
        foreach k [$self Keys peer/*] {
            if {[dict getdef [$self Get $k] verified_key ""] ne ""} { lappend out [string range $k 5 end] }
        }
        foreach k [$self Keys group/*] {
            set g [$self Get $k]
            if {[dict getdef $g by ""] eq ""} { lappend out {*}[dict getdef $g members {}] }
        }
        lmap a [lsort -unique $out] {
            if {$a eq [$client bare]} continue
            JidOf $a $home
        }
    }

    # ================================================================ session

    method OnReady {args} {
        set Live 1
        # Every domain asked again as it is next named; the ones known stay.
        dict for {d v} $Gw { if {$v ne "1"} { dict unset Gw $d } }
        if {![catch {$client search services} svcs]} { catch {$self OnServices -services $svcs} }
        $self Prune
        $self Later AskNow open
        $self Later ReadWaits
        $self Later RetryWaiting
        $self Later ReadOut
        $self Later OpenOld
    }
    method OnDown {args} {
        set Live 0
        set Served 0
        set OldMembers {}
        if {$OldQuery ne ""} { catch {$client mam cancel $OldQuery} }
        set OldQuery ""
        set OldRuns 0
    }

    # The account's key made, taken from a sibling, restored or published:
    # the gateways read PEP again, and what came before this device had the
    # key is opened.
    method OnKeyState {args} {
        set said [list [dict getdef $args -state ""] [$client ox fingerprint]]
        if {$said eq $KeySaid} return
        set KeySaid $said
        if {[lindex $said 1] eq ""} return
        if {[lindex $said 0] eq "ready"} {
            if {[set d [$self Home]] ne ""} { $self Hint $d [j key -ns $::tacky::xmpp::client::chatmail::NS] }
        }
        $self Later RetryWaiting
        $self Later OpenOld
    }
    variable KeySaid {}

    # ---------------------------------------------- mail filed while the module was off

    # A device that reads the archive with this module off files a mail of
    # a contact as the notice of an encryption it cannot read (the gateway
    # names OpenPGP beside the mail; omemo.tcl SynthesiseUnreadable, which
    # keeps the <mail/>; OpenPGP's own walk over such notices leaves a
    # mail's alone, openpgp.tcl OpenRow), and files nothing of the account's own
    # mails. Once the module is on and the key here, chat by chat, only in
    # a chat at a gateway:
    #
    # First the chat's archive is read again from its oldest notice on
    # (message FileAgain), which brings the account's own mails of that
    # time: first, because whom the account wrote to is what makes a
    # contact's key known (KnownKey), and a reaction needs the mail it is to,
    # as it was for a device that read both in order. OLD_ASKS_CHAT pages of
    # it, then the notices up to there are opened and the next chat has its
    # turn, the rest of this one coming after them; OLD_ASKS_MAX pages in a
    # session. How far each was read is kept (`oldpos`), so that the next
    # session goes on from there and it ends: a page's place once what the
    # page is needed for is opened, so that a walk cut off between the two,
    # with the stream or the process, reads it again. The pages also give the
    # envelope of a notice filed by a version that did not keep it (before
    # 1.5.0 final). Then each notice is opened where it stands, as a
    # placeholder of ours is (Reopen), the oldest first, so that a change
    # comes after what it changes, OLD_SLICE a turn. Told as history: no
    # alert, and a call that is over is a row that rings nothing. One whose
    # start is younger than its ring rings, as from a catch-up: it is going on.
    #
    # The store's entry `old` is `done` once all were gone through; turning
    # the module off takes it away (Off), a gateway newly found too. A chat
    # whose domain has not said yet what it is, or whose archive did not
    # answer, is left for the next sign-in.
    variable OldChats {}
    variable OldChat ""
    variable OldRows {}
    # The archive's ids of the chat's notices with no envelope, and the
    # stanzas the pages had for them.
    variable OldNeed {}
    variable OldFound {}
    variable OldRuns 0
    variable OldLeft 0
    variable OldAsks 0
    # The pages of this turn of the chat; up to when it was read (our clock,
    # "" to its end).
    variable OldTurnAsks 0
    variable OldUpTo 0
    # The place to keep once the notices up to it are gone through. {CHAT
    # place} of the chats one of whose notices is to be tried again: the place
    # this walk goes on from, the kept one standing.
    variable OldAt ""
    variable OldHeld {}
    variable OldQuery ""

    method OpenOld {} {
        if {$OldRuns || !$Live || ![$self CanOpen] || [$self Get old] eq "done"} return
        set OldRuns 1
        set OldLeft 0
        set OldAsks 0
        set OldHeld {}
        set OldChats {}
        set undecided 0
        # The notices alone: no placeholder of ours (RetryWaiting's), which
        # the store would add for an element's name; \x01 is in none.
        foreach {chat ts} [$client message messagestore foreignRows $::tacky::xmpp::client::chatmail::NS_OX \
                $::tacky::xmpp::client::ox::FOREIGN_GLOB \x01] {
            if {[dict exists $OldChats $chat]} {
                dict lappend OldChats $chat $ts
            } elseif {[$self IsMailChat $chat]} {
                dict set OldChats $chat [list $ts]
            } elseif {[$self Undecided $chat]} {
                set OldLeft 1
            }
        }
        # The chats still to be read, and the notices of one that was not all
        # read; those read to the end keep what did not open.
        dict for {chat at} [$self Get oldpos] {
            if {$at eq "done"} { dict unset OldChats $chat } else {
                set ts [dict getdef $OldChats $chat {}]
                dict unset OldChats $chat
                dict set OldChats $chat $ts
            }
        }
        if {[dict size $OldChats]} { jlog inform "chatmail: opening what was filed while the module was off, [dict size $OldChats] chat(s)" }
        $self OldNext
    }

    # A step of the walk: an error ends it, and the next sign-in starts it
    # again where it was. Its text alone is logged: a trace quotes the opened
    # mail.
    method OldStep {step args} {
        if {[catch {$self $step {*}$args} err]} {
            jlog error "chatmail: opening what was filed while the module was off stopped: $err"
            set OldRuns 0
        }
    }

    # The next chat: its archive from the oldest notice on, or from where it
    # was read to.
    method OldNext {} {
        if {!$OldRuns} return
        set OldNeed {}
        set OldFound {}
        if {$Live && [dict size $OldChats] && $OldAsks >= $::tacky::xmpp::client::chatmail::OLD_ASKS_MAX} {
            set OldLeft 1
            set OldChats {}
        }
        if {!$Live || ![dict size $OldChats]} {
            set OldRuns 0
            if {$Live && !$OldLeft} {
                $self Del oldpos
                $self Del oldbad
                $self Put old done
            }
            return
        }
        set OldTurnAsks 0
        set OldUpTo 0
        set OldChat [lindex [dict keys $OldChats] 0]
        set OldRows [dict get $OldChats $OldChat]
        dict unset OldChats $OldChat
        foreach ts $OldRows {
            set row [$client message messagestore rowAt $OldChat $ts]
            if {$row eq "" || [OldEnvelope $row] ne ""} continue
            foreach col {server_id origin_id own_id wire_id} {
                if {[set id [dict getdef $row $col ""]] ne ""} { dict set OldNeed $id 1 }
            }
        }
        set at [dict getdef [dict merge [$self Get oldpos] $OldHeld] $OldChat ""]
        if {$at eq ""} { set at [dict create from [expr {[lindex $OldRows 0] - 60000000}] after ""] }
        $self OldAsk $at
    }
    method OldPos {at} {
        if {[dict exists $OldHeld $OldChat]} {
            dict set OldHeld $OldChat $at
            return
        }
        $self Put oldpos [dict replace [$self Get oldpos] $OldChat $at]
    }
    # The stanza a notice's ROW keeps, when a mail's envelope is in it.
    proc OldEnvelope {row} {
        set raw [dict get $row raw_xml]
        if {[string first <mail $raw] < 0
                || [catch {lindex [dict get [::tacky::core::xml::parse "<w xmlns='jabber:client'>$raw</w>"] children] 0} node]
                || [MailNode $node] eq ""} { return "" }
        return $node
    }
    # AT: {from TS after ID}, the archive's id to go on after, else the time
    # (our clock) to start from.
    method OldAsk {at} {
        if {!$Live} {
            set OldLeft 1
            $self Later OldStep OldNext
            return
        }
        incr OldAsks
        incr OldTurnAsks
        set from [if {[dict get $at after] ne ""} {list -after [dict get $at after]} else {
            list -start [FormatTimestampISO [$client message ToServerClock [dict get $at from]]]
        }]
        set OldQuery [$client mam query -with $OldChat {*}$from -max 100 -command [$self Cb OldStep OldPage $at]]
    }
    method OldPage {at page} {
        set OldQuery ""
        if {!$OldRuns} return
        if {[dict getdef $page error 0]} {
            # The archive has that message no more: from the time, once.
            if {[dict get $at after] ne "" && [dict getdef $page error_condition ""] eq "item-not-found"} {
                $self OldAsk [dict replace $at after ""]
                return
            }
            set OldLeft 1
            $self Later OldStep OldNext
            return
        }
        if {[dict size $OldNeed]} {
            foreach r [dict get $page messages] {
                set fwd [lindex [xsearch $r forwarded -ns urn:xmpp:forward:0] 0]
                if {$fwd eq ""} continue
                set node [$client ingressAddresses [lindex [xsearch $fwd message] 0]]
                if {$node eq "" || [MailNode $node] eq ""} continue
                set ids [list [xsearch $node -get @id] [xsearch $node origin-id -ns urn:xmpp:sid:0 -get @id] [xsearch $r -get @id]]
                foreach id $ids {
                    if {$id eq "" || ![dict exists $OldNeed $id]} continue
                    foreach i $ids { if {$i ne ""} { dict set OldFound $i $node } }
                    break
                }
            }
        }
        if {[catch {$client message FileAgain $OldChat $page} n]} {
            jlog error "chatmail: a page of the archive read again was not filed: $n"
            set OldLeft 1
            set n 0
        }
        if {$n} { $client message OpenedSome $OldChat $n }
        set last [dict getdef $page last ""]
        if {[dict getdef $page complete 1] || $last eq ""} {
            set OldUpTo ""
            set OldAt done
            $self Later OldStep OldSlice
            return
        }
        # Where it was read to, by the time too, should the id go.
        foreach r [dict get $page messages] {
            set stamp [ParseTimestamp [xsearch $r forwarded -ns urn:xmpp:forward:0 delay -ns urn:xmpp:delay -get @stamp]]
            if {$stamp ne ""} { set OldUpTo [expr {max($OldUpTo, [$client message FromServerClock $stamp])}] }
        }
        set at [dict create from [expr {max([dict get $at from], $OldUpTo)}] after $last]
        set OldAt $at
        # With every envelope in its row the pages are not needed again.
        if {![dict size $OldNeed]} { $self OldPos $at }
        if {$OldTurnAsks >= $::tacky::xmpp::client::chatmail::OLD_ASKS_CHAT
                || $OldAsks >= $::tacky::xmpp::client::chatmail::OLD_ASKS_MAX} {
            # What stands up to here; the rest when its turn comes again.
            dict set OldChats $OldChat [lmap ts $OldRows { if {$ts <= $OldUpTo} continue; set ts }]
            set OldRows [lmap ts $OldRows { if {$ts > $OldUpTo} continue; set ts }]
            $self Later OldStep OldSlice
        } else {
            $self OldAsk $at
        }
    }

    # The chat's notices, a few.
    method OldSlice {} {
        if {!$OldRuns} return
        set said 0
        foreach ts [lrange $OldRows 0 [expr {$::tacky::xmpp::client::chatmail::OLD_SLICE - 1}]] {
            if {[catch {incr said [$self OpenOldRow $OldChat $ts]} err]} {
                jlog error "chatmail: a mail filed while the module was off was not opened: $err"
                set bad [$self Get oldbad]
                set n [expr {[dict getdef $bad [list $OldChat $ts] 0] + 1}]
                $self Put oldbad [dict replace $bad [list $OldChat $ts] $n]
                if {$n < $::tacky::xmpp::client::chatmail::OLD_TRIES} {
                    set OldLeft 1
                    dict set OldHeld $OldChat $OldAt
                }
            }
        }
        if {$said} { $client message OpenedSome $OldChat $said }
        set OldRows [lrange $OldRows $::tacky::xmpp::client::chatmail::OLD_SLICE end]
        if {[llength $OldRows]} {
            $self Later OldStep OldSlice
            return
        }
        $self OldPos $OldAt
        $self Later OldStep OldNext
    }

    # The notice at TS of CHAT: how many messages it is now (0, 1). One
    # with no envelope anywhere stays the notice it is.
    method OpenOldRow {chat ts} {
        set row [$client message messagestore rowAt $chat $ts]
        if {$row eq "" || [dict get $row encryption] ne "unreadable:$::tacky::xmpp::client::chatmail::NS_OX"} { return 0 }
        set stanza [OldEnvelope $row]
        if {$stanza eq ""} {
            foreach col {server_id origin_id own_id wire_id} {
                set id [dict getdef $row $col ""]
                if {$id ne "" && [dict exists $OldFound $id]} { set stanza [dict get $OldFound $id]; break }
            }
        }
        if {$stanza eq "" || ![$self FromGateway $stanza] || ![$self IsEncrypted [MailNode $stanza]]
                || [$self ChatOf $stanza] ne $chat} { return 0 }
        dict set stanza archived 1
        set node [$self Open $stanza [list archive $ts $chat "" server $ts]]
        $client message messagestore foreignWaits $chat $ts $::tacky::xmpp::client::chatmail::NS_OX
        expr {[$client message OpenWaiting $chat $ts $node 0] == 2}
    }

    # The placeholders read again (a key that came, a fetch that failed),
    # oldest first (a correction after what it corrects), a few at a time.
    # Of more than RETRY_MAX the newest half of that, and the next of the
    # older ones, from where the last time ended (`turn`).
    method RetryWaiting {{rows -}} {
        if {$rows eq "-"} {
            if {!$Live || ![$self CanOpen]} return
            set max $::tacky::xmpp::client::chatmail::RETRY_MAX
            set read [list $client message messagestore waitingRows]
            set rows [{*}$read [expr {$max + 1}]]
            if {[llength $rows] > $max} {
                set half [expr {$max / 2}]
                set rows [lrange $rows 0 $half-1]
                set under [dict get [lindex $rows end] timestamp]
                set older [{*}$read $half [expr {min($under, [$self Get turn $under])}]]
                # The end of them was reached: from the newest again.
                if {![llength $older]} { set older [{*}$read $half $under] }
                if {[llength $older]} { $self Put turn [dict get [lindex $older end] timestamp] }
                lappend rows {*}$older
            }
            set rows [lreverse $rows]
        }
        foreach r [lrange $rows 0 9] {
            if {[catch {::tacky::core::xml::parse [dict get $r raw_xml]} stanza] || [MailNode $stanza] eq ""} continue
            dict set stanza archived 1
            if {![$self AskAgain [dict get $r chat_jid] [dict get $r timestamp] $stanza]} continue
            if {[catch {$self Reopen [dict get $r chat_jid] [dict get $r timestamp] $stanza} err]} {
                # The trace would quote the opened mail.
                jlog error "chatmail: a mail that waited was not opened: $err"
            }
        }
        set rows [lrange $rows 10 end]
        if {[llength $rows]} { $self Later RetryWaiting $rows }
    }

    # Whether the placeholder at CHAT TS is read again now. One whose
    # ciphertext is here always is, and one held for its group (LetGo bounds
    # those); a fetch is made at LATE_*'s times, counted anew under another
    # key of ours, and not while one of the same url runs.
    method AskAgain {chat ts stanza} {
        set mail [MailNode $stanza]
        set url [xsearch $mail encrypted -get @url]
        if {$url eq "" || [dict exists $St held/[xsearch $mail -get @id]]} { return 1 }
        if {[dict exists $Fetching $url]} { return 0 }
        set k "late/$ts $chat"
        set now [tacky::clock seconds]
        set fpr [$client ox fingerprint]
        set l [$self Get $k]
        if {$l eq "" || [dict get $l fpr] ne $fpr} { set l [dict create n 0 at 0 fpr $fpr] }
        set n [dict get $l n]
        if {$n >= $::tacky::xmpp::client::chatmail::LATE_FREE} {
            set gap [expr {min($::tacky::xmpp::client::chatmail::LATE_GAP_MAX_S,
                $::tacky::xmpp::client::chatmail::LATE_GAP_S << min(20, $n - $::tacky::xmpp::client::chatmail::LATE_FREE))}]
            if {$now >= [dict get $l at] && $now < [dict get $l at] + $gap} { return 0 }
        }
        if {$n >= $::tacky::xmpp::client::chatmail::LATE_TRIES} {
            $self OpenHeld $chat $ts $stanza [$self Unreadable $stanza "the message could not be fetched"]
            return 0
        }
        $self Put $k [dict create n [expr {$n + 1}] at $now fpr $fpr]
        return 1
    }

    method Reopen {chat ts stanza} {
        set ctx [list archive $ts $chat "" server $ts]
        $self OpenHeld $chat $ts $stanza [$self Open $stanza $ctx]
    }
    # The placeholder of STANZA, NODE what it opened to: waited for no more
    # when it did.
    method OpenHeld {chat ts stanza node} {
        if {[$client message OpenWaiting $chat $ts $node]} {
            $self Del held/[xsearch [MailNode $stanza] -get @id]
            $self Del "late/$ts $chat"
        }
    }

    method CanOpen {} {
        expr {$Crypto && ![catch {$client ox secret} s] && $s ne ""}
    }

    method Prune {} {
        set now [tacky::clock seconds]
        # Of rows that are gone.
        foreach k [$self Keys late/*] {
            if {[dict get [$self Get $k] at] + 90 * 86400 < $now} { $self Del $k }
        }
        $self LetGo
        # Keys no contact has any more.
        set held {}
        foreach k [dict keys $St peer/*] { foreach f [dict getdef [$self Get $k] fprs {}] { dict set held $f 1 } }
        foreach k [concat [$self Keys relays/*] [$self Keys who/*]] {
            if {![dict exists $held [string range $k [string first / $k]+1 end]]} { $self Del $k }
        }
        foreach k [$self Keys invite/*] {
            if {[dict getdef [$self Get $k] expires 0] < $now} { $self Del $k }
        }
        foreach k [$self Keys offer/*] {
            if {[dict getdef [$self Get $k] at 0] + $::tacky::xmpp::client::chatmail::INVITE_TTL < $now} { $self Del $k }
        }
        foreach k [$self Keys join/*] {
            if {[dict getdef [$self Get $k] at 0] + $::tacky::xmpp::client::chatmail::INVITE_TTL < $now} {
                # A join nobody answered in its time is over, and said so.
                set j [$self Get $k]
                $self Del $k
                $self Later SubscribesAgain
                catch {
                    $client emit chatmail <SecureJoin> -jid [$self ContactJid [string range $k 5 end]] -step failed \
                        -role joiner -group [dict getdef $j gid ""] -reason expired
                }
            }
        }
    }

    # A group's mail (its ciphertext SIZE bytes) whose signer nobody known
    # named a member yet: anybody with a key can send one, so what waits is
    # bounded. LetGo once its row is filed. 1 when it may wait: one mail a
    # Message-ID, which the sender chooses, the others would be counted by
    # nothing.
    method Hold {stanza ctx size} {
        set id [xsearch [MailNode $stanza] -get @id]
        if {$id eq ""} { return 0 }
        set chat [lindex $ctx 2]
        if {$chat eq ""} {
            set chat [$self ChatOf $stanza]
            if {[xsearch $stanza -get @type] eq "groupchat"} { append chat ?join }
        }
        set from [string tolower [xsearch [MailNode $stanza] -get @from]]
        # The same mail read again, or come again (live and from the archive);
        # of another sender or size, or in another chat, it is another one.
        if {[dict exists $St held/$id]} {
            set h [$self Get held/$id]
            return [expr {[dict get $h chat] eq $chat && [dict getdef $h from ""] eq $from
                && [dict get $h size] == $size}]
        }
        $self Put held/$id [dict create chat $chat from $from size $size at [tacky::clock microseconds]]
        $self Later LetGo
        return 1
    }

    # The oldest given up until the bounds hold, each sender's own first, the
    # newest never for its size: the row stays the notice, the mail is still
    # in the archive.
    method LetGo {} {
        set held [lsort -integer -index 0 [lmap k [$self Keys held/*] { list [dict get [$self Get $k] at] $k }]]
        set oldest [expr {[tacky::clock microseconds] - $::tacky::xmpp::client::chatmail::HELD_DAYS * 86400000000}]
        set of {}
        set all {}
        foreach h $held {
            lassign $h at k
            if {$at < $oldest} { $self GiveUp $k } else { dict lappend of [dict getdef [$self Get $k] from ""] $k }
        }
        dict for {from keys} $of {
            lappend all {*}[$self LetGoOf $keys $::tacky::xmpp::client::chatmail::HELD_MAX_SENDER \
                $::tacky::xmpp::client::chatmail::HELD_BYTES_SENDER]
        }
        $self LetGoOf [lmap h $held { if {[lindex $h 1] ni $all} continue; lindex $h 1 }] \
            $::tacky::xmpp::client::chatmail::HELD_MAX $::tacky::xmpp::client::chatmail::HELD_BYTES
    }
    # Of the mails KEYS, oldest first, the ones left when at most MAX and BYTES
    # are kept.
    method LetGoOf {keys max bytes} {
        set size 0
        foreach k $keys { incr size [dict get [$self Get $k] size] }
        while {[llength $keys] > $max || ($size > $bytes && [llength $keys] > 1)} {
            set keys [lassign $keys k]
            incr size -[dict get [$self Get $k] size]
            $self GiveUp $k
        }
        return $keys
    }

    # The placeholder of the mail KEY (held/<msgid>) waits no more: its notice
    # alone is kept.
    method GiveUp {key} {
        set chat [dict get [$self Get $key] chat]
        $self Del $key
        set row [$client message messagestore rowByTarget $chat [string range $key 5 end]]
        if {$row eq "" || [dict get $row unreadable] ne "waiting"} return
        set xml ""
        if {![catch {::tacky::core::xml::parse [dict get $row raw_xml]} st]} {
            dict set st children [lmap c [dict get $st children] {
                if {[dict getdef $c ns ""] eq $::tacky::xmpp::client::chatmail::NS} continue
                set c
            }]
            set xml [::tacky::core::xml::write [dict replace $st ns [StanzaNs $st]]]
        }
        $client message messagestore waitingOver $chat [dict get $row timestamp] unreadable:urn:xmpp:openpgp:0 $xml
        $client message EmitMessagePatch $chat [dict get $row timestamp]
    }

    method Hint {to payload {cmd ""}} {
        if {!$Live} return
        $client iq request -type set -to $to -payload $payload \
            -command [if {$cmd eq ""} {$self Cb OnHinted $to} else {string cat $cmd}]
    }
    method OnHinted {to stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            jlog inform "chatmail: a hint to $to was refused: [stanza_error_text $stanza]"
        }
    }

    # ================================================================ receiving

    proc MailNode {stanza} {
        xsearch $stanza mail -ns $::tacky::xmpp::client::chatmail::NS -get node
    }

    # The outer headers of a <mail/>: a dict of lower-cased names (the
    # first of each) and the Autocrypt-Gossip list apart.
    proc OuterHeaders {mail} {
        set h {}
        set ac 0
        foreach n [xsearch $mail header -gather node] {
            set name [string tolower [xsearch $n -get @name]]
            if {$name eq "autocrypt"} { incr ac }
            if {$name eq "" || [dict exists $h $name]} continue
            dict set h $name [xsearch $n -get body]
        }
        # Autocrypt Level 1 2.1: several Autocrypt headers, none counts.
        if {$ac > 1} { dict unset h autocrypt }
        return $h
    }

    proc RfcTime {s} {
        if {[catch {clock scan $s -format "%Y-%m-%dT%H:%M:%SZ" -timezone :UTC} t]
                && [catch {clock scan [regsub {\.[0-9]+} $s ""] -format "%Y-%m-%dT%H:%M:%S%z"} t]} {
            return ""
        }
        return $t
    }

    # The live chain (client.tcl MessageChain).
    method OnMessage {stanza} {
        set type [xsearch $stanza -get @type]
        # A mail of a call that was refused (deltachatcall.tcl): the call is
        # told, and the message module goes on as with any refusal.
        if {$type eq "error" && $Call ne "" && [$self FromGateway $stanza]} { $Call Bounced $stanza }
        if {$type in {error groupchat}} { return 0 }
        set mail [MailNode $stanza]
        if {$mail eq ""} { return 0 }
        if {![$self FromGateway $stanza]} {
            if {![$self OwnStanza $stanza]} { $self NoteContact $stanza $mail }
            return 0
        }
        set own [$self OwnStanza $stanza]
        if {!$own} { $self NoteContact $stanza $mail }
        # The stranger rule (message.tcl) comes first: a stranger's mail is
        # its to drop, and teaches nothing. Only who answers a code of ours
        # (or was asked by one of theirs) is heard, and only for the steps.
        set stranger [expr {!$own && [$client message StrangerBlocked \
            [jid norm [jid bare [xsearch $stanza -get @from]]] $stanza]}]
        if {[$self IsEncrypted $mail]} {
            if {$stranger} {
                set StepTaken 0
                # Or it is a contact's, from an address we do not know: its
                # key says so.
                # Or it is of a group of ours, which only the opened mail says.
                if {[$self Joining] || [$self Listed] || [$self Fellow $mail]} {
                    set OpenedGid ?
                    set fellow [$self Fellow $mail]
                    $self TurnedIn $stanza [$self Open $stanza steps]
                    if {!$StepTaken && [$self Theirs $fellow]} { $self AskAbout $stanza }
                } else {
                    $self AskAbout $stanza
                }
                return $StepTaken
            }
            if {[catch {$self Open $stanza live} node opts]} { set node [$client message Unopened $stanza $node $opts] }
            if {$node ne ""} { $client message OnMessage $node }
            return 1
        }
        # A cleartext SecureJoin step is no row (Delta Chat hides it too).
        if {[IsClearStep $mail]} {
            if {!$own} { $self ClearStep $mail }
            return 1
        }
        if {$stranger} { $self AskAbout $stanza } else { $self LearnOuter $stanza $mail }
        return 0
    }
    # The group the mail opened last names, "" none, ? not opened.
    variable OpenedGid ?

    # Whether MAIL's envelope names a member of a group of ours: the gateway
    # hands a group's mail over as its sender's own (mail-0.md section 4, it
    # cannot read which group it is of), and most members of a group are
    # nobody's contacts. What is let in is judged by its signature, once
    # opened (Open).
    method Fellow {mail} {
        set a [string tolower [xsearch $mail -get @from]]
        if {$a eq "" || $a eq [$client bare]} { return 0 }
        foreach k [dict keys $St group/*] {
            set g [dict get $St $k]
            if {[dict getdef $g by ""] eq "" && $a in [dict getdef $g members {}]} { return 1 }
        }
        return 0
    }

    # A stranger's archived STANZA (message.tcl, before it drops it): 1 when
    # it was a group's mail, or a contact's from another address of their key,
    # as OnMessage has it live, and is filed there; 2 when it is to be filed
    # where it came as no stranger's (a contact's that waits, or a notice).
    # TS and AT are what decryptForwarded has.
    method Admitted {stanza ts at} {
        set mail [MailNode $stanza]
        if {$mail eq "" || ![$self FromGateway $stanza] || [$self OwnStanza $stanza]} { return 0 }
        set recent [expr {$ts > [tacky::clock microseconds] - $::tacky::xmpp::client::chatmail::ASK_DAYS * 86400 * 1000000}]
        set fellow [$self Fellow $mail]
        if {![$self IsEncrypted $mail] || !($fellow || [$self Listed [string tolower [xsearch $mail -get @from]]])} {
            if {$recent && !(![$self IsEncrypted $mail] && [IsClearStep $mail])} { $self AskAbout $stanza }
            return 0
        }
        set GroupTaken 0
        set OpenedGid ?
        set node [$self Open $stanza [list steps $ts {*}$at]]
        set Turned ""
        if {$GroupTaken && $node ne ""} { return 2 }
        if {!$GroupTaken && $recent && [$self Theirs $fellow]} { $self AskAbout $stanza }
        return $GroupTaken
    }
    # Whether the stranger's mail just opened was filed as a group's or a
    # contact's.
    variable GroupTaken 0

    # Whether the stranger's mail just opened was a SecureJoin step.
    variable StepTaken 0
    # The JID whose mail was opened as a stranger's and is a contact's (Open),
    # else ""; let in while its row is made (Vouches).
    variable Turned ""

    # NODE, what such a mail opened to where it is filed under the address it
    # came from (a placeholder): the contact's, so no stranger's to drop.
    method TurnedIn {stanza node} {
        if {$Turned ne "" && $node ne ""} { $client message OnMessage $node }
        set Turned ""
    }
    # Whether a SecureJoin of ours is open, either way.
    method Joining {} {
        expr {[llength [dict keys $St invite/*]] || [llength [dict keys $St join/*]]}
    }

    method IsEncrypted {mail} { expr {[xsearch $mail encrypted -get node] ne ""} }
    proc IsClearStep {mail} {
        set h [OuterHeaders $mail]
        expr {[dict exists $h secure-join] || [dict exists $h secure-join-invitenumber]}
    }

    # A node this module made, or one that is none of its business: handed on
    # as it is.
    method Foreign {node} {
        if {[dict exists $node openpgp_decrypted] || [dict exists $node unreadable]
                || [dict exists $node carrier_waits]} { return 1 }
        expr {[MailNode $node] eq "" || [xsearch $node -get @type] eq "error" || ![$self FromGateway $node]}
    }
    method Sealed {node} {
        expr {![$self Foreign $node] && [$self IsEncrypted [MailNode $node]]}
    }

    # What comes in the clear in a mail chat (Admit): a receipt or a reaction
    # for an encrypted message, and a timer for an encrypted chat, are the
    # gateway's words, not the contact's, whose own come in mails of theirs.
    method Admit {chat node} {
        if {[dict exists $node openpgp_decrypted] || [$self OwnStanza $node] || ![$self IsMailChat $chat]} { return $node }
        set kids {}
        foreach c [dict get $node children] {
            switch -- [dict getdef $c ns ""] {
                urn:xmpp:chat-markers:0 - urn:xmpp:reactions:0 {
                    set id [dict getdef [dict get $c attrs] id ""]
                    if {$id ne ""} {
                        set row [$client message messagestore rowByTarget $chat $id]
                        if {$row ne "" && [dict get $row encryption] eq "openpgp"} continue
                    }
                }
                urn:xmpp:ephemeral:0 { if {[$self WasSealed $chat]} continue }
            }
            lappend kids $c
        }
        if {[llength $kids] == [llength [dict get $node children]]} { return $node }
        jlog inform "chatmail: a clear word on an encrypted message in $chat left out"
        foreach c $kids {
            if {[dict get $c tag] in {body mail replace retract reactions displayed}} {
                return [dict replace $node children $kids]
            }
        }
        return ""
    }

    # A room's groupchat stanza (muc.tcl): opened, the stanza itself, or "".
    method decryptRoom {room stanza} {
        if {[$self Foreign $stanza]} { return $stanza }
        set mail [MailNode $stanza]
        if {![$self IsEncrypted $mail]} {
            $self LearnOuter $stanza $mail
            return $stanza
        }
        $self Open $stanza room
    }

    # An archived stanza (message.tcl): opened, the stanza, a placeholder,
    # or "" to drop. AT is where the archive files it, {CHAT IDS CLOCK}: a
    # ciphertext fetched by url opens the placeholder there when it comes
    # (HandOn), never as a live arrival.
    method decryptForwarded {node {ts ""} {at ""}} {
        if {[$self Foreign $node]} { return $node }
        set mail [MailNode $node]
        if {![$self IsEncrypted $mail]} {
            if {[IsClearStep $mail]} {
                if {![$self OwnStanza $node]} { $self ClearStep $mail }
                return ""
            }
            $self LearnOuter $node $mail
            return $node
        }
        $self Open $node [list archive $ts {*}$at]
    }

    # Autocrypt from the outer headers of a cleartext mail only (an
    # encrypted mail's key is the signed inner header's: the gateway writes
    # the outer one), the envelope's sender only, never our own copy.
    method LearnOuter {stanza mail} {
        if {[$self OwnStanza $stanza]} return
        if {[xsearch $mail encrypted -get node] ne ""} return
        set from [string tolower [xsearch $mail -get @from]]
        if {$from eq "" || $from eq [$client bare]} return
        # A mail its domain's DKIM key did not sign is nobody's word on a key.
        if {[xsearch $mail auth -get @dkim] eq "fail"} return
        set h [OuterHeaders $mail]
        set date [RfcTime [xsearch $mail -get @date]]
        set ac [if {[dict exists $h autocrypt]} {::tacky::xmpp::chatmail::autocrypt parse [dict get $h autocrypt]}]
        # The keydata must be a key, or sends to the contact would fail.
        if {$ac ne ""} {
            dict set ac keydata [PeerKey [dict get $ac keydata]]
            if {[dict get $ac keydata] eq ""} { set ac "" }
        }
        set was [$self Peer $from]
        # A key held already is not replaced by a header nobody signed: a new
        # one comes with a signed mail (LearnInner) or SecureJoin.
        if {$ac ne "" && [dict get $was public_key] ne ""
                && [Fpr [dict get $was public_key]] ne [Fpr [dict get $ac keydata]]} {
            set ac ""
        }
        set st [::tacky::xmpp::chatmail::autocrypt update $was $from $ac $date [tacky::clock seconds]]
        if {$st ne $was} { $self SavePeer $from $st }
    }

    # The ciphertext of a <mail/>: its bytes, or "" while it is fetched
    # (HandOn takes the stanza on then).
    method Ciphertext {stanza mail ctx} {
        set enc [xsearch $mail encrypted -get node]
        set url [xsearch $enc -get @url]
        if {$url eq ""} {
            set b64 [regsub -all {\s} [xsearch $enc -get body] ""]
            if {$b64 eq ""} { return -code error "the message is no longer available" }
            if {[catch {binary decode base64 -strict $b64} ct]} {
                return -code error "the ciphertext is not base64"
            }
            return $ct
        }
        if {![string match -nocase https://* $url]} { return -code error "a ciphertext not on https" }
        # A step is small; a stranger has us fetch nothing, but from an
        # address a key we hold lists.
        # or a member of a group of ours.
        if {[lindex $ctx 0] eq "steps" && ![$self Fellow $mail]
                && ![$self Listed [string tolower [xsearch $mail -get @from]]]} { return -code error "a stranger's ciphertext by url" }
        set size [xsearch $enc -get @size]
        set max $::tacky::xmpp::client::chatmail::FETCH_MAX
        if {[string is entier -strict $size] && $size > $max} { return -code error "the message is too large" }
        if {[string is entier -strict $size] && $size > 0} { set max [expr {min($max, $size + 1024)}] }
        if {![dict exists $Fetching $url]} { lappend FetchLine [list $url $max] }
        # The same placeholder is opened once (its page and RetryWaiting name
        # it by the same row).
        if {[lindex $ctx 0] eq "archive"} {
            foreach w [dict getdef $Fetching $url {}] {
                if {[lrange [lindex $w 1] 0 2] eq [lrange $ctx 0 2]} { return "" }
            }
        }
        dict lappend Fetching $url [list $stanza $ctx]
        $self Later FetchNext
        return ""
    }

    method FetchNext {} {
        while {[dict size $FetchIds] < $::tacky::xmpp::client::chatmail::FETCHES && [llength $FetchLine]} {
            set FetchLine [lassign $FetchLine next]
            lassign $next url max
            set id chatmail-[$client account_id]-[incr FetchSeq]
            set part [file join [$client cget -cache-dir] attachments chatmail-in $id.pgp]
            dict set FetchIds $url $id
            if {[catch {
                file mkdir [file dirname $part]
                [$client cget -owner] http DownloadSealed -id $id -url $url -max_bytes $max -path $part \
                    -acc [$client AccountKey] -command [$self Cb OnFetched $url $part] -onerror [$self Cb OnFetchFailed $url $part]
            } err]} {
                $self OnFetchFailed $url $part $err
            }
        }
    }

    method FetchOver {url part} {
        $self Later JudgedMaybe
        set waiting [dict getdef $Fetching $url {}]
        dict unset Fetching $url
        dict unset FetchIds $url
        catch {file delete -- $part}
        $self Later FetchNext
        return $waiting
    }

    method OnFetched {url part result} {
        if {$Gone} return
        set st [dict getdef $result status 0]
        if {$st < 200 || $st > 299} { $self OnFetchFailed $url $part "status $st"; return }
        if {[catch {
            set fh [open $part rb]
            try { set data [read $fh] } finally { close $fh }
        } err]} { $self OnFetchFailed $url $part $err; return }
        foreach w [$self FetchOver $url $part] {
            lassign $w stanza ctx
            if {[catch {$self HandOn $stanza $ctx [$self Open $stanza $ctx $data]} err]} {
                jlog error "chatmail: a fetched mail was not taken in: $err\n$::errorInfo"
            }
        }
    }

    # A mail opened after its fetch, handed where its stanza came from: a
    # room's to muc, a live one to message; an archived one opens the
    # placeholder its page filed.
    method HandOn {stanza ctx node} {
        set kind [lindex $ctx 0]
        if {$kind eq "archive"} {
            lassign $ctx _ ts chat ids clock at
            if {$at eq ""} { set at [$self RowOf $chat $ids [xsearch [MailNode $stanza] -get @id]] }
            if {$at ne ""} { $self OpenHeld $chat $at $stanza $node }
            return
        }
        $self WaitOver $stanza
        if {$node eq ""} {
            set Turned ""
            return
        }
        if {$kind eq "room"} {
            catch {$client muc OnGroupchatMessage [Bare [xsearch $stanza -get @from]] \
                [jid resource [xsearch $stanza -get @from]] $node}
        } elseif {$kind eq "live"} {
            $client message OnMessage $node
        } elseif {$kind eq "steps"} {
            $self TurnedIn $stanza $node
        }
    }

    # The stamp of the row an archived stanza was filed as.
    method RowOf {chat ids msgid} {
        foreach id [list [lindex $ids 0] $msgid] {
            if {$id eq ""} continue
            set row [$client message messagestore rowByTarget $chat $id]
            if {$row ne ""} { return [dict get $row timestamp] }
        }
        return ""
    }

    # A live mail whose ciphertext is on its way is kept until it is here:
    # the server's copy may lie below what a later catch-up asks for.
    method Wait {stanza ctx} {
        set id [xsearch [MailNode $stanza] -get @id]
        if {$id eq "" || [dict exists $St wait/$id]
                || [llength [dict keys $St wait/*]] >= $::tacky::xmpp::client::chatmail::WAITS_MAX} return
        # A stranger's (a fellow member's) take a part of the room alone.
        if {[lindex $ctx 0] eq "steps" && [llength [lsearch -all -inline -exact [lmap k [dict keys $St wait/*] {
            dict get [dict get $St $k] kind
        }] steps]] >= $::tacky::xmpp::client::chatmail::WAITS_MAX / 5} return
        set xml [::tacky::core::xml::write [dict replace $stanza ns [StanzaNs $stanza]]]
        if {[string length $xml] > 65536} return
        $self Put wait/$id [dict create xml $xml kind [lindex $ctx 0] ctx $ctx]
    }
    method WaitOver {stanza} { $self Del wait/[xsearch [MailNode $stanza] -get @id] }

    # The ones a restart cut off.
    method ReadWaits {} {
        foreach k [$self Keys wait/*] {
            set w [$self Get $k]
            if {[catch {::tacky::core::xml::parse [dict get $w xml]} stanza]} { $self Del $k; continue }
            set url [xsearch $stanza mail encrypted -get @url]
            if {[dict exists $Fetching $url]} continue
            set ctx [dict getdef $w ctx [dict get $w kind]]
            set node [$self Open $stanza $ctx]
            if {$node ne ""} { $self HandOn $stanza $ctx $node }
        }
    }

    # A ciphertext that could not be had (the network, the server): the mail
    # is kept as its placeholder and asked for again at the next sign-in, or
    # for good when the server says it has none or it is over its size.
    method OnFetchFailed {url part why args} {
        if {$Gone} return
        jlog inform "chatmail: an encrypted mail could not be fetched: $why"
        # The whole word: OnFetched's own, and http.tcl's for the size. Any
        # other is the transport's text, which names the host.
        set gone [expr {$why in {"status 404" "status 410" "too large"}}]
        foreach w [$self FetchOver $url $part] {
            lassign $w stanza ctx
            # Of a stranger there is no row yet that could wait: the mail
            # itself is kept (Wait) and fetched again at the next sign-in.
            if {[lindex $ctx 0] eq "steps" && !$gone} continue
            set node [$self Unreadable $stanza "the message could not be fetched" [expr {!$gone}]]
            if {[lindex $ctx 0] eq "archive"} {
                if {$gone} { $self HandOn $stanza $ctx $node }
            } else {
                $self HandOn $stanza $ctx $node
            }
        }
    }

    # A mail may say what XML cannot: the controls, lone surrogates and
    # non-characters go, or the row could not be written.
    proc Clean {text} { regsub -all {[\x00-\x08\x0B\x0C\x0E-\x1F\uD800-\uDFFF\uFFFE\uFFFF]} $text "" }
    proc Node {tag attrs children {body ""} {ns ""}} {
        dict create tag $tag attrs [dict map {k v} $attrs { Clean $v }] children $children body [Clean $body] tail {} ns $ns
    }

    # The stanza's children kept beside an opened mail.
    proc Kept {stanza} {
        set out {}
        foreach c [dict get $stanza children] {
            set ns [dict getdef $c ns ""]
            set tag [dict get $c tag]
            if {$ns eq "urn:xmpp:sid:0" && $tag eq "origin-id"} continue
            if {$ns in {urn:xmpp:delay urn:xmpp:sid:0 http://jabber.org/protocol/muc#user
                        urn:xmpp:occupant-id:0 urn:xmpp:hints}} { lappend out $c }
        }
        return $out
    }

    proc StanzaNs {stanza} {
        set ns [dict getdef $stanza ns ""]
        if {$ns eq ""} {string cat jabber:client} else {string cat $ns}
    }

    # One encrypted mail opened into a plaintext stanza for message.tcl
    # (openpgp_decrypted), or "" for what is no row (a SecureJoin step, a
    # group's bookkeeping, a mail that does not open, one being fetched).
    # CTX live, room, steps (a stranger's: for a SecureJoin step alone), or
    # archive followed by where the archive files it (decryptForwarded). CT
    # the ciphertext once it was fetched.
    method Open {stanza ctx {ct ""}} {
        set Turned ""
        set kind [lindex $ctx 0]
        set mail [MailNode $stanza]
        set own [$self OwnStanza $stanza]
        set sender [string tolower [xsearch $mail -get @from]]
        if {$own} { set sender [$client bare] }
        # M1: in a 1:1 chat the envelope's sender is the chat's contact; a
        # stanza from one contact carrying another's mail is refused.
        if {!$own && [xsearch $stanza -get @type] ne "groupchat"} {
            set chatAddr [$self AddrOf [xsearch $stanza -get @from]]
            if {$chatAddr eq "" || $chatAddr ne $sender} {
                jlog warn "chatmail: a mail whose sender is not its chat's contact refused"
                return [$self Unreadable $stanza "the message names another sender"]
            }
        }
        # Encrypted from here on (rule 2), whether it opens here or not.
        if {$kind ne "steps"} { $client message MarkCarried [$self ChatOf $stanza] chatmail }
        set sec ""
        if {$Crypto} { catch {set sec [$client ox secret]} }
        if {$sec eq ""} { return [$self Unreadable $stanza "no OpenPGP key on this device" 1] }
        if {$ct eq ""} {
            if {[catch {$self Ciphertext $stanza $mail $ctx} ct]} {
                return [$self Unreadable $stanza $ct]
            }
            if {$ct eq ""} {
                # On its way: an archived one's placeholder now, a live
                # one's row when it is here.
                if {$kind eq "archive"} { return [$self Unreadable $stanza "the message is being fetched" 1] }
                if {$kind ne "steps" || [$self Fellow $mail]} { $self Wait $stanza $ctx }
                return ""
            }
        }
        # SecureJoin v3's first two steps: under a passphrase, never a row.
        if {[::tacky::xmpp::chatmail::securejoin sealed $ct]} {
            if {!$own && $sender ne [$client bare]} { $self SealedStep $sender $mail $ct }
            return ""
        }
        # The rules of who signed (chatmail::decrypt): ours for our own mail,
        # else the sender's verified and Autocrypt keys, the mail's own
        # Autocrypt key for a first contact; the inner From the sender's.
        set a [list -sender $sender -own $own]
        if {$own || $sender eq [$client bare]} {
            lappend a -self [$client ox public]
        } else {
            lappend a -peer [$self Peer $sender]
            # Heard for a SecureJoin step alone, which is small.
            if {$kind eq "steps" && ![$self Fellow $mail] && ![$self Listed $sender]} {
                lappend a -max $::tacky::xmpp::client::chatmail::STEP_MAX
            }
        }
        # A device too small for a large mail ends at it, and with no row of
        # it the archive (or Wait) brings it again at every sign-in.
        set try [if {[string length $ct] > $::tacky::xmpp::client::chatmail::LARGE} {string cat try/[xsearch $mail -get @id]}]
        if {$try ne ""} {
            set n [$self Get $try 0]
            if {$n >= $::tacky::xmpp::client::chatmail::TRIES} {
                $self Del $try
                return [$self Unreadable $stanza "the process ended $n times at this mail"]
            }
            $self Put $try [expr {$n + 1}]
        }
        set failed [catch {::tacky::xmpp::chatmail decrypt $ct $sec {*}$a} o opts]
        if {$try ne ""} { $self Del $try }
        if {$failed} {
            set code [dict getdef $opts -errorcode ""]
            if {[lindex $code 1] eq "DECRYPT"} {
                jlog inform "chatmail: a mail from $sender does not open"
                return [$self Unreadable $stanza "the message could not be decrypted"]
            }
            jlog inform "chatmail: a mail from $sender does not parse: [lindex $code 2]"
            return [$self Unreadable $stanza "the message could not be read"]
        }
        # A stored key that is no key (the binding's `skipped`) goes.
        if {!$own && $sender ne [$client bare]} {
            foreach k [dict get $o skipped] { $self DropKey $sender $k }
        }
        set r [dict get $o read]
        if {[dict get $r msgid] eq ""} { dict set r msgid [xsearch $mail -get @id] }
        # A report about no mail is no row, and all it may be is a keyupdate.
        if {[dict get $r report] && ![llength [dict get $r mdn_for]]} {
            set StepTaken 1
            if {!$own} { $self KeyUpdate $r }
            return ""
        }
        set signer [dict get $o signer]
        set signerKey [dict get $o signer_key]
        # A signature is for whom the signed mail is written to: words sent to
        # somebody else, encrypted anew to us, are nobody's here (the binding
        # refuses those whose signature names its recipients). Our own mail,
        # handed into another chat, is not that chat's.
        set named [list {*}[dict get $r to] {*}[dict get $r cc]]
        # Core names the member a mail removes among the past ones, not in To
        # (mimefactory.rs, from_msg); a past member is named by nothing else.
        set gone [$self RemovedOf $r {}]
        if {$gone ne "" && $gone in [dict getdef [dict get $r group] past {}]} { lappend named $gone }
        if {$own} {
            set to [$self AddrOf [xsearch $stanza -get @to]]
            if {$to ne "" && $to ni $named} {
                return [$self Unreadable $stanza "a message of ours to somebody else"]
            }
        } elseif {$sender ne [$client bare] && [$client bare] ni $named} {
            if {$signer ne "" || [dict get $o step_signer] ne ""} {
                jlog warn "chatmail: a mail signed by $sender for somebody else"
            }
            set signer ""
            set signerKey ""
            dict set o step_signer ""
            dict set o step_key ""
        }
        # From here on it is of the contact with that key, whichever address
        # the envelope names. A stranger's address may be a contact's new one.
        set envelope $sender
        if {!$own && $sender ne [$client bare]} {
            set by [if {$signer ne ""} {string cat $signer} else {dict get $o step_signer}]
            if {$by ne ""} {
                # A step is of the join it answers, where the key's holder
                # wrote from yet another address since we asked.
                set of [if {[dict get $r securejoin step] ne ""} {$self JoinOf $by $sender}]
                set sender [if {$of ne ""} {string cat $of} else {$self Person $by $sender}]
            }
            set jid [JidOf $sender [jid domain [xsearch $stanza -get @from]]]
            if {$kind eq "steps" && $sender ne $envelope && ![$client message StrangerBlocked $jid $stanza]} {
                set kind [if {[llength $ctx] > 1} {string cat archive} else {string cat live}]
                set ctx [lreplace $ctx 0 0 $kind]
                set StepTaken 1
                set GroupTaken 1
                set Turned [jid norm [jid bare [xsearch $stanza -get @from]]]
            }
            if {$kind ne "steps" && $sender ne $envelope} { $client message MarkCarried $jid chatmail }
        }
        # What the envelope's domain says it did not send is the sender's by
        # their key alone, one held before this mail: anybody can write our
        # public key a mail in a contact's name. Nothing of it is taken, a
        # reaction or a call no more than words, and nothing learnt.
        if {!$own && [xsearch $mail auth -get @dkim] eq "fail"
                && ![$self Held $sender $signer [dict getdef [dict get $r group] id ""]]} {
            jlog warn "chatmail: a mail in the name of $sender that neither its domain nor a key of theirs signed"
            return [$self Unreadable $stanza "not signed by the sender's key"]
        }
        set step [dict get $r securejoin step]
        set gid [dict getdef [dict get $r group] id ""]
        set OpenedGid $gid
        # What nobody signed names no group: it is a word of the envelope's
        # sender alone.
        if {$signer eq "" && !$own} { set gid "" }
        # Whether the signer's key was known before this mail to speak for the
        # sender, everywhere or in this group (Speaks): what may change a
        # group or hand on keys.
        set known [expr {($own || $sender eq [$client bare]) ? $signer ne "" : !![$self Speaks $sender $signer $gid]}]
        # A stranger's mail of a group of ours, signed by a member's key, is
        # the group's and is let in there as anybody's in it; their mail to us
        # alone is a stranger's still. A receipt names the group by the
        # message it is for.
        if {$kind eq "steps" && $signer ne ""} {
            set of $gid
            if {$of eq "" && [llength [dict get $r mdn_for]]} { set of [$self GroupOfOwn [lindex [dict get $r mdn_for] 0] $sender] }
            if {$of ne ""} {
                set g [$self Group $of]
                if {$g ne "" && [dict getdef $g by ""] eq "" && $sender in [dict getdef $g members {}]
                        && [$self Speaks $sender $signer $of]} {
                    set kind [if {[llength $ctx] > 1} {string cat archive} else {string cat live}]
                    set ctx [lreplace $ctx 0 0 $kind]
                    set StepTaken 1
                    set GroupTaken 1
                }
            }
        }
        # Taught once, live or archived (rule 6); a stranger's mail for its
        # step alone.
        set fresh [expr {($signer ne "" || [dict get $o step_signer] ne "") && [$self Fresh [dict get $r msgid]]}]
        if {$fresh && $kind ne "steps"} {
            $self LearnInner $own $sender $r $signer $signerKey $known [expr {[xsearch $mail auth -get @dkim] ne "fail"}]
        }
        set joined 0
        if {$step ne ""} {
            set StepTaken 1
            # A step its domain did not sign is nobody's.
            if {!$own && $fresh && [xsearch $mail auth -get @dkim] ne "fail"} {
                set joined [$self EncStep $sender $r [dict get $o step_signer] [dict get $o step_key] $envelope]
                # The inviter's answer that ends our join is signed by the
                # code's key, whatever was known of them before.
                if {$joined} {
                    set signer [dict get $o step_signer]
                    set known 1
                }
            }
            # vg-member-added is also the group's member-added mail: a row,
            # and the group's bookkeeping below.
            if {$step ne "member-added"} { return "" }
        }
        # Not taken, so not read either: whoever is let in later has the mail
        # brought again (message.tcl AskDropped), and it teaches then.
        if {$kind eq "steps"} {
            if {$fresh} { dict unset Read [dict get $r msgid] }
            return ""
        }
        # A call's mail is the call driver's and makes no row (1:1 only: a
        # group has no calls). One it does not take is words in the chat.
        set what [string tolower [string trim [dict getdef [dict get $r headers] chat-content ""]]]
        if {$Call ne "" && $gid eq "" && $what in {call call-accepted call-ended}
                && [xsearch $stanza -get @type] ne "groupchat"
                && [$Call Mail $what [$self CallChat $stanza $own $sender] $r \
                    [expr {$own || $sender eq [$client bare]}] $known [$self Arrival $stanza $ctx]]} {
            return ""
        }
        # Groups: the headers' bookkeeping (H2: signed mail of members only).
        # One we have no record of is made by any signed mail of it, read
        # before or not.
        if {$gid ne "" && $signer ne "" && ($fresh || [$self Group $gid] eq "")} { $self GroupHeaders $gid $sender [$self ByKey $r] $own $signer $known $joined }
        if {$fresh && [dict get $r request_mdn] && !$own && $signer ne ""} { $self AskedReceipt [dict get $r msgid] $sender }
        set fp [expr {$signer ne "" ? "pgp:$signer" : ""}]
        if {$own || $sender eq [$client bare]} { return [$self Render $stanza $r $fp] }
        # Where it is shown is the protected headers' to say, never the
        # stanza's: a group's mail comes from outside as anybody's (its
        # envelope names no group), and one handed on into another chat is
        # still of its own. A receipt names no group but by the message it is
        # for.
        if {$gid eq "" && $signer ne "" && [llength [dict get $r mdn_for]]} {
            set gid [$self GroupOfOwn [lindex [dict get $r mdn_for] 0] $sender]
        }
        set domain [jid domain [xsearch $stanza -get @from]]
        set here [Bare [xsearch $stanza -get @from]]
        if {$gid eq ""} {
            if {[xsearch $stanza -get @type] ne "groupchat" && $sender eq $envelope} { return [$self Render $stanza $r $fp] }
            set stanza [$self Moved $stanza chat [JidOf $sender $domain]]
            $self Refile [JidOf $sender $domain] [$self Render $stanza $r $fp] $ctx
            return ""
        }
        # A group we know takes no words of who is no member: after they were
        # removed never, before the list that has them is here not yet.
        set g [$self Group $gid]
        # No room without a record of its group (GroupRoom has none left).
        if {$g eq ""} { return [$self Unreadable $stanza "a message to a group not kept"] }
        if {[dict getdef $g by ""] eq "" && $sender ni [dict getdef $g members {}]} {
            set date [::tacky::xmpp::chatmail::autocrypt Effective [dict get $r date] [tacky::clock seconds]]
            set gone [dict getdef [dict getdef $g former {}] $sender ""]
            if {$gone ne "" && $date >= $gone} {
                return [$self Unreadable $stanza "a message to a group its sender is no member of"]
            }
            # Whatever its Date says: a sender writes that as they like.
            if {$gone eq ""} {
                dict unset Read [dict get $r msgid]
                return [$self Unreadable $stanza "a message to a group its sender is not known to be in" \
                    [$self Hold $stanza $ctx [string length $ct]]]
            }
        }
        # The room is at the domain its group has, the account's own gateway
        # for one first heard of, whichever gateway's contact brought the mail.
        set room [$self RoomLocal [$self GroupId $gid]]@[$self GroupDomain [$self GroupId $gid] $domain]
        set stanza2 [$self Moved $stanza groupchat $room/[$self NickIn $gid $room $sender [if {$here eq $room} {
            Unescape [jid resource [xsearch $stanza -get @from]]}]]]
        set node [$self Render $stanza2 $r $fp]
        if {$node ne ""} { dict set node carrier_author mail:$sender }
        $client message MarkCarried $room chatmail
        if {$here eq $room && [xsearch $stanza -get @type] eq "groupchat"} { return $node }
        $self Refile $room?join $node $ctx
        return ""
    }

    # The chat a call's mail is of: the contact with the key that signed it
    # (SENDER, after Open's Person), whichever of their addresses the mail
    # came from; for our own mail, the one it went to.
    method CallChat {stanza own sender} {
        if {$own || $sender eq [$client bare]} { return [Bare [xsearch $stanza -get @to]] }
        Bare [JidOf $sender [jid domain [xsearch $stanza -get @from]]]
    }

    # When a mail reached us, in microseconds: the archive's stamp for one
    # read there, our server's (or the call tier's own) trusted <delay/> for
    # one it held, "" for one that came just now.
    method Arrival {stanza ctx} {
        if {[lindex $ctx 0] eq "archive"} {
            set ts [lindex $ctx 1]
            if {[string is wide -strict $ts] && $ts > 0} { return $ts }
        }
        if {[catch {$client message stamps trusted [$self ChatOf $stanza] $stanza} ts]} { return "" }
        return $ts
    }

    # The group our message MSGID went to, MEMBER being in it, else "": by
    # the chat it is in, since a Message-ID names none (one of before 1.5.0
    # does).
    method GroupOfOwn {msgid member} {
        set gids [lmap chat [$client message messagestore ownIdChats $msgid 0] { $self GidOf $chat }]
        foreach gid [list {*}$gids [::tacky::xmpp::chatmail::groups ofMsgid $msgid]] {
            if {$gid ne "" && $member in [dict getdef [$self Group $gid] members {}]} { return $gid }
        }
        return ""
    }

    # STANZA as of TYPE from FROM: what the room or the archive said of who
    # was where goes.
    method Moved {stanza type from} {
        dict set stanza attrs [dict replace [dict get $stanza attrs] type $type from $from]
        dict set stanza children [lmap c [dict get $stanza children] {
            if {[dict getdef $c ns ""] in {urn:xmpp:occupant-id:0 http://jabber.org/protocol/muc#user}
                    || ([dict getdef $c ns ""] eq "urn:xmpp:sid:0" && [dict get $c tag] eq "stanza-id")} continue
            set c
        }]
        return $stanza
    }

    # The nick a member's words are shown under in ROOM, the group GID's: the
    # name they signed, with the address where that could be read as another
    # member's (NickOfOther); the room's own (HERE) where it says the same.
    method NickIn {gid room sender here} {
        set name [dict get [$self Peer $sender] name]
        set alone [expr {$name ne "" && ![$self NickOfOther $gid $room $sender $name]}]
        if {$here ne "" && $here in [list $sender "$name ($sender)" [if {$alone} {string cat $name} else {string cat $sender}]]} { return $here }
        set nick [if {$name eq ""} {string cat $sender} elseif {$alone} {string cat $name} else {string cat "$name ($sender)"}]
        if {[string first / $nick] >= 0 || ![jid valid x@y.z/$nick]} { set nick [Escape $sender] }
        # The first who wrote under a nick here keeps it.
        set k [jid nick-fold $nick]
        if {![dict exists $Nicks $room $k]} { dict set Nicks $room $k $sender }
        return $nick
    }
    # Whether NAME, SENDER's own word, is somebody else's in ROOM: it holds an
    # address that is not SENDER's (a member without a name goes by theirs), a
    # member has the name too, or another wrote under it before.
    method NickOfOther {gid room sender name} {
        set f [jid nick-fold $name]
        if {[string first @ $f] >= 0 && $f ne [jid nick-fold $sender]} { return 1 }
        foreach m [dict getdef [$self Group $gid] members {}] {
            if {$m ne $sender && $f in [list [jid nick-fold [dict getdef [$self Get peer/$m] name ""]] \
                    [jid nick-fold [Escape $m]]]} { return 1 }
        }
        if {![dict exists $Nicks $room]} {
            dict set Nicks $room {}
            foreach {from occ} [$client message messagestore nicksIn $room?join mail:] {
                set k [jid nick-fold [jid resource $from]]
                if {![dict exists $Nicks $room $k]} { dict set Nicks $room $k [string range $occ 5 end] }
            }
        }
        expr {[dict getdef $Nicks $room $f $sender] ne $sender}
    }
    # Of each room written to in this session its nicks, folded, and the
    # address of who wrote under each first.
    variable Nicks {}

    # A mail opened in one chat's stanza, filed in the CHAT it is of: a live
    # one as it would have come there, an archived one under its stamp, with
    # no id of that chat's archive (it is none of it) and once.
    method Refile {chat node ctx} {
        if {$node eq ""} return
        if {[lindex $ctx 0] ne "archive"} {
            if {[string match {*\?join} $chat]} {
                $client message ingestLive $chat $node 0
            } else {
                $client message OnMessage $node
            }
            return
        }
        # One that stood as a placeholder in the other chat moves in time too.
        lassign $ctx _ ts from ids clock at
        if {$at eq "" && $from ne ""} { set at [$self RowOf $from $ids [xsearch $node origin-id -ns urn:xmpp:sid:0 -get @id]] }
        if {$at ne ""} { set ts [$client message CarrierAt $node $at] }
        $self Later RefileArchived $chat $node $ts $clock $at
    }
    method RefileArchived {chat node ts clock stood} {
        set origin [xsearch $node origin-id -ns urn:xmpp:sid:0 -get @id]
        # The file of a row that waits for it (Halves) is no second copy: the
        # row goes by this mail's id too (FileAlias), and one that has its
        # file was let go there.
        set part [expr {[llength [xsearch $node attach-to]] && [llength [xsearch $node file-sharing]]}]
        if {!$part && ([xsearch $node body -get body] ne "" || [llength [xsearch $node file-sharing]])
                && ![llength [xsearch $node retract]] && ![llength [xsearch $node replace]]
                && $origin ne "" && [$client message messagestore rowByTarget $chat $origin] ne ""} return
        if {$ts eq ""} { set ts [tacky::clock microseconds]; set clock local }
        if {$clock eq ""} { set clock server }
        dict set node archived 1
        set v [$client message Classify $chat $node $ts [list "" "" $origin] $clock 0]
        if {[$client message ApplyPatchVerdict $chat $v 1]} return
        if {[dict get $v verdict] ne "new"} return
        set in [lindex [dict getdef [$client message messagestore store [list [dict get $v msg]]] inserted {}] 0]
        if {$in ne ""} {
            if {$stood ne ""} { $client message KeepUnread $chat $stood $in }
            $client message EmitTail $chat
            $client emit message <CatchupDone> -jid $chat -count 1
        }
    }

    # -- who speaks ---------------------------------------------------------
    #
    # A key is known as a contact's when SecureJoin verified it, when the user
    # said so (accept_key), or when it is the first one ever seen of somebody
    # the user has written to: never one first seen in the mail it signed,
    # nor one that took another's place since. That is KnownKey, one per
    # address.
    #
    # In a group a member's key is known by the group's word too: gossiped, or
    # named beside the member list (Chat-Group-Member-Fpr), inside the signed
    # mail of a member known already (GroupHeaders keeps them, `keys`). Such a
    # key says who belongs there and may speak and act as that member; it
    # proves no address, takes no known key's place and is trusted by nobody
    # outside that group.

    method KnownKey {addr} {
        set st [$self Peer $addr]
        set v [Fpr [dict get $st verified_key]]
        if {$v ne ""} { return $v }
        if {[dict get $st accepted_fpr] ne ""} { return [dict get $st accepted_fpr] }
        set first [dict get $st first_fpr]
        if {$first eq ""} { set first [Fpr [dict get $st public_key]] }
        if {$first eq "" || [catch {$client message messagestore hasOwn [$self ContactJid $addr]} wrote] || !$wrote} { return "" }
        return $first
    }

    # Whether FPR is a key we hold for ADDR, known as theirs or not: a mail's
    # own, or a gossiped one, or one a group of ours (GID) names for them.
    method Held {addr fpr gid} {
        if {$fpr eq ""} { return 0 }
        if {$addr eq [$client bare]} { return [expr {$fpr eq [$client ox fingerprint]}] }
        set st [$self Peer $addr]
        foreach k {verified_key public_key gossip_key} { if {[Fpr [dict get $st $k]] eq $fpr} { return 1 } }
        expr {[$self KnownKey $addr] eq $fpr || [$self Speaks $addr $fpr $gid]}
    }

    method Speaks {addr fpr {gid ""}} {
        if {$fpr eq ""} { return 0 }
        set k [$self KnownKey $addr]
        if {$k ne ""} { return [expr {$k eq $fpr}] }
        if {$gid eq ""} { return 0 }
        set g [$self Group $gid]
        expr {$g ne "" && [dict getdef $g by ""] eq "" && $addr in [dict getdef $g members {}]
            && [dict getdef [dict getdef $g keys {}] $addr ""] eq $fpr}
    }

    # The chat a mail's stanza is of, its bare JID.
    method ChatOf {stanza} {
        Bare [xsearch $stanza -get [expr {[$self OwnStanza $stanza]
            && [xsearch $stanza -get @type] ne "groupchat" ? "@to" : "@from"}]]
    }

    method VerifiedFpr {addr} {
        Fpr [dict get [$self Peer $addr] verified_key]
    }

    # A receipt SENDER asked for of its message MSGID (Displayed).
    # The first to ask under a Message-ID, which everybody in the group knows,
    # is told.
    method AskedReceipt {msgid sender} {
        if {$msgid eq "" || [dict exists $St mdn/$msgid]} return
        set ops {}
        set have [dict keys $St mdn/*]
        if {[llength $have] >= $::tacky::xmpp::client::chatmail::MDNS_MAX} {
            foreach k [lrange $have 0 99] { lappend ops [$self DelOp $k] }
        }
        lappend ops [$self PutOp mdn/$msgid $sender]
        $store commit $ops
    }

    # A stored key of ADDR that turned out to be no key: dropped.
    method DropKey {addr key} {
        set st [$self Peer $addr]
        foreach k {verified_key public_key gossip_key} {
            if {[dict get $st $k] eq $key} { dict set st $k "" }
        }
        jlog inform "chatmail: a stored key of $addr that does not parse was dropped"
        $self SavePeer $addr $st
    }

    # A placeholder row for a mail that does not open: the stanza with its
    # notice body, marked unreadable as OMEMO's are (unreadable:<namespace>,
    # here the EME namespace the gateway puts beside the mail): a notice
    # with no lock, never an OpenPGP row of an unverified sender.
    # WAITS 1: it may open later (the key, the ciphertext): the <mail/> stays
    # in it, and message.tcl keeps the row to be opened in place, standing
    # where the gateway got the mail (`received`; its Date outside is random).
    method Unreadable {stanza why {waits 0}} {
        jlog inform "chatmail: a mail is kept as a notice: $why"
        set kids [Kept $stanza]
        set mail [MailNode $stanza]
        set id [xsearch $mail -get @id]
        lappend kids [Node body {} {} $::tacky::xmpp::client::chatmail::FALLBACK_BODY]
        if {$id ne ""} { lappend kids [Node origin-id [dict create id $id] {} "" urn:xmpp:sid:0] }
        set n [Node message [dict get $stanza attrs] $kids "" [StanzaNs $stanza]]
        dict set n unreadable unreadable:urn:xmpp:openpgp:0
        if {$waits} {
            dict lappend n children $mail
            dict set n carrier_waits 1
            set got [RfcTime [xsearch $mail -get @received]]
            if {$got ne ""} { dict set n carrier_at [$client message FromServerClock [expr {$got * 1000000}]] }
        }
        if {[dict exists $stanza archived]} { dict set n archived [dict get $stanza archived] }
        return $n
    }

    # Autocrypt state from inside a decrypted mail, and only from a signed
    # one (SIGNER the verified signer's fingerprint, "" for none): its own
    # Autocrypt header when the signature is by that very key (M2), the
    # gossip for the mail's other inner recipients and the keys of contact
    # cards (H3), the name and the picture. Of our own mail (another device
    # of ours sent it) the gossip alone.
    # PROVES 0: its domain did not sign it, so it says nothing of whose the
    # key is.
    method LearnInner {own sender r signer signerKey authorized proves} {
        if {$signer eq ""} return
        # Then it teaches nothing under another key than one we hold for them,
        # and changes none; a first key it may bring, as in Delta Chat.
        if {!$own && !$proves} {
            set held [lmap k {public_key verified_key} { Fpr [dict get [$self Peer $sender] $k] }]
            if {$held ne {{} {}} && $signer ni $held} return
        }
        set now [tacky::clock seconds]
        set date [dict get $r date]
        set ops {}
        set me [$client bare]
        if {!$own && $sender ne $me} {
            set ac [::tacky::xmpp::chatmail::autocrypt parse [dict get $r autocrypt]]
            set was [$self Peer $sender]
            set st $was
            if {$ac ne "" && [Fpr [dict get $ac keydata]] eq $signer} {
                # The contact's, from whichever address of theirs.
                dict set ac addr $sender
                dict set ac keydata [PeerKey [dict get $ac keydata]]
                set st [::tacky::xmpp::chatmail::autocrypt update $st $sender $ac $date $now]
                set old [Fpr [dict get $was public_key]]
                if {$old ne "" && [Fpr [dict get $st public_key]] ne $old} {
                    jlog warn "chatmail: the key of $sender changed"
                    $client emit chatmail <KeyChanged> -jid [$self ContactJid $sender] -fpr $signer \
                        -old $old -verified [expr {[dict get $was verified_key] ne ""}]
                }
            }
            # The name and the picture of the newest mail that said one.
            set at [::tacky::xmpp::chatmail::autocrypt Effective $date $now]
            set newer [expr {$at >= [dict getdef $st said_at 0]}]
            set name [string range [string trim [Clean [dict get $r from name]]] 0 255]
            # Told to the gateway, they make a contact of whom they name: not of
            # somebody the stranger rule keeps out, whom we know as a member
            # of a group alone.
            set known [expr {![$self KeptOut $sender]}]
            if {$known && $newer && $name ne "" && $name ne [dict get $st name]} {
                dict set st name $name
                $self HintContact $sender [j name -ns $::tacky::xmpp::client::chatmail::NS -body $name]
            }
            set ua [dict get $r user_avatar]
            if {$known && $newer && $ua ne "" && [string length $ua] <= $::tacky::xmpp::client::chatmail::AVATAR_MAX} {
                $self HintAvatar [$self ContactJid $sender] $ua
            }
            if {$known && $newer && ($name ne "" || $ua ne "")} { dict set st said_at $at }
            if {$st ne $was} { lappend ops {*}[$self PeerOps $sender $st] }
            if {$proves} { lappend ops {*}[$self ProvenOps $sender $signer] }
        }
        # Gossip and cards only from a signer known before this mail (N1),
        # and only a key that is one.
        if {$authorized} {
            set rcpts [dict get $r to]
            foreach g [dict get $r gossip] {
                set gh [::tacky::xmpp::chatmail::autocrypt parse $g]
                if {$gh eq ""} continue
                set a [dict get $gh addr]
                if {$a eq $me || $a eq $sender || $a ni $rcpts} continue
                set was [$self Peer $a]
                dict set gh keydata [PeerKey [dict get $gh keydata]]
                if {[dict get $gh keydata] eq ""} continue
                # A contact we have, at another address: no second one.
                set f [Fpr [dict get $gh keydata]]
                if {[$self Person $f $a] ne $a} {
                    lappend ops {*}[$self RelayOps $f [dict get $gh keydata]]
                    continue
                }
                # It takes no key's place.
                set held [::tacky::xmpp::chatmail::autocrypt key $was]
                if {$held ne "" && [Fpr [dict get $held key]] ne [Fpr [dict get $gh keydata]]} continue
                set st [::tacky::xmpp::chatmail::autocrypt gossip $was $gh $date $now]
                if {$st ne $was} { lappend ops {*}[$self PeerOps $a $st] }
            }
            foreach v [dict get $r vcards] {
                set a [dict get $v email]
                if {![regexp {^[^@\s]+@[^@\s]+$} $a] || [dict get $v key] eq "" || $a eq $me} continue
                if {[string length [dict get $v key]] > $::tacky::xmpp::chatmail::autocrypt::MAX_KEY} continue
                set pst [$self Peer $a]
                if {[dict get $pst public_key] ne "" || [dict get $pst verified_key] ne ""
                        || [dict get $pst gossip_key] ne "" || [PeerKey [dict get $v key]] eq ""} continue
                dict set pst gossip_key [PeerKey [dict get $v key]]
                dict set pst gossip_timestamp $now
                lappend ops {*}[$self PeerOps $a $pst]
            }
        }
        if {[llength $ops]} { $store commit $ops }
    }

    # A picture (BYTES, or 0 for none) told to the gateway for the contact or
    # room TO.
    method HintAvatar {to bytes} {
        if {$to eq ""} return
        set NS $::tacky::xmpp::client::chatmail::NS
        if {$bytes eq "0"} {
            $self Hint $to [j avatar -ns $NS]
        } else {
            $self Hint $to [j avatar -ns $NS -type [ImageType $bytes] \
                -sha1 [binary encode hex [::tacky::crypto::digest sha-1 $bytes]] -body [binary encode base64 $bytes]]
        }
    }

    # A peer's key as it is kept: its holder's newest word on it alone
    # (tacky::openpgp minimal), or "" for what is no key.
    proc PeerKey {key} {
        if {$key eq "" || [catch {::tacky::openpgp minimal $key} k]} { return "" }
        return $k
    }
    proc Fpr {key} {
        if {$key eq "" || [catch {::tacky::openpgp fingerprint $key} f]} { return "" }
        string toupper $f
    }

    proc ImageType {b} {
        if {[string range $b 0 3] eq "\x89PNG"} { return image/png }
        if {[string range $b 0 2] eq "GIF"} { return image/gif }
        if {[string range $b 8 11] eq "WEBP"} { return image/webp }
        return image/jpeg
    }

    # Whether the stranger rule keeps what ADDR writes to us alone out.
    method KeptOut {addr} {
        set jid [$self ContactJid $addr]
        if {$jid eq ""} { return 0 }
        tacky_stranger $client $jid [j message -type chat -from $jid]
    }
    method HintContact {addr payload} {
        if {[set d [$self Home]] ne ""} { $self Hint [JidOf $addr $d] $payload }
    }

    # The plaintext stanza of a decrypted mail.
    method Render {stanza r senderFp} {
        set kids [Kept $stanza]
        set msgid [dict get $r msgid]
        set body [dict get $r text]
        if {[dict get $r cut]} {
            append body "\n\[The end of this message is missing here: its text has [expr {([dict get $r cut] + 1023) / 1024}] KiB.\]"
        }
        # A receipt or a reaction nobody signed is anybody's: the gateway has
        # our public key too.
        if {$senderFp eq "" && ([llength [dict get $r mdn_for]] || [dict get $r is_reaction])} { return "" }
        if {[llength [dict get $r mdn_for]]} {
            # Of several, the newest: displayed is said of all before it.
            set chat [$self ChatOf $stanza]
            set newest [lindex [dict get $r mdn_for] 0]
            set at 0
            foreach id [lrange [dict get $r mdn_for] 0 63] {
                set row [$client message messagestore rowByTarget $chat $id]
                if {$row ne "" && [dict get $row timestamp] > $at} {
                    set at [dict get $row timestamp]
                    set newest $id
                }
            }
            lappend kids [Node displayed [dict create id $newest] {} "" urn:xmpp:chat-markers:0]
            set body ""
        } elseif {[dict get $r is_reaction]} {
            set target [dict get $r in_reply_to]
            if {$target eq ""} { return "" }
            set rs [lmap e [dict get $r reaction] { Node reaction {} {} $e urn:xmpp:reactions:0 }]
            lappend kids [Node reactions [dict create id $target] $rs "" urn:xmpp:reactions:0]
            set body ""
        } elseif {[llength [dict get $r delete_of]]} {
            lappend kids [Node retract [dict create id [lindex [dict get $r delete_of] 0]] {} "" urn:xmpp:message-retract:1]
            lappend kids [Node fallback [dict create for urn:xmpp:message-retract:1] {} "" urn:xmpp:fallback:0]
            set body "Message retracted"
            # A XEP-0424 retraction names one message, a Chat-Delete any
            # number: the others each on its own.
            foreach id [lrange [dict get $r delete_of] 1 99] {
                $self Later RetractToo $stanza [dict merge $r [dict create delete_of [list $id] msgid ""]] $senderFp
            }
        } elseif {[dict get $r edit_of] ne ""} {
            # The newest by its signed Date is what it says, whichever came
            # last: an old one replayed takes nothing back.
            if {$senderFp ne "" && ![$self NewestEdit [dict get $r edit_of] [dict get $r date]]} { return "" }
            lappend kids [Node replace [dict create id [dict get $r edit_of]] {} "" urn:xmpp:message-correct:0]
        } else {
            set half [$self Halves $stanza $r $senderFp]
            if {[dict getdef $half drop 0]} { return "" }
            if {[dict exists $half of]} {
                lappend kids [Node attach-to [dict create id [dict get $half of]] {} "" urn:xmpp:message-attaching:1]
            }
            if {[dict exists $half coming]} {
                # A share with no source yet, only an id (XEP-0447 4.2).
                lappend kids [Node file-sharing [dict create id [dict get $half coming]] [list [Node file {} [list {*}[lmap {tag v} {
                    name name size size
                } {
                    set v [Clean [dict get $r post_file $v]]
                    if {$v eq ""} continue
                    Node $tag {} {} $v
                }]] "" urn:xmpp:file:metadata:0]] "" urn:xmpp:sfs:0]
            }
            # A reply is a mail that quotes: Delta Chat names the chat's last
            # message in In-Reply-To of every mail (core src/chat.rs: the
            # "default parent"), and puts the quoted words on top of one
            # that answers a message (a summary or "..." where that has no
            # text). In-Reply-To alone is the thread and no reply.
            if {[dict get $r in_reply_to] ne "" && [dict get $r quote] ne ""} {
                set attrs [dict create id [dict get $r in_reply_to]]
                set to [$self AuthorOf [$self ChatOf $stanza] [dict get $r in_reply_to]]
                if {$to ne ""} { dict set attrs to $to }
                lappend kids [Node reply $attrs {} "" urn:xmpp:reply:0]
            }
            if {[dict get $r sticker]} {
                lappend kids [Node sticker {} {} "" urn:xmpp:stickers:0]
            }
            foreach f [dict get $r files] {
                set share [$self LandFile $f [dict get $r voice] [dict get $r duration]]
                # The row of a file with no caption has no words; one whose
                # file could not be kept names it.
                if {$share ne ""} {
                    if {[dict exists $half share]} { dict set share attrs id [dict get $half share] }
                    lappend kids $share
                } elseif {$body eq ""} {
                    set body [dict get $f name]
                }
            }
            set loc [dict get $r location]
            if {$loc ne ""} {
                lappend kids [Node geoloc {} [list [Node lat {} {} [dict get $loc lat]] \
                    [Node lon {} {} [dict get $loc lon]]] "" http://jabber.org/protocol/geoloc]
                if {$body eq ""} { set body "geo:[dict get $loc lat],[dict get $loc lon]" }
            }
            if {[dict get $r ephemeral] ne "" && [dict get $r ephemeral] > 0 && $senderFp ne ""} {
                lappend kids [Node ephemeral [dict create timer [dict get $r ephemeral]] {} "" urn:xmpp:ephemeral:0]
            }
        }
        if {$body ne ""} { lappend kids [Node body {} {} $body] }
        # No XEP-0380 hint here: the row's encryption is the marker's
        # (openpgp_decrypted), and message.tcl reads a hint beside a body as
        # a foreign encryption's notice.
        if {$msgid ne ""} { lappend kids [Node origin-id [dict create id $msgid] {} "" urn:xmpp:sid:0] }
        # The signed name is the sender's own word on it (XEP-0172).
        set name [string range [string trim [Clean [dict get $r from name]]] 0 255]
        if {$name ne "" && $senderFp ne "" && ![$self OwnStanza $stanza]
                && [xsearch $stanza -get @type] ne "groupchat"} {
            lappend kids [Node nick {} {} $name http://jabber.org/protocol/nick]
        }
        set attrs [dict get $stanza attrs]
        if {$msgid ne ""} { dict set attrs id $msgid }
        set n [Node message $attrs $kids "" [StanzaNs $stanza]]
        dict set n openpgp_decrypted 1
        # Its files are where LandFile put them, not where a peer says.
        dict set n carrier_files 1
        dict set n sender_fp $senderFp
        # A placeholder this opens moves to when its sender says it was
        # written (message.tcl CarrierAt).
        if {$senderFp ne "" && [dict get $r date] ne ""} { dict set n carrier_at [expr {[dict get $r date] * 1000000}] }
        if {[dict exists $stanza archived]} { dict set n archived [dict get $stanza archived] }
        return $n
    }

    # 1 when an edit of message ID dated DATE is not older than the last one
    # taken, and noted then.
    method NewestEdit {id date} {
        set at [::tacky::xmpp::chatmail::autocrypt Effective $date [tacky::clock seconds]]
        if {$at < [$self Get edit/$id 0]} { return 0 }
        set ops {}
        set have [dict keys $St edit/*]
        if {![dict exists $St edit/$id] && [llength $have] >= $::tacky::xmpp::client::chatmail::MDNS_MAX} {
            foreach k [lrange [lsort -command [mymethod ByValue] $have] 0 99] { lappend ops [$self DelOp $k] }
        }
        lappend ops [$self PutOp edit/$id $at]
        $store commit $ops
        return 1
    }
    method ByValue {a b} { expr {[$self Get $a 0] - [$self Get $b 0]} }

    method RetractToo {stanza r senderFp} {
        set stanza [dict replace $stanza children [lmap c [dict get $stanza children] {
            if {[dict getdef $c ns ""] eq "urn:xmpp:sid:0"} continue
            set c
        }]]
        set kind [expr {[xsearch $stanza -get @type] eq "groupchat" ? "room" : "live"}]
        $self HandOn $stanza $kind [$self Render $stanza $r $senderFp]
    }

    # What the mail R is of a message that comes in two (chatmail::read
    # post_id, is_post), {} for one that is whole. They are joined when one
    # key signed both (SENDERFP) and both are of the chat STANZA is of; their
    # order is the network's. The first to come is the row, the other patches
    # it (message.tcl ParseLateSources):
    #   coming ID    the words, and the file of the mail ID is to come
    #   of ID        a part of the row whose origin-id is ID
    #   share ID     its file is the one the row waits for under ID
    #   drop 1       the row has it, or is gone
    method Halves {stanza r senderFp} {
        set id [dict get $r msgid]
        set post [dict get $r post_id]
        if {$senderFp eq "" || $id eq "" || $post eq $id || ($post eq "" && ![dict get $r is_post])} { return {} }
        set chat [$self ChatOf $stanza]
        if {[xsearch $stanza -get @type] eq "groupchat"} { append chat ?join }
        if {$post ne ""} {
            if {[$self PostRow $chat $post $senderFp] ne "" || [dict exists $Posts [list $senderFp $chat $post]]} {
                $self Del mdn/$id
                $self FileAlias $chat $id $post
                return [dict create of $post]
            }
            set key half/[list $senderFp $chat $post]
            if {![dict exists $St $key]} {
                set have [$self Keys half/*]
                if {[llength $have] >= $::tacky::xmpp::client::chatmail::HALVES_MAX} {
                    set have [lsort -integer -index 0 [lmap k $have { list [dict get [$self Get $k] at] $k }]]
                    $store commit [lmap k [lrange $have 0 99] { $self DelOp [lindex $k 1] }]
                }
                $self Put $key [dict create id $id at [tacky::clock seconds]]
            }
            $self FileAlias $chat $post $id
            return [dict create coming $post]
        }
        # The message came whole, or its words are still to come.
        set first [dict getdef [$self Get half/[list $senderFp $chat $id]] id ""]
        if {$first eq "" || [$self PostRow $chat $id $senderFp] ne ""} {
            dict set Posts [list $senderFp $chat $id] 1
            if {[dict size $Posts] > $::tacky::xmpp::client::chatmail::HALVES_MAX} {
                dict unset Posts [lindex [dict keys $Posts] 0]
            }
            return {}
        }
        $self Del mdn/$id
        # The placeholder this one had is off the chat by then.
        $self Later FileAlias $chat $id $first
        set row [$self PostRow $chat $first $senderFp]
        # Taken back, or deleted here: its file is not kept.
        if {$row eq "" ? [$client message messagestore deletedId $chat $first] : [dict get $row retracted]} { return {drop 1} }
        if {$row ne ""} {
            foreach att [dict get $row attachments] {
                if {[dict getdef $att sfs_id ""] eq $id && [dict getdef $att url ""] ne ""} { return {drop 1} }
            }
        }
        return [dict create of $first share $id]
    }
    # The row of CHAT whose mail was ID, signed with SENDERFP.
    method PostRow {chat id senderFp} {
        foreach row [$client message messagestore rowsByTarget $chat $id] {
            if {[dict get $row origin_id] eq $id && [dict get $row unreadable] eq "" && [dict get $row attached_ts] == 0
                    && [dict get $row sender_fp] eq $senderFp} { return $row }
        }
        return ""
    }
    # Core's replies, reactions and deletions name the mail with the file.
    method FileAlias {chat id target} { $client message messagestore addAlias $chat $id $target }

    # {width W height H} of the picture DATA, {} when its own first bytes do not
    # say (core names neither in a picture's mail) or say what no picture
    # has.
    proc Pixels {mime data} {
        if {![string match image/* $mime]
                || [catch {::tacky_stickers::ImageInfo [string range $data 0 262143]} info]} { return {} }
        lassign $info - w h
        foreach n [list $w $h] {
            if {![string is entier -strict $n] || $n < 1 || $n > 65535} { return {} }
        }
        list width $w height $h
    }

    # A decrypted file part put to rest as an OMEMO file is (file.tcl
    # p2p_land: sealed again on the fly, or plaintext when the user keeps
    # attachments decrypted), its XEP-0447 share naming the p2p: url, which
    # names a cached copy and is never fetched.
    method LandFile {f voice duration} {
        if {![$client has file]} { return "" }
        set data [dict get $f data]
        if {$data eq ""} { return "" }
        set key [::tacky::crypto::random 32]
        set iv [::tacky::crypto::random 12]
        set part [file join [$client cget -cache-dir] attachments chatmail-in \
            "[tacky::clock microseconds]-[string range [binary encode hex [::tacky::crypto::random 4]] 0 7].part"]
        if {[catch {
            file mkdir [file dirname $part]
            set fh [open $part wb]
            try { puts -nonewline $fh [::tacky::omemo::media_encrypt_with $key $iv $data] } finally { close $fh }
            set landed [$client file p2p_land -part $part -name [dict get $f name] -key $key -iv $iv]
        } err]} {
            catch {file delete -- $part}
            jlog warn "chatmail: a file of a mail was not kept: $err"
            return ""
        }
        set mime [dict get $f mime]
        set fileKids [list [Node name {} {} [dict get $f name]] [Node media-type {} {} $mime] \
            [Node size {} {} [string length $data]]]
        foreach {tag n} [Pixels $mime $data] { lappend fileKids [Node $tag {} {} $n] }
        set attrs {}
        # An audio with a length is a voice note to who reads the share
        # (MergeMediaKind): music goes without one.
        set voice [expr {$voice && [string match audio/* $mime]}]
        if {$voice} { dict set attrs disposition inline }
        if {$duration ne "" && ($voice || [string match video/* $mime])} { lappend fileKids [Node length {} {} $duration] }
        Node file-sharing $attrs [list [Node file {} $fileKids "" urn:xmpp:file:metadata:0] \
            [Node sources {} [list [Node url-data [dict create target [dict get $landed url]] {} "" http://jabber.org/protocol/url-data]]]] \
            "" urn:xmpp:sfs:0
    }

    # Whether a row's signer is not the key known as its sender's (KnownKey:
    # verified, accepted, or the first one of somebody written to), for
    # messagestore's rows through message.tcl SenderUntrusted. In a group's
    # room the sender is the member OCCUPANT names (Open, carrier_author); a
    # key known by the group's word alone is trusted by nobody. "" for a
    # sender of no mail chat.
    method senderUntrusted {fromJid fp {occupant ""}} {
        if {![string match pgp:* $fp]} { return "" }
        set fpr [string range $fp 4 end]
        if {[Bare $fromJid] eq [$client bare]} { return [expr {$fpr ne [$client ox fingerprint]}] }
        set addr [$self AddrOf $fromJid]
        if {$addr eq ""} {
            if {[$self GidOf $fromJid] eq ""} { return "" }
            if {$fpr eq [$client ox fingerprint]} { return 0 }
            if {![string match mail:* $occupant]} { return 1 }
            set addr [string range $occupant 5 end]
        }
        expr {[$self KnownKey $addr] ne $fpr}
    }

    # ================================================================ groups

    # H2: a group's members, name and picture change only by the signed mail
    # of a member whose key was KNOWN before (Speaks), once per Message-ID, a
    # change of members only when its signed Date is not older than the last
    # one taken (a replayed old member-added cannot add back a member removed
    # since). A group new here is what such a signer states; the inviter's
    # answer to our own join (JOINED) states it anew, whatever was heard
    # before. One that only somebody unknown states is kept as their word
    # (`by` {ADDR FPR}): shown, told to nobody, written to by nobody, until its
    # signer is known (AdoptGroups) or a known one states it.
    #
    # The record: id name members changed_at named_at (the Date of the newest
    # mail that named the group) name_ts (when it was given its name, 0 for
    # what nobody said) seen, by, former {ADDR
    # AT ...} the ones removed, keys {ADDR FPR ...} the members' keys by the
    # group's word, times {ADDR {ADDED REMOVED} ...} as today's core states
    # them (Chat-Group-Member-Timestamps; 0 for what nobody said), listed_at
    # the Date of the newest member's mail, by which core judges a list stale.
    method GroupHeaders {gid sender r own signer known joined} {
        if {!$own && $signer eq ""} return
        set g [$self Group $gid]
        set by [dict getdef $g by ""]
        set first [expr {$g eq "" || $joined || ($by ne "" && ($known || $own))}]
        if {!$first && $by ne "" && $by ne [list $sender $signer]} return
        if {!$first && $by eq ""} {
            if {!$known} {
                jlog inform "chatmail: a group change by a key not known as its sender's ignored"
                return
            }
            if {!$own && $sender ni [dict getdef $g members {}]} {
                jlog inform "chatmail: a group change from a non-member ignored"
                return
            }
        }
        if {$first} {
            if {$g eq "" && ![$self GroupRoom]} return
            set g [dict create id [dict getdef $g id $gid]]
        }
        set msgid [dict get $r msgid]
        set seen [dict getdef $g seen {}]
        if {$msgid ne "" && $msgid in $seen} return
        # A Date ahead of us would hold off every later change.
        set now [tacky::clock seconds]
        set date [::tacky::xmpp::chatmail::autocrypt Effective [dict get $r date] $now]
        set gr [dict get $r group]
        set before [dict getdef $g members {}]
        set members $before
        set former [dict getdef $g former {}]
        set times [dict getdef $g times {}]
        set changedAt [dict getdef $g changed_at 0]
        # Where the times are stated they alone say who is in, as in core
        # (receive_imf.rs apply_group_changes): a list written by somebody who
        # had not heard of a removal brings nobody back.
        if {$first || (![llength [dict get $gr stamps]] && $date >= $changedAt)} {
            set h [dict get $r headers]
            if {[dict exists $h chat-group-member-removed]} { dict set h chat-group-member-removed [$self RemovedOf $r $g] }
            set res [::tacky::xmpp::chatmail::groups apply $members $h $sender \
                [dict get $r to] [$client bare] $first]
            set members [dict get $res members]
            foreach c [dict get $res changes] {
                lassign $c how a
                # When the others of a group new here were added, this mail
                # does not say.
                if {$first && $how eq "added" && $a ne $sender} {
                    dict set times $a {0 0}
                } else {
                    dict set times $a [Stamped [dict getdef $times $a {0 0}] [expr {$how eq "added"}] $date]
                }
            }
        }
        # Who was added and removed when, as the signer states it.
        foreach {a stamp gone} [dict get $gr stamps] {
            lassign [dict getdef $times $a {0 0}] add rem
            # A minute for the clocks, as core has it: who is added and
            # removed in one second is removed a second later.
            set stamp [expr {min($stamp, $now + 60)}]
            if {$gone} { set rem [expr {max($rem, $stamp)}] } else { set add [expr {max($add, $stamp)}] }
            dict set times $a [list $add $rem]
            set in [expr {$add >= $rem}]
            if {$in && $a ni $members} { lappend members $a }
            if {!$in} {
                set members [lsearch -all -inline -not -exact $members $a]
                # What they wrote before is theirs to have said.
                if {![dict exists $former $a]} { dict set former $a $rem }
            }
        }
        set members [lsort -unique $members]
        if {[llength $members] > $::tacky::xmpp::client::chatmail::MEMBERS_MAX} {
            set members $before
            set times [dict getdef $g times {}]
        }
        set changed [expr {$first || $members ne [lsort -unique $before]}]
        if {$changed} { set changedAt [expr {max($changedAt, $date)}] }
        foreach a $before { if {$a ni $members} { dict set former $a $date } }
        foreach a $members { dict unset former $a }
        # However many one mail states: the oldest go until FORMER_MAX are
        # left, and with them their times below.
        while {[dict size $former] > $::tacky::xmpp::client::chatmail::FORMER_MAX} {
            dict unset former [lindex [dict keys $former] 0]
        }
        set times [dict filter $times script {a t} { expr {$a in $members || [dict exists $former $a]} }]
        # The members' keys by the signer's word, each by the newest mail that
        # says one: a mail read late puts no earlier key back. A record from
        # before the dates were kept has them all of its newest mail.
        set keys [dict getdef $g keys {}]
        set keysAt [dict getdef $g keys_at {}]
        if {$known || $by ne "" || $first} {
            set newer {{a} {
                upvar 1 keys keys keysAt keysAt date date g g
                set at 0
                if {[dict exists $keysAt $a]} {
                    set at [dict get $keysAt $a]
                } elseif {[dict exists $keys $a]} {
                    set at [dict getdef $g listed_at 0]
                }
                if {$date < $at} { return 0 }
                dict set keysAt $a $date
                return 1
            }}
            foreach {a f} [dict get $gr fprs] { if {[apply $newer $a]} { dict set keys $a $f } }
            foreach gs [dict get $r gossip] {
                set gh [::tacky::xmpp::chatmail::autocrypt parse $gs]
                if {$gh eq ""} continue
                dict set gh addr [dict getdef $r at [dict get $gh addr] [dict get $gh addr]]
                if {[dict get $gh addr] in [dict get $r to] && [set f [Fpr [dict get $gh keydata]]] ne ""
                        && [apply $newer [dict get $gh addr]]} {
                    dict set keys [dict get $gh addr] $f
                }
            }
        }
        set keys [dict filter $keys script {a f} { expr {$a in $members && $a ne [$client bare]} }]
        set keysAt [dict filter $keysAt script {a at} { dict exists $keys $a }]
        # The name by the time it was given, as core settles it (receive_imf.rs
        # apply_chat_name_avatar_and_description_changes): stated, or the Date
        # of a mail that says it changes it. At one time the lesser name, so
        # that everybody ends with the same.
        set had [dict getdef $g name ""]
        set name [string range [string trim [Clean [dict get $gr name]]] 0 255]
        set namedAt [dict getdef $g named_at 0]
        set nameTs [dict getdef $g name_ts 0]
        set stamp [dict get $gr name_stamp]
        if {$stamp ne ""} { set stamp [expr {min($stamp, $now + 60)}] } elseif {[dict get $gr name_changed]} { set stamp $date }
        if {$name ne ""} { set namedAt [expr {max($namedAt, $date)}] }
        if {$name ne "" && $had eq ""} {
            if {$stamp ne ""} { set nameTs $stamp }
        } elseif {$name ne "" && $stamp ne "" && $stamp > 0
                && ($stamp > $nameTs || ($stamp == $nameTs && [string compare $name $had] < 0))} {
            set nameTs $stamp
        } else {
            set name $had
        }
        if {$msgid ne ""} { set seen [lrange [list {*}$seen $msgid] end-63 end] }
        $self PutGroup $gid [dict create id [dict getdef $g id $gid] name $name members $members \
            changed_at $changedAt named_at $namedAt name_ts $nameTs seen $seen former $former keys $keys keys_at $keysAt times $times \
            listed_at [expr {max([dict getdef $g listed_at 0], $date)}] \
            by [expr {$known || $own || $joined ? "" : [list $sender $signer]}]]
        # Placeholders of members not known to be ones then.
        if {$changed} { $self Later RetryWaiting }
        if {!$known && !$own && !$joined} return
        # The device that sent our own mail told the gateway itself.
        if {$own} return
        set room [$self RoomJid $gid]
        if {$room eq ""} return
        if {$changed} { $self HintMembers $room $members }
        if {$name ne $had && $name ne ""} {
            $self Hint $room [j name -ns $::tacky::xmpp::client::chatmail::NS -body $name]
        }
        set av [dict get $gr avatar]
        if {$date < $namedAt} { set av "" }
        if {$av eq "0"} {
            $self HintAvatar $room 0
        } elseif {$av ne ""} {
            foreach f [dict get $r files] {
                if {[dict get $f name] eq $av
                        && [string length [dict get $f data]] <= $::tacky::xmpp::client::chatmail::AVATAR_MAX} {
                    $self HintAvatar $room [dict get $f data]
                    break
                }
            }
        }
    }

    # The address of who the mail R removes, "" for nobody: by the key it names
    # when it names one (receive_imf.rs apply_group_changes), ours or that of a
    # member of G; else, of an older app, the address.
    method RemovedOf {r g} {
        set gr [dict get $r group]
        set addr [dict getdef $gr member_removed ""]
        set fpr [dict getdef $gr member_removed_fpr ""]
        if {$fpr eq "" || $addr eq ""} { return $addr }
        if {$fpr eq [$client ox fingerprint]} { return [$client bare] }
        foreach a [dict getdef $g members {}] {
            if {$a ne [$client bare] && $fpr in [list [$self StatedFpr $a] [dict getdef [dict getdef $g keys {}] $a ""]]} { return $a }
        }
        return ""
    }

    # The mail R with every member it names by a key of a contact's of ours, or
    # by our own, under the address we know them by; `at` which was which. A
    # signer knows a person by the address they last wrote from.
    method ByKey {r} {
        set gr [dict get $r group]
        set at {}
        set named [list {*}[dict get $gr fprs] {*}[dict get $gr past_fprs]]
        foreach gs [dict get $r gossip] {
            set gh [::tacky::xmpp::chatmail::autocrypt parse $gs]
            if {$gh ne ""} { lappend named [dict get $gh addr] [Fpr [dict get $gh keydata]] }
        }
        foreach {a f} $named {
            if {$f eq ""} continue
            set w [if {$f eq [$client ox fingerprint]} {$client bare} else {$self Person $f $a}]
            if {$w ne $a} { dict set at $a $w }
        }
        dict set r at $at
        if {![dict size $at]} { return $r }
        set as [list apply {{at a} { dict getdef $at $a $a }} $at]
        dict set r to [lsort -unique [lmap a [dict get $r to] { {*}$as $a }]]
        foreach k {past} { dict set r group $k [lmap a [dict get $gr $k] { {*}$as $a }] }
        foreach k {member_added member_removed} {
            dict set r group $k [{*}$as [dict get $gr $k]]
            set h chat-group-[string map {_ -} $k]
            if {[dict exists $r headers $h]} { dict set r headers $h [dict get $r group $k] }
        }
        dict set r group fprs [concat {*}[lmap {a f} [dict get $gr fprs] { list [{*}$as $a] $f }]]
        dict set r group stamps [concat {*}[lmap {a t gone} [dict get $gr stamps] { list [{*}$as $a] $t $gone }]]
        return $r
    }

    # A member's {ADDED REMOVED} once added (IN 1) or removed at AT: the later
    # of the two says which, and at one time it is the adding (core's
    # chats_contacts).
    proc Stamped {t in at} {
        lassign $t add rem
        if {$in} { list [expr {max($rem, $at)}] $rem } else { list $add [expr {max($add + 1, $at)}] }
    }

    # What a mail to the group G states of its list, as today's core does
    # (mimefactory.rs, from_msg and render_headers): {to past stamps fprs} for
    # chatmail::compose. TO is every member but us, or us alone; past who was
    # removed in the last 60 days. No times from a list nobody confirmed for
    # as long (a backup restored). The keys are the ones we encrypt to: all
    # of TO's or none, since they are matched by their places.
    method GroupState {g} {
        set DAYS60 [expr {60 * 86400}]
        set now [tacky::clock seconds]
        set me [$client bare]
        set members [dict getdef $g members {}]
        set to [lsearch -all -inline -not -exact $members $me]
        if {![llength $to]} { set to [list $me] }
        set times [dict getdef $g times {}]
        set stamps [lmap a $to { lindex [dict getdef $times $a {0 0}] 0 }]
        set past {}
        dict for {a at} [dict getdef $g former {}] {
            # When they were removed, not when we heard of it: a later word
            # could undo an adding we do not know of.
            set rem [lindex [dict getdef $times $a {0 0}] 1]
            if {$rem == 0} { set rem $at }
            if {$a in $members || $rem + $DAYS60 <= $now} continue
            lappend past $a
            lappend stamps $rem
        }
        set listed [expr {max([dict getdef $g listed_at 0], [dict getdef $g changed_at 0])}]
        if {$now + 60 >= $listed + $DAYS60} { set stamps {} }
        set fprs [lmap a $to { $self StatedFpr $a }]
        if {"" in $fprs} {
            set fprs {}
        } else {
            set more [lmap a $past { $self StatedFpr $a }]
            if {"" ni $more} { lappend fprs {*}$more }
        }
        dict create to $to past $past stamps $stamps fprs $fprs
    }
    method StatedFpr {addr} {
        if {$addr eq [$client bare]} { return [$client ox fingerprint] }
        Fpr [dict getdef [::tacky::xmpp::chatmail::autocrypt key [$self Peer $addr]] key ""]
    }

    # Whether another group can be kept: the oldest nobody known stated makes
    # way, then the least lately heard of those we are not in or never wrote
    # to. Its rows stay, and its next mail states it anew.
    method GroupRoom {} {
        set all [dict keys $St group/*]
        if {[llength $all] < $::tacky::xmpp::client::chatmail::GROUPS_MAX} { return 1 }
        set old {}
        set known {}
        foreach k $all {
            set g [$self Get $k]
            if {[dict getdef $g by ""] ne ""} { lappend old [list [dict getdef $g changed_at 0] $k]; continue }
            lappend known [list [expr {max([dict getdef $g listed_at 0], [dict getdef $g changed_at 0])}] $k]
        }
        if {[llength $old]} {
            $self Del [lindex [lsort -integer -index 0 $old] 0 1]
            return 1
        }
        foreach e [lsort -integer -index 0 $known] {
            set g [$self Get [lindex $e 1]]
            set room [$self RoomJid [dict get $g id]]
            if {[$client bare] in [dict get $g members]
                    && ($room eq "" || [$client message messagestore hasOwn $room?join])} continue
            $self Del [lindex $e 1]
            return 1
        }
        jlog warn "chatmail: a new group not kept: [llength $all] are"
        return 0
    }

    # ADDR's key is known now (written to, accepted, verified): the groups only
    # their word stated are groups of ours, and the gateway hears of them.
    method AdoptGroups {addr} {
        foreach k [$self Keys group/*] {
            set g [$self Get $k]
            lassign [dict getdef $g by ""] a f
            if {$a ne $addr || ![$self Speaks $a $f]} continue
            set gid [dict get $g id]
            $self PutGroup $gid [dict replace $g by ""]
            set room [$self RoomJid $gid]
            if {$room eq ""} continue
            $self HintMembers $room [dict get $g members]
            if {[dict get $g name] ne ""} {
                $self Hint $room [j name -ns $::tacky::xmpp::client::chatmail::NS -body [dict get $g name]]
            }
        }
    }

    method RoomJid {gid} {
        set d [$self GroupDomain $gid]
        if {$d eq ""} { return "" }
        return [$self RoomLocal $gid]@$d
    }
    # The members to the gateway: each by the key we know them by, with all
    # their addresses (mail-0.md), the first the one of their contact here. By
    # an address alone where there is no key, and to a gateway that takes no
    # other (bad-request).
    method HintMembers {room members} {
        set old [dict exists $OldMembers [jid domain $room]]
        set me [$client bare]
        set payload [j members -ns $::tacky::xmpp::client::chatmail::NS {
            foreach m $members {
                if {$m eq $me} continue
                set name [dict getdef [$self Peer $m] name ""]
                set fpr [if {!$old} {$self StatedFpr $m}]
                if {$fpr eq ""} {
                    j member -addr $m -name $name
                } else {
                    j member -fpr $fpr -name $name { foreach a [$self Reach $m] { j addr -body $a } }
                }
            }
        }]
        $self Hint $room $payload [if {!$old} {$self Cb OnMembersHinted $room $members}]
    }
    method OnMembersHinted {room members stanza} {
        if {[xsearch $stanza -get @type] eq "error" && "bad-request" in [xsearch $stanza error * -gather tag]
                && ![dict exists $OldMembers [jid domain $room]]} {
            dict set OldMembers [jid domain $room] 1
            $self HintMembers $room $members
            return
        }
        $self OnHinted $room $stanza
    }
    # The gateways that know a member by one address alone, this session.
    variable OldMembers {}

    # ================================================================ SecureJoin

    # A cleartext step: the joiner's vc-request (or vg-request) to us, live
    # or from the archive. Its key is its own Autocrypt header's, which the
    # next step must be signed by: nothing is kept of it (anyone can write
    # one). Answered once in a while per joiner, however often it comes.
    method ClearStep {mail} {
        if {![$self CanOpen] || [xsearch $mail auth -get @dkim] eq "fail"} return
        set sender [string tolower [xsearch $mail -get @from]]
        if {$sender eq "" || $sender eq [$client bare] || ![$self Fresh [xsearch $mail -get @id]]} return
        set h [OuterHeaders $mail]
        set step [::tacky::xmpp::chatmail::securejoin step $h]
        if {[dict get $step step] ne "request"} return
        set i [$self Get invite/[dict get $step inv]]
        set now [tacky::clock seconds]
        if {$i eq "" || [dict getdef $i expires 0] < $now} {
            jlog inform "chatmail: a SecureJoin request for no live invite of ours ignored"
            return
        }
        set ac [::tacky::xmpp::chatmail::autocrypt parse [dict getdef $h autocrypt ""]]
        if {$ac eq "" || [dict get $ac addr] ne $sender
                || [catch {::tacky::openpgp fingerprint [dict get $ac keydata]}]} {
            jlog inform "chatmail: a SecureJoin request with no key ignored"
            return
        }
        if {![$self Asks invite/[dict get $step inv] $sender [Fpr [dict get $ac keydata]]]} return
        set kind [expr {[dict getdef $i gid ""] ne "" ? "vg" : "vc"}]
        $self SendStep $sender [list Secure-Join $kind-auth-required] [dict get $ac keydata]
        $client emit chatmail <SecureJoin> -jid [$self ContactJid $sender] -step auth-required -role inviter \
            -group [dict getdef $i gid ""]
    }

    # A request of ADDR's to our invite KEY, with the key FPR ("" where it
    # names none): 1 when it is to be answered. The same key's once in a while,
    # and few keys for one address: each is a mail of ours. The invite notes
    # whose request it has: only its key's next step goes on.
    method Asks {key addr fpr} {
        set now [tacky::clock seconds]
        set was [lmap a [dict getdef $Answered $addr {}] { if {$now - [lindex $a 0] > 600} continue; set a }]
        foreach a $was {
            if {[lindex $a 1] eq $fpr && $now - [lindex $a 0] < $::tacky::xmpp::client::chatmail::ANSWER_AGAIN} { return 0 }
        }
        if {[llength $was] >= 5} { return 0 }
        dict unset Answered $addr
        dict set Answered $addr [list {*}$was [list $now $fpr]]
        if {[dict size $Answered] > 1000} { dict unset Answered [lindex [dict keys $Answered] 0] }
        set i [$self Get $key]
        set asked [dict getdef $i asked {}]
        dict unset asked [list $addr $fpr]
        dict set asked [list $addr $fpr] $now
        if {[dict size $asked] > 100} { dict unset asked [lindex [dict keys $asked] 0] }
        $self Put $key [dict replace $i asked $asked]
        return 1
    }

    # SecureJoin v3's first two steps (chatmail core src/securejoin.rs), CT a
    # mail from SENDER under a passphrase: the inviter's answer to our join, or a request to a 1:1 invite of ours. Which it is the
    # secret says that opens it; under none it is not for this device.
    method SealedStep {sender mail ct} {
        if {[string length $ct] > $::tacky::xmpp::client::chatmail::INLINE_MAX || [xsearch $mail auth -get @dkim] eq "fail"} return
        foreach k [$self Keys join/*] {
            set j [$self Get $k]
            # Of the address we asked, or another the code names.
            if {$sender ni [list [string range $k 5 end] {*}[dict getdef $j addrs {}]]
                    || [dict get $j step] ne "requested" || [dict getdef $j gid ""] ne ""} continue
            set secret [::tacky::xmpp::chatmail::securejoin secret [dict get $j fpr] [dict get $j auth]]
            set r [SealedRead $ct $secret]
            if {$r ne ""} {
                set StepTaken 1
                $self PubkeyCame $sender [string range $k 5 end] $j $r $ct $secret
                return
            }
        }
        set now [tacky::clock seconds]
        foreach k [$self Keys invite/*] {
            set i [$self Get $k]
            if {[dict getdef $i gid ""] ne "" || [dict getdef $i expires 0] < $now} continue
            set secret [::tacky::xmpp::chatmail::securejoin secret [$client ox fingerprint] [dict get $i auth]]
            set r [SealedRead $ct $secret]
            if {$r eq ""} continue
            set StepTaken 1
            $self PubkeyAsked $sender $k $r $secret
            return
        }
        jlog inform "chatmail: a mail from $sender under a passphrase of no invite here"
    }
    # The mail CT under SECRET read, nothing said of who signed it; "" when it
    # does not open.
    proc SealedRead {ct secret} {
        if {[catch {::tacky::xmpp::chatmail read [dict get [::tacky::openpgp symmetric_decrypt $ct $secret -max 1048576] plain]} r]} { return "" }
        return $r
    }

    # vc-request-pubkey to our invite KEY: whoever sends it has the code. It
    # names no key of theirs; ours goes back, signed, under the same secret.
    method PubkeyAsked {sender key r secret} {
        set s [dict get $r securejoin]
        set auth [dict get [$self Get $key] auth]
        if {[dict get $s step] ne "request-pubkey" || [dict get $r from addr] ne $sender
                || ![::tacky::crypto::equal [encoding convertto utf-8 $auth] [encoding convertto utf-8 [dict get $s auth]]]} {
            jlog warn "chatmail: a SecureJoin request from $sender that does not fit refused"
            return
        }
        if {![$self Fresh [dict get $r msgid]] || ![$self Asks $key $sender ""]} return
        $self SendSealed [list $sender] [list Secure-Join vc-pubkey Secure-Join-Auth $auth] $secret 1
        $client emit chatmail <SecureJoin> -jid [$self ContactJid $sender] -step auth-required -role inviter -group ""
    }

    # vc-pubkey, the answer to our join J of INVITER: signed by the key it
    # brings, which must be the code's.
    method PubkeyCame {sender inviter j r ct secret} {
        set ac [::tacky::xmpp::chatmail::autocrypt parse [dict get $r autocrypt]]
        if {[dict get $r securejoin step] ne "pubkey" || [dict get $r from addr] ne $sender
                || $ac eq "" || [dict get $ac addr] ne $sender || ![$self JoinLive $j [dict get $r date]]} {
            jlog warn "chatmail: a SecureJoin answer from $sender that does not fit ignored"
            return
        }
        set key [dict get $ac keydata]
        if {[catch {::tacky::openpgp symmetric_decrypt $ct $secret -max 1048576 -verify [list $key]} d] || ![dict get $d valid]} {
            jlog warn "chatmail: an unsigned SecureJoin answer from $sender ignored"
            return
        }
        $self InviterAnswered $inviter $j [Fpr $key] $key
    }

    # A sealed step to ADDRS under SECRET; SIGNED 1 with our key in it and our
    # signature. As core has it (src/mimefactory.rs symm_encrypted_securejoin_message,
    # non_chat_headers): no Chat-Version, no name, no reader named, not
    # compressed.
    method SendSealed {addrs hdrs secret signed} {
        set msgid [::tacky::xmpp::chatmail::groups msgid [jid domain [$client bare]]]
        set opts [dict create from [dict create addr [$client bare]] msgid $msgid subject Secure-Join text Secure-Join \
            chat_version 0 securejoin $hdrs]
        set sign {}
        if {$signed} {
            dict set opts autocrypt [::tacky::xmpp::chatmail::autocrypt header [$client bare] [$client ox public]]
            set sign [list -sign [$client ox secret]]
        }
        set ct [::tacky::openpgp symmetric_encrypt [dict get [::tacky::xmpp::chatmail compose $opts] message] $secret {*}$sign]
        $self WriteMail [dict create kind step chat [$self ContactJid [lindex $addrs 0]] msgid $msgid] $addrs {} encrypted $ct
    }

    method ContactJid {addr} {
        if {[set d [$self Home]] ne ""} { return [JidOf $addr $d] }
        return ""
    }

    # An encrypted step from SENDER. SIGNER is the fingerprint of the key
    # whose signature verified ("" for none), SIGNERKEY that key: every step
    # needs it, and the key that ends up verified is always the one whose
    # fingerprint is the code's (C1, C2), never whatever key is current.
    # SENDER is the contact, ENVELOPE the address the mail is from.
    # 1 when it ended a join of ours into a group.
    method EncStep {sender r signer signerKey envelope} {
        set s [dict get $r securejoin]
        if {$signer eq ""} {
            jlog warn "chatmail: an unsigned SecureJoin step from $sender ignored"
            return 0
        }
        set gossipOk 0
        foreach g [dict get $r gossip] {
            set gh [::tacky::xmpp::chatmail::autocrypt parse $g]
            if {$gh ne "" && [dict get $gh addr] eq [$client bare]
                    && ![catch {::tacky::openpgp fingerprint [dict get $gh keydata]} f]
                    && [string toupper $f] eq [$client ox fingerprint]} { set gossipOk 1 }
        }
        switch -- [dict get $s step] {
            auth-required {
                # Joiner: signed by the code's key.
                set j [$self Get join/$sender]
                if {$j eq "" || [dict get $j step] ne "requested"
                        || ![$self JoinLive $j [dict get $r date]]} { return 0 }
                $self InviterAnswered $sender $j $signer $signerKey
            }
            request-with-auth {
                # Inviter: AUTH one of our live invites, the fingerprint the
                # signer's, our own key gossiped to us.
                set auth [dict get $s auth]
                set inv ""
                set now [tacky::clock seconds]
                foreach k [$self Keys invite/*] {
                    set iv [$self Get $k]
                    if {[dict getdef $iv expires 0] < $now} continue
                    if {[::tacky::crypto::equal [encoding convertto utf-8 [dict getdef $iv auth ""]] \
                            [encoding convertto utf-8 $auth]]} { set inv $k }
                }
                if {$inv eq "" || !$gossipOk || $signer ne [dict get $s fpr]} {
                    jlog warn "chatmail: a SecureJoin request-with-auth from $sender refused"
                    return 0
                }
                set i [$self Get $inv]
                # A step replayed after the joiner was verified again (with
                # another key, by a newer one) does not bring the old key back.
                set at [::tacky::xmpp::chatmail::autocrypt Effective [dict get $r date] $now]
                # Nor is the step that verified them taken a second time: its
                # date is the one kept (Verify), and what remembers a mail
                # read (Fresh) is gone with a restart.
                if {$at <= [dict getdef [$self Peer $sender] step_at 0]} {
                    jlog warn "chatmail: an old SecureJoin step from $sender ignored"
                    return 0
                }
                # Bound to a request of this address and key that this invite
                # answered. A sealed one named no key: the first that comes
                # back is the one it was for.
                set asked [dict getdef $i asked {}]
                if {![dict exists $asked [list $envelope $signer]] && [dict exists $asked [list $envelope ""]]} {
                    dict unset asked [list $envelope ""]
                    dict set asked [list $envelope $signer] $now
                    $self Put $inv [dict replace $i asked $asked]
                }
                if {![dict exists $asked [list $envelope $signer]]} {
                    jlog warn "chatmail: a SecureJoin request-with-auth from $sender that asked for nothing refused"
                    return 0
                }
                # A request is answered once: used, it is no request any more,
                # and the same step handed in again (by whoever holds the
                # stanzas: the gateway, the server, our own archive) asks for
                # nothing. A new join asks anew.
                dict unset asked [list $envelope $signer]
                $self Put $inv [dict replace $i asked $asked]
                set offer [dict create key [binary encode base64 $signerKey] fpr $signer at $at \
                    gid [dict getdef $i gid ""]]
                # Whoever has the code can write in this address's name: a key
                # verified before stays until the user says otherwise
                # (accept_key).
                set known [$self VerifiedFpr $sender]
                if {$known ne "" && $known ne $signer} {
                    jlog warn "chatmail: $sender answered our invite with another key than the verified one; the user decides"
                    $self Put offer/$sender $offer
                    $client emit chatmail <KeyChanged> -jid [$self ContactJid $sender] -fpr $signer -old $known -verified 1
                    return 0
                }
                $self InviteDone $sender $offer
            }
            contact-confirm {
                set j [$self Get join/$sender]
                if {$j eq "" || [dict get $j step] ne "auth-sent" || [dict getdef $j gid ""] ne ""
                        || ![$self JoinLive $j [dict get $r date]] || $signer ne [dict get $j fpr]} { return 0 }
                $self JoinDone $sender $j
            }
            member-added {
                # A group join ends on the inviter's signed vg-member-added
                # naming us, for the group the code named (C2). Current
                # chatmail core still sends it so: securejoin.rs (Alice, the
                # inviter, on vg-request-with-auth) calls
                # add_contact_to_chat_ext(..., from_handshake = true), and
                # mimefactory.rs writes for SystemMessage::MemberAddedToGroup
                # with DC_FROM_HANDSHAKE `Secure-Join: vg-member-added` beside
                # Chat-Group-Member-Added (and Chat-Group-Member-Added-Fpr)
                # on the group's member-added mail (core main).
                set j [$self Get join/$sender]
                set gid [dict getdef [dict get $r group] id ""]
                if {$j eq "" || [dict get $j step] ne "auth-sent" || [dict getdef $j gid ""] eq ""
                        || [dict get $j gid] ne $gid
                        || [dict getdef [dict get $r group] member_added ""] ne [$client bare]
                        || $signer ne [dict get $j fpr]} { return 0 }
                $self JoinDone $sender $j
                return 1
            }
            default {}
        }
        return 0
    }

    # The joiner has the inviter's key (vc-auth-required, or v3's vc-pubkey),
    # SIGNERKEY, whose signature on it verified: the code's, or no answer.
    method InviterAnswered {sender j signer signerKey} {
        if {$signer ne [dict get $j fpr]} {
            jlog warn "chatmail: a SecureJoin answer from $sender whose key is not the code's"
            # Told once; anybody can send one, so the genuine one is still
            # waited for.
            if {![dict getdef $j failed 0]} {
                $self Put join/$sender [dict replace $j failed 1]
                $self Later SubscribesAgain
                $client emit chatmail <SecureJoin> -jid [$self ContactJid $sender] -step failed -role joiner \
                    -group [dict getdef $j gid ""] -reason key_mismatch
            }
            return
        }
        set kind [expr {[dict getdef $j gid ""] ne "" ? "vg" : "vc"}]
        set hdrs [list Secure-Join $kind-request-with-auth Secure-Join-Auth [dict get $j auth] \
            Secure-Join-Fingerprint [$client ox fingerprint]]
        if {[dict getdef $j gid ""] ne ""} { lappend hdrs Secure-Join-Group [dict get $j gid] }
        $self SendStep $sender $hdrs $signerKey
        dict set j step auth-sent
        dict unset j failed
        dict set j key [binary encode base64 $signerKey]
        $self Put join/$sender $j
        $client emit chatmail <SecureJoin> -jid [$self ContactJid $sender] -step request-with-auth -role joiner \
            -group [dict getdef $j gid ""]
    }

    # The inviter's end: OFFER's key verified, the joiner told (a group: added
    # to it).
    method InviteDone {sender offer} {
        set key [binary decode base64 [dict get $offer key]]
        set gid [dict get $offer gid]
        $self Verify $sender $key [dict get $offer at]
        if {$gid eq ""} {
            $self SendStep $sender [list Secure-Join vc-contact-confirm] $key
        } else {
            $self AddMemberMail $gid $sender 1
        }
        $client emit chatmail <SecureJoin> -jid [$self ContactJid $sender] -step done -role inviter -group $gid
    }

    # The user's word on a contact's other key FPR (<KeyChanged>): the one
    # an answered invite is waiting on, which is verified and the invite goes
    # on; or, for a contact nobody verified, the one their mail is signed by
    # now, which then speaks for them as the old one did.
    tackymethod accept_key {args} {
        set addr [$self AddrOf [dict get $args -jid]]
        if {$addr eq ""} { error "chatmail accept_key: [dict get $args -jid] is no Delta Chat contact" }
        set fpr [string toupper [string map {" " ""} [dict get $args -fpr]]]
        set offer [$self Get offer/$addr]
        if {$offer ne "" && [dict get $offer fpr] eq $fpr} {
            $self Del offer/$addr
            $self InviteDone $addr $offer
            return
        }
        set st [$self Peer $addr]
        if {[dict get $st verified_key] eq "" && [Fpr [dict get $st public_key]] eq $fpr && $fpr ne ""} {
            dict set st accepted_fpr $fpr
            $self SavePeer $addr $st
            $self AdoptGroups $addr
            return
        }
        return -code error -errorcode {CHATMAIL NO_OFFER} \
            "no such key is waiting for $addr: exchange an invite"
    }

    # Whether a step dated DATE can answer the join J: not one from before
    # we asked (a replay of an earlier join; an hour for the clocks).
    method JoinLive {j date} {
        expr {$date eq "" || $date >= [dict getdef $j at 0] - 3600}
    }

    # The joiner's end: the key checked at auth-required (its fingerprint
    # the code's) is the one verified.
    method JoinDone {sender j} {
        set key ""
        catch {set key [binary decode base64 [dict getdef $j key ""]]}
        if {$key ne "" && ![catch {::tacky::openpgp fingerprint $key} f]
                && [string toupper $f] eq [dict get $j fpr]} {
            $self Verify $sender $key
        }
        $self Del join/$sender
        $client emit chatmail <SecureJoin> -jid [$self ContactJid $sender] -step done -role joiner -group [dict getdef $j gid ""]
    }

    # KEY confirmed as ADDR's by SecureJoin: the one to encrypt to and to be
    # signed by from here on, an older Autocrypt or gossiped one let go.
    method Verify {addr key {at ""}} {
        set st [$self Peer $addr]
        set key [PeerKey $key]
        if {$key eq ""} return
        dict set st verified_key $key
        dict set st verified_at [tacky::clock seconds]
        set old [Fpr [dict get $st public_key]]
        dict set st public_key $key
        dict set st gossip_key ""
        dict set st first_fpr [Fpr $key]
        if {$at ne ""} { dict set st step_at $at }
        $self SavePeer $addr $st
        $self Put who/[Fpr $key] $addr
        $self Later SubscribesAgain
        $self AdoptGroups $addr
        if {$old ne "" && $old ne [Fpr $key]} {
            $client emit chatmail <KeyChanged> -jid [$self ContactJid $addr] -fpr [Fpr $key] -old $old -verified 0
        }
        catch {
            $client emit chatmail <Verified> -jid [$self ContactJid $addr] \
                -fpr [string toupper [::tacky::openpgp fingerprint $key]]
        }
    }

    # A SecureJoin step mail, encrypted to KEY (and us), its recipient's key
    # gossiped (chatmail core ignores a step without it).
    method SendStep {addr hdrs key} {
        set msgid [::tacky::xmpp::chatmail::groups msgid [jid domain [$client bare]]]
        set opts [dict create from [dict create addr [$client bare]] to [list $addr] msgid $msgid \
            text [::tacky::xmpp::chatmail::securejoin body [lindex $hdrs 1]] securejoin $hdrs \
            autocrypt [::tacky::xmpp::chatmail::autocrypt header [$client bare] [$client ox public]] \
            gossip [list [::tacky::xmpp::chatmail::autocrypt header $addr $key nopreference]]]
        set c [::tacky::xmpp::chatmail compose $opts]
        if {[catch {::tacky::openpgp encrypt [dict get $c message] -to [list $key [$client ox public]] \
                -sign [$client ox secret] -compress 0} ct]} {
            jlog warn "chatmail: a SecureJoin step was not encrypted"
            return
        }
        $self WriteMail [dict create kind step chat [$self ContactJid $addr] msgid $msgid] [$self ReachKey $key $addr] {} encrypted $ct
    }

    method NeedGateway {} {
        set d [$self Home]
        if {$d eq ""} {
            return -code error -errorcode {CHATMAIL NO_GATEWAY} "no Delta Chat gateway on this server"
        }
        return $d
    }

    tackymethod invite {args} {
        $self NeedGateway
        set fpr [$client ox fingerprint]
        if {$fpr eq ""} {
            return -code error -errorcode {CHATMAIL NO_KEY} "no OpenPGP key yet: ox ensure first"
        }
        set room [dict getdef $args -room ""]
        set gid ""
        set gname ""
        if {$room ne ""} {
            set gid [$self GidOf $room]
            if {$gid eq ""} { error "chatmail invite: $room is no Delta Chat group" }
            set gid [$self GroupId $gid]
            set gname [dict getdef [$self Group $gid] name $gid]
        }
        if {[llength [$self Keys invite/*]] >= $::tacky::xmpp::client::chatmail::INVITES_MAX} {
            $self Del [lindex [lsort -command [mymethod ByExpiry] [$self Keys invite/*]] 0]
        }
        set inv [::tacky::xmpp::chatmail::securejoin token]
        set auth [::tacky::xmpp::chatmail::securejoin token]
        set expires [expr {[tacky::clock seconds] + $::tacky::xmpp::client::chatmail::INVITE_TTL}]
        $self Put invite/$inv [dict create auth $auth gid $gid group $gname expires $expires]
        set me [$client bare]
        set name [jid username $me]
        set ca [list -fpr $fpr -addr $me -name $name -inv $inv -auth $auth]
        # A group is joined the classic way as yet: its code does not say v=3.
        if {$gid ne ""} { lappend ca -group $gname -gid $gid } else { lappend ca -v3 1 }
        foreach d [list [$self NeedGateway]] {
            if {$gid ne ""} {
                $self Hint $d [j invite -ns $::tacky::xmpp::client::chatmail::NS -inv $inv -expires $expires -group $gid]
            } else {
                $self Hint $d [j invite -ns $::tacky::xmpp::client::chatmail::NS -inv $inv -expires $expires]
            }
        }
        dict create code [::tacky::xmpp::chatmail::securejoin code {*}$ca] \
            link [::tacky::xmpp::chatmail::securejoin link {*}$ca] fpr $fpr expires $expires
    }
    method ByExpiry {a b} {
        expr {[dict getdef [$self Get $a] expires 0] - [dict getdef [$self Get $b] expires 0]}
    }

    tackymethod join {args} {
        set c [::tacky::xmpp::chatmail::securejoin parse [dict get $args -code]]
        if {[dict get $c inv] eq "" && [dict get $c gid] ne ""} {
            return -code error -errorcode {CHATMAIL REFUSED v3} \
                "this group's invite needs a newer SecureJoin than this version speaks"
        }
        set addr [dict get $c addr]
        if {$addr eq [$client bare]} { error "chatmail join: that is our own invite" }
        set domain [$self NeedGateway]
        if {[$client ox fingerprint] eq ""} {
            return -code error -errorcode {CHATMAIL NO_KEY} "no OpenPGP key yet: ox ensure first"
        }
        # A person is a key: a code with a contact's is a join with them,
        # whatever address it names.
        set holder [$self Holder [dict get $c fpr]]
        if {$holder ne ""} { set addr $holder }
        # A code naming another key than the one we have for its address,
        # verified or not: the user is asked, a code can say anything.
        foreach known [list [$self KnownKey $addr] \
                [Fpr [dict getdef [::tacky::xmpp::chatmail::autocrypt key [$self Peer $addr]] key ""]]] {
            if {$known ne "" && $known ne [dict get $c fpr] && ![string is true -strict [dict getdef $args -replace_key 0]]} {
                return -code error -errorcode [list CHATMAIL KEY_DIFFERS [dict get $c fpr]] \
                    "this invite names another key for $addr than the one known"
            }
        }
        # A chat that is there already, with nobody's key in it: the code
        # would quietly put one into it, and a code is anybody's text. The
        # user is asked as for another key; where there is no chat, nothing
        # is asked, nor for the code of a join that is under way (asked
        # then, and what was written since waits for its key).
        if {[$self KnownKey $addr] eq "" && [::tacky::xmpp::chatmail::autocrypt key [$self Peer $addr]] eq ""
                && [dict getdef [$self Get join/$addr] fpr ""] ne [dict get $c fpr]
                && ![string is true -strict [dict getdef $args -replace_key 0]]
                && ![catch {$client message messagestore hasChat [Bare [JidOf $addr $domain]]} has] && $has} {
            return -code error -errorcode [list CHATMAIL CHAT_EXISTS $addr] \
                "there is a chat with $addr already and no key of theirs: this invite would give it one"
        }
        $self Put join/$addr [dict create fpr [dict get $c fpr] inv [dict get $c inv] auth [dict get $c auth] \
            gid [dict get $c gid] group [dict get $c group] addrs [dict get $c addrs] step requested at [tacky::clock seconds]]
        # v3's first step is sealed with the code's secret, to every address the
        # inviter names there; the answer may come from any of them.
        if {[dict get $c v3] && [dict get $c gid] eq ""} {
            $self SendSealed [dict get $c addrs] [list Secure-Join vc-request-pubkey Secure-Join-Auth [dict get $c auth]] \
                [::tacky::xmpp::chatmail::securejoin secret [dict get $c fpr] [dict get $c auth]] 0
            set to [JidOf $addr $domain]
            $client emit chatmail <SecureJoin> -jid $to -step request -role joiner -group ""
            return $to
        }
        # The first step in the clear: the gateway adds our Autocrypt header.
        set kind [expr {[dict get $c gid] ne "" ? "vg" : "vc"}]
        set body [::tacky::xmpp::chatmail::mime entity -type multipart/mixed -parts [list \
            [::tacky::xmpp::chatmail::mime entity -type text/plain -body "Secure-Join: $kind-request"]]]
        set to [JidOf $addr $domain]
        set msgid [::tacky::xmpp::chatmail::groups msgid [jid domain [$client bare]]]
        $client write [j message -to [JidOf [dict get $c addr] $domain] -type chat -id $msgid {
            j mail -ns $::tacky::xmpp::client::chatmail::NS -id $msgid {
                j to -body [dict get $c addr]
                j header -name Secure-Join -body $kind-request
                j header -name Secure-Join-Invitenumber -body [dict get $c inv]
                j mime -body [binary encode base64 $body]
            }
            j store -ns urn:xmpp:hints
        }]
        $client emit chatmail <SecureJoin> -jid $to -step request -role joiner -group [dict get $c gid]
        if {[dict get $c gid] ne ""} { return [Bare [$self RoomLocal [dict get $c gid]]@$domain] }
        return $to
    }

    # ================================================================ sending

    # message.tcl's words for what it asks about: a file, an album (a mail
    # each), a reaction and forwarding out are carried, the rest is refused.
    method RefuseWrite {what} {
        if {$what in {"a file" "an album" "a reaction" "forwarding"}} return
        return -code error -errorcode [list CHATMAIL REFUSED $what] "$what is not available in a Delta Chat chat"
    }

    # The recipients of CHAT: {to members gid}.
    method Recipients {chat} {
        set addr [$self AddrOf $chat]
        if {$addr ne ""} { return [list [list $addr] ""] }
        set gid [$self GidOf $chat]
        set me [$client bare]
        set members [lsearch -all -inline -not -exact [dict getdef [$self Group $gid] members {}] $me]
        list $members [$self GroupId $gid]
    }

    # The keys of ADDRS: {keys missing}.
    method KeysOf {addrs} {
        set keys {}
        set missing {}
        foreach a $addrs {
            set k [::tacky::xmpp::chatmail::autocrypt key [$self Peer $a]]
            if {$k eq ""} { lappend missing $a } else { lappend keys [dict get $k key] }
        }
        list $keys $missing
    }

    method Addressing {chat} {
        set b [Bare $chat]
        if {[$self GidOf $chat] ne ""} { return [list groupchat $b] }
        list chat $b
    }

    # What this module says of a presence subscribe from BARE (roster.tcl
    # CarrierSays): `approve` for a contact at the account's own gateway
    # whose key a finished SecureJoin of this account verified, either way
    # round (nothing else sets verified_key: not a code, not a step taken
    # again, not a first mail), or whom the gateway says is a contact
    # (NoteContact: on the request itself, right after the account was linked
    # to it and before the roster has it); `wait` while such an exchange with them is
    # under way; "" for anybody else, who is asked of the user as ever.
    method SubscribeWord {bare} {
        set addr [$self AddrOf $bare]
        if {$addr eq ""} { return [expr {[dict getdef $Early $bare 0] ? "wait" : ""}] }
        if {[catch {jid domain $bare} d]} { return "" }
        if {$d ne [$self Home]} {
            # Which gateway is our own may not be known yet either.
            if {!$Served && [$self Home] eq "" && [$self Get contact/$addr] ne ""} { $self EarlySoon; return wait }
            return ""
        }
        if {[dict get [$self Peer $addr] verified_key] ne "" || [$self Get contact/$addr] ne ""} { return approve }
        # (After an answer by another key the user is asked.)
        if {[$self Awaited $addr] && ![dict getdef [$self Get join/$addr] failed 0]} { return wait }
        return ""
    }
    # An exchange ended, well or not: the subscribes that waited for it.
    method SubscribesAgain {} { catch {$client roster Reconsider} }

    # -- waiting for a key ---------------------------------------------
    #
    # Whether a key of ADDR is on its way: a SecureJoin with them is under
    # way, ours (join/<addr>) or theirs by an invite of ours they asked by.
    # Whether our join with ADDR may still bring a key. An answer by another
    # key (`failed`) ends none: anybody can send one, and the genuine one
    # still counts; but no message waits for that longer than KEY_WAIT_S.
    method JoinRuns {addr} {
        set j [$self Get join/$addr]
        expr {$j ne "" && (![dict getdef $j failed 0]
            || [dict getdef $j at 0] + $::tacky::xmpp::client::chatmail::KEY_WAIT_S > [tacky::clock seconds])}
    }
    method Awaited {addr} {
        if {[$self JoinRuns $addr]} { return 1 }
        foreach k [dict keys $St invite/*] {
            foreach who [dict keys [dict getdef [$self Get $k] asked {}]] {
                if {[lindex $who 0] eq $addr} { return 1 }
            }
        }
        return 0
    }

    # The row of JOB waits for ADDR's key, at the head of its chat's line:
    # the row says so (pending, fail_reason `key`), stays over a restart as
    # any pending row (Resend), may be deleted, and leaves when the key is
    # in (PeerOps); KEY_WAIT_S after it was written it fails.
    method WaitForKey {job addr} {
        set chat [Bare [dict get $job chat]]
        set msgid [dict get $job msgid]
        set row [$client message messagestore rowByOwnId $chat $msgid]
        if {$row eq "" || [dict get $row retracted]} { $self Over $job; return }
        set left [expr {[dict get $row timestamp] / 1000000 + $::tacky::xmpp::client::chatmail::KEY_WAIT_S
            - [tacky::clock seconds]}]
        if {$left <= 0} {
            dict unset KeyWait $chat
            $self FailJob $job "no key came from $addr"
            return
        }
        # The line stands: its head is not under way.
        dict unset SendBusy $chat
        set was [dict getdef $KeyWait $chat ""]
        if {$was ne "" && [lindex $was 2] ne ""} { tacky::clock after cancel [lindex $was 2] }
        set t [tacky::clock after [expr {min($left, 86400) * 1000}] [mymethod Pump $chat]]
        lappend Afters $t
        dict set KeyWait $chat [list $addr $msgid $t]
        if {[dict get $row fail_reason] ne "key"} {
            $client message messagestore setP2pRow $chat [dict get $row timestamp] -fail_reason key
            $client emit message <Status> -jid $chat -timestamp [dict get $row timestamp] \
                -server_status pending -fail_reason key
        }
    }

    # For the row MSGID of CHAT that waited for a key (fail_reason `key`):
    # "" when the key now held for ADDR is the one it waited for -- the
    # code's, while our join with them is open; else the one a finished
    # exchange verified --, `wait` while the exchange still runs with
    # another key in hand, `fail` when it is over and brought none. "" for
    # a row that never waited.
    method WaitedKey {chat msgid addr} {
        set row [$client message messagestore rowByOwnId [Bare $chat] $msgid]
        if {$row eq "" || [dict get $row fail_reason] ne "key"} { return "" }
        set st [$self Peer $addr]
        set j [$self Get join/$addr]
        if {[$self JoinRuns $addr]} {
            set k [::tacky::xmpp::chatmail::autocrypt key $st]
            if {$k ne "" && [string toupper [Fpr [dict get $k key]]] eq [string toupper [dict get $j fpr]]} { return "" }
            return wait
        }
        if {[dict get $st verified_key] ne ""} { return "" }
        if {[$self Awaited $addr]} { return wait }
        return fail
    }

    # The head of CHAT's line waits no more (its key is here, or it failed).
    method KeyWaitOver {chat msgid} {
        set chat [Bare $chat]
        if {![dict exists $KeyWait $chat]} return
        set t [lindex [dict get $KeyWait $chat] 2]
        if {$t ne ""} { tacky::clock after cancel $t }
        dict unset KeyWait $chat
        set row [$client message messagestore rowByOwnId $chat $msgid]
        if {$row ne "" && [dict get $row fail_reason] eq "key"} {
            $client message messagestore clearFailReason $chat [dict get $row timestamp]
            $client emit message <Status> -jid $chat -timestamp [dict get $row timestamp] \
                -server_status pending -fail_reason ""
        }
    }

    # ADDR's state is written: a line that waits for its key moves again.
    method KeyMaybe {addr} {
        dict for {chat w} $KeyWait {
            if {[lindex $w 0] eq $addr} { $self Later Pump $chat }
        }
    }

    # -- the line -------------------------------------------------------
    #
    # A chat's mails leave in the order they were written: one whose file is
    # still going up holds the ones behind it.

    method Enqueue {job} {
        $self KeepOut $job
        dict lappend SendQ [Bare [dict get $job chat]] $job
        $self Later Pump [Bare [dict get $job chat]]
    }
    method Pump {chat} {
        if {[dict exists $SendBusy $chat]} return
        set job [lindex [dict getdef $SendQ $chat {}] 0]
        if {$job eq ""} return
        dict set SendBusy $chat [dict get $job msgid]
        if {[catch {$self Deliver $job} err]} {
            jlog error "chatmail: a mail was not made: $err\n$::errorInfo"
            $self FailJob $job "the mail could not be made"
        }
    }
    # The first of the line is over: the next.
    method Over {job} {
        if {[dict get $job kind] in {edit delete reaction} && [dict exists $St out/[dict get $job msgid]]} {
            $self Del out/[dict get $job msgid]
        }
        set chat [Bare [dict get $job chat]]
        if {[dict getdef $SendBusy $chat ""] ne [dict get $job msgid]} return
        dict unset SendBusy $chat
        set q [lrange [dict getdef $SendQ $chat {}] 1 end]
        if {[llength $q]} {
            dict set SendQ $chat $q
            $self Later Pump $chat
        } else {
            dict unset SendQ $chat
        }
    }
    method Queued {chat msgid} {
        foreach job [dict getdef $SendQ [Bare $chat] {}] {
            if {[dict get $job msgid] eq $msgid} { return 1 }
        }
        return 0
    }

    # -- the rows ---------------------------------------------------------

    # Our row for CHAT saying BODY, pending, its own id and origin id the
    # Message-ID MSGID.
    method OwnRow {chat body replyTs msgid} {
        set ts [tacky::clock microseconds]
        set me [$client cget -jid]
        set row [dict create timestamp $ts chat_jid $chat \
            from_jid [jid norm [jid bare $me]] from_resource [jid resource $me] body $body \
            server_id "" own_id $msgid origin_id $msgid reply_id "" reply_to "" raw_xml "" \
            server_status pending encryption openpgp sender_fp "pgp:[$client ox fingerprint]" fail_reason ""]
        if {$replyTs ne ""} {
            set target [$client message messagestore rowAt $chat $replyTs]
            if {$target ne ""} {
                dict set row reply_id [RowId $target]
                dict set row reply_to [dict get $target from_jid]
            }
        }
        return $row
    }

    method StoreRow {chat row} {
        $client message messagestore store [list $row]
        $client message HandleInsertion $chat [list [dict get $row timestamp]] 1
        set addr [$self AddrOf $chat]
        if {$addr ne ""} { $self AdoptGroups $addr }
    }

    # The Message-ID a row is known by.
    proc RowId {row} {
        foreach k {origin_id server_id own_id} {
            if {[dict get $row $k] ne ""} { return [dict get $row $k] }
        }
        return ""
    }

    # A new one: a group's names no group either, the gateway would read it.
    method NewMsgid {chat} {
        ::tacky::xmpp::chatmail::groups msgid [jid domain [$client bare]]
    }

    # The job of a row of ours: what its mail says, and the replied-to
    # message's words for a reader that knows no In-Reply-To.
    # Who wrote the message ID of CHAT, as XEP-0461's `to` names them: the
    # contact, ourselves, in a group the occupant; "" where the message is
    # not here.
    method AuthorOf {chat id} {
        set row ""
        foreach c [list $chat [Bare $chat]?join [Bare $chat]] {
            set row [$client message messagestore rowByTarget $c $id]
            if {$row ne ""} break
        }
        if {$row eq ""} { return "" }
        set j [dict get $row from_jid]
        if {$j eq ""} { return "" }
        set res [dict getdef $row from_resource ""]
        if {$res ne "" && [$self GidOf $chat] ne "" && [jid resource $j] eq "" && $j eq [Bare $chat]} {
            return $j/$res
        }
        return $j
    }

    method RowJob {row} {
        set chat [dict get $row chat_jid]
        set job [dict create kind message chat $chat msgid [dict get $row own_id] \
            text [dict get $row body] reply [dict get $row reply_id] quote "" files {} \
            location [dict getdef $row location ""] sticker [dict getdef $row sticker 0]]
        if {[dict get $row reply_id] ne ""} {
            set target [$client message messagestore rowByTarget $chat [dict get $row reply_id]]
            if {$target ne "" && ![dict get $target retracted]} {
                dict set job quote [string range [dict get $target body] 0 499]
            }
            # A reader of mail knows a reply by its quote alone (Render): one
            # to a message without words, or one not here, quotes "...", as
            # core does.
            if {[string trim [dict get $job quote]] eq ""} { dict set job quote "..." }
        }
        if {[dict get $job sticker]} { dict set job text "" }
        return $job
    }

    method Send {args} {
        array set opts {-body "" -reply_to_ts "" -chat "" -location "" -sticker "" -content ""}
        array set opts $args
        set chat $opts(-chat)
        # What only XMPP has (a poll): its fallback words alone would pass for
        # the thing.
        if {$opts(-content) ne ""} { $self RefuseWrite "a poll or a contact card" }
        $self Writable $chat
        # stickers send's sticker: a picture with Chat-Content: sticker.
        if {$opts(-sticker) ne ""} {
            return [$self SendSticker $chat $opts(-body) $opts(-sticker) $opts(-reply_to_ts)]
        }
        set row [$self OwnRow $chat $opts(-body) $opts(-reply_to_ts) [$self NewMsgid $chat]]
        if {$opts(-location) ne ""} { dict set row location $opts(-location) }
        $self StoreRow $chat $row
        $self Enqueue [$self RowJob $row]
        return [dict get $row timestamp]
    }

    # An error where nothing can be written: a group we are no member of.
    method Writable {chat} {
        if {[$self Undecided $chat]} {
            return -code error -errorcode [list CHATMAIL GATEWAY_UNKNOWN [jid domain [Bare $chat]]] \
                "whether [jid domain [Bare $chat]] is a mail gateway is not known yet: try again in a moment"
        }
        set gid [$self GidOf $chat]
        if {$gid eq ""} {
            # A contact no key is known of, and none on its way: nothing is
            # written, since nothing goes in the clear (Deliver). In a chat
            # that was encrypted the key is only not on this device: its
            # message is written and fails, to be sent again when it is.
            set addr [$self AddrOf $chat]
            if {$addr ne "" && [::tacky::xmpp::chatmail::autocrypt key [$self Peer $addr]] eq ""
                    && ![$self Awaited $addr] && ![$self WasSealed $chat]} {
                return -code error -errorcode [list CHATMAIL NO_KEY $addr] \
                    "no Delta Chat key is known for $addr: exchange invites with them first (chatmail invite, join); an ordinary mail address is not written to from here"
            }
            return
        }
        set g [$self Group $gid]
        if {$g eq "" || [dict getdef $g by ""] ne ""} {
            return -code error -errorcode {CHATMAIL GROUP_UNKNOWN} \
                "nobody known here says who is in this group: write to [if {$g eq ""} {string cat "a member"} else {lindex [dict get $g by] 0}] first, or join by an invite"
        }
        if {[$client bare] ni [dict getdef $g members {}]} {
            return -code error -errorcode {CHATMAIL NOT_MEMBER} "we are not in this group (any more)"
        }
    }

    method SendFile {args} {
        array set opts {-chat "" -path "" -url "" -name "" -size "" -mime "" -thumb "" -thumb-width 0
            -thumb-height 0 -kind "" -duration 0 -width 0 -height 0 -desc "" -caption "" -reply_to_ts ""}
        array set opts $args
        set chat $opts(-chat)
        $self Writable $chat
        if {$opts(-path) eq "" || ![file isfile $opts(-path)] || [file size $opts(-path)] == 0} {
            error "send_file: the file is empty or not readable: [file tail $opts(-path)]"
        }
        $self FitsMail [file size $opts(-path)]
        set att [ShareAttachment -path $opts(-path) -name $opts(-name) -mime $opts(-mime) \
            -thumb $opts(-thumb) -thumb-width $opts(-thumb-width) -thumb-height $opts(-thumb-height) \
            -kind $opts(-kind) -duration $opts(-duration) -width $opts(-width) \
            -height $opts(-height) -desc $opts(-desc)]
        if {$opts(-mime) ne ""} { dict set att mime $opts(-mime) }
        if {$opts(-name) ne ""} { dict set att name $opts(-name) }
        return [$self SendAttachment $chat [string trim $opts(-caption)] $opts(-reply_to_ts) $att]
    }

    # A file is a part of its mail, base64 and encrypted again: both ends
    # hold it whole.
    method FitsMail {size} {
        if {$size * 1.4 > $::tacky::xmpp::client::chatmail::FETCH_MAX} {
            return -code error -errorcode {CHATMAIL REFUSED too-large} \
                "send_file: a file in a mail is at most [expr {int($::tacky::xmpp::client::chatmail::FETCH_MAX / 1.4 / 1048576)}] MiB"
        }
    }

    # A row with one file at ATT's path (url ""), and its mail.
    method SendAttachment {chat body replyTs att {more {}}} {
        set row [$self OwnRow $chat $body $replyTs [$self NewMsgid $chat]]
        dict set row attachments [list [dict replace $att url ""]]
        set row [dict merge $row $more]
        $self StoreRow $chat $row
        $self Enqueue [$self RowJob $row]
        return [dict get $row timestamp]
    }

    # A sticker (stickers send: {pack ID attachment ATT}): our row a sticker
    # row, its mail with Chat-Content: sticker and the picture as its file.
    method SendSticker {chat name sticker replyTs} {
        set att [dict get $sticker attachment]
        dict set att type image
        set row [$self OwnRow $chat $name $replyTs [$self NewMsgid $chat]]
        dict set row attachments [list $att]
        dict set row sticker 1
        dict set row sticker_pack [dict getdef $sticker pack ""]
        $self StoreRow $chat $row
        $self Enqueue [$self RowJob $row]
        return [dict get $row timestamp]
    }

    # message forward into a mail chat: the words of the original under the
    # header Delta Chat's own forwards have, a file as a file of ours. HEADER
    # stays on our row alone but for the name in the words: who wrote it is
    # not the reader's to learn.
    method Forward {chat header text share} {
        $self Writable $chat
        if {![dict size $share]} {
            set row [$self OwnRow $chat $text "" [$self NewMsgid $chat]]
            dict set row forward $header
            $self StoreRow $chat $row
            $self Enqueue [dict replace [$self RowJob $row] forwarded 1]
            return [dict get $row timestamp]
        }
        set url [dict get $share url]
        if {$url ne ""} { set text [string trim [string map [list $url ""] $text]] }
        regsub -all -nocase {(?:aes(?:gcm|cbc)|mxc)://[^\s<>"']+#[0-9a-f]{64,}} $text "" text
        # The bytes are named by the original's url until they are read.
        $self SendAttachment $chat [string trim $text] "" $share [dict create forward $header attachments [list $share]]
    }

    # The files of a row of ours as the mail's parts: {name mime data} each.
    # One whose bytes are not on this device (a sticker's picture, a
    # forwarded file) is downloaded once and the job read again; "" then.
    method RowFiles {job row fetched} {
        set out {}
        foreach att [dict getdef $row attachments {}] {
            set url [dict getdef $att url ""]
            set path [dict getdef $att path ""]
            if {$path eq "" || ![file isfile $path]} {
                if {[catch {$client file plain_copy -url $url -path $path} path] || ![file isfile $path]} {
                    if {$fetched || $url eq ""} { return -code error "the file is not here" }
                    $client file download -url $url -command [$self Cb Deliver $job 1] -onerror [$self Cb FailJob $job]
                    return ""
                }
            }
            $self FitsMail [file size $path]
            set fh [open $path rb]
            try { set data [read $fh] } finally { close $fh }
            set mime [dict getdef $att mime ""]
            if {$mime eq ""} { set mime application/octet-stream }
            set name [file tail [dict getdef $att name ""]]
            if {$name eq ""} {
                set name [if {[dict getdef $row sticker 0]} {
                    string cat sticker [dict getdef {image/png .png image/gif .gif image/jpeg .jpg image/webp .webp} $mime .webp]
                } else {
                    file tail $path
                }]
            }
            lappend out [dict create name $name mime $mime data $data]
        }
        return $out
    }

    # An error unless a change of ours to CHAT (WHAT: an edit, a retraction,
    # a reaction) can be sent now: every recipient's key is here. Asked
    # before the change is made here, since one that cannot go would show
    # as done and reach nobody (the audit's M3). A member of our own domain
    # without a key does not stand in the way, as for a message (Deliver).
    method Sendable {chat what} {
        $self Writable $chat
        lassign [$self Recipients $chat] to gid
        lassign [$self KeysOf $to] keys missing
        if {$gid ne ""} {
            set dom [string tolower [jid domain [$client bare]]]
            set missing [lmap a $missing { if {[string tolower [lindex [split $a @] end]] eq $dom} continue; set a }]
        }
        if {![llength $to] || [llength $missing] || [catch {$client ox public} own] || $own eq ""} {
            return -code error -errorcode [list CHATMAIL NO_KEY [lindex $missing 0]] \
                "$what cannot be sent: no key here for [if {[llength $missing]} {join $missing {, }} else {string cat "this chat"}]"
        }
    }

    # A change of ours waits for its turn in the store too (out/<msgid>),
    # so that a process that ends before it went sends it at the next
    # sign-in (ReadOut); OUT_MAX of them, the oldest given up and told.
    method KeepOut {job} {
        if {[dict get $job kind] ni {edit delete reaction}} return
        set keys [$self Keys out/*]
        if {[llength $keys] >= $::tacky::xmpp::client::chatmail::OUT_MAX} {
            set old [lindex $keys 0]
            set j [$self Get $old]
            $self Del $old
            catch {$self TellChangeFailed $j "too many changes waited"}
        }
        $self Put out/[dict get $job msgid] $job
    }
    method ReadOut {} {
        foreach k [$self Keys out/*] {
            set job [$self Get $k]
            if {[catch {dict get $job chat} chat] || [$self Queued $chat [dict get $job msgid]]} continue
            dict lappend SendQ [Bare $chat] $job
            $self Later Pump [Bare $chat]
        }
    }
    # The host is told that a change of ours did not go: what, of which
    # message, and why.
    method TellChangeFailed {job why} {
        set kind [dict get $job kind]
        if {$kind eq "delete"} {
            set target [lindex [dict getdef $job delete_of {}] 0]
        } else {
            set target [dict getdef $job edit_of [dict getdef $job reply ""]]
        }
        $client emit chatmail <ChangeFailed> -jid [dict get $job chat] \
            -kind [dict get {edit edit delete retraction reaction reaction} $kind] -id $target -reason $why
    }

    method Edit {args} {
        array set opts $args
        set chat $opts(-chat)
        $self Sendable $chat "an edit"
        set row [$client message messagestore rowAt $chat $opts(-timestamp)]
        if {$row eq "" || [dict get $row own_id] eq "" || [dict get $row retracted]} {
            return -code error -errorcode {TACKY_MESSAGE EDIT NOT_OURS} \
                "Not our message: only its author edits it"
        }
        set target [RowId $row]
        $self NewestEdit $target [tacky::clock seconds]
        $self Enqueue [dict create kind edit chat $chat msgid [$self NewMsgid $chat] \
            text $opts(-body) edit_of $target reply $target]
        set targetTs [$client message messagestore applyEditAt $chat [dict get $row timestamp] \
            $opts(-body) "" [tacky::clock microseconds] \
            [dict create encryption [dict get $row encryption] sender_fp [dict get $row sender_fp]] local]
        if {$targetTs ne ""} { $client message EmitMessagePatch $chat $targetTs }
        return
    }

    method Retract {args} {
        array set opts $args
        set chat $opts(-chat)
        $self Writable $chat
        set row [$client message messagestore rowAt $chat $opts(-timestamp)]
        if {$row eq "" || [dict get $row own_id] eq ""} {
            return -code error -errorcode {TACKY_MESSAGE RETRACT NOT_OURS} \
                "Not our message: only its author retracts it"
        }
        if {[dict get $row server_status] eq "failed"} {
            # It never went: nothing to ask of anyone.
        } else {
            $self Sendable $chat "a retraction"
            $self Enqueue [dict create kind delete chat $chat msgid [$self NewMsgid $chat] \
                delete_of [list [RowId $row]]]
        }
        set ts [$client message Retract $chat $opts(-timestamp)]
        if {$ts ne ""} { $client message EmitRetracted $chat $ts }
        return
    }

    method React {chat targetTs old new} {
        set row [$client message messagestore rowAt $chat $targetTs]
        if {$row eq ""} return
        $self Enqueue [dict create kind reaction chat $chat msgid [$self NewMsgid $chat] \
            reaction $new reply [RowId $row]]
    }

    # message.tcl RetrySend, resend: the row's mail again, under its own
    # Message-ID.
    method Resend {msg} {
        set chat [dict get $msg chat_jid]
        set row [$client message messagestore rowByOwnId $chat [dict get $msg own_id]]
        if {$row eq "" || [dict get $row server_status] ne "pending" || [dict get $row retracted]
                || [$self Queued $chat [dict get $msg own_id]]
                || [$client message IsWired [dict get $msg own_id]]} return
        $self Enqueue [$self RowJob $row]
    }

    # message retry_upload on a failed file of ours.
    method RetryUpload {chat ts} {
        set row [$client message messagestore rowAt $chat $ts]
        if {$row eq "" || [dict get $row server_status] ne "failed" || [dict get $row own_id] eq ""} return
        $client message resend -chat $chat -id [$client message messagestore idAt $chat $ts]
    }

    # mark_displayed on a mail chat: an encrypted MDN (RFC 8098) to each
    # sender whose messages read to here asked for one, never a XEP-0333
    # marker (their rows ask for none). None to a member of a group whom the
    # stranger rule keeps out: a mail to him alone makes him a contact of
    # ours at the gateway, which cannot see that it is a receipt.
    method Displayed {chat ts} {
        if {[catch {$client message MarkersEnabled} on] || !$on || ![llength [dict keys $St mdn/*]]} return
        set own [if {[$self GidOf $chat] eq ""} {$client bare}]
        set to {}
        # Asked for till the receipt is written (WriteMail): the line is lost
        # at a lock or when the process ends.
        set inLine [concat {*}[lmap job [concat {*}[dict values $SendQ]] { dict getdef $job mdn_for {} }]]
        foreach r [$client message messagestore inboundRowsBetween $chat 0 $ts $own 50] {
            set row [$client message messagestore rowAt $chat [dict get $r timestamp]]
            set id [dict get $row origin_id]
            set addr [$self Get mdn/$id]
            if {$id eq "" || [string first @ $addr] <= 0 || [dict get $row encryption] ne "openpgp" || $id in $inLine} continue
            dict lappend to $addr $id
        }
        dict for {addr ids} $to {
            set jid [$self ContactJid $addr]
            if {$jid eq "" || [$self KeptOut $addr]} {
                foreach id $ids { $self Del mdn/$id }
                continue
            }
            $self Enqueue [dict create kind mdn chat $jid msgid [$self NewMsgid $jid] mdn_for $ids]
        }
    }

    # One mail of ours composed, encrypted and written.
    method Deliver {job {fetched 0} args} {
        set chat [dict get $job chat]
        set msgid [dict get $job msgid]
        set isRow [expr {[dict get $job kind] eq "message"}]
        set own [$client ox public]
        if {$own eq ""} {
            $client ox ensure [$self Cb Deliver $job $fetched] [$self Cb FailJob $job]
            return
        }
        lassign [$self Recipients $chat] to gid
        # A change of members goes to those it names, whatever the list says
        # when its turn comes.
        if {[dict exists $job to]} { set to [dict get $job to] }
        if {![llength $to]} {
            $self FailJob $job "no recipients known for this group yet"
            return
        }
        lassign [$self KeysOf $to] keys missing
        set me [$client bare]
        # A group: a member of our own domain without a key (a plain XMPP
        # client) does not block the send. The gateway never mails an
        # own-domain address of a group send; it hands the member the
        # ciphertext over XMPP, and their client shows the XEP-0380 notice
        # (mail-0.md "Local members"). The mail is encrypted to the members
        # with keys and still lists every member in <to>. A remote member
        # without a key still blocks: a group never goes in the clear.
        set keyless {}
        if {$gid ne "" && [llength $missing]} {
            set dom [string tolower [jid domain $me]]
            set remote {}
            foreach a $missing {
                if {[string tolower [lindex [split $a @] end]] eq $dom} { lappend keyless $a } else { lappend remote $a }
            }
            set missing $remote
        }
        # No mail is composed in the clear (since 1.5.0; the one cleartext
        # mail left is the legacy SecureJoin request, `join`): a message to
        # a contact whose key an exchange under way will bring waits for it
        # in its place in the line (WaitForKey); anything else without a
        # key fails. Somebody of our own domain is a contact of the gateway
        # by their key alone: without one they are an XMPP user, and no
        # exchange is waited for.
        if {[llength $missing]} {
            set first [lindex $missing 0]
            if {$gid eq "" && $isRow && [lindex [split $first @] end] ne [jid domain $me]
                    && [$self Awaited $first]} {
                $self WaitForKey $job $first
            } else {
                $self FailJob $job "no key yet for [join $missing {, }]"
            }
            return
        }
        # A message that waited for an exchange's key leaves with THAT key:
        # another one that turned up for the address meanwhile (a header in
        # the clear, gossip, a card) does not end the wait, and where the
        # exchange failed or ran out the message fails rather than take it.
        if {$gid eq "" && $isRow} {
            switch -- [$self WaitedKey $chat $msgid [lindex $to 0]] {
                wait { $self WaitForKey $job [lindex $to 0]; return }
                fail {
                    $self FailJob $job "the invite exchange with [lindex $to 0] did not finish: no key of it"
                    return
                }
            }
        }
        $self KeyWaitOver $chat $msgid
        if {$isRow} {
            set row [$client message messagestore rowByOwnId $chat $msgid]
            # Taken back or deleted here before its turn came.
            if {($row ne "" && [dict get $row retracted])
                    || ($row eq "" && [$client message messagestore deletedId $chat $msgid])} {
                $self Over $job
                return
            }
            if {$row ne "" && [llength [dict getdef $row attachments {}]]} {
                if {[catch {$self RowFiles $job $row $fetched} files]} {
                    $self FailJob $job $files
                    return
                }
                if {$files eq ""} return
                dict set job files $files
                set att [lindex [dict get $row attachments] 0]
                if {[dict getdef $att kind ""] eq "voice"} { dict set job voice 1 }
                if {[dict getdef $att duration 0] > 0} { dict set job duration [dict get $att duration] }
            }
        }
        set g [$self Group $gid]
        set opts [dict create from [dict create addr $me name [$self OwnName]] to $to msgid $msgid \
            autocrypt [::tacky::xmpp::chatmail::autocrypt header $me $own]]
        foreach k {text quote edit_of delete_of mdn_for location voice duration files securejoin sticker reaction extra} {
            if {[dict exists $job $k]} { dict set opts $k [dict get $job $k] }
        }
        if {[dict getdef $job forwarded 0]} {
            dict set opts text "---------- Forwarded message ----------\nFrom: Delta Chat\n\n[dict get $job text]"
        }
        set reply [dict getdef $job reply ""]
        if {$reply ne ""} { dict set opts in_reply_to $reply }
        if {$isRow} { dict set opts request_mdn 1 }
        # The chat's timer (XEP-0466) is every message's to say: one without
        # it turns the other side's off.
        if {[dict get $job kind] in {message edit} && ![catch {$client ephemeral timerOf $chat} timer] && $timer > 0} {
            dict set opts ephemeral $timer
        }
        # Our profile picture, once per change to each recipient (the
        # spec's user_avatar_update_state): only on our own mails that a
        # person reads, never on a step, a receipt or a reaction.
        set avatar {}
        if {[dict get $job kind] in {message edit member}} {
            set avatar [$self AvatarToSend [lmap a $to { if {$a in $keyless} continue; set a }]]
            if {[llength $avatar]} { dict set opts user_avatar [lindex $avatar 1] }
        }
        if {$gid ne ""} {
            # The envelope keeps $to: who is removed is mailed, not in To.
            set state [$self GroupState $g]
            dict set opts to [dict get $state to]
            dict set opts group [dict merge [dict create id $gid name [dict getdef $g name $gid]] \
                [dict remove $state to]]
            if {[dict getdef $g name_ts 0] > 0} { dict set opts group name_stamp [dict get $g name_ts] }
            foreach k {member_added member_removed name_changed group_avatar} {
                if {[dict exists $job $k]} { dict set opts $k [dict get $job $k] }
            }
            foreach k {member_added member_removed} {
                if {[dict exists $job $k]} { dict set opts ${k}_fpr [$self StatedFpr [dict get $job $k]] }
            }
        }
        if {$gid ne ""} {
            set gossip {}
            foreach a $to {
                set k [::tacky::xmpp::chatmail::autocrypt key [$self Peer $a]]
                if {$k eq ""} continue
                lappend gossip [::tacky::xmpp::chatmail::autocrypt header $a [dict get $k key] nopreference]
            }
            dict set opts gossip $gossip
        }
        set c [::tacky::xmpp::chatmail compose $opts]
        if {[catch {::tacky::openpgp encrypt [dict get $c message] -to [list {*}$keys $own] \
                -sign [$client ox secret]} ct]} {
            $self FailJob $job "not encrypted: $ct"
            return
        }
        $client message MarkCarried $chat chatmail
        if {$isRow} { $self StampRow $chat $msgid openpgp }
        set hdrs {}
        # A call's accept and end name their call inside alone: outside,
        # a small mail in reply to one sent a moment ago would tell the
        # gateway what the two are.
        if {$reply ne "" && [dict get $job kind] ne "call"} {
            lappend hdrs [list In-Reply-To "<$reply>"] [list References "<$reply>"]
        }
        set told [lmap a $to { if {$a in $keyless} continue; set a }]
        # To every address of theirs.
        set to [$self Envelope $to]
        if {[string length $ct] > $::tacky::xmpp::client::chatmail::INLINE_MAX} {
            $self UploadMail $job $to $hdrs $ct $told $avatar
            return
        }
        if {[$self WriteMail $job $to $hdrs encrypted $ct]} { $self AvatarSent $told $avatar }
    }

    # Whether an encrypted mail came or went in CHAT, whatever this device
    # made of it: known for a carried chat, or in its rows from while the
    # module was off.
    method WasSealed {chat} {
        if {[$client message CarriedBy $chat] ne ""} { return 1 }
        $client message messagestore wasEncrypted $chat
    }

    # Our own avatar: {hash bytes} now, {"" ""} for none.
    method OwnAvatar {} {
        set me [$client bare]
        if {[catch {$client avatar metadata -jid $me} meta] || ![dict exists $meta hash]
                || [dict get $meta hash] eq ""} { return [list "" ""] }
        set hash [dict get $meta hash]
        if {[catch {$client avatar data -hash $hash} b] || $b eq ""} { return [list "" ""] }
        list $hash $b
    }

    # {HASH VALUE} to send to the recipients TO: VALUE the image bytes, or 0
    # when our avatar was removed since one was sent; {} when every
    # recipient has the current one (avatar/<addr> the hash last sent).
    # An image over AVATAR_MAX is not sent.
    method AvatarToSend {to} {
        lassign [$self OwnAvatar] hash bytes
        if {[string length $bytes] > $::tacky::xmpp::client::chatmail::AVATAR_MAX} { return {} }
        set need 0
        foreach a $to {
            set sent [$self Get avatar/$a]
            if {$hash eq "" && $sent ne "" && $sent ne "0"} { set need 1 }
            if {$hash ne "" && $sent ne $hash} { set need 1 }
        }
        if {!$need} { return {} }
        if {$hash eq ""} { return [list 0 0] }
        list $hash $bytes
    }

    method AvatarSent {to avatar} {
        if {![llength $avatar] || ![llength $to]} return
        $store commit [lmap a $to { $self PutOp avatar/$a [lindex $avatar 0] }]
    }

    method OwnName {} {
        set n ""
        catch {set n [$client nick get]}
        return $n
    }

    method FailJob {job why args} {
        jlog inform "chatmail: a mail to [dict get $job chat] was not sent: $why"
        if {[dict get $job kind] in {edit delete reaction}} {
            $self Del out/[dict get $job msgid]
            catch {$self TellChangeFailed $job $why}
        }
        dict unset KeyWait [Bare [dict get $job chat]]
        if {[dict exists $job failed]} { catch {{*}[dict get $job failed] $why} }
        if {[dict get $job kind] eq "message"} {
            catch {$client message MarkOutgoingFailed [dict get $job chat] [dict get $job msgid] openpgp 0 $why}
        }
        $self Over $job
    }

    # The row drawn as its mail goes: ENC `openpgp` or "".
    method StampRow {chat msgid enc} {
        set row [$client message messagestore rowByOwnId $chat $msgid]
        if {$row eq "" || [dict get $row encryption] eq $enc} return
        $client message messagestore setEncryption $chat [dict get $row timestamp] $enc
        $client emit message <Status> -jid $chat -timestamp [dict get $row timestamp] \
            -server_status [dict get $row server_status] -fail_reason "" -encryption $enc
    }

    # A temporary file of BYTES in the cache, for an upload.
    method Scratch {name bytes} {
        set tmp [file join [$client cget -cache-dir] attachments chatmail-out \
            "[tacky::clock microseconds]-[incr ScratchSeq]" [file tail $name]]
        file mkdir [file dirname $tmp]
        set fh [open $tmp wb]
        try { puts -nonewline $fh $bytes } finally { close $fh }
        return $tmp
    }
    variable ScratchSeq 0
    proc Unscratch {tmp} { catch {file delete -force -- [file dirname $tmp]} }

    method UploadMail {job to hdrs ct told avatar} {
        set tmp [$self Scratch "mail.pgp" $ct]
        $client file UploadSealed -id [dict get $job msgid] -path $tmp -encrypt 0 \
            -command [$self Cb OnUploaded $job $to $hdrs $tmp [string length $ct] $told $avatar] \
            -onerror [$self Cb OnUploadFailed $job $tmp]
    }
    method OnUploaded {job to hdrs tmp size told avatar url} {
        Unscratch $tmp
        if {$url eq ""} { $self FailJob $job "upload failed"; return }
        if {[$self WriteMail $job $to $hdrs url [list $url $size]]} { $self AvatarSent $told $avatar }
    }
    method OnUploadFailed {job tmp why args} {
        Unscratch $tmp
        $self FailJob $job "upload: $why"
    }

    # The <message/> of one mail, its content HOW: `encrypted` BYTES inline,
    # `url` {URL SIZE} of the ciphertext, `mime` a cleartext entity, or
    # `shares` the files of a cleartext mail the gateway writes the MIME of
    # -- the last two with BODY for other clients. 1 when it was written.
    method WriteMail {job rcpts hdrs how what {body ""}} {
        set NS $::tacky::xmpp::client::chatmail::NS
        set msgid [dict get $job msgid]
        lassign [$self Addressing [dict get $job chat]] mtype to
        set clear [expr {$how in {mime shares}}]
        set name [if {$clear} {$self OwnName}]
        # A mail that is worth nothing later (a call's) says for how long
        # the gateway may try (mail-0.md `expires`).
        set life {}
        if {[dict exists $job expires]} { set life [list -expires [dict get $job expires]] }
        set stanza [j message -to $to -type $mtype -id $msgid {
            j mail -ns $NS -id $msgid {*}$life {
                foreach a $rcpts { j to -body $a }
                if {$name ne ""} { j from -name $name }
                foreach h $hdrs { j header -name [lindex $h 0] -body [lindex $h 1] }
                switch -- $how {
                    url { j encrypted -url [lindex $what 0] -size [lindex $what 1] }
                    encrypted { j encrypted -body [binary encode base64 $what] }
                    mime { j mime -body [binary encode base64 $what] }
                }
            }
            if {!$clear} {
                j encryption -ns $::tacky::xmpp::client::chatmail::NS_EME \
                    -namespace $::tacky::xmpp::client::chatmail::NS_OX -name OpenPGP
            } elseif {$body ne ""} {
                j body -body $body
            }
            if {$how eq "shares"} {
                foreach sh $what {
                    j file-sharing -ns urn:xmpp:sfs:0 -disposition attachment {
                        j file -ns urn:xmpp:file:metadata:0 {
                            j name -body [dict get $sh name]
                            j media-type -body [dict get $sh mime]
                            j size -body [dict get $sh size]
                        }
                        j sources { j url-data -ns http://jabber.org/protocol/url-data -target [dict get $sh url] }
                    }
                    j x -ns jabber:x:oob { j url -body [dict get $sh url] }
                }
            }
            j origin-id -ns urn:xmpp:sid:0 -id $msgid
            j request -ns urn:xmpp:receipts
            j store -ns urn:xmpp:hints
        }]
        set isRow [expr {[dict get $job kind] eq "message"}]
        if {$isRow} { $client message MarkWired $msgid }
        if {[catch {$client write $stanza} err]} {
            $self FailJob $job "not written: $err"
            return 0
        }
        foreach id [dict getdef $job mdn_for {}] { $self Del mdn/$id }
        if {$isRow} {
            catch {$client message messagestore setRawXml [dict get $job chat] $msgid [::tacky::core::xml::write $stanza]}
        }
        $self Over $job
        return 1
    }

    # ================================================================ groups (ours)

    # The group's id of a verb's -room, an error when it is none of ours.
    method GroupArg {verb room} {
        set gid [$self GidOf $room]
        if {$gid eq ""} { error "chatmail $verb: no Delta Chat group" }
        set gid [$self GroupId $gid]
        $self Writable $room
        return $gid
    }
    # The mail address of a JID a host names as a member: a contact of the
    # gateway, or an account of our own domain.
    method MemberAddr {jid} {
        set a [$self AddrOf $jid]
        if {$a ne ""} { return $a }
        set b [Bare $jid]
        if {[string first @ $b] <= 0 || [jid domain $b] ne [jid domain [$client bare]]} {
            error "chatmail: $jid is no Delta Chat contact"
        }
        return $b
    }
    # A member elsewhere whose key is not known would stop every message to
    # the group (Deliver): refused before anything changes.
    method NeedKey {addr} {
        if {[lindex [split $addr @] end] eq [jid domain [$client bare]]
                || ![llength [lindex [$self KeysOf [list $addr]] 1]]} return
        return -code error -errorcode {CHATMAIL NO_MEMBER_KEY} \
            "no key yet for $addr: exchange a message or an invite first"
    }
    method MemberMail {gid to args} {
        set room [$self RoomJid $gid]
        if {$room eq ""} return
        set to [lsearch -all -inline -not -exact $to [$client bare]]
        if {![llength $to]} return
        $self Enqueue [dict create kind member chat $room to $to msgid [$self NewMsgid $room] {*}$args]
    }

    tackymethod create_group {args} {
        set name [string trim [dict get $args -name]]
        if {$name eq ""} { error "chatmail create_group: a group needs a name" }
        $self NeedGateway
        if {[$client ox fingerprint] eq ""} {
            return -code error -errorcode {CHATMAIL NO_KEY} "no OpenPGP key yet: ox ensure first"
        }
        set me [$client bare]
        set members [lsort -unique [lmap m [dict getdef $args -members {}] { $self MemberAddr $m }]]
        set members [lsearch -all -inline -not -exact $members $me]
        foreach a $members { $self NeedKey $a }
        set gid [::tacky::xmpp::chatmail::groups newId]
        set now [tacky::clock seconds]
        set all [lsort -unique [list $me {*}$members]]
        $self PutGroup $gid [$self WithOurWord $members $now [dict create name $name members $all changed_at $now named_at $now name_ts $now listed_at $now \
            times [concat {*}[lmap a $all { list $a [list $now 0] }]]]]
        set room [$self RoomJid $gid]
        $self Hint $room [j name -ns $::tacky::xmpp::client::chatmail::NS -body $name]
        $self HintMembers $room $members
        catch {$client muc join -room $room}
        foreach m $members { $self MemberMail $gid $members text "Member $m added." member_added $m }
        # As every chat is spelt; the group's id keeps its case in the record.
        return [Bare $room]
    }

    # The record G with the keys of ADDRS, whom we add at AT: the ones our mail
    # states for them and is encrypted to. That is the group's word on a
    # member's key (Speaks), and ours too: without it somebody we had never
    # written to (known from another group) could not leave a group we had
    # added them to.
    method WithOurWord {addrs at g} {
        foreach a $addrs {
            if {$a eq [$client bare] || [set f [$self StatedFpr $a]] eq ""} continue
            dict set g keys $a $f
            dict set g keys_at $a $at
        }
        return $g
    }

    # The record G with ADDR added (IN 1) or removed by us at AT.
    proc ChangedNow {g addr in at} {
        dict set g changed_at $at
        dict set g times $addr [Stamped [dict getdef [dict getdef $g times {}] $addr {0 0}] $in $at]
        if {$in} { if {[dict exists $g former $addr]} { dict unset g former $addr } } else { dict set g former $addr $at }
        return $g
    }

    # ADDR added, the member-added mail to the whole group (SecureJoin's
    # vg-member-added when SJ).
    method AddMemberMail {gid addr sj} {
        set g [$self Group $gid]
        # Who is a member is not added: no mail, no new time for them. The
        # last step of a join (SJ) is said all the same, for the joiner
        # waits for it.
        if {!$sj && $addr in [dict getdef $g members {}]} return
        set members [lsort -unique [list {*}[dict getdef $g members {}] $addr]]
        dict set g members $members
        set now [tacky::clock seconds]
        $self PutGroup $gid [$self WithOurWord [list $addr] $now [ChangedNow $g $addr 1 $now]]
        $self HintMembers [$self RoomJid $gid] $members
        # SecureJoin's vg-member-added rides on the member-added mail itself
        # (older chatmail cores look for the step's header).
        $self MemberMail $gid $members text "Member $addr added." member_added $addr \
            {*}[expr {$sj ? [list securejoin [list Secure-Join vg-member-added]] : {}}]
    }

    tackymethod add_member {args} {
        set gid [$self GroupArg add_member [dict get $args -room]]
        set a [$self MemberAddr [dict get $args -jid]]
        $self NeedKey $a
        $self AddMemberMail $gid $a 0
        return
    }

    # The mail goes to everyone, the removed member included; our own
    # address leaves the group.
    tackymethod remove_member {args} {
        set gid [$self GroupArg remove_member [dict get $args -room]]
        set a [$self MemberAddr [dict get $args -jid]]
        set g [$self Group $gid]
        set before [dict getdef $g members {}]
        if {$a ni $before} return
        set members [lsearch -all -inline -not -exact $before $a]
        dict set g members $members
        set g [ChangedNow $g $a 0 [tacky::clock seconds]]
        $self PutGroup $gid $g
        # A member whose key is not here cannot hold up their own removal.
        if {[llength [lindex [$self KeysOf [list $a]] 1]]} { set before $members }
        $self MemberMail $gid $before text "Member $a removed." member_removed $a
        $self HintMembers [$self RoomJid $gid] $members
        return
    }

    # The group's new name: Chat-Group-Name-Changed (the old name) to every
    # member, the room's name hinted.
    tackymethod rename_group {args} {
        set gid [$self GroupArg rename_group [dict get $args -room]]
        set name [string trim [dict get $args -name]]
        if {$name eq ""} { error "chatmail rename_group: a group needs a name" }
        set g [$self Group $gid]
        set old [dict getdef $g name $gid]
        if {$old eq $name} return
        dict set g name $name
        dict set g named_at [tacky::clock seconds]
        dict set g name_ts [expr {max([tacky::clock seconds], [dict getdef $g name_ts 0] + 1)}]
        $self PutGroup $gid $g
        $self Hint [$self RoomJid $gid] [j name -ns $::tacky::xmpp::client::chatmail::NS -body $name]
        $self MemberMail $gid [dict getdef $g members {}] \
            text "Group name changed from \"$old\" to \"$name\"." name_changed $old
        return
    }

    # The group's picture (-path, an image file) or none (no -path):
    # Chat-Group-Avatar with the image attached, or Chat-Group-Avatar: 0;
    # the room's avatar hinted.
    tackymethod set_group_avatar {args} {
        set gid [$self GroupArg set_group_avatar [dict get $args -room]]
        set members [dict getdef [$self Group $gid] members {}]
        set path [dict getdef $args -path ""]
        if {$path eq ""} {
            $self HintAvatar [$self RoomJid $gid] 0
            $self MemberMail $gid $members text "Group image deleted." group_avatar 0
            return
        }
        if {![file isfile $path] || [file size $path] == 0} {
            error "chatmail set_group_avatar: the file is empty or not readable: [file tail $path]"
        }
        if {[file size $path] > $::tacky::xmpp::client::chatmail::AVATAR_MAX} {
            error "chatmail set_group_avatar: the image is over $::tacky::xmpp::client::chatmail::AVATAR_MAX bytes"
        }
        set fh [open $path rb]
        try { set data [read $fh] } finally { close $fh }
        set type [ImageType $data]
        set name avatar[dict get {image/png .png image/gif .gif image/webp .webp image/jpeg .jpg} $type]
        $self HintAvatar [$self RoomJid $gid] $data
        $self MemberMail $gid $members text "Group image changed." group_avatar $name \
            files [list [dict create name $name mime $type data $data]]
        return
    }

    # ================================================================ host verbs

    # How many mails are not judged yet: ciphertexts on their way, and start
    # mails of calls held before they ring (deltachatcall.tcl). A host's push
    # job asks before it ends or says "new message"; with any, <Judged>
    # follows when there is none.
    tackymethod judged {args} {
        set n [$self Unjudged]
        if {$n > 0} { set JudgeTold 1 }
        dict create pending $n
    }
    method Unjudged {} {
        set n [dict size $Fetching]
        if {$Call ne ""} { incr n [$Call Pending] }
        return $n
    }
    # What is left of the ring of the call ID that rings or waits to, in
    # milliseconds (the suites' question).
    method CallLeft {id} {
        if {$Call eq "" || ![$Call Holds $id]} { return 0 }
        $Call Left $id
    }
    method JudgedMaybe {} {
        if {!$JudgeTold || $Gone || [$self Unjudged] > 0} return
        set JudgeTold 0
        $client emit chatmail <Judged>
    }

    tackymethod status {args} {
        set ks none
        catch {set ks [dict get [$client ox status] state]}
        dict create fpr [$client ox fingerprint] gateway [$self Home] gateways [$self Gateways] key_state $ks
    }

    tackymethod contact {args} {
        set addr [$self AddrOf [dict get $args -jid]]
        if {$addr eq ""} { error "chatmail contact: [dict get $args -jid] is no Delta Chat contact" }
        set st [$self Peer $addr]
        set k [::tacky::xmpp::chatmail::autocrypt key $st]
        set fpr ""
        if {$k ne "" && $Crypto} { catch {set fpr [string toupper [::tacky::openpgp fingerprint [dict get $k key]]]} }
        # What waits for the user's word (accept_key), also after a restart:
        # a verified contact's other key that answered an invite of ours
        # (offer/<addr>), or the key an unverified contact signs with now
        # where it is not the first one known of them nor one accepted.
        set offered [string toupper [dict getdef [$self Get offer/$addr] fpr ""]]
        set changed ""
        set now [string toupper [Fpr [dict get $st public_key]]]
        set first [string toupper [dict getdef $st first_fpr ""]]
        if {[dict get $st verified_key] eq "" && $now ne "" && $first ne "" && $now ne $first
                && [string toupper [dict getdef $st accepted_fpr ""]] ne $now} { set changed $now }
        # Our join with them: the step under way, `failed`, "" for none.
        set j [$self Get join/$addr]
        set joining ""
        if {$j ne ""} {
            set joining [dict getdef $j step ""]
            if {[dict getdef $j failed 0]} { set joining failed }
        }
        dict create addr $addr fpr $fpr verified [expr {[dict get $st verified_key] ne ""}] \
            prefer [dict get $st prefer_encrypt] source [if {$k ne ""} {dict get $k source}] \
            recommendation [::tacky::xmpp::chatmail::autocrypt recommend $st] addrs [$self Reach $addr] \
            offered $offered changed $changed joining $joining
    }

    method prefs {args} {
        set cmd [dict getdef $args -command ""]
        set onerror [tacky_onerror $client chatmail prefs $cmd [dict getdef $args -onerror ""]]
        set gw [$self Home]
        if {$gw eq ""} {
            set e "no Delta Chat gateway on this server"
            if {$onerror ne ""} { tacky::clock after idle [list ::tacky::xmpp::refusal::coded {CHATMAIL NO_GATEWAY} {*}$onerror $e]; return }
            return -code error -errorcode {CHATMAIL NO_GATEWAY} $e
        }
        set a {}
        foreach k {classic strangers mdn} {
            if {[dict exists $args -$k]} { lappend a -$k [dict get $args -$k] }
        }
        if {[dict exists $a -classic] && [dict get $a -classic] ni {none contacts all}} {
            error "chatmail prefs: -classic is none, contacts or all"
        }
        foreach k {-strangers -mdn} {
            if {[dict exists $a $k]} {
                if {![string is boolean -strict [dict get $a $k]]} { error "chatmail prefs: $k is a boolean" }
                dict set a $k [expr {[dict get $a $k] ? "true" : "false"}]
            }
        }
        set iqtype [expr {[llength $a] ? "set" : "get"}]
        $client iq request -type $iqtype -to $gw -payload [j prefs -ns $::tacky::xmpp::client::chatmail::NS {*}$a] \
            -command [$self Cb OnPrefs $iqtype $gw $cmd $onerror]
        return
    }
    method OnPrefs {iqtype gw cmd onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set e "the gateway refused: [stanza_error_text $stanza]"
            if {$onerror ne ""} { {*}$onerror $e } else { jlog inform "chatmail prefs: $e" }
            return
        }
        if {$iqtype eq "set"} {
            $client iq request -type get -to $gw -payload [j prefs -ns $::tacky::xmpp::client::chatmail::NS] \
                -command [$self Cb OnPrefs get $gw $cmd $onerror]
            return
        }
        set p [xsearch $stanza prefs -get node]
        set out [dict create classic [xsearch $p -get @classic] strangers [expr {[xsearch $p -get @strangers] eq "true"}] \
            mdn [expr {[xsearch $p -get @mdn] eq "true"}]]
        if {$cmd ne ""} { {*}$cmd $out }
    }
}
