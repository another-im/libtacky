# tacky_ox - the account's OpenPGP key (XEP-0373 OpenPGP for XMPP, sections
# 4 and 5), one per account: made on this device at first need, its public
# half in the account's PEP for anyone to read (the Delta Chat gateway puts it
# into every mail's Autocrypt header and into SecureJoin codes,
# docs/protocol/mail-0.md), its secret half in the account's store and
# carried to the account's other devices. The cryptography is
# tacky::crypto::openpgp's (tacky-crypto over rPGP, WITH_OPENPGP); without it
# the module is inert.
#
# PEP (XEP-0373 4.1-4.3, 5):
#   urn:xmpp:openpgp:0:public-keys:<FPR>  item id the key's date (XEP-0082),
#       <pubkey xmlns='urn:xmpp:openpgp:0' date='…'><data>base64</data></pubkey>,
#       access model open
#   urn:xmpp:openpgp:0:public-keys        item id `current`,
#       <public-keys-list xmlns='urn:xmpp:openpgp:0'>
#         <pubkey-metadata v4-fingerprint='FPR' date='…'/></public-keys-list>,
#       access model open
#   urn:xmpp:openpgp:0:secret-key         item id `current`,
#       <secretkey xmlns='urn:xmpp:openpgp:0'>base64</secretkey>: the secret key
#       under the backup code (tacky::crypto::openpgp secret_encrypt),
#       access model whitelist; written only by `ox backup`.
#
# Between the account's own devices the secret key travels as every other
# secret of the account does: sealed to the user's verified devices on the
# synced list https://ns.another.im/openpgp-secret/0 (pte_seal sync, as the Matrix
# cross-signing seeds; no second mechanism). The 5 node and its backup code
# are for a device with no verified sibling online, and for interop with
# other XEP-0373 clients.
#
# Public API (wire methods; schema module `ox`):
#   status                       -> OxStatus {fpr state backup}, state
#       none (no key anywhere), ready (the key here, published),
#       unpublished (here, PEP not yet in step), elsewhere (PEP lists a key
#       this device has no secret for: `restore` or a verified device brings it)
#   ensure ?-command?            the key made and published when the account
#       has none -> its fingerprint; {OX ELSEWHERE} when PEP lists another
#       device's key, {TACKY NOT_BUILT openpgp} without OpenPGP
#   backup ?-command?            a new backup code, the secret key under it on
#       the 5 node -> {code CODE fpr FPR}; the code is shown once, never kept
#   restore -code CODE ?-command?  the 5 node read and opened with CODE, the
#       key taken -> its fingerprint; {OX BAD_CODE}, {OX NO_BACKUP}
# Events: ox <State> -fpr -state (made, published, restored, taken from a
#   sibling, PEP seen to list another key).
#
# Internal (chatmail.tcl):
#   fingerprint / public / secret   "" while there is no key here
#   ensure CMD ?ONERROR?            CMD FPR once the key is here and published
#   peer_key JID CMD                CMD {fpr F key BYTES keys {BYTES ...}}:
#                                   JID's newest key from its PEP and every
#                                   one its list announces, or CMD ""
#   Usable                          1 with OpenPGP built and a key here
#
# XEP-0374 (OpenPGP for XMPP Instant Messaging), the same key, over the
# package tacky::xmpp::chatmail::ox (chatmail/ox.tcl: the XML and the
# cryptography, no session, no store):
#   signcrypt TOS PAYLOAD ?KEYS?    the <openpgp/> element of a <signcrypt/>
#       naming the JIDs TOS, PAYLOAD its children (nodes), encrypted to KEYS
#       and our own key, signed with ours (ox::signcrypt)
#   opencrypt OPENPGP ?VERIFY? ?AT? -> {to {JID ...} time T payload {NODE ...}
#       signer FPR}: the element opened with our key, the signature checked
#       against our own key and VERIFY (ox::opencrypt: the <time/> within its
#       TIME_WINDOW of AT); an error {OX NO_KEY} with no key here, else
#       ox::opencrypt's {OX MALFORMED}, {OX DECRYPT}, {OX STALE}
#   send TO BODY ?URL? ?CMD?        an OX chat message to TO, encrypted to
#       TO's key from its PEP and ours, a file as Dino sends one: the url as
#       the body and a jabber:x:oob inside the payload (CMD ID, or CMD "")
#   OnMessage STANZA                1 when claimed (client.tcl's chain): a
#       1:1 <openpgp/> opened and handed to message as an openpgp row, the
#       signer checked against the sender's key from its PEP
#   decryptForwarded NODE ?TS?      an archived one opened (message.tcl)
# A message carrying a Delta Chat gateway's <mail/> is chatmail.tcl's (it
# comes first in the chain); an <openpgp/> without one is this module's,
# whoever sends it. Disco: urn:xmpp:openpgp:0 while OpenPGP is built. The
# payload's children are taken but for what would speak for the server or
# another encryption (ox::opencrypt's UNSAFE_NS: delay, stanza ids, carbons,
# OMEMO, mail).
#
# Storage: module_state module `ox`, key `key` -> {fpr created public secret
# published}, the keys base64, in the account's store (encrypted as the
# OMEMO identity is). Rules kept:
#   1. One key per account: a device never makes a second while PEP lists
#      one it has no secret for (ensure answers {OX ELSEWHERE}).
#   2. The secret key leaves the store only sealed (pte_seal) or under the
#      backup code; it is never logged, never in an event.
#   3. The list node and the key node are re-published at <Ready> when PEP
#      does not list ours (deleted, a fresh server).

namespace eval ::tacky::xmpp::client::ox {
    variable NS urn:xmpp:openpgp:0
    variable NODE_LIST urn:xmpp:openpgp:0:public-keys
    variable NODE_SECRET urn:xmpp:openpgp:0:secret-key
    variable NS_SYNC https://ns.another.im/openpgp-secret/0
    variable NS_PUBSUB http://jabber.org/protocol/pubsub
    variable MODULE ox
    # XEP-0373 5.4: 24 characters of this alphabet, in six groups of four.
    variable CODE_ALPHABET 123456789ABCDEFGHIJKLMNPQRSTUVWXYZ
    # A peer's key list read once per this many seconds.
    variable PEER_TTL 3600
    # A peer's keys read at most (XEP-0374: a list may announce several).
    variable PEER_KEYS_MAX 8
    variable FALLBACK_BODY "Encrypted message (OpenPGP)"
}

tacky::type tacky_ox {
    option -client -readonly yes

    variable client
    variable store
    variable accountId
    # 1 when tacky::crypto::openpgp exists.
    variable Crypto 0
    # The `key` row ({} for none).
    variable Key {}
    # 1 between <Ready> and <Disconnect>.
    variable Live 0
    # The fingerprint PEP's list names newest, "" when none or not read
    # yet; 1 once read. PepList: every entry it names, {FPR DATE} each,
    # newest first (another XEP-0373 client's key beside ours).
    variable PepFpr ""
    variable PepList {}
    variable PepRead 0
    # Callbacks waiting for the key to be published ({cmd onerror} pairs).
    variable Waiting {}
    # 1 while a publish is out.
    variable Publishing 0
    variable SecretList ""
    # bare JID -> {at SECONDS fpr F key BYTES keys {BYTES ...}}: XEP-0374
    # signers read from PEP (keys: every key the list announces);
    # bare JID -> {STANZA ...} waiting for one.
    variable PeerKeys {}
    variable PeerWait {}
    # token -> {cmd fprs left got}: a peer's key nodes being read.
    variable PeerReads {}
    variable PeerSerial 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set store [$client store]
        set accountId [$client account_id]
        catch {package require tacky::crypto}
        package require tacky::xmpp::chatmail::ox
        # tacky::crypto has the ensemble in every build; `available` says
        # whether the build carries OpenPGP (WITH_OPENPGP). The suites'
        # stand-in has no `available` and is the binding.
        set Crypto [expr {[info commands ::tacky::crypto::openpgp] ne ""
            && ([catch {::tacky::crypto::openpgp available} a] || $a == 1)}]
        $self Load
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDown]
        $client pubsub handler $::tacky::xmpp::client::ox::NODE_LIST -own-only [mymethod OnListEvent]
        # A build without OpenPGP reads no key list (WITH_OPENPGP=0).
        if {$Crypto} {
            $client caps addFeature $::tacky::xmpp::client::ox::NODE_LIST+notify
            $client caps addFeature $::tacky::xmpp::client::ox::NS
        }
        catch {
            set SecretList [$client pte_seal sync openpgp-secret \
                -node $::tacky::xmpp::client::ox::NS_SYNC \
                -what "OpenPGP key" -list "the account's OpenPGP key" \
                -signer verified -recipients verified -stamp [mymethod SecretTs] \
                -snapshot [mymethod SecretItem] -apply [mymethod ApplySecret] \
                -lazy [mymethod Usable]]
        }
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client pubsub unhandler $::tacky::xmpp::client::ox::NODE_LIST}
    }

    # ------------------------------------------------------------ the store

    method Load {} {
        set Key {}
        set t ""
        catch {set t [$store module_get_text $accountId $::tacky::xmpp::client::ox::MODULE key]}
        if {$t ne "" && ![catch {dict size $t}] && [dict exists $t fpr]} { set Key $t }
    }

    method Save {k} {
        set Key $k
        $store commit [list [::tacky::core::storage::op_module_put_text $accountId \
            $::tacky::xmpp::client::ox::MODULE key $k]]
    }

    method Usable {} { expr {$Crypto && [dict size $Key] > 0} }

    method fingerprint {} { dict getdef $Key fpr "" }
    method public {} {
        if {![dict size $Key]} { return "" }
        binary decode base64 [dict get $Key public]
    }
    method secret {} {
        if {![dict size $Key]} { return "" }
        binary decode base64 [dict get $Key secret]
    }

    proc Now {} { clock format [tacky::clock seconds] -format "%Y-%m-%dT%H:%M:%SZ" -timezone :UTC }

    proc Fail {name text} {
        return -code error -errorcode [list OX $name] $text
    }

    method State {} {
        if {[dict size $Key]} {
            return [expr {[dict getdef $Key published 0] ? "ready" : "unpublished"}]
        }
        if {$PepFpr ne ""} { return elsewhere }
        return none
    }

    method Emit {} {
        $client emit ox <State> -fpr [expr {[dict size $Key] ? [dict get $Key fpr] : $PepFpr}] \
            -state [$self State]
    }

    # ------------------------------------------------------------ the session

    method OnReady {args} {
        set Live 1
        set PepRead 0
        if {!$Crypto} return
        # An anonymous account has no OpenPGP key (since 1.3.0-rc1).
        if {![catch {$client anonymous} anon] && $anon} return
        $self ReadList [mymethod AfterList]
    }

    method OnDown {args} {
        set Live 0
        set Publishing 0
    }

    # Our own list node: CMD with the fingerprint it names ("" for none).
    method ReadList {cmd} {
        set me [jid norm [jid bare [$client cget -jid]]]
        $client iq request -type get -to $me -payload [j pubsub -ns $::tacky::xmpp::client::ox::NS_PUBSUB {
            j items -node $::tacky::xmpp::client::ox::NODE_LIST -max_items 1
        }] -command [mymethod OnList $cmd]
    }

    method OnList {cmd stanza} {
        set entries {}
        if {[xsearch $stanza -get @type] eq "result"} {
            set entries [ListEntries [xsearch $stanza pubsub items item public-keys-list -get node]]
        }
        $self TakeList $entries
        {*}$cmd $PepFpr
    }

    method TakeList {entries} {
        set PepList $entries
        set PepFpr [lindex $entries 0 0]
        set PepRead 1
    }

    # Whether PEP's list, as last read, names $fpr.
    method Listed {fpr} {
        expr {$fpr in [lmap e $PepList { lindex $e 0 }]}
    }

    # The newest v4 fingerprint of a <public-keys-list/> ("" for none).
    proc ListFpr {list} { lindex [ListEntries $list] 0 0 }

    # Every valid entry of a <public-keys-list/>, {FPR DATE} each, newest
    # first, one per fingerprint (XEP-0374: clients MUST expect several).
    proc ListEntries {list} {
        if {$list eq ""} { return {} }
        set seen {}
        set out {}
        foreach m [xsearch $list pubkey-metadata -gather node] {
            set f [string toupper [xsearch $m -get @v4-fingerprint]]
            if {![regexp {^[0-9A-F]{40}$} $f] || [dict exists $seen $f]} continue
            dict set seen $f 1
            lappend out [list $f [xsearch $m -get @date]]
        }
        lsort -decreasing -index 1 $out
    }

    method OnListEvent {stanza} {
        set list [xsearch $stanza event items item public-keys-list -get node]
        if {$list eq ""} return
        $self TakeList [ListEntries $list]
        if {[dict size $Key] && ![$self Listed [dict get $Key fpr]] && [dict getdef $Key published 0]} {
            # Our key off the list (another client replaced it): ours goes
            # back on, beside the keys the list names, unless it was another
            # of ours that published another key, which rule 1 keeps from
            # happening. A list that names ours beside another client's
            # newer one is left as it is.
            dict set Key published 0
            $self Save $Key
            $self Publish
        }
        $self Emit
    }

    method AfterList {fpr} {
        if {![dict size $Key] && [llength $Waiting]} {
            $self MakeOrRefuse $fpr
            return
        }
        if {[dict size $Key]} {
            if {![$self Listed [dict get $Key fpr]] || ![dict getdef $Key published 0]} {
                $self Publish
            } else {
                $self Done
            }
        }
        $self Emit
    }

    # ------------------------------------------------------------ ensure

    # Internal: `ensure CMD ?ONERROR?`, CMD FPR once the key exists and is
    # published, ONERROR TEXT on a refusal. The host's `ox ensure -acc A
    # ?-command C? ?-onerror E?` is the same with its options.
    method ensure {args} {
        if {[string index [lindex $args 0] 0] eq "-"} {
            $self NotBuilt ensure
            set cmd [dict getdef $args -command ""]
            set onerror [tacky_onerror $client ox ensure $cmd [dict getdef $args -onerror ""]]
            if {$cmd eq ""} { set cmd [list apply {{f} {}}] }
            # The host hears at once while offline; a module's call waits
            # for the next session (AfterList).
            if {!$Live && !([dict size $Key] && [dict getdef $Key published 0])} {
                $self Refused $onerror "not connected"
                return
            }
        } else {
            lassign $args cmd onerror
        }
        if {!$Crypto} {
            $self Refused $onerror "OpenPGP is not in this build"
            return
        }
        if {[dict size $Key] && [dict getdef $Key published 0]} {
            tacky::clock after idle [list {*}$cmd [dict get $Key fpr]]
            return
        }
        lappend Waiting [list $cmd $onerror]
        if {[dict size $Key]} {
            if {$Live} { $self Publish }
            return
        }
        if {!$Live} return
        if {!$PepRead} {
            $self ReadList [mymethod MakeOrRefuse]
        } else {
            $self MakeOrRefuse $PepFpr
        }
    }

    # A host's verb in a build without OpenPGP: errorcode {TACKY NOT_BUILT
    # openpgp}, as every protocol left out answers.
    method NotBuilt {verb} {
        if {!$Crypto} { ::tacky::core::build::refuse "ox $verb" openpgp }
    }

    method Refused {onerror text} {
        if {$onerror ne ""} { tacky::clock after idle [list {*}$onerror $text] } else { jlog inform "ox: $text" }
    }

    method MakeOrRefuse {fpr} {
        if {[dict size $Key]} { $self Publish; return }
        if {$fpr ne ""} {
            set w $Waiting
            set Waiting {}
            foreach p $w {
                $self Refused [lindex $p 1] "the account's OpenPGP key $fpr is on another device: restore it with the backup code, or verify that device"
            }
            $self Emit
            return
        }
        $self Make
    }

    method Make {} {
        set me [jid norm [jid bare [$client cget -jid]]]
        set name [jid username $me]
        catch {
            set n [$client nick get]
            if {$n ne ""} { set name $n }
        }
        if {[catch {::tacky::crypto::openpgp keygen $name $me} k]} {
            set w $Waiting
            set Waiting {}
            foreach p $w { $self Refused [lindex $p 1] "no OpenPGP key made: $k" }
            return
        }
        $self Save [dict create fpr [string toupper [dict get $k fpr]] created [Now] \
            public [binary encode base64 [dict get $k public]] \
            secret [binary encode base64 [dict get $k secret]] published 0 \
            stamp [tacky::clock microseconds]]
        jlog inform "ox: made the account's OpenPGP key [dict get $Key fpr]"
        catch {$client pte_seal publish openpgp-secret}
        $self Publish
    }

    tackymethod status {args} {
        dict create fpr [expr {[dict size $Key] ? [dict get $Key fpr] : $PepFpr}] state [$self State] \
            backup [dict getdef $Key backup 0] built $Crypto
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
            {pubsub#access_model open} [mymethod OnKeyPublished $fpr $date]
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

    method PublishList {fpr date args} {
        set entries [list [list $fpr $date]]
        foreach e $PepList {
            if {[lindex $e 0] ne $fpr} { lappend entries $e }
        }
        set item [j item -id current {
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
        }]
        set PepList [lsort -decreasing -index 1 $entries]
        $client pubsub publishItem $::tacky::xmpp::client::ox::NODE_LIST $item \
            {pubsub#access_model open} [mymethod OnListPublished $fpr]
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
        set PepFpr [lindex $PepList 0 0]
        set PepRead 1
        $self Emit
        # chatmail.tcl tells its gateways (<key/>).
        $client bus publish ox:<Published> -fpr $fpr
        $self Done
    }

    method Done {} {
        set w $Waiting
        set Waiting {}
        foreach p $w { tacky::clock after idle [list {*}[lindex $p 0] [dict get $Key fpr]] }
    }

    method FailWaiting {text} {
        set w $Waiting
        set Waiting {}
        foreach p $w { $self Refused [lindex $p 1] $text }
    }

    # ------------------------------------------------------------ the sibling sync

    method SecretTs {} { dict getdef $Key stamp 0 }

    method SecretItem {} {
        if {![dict size $Key]} { return [list 0 ""] }
        list [dict getdef $Key stamp 0] [::tacky::core::xml::write \
            [j secret -ns $::tacky::xmpp::client::ox::NS_SYNC -fpr [dict get $Key fpr] \
                -created [dict get $Key created] {
                j public -body [dict get $Key public]
                j secretkey -body [dict get $Key secret]
            }]]
    }

    # A sibling's sealed key: taken when this device has none (or the same
    # one), its fingerprint checked against the key itself.
    method ApplySecret {ts xml from} {
        set n [::tacky::core::xml::parse $xml]
        if {[dict get $n tag] ne "secret" || [dict getdef $n ns ""] ne $::tacky::xmpp::client::ox::NS_SYNC} {
            error "no OpenPGP key"
        }
        set fpr [string toupper [xsearch $n -get @fpr]]
        set pub [xsearch $n public -get body]
        set sec [xsearch $n secretkey -get body]
        if {[dict size $Key] && [dict get $Key fpr] eq $fpr} { return 0 }
        if {[dict size $Key]} {
            jlog warn "ox: a sibling's OpenPGP key $fpr ignored: this device has [dict get $Key fpr]"
            return 0
        }
        if {[catch {::tacky::crypto::openpgp fingerprint [binary decode base64 $pub]} f] || [string toupper $f] ne $fpr
                || [catch {::tacky::crypto::openpgp fingerprint [binary decode base64 $sec]} fs]
                || [string toupper $fs] ne $fpr} {
            error "a key that is not its fingerprint's"
        }
        $self Save [dict create fpr $fpr created [xsearch $n -get @created] public $pub secret $sec \
            published [$self Listed $fpr] stamp $ts]
        jlog inform "ox: took the account's OpenPGP key $fpr from a verified device"
        $self Emit
        if {![dict get $Key published]} { $self Publish } else { $client bus publish ox:<Published> -fpr $fpr }
        return 0
    }

    # ------------------------------------------------------------ the 5 backup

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
        $self NotBuilt backup
        set cmd [dict getdef $args -command ""]
        set onerror [tacky_onerror $client ox backup $cmd [dict getdef $args -onerror ""]]
        if {![$self Usable]} {
            set e "there is no OpenPGP key on this device"
            if {$onerror ne ""} { tacky::clock after idle [list {*}$onerror $e]; return }
            Fail NO_KEY $e
        }
        set code [Code]
        if {[catch {::tacky::crypto::openpgp secret_encrypt [$self secret] $code} blob]} {
            if {$onerror ne ""} { tacky::clock after idle [list {*}$onerror $blob]; return }
            error $blob
        }
        set item [j item -id current {
            j secretkey -ns $::tacky::xmpp::client::ox::NS -body [binary encode base64 $blob]
        }]
        $client pubsub publishPrivate $::tacky::xmpp::client::ox::NODE_SECRET $item \
            {pubsub#access_model whitelist} [mymethod OnBackedUp $code $cmd $onerror]
        return
    }

    method OnBackedUp {code cmd onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set e "the key backup was not stored: [stanza_error_text $stanza]"
            if {$onerror ne ""} { {*}$onerror $e } else { jlog warn "ox: $e" }
            return
        }
        dict set Key backup 1
        $self Save $Key
        if {$cmd ne ""} { {*}$cmd [dict create code $code fpr [dict get $Key fpr]] }
    }

    method restore {args} {
        $self NotBuilt restore
        set cmd [dict getdef $args -command ""]
        set onerror [tacky_onerror $client ox restore $cmd [dict getdef $args -onerror ""]]
        set code [string toupper [string map {" " "" - ""} [dict getdef $args -code ""]]]
        # The code as written, groups of four.
        set grouped [join [regexp -all -inline {.{1,4}} $code] -]
        if {!$Crypto} {
            $self Refused $onerror "OpenPGP is not in this build"
            return
        }
        set me [jid norm [jid bare [$client cget -jid]]]
        $client iq request -type get -to $me -payload [j pubsub -ns $::tacky::xmpp::client::ox::NS_PUBSUB {
            j items -node $::tacky::xmpp::client::ox::NODE_SECRET -max_items 1
        }] -command [mymethod OnBackupRead $grouped $cmd $onerror]
        return
    }

    method OnBackupRead {code cmd onerror stanza} {
        set data [xsearch $stanza pubsub items item secretkey -get body]
        if {[xsearch $stanza -get @type] ne "result" || $data eq ""} {
            $self Refused $onerror "no key backup on the server"
            return
        }
        if {[catch {binary decode base64 -strict [string map {"\n" "" " " ""} $data]} blob]
                || [catch {::tacky::crypto::openpgp secret_decrypt $blob $code} sec]} {
            $self Refused $onerror "the backup code does not open the key backup"
            return
        }
        # The public half: what PEP lists under its fingerprint.
        $self ReadList [mymethod OnRestoreList $sec $cmd $onerror]
    }

    method OnRestoreList {sec cmd onerror fpr} {
        # Rule 1: a device that holds another key keeps it; restoring a
        # backup over it would leave two histories.
        if {[dict size $Key] && [dict get $Key fpr] ne $fpr} {
            $self Refused $onerror "this device holds another OpenPGP key ([dict get $Key fpr])"
            return
        }
        if {$fpr eq ""} {
            $self Refused $onerror "the server lists no OpenPGP key for this account"
            return
        }
        set me [jid norm [jid bare [$client cget -jid]]]
        $client iq request -type get -to $me -payload [j pubsub -ns $::tacky::xmpp::client::ox::NS_PUBSUB {
            j items -node $::tacky::xmpp::client::ox::NODE_LIST:$fpr -max_items 1
        }] -command [mymethod OnRestoreKey $sec $fpr $cmd $onerror]
    }

    method OnRestoreKey {sec fpr cmd onerror stanza} {
        set d [xsearch $stanza pubsub items item pubkey data -get body]
        set date [xsearch $stanza pubsub items item pubkey -get @date]
        if {[catch {binary decode base64 -strict [string map {"\n" "" " " ""} $d]} pub]
                || [catch {::tacky::crypto::openpgp fingerprint $pub} f] || [string toupper $f] ne $fpr
                || [catch {::tacky::crypto::openpgp fingerprint $sec} fs] || [string toupper $fs] ne $fpr} {
            $self Refused $onerror "the key backup is not the key the server lists"
            return
        }
        $self Save [dict create fpr $fpr created [expr {$date eq "" ? [Now] : $date}] \
            public [binary encode base64 $pub] secret [binary encode base64 $sec] published 1 \
            backup 1 stamp [tacky::clock microseconds]]
        jlog inform "ox: restored the account's OpenPGP key $fpr from the backup"
        $self Emit
        catch {$client pte_seal publish openpgp-secret}
        $client bus publish ox:<Published> -fpr $fpr
        if {$cmd ne ""} { {*}$cmd $fpr }
    }

    # ------------------------------------------------------------ peers

    # Another user's public keys from their PEP: CMD {fpr F key BYTES keys
    # {BYTES ...}} (fpr and key the newest that reads, keys every one the
    # list announces that reads, at most PEER_KEYS_MAX), or CMD "".
    method peer_key {jid cmd} {
        set bare [jid norm [jid bare $jid]]
        $client iq request -type get -to $bare -payload [j pubsub -ns $::tacky::xmpp::client::ox::NS_PUBSUB {
            j items -node $::tacky::xmpp::client::ox::NODE_LIST -max_items 1
        }] -command [mymethod OnPeerList $bare $cmd]
    }

    method OnPeerList {bare cmd stanza} {
        set fprs [lmap e [lrange [ListEntries [xsearch $stanza pubsub items item public-keys-list -get node]] \
            0 [expr {$::tacky::xmpp::client::ox::PEER_KEYS_MAX - 1}]] { lindex $e 0 }]
        if {[xsearch $stanza -get @type] ne "result" || ![llength $fprs]} { {*}$cmd ""; return }
        set token [incr PeerSerial]
        dict set PeerReads $token [dict create cmd $cmd fprs $fprs left [llength $fprs] got {}]
        foreach fpr $fprs {
            $client iq request -type get -to $bare -payload [j pubsub -ns $::tacky::xmpp::client::ox::NS_PUBSUB {
                j items -node $::tacky::xmpp::client::ox::NODE_LIST:$fpr -max_items 1
            }] -command [mymethod OnPeerKey $token $fpr]
        }
    }

    method OnPeerKey {token fpr stanza} {
        if {![dict exists $PeerReads $token]} return
        set r [dict get $PeerReads $token]
        set d [xsearch $stanza pubsub items item pubkey data -get body]
        if {$d ne "" && ![catch {binary decode base64 -strict [string map {"\n" "" " " ""} $d]} k]
                && !($Crypto && ([catch {::tacky::crypto::openpgp fingerprint $k} f] || [string toupper $f] ne $fpr))} {
            dict set r got $fpr $k
        }
        dict incr r left -1
        if {[dict get $r left] > 0} {
            dict set PeerReads $token $r
            return
        }
        dict unset PeerReads $token
        set keys {}
        set first ""
        foreach f [dict get $r fprs] {
            if {![dict exists $r got $f]} continue
            if {$first eq ""} { set first $f }
            lappend keys [dict get $r got $f]
        }
        if {$first eq ""} { {*}[dict get $r cmd] ""; return }
        {*}[dict get $r cmd] [dict create fpr $first key [dict get $r got $first] keys $keys]
    }

    # ------------------------------------------------------------ XEP-0374
    # The cryptography and the XML are tacky::xmpp::chatmail::ox's (no
    # session, no store); these hold it to the account's key.

    method signcrypt {tos payload {keys {}}} {
        if {![$self Usable]} { Fail NO_KEY "there is no OpenPGP key on this device" }
        ::tacky::xmpp::chatmail::ox signcrypt $tos $payload [list {*}$keys [$self public]] [$self secret]
    }

    # An <openpgp/> element opened (see the header). AT the time the
    # <time/> is held to (the archive's stamp), "" for now.
    method opencrypt {el {verify {}} {at ""}} {
        if {![$self Usable]} { Fail NO_KEY "there is no OpenPGP key on this device" }
        ::tacky::xmpp::chatmail::ox opencrypt $el [$self secret] [list [$self public] {*}$verify] $at
    }

    # ---- receiving

    proc OxNode {stanza} {
        lindex [xsearch $stanza openpgp -ns $::tacky::xmpp::client::ox::NS] 0
    }

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    method OwnStanza {stanza} {
        set from [xsearch $stanza -get @from]
        expr {$from ne "" && ![catch {jid norm [jid bare $from]} f] && $f eq [$self Me]}
    }

    # A peer's cached signing key ({} when not known or stale).
    method CachedKey {bare} {
        set e [dict getdef $PeerKeys $bare ""]
        if {$e eq "" || [dict get $e at] + $::tacky::xmpp::client::ox::PEER_TTL < [tacky::clock seconds]} { return {} }
        if {[dict get $e key] eq ""} { return {} }
        dict getdef $e keys [list [dict get $e key]]
    }

    # The live chain: a 1:1 <openpgp/> (no <mail/>: chatmail.tcl's).
    method OnMessage {stanza} {
        set type [xsearch $stanza -get @type]
        if {$type in {error groupchat}} { return 0 }
        set el [OxNode $stanza]
        if {$el eq "" || [xsearch $stanza mail -ns https://ns.another.im/mail/0 -get node] ne ""} { return 0 }
        # A build or a device that cannot open it stores the notice body.
        if {![$self Usable]} { return 0 }
        set own [$self OwnStanza $stanza]
        set from [xsearch $stanza -get @from]
        if {$own || $from eq "" || [catch {jid norm [jid bare $from]} bare]} {
            $self Deliver $stanza {}
            return 1
        }
        set k [$self CachedKey $bare]
        if {[llength $k]} {
            $self Deliver $stanza $k
            return 1
        }
        # The sender's key from its PEP first; meanwhile the stanza waits.
        if {[dict exists $PeerWait $bare]} {
            dict lappend PeerWait $bare $stanza
            return 1
        }
        dict set PeerWait $bare [list $stanza]
        $self peer_key $bare [mymethod OnSignerKey $bare]
        return 1
    }

    method OnSignerKey {bare k} {
        dict set PeerKeys $bare [dict create at [tacky::clock seconds] fpr [dict getdef $k fpr ""] \
            key [dict getdef $k key ""] keys [dict getdef $k keys {}]]
        set waiting [dict getdef $PeerWait $bare {}]
        dict unset PeerWait $bare
        foreach s $waiting { $self Deliver $s [$self CachedKey $bare] }
    }

    method Deliver {stanza verify} {
        set n [$self Open $stanza $verify ""]
        if {$n ne ""} { $client message OnMessage $n }
    }

    # An archived <openpgp/> (message.tcl Open): opened with the keys known
    # now (a signer not known yet leaves the row unsigned), or the node.
    method decryptForwarded {node {ts ""}} {
        if {[xsearch $node -get @type] in {error groupchat}} { return $node }
        set el [OxNode $node]
        if {$el eq "" || [xsearch $node mail -ns https://ns.another.im/mail/0 -get node] ne "" || ![$self Usable]} {
            return $node
        }
        set verify {}
        if {![$self OwnStanza $node] && ![catch {jid norm [jid bare [xsearch $node -get @from]]} bare]} {
            set verify [$self CachedKey $bare]
            if {![llength $verify] && ![dict exists $PeerKeys $bare] && $Live} {
                # Known for the rows after this one.
                $self peer_key $bare [mymethod OnSignerKey $bare]
            }
        }
        set at [expr {[string is entier -strict $ts] && $ts > 0 ? $ts / 1000000 : ""}]
        $self Open $node $verify $at
    }

    # STANZA's <openpgp/> opened into a plaintext stanza (openpgp_decrypted,
    # sender_fp pgp:<signer>), or its notice row when it does not open.
    method Open {stanza verify at} {
        set el [OxNode $stanza]
        set own [$self OwnStanza $stanza]
        if {$at eq ""} {
            set d [xsearch $stanza delay -ns urn:xmpp:delay -get @stamp]
            if {$d ne ""} { set at [::tacky::xmpp::chatmail::ox scantime $d] }
        }
        if {[catch {$self opencrypt $el $verify $at} r]} {
            jlog inform "ox: an OpenPGP message does not open: [lindex $::errorCode 1]"
            return [$self Unreadable $stanza]
        }
        # <to/> must name the addressee: us, or for our own copy the peer.
        set want [$self Me]
        if {$own} { catch {set want [jid norm [jid bare [xsearch $stanza -get @to]]]} }
        if {$want ni [dict get $r to]} {
            jlog inform "ox: an OpenPGP message for someone else refused"
            return [$self Unreadable $stanza]
        }
        set kids {}
        foreach c [dict get $stanza children] {
            set ns [dict getdef $c ns ""]
            if {$ns in {urn:xmpp:delay urn:xmpp:sid:0 urn:xmpp:hints}} { lappend kids $c }
        }
        lappend kids {*}[dict get $r payload]
        set n [dict create tag message attrs [dict get $stanza attrs] children $kids body "" tail {} \
            ns [dict getdef $stanza ns ""]]
        dict set n openpgp_decrypted 1
        dict set n sender_fp [expr {[dict get $r signer] ne "" ? "pgp:[dict get $r signer]" : ""}]
        if {[dict exists $stanza archived]} { dict set n archived [dict get $stanza archived] }
        return $n
    }

    method Unreadable {stanza} {
        set kids {}
        foreach c [dict get $stanza children] {
            set ns [dict getdef $c ns ""]
            if {$ns in {urn:xmpp:delay urn:xmpp:sid:0 urn:xmpp:hints}} { lappend kids $c }
        }
        lappend kids [j body -body $::tacky::xmpp::client::ox::FALLBACK_BODY]
        set n [dict create tag message attrs [dict get $stanza attrs] children $kids body "" tail {} \
            ns [dict getdef $stanza ns ""]]
        dict set n unreadable unreadable:urn:xmpp:openpgp:0
        if {[dict exists $stanza archived]} { dict set n archived [dict get $stanza archived] }
        return $n
    }

    # ---- sending (an OX-only device: what Dino does)

    method send {to body {url ""} {cmd ""}} {
        set bare [jid norm [jid bare $to]]
        $self peer_key $bare [mymethod SendTo $bare $body $url $cmd]
    }

    method SendTo {bare body url cmd k} {
        if {$k eq "" || ![$self Usable]} {
            jlog inform "ox: no OpenPGP message to $bare: no key"
            if {$cmd ne ""} { {*}$cmd "" }
            return
        }
        # XEP-0374: all of the peer's keys are used.
        set el [$self signcrypt [list $bare] [::tacky::xmpp::chatmail::ox payload $body $url] \
            [dict getdef $k keys [list [dict get $k key]]]]
        set id ox-[string range [binary encode hex [::tacky::crypto::random 8]] 0 15]
        $client write [j message -type chat -to $bare -id $id {
            j #as-is $el
            j encryption -ns urn:xmpp:eme:0 -namespace $::tacky::xmpp::client::ox::NS -name OpenPGP
            j body -body $::tacky::xmpp::client::ox::FALLBACK_BODY
            j origin-id -ns urn:xmpp:sid:0 -id $id
            j store -ns urn:xmpp:hints
        }]
        if {$cmd ne ""} { {*}$cmd $id }
    }
}
