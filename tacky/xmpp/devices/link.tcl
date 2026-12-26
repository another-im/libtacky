# tacky_omemolink - the OMEMO verification a device link carries, one per
# account. Two devices of an account that a QR code linked (account
# link_device on the one that shows it, add_from_uri on the one that scans it)
# end up verified for each other's OMEMO identity, since the code went from
# one screen to the other camera and the server never saw it.
#
# The link (account.tcl LoginUri) carries, beside the FAST token, the showing
# device's OMEMO device id (`omemo`), its identity's fingerprint (`ofp`, as
# trust_list's) and a one-time secret of 32 random bytes (`osec`, base64url).
# A link without them verifies nothing.
#
# The showing device (`offer`): the secret is drawn and kept in the account's
# store (module omemo_link, key offer/<hex of its first 8 bytes>, {secret
# <base64> created <unix microseconds>}), so a link used after a restart still
# verifies; at most OFFERS_MAX, each for OFFER_TTL seconds.
#
# The scanning device (`expect`): the three are kept (key expect, {device D
# fingerprint F secret <base64> created <unix>}). Once OMEMO pinned a key for
# our device D (under its bundle's signature: bundles.tcl SetBundle), it is
# compared with F: the same, D is trusted as the user's own verification
# (omemo trust, which ends blind trust for our devices and syncs through
# the trust decisions list); another, nothing is verified and <LinkVerifyFailed> says
# key_mismatch. Only after a match does it publish its claim on the private
# PEP node https://ns.another.im/omemo-link/0, item id its own device id:
#
#   <claim xmlns='https://ns.another.im/omemo-link/0' device='B' fp='FB' for='D'
#          mac='M'/>
#
# M being base64 of HMAC-SHA-256(secret, "https://ns.another.im/omemo-link/0" NUL account
# NUL D NUL B NUL FB). The expectation goes once the claim is published (kept
# for the next connection when the publish fails), or after OFFER_TTL.
#
# The showing device reads the node at <Ready> and on its events. A claim
# `for` another device is not its own; one whose MAC no kept offer produces
# (compared in constant time) is ignored and logged; one that matches spends
# the offer and is retracted. Its device B is then verified when the key OMEMO
# pinned for B is FB, <LinkVerifyFailed> otherwise; a claim whose key is not
# in yet waits in memory, its bundle asked for, until our devices settle
# (omemo:<SelfReady>).
#
# Why this is a proof: the secret travelled only on the screen, so a claim
# with its MAC is the scanning device's, naming its key, and the showing
# device's key was in the code itself. The server can replay a claim (its
# offer is spent), refuse to store it (nothing is verified) or serve another
# key for either device (key_mismatch); it cannot make either device verify a
# key it chose. Whoever photographed the code also holds the account's token,
# the bigger loss.
#
# Events (on the omemo module):
#   omemo <LinkVerified>      -device D -fingerprint F -role shown|scanned
#       our device D verified through the link, on the device that showed
#       the code (D scanned it) or scanned it (D showed it); <TrustChanged>
#       and <TrustList> follow as for any verification
#   omemo <LinkVerifyFailed>  -device D -reason key_mismatch -role shown|scanned
#       the key our server serves for D is not the one the link vouched for
#
# Internal (account.tcl): `offer` -> {device D fingerprint F secret S}, or ""
# with no identity yet; `expect D F S`.

tacky::type tacky_omemolink {
    option -client -readonly yes

    typevariable NS https://ns.another.im/omemo-link/0
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable MODULE omemo_link
    typevariable OFFER_TTL 86400
    typevariable OFFERS_MAX 8
    # XEP-0223: whitelist, persistent; one item per device that claims.
    typevariable PRIVATE {
        pubsub#persist_items true pubsub#max_items 16
        pubsub#send_last_published_item never pubsub#access_model whitelist
    }

    variable client
    # Claims whose MAC held, waiting for the claiming device's key:
    # device -> {fingerprint F}.
    variable Waiting {}
    # 1 while a claim publish is in flight, so <SelfReady> does not send two.
    variable Publishing 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client pubsub handler $NS -own-only [mymethod OnEvent]
        $client caps addFeature $NS+notify
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self omemo:<SelfReady> [mymethod OnSelfReady]
    }

    destructor {
        catch {$client pubsub unhandler $NS}
        catch {$client bus unsubscribe $self}
    }

    # -- the store ----------------------------------------------------------

    method Get {key} {
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] $MODULE $key]}
        return $v
    }

    method Put {key value} {
        [$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] $MODULE $key $value]]
    }

    method Drop {key} {
        catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
            [$client account_id] $MODULE $key]]}
    }

    # The offers kept and not expired, {key K secret S created T} each,
    # oldest first; the expired ones are dropped on the way.
    method Offers {} {
        set now [tacky::clock microseconds]
        set out {}
        set rows {}
        catch {set rows [[$client store] module_prefix [$client account_id] $MODULE offer/]}
        foreach {key value} $rows {
            if {[catch {dict get $value created} created] || [catch {dict get $value secret} b64]
                    || ![string is entier -strict $created]
                    || [catch {binary decode base64 -strict $b64} secret]
                    || [string length $secret] != 32 || $now - $created > $OFFER_TTL * 1000000} {
                $self Drop $key
                continue
            }
            lappend out [dict create key $key secret $secret created $created]
        }
        lsort -integer -index 5 $out
    }

    # -- the showing device -------------------------------------------------

    # A new offer for the link link_device is about to show: {device D
    # fingerprint F secret S}, S the 32 raw bytes; "" without an identity.
    method offer {} {
        set h [$client omemo handle]
        if {$h eq ""} { return "" }
        set offers [$self Offers]
        while {[llength $offers] >= $OFFERS_MAX} {
            $self Drop [dict get [lindex $offers 0] key]
            set offers [lrange $offers 1 end]
        }
        set secret [tacky::crypto::random 32]
        set key offer/[binary encode hex [string range $secret 0 7]]
        $self Put $key [dict create secret [binary encode base64 $secret] created [tacky::clock microseconds]]
        return [dict create device [$h device_id] fingerprint [$h own_fingerprint] secret $secret]
    }

    method OnReady {args} {
        # An anonymous account links no device (since 1.3.0-rc1).
        if {![catch {$client anonymous} anon] && $anon} return
        $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
            j items -node $NS
        }] -command [mymethod OnItems]
        $self OnSelfReady
    }

    method OnItems {stanza} {
        if {[xsearch $stanza -get @type] eq "error"} return
        xsearch $stanza pubsub items item -script itemNode { $self Claim $itemNode }
    }

    method OnEvent {stanza} {
        set ev [lindex [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event] 0]
        if {$ev eq ""} return
        xsearch $ev items item -script itemNode { $self Claim $itemNode }
    }

    # The MAC a claim carries for these, raw bytes.
    proc Mac {secret account for dev fp} {
        tacky::crypto::hmac sha-256 $secret \
            [encoding convertto utf-8 [join [list $NS $account $for $dev $fp] \x00]]
    }

    # One item of the node, as the showing device reads it.
    method Claim {itemNode} {
        set h [$client omemo handle]
        if {$h eq ""} return
        set c [lindex [xsearch $itemNode claim -ns $NS] 0]
        if {$c eq ""} return
        lassign [xsearch $c -get {@device @fp @for @mac}] dev fp for mac
        if {![string is entier -strict $for] || $for != [$h device_id]} return
        set id [xsearch $itemNode -get @id]
        if {![::xmpp::client::omemo::isDeviceId $dev] || $dev == [$h device_id]
                || ![::xmpp::client::omemo::isFingerprint $fp]
                || [catch {binary decode base64 -strict $mac} mac] || [string length $mac] != 32} {
            jlog inform "omemolink: a device link claim on the server was refused: malformed"
            return
        }
        set account [$h account_jid]
        set spent ""
        foreach o [$self Offers] {
            if {[tacky::crypto::equal $mac [Mac [dict get $o secret] $account $for $dev $fp]]} {
                set spent [dict get $o key]
                break
            }
        }
        if {$spent eq ""} {
            jlog inform "omemolink: a device link claim for device $dev was ignored: no link of this device's vouches for it"
            return
        }
        # One use: the offer goes, and the claim with it.
        $self Drop $spent
        $self Retract $id
        dict set Waiting $dev [dict create fingerprint $fp]
        $self Settle
    }

    method Retract {id} {
        $client iq request -type set -payload [j pubsub -ns $NS_PUBSUB {
            j retract -node $NS { j item -id $id }
        }] -command [list apply {{stanza} {}}]
    }

    # -- both sides: compare once the key is pinned --------------------------

    method OnSelfReady {args} {
        $self Settle
    }

    # The claims and the expectation whose device's key is in: verified, or
    # refused; the rest wait.
    method Settle {} {
        set h [$client omemo handle]
        if {$h eq ""} return
        set account [$h account_jid]
        dict for {dev w} $Waiting {
            set pinned [$client omemo Fingerprint $account $dev]
            if {$pinned eq ""} {
                $self Fetch $account $dev
                continue
            }
            dict unset Waiting $dev
            $self Decide $account $dev [dict get $w fingerprint] $pinned shown
        }
        set e [$self Expected]
        if {$e eq ""} return
        set dev [dict get $e device]
        if {![dict getdef $e verified 0]} {
            set pinned [$client omemo Fingerprint $account $dev]
            if {$pinned eq ""} {
                $self Fetch $account $dev
                return
            }
            if {![$self Decide $account $dev [dict get $e fingerprint] $pinned scanned]} {
                $self Drop expect
                return
            }
            dict set e verified 1
            $self Put expect [dict replace $e secret [binary encode base64 [dict get $e secret]]]
        }
        $self SendClaim $h $e
    }

    # Verify $dev when the key pinned for it is the one vouched for: 1, or
    # 0 after <LinkVerifyFailed>.
    method Decide {account dev vouched pinned role} {
        if {$pinned ne $vouched} {
            jlog warn "omemolink: device $dev's key is not the one the device link vouched for; not verified"
            $client emit omemo <LinkVerifyFailed> -device $dev -reason key_mismatch -role $role
            return 0
        }
        if {[catch {$client omemo SetTrust -jid $account -device $dev -state trusted} err]} {
            jlog warn "omemolink: device $dev could not be verified: $err"
            return 0
        }
        jlog inform "omemolink: own device $dev verified through the device link"
        $client emit omemo <LinkVerified> -device $dev -fingerprint $pinned -role $role
        return 1
    }

    # Ask for the bundle of our own device $dev under the profiles our lists
    # name it under; its key, once pinned, brings <SelfReady> back here.
    method Fetch {account dev} {
        foreach p [$client omemo ListedProfiles $account $dev] {
            catch {$client omemo FetchBundle $account $dev $p}
        }
    }

    # -- the scanning device ------------------------------------------------

    # The link this device was made from, kept until its claim is up.
    method expect {dev fp secret} {
        if {![::xmpp::client::omemo::isDeviceId $dev] || ![::xmpp::client::omemo::isFingerprint $fp]
                || [string length $secret] != 32} {
            error "omemolink: a malformed device link"
        }
        $self Put expect [dict create device $dev fingerprint $fp \
            secret [binary encode base64 $secret] created [tacky::clock seconds]]
        $self Settle
    }

    # {device D fingerprint F secret S created T ?verified 1?}, S raw, or ""
    # for none (an expired one is dropped).
    method Expected {} {
        set v [$self Get expect]
        if {$v eq ""} { return "" }
        if {[catch {
            set secret [binary decode base64 -strict [dict get $v secret]]
            set created [dict get $v created]
            dict get $v device
            dict get $v fingerprint
        }] || [string length $secret] != 32 || ![string is entier -strict $created]
                || [tacky::clock seconds] - $created > $OFFER_TTL} {
            $self Drop expect
            return ""
        }
        dict set v secret $secret
        return $v
    }

    method SendClaim {h e} {
        if {$Publishing} return
        set account [$h account_jid]
        set me [$h device_id]
        set fp [$h own_fingerprint]
        set for [dict get $e device]
        set mac [binary encode base64 [Mac [dict get $e secret] $account $for $me $fp]]
        set Publishing 1
        $client pubsub publishPrivate $NS [j item -id $me {
            j claim -ns $NS -device $me -fp $fp -for $for -mac $mac
        }] $PRIVATE [mymethod OnPublished]
    }

    method OnPublished {stanza} {
        set Publishing 0
        if {[xsearch $stanza -get @type] eq "error"} {
            set condition [xsearch $stanza error * -get tag]
            jlog inform "omemolink: could not publish the device link claim: [expr {$condition eq {} ? {unknown} : $condition}]; again at the next connection"
            return
        }
        $self Drop expect
    }
}
