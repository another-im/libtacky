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
# synced list urn:tacky:openpgp-secret:0 (pte_seal sync, as the Matrix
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
#   peer_key JID CMD                CMD {fpr F key BYTES} of JID's newest key
#                                   from its PEP, or CMD "" (XEP-0374 later)
#   Usable                          1 with OpenPGP built and a key here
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
    variable NS_SYNC urn:tacky:openpgp-secret:0
    variable NS_PUBSUB http://jabber.org/protocol/pubsub
    variable MODULE ox
    # XEP-0373 5.4: 24 characters of this alphabet, in six groups of four.
    variable CODE_ALPHABET 123456789ABCDEFGHIJKLMNPQRSTUVWXYZ
}

snit::type tacky_ox {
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
    # The fingerprint PEP's list names, "" when none or not read yet; 1 once read.
    variable PepFpr ""
    variable PepRead 0
    # Callbacks waiting for the key to be published ({cmd onerror} pairs).
    variable Waiting {}
    # 1 while a publish is out.
    variable Publishing 0
    variable SecretList ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set store [$client store]
        set accountId [$client account_id]
        catch {package require tacky::crypto}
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
        if {$Crypto} { $client caps addFeature $::tacky::xmpp::client::ox::NODE_LIST+notify }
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

    proc Now {} { clock format [clock seconds] -format "%Y-%m-%dT%H:%M:%SZ" -timezone :UTC }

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
        set fpr ""
        if {[xsearch $stanza -get @type] eq "result"} {
            set fpr [ListFpr [xsearch $stanza pubsub items item public-keys-list -get node]]
        }
        set PepFpr $fpr
        set PepRead 1
        {*}$cmd $fpr
    }

    # The newest v4 fingerprint of a <public-keys-list/> ("" for none).
    proc ListFpr {list} {
        if {$list eq ""} { return "" }
        set best ""
        set bestDate ""
        foreach m [xsearch $list pubkey-metadata -gather node] {
            set f [string toupper [xsearch $m -get @v4-fingerprint]]
            if {![regexp {^[0-9A-F]{40}$} $f]} continue
            set d [xsearch $m -get @date]
            if {$best eq "" || [string compare $d $bestDate] > 0} {
                set best $f
                set bestDate $d
            }
        }
        return $best
    }

    method OnListEvent {stanza} {
        set list [xsearch $stanza event items item public-keys-list -get node]
        if {$list eq ""} return
        set PepFpr [ListFpr $list]
        set PepRead 1
        if {[dict size $Key] && $PepFpr ne [dict get $Key fpr] && [dict getdef $Key published 0]} {
            # Our key off the list (another client replaced it): ours goes
            # back on unless it was another of ours that published another
            # key, which rule 1 keeps from happening.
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
            if {$fpr ne [dict get $Key fpr] || ![dict getdef $Key published 0]} {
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
            after idle [list {*}$cmd [dict get $Key fpr]]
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
        if {$onerror ne ""} { after idle [list {*}$onerror $text] } else { jlog inform "ox: $text" }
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
            stamp [clock microseconds]]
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
        set item [j item -id current {
            j public-keys-list -ns $::tacky::xmpp::client::ox::NS {
                j pubkey-metadata -v4-fingerprint $fpr -date $date
            }
        }]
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
        set PepFpr $fpr
        set PepRead 1
        $self Emit
        # chatmail.tcl tells its gateways (<key/>).
        $client bus publish ox:<Published> -fpr $fpr
        $self Done
    }

    method Done {} {
        set w $Waiting
        set Waiting {}
        foreach p $w { after idle [list {*}[lindex $p 0] [dict get $Key fpr]] }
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
            published [expr {$PepFpr eq $fpr}] stamp $ts]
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
            if {$onerror ne ""} { after idle [list {*}$onerror $e]; return }
            Fail NO_KEY $e
        }
        set code [Code]
        if {[catch {::tacky::crypto::openpgp secret_encrypt [$self secret] $code} blob]} {
            if {$onerror ne ""} { after idle [list {*}$onerror $blob]; return }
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
            backup 1 stamp [clock microseconds]]
        jlog inform "ox: restored the account's OpenPGP key $fpr from the backup"
        $self Emit
        catch {$client pte_seal publish openpgp-secret}
        $client bus publish ox:<Published> -fpr $fpr
        if {$cmd ne ""} { {*}$cmd $fpr }
    }

    # ------------------------------------------------------------ peers

    # Another user's newest public key from their PEP (XEP-0374 to come):
    # CMD {fpr F key BYTES}, or CMD "".
    method peer_key {jid cmd} {
        set bare [jid norm [jid bare $jid]]
        $client iq request -type get -to $bare -payload [j pubsub -ns $::tacky::xmpp::client::ox::NS_PUBSUB {
            j items -node $::tacky::xmpp::client::ox::NODE_LIST -max_items 1
        }] -command [mymethod OnPeerList $bare $cmd]
    }

    method OnPeerList {bare cmd stanza} {
        set fpr [ListFpr [xsearch $stanza pubsub items item public-keys-list -get node]]
        if {[xsearch $stanza -get @type] ne "result" || $fpr eq ""} { {*}$cmd ""; return }
        $client iq request -type get -to $bare -payload [j pubsub -ns $::tacky::xmpp::client::ox::NS_PUBSUB {
            j items -node $::tacky::xmpp::client::ox::NODE_LIST:$fpr -max_items 1
        }] -command [mymethod OnPeerKey $fpr $cmd]
    }

    method OnPeerKey {fpr cmd stanza} {
        set d [xsearch $stanza pubsub items item pubkey data -get body]
        if {$d eq "" || [catch {binary decode base64 -strict [string map {"\n" "" " " ""} $d]} k]
                || ($Crypto && ([catch {::tacky::crypto::openpgp fingerprint $k} f] || [string toupper $f] ne $fpr))} {
            {*}$cmd ""
            return
        }
        {*}$cmd [dict create fpr $fpr key $k]
    }
}
