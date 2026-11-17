# tacky_mls - Messaging Layer Security (RFC 9420) for a group chat's
# messages (urn:tacky:mls:0, docs/protocol/mls-0.md). One per account.
#
# OMEMO wraps a message's key once per device, so a room's message grows
# with the room. MLS keeps one group secret that every member derives, and a
# message costs nothing per member. This module runs an MLS group beside a
# room: the room stays an ordinary XEP-0045 room, the server sees ordinary
# groupchat stanzas, and a client that does not speak this sees a line
# saying so in place of each message.
#
# The state is tacky::mls's (ext/mls over OpenMLS): this device's signature
# key, its key packages, its groups. One group per room, its id the room's
# bare JID.
#
# Who a member is. An MLS credential here states
#     <bare JID>/<OMEMO device id>/<base64 signature>
# the signature the device's OMEMO identity made over
#     NS 0x00 <bare JID> 0x00 <device id> 0x00 <MLS signature key>
# so whoever holds that device's OMEMO identity key can check that the MLS
# key is its own, and the trust the user gave the device in OMEMO is the
# trust it has here. A credential that does not check is not added, and a
# message from one is not shown.
#
# Key packages. Each device publishes, in the PEP node NS (open, as OMEMO's
# bundles are), the item <device xmlns=NS id='D'><kp>B64</kp>...</device>:
# KP_COUNT key packages. Whoever adds the device takes one.
#
# In the room, a groupchat message carries
#     <mls xmlns=NS type='application|commit'>B64 MLS message</mls>
# beside a <body/> that says what it is, for a client that cannot read it,
# and a XEP-0380 hint. An application message's plaintext is
#     <envelope xmlns=NS>...the message's own children...</envelope>
# (its body, a correction, a reaction, a reply), which the reader puts back
# into the stanza. A commit changes the membership.
#
# A welcome goes to each added member's bare JID as a chat message,
#     <mls xmlns=NS type='welcome' room='ROOM'>B64</mls>
# which every device of theirs tries and the one it is for can open.
#
# Order. The room relays every message to everyone in one order, and that
# order decides between two commits made for the same epoch: the one the
# room relayed first counts. A device sends its commit, keeps it pending,
# and applies it when the room hands it back; if another device's commit
# for that epoch comes first, it drops its own, applies that one and makes
# its change again. What the user sends meanwhile waits.
#
# Tacky API (mls):
#   available                  -> whether this build carries MLS
#   enable -jid ROOM           turn it on for a room; the group is made, or
#                              the welcome waited for
#   disable -jid ROOM          messages to the room go as they did before
#   status -jid ROOM           -> {on B ready B members N epoch N}
#   <Status> -jid ROOM -on -ready -members -epoch

snit::type tacky_mls {
    option -client -readonly yes

    typevariable NS urn:tacky:mls:0
    typevariable MODULE mls
    typevariable KP_COUNT 10
    # How long the members of a room are not looked up again.
    typevariable SYNC_GAP_MS 60000
    # Children of a message that stay beside the ciphertext: what the
    # server, the room or the archive needs to see.
    typevariable OUTSIDE {
        origin-id urn:xmpp:sid:0  stanza-id urn:xmpp:sid:0
        store urn:xmpp:hints  no-store urn:xmpp:hints  no-copy urn:xmpp:hints
        no-permanent-store urn:xmpp:hints
        delay urn:xmpp:delay  addresses http://jabber.org/protocol/address
        x http://jabber.org/protocol/muc#user  subject jabber:client
        mls urn:tacky:mls:0  encryption urn:xmpp:eme:0
    }
    # Children whose presence makes a message one to seal.
    typevariable CONTENT {body replace retract reactions apply-to reply fallback file-sharing x}

    variable client
    # The tacky::mls handle, "" until first needed.
    variable Dev ""
    # room -> {on 0|1 pending B64-or-"" held {stanza ...} synced MS adding 0|1}
    variable Rooms {}
    variable Published 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        # Said only by a build that carries it.
        if {![catch {package require tacky::mls}]} { $client caps addFeature $NS }
        $client bus subscribe $self <Ready> [mymethod OnReady]
        # The OMEMO identity the credential is signed with may come later.
        $client bus subscribe $self omemo:<SelfReady> [mymethod OnReady]
        foreach room [$self Stored rooms] { dict set Rooms $room [$self Fresh 1] }
    }

    destructor {
        catch {$client bus unsubscribe $self}
        if {$Dev ne ""} { catch {tacky::mls::call free $Dev} }
    }

    method Fresh {on} { dict create on $on pending "" held {} synced 0 adding 0 }

    # -- the store -------------------------------------------------------------

    method Stored {key} {
        if {[catch {[$client store] module_get [$client account_id] $MODULE $key} v]} { return "" }
        return $v
    }

    method Store {key value} {
        [$client store] commit [list \
            [::tacky::core::storage::op_module_put [$client account_id] $MODULE $key $value]]
    }

    # Everything the device holds, written after each change to it.
    method Save {} {
        if {$Dev eq ""} return
        $self Store state [lindex [tacky::mls::call save $Dev] 0]
    }

    method SaveRooms {} {
        $self Store rooms [dict keys [dict filter $Rooms script {room r} { dict get $r on }]]
    }

    # -- this device -----------------------------------------------------------

    tackymethod available {args} {
        $self Usable
    }

    # The binding in the build, an OMEMO identity to vouch for this device,
    # and a store to keep the state in (a client without one, a call tier's,
    # has no MLS).
    method Usable {} {
        expr {![catch {package require tacky::mls}] && ![catch {$client omemo handle} h] && $h ne ""
            && ![catch {$client store} store] && $store ne ""}
    }

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    proc BindMessage {jid dev key} {
        binary format a*ca*ca*ca* $NS 0 $jid 0 $dev 0 $key
    }

    # The handle, made or loaded on first use; an error where the build
    # has no MLS or the account no OMEMO identity yet.
    method Device {} {
        if {$Dev ne ""} { return $Dev }
        package require tacky::mls
        set h [$client omemo handle]
        set state [$self Stored state]
        if {$state ne ""} {
            lassign [tacky::mls::call load $state] Dev
            return $Dev
        }
        lassign [tacky::mls::call new ""] Dev
        set me [$self Me]
        set dev [$h device_id]
        set key [lindex [tacky::mls::call signature_key $Dev] 0]
        set sig [$h sign [BindMessage $me $dev $key]]
        tacky::mls::call set_identity $Dev "$me/$dev/[binary encode base64 $sig]"
        $self Save
        return $Dev
    }

    # Who an identity names, once its signature checks under the OMEMO
    # identity pinned for that device: {jid dev}, "" when it does not.
    method Bound {identity key} {
        if {![regexp {^(.+)/([0-9]+)/([A-Za-z0-9+/=]+)$} $identity -> jid dev sig]} { return "" }
        if {[catch {binary decode base64 -strict $sig} sig]} { return "" }
        set h [$client omemo handle]
        if {$jid eq [$self Me] && $dev == [$h device_id]} { return [list $jid $dev] }
        if {[catch {$h verify $jid $dev [BindMessage $jid $dev $key] $sig} verdict] || $verdict ne "ok"} {
            return ""
        }
        return [list $jid $dev]
    }

    method OnReady {args} {
        if {$Published || ![$self Usable]} return
        if {[catch {$self Publish} err]} { jlog inform "mls: the key packages were not published: $err" }
    }

    # This device's key packages, published for whoever adds it.
    method Publish {} {
        set d [$self Device]
        set dev [[$client omemo handle] device_id]
        set kps {}
        for {set i 0} {$i < $KP_COUNT} {incr i} {
            lappend kps [binary encode base64 [lindex [tacky::mls::call key_package $d] 0]]
        }
        $self Save
        set Published 1
        $client pubsub publishItem $NS [j item -id $dev {
            j device -ns $NS -id $dev { foreach kp $kps { j kp -body $kp } }
        }] {pubsub#access_model open} [list apply {{args} {}}]
    }

    # -- the seams: who is in a room, and what they published -----------------

    # $command hears the bare JIDs of the room's members, ours included.
    method Roster {room command} {
        $client muc members -jid $room -command [list apply {{command members} {
            {*}$command [lsort -unique [lmap m $members { jid norm [jid bare [dict get $m jid]] }]]
        }} $command] -onerror [list apply {{command args} { {*}$command {} }} $command]
    }

    # $command hears the key packages $jid's devices published: raw bytes.
    method Packages {jid command} {
        $client pubsub Items $jid $NS {} {} [list apply {{command result} {
            set out {}
            foreach item [dict getdef $result items {}] {
                set node [dict getdef $item payload ""]
                if {$node eq ""} continue
                # One per device: the others are for other groups.
                foreach kp [lrange [xsearch $node kp -get body] 0 0] {
                    if {![catch {binary decode base64 -strict $kp} bytes]} { lappend out $bytes }
                }
            }
            {*}$command $out
        }} $command] [list apply {{command args} { {*}$command {} }} $command]
    }

    # -- a room ----------------------------------------------------------------

    method Room {room} { dict getdef $Rooms $room [$self Fresh 0] }

    method Has {room} {
        expr {$Dev ne "" && [lindex [tacky::mls::call has $Dev $room] 0] eq "1"}
    }

    method Tell {room} {
        $client emit mls <Status> -jid $room {*}[$self StatusOf $room]
    }

    method StatusOf {room} {
        set r [$self Room $room]
        set ready [$self Has $room]
        list -on [dict get $r on] -ready $ready \
            -members [expr {$ready ? [llength [tacky::mls::call members $Dev $room]] / 2 : 0}] \
            -epoch [expr {$ready ? [lindex [tacky::mls::call epoch $Dev $room] 0] : 0}]
    }

    tackymethod status {args} {
        set room [jid norm [dict get $args -jid]]
        catch {$self Device}
        set out {}
        foreach {k v} [$self StatusOf $room] { dict set out [string range $k 1 end] $v }
        return $out
    }

    tackymethod enable {args} {
        set room [jid norm [dict get $args -jid]]
        if {![$self Usable]} { error "MLS is not available: this build has none, or the account has no OMEMO identity yet" }
        $self Device
        if {!$Published} { catch {$self Publish} }
        set r [$self Room $room]
        dict set r on 1
        dict set Rooms $room $r
        $self SaveRooms
        $self Sync $room 1
        $self Tell $room
        return ""
    }

    tackymethod disable {args} {
        set room [jid norm [dict get $args -jid]]
        if {![dict exists $Rooms $room]} { return "" }
        set held [dict get $Rooms $room held]
        dict set Rooms $room on 0
        dict set Rooms $room held {}
        $self SaveRooms
        # What waited for the group goes as it would have without it.
        foreach stanza $held { catch {$client write $stanza} }
        $self Tell $room
        return ""
    }

    # Look the room's members up and add the devices the group lacks; the
    # group is made first when there is none. Not more often than
    # SYNC_GAP_MS unless $force.
    method Sync {room {force 0}} {
        set r [$self Room $room]
        if {![dict get $r on] || [dict get $r adding] || [dict get $r pending] ne ""} return
        set now [clock milliseconds]
        if {!$force && $now - [dict get $r synced] < $SYNC_GAP_MS} return
        dict set r synced $now
        dict set r adding 1
        dict set Rooms $room $r
        $self Roster $room [mymethod OnRoster $room]
    }

    method OnRoster {room jids} {
        if {![dict exists $Rooms $room] || ![dict get $Rooms $room on]} return
        set me [$self Me]
        if {$me ni $jids} { lappend jids $me }
        set state [dict create left [llength $jids] kps {}]
        dict set Rooms $room gather $state
        foreach jid $jids { $self Packages $jid [mymethod OnPackages $room] }
    }

    method OnPackages {room kps} {
        if {![dict exists $Rooms $room gather]} return
        set g [dict get $Rooms $room gather]
        dict set g kps [concat [dict get $g kps] $kps]
        dict incr g left -1
        dict set Rooms $room gather $g
        if {[dict get $g left] > 0} return
        dict unset Rooms $room gather
        dict set Rooms $room adding 0
        if {[catch {$self Add $room [dict get $g kps]} err opts]} {
            jlog warn "mls: the members of $room were not added: $err"
        }
    }

    # Add the devices of $kps the group does not hold, by a commit sent to
    # the room and a welcome sent to each. The room's first group is made
    # here.
    method Add {room kps} {
        set d [$self Device]
        if {![dict get [$self Room $room] on]} return
        if {![$self Has $room]} { tacky::mls::call create $d $room }
        set have {}
        foreach {identity key} [tacky::mls::call members $d $room] {
            set who [$self Bound $identity $key]
            if {$who ne ""} { dict set have [join $who /] 1 }
        }
        set add {}
        set to {}
        foreach kp $kps {
            if {[catch {tacky::mls::call key_package_identity $kp} ik]} continue
            set who [$self Bound {*}$ik]
            if {$who eq "" || [dict exists $have [join $who /]]} continue
            dict set have [join $who /] 1
            lappend add $kp
            dict set to [lindex $who 0] 1
        }
        if {![llength $add]} {
            $self Save
            $self Flush $room
            $self Tell $room
            return
        }
        lassign [tacky::mls::call add $d $room {*}$add] commit welcome
        $self Save
        dict set Rooms $room pending [binary encode base64 $commit]
        dict set Rooms $room welcome [list [binary encode base64 $welcome] [dict keys $to]]
        $client write [j message -to $room -type groupchat -id mls-[binary encode hex [tacky::crypto::random 8]] {
            j mls -ns $NS -type commit -body [binary encode base64 $commit]
            j store -ns urn:xmpp:hints
        }]
    }

    # Our own commit came back from the room: it counts.
    method Merged {room} {
        set d [$self Device]
        tacky::mls::call merge $d $room
        $self Save
        set r [dict get $Rooms $room]
        dict set Rooms $room pending ""
        if {[dict exists $r welcome]} {
            lassign [dict get $r welcome] welcome jids
            dict unset Rooms $room welcome
            foreach jid $jids {
                $client write [j message -to $jid -type chat -id mls-[binary encode hex [tacky::crypto::random 8]] {
                    j mls -ns $NS -type welcome -room $room -body $welcome
                    j store -ns urn:xmpp:hints
                }]
            }
        }
        $self Flush $room
        $self Tell $room
    }

    # What waited for the group, sealed and written now.
    method Flush {room} {
        if {![dict exists $Rooms $room] || ![$self Has $room] || [dict get $Rooms $room pending] ne ""} return
        set held [dict get $Rooms $room held]
        dict set Rooms $room held {}
        foreach stanza $held {
            if {[catch {$client write [$self Seal $room $stanza]} err]} {
                jlog warn "mls: a message to $room that waited was not sent: $err"
            }
        }
    }

    # -- outgoing ---------------------------------------------------------------

    proc IsOutside {child} {
        foreach {tag ns} $OUTSIDE {
            if {[dict get $child tag] eq $tag && [dict getdef $child ns jabber:client] eq $ns} { return 1 }
        }
        return 0
    }

    # A <message> on its way out (client.tcl write): as it is, unless it is
    # a groupchat message with content to a room MLS is on for -- then the
    # sealed one, or "" when it waits for the group and is written later.
    method outgoing {stanza} {
        if {[dict get $stanza tag] ne "message" || [xsearch $stanza -get @type] ne "groupchat"} { return $stanza }
        if {[catch {jid norm [jid bare [xsearch $stanza -get @to]]} room]} { return $stanza }
        if {![dict exists $Rooms $room] || ![dict get $Rooms $room on]} { return $stanza }
        set content 0
        foreach child [dict get $stanza children] {
            if {[dict get $child tag] eq "mls" && [dict getdef $child ns ""] eq $NS} { return $stanza }
            if {![IsOutside $child] && [dict get $child tag] in $CONTENT} { set content 1 }
        }
        if {!$content} { return $stanza }
        if {![$self Has $room] || [dict get $Rooms $room pending] ne ""} {
            set held [dict get $Rooms $room held]
            lappend held $stanza
            dict set Rooms $room held $held
            $self Sync $room
            return ""
        }
        set sealed [$self Seal $room $stanza]
        # New devices of the members are added as the room is spoken in.
        after idle [list catch [mymethod Sync $room]]
        return $sealed
    }

    method Seal {room stanza} {
        set inside {}
        set outside {}
        foreach child [dict get $stanza children] {
            if {[IsOutside $child]} { lappend outside $child } else {
                # A child of <message/> inherits jabber:client on the wire;
                # inside the envelope each names its own.
                if {![dict exists $child ns] || [dict get $child ns] eq ""} { dict set child ns jabber:client }
                lappend inside $child
            }
        }
        set text [::tacky::core::xml::write [j envelope -ns $NS { foreach c $inside { j #as-is $c } }]]
        set ct [lindex [tacky::mls::call encrypt [$self Device] $room [encoding convertto utf-8 $text]] 0]
        $self Save
        set attrs {}
        foreach a {to type id} {
            set v [xsearch $stanza -get @$a]
            if {$v ne ""} { lappend attrs -$a $v }
        }
        return [j message {*}$attrs {
            j mls -ns $NS -type application -body [binary encode base64 $ct]
            j body -body "This message is encrypted with MLS, which this app cannot read."
            j encryption -ns urn:xmpp:eme:0 -namespace $NS -name MLS
            j store -ns urn:xmpp:hints
            foreach c $outside { j #as-is $c }
        }]
    }

    # -- incoming ---------------------------------------------------------------

    # A message as it came (message.tcl Open): as it is when it carries no
    # <mls/>; the message it held, put back together, for one this device
    # opened; "" for one that is no row (a commit, a welcome).
    method decryptForwarded {msgNode {ts 0}} {
        set mls [lindex [xsearch $msgNode mls -ns $NS] 0]
        if {$mls eq ""} { return $msgNode }
        if {![$self Usable] || [catch {binary decode base64 -strict [xsearch $mls -get body]} bytes]} {
            return $msgNode
        }
        set type [xsearch $mls -get @type]
        if {[catch {$self Device} d]} { return $msgNode }
        if {$type eq "welcome"} {
            $self OnWelcome $msgNode $mls $bytes
            return ""
        }
        if {[catch {jid norm [jid bare [xsearch $msgNode -get @from]]} room]} { return $msgNode }
        if {$type eq "commit"} {
            $self OnCommit $room $bytes
            return ""
        }
        if {![$self Has $room]} { return $msgNode }
        if {[catch {tacky::mls::call process $d $bytes} got]} {
            jlog debug "mls: a message of $room does not open: $got"
            return $msgNode
        }
        $self Save
        lassign $got kind sender plain
        if {$kind ne "application"} { return "" }
        set key ""
        foreach {identity k} [tacky::mls::call members $d $room] {
            if {$identity eq $sender} { set key $k; break }
        }
        if {[$self Bound $sender $key] eq ""
                || [catch {::tacky::core::xml::parse [encoding convertfrom utf-8 $plain]} envelope]
                || [dict get $envelope tag] ne "envelope" || [dict getdef $envelope ns ""] ne $NS} {
            jlog inform "mls: a message of $room from a member whose key does not check is not shown"
            return $msgNode
        }
        set children {}
        foreach child [dict get $msgNode children] {
            set tag [dict get $child tag]
            if {$tag eq "mls" || $tag eq "body" || ($tag eq "encryption" && [dict getdef $child ns ""] eq "urn:xmpp:eme:0")} continue
            lappend children $child
        }
        dict set msgNode children [concat [dict get $envelope children] $children]
        return $msgNode
    }

    method OnWelcome {msgNode mls bytes} {
        set room [xsearch $mls -get @room]
        if {$room eq "" || [catch {jid norm $room} room]} return
        # A room we already share a group in keeps it: a second welcome is
        # somebody's second group, and taking it would split the room.
        if {[$self Has $room] && [llength [tacky::mls::call members $Dev $room]] > 2} return
        if {[catch {tacky::mls::call join $Dev $bytes} gid]} return
        if {[lindex $gid 0] ne $room} return
        $self Save
        # The key package the welcome used up is replaced.
        catch {$self Publish}
        if {![dict exists $Rooms $room]} { dict set Rooms $room [$self Fresh 0] }
        dict set Rooms $room pending ""
        $self Flush $room
        $self Tell $room
    }

    method OnCommit {room bytes} {
        if {![dict exists $Rooms $room]} { dict set Rooms $room [$self Fresh 0] }
        set d $Dev
        set pending [dict get $Rooms $room pending]
        if {$pending ne "" && $pending eq [binary encode base64 $bytes]} {
            $self Merged $room
            return
        }
        if {![$self Has $room]} return
        if {$pending ne ""} {
            # Another device's commit for the epoch ours was made in came
            # first: ours is dropped, and the change made again after it.
            if {![catch {tacky::mls::call peek $bytes} at]
                    && [lindex $at 1] == [lindex [tacky::mls::call epoch $d $room] 0]} {
                catch {tacky::mls::call discard $d $room}
                dict set Rooms $room pending ""
                dict unset Rooms $room welcome
                dict set Rooms $room synced 0
                after idle [list catch [mymethod Sync $room 1]]
            }
        }
        if {[catch {tacky::mls::call process $d $bytes} got]} {
            jlog debug "mls: a commit of $room does not apply: $got"
            return
        }
        $self Save
        $self Flush $room
        $self Tell $room
    }
}
