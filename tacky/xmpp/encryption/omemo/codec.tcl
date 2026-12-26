# codec.tcl - OMEMO's elements as dicts and back, for both versions.
#
# Procs without state, of omemo.tcl's namespace: what the two versions do
# differently in form (PROFILE), ids and keys in their one spelling, device
# lists, bundles and <encrypted/> read and written. The bounds and times they
# use are omemo.tcl's.

namespace eval ::xmpp::client::omemo {
    # Whether there is a real ratchet behind `tacky::omemo`. Advertising the
    # OMEMO feature and trying to encrypt both turn on it, and must agree. A
    # proc so a test can build a client without one.
    proc extension_present {} {
        return [expr {[package provide tacky::omemo] ni {"" 0.0}}]
    }

    # A device id for a fresh identity (XEP-0384: 1 to 2^31-1). A proc so a
    # test can choose the draws.
    proc drawDeviceId {} {
        while 1 {
            binary scan [tacky::crypto::random 4] Iu n
            set n [expr {$n & 0x7fffffff}]
            if {$n} { return $n }
        }
    }

    # Whether a failed device list fetch is the server's settled answer.
    proc listErrorIsFinal {stanza} {
        variable LIST_FINAL_ERRORS
        if {[xsearch $stanza error -get @type] eq "wait"} { return 0 }
        return [expr {[errorCondition $stanza] in $LIST_FINAL_ERRORS}]
    }

    # A room chat's room JID (room@service?join or the bare JID), normalised;
    # "" for no JID.
    proc roomOf {jid} {
        regsub {\?join$} $jid {} jid
        if {$jid eq "" || ![jid valid $jid]} { return "" }
        return [jid norm [jid bare $jid]]
    }

    # What the two profiles do differently in form (choosing between them is
    # Plan's):
    #   ns          their elements' namespace
    #   devices     the device list's PEP node; list its element
    #   bundles     the bundles' PEP node: under 0.3 one per device, the
    #               id appended (perDevice), its item `current`; under :2
    #               one node, an item per device
    #   bundle      the bundle's element and attribute names, by role
    #   kex         the <key/> attribute that marks a key exchange
    #   byJid       whether <key/>s are grouped by the JID they are for
    #   labels      whether the device list carries labels (XEP-0384 0.9)
    #   envelope    whether the payload is a XEP-0420 envelope; 0.3's is the
    #               body text, its IV in the header's <iv/>
    #   ratchet     the ratchet commands' option
    #   keyPrefix   what precedes a Curve25519 key on the wire (see raw)
    #   empty       the key material an empty message encrypts (XEP-0384:
    #               "encrypt 32 zero-bytes")
    variable PROFILE {
        legacy {
            ns        eu.siacs.conversations.axolotl
            devices   eu.siacs.conversations.axolotl.devicelist
            list      list
            bundles   eu.siacs.conversations.axolotl.bundles:
            perDevice 1
            bundle    {ik identityKey spk signedPreKeyPublic spkid signedPreKeyId
                       sig signedPreKeySignature pk preKeyPublic pkid preKeyId}
            kex       prekey
            byJid     0
            labels    0
            envelope  0
            ratchet   {}
        }
        v2 {
            ns        urn:xmpp:omemo:2
            devices   urn:xmpp:omemo:2:devices
            list      devices
            bundles   urn:xmpp:omemo:2:bundles
            perDevice 0
            bundle    {ik ik spk spk spkid id sig spks pk pk pkid id}
            kex       kex
            byJid     1
            labels    1
            envelope  1
            ratchet   {-profile v2}
        }
    }
    dict set PROFILE legacy keyPrefix \x05
    dict set PROFILE v2     keyPrefix ""
    dict set PROFILE legacy empty ""
    dict set PROFILE v2     empty [binary format x32]

    proc prof {p what} {
        variable PROFILE
        dict get $PROFILE $p $what
    }
    proc ns {p} { prof $p ns }
    proc devicesNode {p} { prof $p devices }
    # Legacy's node for device $dev; :2's one node whatever $dev.
    proc bundlesNode {p {dev ""}} {
        expr {[prof $p perDevice] ? "[prof $p bundles]$dev" : [prof $p bundles]}
    }
    proc popt {p} { prof $p ratchet }

    # The profile of an element's namespace, "" for a foreign one.
    proc profileOf {node} {
        variable PROFILE
        dict for {p facts} $PROFILE {
            if {[dict get $node ns] eq [dict get $facts ns]} { return $p }
        }
        return ""
    }

    # OMEMO 0.3 sends Curve25519 keys as 33 bytes, a 0x05 type byte then the
    # point; the ratchet takes the 32. Some clients publish :2 keys that way
    # too.
    proc raw {key} {
        if {[string length $key] == 33 && [string index $key 0] eq "\x05"} {
            return [string range $key 1 end]
        }
        return $key
    }

    # A device's pin: the hex of its identity key in the 0.3 (X25519)
    # encoding, whichever profile brought it ($key in $p's encoding), so a
    # device speaking both has one pin, fingerprint and trust.
    proc pinOf {p key} {
        set key [raw $key]
        if {$p eq "v2"} {
            set key [tacky::omemo::ratchet identity_convert $key -from v2 -to legacy]
        }
        return [binary encode hex $key]
    }

    # =====================================================================
    # The OMEMO elements
    # =====================================================================
    #
    # The only place that knows an OMEMO element by name. Values are base64 in
    # the XML and bytes everywhere else; keys as the wire has them (raw).
    #
    #   <list/> | <devices/>   <-> a list of device ids
    #   <bundle/>              <-> {profile identity_key signed_pre_key
    #                               signed_pre_key_id signature prekeys}
    #   <encrypted/>           <-> {profile sender_device keys iv payload},
    #                               keys {device kex jid data}

    # The error condition of an IQ reply, "" for a result.
    proc errorCondition {stanza} {
        if {[xsearch $stanza -get @type] ne "error"} { return "" }
        foreach tag [xsearch $stanza error * -gather tag] {
            if {$tag ne "text"} { return $tag }
        }
        return undefined-condition
    }

    # An asynchronous method's answer, to its -command; and its refusal, to
    # its -onerror, or the log when it has none.
    proc answer {cb result} {
        if {$cb ne ""} { {*}$cb $result }
    }
    proc answerError {onerr code message} {
        if {$onerr ne ""} { {*}$onerr $message; return }
        jlog warn "OMEMO: $message ($code)"
    }
    # The callbacks waiting on a fetch, each with $args; "" is no callback.
    proc notify {callbacks args} {
        foreach cb $callbacks {
            if {$cb ne ""} { {*}$cb {*}$args }
        }
    }

    # Every device id an inventory (TakeInventory) names, and $own unless 0.
    proc inventoryDevices {inv own} {
        set out [list]
        foreach p {legacy v2} {
            lappend out {*}[dict get $inv lists $p] {*}[dict get $inv bundles $p]
        }
        if {$own} { lappend out $own }
        lsort -unique -integer $out
    }

    # Whether $id is an integer as an id is read here: in any of Tcl's forms
    # (deviceId), by its length first, so that no long text of digits is
    # taken for a number (tacky/xmpp/base/number.tcl).
    proc isWireId {id} {
        expr {[string length $id] <= 20 && [string is wide -strict $id]}
    }

    # Whether $id is a device id (XEP-0384: 1 to 2^31-1), and $fp a key's
    # fingerprint as trust_list shows it (lowercase hex).
    proc isDeviceId {id} {
        expr {[isWireId $id] && $id > 0 && $id <= 0x7fffffff}
    }
    proc isFingerprint {fp} { regexp {^[0-9a-f]{64,}$} $fp }

    # Some publishers wrap long values: whitespace goes before a strict
    # decode, and anything else in there is malformed.
    proc b64out {bytes} { binary encode base64 $bytes }
    proc b64in {text} {
        binary decode base64 -strict [regsub -all {[ \t\r\n]} $text ""]
    }

    # A PEP query for a node's items (the one item $item when given), and
    # the request that deletes a node of ours.
    proc itemsQuery {node {item ""}} {
        variable NS_PUBSUB
        j pubsub -ns $NS_PUBSUB {
            j items -node $node { if {$item ne ""} { j item -id $item } }
        }
    }
    proc nodeDelete {node} {
        variable NS_PUBSUB_OWNER
        j pubsub -ns $NS_PUBSUB_OWNER { j delete -node $node }
    }
    # The query for one device's bundle: :2 keeps every device's on one node.
    proc bundleQuery {p dev} {
        itemsQuery [bundlesNode $p $dev] [expr {[prof $p perDevice] ? "" : $dev}]
    }

    # ---- device list ----

    # Ids out of a located <list/> or <devices/>. An unusable id is skipped,
    # not fatal to the list, which would make the peer's other devices
    # unreachable; an id listed twice is kept once.
    proc deviceListFromNode {node {skippedVar ""} {labelsVar ""}} {
        if {$skippedVar ne ""} { upvar 1 $skippedVar skipped }
        if {$labelsVar ne ""} { upvar 1 $labelsVar labels }
        set skipped [list]
        set labels [dict create]
        set ids [list]
        set seen [dict create]
        foreach d [xsearch $node device] {
            set id [xsearch $d -get @id]
            if {[isDeviceId $id]} {
                set id [expr {$id + 0}]
                if {[dict exists $seen $id]} continue
                dict set seen $id 1
                lappend ids $id
                # XEP-0384 0.9: a label counts only with its labelsig, checked
                # against the device's key once that is known (DeviceLabel).
                # Kept as it came, with its labelsig or without one (a
                # client before 0.9 writes none), so a rewrite of the list
                # carries it unchanged.
                set label [xsearch $d -get @label]
                set sig [xsearch $d -get @labelsig]
                if {$label ne ""} {
                    dict set labels $id [dict create label $label labelsig $sig]
                }
            } else {
                lappend skipped $id
            }
        }
        return $ids
    }

    # The <list/> or <devices/> of a fetched or pushed list under $p, "" for
    # none: the item `current`, else the first item holding a list, since a
    # node may hold more than one item and the first need not be the current
    # one.
    proc listElementOf {stanza p} {
        set tag [prof $p list]
        set ns [ns $p]
        set items [xsearch $stanza pubsub items item]
        if {![llength $items]} { set items [xsearch $stanza event items item] }
        set node ""
        foreach item $items {
            set list [lindex [xsearch $item $tag -ns $ns] 0]
            if {$list eq ""} continue
            if {[xsearch $item -get @id] eq "current"} { return $list }
            if {$node eq ""} { set node $list }
        }
        return $node
    }

    # $labels: device -> {label L labelsig S} for the devices that have one,
    # written only where the list has labels.
    proc deviceListToNode {p devices {labels {}}} {
        set withLabels [prof $p labels]
        j [prof $p list] -ns [ns $p] {
            foreach dev $devices {
                if {$withLabels && [dict exists $labels $dev]
                        && [dict get $labels $dev labelsig] ne ""} {
                    j device -id $dev -label [dict get $labels $dev label] \
                        -labelsig [dict get $labels $dev labelsig]
                } elseif {$withLabels && [dict exists $labels $dev]} {
                    j device -id $dev -label [dict get $labels $dev label]
                } else {
                    j device -id $dev
                }
            }
        }
    }

    # ---- bundle ----

    # A <bundle/> node as a dict; raises when a required element is missing.
    # An empty <prekeys/> is taken: a session starts without a one-time
    # pre-key. A pre-key with an unusable id is skipped (into $skippedVar),
    # not fatal, as a list's device is. A required element present but empty
    # is a bundle its device never filled in, raised as {TACKY_OMEMO
    # EMPTY_BUNDLE} so the caller can skip the device quietly.
    proc bundleFromNode {node p {skippedVar ""}} {
        if {$skippedVar ne ""} { upvar 1 $skippedVar skipped }
        set skipped [list]
        set n [prof $p bundle]
        set ik  [lindex [xsearch $node [dict get $n ik]] 0]
        set spk [lindex [xsearch $node [dict get $n spk]] 0]
        set sig [lindex [xsearch $node [dict get $n sig]] 0]
        foreach {what nd} [list identity $ik signed-pre-key $spk signature $sig] {
            if {$nd eq ""} { error "bundle has no $what" }
        }
        set pks [list]
        set pkTag [dict get $n pk]
        set pkId  [dict get $n pkid]
        xsearch $node prekeys $pkTag -script pk {
            set keyid [xsearch $pk -get @$pkId]
            if {[usableKeyId $keyid]} {
                lappend pks [dict create id $keyid key [b64in [dict get $pk body]]]
            } else {
                lappend skipped $keyid
            }
        }
        set spkid [xsearch $spk -get @[dict get $n spkid]]
        if {![usableKeyId $spkid 0]} {
            return -code error -errorcode {TACKY_OMEMO EMPTY_BUNDLE} \
                "bundle's signed pre-key id is unusable ('$spkid')"
        }
        set out [dict create \
            profile           $p \
            identity_key      [b64in [dict get $ik body]] \
            signed_pre_key    [b64in [dict get $spk body]] \
            signed_pre_key_id $spkid \
            signature         [b64in [dict get $sig body]] \
            prekeys           $pks]
        foreach {what key} {
            identity       identity_key
            signed-pre-key signed_pre_key
            signature      signature
        } {
            if {[dict get $out $key] eq ""} {
                return -code error -errorcode {TACKY_OMEMO EMPTY_BUNDLE} \
                    "bundle's $what is empty"
            }
        }
        return $out
    }

    # Pre-key ids are uint32: XEP-0384's 2^31 bound is for device ids, and
    # applying it here refused bundles peers published correctly. The signed
    # pre-key's may be 0, from a client that never rotated its first one.
    proc usableKeyId {id {min 1}} {
        expr {[isWireId $id] && $id >= $min && $id <= 0xffffffff}
    }

    proc bundleToNode {bundle} {
        set p [dict get $bundle profile]
        set n [prof $p bundle]
        j bundle -ns [ns $p] {
            j [dict get $n spk] -[dict get $n spkid] [dict get $bundle signed_pre_key_id] \
                -body [b64out [dict get $bundle signed_pre_key]]
            j [dict get $n sig] -body [b64out [dict get $bundle signature]]
            j [dict get $n ik]  -body [b64out [dict get $bundle identity_key]]
            j prekeys {
                foreach k [dict get $bundle prekeys] {
                    j [dict get $n pk] -[dict get $n pkid] [dict get $k id] \
                        -body [b64out [dict get $k key]]
                }
            }
        }
    }

    # Whether two bundles are the same publication: the bytes, whatever the
    # pre-keys' order or the base64's line breaks.
    proc sameBundle {a b} {
        expr {[canonBundle $a] eq [canonBundle $b]}
    }

    proc canonBundle {b} {
        set pks [list]
        foreach k [dict get $b prekeys] {
            lappend pks [list [dict get $k id] [dict get $k key]]
        }
        return [list [dict get $b identity_key] \
                     [dict get $b signed_pre_key_id] \
                     [dict get $b signed_pre_key] \
                     [dict get $b signature] \
                     [lsort -integer -index 0 $pks]]
    }

    # ---- encrypted ----

    # A device id as the one number it names: `string is entier` takes 016,
    # +16, 0x10 and 1_6 as 16 too, and each kept as written would be a device
    # of its own. Anything else is left for the caller to refuse.
    proc deviceId {id} {
        if {[isWireId $id]} { return [expr {$id + 0}] }
        return $id
    }

    proc keyFromNode {k jid} {
        set flag [xsearch $k -get @prekey]
        if {$flag eq ""} { set flag [xsearch $k -get @kex] }
        return [dict create \
            device [deviceId [xsearch $k -get @rid]] \
            kex    [expr {$flag in {true 1}}] \
            jid    $jid \
            data   [b64in [dict get $k body]]]
    }

    proc keyToNode {k p} {
        set opts [list -rid [dict get $k device] -body [b64out [dict get $k data]]]
        if {[dict get $k kex]} {
            lappend opts -[prof $p kex] true
        }
        return [j key {*}$opts]
    }

    # An <encrypted/> node as a dict; Unwrap checks what it says. With
    # $only, a device id, its `keys` are only the <key/>s addressed to that
    # device: what a reader of its own keys needs (OurKey), without decoding
    # the rest -- a message of our other device carries one for every
    # device of ours and of the peer's, key exchanges to devices that never
    # answer among them), and
    # what is not ours is never read.
    proc encFromNode {node {only ""}} {
        set p [profileOf $node]
        if {$p eq ""} { error "not an OMEMO element" }
        set header [lindex [xsearch $node header] 0]
        if {$header eq ""} { error "<encrypted/> has no <header/>" }
        set keys [list]
        if {[prof $p byJid]} {
            foreach group [xsearch $header keys] {
                set to [xsearch $group -get @jid]
                foreach k [xsearch $group key] {
                    if {$only ne "" && [deviceId [dict getdef [dict getdef $k attrs {}] rid ""]] ne $only} continue
                    lappend keys [keyFromNode $k $to]
                }
            }
        } else {
            foreach k [xsearch $header key] {
                if {$only ne "" && [deviceId [dict getdef [dict getdef $k attrs {}] rid ""]] ne $only} continue
                lappend keys [keyFromNode $k ""]
            }
        }
        set iv ""
        set ivNode [lindex [xsearch $header iv] 0]
        if {$ivNode ne ""} { set iv [b64in [dict get $ivNode body]] }
        # has_payload tells an empty <payload/> (a message whose text is "")
        # from none (a key transport); both read as payload "".
        set payload ""
        set pNode [lindex [xsearch $node payload] 0]
        if {$pNode ne ""} { set payload [b64in [dict get $pNode body]] }
        return [dict create \
            profile       $p \
            sender_device [deviceId [xsearch $header -get @sid]] \
            keys          $keys \
            iv            $iv \
            payload       $payload \
            has_payload   [expr {$pNode ne ""}]]
    }

    proc encToNode {enc} {
        set p [dict get $enc profile]
        j encrypted -ns [ns $p] {
            j header -sid [dict get $enc sender_device] {
                if {[prof $p byJid]} {
                    set byJid [dict create]
                    foreach k [dict get $enc keys] { dict lappend byJid [dict get $k jid] $k }
                    dict for {to group} $byJid {
                        j keys -jid $to {
                            foreach k $group { j #as-is [keyToNode $k $p] }
                        }
                    }
                } else {
                    foreach k [dict get $enc keys] { j #as-is [keyToNode $k $p] }
                    if {[dict get $enc iv] ne ""} {
                        j iv -body [b64out [dict get $enc iv]]
                    }
                }
            }
            if {[dict get $enc payload] ne ""} {
                j payload -body [b64out [dict get $enc payload]]
            }
        }
    }
}
