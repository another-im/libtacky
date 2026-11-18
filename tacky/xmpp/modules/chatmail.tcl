# tacky_chatmail - Delta Chat (chatmail) on the device, through a gateway
# that is the mail edge of the XMPP domain and speaks urn:tacky:mail:0
# (docs/protocol/mail-0.md). The user's bare JID is their mail address; a
# Delta Chat contact bob@example.org is the JID bob\40example.org@D, a group
# the room <group id>@D. The gateway is a courier: this module composes and
# reads the chatmail MIME (tacky::xmpp::chatmail), encrypts and decrypts it
# with the account's OpenPGP key (ox.tcl, tacky::crypto::openpgp), keeps the
# Autocrypt peer state, runs SecureJoin and the groups' rules, and renders
# what a mail says into the ordinary message store as the XEPs would: a
# decrypted mail becomes a plaintext stanza (openpgp_decrypted, as matrix.tcl
# hands message.tcl a Megolm event) with XEP-0461 replies, XEP-0447 files,
# XEP-0444 reactions, XEP-0308 edits, XEP-0424 retractions ("never
# delete": tombstones), XEP-0333 displayed markers, XEP-0449 stickers,
# XEP-0080 places and XEP-0466 timers. Cleartext mail the gateway renders
# itself; the module only reads its Autocrypt header.
#
# Discovery: a gateway is a domain whose disco#info carries urn:tacky:mail:0,
# found among the server's items (search:<Services>) or asked of a subdomain
# of the account's own domain. A chat with a contact or room there is a
# mail chat. We advertise urn:tacky:mail:0 while the installation setting
# mail_enabled is not 0.
#
# Public API (wire methods; schema module `chatmail`):
#   status                 -> ChatmailStatus {enabled fpr gateway key_state}
#   contact -jid ?-export? -> ChatmailContact {addr fpr verified prefer source ?key?}
#   invite ?-room?         -> ChatmailInvite {code link fpr expires}: a SecureJoin
#                             code for the account (or for a group's room);
#                             announced to the gateway (<invite/>)
#   join -code             -> the contact's or room's JID: SecureJoin started
#   prefs ?-classic? ?-strangers? ?-mdn?   -> the gateway's settings for the
#                             account (<prefs/>), set when given, then read
#   create_group -name -members {JID ...}  -> the new room's JID
#   add_member -room -jid / remove_member -room -jid
#   rename_group -room -name / set_group_avatar -room ?-path?
# Events: chatmail <SecureJoin> -jid -step -role inviter|joiner -group,
#   chatmail <Verified> -jid -fpr, chatmail <NoKey> -jid (a message went in
#   the clear to a contact who prefers encryption and whose key is not known
#   yet; it is sent all the same, as Delta Chat does with a first contact).
#
# Internal (client.tcl's message chain, muc.tcl, message.tcl):
#   OnMessage STANZA       1 when claimed: an encrypted mail opened and handed
#                          to message, or a cleartext SecureJoin step
#   decryptRoom ROOM STANZA / decryptForwarded NODE ?TS? ?AT?  (AT: where the
#                          archive files it, for a mail fetched by url: Archived)
#   Routes CHAT            1 when message send goes through Send
#   Send / SendFile / Edit / Retract / React / Resend / Displayed
#   senderUntrusted FROM FP  1 unless the row's signer is the verified key
#   OnSetting KEY VALUE    mail_enabled, chatmail_companion
#
# Companion mode (installation setting chatmail_companion, default off;
# mail-0.md "Companion"): the device translates for the user's OpenPGP
# clients, which share the account's key but not the chatmail MIME: Gajim
# and Profanity speak XEP-0374 (`ox`, what any true value means), Dino
# XEP-0027 (`legacy`); `both` relays in both forms. Every decrypted 1:1
# mail from a contact (live, or from the archive since the companion was
# on) goes again to our own key -- a XEP-0374 <signcrypt/> (ox signcrypt),
# its files uploaded anew as XEP-0454 aesgcm:// urls; or XEP-0027's
# <x xmlns='jabber:x:encrypted'/> of the text, a file as the https url of
# an OpenPGP message named <file>.pgp -- in the hint <relay from='ADDR'
# id='ox-MSGID'> (pgp-MSGID for XEP-0027) to the contact's JID, which the
# gateway turns into a message from the contact (MaybeRelay, Relay). The
# other way, the carbon of either form that our other device sent to a
# contact JID is opened and mailed as any of ours, its stanza id and
# <origin-id/> the client's id so the gateway drops the copy it holds
# (OnOx, CompanionOut). The key we encrypt to for each contact goes to the
# gateway in <contactkey addr fpr>base64</contactkey> (ContactKey), which
# it serves at the contact's JID for the OX clients' XEP-0373 lookup;
# `contact -export` answers it armored for a XEP-0027 client's keyring.
# On every device with mail on, an <openpgp/> or jabber:x:encrypted with
# no <mail/> from or to a gateway is dropped: the mail is the row.
#
# Storage: module_state module `chatmail`, text dicts:
#   peer/<addr>     the Autocrypt peer state (autocrypt.tcl's, keys base64),
#                   with name (the last From name hinted) and fpr
#   invite/<inv>    {auth A gid G group NAME expires T} ours, 7 days
#   join/<addr>     {fpr F inv I auth A gid G group NAME step S at T} ours
#   group/<gid>     {name N members {A ...}} the group as the headers say
#   mdn/<msgid>     1: the sender asked for a receipt of this message
#   avatar/<addr>   the hash of our profile picture last sent to ADDR (0:
#                   its removal), the spec's user_avatar_update_state
#   companion/since the companion's start (seconds), while it is on
#   relayed, oxout  the Message-IDs relayed and the client ids mailed, the
#                   newest RELAYED_MAX of each
#   ckey/<addr>     the fingerprint last handed to the gateway (<contactkey/>)
#
# Rules kept:
#   1. A <mail> is taken only from a mail gateway (FromGateway): from it,
#      or ours to it. Another sender's <mail/> is an ordinary message.
#   2. Nothing is sent in the clear to a contact whose key we know; a group
#      message goes encrypted to every member or not at all -- but for a
#      member of our own domain without a key, whom the gateway hands the
#      ciphertext over XMPP (listed in <to>, not encrypted to).
#   3. The signer must be the sender's known key for the lock (verified
#      only after SecureJoin); an unsigned or unknown signer leaves the row
#      encrypted and unverified, as Delta Chat shows it.
#   4. Peer text never reaches eval, subst or a command prefix; no body, key
#      or SecureJoin secret is logged.
#   5. No row is deleted: Chat-Delete is a retraction, its content kept.

namespace eval ::tacky::xmpp::client::chatmail {
    variable NS urn:tacky:mail:0
    variable NS_EME urn:xmpp:eme:0
    variable NS_OX urn:xmpp:openpgp:0
    variable NS_LEGACY jabber:x:encrypted
    variable NS_DISCO_INFO http://jabber.org/protocol/disco#info
    variable MODULE chatmail
    variable INLINE_MAX 65536
    # The largest ciphertext fetched by url.
    variable FETCH_MAX [expr {100 * 1024 * 1024}]
    variable FALLBACK_BODY "Encrypted message (Delta Chat)"
    variable INVITE_TTL [expr {7 * 86400}]
    variable INVITES_MAX 16
    variable FETCHED_MAX 16
    # The largest profile picture sent in Chat-User-Avatar (inside the
    # encryption; the spec recommends 20 KB, the host scales it).
    variable AVATAR_MAX 65536
    variable RELAYED_MAX 512
}

snit::type tacky_chatmail {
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
    # url -> ciphertext fetched for a stanza that waits for it (Refeed).
    variable Fetched {}
    variable Fetching {}
    variable Afters {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set store [$client store]
        set accountId [$client account_id]
        package require tacky::xmpp::chatmail
        catch {package require tacky::crypto}
        # tacky::crypto has the ensemble in every build; `available` says
        # whether the build carries OpenPGP (WITH_OPENPGP). The suites'
        # stand-in has no `available` and is the binding.
        set Crypto [expr {[info commands ::tacky::crypto::openpgp] ne ""
            && ([catch {::tacky::crypto::openpgp available} a] || $a == 1)}]
        $self Load
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDown]
        $client bus subscribe $self search:<Services> [mymethod OnServices]
        $client bus subscribe $self ox:<Published> [mymethod OnKeyPublished]
        $self Advertise
    }

    destructor {
        catch {$client bus unsubscribe $self}
        foreach id $Afters { after cancel $id }
    }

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
    method Put {key value} { $store commit [list [$self PutOp $key $value]] }
    method Del {key} {
        dict unset St $key
        $store commit [list [::tacky::core::storage::op_module_delete $accountId \
            $::tacky::xmpp::client::chatmail::MODULE $key]]
    }
    method Keys {pattern} { lsort [dict keys $St $pattern] }
    # A group's row, keyed without case (a room JID's localpart is
    # case-folded; a group id is not): {id name members}, id as the
    # headers spell it.
    method Group {gid} { $self Get group/[string tolower $gid] }
    method PutGroup {gid g} {
        if {![dict exists $g id]} { dict set g id $gid }
        $self Put group/[string tolower $gid] $g
    }
    method GroupId {gid} { dict getdef [$self Group $gid] id $gid }

    method Later {args} {
        set Afters [lmap id $Afters { if {$id ni [after info]} continue; set id }]
        lappend Afters [after idle [list {*}[mymethod {*}$args]]]
    }

    # A peer's Autocrypt state, its keys as bytes.
    method Peer {addr} {
        set st [dict merge [::tacky::xmpp::chatmail::autocrypt state] {name "" mdn ""} [$self Get peer/$addr]]
        foreach k {public_key gossip_key verified_key} {
            if {[dict get $st $k] ne ""} { dict set st $k [binary decode base64 [dict get $st $k]] }
        }
        return $st
    }
    method SavePeer {addr st} {
        $self ContactKey $addr $st
        foreach k {public_key gossip_key verified_key} {
            if {[dict get $st $k] ne ""} { dict set st $k [binary encode base64 [dict get $st $k]] }
        }
        $self Put peer/$addr $st
    }

    # ================================================================ settings

    method Enabled {} {
        set v ""
        catch {set v [tacky_setting_get $client mail_enabled 1]}
        expr {$v ne "0"}
    }
    # Not while the build has no OpenPGP (WITH_OPENPGP=0): a device that
    # cannot read mail does not say it does.
    method Advertise {} {
        if {$Crypto && [$self Enabled]} {
            $client caps addFeature $::tacky::xmpp::client::chatmail::NS
        } else {
            $client caps removeFeature $::tacky::xmpp::client::chatmail::NS
        }
    }
    method OnSetting {key value} {
        if {$key eq "chatmail_companion"} { $self CompanionSince; return }
        if {$key ne "mail_enabled"} return
        $self Advertise
    }

    # ================================================================ addresses

    # XEP-0106: the address in a JID's local part.
    proc Unescape {s} {
        set map {\\20 " " \\22 \" \\26 & \\27 ' \\2f / \\3a : \\3c < \\3e > \\40 @ \\5c \\}
        string map -nocase $map $s
    }
    proc Escape {s} {
        set out ""
        foreach c [split $s ""] {
            switch -- $c {
                " " { append out \\20 }  \" { append out \\22 }  & { append out \\26 }
                ' { append out \\27 }  / { append out \\2f }  : { append out \\3a }
                < { append out \\3c }  > { append out \\3e }  @ { append out \\40 }
                \\ { append out \\5c }
                default { append out $c }
            }
        }
        return $out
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
        if {![::tacky::xmpp::chatmail::groups idOk $node] || ![$self IsGateway [jid domain $b]]} { return "" }
        return $node
    }

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    # ================================================================ gateways

    method IsGateway {domain} {
        if {$domain eq "" || [catch {jid norm $domain} d]} { return 0 }
        set v [dict getdef $Gw $d ""]
        if {$v eq ""} { $self Disco $d }
        expr {$v eq "1"}
    }

    method Disco {domain} {
        if {[dict getdef $Gw $domain ""] ne ""} return
        # Only a service of our own server's domain is asked by itself;
        # others come from the server's items.
        set mine [jid domain [$self Me]]
        if {$domain ne $mine && ![string match *.$mine $domain]} {
            dict set Gw $domain 0
            return
        }
        dict set Gw $domain asked
        catch {::tacky::disco::ask $client $domain [mymethod OnDisco $domain]}
    }

    method OnDisco {domain stanza} {
        set has 0
        if {[xsearch $stanza -get @type] eq "result"} {
            set has [expr {$::tacky::xmpp::client::chatmail::NS in [xsearch $stanza query feature -gather @var]}]
        }
        dict set Gw $domain $has
        if {$has} { $self KeySweep }
    }

    method OnServices {args} {
        foreach svc [dict getdef $args -services {}] {
            if {$::tacky::xmpp::client::chatmail::NS in [dict getdef $svc features {}]} {
                set new [expr {[dict getdef $Gw [jid norm [dict get $svc jid]] ""] ne "1"}]
                dict set Gw [jid norm [dict get $svc jid]] 1
                if {$new} { $self KeySweep }
            }
        }
    }

    method Gateways {} {
        set out {}
        dict for {d v} $Gw { if {$v eq "1"} { lappend out $d } }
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
        expr {$from ne "" && ![catch {jid norm [jid bare $from]} f] && $f eq [$self Me]}
    }

    method IsMailChat {chat} {
        expr {[$self AddrOf $chat] ne "" || [$self GidOf $chat] ne ""}
    }

    method Routes {chat} {
        expr {$Crypto && [$self Enabled] && [$self IsMailChat $chat]}
    }

    # ================================================================ session

    method OnReady {args} {
        set Live 1
        set mine [jid domain [$self Me]]
        # The usual name of the domain's gateway, asked at once.
        $self Disco delta.$mine
        $self Prune
        $self CompanionSince
    }
    method OnDown {args} { set Live 0 }

    method OnKeyPublished {args} {
        foreach d [$self Gateways] {
            $self Hint $d [j key -ns $::tacky::xmpp::client::chatmail::NS]
        }
    }

    method Prune {} {
        set now [clock seconds]
        foreach k [$self Keys invite/*] {
            if {[dict getdef [$self Get $k] expires 0] < $now} { $self Del $k }
        }
        foreach k [$self Keys join/*] {
            if {[dict getdef [$self Get $k] at 0] + $::tacky::xmpp::client::chatmail::INVITE_TTL < $now} { $self Del $k }
        }
    }

    method Hint {to payload {cmd ""}} {
        if {!$Live} return
        $client iq request -type set -to $to -payload $payload \
            -command [expr {$cmd eq "" ? [mymethod OnHinted $to] : $cmd}]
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
        if {[xsearch $stanza -get @type] eq "error"} { return 0 }
        set mail [MailNode $stanza]
        if {$mail eq ""} { return [$self OnOx $stanza] }
        if {![$self Enabled] || ![$self FromGateway $stanza]} { return 0 }
        if {[xsearch $stanza -get @type] eq "groupchat"} { return 0 }
        if {[xsearch $mail encrypted -get node] ne ""} {
            set node [$self Open $stanza live]
            if {$node ne ""} { $client message OnMessage $node }
            return 1
        }
        $self LearnOuter $stanza $mail
        # A cleartext SecureJoin step is no row (Delta Chat hides it too).
        set h [OuterHeaders $mail]
        if {[dict exists $h secure-join] || [dict exists $h secure-join-invitenumber]} {
            if {![$self OwnStanza $stanza]} { $self ClearStep $stanza $mail $h }
            return 1
        }
        return 0
    }

    # A room's groupchat stanza (muc.tcl): opened, the stanza itself, or "".
    method decryptRoom {room stanza} {
        set mail [MailNode $stanza]
        if {$mail eq "" || ![$self Enabled] || ![$self FromGateway $stanza]} { return $stanza }
        if {[xsearch $mail encrypted -get node] eq ""} {
            $self LearnOuter $stanza $mail
            return $stanza
        }
        $self Open $stanza room
    }

    # An archived stanza (message.tcl): opened, the stanza, or "" to drop.
    # AT is where the archive files it, {CHAT IDS CLOCK} as message.tcl's
    # Open has them: a ciphertext fetched by url is filed there when it
    # comes (Archived), never as a live arrival.
    method decryptForwarded {node {ts ""} {at ""}} {
        set mail [MailNode $node]
        # A gateway's relay, or our OX client's message to a contact: the
        # mail is the row (OnOx).
        if {$mail eq "" && [PgpEl $node] && $Crypto && [$self Enabled] && [$self FromGateway $node]
                && [xsearch $node -get @type] ni {error groupchat}} { return "" }
        if {$mail eq "" || ![$self Enabled] || ![$self FromGateway $node]} { return $node }
        if {[xsearch $node -get @type] eq "error"} { return $node }
        if {[xsearch $mail encrypted -get node] eq ""} {
            set h [OuterHeaders $mail]
            if {[dict exists $h secure-join] || [dict exists $h secure-join-invitenumber]} { return "" }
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
        if {$from eq "" || $from eq [$self Me]} return
        set h [OuterHeaders $mail]
        set date [RfcTime [xsearch $mail -get @date]]
        set ac [expr {[dict exists $h autocrypt] ? [::tacky::xmpp::chatmail::autocrypt parse [dict get $h autocrypt]] : ""}]
        # The keydata must be a key, or sends to the contact would fail.
        if {$ac ne "" && $Crypto && [catch {::tacky::crypto::openpgp fingerprint [dict get $ac keydata]}]} { set ac "" }
        set st [$self Peer $from]
        set st [::tacky::xmpp::chatmail::autocrypt update $st $from $ac $date [clock seconds]]
        $self SavePeer $from $st
    }

    # The ciphertext of a <mail/>: its bytes, or "" while it is fetched
    # (the stanza is fed again then: Refeed).
    method Ciphertext {stanza mail ctx} {
        set enc [xsearch $mail encrypted -get node]
        set url [xsearch $enc -get @url]
        if {$url eq ""} {
            if {[catch {binary decode base64 -strict [regsub -all {\s} [xsearch $enc -get body] ""]} ct]} {
                return -code error "the ciphertext is not base64"
            }
            return $ct
        }
        if {[dict exists $Fetched $url]} {
            set ct [dict get $Fetched $url]
            dict unset Fetched $url
            return $ct
        }
        if {![string match -nocase https://* $url]} { return -code error "a ciphertext not on https" }
        set size [xsearch $enc -get @size]
        set max $::tacky::xmpp::client::chatmail::FETCH_MAX
        if {[string is entier -strict $size] && $size > 0 && $size < $max} { set max [expr {$size + 1024}] }
        dict lappend Fetching $url [list $stanza $ctx]
        if {[llength [dict get $Fetching $url]] == 1} {
            set id chatmail-[clock microseconds]
            # The account's certificate answers apply when the backend knows
            # the account; a bare client (a test's) fetches under the
            # installation's.
            set acc [list -acc [$self Me]]
            if {[catch {[$client cget -owner] account get -acc [$self Me]}]} { set acc {} }
            if {[catch {[$client cget -owner] http download -id $id -url $url -max_bytes $max \
                    {*}$acc -command [mymethod OnFetched $url] -onerror [mymethod OnFetchFailed $url]} err]} {
                $self OnFetchFailed $url $err
            }
        }
        return ""
    }

    method OnFetched {url result} {
        set waiting [dict getdef $Fetching $url {}]
        dict unset Fetching $url
        set st [dict getdef $result status 0]
        if {$st < 200 || $st > 299} { $self OnFetchFailed $url "status $st"; return }
        set data [dict getdef $result data ""]
        if {$data eq "" && [dict getdef $result path ""] ne ""} {
            catch {
                set fh [open [dict get $result path] rb]
                try { set data [read $fh] } finally { close $fh }
                file delete -- [dict get $result path]
            }
        }
        foreach w $waiting {
            lassign $w stanza ctx
            dict set Fetched $url $data
            set node [$self Open $stanza $ctx]
            dict unset Fetched $url
            if {$node eq ""} continue
            $self HandOn $stanza $ctx $node
        }
    }

    # A mail opened after its fetch, handed where its stanza came from: a
    # room's to muc, an archived one to the archive's place (Archived), a
    # live one to message.
    method HandOn {stanza ctx node} {
        switch -- [lindex $ctx 0] {
            room {
                catch {$client muc OnGroupchatMessage [Bare [xsearch $stanza -get @from]] \
                    [jid resource [xsearch $stanza -get @from]] $node}
            }
            archive { $self Archived $node {*}[lrange $ctx 1 end] }
            default { $client message OnMessage $node }
        }
    }

    # An archived mail opened late (its ciphertext fetched by url after the
    # page that brought it was filed, which dropped it meanwhile): filed as
    # that page would have, under the archive's stamp and ids, through
    # message.tcl's Classify -- the node keeps its `archived` mark -- and
    # stored with no <New>: history, not an arrival, so nothing alerts for
    # it as new. The chat is told as a history relay tells it (message
    # <CatchupDone> with the count), on which a host reloads it. Without
    # the archive's place (a caller that did not give it) the stamp and
    # ids are the node's own.
    method Archived {node ts {chat ""} {ids ""} {clock server}} {
        if {$chat eq ""} {
            set peer [xsearch $node -get @from]
            if {[$self OwnStanza $node]} { set peer [xsearch $node -get @to] }
            set chat [$client message PeerChat $peer $node]
        }
        if {$ids eq ""} { set ids [$client message ExtractEnvelopeIds $node $chat] }
        if {$ts eq ""} {
            set ts [clock microseconds]
            set clock local
        }
        set own [expr {![string match {*\?join} $chat] && [lindex $ids 1] ne ""}]
        set r [$client message Classify $chat $node $ts $ids $clock $own]
        if {[$client message ApplyPatchVerdict $chat $r]} return
        set n 0
        switch [dict get $r verdict] {
            confirmed { $client message HandleConfirmation $chat [list [dict get $r reconciled]] }
            new {
                set n [llength [dict getdef [$client message messagestore store [list [dict get $r msg]]] inserted {}]]
            }
            unreadable { if {![dict get $r seen]} { $client message AbsorbRun $chat $r } }
            opened { if {[$client message ApplyOpened $chat $r]} { set n 1 } }
        }
        $client message FlushRuns
        if {$n} {
            $client message EmitTail $chat
            $client emit message <CatchupDone> -jid $chat -count $n
        }
    }

    # A ciphertext that could not be had (gone, over its size, the network):
    # the mail is kept as its notice, never dropped.
    method OnFetchFailed {url why} {
        set waiting [dict getdef $Fetching $url {}]
        dict unset Fetching $url
        jlog inform "chatmail: an encrypted mail could not be fetched: $why"
        foreach w $waiting {
            lassign $w stanza ctx
            $self HandOn $stanza $ctx [$self Unreadable $stanza "the message could not be fetched"]
        }
    }

    proc Node {tag attrs children {body ""} {ns ""}} {
        dict create tag $tag attrs $attrs children $children body $body tail {} ns $ns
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
        expr {$ns eq "" ? "jabber:client" : $ns}
    }

    # One encrypted mail opened into a plaintext stanza for message.tcl
    # (openpgp_decrypted), or "" for what is no row (a SecureJoin step, a
    # group's bookkeeping, a mail that does not open, one being fetched).
    # CTX live, room, or archive followed by where the archive files it
    # (decryptForwarded).
    method Open {stanza ctx} {
        set kind [lindex $ctx 0]
        set mail [MailNode $stanza]
        set own [$self OwnStanza $stanza]
        set sender [string tolower [xsearch $mail -get @from]]
        if {$own} { set sender [$self Me] }
        if {!$Crypto} { return [$self Unreadable $stanza "OpenPGP is not in this build"] }
        set sec ""
        catch {set sec [$client ox secret]}
        if {$sec eq ""} { return [$self Unreadable $stanza "no OpenPGP key on this device"] }
        # M1: in a 1:1 chat the envelope's sender is the chat's contact; a
        # stanza from one contact carrying another's mail is refused.
        if {!$own && [xsearch $stanza -get @type] ne "groupchat"} {
            set chatAddr [$self AddrOf [xsearch $stanza -get @from]]
            if {$chatAddr eq "" || $chatAddr ne $sender} {
                jlog warn "chatmail: a mail whose sender is not its chat's contact refused"
                return [$self Unreadable $stanza "the message names another sender"]
            }
        }
        if {[catch {$self Ciphertext $stanza $mail $ctx} ct]} {
            return [$self Unreadable $stanza $ct]
        }
        if {$ct eq ""} { return "" }
        # The keys a signature may be by: ours for our own mail, else the
        # sender's verified and Autocrypt keys -- never a gossiped one (H3).
        set verify {}
        set verified ""
        if {$own || $sender eq [$self Me]} {
            lappend verify [$client ox public]
        } else {
            set st [$self Peer $sender]
            set verified [dict get $st verified_key]
            foreach k {verified_key public_key} {
                if {[dict get $st $k] ne ""} { lappend verify [dict get $st $k] }
            }
        }
        if {[catch {::tacky::crypto::openpgp decrypt $ct -key $sec -max $::tacky::xmpp::chatmail::mime::MAX_BYTES -verify $verify} d]} {
            jlog inform "chatmail: a mail from $sender does not open"
            return [$self Unreadable $stanza "the message could not be decrypted"]
        }
        # A stored key that is no key (the binding's `skipped`) goes.
        if {!$own && $sender ne [$self Me]} {
            foreach i [dict getdef $d skipped {}] { $self DropKey $sender [lindex $verify $i] }
        }
        # H1: an encrypted mail's headers are the inner ones alone; nothing
        # the gateway wrote outside fills one in.
        if {[catch {::tacky::xmpp::chatmail read [dict get $d plain] {}} r]} {
            jlog inform "chatmail: a mail from $sender does not parse: [lindex $::errorCode 2]"
            return [$self Unreadable $stanza "the message could not be read"]
        }
        if {[dict get $r msgid] eq ""} { dict set r msgid [xsearch $mail -get @id] }
        # The signer counts only with a signature that verified (signed_by
        # alone is an unverified claim); SIGNERKEY the key that verified it.
        set signer ""
        set signerKey ""
        if {[dict get $d valid]} {
            set signer [string toupper [dict get $d signed_by]]
            foreach k $verify {
                if {![catch {::tacky::crypto::openpgp fingerprint $k} f] && [string toupper $f] eq $signer} {
                    set signerKey $k
                }
            }
            if {$signerKey eq ""} { set signer "" }
        }
        # AUTHORIZED: the signer is a key known before this mail (the
        # verified one, or the Autocrypt key we held): only such a mail may
        # change a group or gossip keys (N1).
        set authorized [expr {$signer ne ""}]
        # A first contact's (or an unverified contact's changed) key: the
        # mail's own inner, signed Autocrypt header for the sender, checked
        # by opening the mail again against that key alone -- never for a
        # sender with a verified key (only that key speaks for them), and
        # only for a key not tried already (N2). Such a signer is a plain
        # Autocrypt key change: it signs the row, it authorizes nothing.
        if {$signer eq "" && !$own && $verified eq ""} {
            set ac [::tacky::xmpp::chatmail::autocrypt parse [dict get $r autocrypt]]
            if {$ac ne "" && [dict get $ac addr] eq $sender && [dict get $ac keydata] ni $verify
                    && ![catch {::tacky::crypto::openpgp fingerprint [dict get $ac keydata]} f]
                    && ![catch {::tacky::crypto::openpgp decrypt $ct -key $sec -max $::tacky::xmpp::chatmail::mime::MAX_BYTES -verify [list [dict get $ac keydata]]} d2]
                    && [dict get $d2 valid]} {
                set signer [string toupper $f]
                set signerKey [dict get $ac keydata]
            }
        }
        # The inner From is the sender's own word; the envelope is the
        # gateway's. A mismatch is a forwarded or forged message: unsigned.
        if {!$own && [dict get $r from addr] ne $sender} {
            set signer ""
            set signerKey ""
            set authorized 0
        }
        # M1 in a room: a nick that is an address must be the signer's.
        if {!$own && [xsearch $stanza -get @type] eq "groupchat"} {
            set nick [Unescape [jid resource [xsearch $stanza -get @from]]]
            if {[string first @ $nick] > 0 && [string tolower $nick] ne $sender} {
                set signer ""
                set signerKey ""
                set authorized 0
            }
        }
        if {!$own && $kind ne "archive"} { $self LearnInner $sender $r $signer $signerKey $authorized }
        # SecureJoin steps: acted on live, never a row.
        set step [dict get $r securejoin step]
        if {$step ne ""} {
            if {!$own && $kind ne "archive"} { $self EncStep $sender $r $signer $signerKey }
            # vg-member-added is also the group's member-added mail: a row,
            # and the group's bookkeeping below.
            if {$step ne "member-added"} { return "" }
        }
        # Groups: the headers' bookkeeping (H2: signed mail of members only).
        set gid [dict getdef [dict get $r group] id ""]
        if {$gid ne "" && $kind ne "archive"} { $self GroupHeaders $gid $sender $r $own $signer $authorized }
        if {[dict get $r request_mdn] && !$own} { $self Put mdn/[dict get $r msgid] 1 }
        # M1 in a room: a plain display nick is the gateway's word; one that
        # is not the sender's known name shows as the address instead.
        if {!$own && [xsearch $stanza -get @type] eq "groupchat"} {
            set from [xsearch $stanza -get @from]
            set nick [Unescape [jid resource $from]]
            if {[string tolower $nick] ne $sender && $nick ne [dict get [$self Peer $sender] name]} {
                dict set stanza attrs from "[jid bare $from]/[Escape $sender]"
            }
        }
        set n [$self Render $stanza $r [expr {$signer ne "" ? "pgp:$signer" : ""}]]
        if {$n ne "" && !$own && $kind ne "room"} { $self MaybeRelay $stanza $ctx $sender $r }
        return $n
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
    method Unreadable {stanza why} {
        set kids [Kept $stanza]
        set mail [MailNode $stanza]
        set id [xsearch $mail -get @id]
        lappend kids [Node body {} {} $::tacky::xmpp::client::chatmail::FALLBACK_BODY]
        if {$id ne ""} { lappend kids [Node origin-id [dict create id $id] {} "" urn:xmpp:sid:0] }
        set n [Node message [dict get $stanza attrs] $kids "" [StanzaNs $stanza]]
        dict set n unreadable unreadable:urn:xmpp:openpgp:0
        if {[dict exists $stanza archived]} { dict set n archived [dict get $stanza archived] }
        return $n
    }

    # Autocrypt state from inside a decrypted mail, and only from a signed
    # one (SIGNER the verified signer's fingerprint, "" for none): its own
    # Autocrypt header when the signature is by that very key (M2), the
    # gossip for the mail's other inner recipients and the keys of contact
    # cards (H3), the name and the picture.
    method LearnInner {sender r signer signerKey authorized} {
        if {$signer eq ""} return
        set now [clock seconds]
        set date [dict get $r date]
        set ac [::tacky::xmpp::chatmail::autocrypt parse [dict get $r autocrypt]]
        set st [$self Peer $sender]
        if {$ac ne "" && [dict get $ac keydata] eq $signerKey} {
            set st [::tacky::xmpp::chatmail::autocrypt update $st $sender $ac $date $now]
        }
        set name [dict get $r from name]
        if {$name ne "" && $name ne [dict get $st name]} {
            dict set st name $name
            $self HintContact $sender [j name -ns $::tacky::xmpp::client::chatmail::NS -body $name]
        }
        $self SavePeer $sender $st
        set rcpts [dict get $r to]
        # Gossip and cards only from a signer known before this mail (N1).
        if {!$authorized} { set rcpts {} }
        foreach g [dict get $r gossip] {
            set gh [::tacky::xmpp::chatmail::autocrypt parse $g]
            if {$gh eq ""} continue
            set a [dict get $gh addr]
            if {$a eq [$self Me] || $a eq $sender || $a ni $rcpts} continue
            if {[catch {::tacky::crypto::openpgp fingerprint [dict get $gh keydata]}]} continue
            $self SavePeer $a [::tacky::xmpp::chatmail::autocrypt gossip [$self Peer $a] $gh $date $now]
        }
        foreach v [expr {$authorized ? [dict get $r vcards] : {}}] {
            set a [dict get $v email]
            if {$a eq "" || [dict get $v key] eq "" || $a eq [$self Me]} continue
            if {[catch {::tacky::crypto::openpgp fingerprint [dict get $v key]}]} continue
            set pst [$self Peer $a]
            if {[dict get $pst public_key] eq "" && [dict get $pst verified_key] eq ""} {
                dict set pst gossip_key [dict get $v key]
                dict set pst gossip_timestamp $now
                $self SavePeer $a $pst
            }
        }
        set ua [dict get $r user_avatar]
        if {$ua ne ""} {
            if {$ua eq "0"} {
                $self HintContact $sender [j avatar -ns $::tacky::xmpp::client::chatmail::NS]
            } else {
                set sha [binary encode hex [::tacky::crypto::digest sha-1 $ua]]
                $self HintContact $sender [j avatar -ns $::tacky::xmpp::client::chatmail::NS \
                    -type [ImageType $ua] -sha1 $sha -body [binary encode base64 $ua]]
            }
        }
    }

    proc ImageType {b} {
        if {[string range $b 0 3] eq "\x89PNG"} { return image/png }
        if {[string range $b 0 2] eq "GIF"} { return image/gif }
        if {[string range $b 8 11] eq "WEBP"} { return image/webp }
        return image/jpeg
    }

    method HintContact {addr payload} {
        foreach d [$self Gateways] {
            $self Hint [JidOf $addr $d] $payload
            return
        }
    }

    # The plaintext stanza of a decrypted mail.
    method Render {stanza r senderFp} {
        set NS $::tacky::xmpp::client::chatmail::NS
        set kids [Kept $stanza]
        set msgid [dict get $r msgid]
        set body [dict get $r text]
        if {[llength [dict get $r mdn_for]]} {
            lappend kids [Node displayed [dict create id [lindex [dict get $r mdn_for] 0]] {} "" urn:xmpp:chat-markers:0]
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
        } elseif {[dict get $r edit_of] ne ""} {
            lappend kids [Node replace [dict create id [dict get $r edit_of]] {} "" urn:xmpp:message-correct:0]
        } else {
            if {[dict get $r in_reply_to] ne ""} {
                lappend kids [Node reply [dict create id [dict get $r in_reply_to]] {} "" urn:xmpp:reply:0]
            }
            if {[dict get $r sticker]} {
                lappend kids [Node sticker {} {} "" urn:xmpp:stickers:0]
            }
            foreach f [dict get $r files] {
                set share [$self LandFile $f [dict get $r voice] [dict get $r duration]]
                if {$share ne ""} { lappend kids $share }
                if {$body eq ""} { set body [dict get $f name] }
            }
            set loc [dict get $r location]
            if {$loc ne ""} {
                lappend kids [Node geoloc {} [list [Node lat {} {} [dict get $loc lat]] \
                    [Node lon {} {} [dict get $loc lon]]] "" http://jabber.org/protocol/geoloc]
                if {$body eq ""} { set body "geo:[dict get $loc lat],[dict get $loc lon]" }
            }
            if {[dict get $r ephemeral] ne "" && [dict get $r ephemeral] > 0} {
                lappend kids [Node ephemeral [dict create timer [dict get $r ephemeral]] {} "" urn:xmpp:ephemeral:0]
            }
        }
        if {$body ne ""} { lappend kids [Node body {} {} $body] }
        # No XEP-0380 hint here: the row's encryption is the marker's
        # (openpgp_decrypted), and message.tcl reads a hint beside a body as
        # a foreign encryption's notice.
        if {$msgid ne ""} { lappend kids [Node origin-id [dict create id $msgid] {} "" urn:xmpp:sid:0] }
        set attrs [dict get $stanza attrs]
        if {$msgid ne ""} { dict set attrs id $msgid }
        set n [Node message $attrs $kids "" [StanzaNs $stanza]]
        dict set n openpgp_decrypted 1
        dict set n sender_fp $senderFp
        if {[dict exists $stanza archived]} { dict set n archived [dict get $stanza archived] }
        return $n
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
            "[clock microseconds]-[string range [binary encode hex [::tacky::crypto::random 4]] 0 7].part"]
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
        set attrs {}
        if {$voice && [string match audio/* $mime]} {
            dict set attrs disposition inline
            if {$duration ne ""} { lappend fileKids [Node length {} {} $duration] }
        }
        Node file-sharing $attrs [list [Node file {} $fileKids "" urn:xmpp:file:metadata:0] \
            [Node sources {} [list [Node url-data [dict create target [dict get $landed url]] {} "" http://jabber.org/protocol/url-data]]]] \
            "" urn:xmpp:sfs:0
    }

    # Whether a row's signer is not the contact's verified key (messagestore
    # RowToDict through message.tcl SenderUntrusted).
    method senderUntrusted {fromJid fp} {
        if {![string match pgp:* $fp]} { return 1 }
        set fpr [string range $fp 4 end]
        set addr [$self AddrOf $fromJid]
        if {$addr eq "" || [Bare $fromJid] eq [$self Me]} {
            return [expr {$fpr ne [$client ox fingerprint]}]
        }
        set st [$self Peer $addr]
        if {[dict get $st verified_key] eq ""} { return 1 }
        if {[catch {::tacky::crypto::openpgp fingerprint [dict get $st verified_key]} vf]} { return 1 }
        expr {[string toupper $vf] ne $fpr}
    }

    # ================================================================ groups

    # H2: a group's members, name and picture change only by a signed mail
    # (SIGNER) of a current member (any signed sender for a group new here),
    # once per Message-ID, and a member change only when its signed Date is
    # not older than the last one taken (a replayed old member-added cannot
    # add back a member removed since).
    method GroupHeaders {gid sender r own signer authorized} {
        if {!$own && $signer eq ""} return
        set g [$self Group $gid]
        set first [expr {$g eq ""}]
        # A known group changes only by a member's known key (N1): a key the
        # mail itself brought speaks for nobody's group.
        if {!$first && !$own && !$authorized} {
            jlog inform "chatmail: a group change signed by a key first seen in it ignored"
            return
        }
        if {!$first && !$own && $sender ni [dict getdef $g members {}]} {
            jlog inform "chatmail: a group change from a non-member ignored"
            return
        }
        set msgid [dict get $r msgid]
        set seen [dict getdef $g seen {}]
        if {$msgid ne "" && $msgid in $seen} return
        set date [dict get $r date]
        if {$date eq ""} { set date [clock seconds] }
        set gr [dict get $r group]
        set h [dict get $r headers]
        set members [dict getdef $g members {}]
        set changes {}
        set changedAt [dict getdef $g changed_at 0]
        if {$first || $date >= $changedAt} {
            set res [::tacky::xmpp::chatmail::groups apply $members $h $sender \
                [dict get $r to] [$self Me] $first]
            set members [dict get $res members]
            set changes [dict get $res changes]
            if {[llength $changes] || $first} { set changedAt [expr {max($changedAt, $date)}] }
        }
        set name [dict get $gr name]
        if {$name eq ""} { set name [dict getdef $g name ""] }
        set changed [expr {$first || [llength $changes]}]
        set renamed [expr {$name ne [dict getdef $g name ""]}]
        if {$msgid ne ""} { set seen [lrange [list {*}$seen $msgid] end-63 end] }
        $self PutGroup $gid [dict create id $gid name $name members $members changed_at $changedAt seen $seen]
        if {$own} return
        set res [dict create members $members]
        set domain ""
        foreach d [$self Gateways] { set domain $d; break }
        if {$domain eq ""} return
        set room $gid@$domain
        if {$changed} {
            set me [$self Me]
            $self Hint $room [j members -ns $::tacky::xmpp::client::chatmail::NS {
                foreach m [dict get $res members] {
                    if {$m eq $me} continue
                    j member -addr $m -name [dict getdef [$self Peer $m] name ""]
                }
            }]
        }
        if {$renamed && $name ne ""} {
            $self Hint $room [j name -ns $::tacky::xmpp::client::chatmail::NS -body $name]
        }
        set av [dict get $gr avatar]
        if {$av eq "0"} {
            $self Hint $room [j avatar -ns $::tacky::xmpp::client::chatmail::NS]
        } elseif {$av ne ""} {
            foreach f [dict get $r files] {
                if {[dict get $f name] eq $av} {
                    set b [dict get $f data]
                    $self Hint $room [j avatar -ns $::tacky::xmpp::client::chatmail::NS -type [ImageType $b] \
                        -sha1 [binary encode hex [::tacky::crypto::digest sha-1 $b]] -body [binary encode base64 $b]]
                }
            }
        }
    }

    # ================================================================ SecureJoin

    # A cleartext step: the joiner's vc-request (or vg-request) to us.
    method ClearStep {stanza mail h} {
        set sender [string tolower [xsearch $mail -get @from]]
        set step [::tacky::xmpp::chatmail::securejoin step $h]
        if {[dict get $step step] ne "request"} return
        set inv [dict get $step inv]
        set i [$self Get invite/$inv]
        if {$i eq "" || [dict getdef $i expires 0] < [clock seconds]} {
            jlog inform "chatmail: a SecureJoin request for no live invite of ours ignored"
            return
        }
        set st [$self Peer $sender]
        if {[dict get $st public_key] eq ""} {
            jlog inform "chatmail: a SecureJoin request with no key ignored"
            return
        }
        set kind [expr {[dict getdef $i gid ""] ne "" ? "vg" : "vc"}]
        $self SendStep $sender [list Secure-Join $kind-auth-required] [dict get $st public_key]
        $client emit chatmail <SecureJoin> -jid [$self ContactJid $sender] -step auth-required -role inviter \
            -group [dict getdef $i gid ""]
    }

    method ContactJid {addr} {
        foreach d [$self Gateways] { return [JidOf $addr $d] }
        return ""
    }

    # An encrypted step from SENDER. SIGNER is the fingerprint of the key
    # whose signature verified ("" for none), SIGNERKEY that key: every step
    # needs it, and the key that ends up verified is always the one whose
    # fingerprint is the code's (C1, C2), never whatever key is current.
    method EncStep {sender r signer signerKey} {
        set s [dict get $r securejoin]
        if {$signer eq ""} {
            jlog warn "chatmail: an unsigned SecureJoin step from $sender ignored"
            return
        }
        set gossipOk 0
        foreach g [dict get $r gossip] {
            set gh [::tacky::xmpp::chatmail::autocrypt parse $g]
            if {$gh ne "" && [dict get $gh addr] eq [$self Me]
                    && ![catch {::tacky::crypto::openpgp fingerprint [dict get $gh keydata]} f]
                    && [string toupper $f] eq [$client ox fingerprint]} { set gossipOk 1 }
        }
        switch -- [dict get $s step] {
            auth-required {
                # Joiner: signed by the code's key.
                set j [$self Get join/$sender]
                if {$j eq "" || [dict get $j step] ne "requested"} return
                if {$signer ne [dict get $j fpr]} {
                    jlog warn "chatmail: SecureJoin with $sender stopped: the key is not the code's"
                    $client emit chatmail <SecureJoin> -jid [$self ContactJid $sender] -step failed -role joiner \
                        -group [dict getdef $j gid ""]
                    $self Del join/$sender
                    return
                }
                set kind [expr {[dict getdef $j gid ""] ne "" ? "vg" : "vc"}]
                set hdrs [list Secure-Join $kind-request-with-auth Secure-Join-Auth [dict get $j auth] \
                    Secure-Join-Fingerprint [$client ox fingerprint]]
                if {[dict getdef $j gid ""] ne ""} { lappend hdrs Secure-Join-Group [dict get $j gid] }
                $self SendStep $sender $hdrs $signerKey
                dict set j step auth-sent
                dict set j key [binary encode base64 $signerKey]
                $self Put join/$sender $j
                $client emit chatmail <SecureJoin> -jid [$self ContactJid $sender] -step request-with-auth -role joiner \
                    -group [dict getdef $j gid ""]
            }
            request-with-auth {
                # Inviter: AUTH one of our live invites, the fingerprint the
                # signer's, our own key gossiped to us.
                set auth [dict get $s auth]
                set inv ""
                set now [clock seconds]
                foreach k [$self Keys invite/*] {
                    set iv [$self Get $k]
                    if {[dict getdef $iv expires 0] < $now} continue
                    if {[::tacky::crypto::equal [encoding convertto utf-8 [dict getdef $iv auth ""]] \
                            [encoding convertto utf-8 $auth]]} { set inv $k }
                }
                if {$inv eq "" || !$gossipOk || $signer ne [dict get $s fpr]} {
                    jlog warn "chatmail: a SecureJoin request-with-auth from $sender refused"
                    return
                }
                set i [$self Get $inv]
                $self Verify $sender $signerKey
                set gid [dict getdef $i gid ""]
                if {$gid eq ""} {
                    $self SendStep $sender [list Secure-Join vc-contact-confirm] $signerKey
                } else {
                    $self AddMemberMail $gid $sender 1
                }
                $client emit chatmail <SecureJoin> -jid [$self ContactJid $sender] -step done -role inviter -group $gid
            }
            contact-confirm {
                set j [$self Get join/$sender]
                if {$j eq "" || [dict get $j step] ne "auth-sent" || [dict getdef $j gid ""] ne ""
                        || $signer ne [dict get $j fpr]} return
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
                # on the group's member-added mail (core main, 2026-11-17).
                set j [$self Get join/$sender]
                set gid [dict getdef [dict get $r group] id ""]
                if {$j eq "" || [dict get $j step] ne "auth-sent" || [dict getdef $j gid ""] eq ""
                        || [string tolower [dict get $j gid]] ne [string tolower $gid]
                        || [dict getdef [dict get $r group] member_added ""] ne [$self Me]
                        || $signer ne [dict get $j fpr]} return
                $self JoinDone $sender $j
            }
            default {}
        }
    }

    # The joiner's end: the key checked at auth-required (its fingerprint
    # the code's) is the one verified.
    method JoinDone {sender j} {
        set key ""
        catch {set key [binary decode base64 [dict getdef $j key ""]]}
        if {$key ne "" && ![catch {::tacky::crypto::openpgp fingerprint $key} f]
                && [string toupper $f] eq [dict get $j fpr]} {
            $self Verify $sender $key
        }
        $self Del join/$sender
        $client emit chatmail <SecureJoin> -jid [$self ContactJid $sender] -step done -role joiner -group [dict getdef $j gid ""]
    }

    method Verify {addr key} {
        set st [$self Peer $addr]
        dict set st verified_key $key
        dict set st verified_at [clock seconds]
        $self SavePeer $addr $st
        catch {
            $client emit chatmail <Verified> -jid [$self ContactJid $addr] \
                -fpr [string toupper [::tacky::crypto::openpgp fingerprint $key]]
        }
    }

    # A SecureJoin step mail, encrypted to KEY (and us), its recipient's key
    # gossiped (chatmail core ignores a step without it).
    method SendStep {addr hdrs key} {
        set msgid [::tacky::xmpp::chatmail::groups msgid [jid domain [$self Me]]]
        set opts [dict create from [dict create addr [$self Me]] to [list $addr] msgid $msgid \
            text [::tacky::xmpp::chatmail::securejoin body [lindex $hdrs 1]] securejoin $hdrs \
            autocrypt [::tacky::xmpp::chatmail::autocrypt header [$self Me] [$client ox public]] \
            gossip [list [::tacky::xmpp::chatmail::autocrypt header $addr $key nopreference]]]
        set c [::tacky::xmpp::chatmail compose $opts]
        if {[catch {::tacky::crypto::openpgp encrypt [dict get $c message] -to [list $key [$client ox public]] \
                -sign [$client ox secret] -compress 0} ct]} {
            jlog warn "chatmail: a SecureJoin step was not encrypted"
            return
        }
        $self WriteMail [$self ContactJid $addr] chat $msgid [list $addr] {} $ct "" "" ""
    }

    # A verb that needs OpenPGP, in a build without it: errorcode {TACKY
    # NOT_BUILT openpgp}, as every protocol left out answers.
    method NotBuilt {verb} {
        if {!$Crypto} { ::tacky::core::build::refuse "chatmail $verb" openpgp }
    }

    tackymethod invite {args} {
        $self NotBuilt invite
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
        set expires [expr {[clock seconds] + $::tacky::xmpp::client::chatmail::INVITE_TTL}]
        $self Put invite/$inv [dict create auth $auth gid $gid group $gname expires $expires]
        set me [$self Me]
        set name [jid username $me]
        set ca [list -fpr $fpr -addr $me -name $name -inv $inv -auth $auth]
        if {$gid ne ""} { lappend ca -group $gname -gid $gid }
        foreach d [$self Gateways] {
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
        $self NotBuilt join
        set c [::tacky::xmpp::chatmail::securejoin parse [dict get $args -code]]
        if {[dict get $c inv] eq ""} {
            return -code error -errorcode {CHATMAIL REFUSED v3} \
                "this invite needs a newer SecureJoin than this version speaks"
        }
        set addr [dict get $c addr]
        if {$addr eq [$self Me]} { error "chatmail join: that is our own invite" }
        set domain ""
        foreach d [$self Gateways] { set domain $d; break }
        if {$domain eq ""} {
            return -code error -errorcode {CHATMAIL NO_GATEWAY} "no Delta Chat gateway on this server"
        }
        if {[$client ox fingerprint] eq ""} {
            return -code error -errorcode {CHATMAIL NO_KEY} "no OpenPGP key yet: ox ensure first"
        }
        $self Put join/$addr [dict create fpr [dict get $c fpr] inv [dict get $c inv] auth [dict get $c auth] \
            gid [dict get $c gid] group [dict get $c group] step requested at [clock seconds]]
        # The first step in the clear: the gateway adds our Autocrypt header.
        set kind [expr {[dict get $c gid] ne "" ? "vg" : "vc"}]
        set body [::tacky::xmpp::chatmail::mime entity -type multipart/mixed -parts [list \
            [::tacky::xmpp::chatmail::mime entity -type text/plain -body "Secure-Join: $kind-request"]]]
        set to [JidOf $addr $domain]
        set msgid [::tacky::xmpp::chatmail::groups msgid [jid domain [$self Me]]]
        $client write [j message -to $to -type chat -id $msgid {
            j mail -ns $::tacky::xmpp::client::chatmail::NS -id $msgid {
                j to -body $addr
                j header -name Secure-Join -body $kind-request
                j header -name Secure-Join-Invitenumber -body [dict get $c inv]
                j mime -body [binary encode base64 $body]
            }
            j store -ns urn:xmpp:hints
        }]
        $client emit chatmail <SecureJoin> -jid $to -step request -role joiner -group [dict get $c gid]
        if {[dict get $c gid] ne ""} { return [dict get $c gid]@$domain }
        return $to
    }

    # ================================================================ sending

    method RefuseWrite {what} {
        if {$what in {"a file" "a reaction"}} return
        return -code error -errorcode [list CHATMAIL REFUSED $what] "$what is not available in a Delta Chat chat"
    }

    # The recipients of CHAT: {to members gid}.
    method Recipients {chat} {
        set addr [$self AddrOf $chat]
        if {$addr ne ""} { return [list [list $addr] ""] }
        set gid [$self GidOf $chat]
        set me [$self Me]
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

    # Our row for CHAT saying BODY, pending, its own id and origin id the
    # Message-ID MSGID.
    method OwnRow {chat body replyTs msgid} {
        set ts [clock microseconds]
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

    proc RowId {row} {
        foreach k {origin_id server_id own_id} {
            if {[dict get $row $k] ne ""} { return [dict get $row $k] }
        }
        return ""
    }

    method NewMsgid {chat} {
        set gid [$self GidOf $chat]
        if {$gid ne ""} { set gid [$self GroupId $gid] }
        ::tacky::xmpp::chatmail::groups msgid [jid domain [$self Me]] $gid
    }

    method Send {args} {
        array set opts {-body "" -reply_to_ts "" -chat ""}
        array set opts $args
        set chat $opts(-chat)
        # stickers send's sticker: a picture with Chat-Content: sticker.
        if {[info exists opts(-sticker)] && $opts(-sticker) ne ""} {
            return [$self SendSticker $chat $opts(-body) $opts(-sticker) $opts(-reply_to_ts)]
        }
        set msgid [$self NewMsgid $chat]
        set row [$self OwnRow $chat $opts(-body) $opts(-reply_to_ts) $msgid]
        set loc [expr {[info exists opts(-location)] ? $opts(-location) : ""}]
        if {$loc ne ""} { dict set row location $loc }
        $client message messagestore store [list $row]
        $client message HandleInsertion $chat [list [dict get $row timestamp]]
        set job [dict create kind message chat $chat msgid $msgid text $opts(-body) \
            reply [dict get $row reply_id] quote "" files {} location $loc]
        if {[dict get $row reply_id] ne ""} {
            set target [$client message messagestore rowAt $chat $opts(-reply_to_ts)]
            dict set job quote [string range [dict getdef $target body ""] 0 499]
        }
        $self Later Deliver $job
        return [dict get $row timestamp]
    }

    method SendFile {args} {
        array set opts {-chat "" -path "" -name "" -mime "" -caption "" -reply_to_ts "" -kind "" -duration 0}
        array set opts $args
        set chat $opts(-chat)
        if {$opts(-path) eq "" || ![file isfile $opts(-path)] || [file size $opts(-path)] == 0} {
            error "send_file: the file is empty or not readable: [file tail $opts(-path)]"
        }
        set name [expr {$opts(-name) ne "" ? $opts(-name) : [file tail $opts(-path)]}]
        set mime $opts(-mime)
        if {$mime eq ""} { set mime application/octet-stream }
        set msgid [$self NewMsgid $chat]
        set caption [string trim $opts(-caption)]
        set row [$self OwnRow $chat $caption $opts(-reply_to_ts) $msgid]
        dict set row attachments [list [dict create url "" path $opts(-path) name $name mime $mime \
            size [file size $opts(-path)] type [expr {[string match image/* $mime] ? "image" : "file"}]]]
        $client message messagestore store [list $row]
        $client message HandleInsertion $chat [list [dict get $row timestamp]]
        set fh [open $opts(-path) rb]
        try { set data [read $fh] } finally { close $fh }
        set voice [expr {$opts(-kind) eq "voice"}]
        $self Later Deliver [dict create kind message chat $chat msgid $msgid text $caption \
            reply [dict get $row reply_id] quote "" location "" voice $voice \
            duration [expr {$opts(-duration) > 0 ? $opts(-duration) : ""}] \
            files [list [dict create name $name mime $mime data $data]]]
        return [dict get $row timestamp]
    }

    # A sticker (stickers send: {pack ID attachment ATT}): our row a sticker
    # row, the picture's bytes where the device holds them (file
    # plain_copy) or downloaded once, then the mail with Chat-Content:
    # sticker and the picture as its file.
    method SendSticker {chat name sticker replyTs} {
        set att [dict get $sticker attachment]
        dict set att type image
        set msgid [$self NewMsgid $chat]
        set row [$self OwnRow $chat $name $replyTs $msgid]
        dict set row attachments [list $att]
        dict set row sticker 1
        dict set row sticker_pack [dict getdef $sticker pack ""]
        $client message messagestore store [list $row]
        $client message HandleInsertion $chat [list [dict get $row timestamp]]
        set job [dict create kind message chat $chat msgid $msgid text "" reply [dict get $row reply_id] \
            quote "" location "" sticker 1 files {}]
        $self StickerBytes $job $att 0
        return [dict get $row timestamp]
    }

    method StickerBytes {job att fetched args} {
        set url [dict getdef $att url ""]
        set path ""
        if {[catch {$client file plain_copy -url $url -path [dict getdef $att path ""]} path] || ![file isfile $path]} {
            if {$fetched || $url eq ""} {
                $self FailJob $job "the sticker's picture is not here"
                return
            }
            if {[catch {$client file download -url $url -command [mymethod StickerBytes $job $att 1] \
                    -onerror [mymethod FailJob $job]} err]} {
                $self FailJob $job "the sticker's picture could not be fetched: $err"
            }
            return
        }
        set fh [open $path rb]
        try { set data [read $fh] } finally { close $fh }
        set mime [dict getdef $att mime ""]
        if {$mime eq ""} { set mime image/webp }
        set name [file tail [dict getdef $att name ""]]
        if {$name eq ""} {
            set ext [dict getdef {image/png .png image/gif .gif image/jpeg .jpg image/webp .webp} $mime .webp]
            set name sticker$ext
        }
        dict set job files [list [dict create name $name mime $mime data $data]]
        $self Deliver $job
    }

    method Edit {args} {
        array set opts $args
        set chat $opts(-chat)
        set row [$client message messagestore rowAt $chat $opts(-timestamp)]
        if {$row eq "" || [dict get $row own_id] eq ""} return
        set target [RowId $row]
        $self Later Deliver [dict create kind edit chat $chat msgid [$self NewMsgid $chat] \
            text $opts(-body) edit_of $target reply $target]
        set targetTs [$client message messagestore applyEditAt $chat [dict get $row timestamp] \
            $opts(-body) "" [clock microseconds] [dict create encryption openpgp sender_fp [dict get $row sender_fp]] local]
        if {$targetTs ne ""} { $client message EmitMessagePatch $chat $targetTs }
        return
    }

    method Retract {args} {
        array set opts $args
        set chat $opts(-chat)
        set row [$client message messagestore rowAt $chat $opts(-timestamp)]
        if {$row eq "" || [dict get $row own_id] eq ""} return
        set target [RowId $row]
        $self Later Deliver [dict create kind delete chat $chat msgid [$self NewMsgid $chat] delete_of [list $target]]
        set ts [$client message Retract $chat $opts(-timestamp)]
        if {$ts ne ""} { $client message EmitRetracted $chat $ts }
        return
    }

    method React {chat targetTs old new} {
        set row [$client message messagestore rowAt $chat $targetTs]
        if {$row eq ""} return
        $self Later Deliver [dict create kind reaction chat $chat msgid [$self NewMsgid $chat] \
            reaction $new reply [RowId $row]]
    }

    method Resend {msg} {
        set chat [dict get $msg chat_jid]
        set row [$client message messagestore rowByOwnId $chat [dict get $msg own_id]]
        if {$row eq "" || [dict get $row server_status] ni {pending failed}} return
        set files {}
        foreach att [dict getdef $row attachments {}] {
            set p [dict getdef $att path ""]
            if {$p eq "" || ![file isfile $p]} continue
            set fh [open $p rb]
            try { set data [read $fh] } finally { close $fh }
            lappend files [dict create name [dict getdef $att name [file tail $p]] \
                mime [dict getdef $att mime application/octet-stream] data $data]
        }
        $self Later Deliver [dict create kind message chat $chat msgid [dict get $row own_id] \
            text [dict get $row body] reply [dict get $row reply_id] quote "" files $files location "" \
            sticker [dict getdef $row sticker 0]]
    }

    # mark_displayed on a mail chat: an encrypted MDN for a message that
    # asked (Chat-Disposition-Notification-To) and is not ours.
    method Displayed {chat ts} {
        if {![$self Routes $chat]} return
        set row [$client message messagestore rowAt $chat $ts]
        if {$row eq "" || [dict get $row own_id] ne "" || [dict get $row encryption] ne "openpgp"} return
        set id [dict get $row origin_id]
        if {$id eq "" || [$self Get mdn/$id] eq ""} return
        if {[catch {$client message MarkersEnabled} on] || !$on} return
        $self Del mdn/$id
        $self Later Deliver [dict create kind mdn chat $chat msgid [$self NewMsgid $chat] mdn_for $id]
    }

    # One mail of ours composed, encrypted and written (or in the clear
    # to a contact with no key).
    method Deliver {job} {
        set chat [dict get $job chat]
        set msgid [dict get $job msgid]
        lassign [$self Recipients $chat] to gid
        if {![llength $to]} {
            $self FailJob $job "no recipients known for this group yet"
            return
        }
        lassign [$self KeysOf $to] keys missing
        set me [$self Me]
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
        set own [$client ox public]
        if {$own eq ""} {
            $client ox ensure [mymethod Deliver $job] [mymethod FailJob $job]
            return
        }
        set g [$self Group $gid]
        set opts [dict create from [dict create addr $me name [$self OwnName]] to $to msgid $msgid \
            autocrypt [::tacky::xmpp::chatmail::autocrypt header $me $own]]
        foreach k {text quote edit_of delete_of mdn_for location voice duration files securejoin sticker} {
            if {[dict exists $job $k]} { dict set opts $k [dict get $job $k] }
        }
        if {[dict exists $job reaction]} { dict set opts reaction [dict get $job reaction] }
        set reply [dict getdef $job reply ""]
        if {$reply ne ""} { dict set opts in_reply_to $reply }
        if {[dict get $job kind] eq "message"} { dict set opts request_mdn 1 }
        # Our profile picture, once per change to each recipient (the
        # spec's user_avatar_update_state): only on our own mails that a
        # person reads, never on a step, a receipt or a reaction.
        set avatar {}
        if {[dict get $job kind] in {message edit member}} {
            set avatar [$self AvatarToSend [lmap a $to { if {$a in $keyless} continue; set a }]]
            if {[llength $avatar]} { dict set opts user_avatar [lindex $avatar 1] }
        }
        if {$gid ne ""} {
            dict set opts group [dict create id $gid name [dict getdef $g name $gid]]
            foreach k {member_added member_removed name_changed group_avatar} {
                if {[dict exists $job $k]} { dict set opts $k [dict get $job $k] }
            }
        }
        if {[llength $missing]} {
            if {$gid ne ""} {
                $self FailJob $job "no key yet for [join $missing {, }]"
                return
            }
            # A 1:1 mail to a contact without a key: cleartext MIME (rule 2
            # holds: there is no key).
            set st [$self Peer [lindex $to 0]]
            if {[dict get $st prefer_encrypt] eq "mutual" && [dict get $st last_seen] > 0} {
                $client emit chatmail <NoKey> -jid $chat
            }
            dict set opts protect 0
            # No picture in the clear: it waits for the first encrypted mail.
            dict unset opts user_avatar
            set avatar {}
            # A file in the clear goes the way any client's does: uploaded
            # to our service as it is, the plain XMPP message (body, OOB and
            # XEP-0447) with a <mail/> of <to/>s and headers alone, and the
            # gateway fetches it and writes the MIME (mail-0.md). <mime/> is
            # for text alone.
            if {[llength [dict getdef $job files {}]]} {
                set files [dict get $job files]
                dict set opts files {}
                set c [::tacky::xmpp::chatmail compose $opts]
                $self ClearFiles $chat $job $to [dict get $c headers] $files {}
                return
            }
            set c [::tacky::xmpp::chatmail compose $opts]
            $self WriteMail $chat [lindex [$self Addressing $chat] 0] $msgid $to [dict get $c headers] "" \
                [dict get $c body] [dict getdef $job text ""] [$self OwnName] "" "" [dict getdef $job xid ""]
            $self SetCleartext $chat $msgid
            $self AvatarSent $to $avatar
            return
        }
        if {$gid ne "" || [dict get $job kind] eq "member"} {
            set gossip {}
            foreach a $to {
                set k [::tacky::xmpp::chatmail::autocrypt key [$self Peer $a]]
                if {$k eq ""} continue
                lappend gossip [::tacky::xmpp::chatmail::autocrypt header $a [dict get $k key] nopreference]
            }
            dict set opts gossip $gossip
        }
        set c [::tacky::xmpp::chatmail compose $opts]
        if {[catch {::tacky::crypto::openpgp encrypt [dict get $c message] -to [list {*}$keys $own] \
                -sign [$client ox secret]} ct]} {
            $self FailJob $job "not encrypted: $ct"
            return
        }
        set hdrs {}
        if {$reply ne ""} { lappend hdrs [list In-Reply-To "<$reply>"] [list References "<$reply>"] }
        $self AvatarSent [lmap a $to { if {$a in $keyless} continue; set a }] $avatar
        if {[string length $ct] > $::tacky::xmpp::client::chatmail::INLINE_MAX} {
            $self UploadMail $chat $job $to $hdrs $ct
            return
        }
        $self WriteMail $chat [lindex [$self Addressing $chat] 0] $msgid $to $hdrs $ct "" "" "" "" "" \
            [dict getdef $job xid ""]
    }

    # Our own avatar: {hash bytes} now, {"" ""} for none.
    method OwnAvatar {} {
        set me [$self Me]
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
        if {![llength $avatar]} return
        foreach a $to { $self Put avatar/$a [lindex $avatar 0] }
    }

    method OwnName {} {
        set n ""
        catch {set n [$client nick get]}
        return $n
    }

    method FailJob {job why} {
        jlog inform "chatmail: a mail to [dict get $job chat] was not sent: $why"
        if {[dict get $job kind] in {message}} {
            catch {$client message MarkOutgoingFailed [dict get $job chat] [dict get $job msgid] openpgp 0 $why}
        }
    }

    method SetCleartext {chat msgid} {
        set row [$client message messagestore rowByOwnId $chat $msgid]
        if {$row eq ""} return
        $client message messagestore setEncryption $chat [dict get $row timestamp] ""
        $client emit message <Status> -jid $chat -timestamp [dict get $row timestamp] \
            -server_status pending -fail_reason "" -encryption ""
    }

    # The files of a cleartext mail up one by one (DONE the shares so far,
    # {name mime size url} each), then ClearWrite.
    method ClearFiles {chat job to hdrs files done} {
        if {![llength $files]} {
            $self ClearWrite $chat $job $to $hdrs $done
            return
        }
        set f [lindex $files 0]
        set rest [lrange $files 1 end]
        set tmp [file join [$client cget -cache-dir] attachments chatmail-out \
            "[clock microseconds]-[llength $done]" [file tail [dict get $f name]]]
        file mkdir [file dirname $tmp]
        set fh [open $tmp wb]
        try { puts -nonewline $fh [dict get $f data] } finally { close $fh }
        $client file upload -id "[dict get $job msgid]-[llength $done]" -path $tmp -name [dict get $f name] -encrypt 0 \
            -command [mymethod OnClearFileUp $chat $job $to $hdrs $rest $done $f $tmp] \
            -onerror [mymethod OnUploadFailed $job $tmp]
    }
    method OnClearFileUp {chat job to hdrs rest done f tmp url} {
        catch {file delete -- $tmp}
        if {$url eq ""} { $self FailJob $job "upload failed"; return }
        lappend done [dict create name [dict get $f name] mime [dict get $f mime] \
            size [string length [dict get $f data]] url $url]
        $self ClearFiles $chat $job $to $hdrs $rest $done
    }
    method ClearWrite {chat job to hdrs shares} {
        set NS $::tacky::xmpp::client::chatmail::NS
        set msgid [dict get $job msgid]
        set text [dict getdef $job text ""]
        set body [expr {$text ne "" ? $text : [dict get [lindex $shares 0] url]}]
        set name [$self OwnName]
        # The companion's mail of an OX message goes under that message's id.
        set xid [dict getdef $job xid $msgid]
        set stanza [j message -to [Bare $chat] -type [lindex [$self Addressing $chat] 0] -id $xid {
            j mail -ns $NS -id $msgid {
                foreach a $to { j to -body $a }
                if {$name ne ""} { j from -name $name }
                foreach h $hdrs { j header -name [lindex $h 0] -body [lindex $h 1] }
            }
            j body -body $body
            foreach sh $shares {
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
            j origin-id -ns urn:xmpp:sid:0 -id $xid
            j request -ns urn:xmpp:receipts
            j store -ns urn:xmpp:hints
        }]
        catch {$client message MarkWired $msgid}
        if {[catch {$client write $stanza} err]} {
            jlog warn "chatmail: a mail was not written: $err"
            return
        }
        $self SetCleartext $chat $msgid
    }

    method UploadMail {chat job to hdrs ct} {
        set tmp [file join [$client cget -cache-dir] attachments chatmail-out "[dict get $job msgid].pgp"]
        file mkdir [file dirname $tmp]
        set fh [open $tmp wb]
        try { puts -nonewline $fh $ct } finally { close $fh }
        $client file upload -id [dict get $job msgid] -path $tmp -encrypt 0 \
            -command [mymethod OnUploaded $chat $job $to $hdrs $tmp [string length $ct]] \
            -onerror [mymethod OnUploadFailed $job $tmp]
    }
    method OnUploaded {chat job to hdrs tmp size url} {
        catch {file delete -- $tmp}
        if {$url eq ""} { $self FailJob $job "upload failed"; return }
        $self WriteMail $chat [lindex [$self Addressing $chat] 0] [dict get $job msgid] $to $hdrs "" "" "" "" \
            $url $size [dict getdef $job xid ""]
    }
    method OnUploadFailed {job tmp why} {
        catch {file delete -- $tmp}
        $self FailJob $job "upload: $why"
    }

    # The <message/> of one mail: CT (ciphertext bytes, inline) or URL, or
    # MIME (a cleartext entity) with BODY for other clients. XID the stanza
    # id and <origin-id/> when not the Message-ID (the companion's mail of
    # an OX message, under that message's id).
    method WriteMail {to mtype msgid rcpts hdrs ct mime body name {url ""} {size ""} {xid ""}} {
        set NS $::tacky::xmpp::client::chatmail::NS
        if {$xid eq ""} { set xid $msgid }
        set stanza [j message -to [Bare $to] -type $mtype -id $xid {
            j mail -ns $NS -id $msgid {
                foreach a $rcpts { j to -body $a }
                if {$mime ne "" && $name ne ""} { j from -name $name }
                foreach h $hdrs { j header -name [lindex $h 0] -body [lindex $h 1] }
                if {$url ne ""} {
                    j encrypted -url $url -size $size
                } elseif {$ct ne ""} {
                    j encrypted -body [binary encode base64 $ct]
                } else {
                    j mime -body [binary encode base64 $mime]
                }
            }
            if {$mime eq ""} {
                j encryption -ns $::tacky::xmpp::client::chatmail::NS_EME \
                    -namespace $::tacky::xmpp::client::chatmail::NS_OX -name OpenPGP
            } elseif {$body ne ""} {
                j body -body $body
            }
            j origin-id -ns urn:xmpp:sid:0 -id $xid
            j request -ns urn:xmpp:receipts
            j store -ns urn:xmpp:hints
        }]
        catch {$client message MarkWired $msgid}
        if {[catch {$client write $stanza} err]} {
            jlog warn "chatmail: a mail was not written: $err"
            return
        }
        set row [$client message messagestore rowByOwnId [Bare $to] $msgid]
        if {$row eq ""} { set row [$client message messagestore rowByOwnId [Bare $to]?join $msgid] }
        if {$row ne ""} {
            catch {$client message messagestore setRawXml [dict get $row chat_jid] $msgid [::tacky::core::xml::write $stanza]}
        }
    }

    # ================================================================ companion

    # The installation setting chatmail_companion (default off): this
    # device translates between chatmail and the user's OpenPGP clients
    # (mail-0.md "Companion"). The forms it relays mail in: ox (XEP-0374,
    # what any true value means), legacy (XEP-0027) or both; "" when off.
    method CompanionMode {} {
        set v ""
        catch {set v [string tolower [string trim [tacky_setting_get $client chatmail_companion 0]]]}
        if {!$Crypto || ![$self Enabled] || $v eq "" || ([string is boolean -strict $v] && ![string is true -strict $v])} {
            return ""
        }
        if {$v in {legacy both ox}} { return $v }
        return ox
    }
    method Companion {} { expr {[$self CompanionMode] ne ""} }

    # Since when the companion relays archived mail (seconds): none from
    # before it was on, so a fresh companion does not replay the history.
    # Turned on, every contact key known goes to the gateway (ContactKey).
    method CompanionSince {} {
        if {![$self Companion]} {
            if {[$self Get companion/since] ne ""} { $self Del companion/since }
            foreach k [$self Keys ckey/*] { $self Del $k }
            return
        }
        if {[$self Get companion/since] eq ""} { $self Put companion/since [clock seconds] }
        $self KeySweep
    }
    # Every contact key known, to the gateway (once a gateway is known).
    method KeySweep {} {
        if {![$self Companion]} return
        foreach k [$self Keys peer/*] {
            set addr [string range $k 5 end]
            $self ContactKey $addr [$self Peer $addr]
        }
    }

    # The companion's <contactkey/> hint: the key we encrypt to for ADDR
    # (state ST), handed to the gateway to serve at the contact's JID as
    # XEP-0373 nodes, so that an OX client can write to the contact; once
    # per key (ckey/<addr> the fingerprint last handed over).
    method ContactKey {addr st} {
        if {!$Live || ![$self Companion]} return
        set dom [string tolower [lindex [split $addr @] end]]
        if {$dom eq [string tolower [jid domain [$self Me]]]} return
        set k [::tacky::xmpp::chatmail::autocrypt key $st]
        if {$k eq "" || [catch {string toupper [::tacky::crypto::openpgp fingerprint [dict get $k key]]} fpr]} return
        if {[$self Get ckey/$addr] eq $fpr} return
        set to [$self ContactJid $addr]
        if {$to eq ""} return
        $self Put ckey/$addr $fpr
        $self Hint $to [j contactkey -ns $::tacky::xmpp::client::chatmail::NS -addr $addr -fpr $fpr \
            -body [binary encode base64 [dict get $k key]]]
    }

    # A list row of at most RELAYED_MAX ids: 1 when ID was in it already.
    method Seen {key id} {
        set l [$self Get $key]
        if {$id in $l} { return 1 }
        $self Put $key [lrange [list {*}$l $id] end-[expr {$::tacky::xmpp::client::chatmail::RELAYED_MAX - 1}] end]
        return 0
    }

    proc OxEl {stanza} {
        lindex [xsearch $stanza openpgp -ns $::tacky::xmpp::client::chatmail::NS_OX] 0
    }
    # XEP-0027's <x xmlns='jabber:x:encrypted'/>.
    proc LegacyEl {stanza} {
        lindex [xsearch $stanza x -ns $::tacky::xmpp::client::chatmail::NS_LEGACY] 0
    }
    proc PgpEl {stanza} { expr {[OxEl $stanza] ne "" || [LegacyEl $stanza] ne ""} }

    # An OpenPGP message with no <mail/> from or to a gateway (live), either
    # form: the gateway's relay of a mail we have as the mail (dropped), or
    # an OpenPGP client of ours writing to a contact, whose carbon the
    # companion mails.
    method OnOx {stanza} {
        if {![PgpEl $stanza] || !$Crypto || ![$self Enabled] || ![$self FromGateway $stanza]} { return 0 }
        if {[xsearch $stanza -get @type] eq "groupchat"} { return 0 }
        if {[$self OwnStanza $stanza] && [$self Companion]
                && ![catch {$client IsCarbon} k] && $k eq "sent"} {
            $self CompanionOut $stanza
        }
        return 1
    }

    # A decrypted 1:1 mail R from SENDER (its stanza STANZA, CTX Open's):
    # the companion's relay, once per Message-ID, live or from the archive
    # since the companion was on. Text and files only (neither form has
    # reactions, receipts or retractions we would map).
    method MaybeRelay {stanza ctx sender r} {
        set mode [$self CompanionMode]
        if {$mode eq "" || [xsearch $stanza -get @type] eq "groupchat"} return
        if {[dict getdef [dict get $r group] id ""] ne "" || [llength [dict get $r mdn_for]]
                || [dict get $r is_reaction] || [llength [dict get $r delete_of]] || [dict get $r edit_of] ne ""} return
        if {[lindex $ctx 0] eq "archive"} {
            set since [$self Get companion/since]
            set ts [lindex $ctx 1]
            if {$since eq "" || ![string is entier -strict $ts] || $ts / 1000000 < $since} return
        }
        set msgid [dict get $r msgid]
        if {$msgid eq "" || [dict get $r text] eq "" && ![llength [dict get $r files]]} return
        if {[$self Seen relayed $msgid]} return
        set to [Bare [xsearch $stanza -get @from]]
        foreach form [expr {$mode eq "both" ? {ox legacy} : [list $mode]}] {
            $self RelayFiles $form $to $sender $msgid [dict get $r text] [dict get $r files] {}
        }
    }

    # The files of a relay up one by one, then Relay: for XEP-0374 by
    # XEP-0454 (aesgcm://, which the OX clients read), for XEP-0027 as an
    # OpenPGP message to our own key named <file>.pgp (Dino's form for
    # files in a legacy OpenPGP chat).
    method RelayFiles {form to sender msgid text files urls} {
        if {![llength $files]} {
            $self Relay $form $to $sender $msgid $text $urls
            return
        }
        set f [lindex $files 0]
        set rest [lrange $files 1 end]
        set name [file tail [dict get $f name]]
        set data [dict get $f data]
        set enc 1
        if {$form eq "legacy"} {
            set enc 0
            append name .pgp
            if {[catch {::tacky::crypto::openpgp encrypt $data -to [list [$client ox public]] \
                    -sign [$client ox secret] -format v1} data]} {
                $self OnRelayFileFailed $form $to $sender $msgid $text $rest $urls "" $data
                return
            }
        }
        set tmp [file join [$client cget -cache-dir] attachments chatmail-relay \
            "[clock microseconds]-[llength $urls]" $name]
        if {[catch {
            file mkdir [file dirname $tmp]
            set fh [open $tmp wb]
            try { puts -nonewline $fh $data } finally { close $fh }
            $client file upload -id "relay-$form-$msgid-[llength $urls]" -path $tmp -name $name -encrypt $enc \
                -command [mymethod OnRelayFileUp $form $to $sender $msgid $text $rest $urls $tmp] \
                -onerror [mymethod OnRelayFileFailed $form $to $sender $msgid $text $rest $urls $tmp]
        } err]} {
            $self OnRelayFileFailed $form $to $sender $msgid $text $rest $urls $tmp $err
        }
    }
    method OnRelayFileUp {form to sender msgid text rest urls tmp url} {
        catch {file delete -- $tmp}
        if {$url ne ""} { lappend urls $url }
        $self RelayFiles $form $to $sender $msgid $text $rest $urls
    }
    method OnRelayFileFailed {form to sender msgid text rest urls tmp why} {
        if {$tmp ne ""} { catch {file delete -- $tmp} }
        jlog inform "chatmail: a file of a relayed mail was not uploaded: $why"
        $self RelayFiles $form $to $sender $msgid $text $rest $urls
    }

    # The relay hints: the text under ox-<Message-ID> (pgp-<Message-ID>
    # for XEP-0027), each file under that id when there is no text, else
    # under ox-<Message-ID>.<n>. Not the Message-ID itself: the gateway's
    # stanza of the mail has it as its id and origin-id, and a client that
    # drops a second message under an id it has would keep the notice and
    # lose the text. XEP-0374 files go as Dino's and Gajim's do (the url as
    # the body and a jabber:x:oob); XEP-0027 has only the body, the url.
    method Relay {form to sender msgid text urls} {
        set NS $::tacky::xmpp::client::chatmail::NS
        set base [expr {$form eq "legacy" ? "pgp-$msgid" : "ox-$msgid"}]
        set out {}
        if {$text ne ""} { lappend out [list $base $text ""] }
        set i 0
        foreach u $urls {
            lappend out [list [expr {[llength $out] ? "$base.[incr i]" : $base}] $u $u]
        }
        foreach o $out {
            lassign $o id body url
            if {$form eq "legacy"} {
                set el [$self LegacyEncrypt $body]
            } else {
                set payload [list [j body -body $body]]
                if {$url ne ""} { lappend payload [j x -ns jabber:x:oob { j url -body $url }] }
                if {[catch {$client ox signcrypt [list [$self Me]] $payload} el]} { set el "" }
            }
            if {$el eq ""} {
                jlog warn "chatmail: a relay was not encrypted"
                return
            }
            $self Hint $to [j relay -ns $NS -from $sender -id $id { j #as-is $el }]
        }
    }

    # XEP-0027: TEXT encrypted to our own key and signed (SEIPDv1, -format
    # v1: GnuPG's clients read no SEIPDv2), ASCII armor
    # without its header and footer lines, in <x xmlns='jabber:x:encrypted'/>.
    method LegacyEncrypt {text} {
        if {[catch {::tacky::crypto::openpgp armor [::tacky::crypto::openpgp encrypt \
                [encoding convertto utf-8 $text] -to [list [$client ox public]] -sign [$client ox secret] -format v1]} a]} {
            return ""
        }
        j x -ns $::tacky::xmpp::client::chatmail::NS_LEGACY -body [LegacyBody $a]
    }
    proc LegacyBody {armor} {
        set lines [split [string trim $armor] \n]
        set lines [lrange $lines 1 end-1]
        # The armor headers end at the first empty line.
        set i [lsearch -exact $lines ""]
        if {$i >= 0} { set lines [lrange $lines [expr {$i + 1}] end] }
        join $lines \n
    }
    # The bytes of an <x xmlns='jabber:x:encrypted'/> as armor again.
    proc LegacyArmor {body} {
        return "-----BEGIN PGP MESSAGE-----\n\n[string trim $body]\n-----END PGP MESSAGE-----\n"
    }

    # The carbon of an OpenPGP message our other device sent to a contact:
    # mailed as any of ours, under the message's stanza id and with it as
    # <origin-id/> (the gateway holds the message until it comes; <mail
    # id/> stays a Message-ID of ours), its files fetched and attached.
    # XEP-0374: signed by our key and naming the contact in <to/>. XEP-0027
    # signs nothing a client must check (Dino does not), so its carbon is
    # taken as the server hands it: our own sent copy, to our own key.
    method CompanionOut {stanza} {
        set xid [xsearch $stanza -get @id]
        if {$xid eq ""} { set xid [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id] }
        set chat [Bare [xsearch $stanza -get @to]]
        set addr [$self AddrOf $chat]
        if {$xid eq "" || $addr eq ""} return
        set text ""
        set urls {}
        if {[OxEl $stanza] ne ""} {
            if {[catch {$client ox opencrypt [OxEl $stanza]} r]} {
                jlog inform "chatmail: an OX message of ours does not open: [lindex $::errorCode 1]"
                return
            }
            if {[dict get $r signer] ne [$client ox fingerprint] || $chat ni [dict get $r to]} {
                jlog warn "chatmail: an OX message of ours not signed by our key, or for another, not mailed"
                return
            }
            foreach n [dict get $r payload] {
                if {[dict get $n tag] eq "body" && [dict getdef $n ns ""] eq ""} { set text [dict get $n body] }
                if {[dict get $n tag] eq "x" && [dict getdef $n ns ""] eq "jabber:x:oob"} {
                    set u [xsearch $n url -get body]
                    if {$u ne ""} { lappend urls $u }
                }
            }
            if {$text in $urls} { set text "" }
        } else {
            if {[catch {::tacky::crypto::openpgp dearmor [LegacyArmor [dict get [LegacyEl $stanza] body]]} ct]
                    || [catch {::tacky::crypto::openpgp decrypt $ct \
                    -key [$client ox secret] -max $::tacky::xmpp::client::ox::SIGNCRYPT_MAX} d]
                    || [catch {encoding convertfrom -profile strict utf-8 [dict get $d plain]} text]} {
                jlog inform "chatmail: an XEP-0027 message of ours does not open"
                return
            }
            # Dino's file in a legacy chat: the url of an OpenPGP message.
            set t [string trim $text]
            if {[regexp -nocase {^https://\S+\.pgp$} $t]} {
                set urls [list $t]
                set text ""
            }
        }
        if {$text eq "" && ![llength $urls]} return
        if {[$self Seen oxout $xid]} return
        set job [dict create kind message chat $chat msgid [$self NewMsgid $chat] xid $xid text $text \
            reply "" quote "" location "" files {}]
        $self OxFiles $job $urls
    }

    method OxFiles {job urls} {
        if {![llength $urls]} {
            $self Deliver $job
            return
        }
        set u [lindex $urls 0]
        if {![regexp -nocase {^(https|aesgcm)://} $u]} {
            # Not a file we fetch: the link as text.
            dict set job text [string trim "[dict get $job text]\n$u"]
            $self OxFiles $job [lrange $urls 1 end]
            return
        }
        if {[catch {$client file download -url $u -command [mymethod OnOxFile $job $urls] \
                -onerror [mymethod OnOxFileFailed $job $urls]} err]} {
            $self OnOxFileFailed $job $urls $err
        }
    }
    # PATH is "" for a file kept encrypted at rest: its bytes are read
    # through the file module either way. A <name>.pgp of https is an
    # OpenPGP message to our key (XEP-0027's files): opened here.
    method OnOxFile {job urls path} {
        set u [lindex $urls 0]
        if {[catch {$client file read -url $u} data] || $data eq ""} {
            $self OnOxFileFailed $job $urls "not on disk"
            return
        }
        set name [file tail [lindex [split [lindex [split $u #] 0] ?] 0]]
        if {[regexp -nocase {^https://} $u] && [string match -nocase *.pgp $name]} {
            if {[catch {::tacky::crypto::openpgp decrypt $data -key [$client ox secret]} d]} {
                $self OnOxFileFailed $job $urls "the file does not open"
                return
            }
            set data [dict get $d plain]
            set name [string range $name 0 end-4]
        }
        if {$name eq ""} { set name file }
        dict lappend job files [dict create name $name mime [attachment_mime $name] data $data]
        $self OxFiles $job [lrange $urls 1 end]
    }
    # A file that could not be had: nothing is mailed (the gateway answers
    # the client's message with its error when the hold runs out).
    method OnOxFileFailed {job urls why} {
        jlog inform "chatmail: a file of an OpenPGP message was not fetched, the message not mailed: $why"
    }

    # ================================================================ groups (ours)

    tackymethod create_group {args} {
        $self NotBuilt create_group
        set name [string trim [dict get $args -name]]
        if {$name eq ""} { error "chatmail create_group: a group needs a name" }
        set domain ""
        foreach d [$self Gateways] { set domain $d; break }
        if {$domain eq ""} {
            return -code error -errorcode {CHATMAIL NO_GATEWAY} "no Delta Chat gateway on this server"
        }
        set members {}
        foreach m [dict getdef $args -members {}] {
            set a [$self AddrOf $m]
            if {$a eq "" && [string first @ $m] > 0 && ![catch {jid norm [jid bare $m]} b]} { set a $b }
            if {$a ne ""} { lappend members $a }
        }
        set gid [::tacky::xmpp::chatmail::groups newId]
        set me [$self Me]
        $self PutGroup $gid [dict create name $name members [lsort -unique [list $me {*}$members]]]
        set room $gid@$domain
        $self Hint $room [j name -ns $::tacky::xmpp::client::chatmail::NS -body $name]
        $self Hint $room [j members -ns $::tacky::xmpp::client::chatmail::NS {
            foreach m $members { j member -addr $m }
        }]
        catch {$client muc join -room $room}
        foreach m $members { $self AddMemberMail $gid $m 0 }
        return $room
    }

    # The member-added mail for ADDR to the whole group (SecureJoin's
    # vg-member-added when SJ).
    method AddMemberMail {gid addr sj} {
        set g [$self Group $gid]
        set members [lsort -unique [list {*}[dict getdef $g members {}] $addr]]
        dict set g members $members
        $self PutGroup $gid $g
        set domain ""
        foreach d [$self Gateways] { set domain $d; break }
        if {$domain eq ""} return
        set job [dict create kind member chat $gid@$domain msgid [::tacky::xmpp::chatmail::groups msgid \
            [jid domain [$self Me]] $gid] text "Member $addr added." member_added $addr]
        if {$sj} {
            # SecureJoin's vg-member-added rides on the member-added mail
            # itself (older chatmail cores look for the step's header).
            dict set job securejoin [list Secure-Join vg-member-added]
        }
        $self Deliver $job
    }

    tackymethod add_member {args} {
        $self NotBuilt add_member
        set gid [$self GidOf [dict get $args -room]]
        if {$gid eq ""} { error "chatmail add_member: no Delta Chat group" }
        set gid [$self GroupId $gid]
        set a [$self AddrOf [dict get $args -jid]]
        if {$a eq ""} { set a [jid norm [jid bare [dict get $args -jid]]] }
        $self AddMemberMail $gid $a 0
        return
    }

    tackymethod remove_member {args} {
        $self NotBuilt remove_member
        set gid [$self GidOf [dict get $args -room]]
        if {$gid eq ""} { error "chatmail remove_member: no Delta Chat group" }
        set gid [$self GroupId $gid]
        set a [$self AddrOf [dict get $args -jid]]
        if {$a eq ""} { set a [jid norm [jid bare [dict get $args -jid]]] }
        set room [Bare [dict get $args -room]]
        # The mail goes to everyone, the removed member included, then the
        # list shrinks.
        $self Deliver [dict create kind member chat $room msgid [::tacky::xmpp::chatmail::groups msgid \
            [jid domain [$self Me]] $gid] text "Member $a removed." member_removed $a]
        set g [$self Group $gid]
        dict set g members [lsearch -all -inline -not -exact [dict getdef $g members {}] $a]
        $self PutGroup $gid $g
        return
    }

    # The group's new name: Chat-Group-Name-Changed (the old name) to every
    # member, the room's name hinted.
    tackymethod rename_group {args} {
        $self NotBuilt rename_group
        set gid [$self GidOf [dict get $args -room]]
        if {$gid eq ""} { error "chatmail rename_group: no Delta Chat group" }
        set gid [$self GroupId $gid]
        set name [string trim [dict get $args -name]]
        if {$name eq ""} { error "chatmail rename_group: a group needs a name" }
        set g [$self Group $gid]
        set old [dict getdef $g name $gid]
        if {$old eq $name} return
        dict set g name $name
        $self PutGroup $gid $g
        set room [Bare [dict get $args -room]]
        $self Hint $room [j name -ns $::tacky::xmpp::client::chatmail::NS -body $name]
        $self Deliver [dict create kind member chat $room msgid [::tacky::xmpp::chatmail::groups msgid \
            [jid domain [$self Me]] $gid] text "Group name changed from \"$old\" to \"$name\"." \
            name_changed $old]
        return
    }

    # The group's picture (-path, an image file) or none (no -path):
    # Chat-Group-Avatar with the image attached, or Chat-Group-Avatar: 0;
    # the room's avatar hinted.
    tackymethod set_group_avatar {args} {
        $self NotBuilt set_group_avatar
        set gid [$self GidOf [dict get $args -room]]
        if {$gid eq ""} { error "chatmail set_group_avatar: no Delta Chat group" }
        set gid [$self GroupId $gid]
        set room [Bare [dict get $args -room]]
        set path [dict getdef $args -path ""]
        set msgid [::tacky::xmpp::chatmail::groups msgid [jid domain [$self Me]] $gid]
        if {$path eq ""} {
            $self Hint $room [j avatar -ns $::tacky::xmpp::client::chatmail::NS]
            $self Deliver [dict create kind member chat $room msgid $msgid \
                text "Group image deleted." group_avatar 0]
            return
        }
        if {![file isfile $path] || [file size $path] == 0} {
            error "chatmail set_group_avatar: the file is empty or not readable: [file tail $path]"
        }
        set fh [open $path rb]
        try { set data [read $fh] } finally { close $fh }
        if {[string length $data] > $::tacky::xmpp::client::chatmail::AVATAR_MAX} {
            error "chatmail set_group_avatar: the image is over $::tacky::xmpp::client::chatmail::AVATAR_MAX bytes"
        }
        set type [ImageType $data]
        set name avatar[dict get {image/png .png image/gif .gif image/webp .webp image/jpeg .jpg} $type]
        $self Hint $room [j avatar -ns $::tacky::xmpp::client::chatmail::NS -type $type \
            -sha1 [binary encode hex [::tacky::crypto::digest sha-1 $data]] -body [binary encode base64 $data]]
        $self Deliver [dict create kind member chat $room msgid $msgid text "Group image changed." \
            group_avatar $name files [list [dict create name $name mime $type data $data]]]
        return
    }

    # ================================================================ host verbs

    tackymethod status {args} {
        set gw [lindex [$self Gateways] 0]
        set ks none
        catch {set ks [dict get [$client ox status] state]}
        dict create enabled [$self Enabled] built $Crypto fpr [$client ox fingerprint] gateway $gw key_state $ks
    }

    tackymethod contact {args} {
        set addr [$self AddrOf [dict get $args -jid]]
        if {$addr eq ""} { error "chatmail contact: [dict get $args -jid] is no Delta Chat contact" }
        set st [$self Peer $addr]
        set k [::tacky::xmpp::chatmail::autocrypt key $st]
        set fpr ""
        if {$k ne "" && $Crypto} { catch {set fpr [string toupper [::tacky::crypto::openpgp fingerprint [dict get $k key]]]} }
        set out [dict create addr $addr fpr $fpr verified [expr {[dict get $st verified_key] ne ""}] \
            prefer [dict get $st prefer_encrypt] source [expr {$k eq "" ? "" : [dict get $k source]}] \
            recommendation [::tacky::xmpp::chatmail::autocrypt recommend $st]]
        # -export: the key armored, for a legacy (XEP-0027) client's keyring.
        if {[string is true -strict [dict getdef $args -export 0]]} {
            set a ""
            if {$fpr ne ""} { catch {set a [::tacky::crypto::openpgp armor [dict get $k key]]} }
            dict set out key $a
        }
        return $out
    }

    method prefs {args} {
        set cmd [dict getdef $args -command ""]
        set onerror [tacky_onerror $client chatmail prefs $cmd [dict getdef $args -onerror ""]]
        set gw [lindex [$self Gateways] 0]
        if {$gw eq ""} {
            set e "no Delta Chat gateway on this server"
            if {$onerror ne ""} { after idle [list {*}$onerror $e]; return }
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
            -command [mymethod OnPrefs $iqtype $gw $cmd $onerror]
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
                -command [mymethod OnPrefs get $gw $cmd $onerror]
            return
        }
        set p [xsearch $stanza prefs -get node]
        set out [dict create classic [xsearch $p -get @classic] strangers [expr {[xsearch $p -get @strangers] eq "true"}] \
            mdn [expr {[xsearch $p -get @mdn] eq "true"}]]
        if {$cmd ne ""} { {*}$cmd $out }
    }
}
