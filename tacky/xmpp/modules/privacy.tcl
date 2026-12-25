# tacky_privacy - the account's privacy choices, one value per account,
# synced to its other devices through the sync store's verified tier
# (sync.tcl, docs/protocol/sync-0.md section 7.4), since 1.4.0 (issue #88).
#
# The rows of "Unknown users" and "What the people you talk to see" say
# what others see of the account, not of a device: a contact cannot tell
# which device read a message. They were installation settings; each is now
# an account setting (`setting set -acc A -key K`), the installation's value
# only the starting value of an account that has none of its own:
#
#   key                      unset          the private value
#   messages_from_strangers  0              0
#   calls_from_strangers     follows msgs   0
#   contacts_first           0  (the host)  1   (ask before writing a stranger)
#   send_chat_markers        1              0
#   room_markers_public      0              0
#   send_chat_states         1              0
#   send_idle                1  (the host)  0
#
# libtacky reads the first five (tacky_privacy_value); contacts_first and
# send_idle are the hosts', carried here because a host cannot write the
# verified tier.
#
# The entries, in libtacky's space `tacky` of the verified tier (signer
# verified: a device the server adds to our device list, which blind trust
# lets read the tier, cannot write it, so no unverified device ever turns
# a row on here):
#
#   privacy/<key>          `0` or `1` (JSON numbers); a tombstone is unset
#   privacy-device/<dev>   {"local":true|false}: device <dev> (its OMEMO
#                          device id) follows these entries (false) or keeps
#                          its own values (true); a device of an older build
#                          has none (`setting privacy_status`)
#
# A change here (the account's setting written, tacky_setting -onchange
# through the client) is put into the store; one from the store (watch,
# REMOTE 1) is written into the account's setting and told as setting
# <Changed> with `synced` and the writing device `dev`, once. The newer
# (ts, dev) wins, as for every entry of the store.
#
# The account setting `privacy_local` (this device alone, never synced),
# "Don't sync privacy choices": at 1 nothing is put and nothing applied,
# and this device's marker says local; back at 0 the device takes the
# account's value of each key the store holds and puts nothing, so a device
# that lived apart does not overwrite the others by rejoining.
#
# The first read after the update (once per device and account, the
# sync framework's mark sync_moved:privacy and moved/privacy), at the
# verified tier's sync:<Settled> -state ready, never while the tier's read
# failed or left one of the keys' buckets unknown (tried again at the next
# session), nor on a client with no installation behind it. Key by key
# (Join): where nothing was chosen on this device (no account value, no
# installation value; for calls_from_strangers none of
# messages_from_strangers either) the store's value is taken, whatever its
# rank, and nothing is put, so a new device never resets the account with
# defaults nobody chose. Where a value was chosen, the more private of it
# and the store's (a tombstone is its unset) wins, and is put only when
# the store lacks it or holds a less private one, so the first device to
# update does not make its value the account's by being first;
# calls_from_strangers unset ranks as the messages_from_strangers value it
# follows on its side (between 0 and 1 where unknown). A key whose bucket an
# own device not verified here signed last is unknown here: nothing is
# taken, and only the private value is put. Until the first read the
# account's value is this device's own (the installation's where it has
# none), and the store's entries wait; after it the account's value is the
# whole truth, unset meaning the default on every device.

namespace eval ::tacky_privacy {
    # key -> {default private}: the value unset means (calls_from_strangers'
    # "" follows messages_from_strangers) and the more private one.
    variable KEYS {
        messages_from_strangers {0 0}
        calls_from_strangers    {"" 0}
        contacts_first          {0 1}
        send_chat_markers       {1 0}
        room_markers_public     {0 0}
        send_chat_states        {1 0}
        send_idle               {1 0}
    }
    variable PREFIX privacy/
    variable DEVICE_PREFIX privacy-device/
    variable TYPE privacy
}

# Whether $key is one of the synced privacy choices.
proc tacky_privacy_key {key} {
    dict exists $::tacky_privacy::KEYS $key
}

# The value of privacy choice $key for $client's account as the gates read
# it: the account's own; where it has none, the installation's (its
# starting value) until the account's choices joined the store (the mark
# sync_moved:privacy), and "" (unset: the key's default, the same on every
# device) after, when the first read already wrote every key's value into
# the account. Raises when the installation cannot be asked and the account
# holds nothing (a bare fixture with no backend: no rule).
proc tacky_privacy_value {client key} {
    if {![catch {$client setting get -key $key} v] && $v ne ""} { return $v }
    if {![catch {$client setting get -key sync_moved:$::tacky_privacy::TYPE} m] && $m eq "1"} {
        return ""
    }
    [$client cget -owner] setting get -key $key
}

# The same value for a gate that must not take a failure for an answer: an
# account whose store cannot be read raises, where tacky_privacy_value goes
# on to the installation's (message.tcl StrangerDoor).
proc tacky_privacy_read {client key} {
    set v [$client setting get -key $key]
    if {$v ne "" || [$client setting get -key sync_moved:$::tacky_privacy::TYPE] eq "1"} { return $v }
    [$client cget -owner] setting get -key $key
}

# Where the value the gates use for privacy choice $key of $client's
# account comes from: `account` (its own value), `installation` (the
# account has none and has not joined the store: before its first read,
# while the read fails, or for ever where it never reads the verified tier,
# as an anonymous account, one with no OMEMO identity or on a server
# without PEP) or `default` (unset: the key's default; after the join, or
# nothing set). An unset calls_from_strangers follows
# messages_from_strangers and reports that value's source.
proc tacky_privacy_source {client key} {
    if {![catch {$client setting get -key $key} v] && $v ne ""} { return account }
    set src default
    if {[catch {$client setting get -key sync_moved:$::tacky_privacy::TYPE} m] || $m ne "1"} {
        if {![catch {[$client cget -owner] setting get -key $key} v] && $v ne ""} { set src installation }
    }
    if {$src eq "default" && $key eq "calls_from_strangers"} {
        return [tacky_privacy_source $client messages_from_strangers]
    }
    return $src
}

# The effective value of privacy choice $key for $client's account, 0 or
# 1: tacky_privacy_value with unset resolved (the key's default,
# calls_from_strangers following messages_from_strangers), what a host
# shows (setting privacy_status's values).
proc tacky_privacy_effective {client key} {
    if {[catch {tacky_privacy_value $client $key} v]} { set v "" }
    if {$v eq ""} {
        set v [lindex [dict get $::tacky_privacy::KEYS $key] 0]
        if {$v eq ""} { return [tacky_privacy_effective $client messages_from_strangers] }
    }
    expr {[string is true -strict $v] ? 1 : 0}
}

tacky::type tacky_privacy {
    option -client -readonly yes

    variable client
    # 1 while an entry of the store is written into the account's setting:
    # the setting's -onchange then must not put it back.
    variable Applying 0
    # 1 once the verified tier's watcher is set.
    variable Watched 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client bus subscribe $self sync:<Settled> [mymethod OnSettled]
        $self Tier
    }

    destructor {
        catch {$client bus unsubscribe $self}
    }

    # The verified tier, its watcher set once; "" without a sync store.
    method Tier {} {
        if {![$client has sync]} { return "" }
        if {[catch {$client sync tier verified} T]} { return "" }
        if {!$Watched} {
            set Watched 1
            $T watch $::tacky_privacy::PREFIX [mymethod OnEntry]
        }
        return $T
    }

    method Local {} {
        expr {![catch {$client setting get -key privacy_local} v] && $v eq "1"}
    }

    method Moved {} {
        expr {![catch {$client sync moved $::tacky_privacy::TYPE} v] && $v}
    }

    # Whether this device follows the account's values now.
    method Synced {} {
        expr {[$self Moved] && ![$self Local]}
    }

    # The account's own value of $key, "" when unset.
    method Own {key} {
        if {[catch {$client setting get -key $key} v]} { return "" }
        return $v
    }

    # -- what this device changes -----------------------------------------

    # The account's setting $key was written here (client.tcl
    # AccountSettingChanged): a privacy choice goes into the store, the
    # local switch moves this device's marker.
    method OnSetting {key value} {
        if {$key eq "privacy_local"} {
            $self LocalChanged [expr {$value eq "1"}]
            return
        }
        if {$Applying || ![tacky_privacy_key $key] || ![$self Synced]} return
        $self Put $key $value
    }

    method Put {key value} {
        set T [$self Tier]
        if {$T eq ""} return
        if {[catch {
            if {$value eq ""} {
                $T own_delete $::tacky_privacy::PREFIX$key
            } elseif {$value in {0 1}} {
                $T own_set $::tacky_privacy::PREFIX$key $value
            }
        } err]} {
            jlog inform "privacy: $key stays on this device, not synced: $err"
        }
    }

    method LocalChanged {local} {
        if {![$self Moved]} return
        $self MarkDevice
        if {$local} return
        # Back to the account's values: each key the store holds taken,
        # nothing put.
        set T [$self Tier]
        if {$T eq ""} return
        foreach key [dict keys $::tacky_privacy::KEYS] {
            set e [$T own_get $::tacky_privacy::PREFIX$key]
            if {$e ne ""} { $self Apply $key $e }
        }
    }

    # This device's marker: it follows the entries, or keeps its own.
    method MarkDevice {} {
        set T [$self Tier]
        if {$T eq ""} return
        if {[catch {[$client omemo handle] device_id} dev] || ![string is entier -strict $dev] || $dev <= 0} return
        set json [::tacky::core::json::object local [expr {[$self Local] ? "true" : "false"}]]
        if {[catch {$T own_set $::tacky_privacy::DEVICE_PREFIX$dev $json} err]} {
            jlog inform "privacy: this device's marker not written: $err"
        }
    }

    # -- what another device changed --------------------------------------

    method OnEntry {key entry remote} {
        if {!$remote || ![$self Synced]} return
        $self Apply [string range $key [string length $::tacky_privacy::PREFIX] end] $entry
    }

    # The store's entry for $key written into the account's setting (a
    # tombstone unsets it), told once with the device that wrote it. A key
    # or value that is none of ours is left out. 1 when the value moved.
    method Apply {key entry} {
        if {![tacky_privacy_key $key]} { return 0 }
        set v [if {[dict get $entry del]} {string cat ""} else {string trim [dict get $entry value]}]
        if {$v ni {"" 0 1}} { return 0 }
        if {$v eq [$self Own $key]} { return 0 }
        $self Write $key $v [dict get $entry dev]
        return 1
    }

    # The account's value written here from the store; told as synced with
    # the device that set it unless that is this device (its own value of
    # before it kept its own, taken back).
    method Write {key value dev} {
        set told {}
        if {[catch {[$client omemo handle] device_id} me] || $dev != $me} {
            set told [list -synced 1 -dev $dev]
        }
        set Applying 1
        try {
            $client setting put $key $value {*}$told
        } finally {
            set Applying 0
        }
        jlog inform "privacy: $key is now \"$value\" for this account, as device $dev set it"
    }

    # -- the first read after the update ------------------------------------

    method OnSettled {args} {
        if {[dict getdef $args -tier ""] ne "verified" || [dict getdef $args -state ""] ne "ready"} return
        set T [$self Tier]
        if {$T eq ""} return
        if {[$self Moved]} {
            $self MarkDevice
            return
        }
        # A client with no installation behind it (a bare fixture, no
        # backend) has no value of its own to bring: it joins nothing.
        if {[catch {[$client cget -owner] setting get -key messages_from_strangers}]} return
        if {[$T failed]} {
            jlog inform "privacy: the verified tier's read failed; the choices join the account at the next session"
            return
        }
        # A key whose bucket an own device not verified here signed last
        # (blocked only counting those): unknown here, never waited for.
        set dark {}
        foreach key [dict keys $::tacky_privacy::KEYS] {
            if {[$T blocked $::tacky_privacy::PREFIX$key 0]} {
                jlog inform "privacy: the store's $key is not readable here yet; the choices join the account at the next session"
                return
            }
            if {[$T blocked $::tacky_privacy::PREFIX$key 1]} { lappend dark $key }
        }
        $self Join $T $dark
    }

    # The rank of $value for $key: 0 the private value, 2 the other, 1 for
    # calls_from_strangers unset (it follows messages_from_strangers). Unset
    # ("", a tombstone) is the key's default.
    # $follows: for calls_from_strangers unset, the messages_from_strangers
    # value it follows on the same side, where known ("" for not known):
    # the unset then ranks as that value, so an unset that follows a 1 is
    # no more private than an explicit 1.
    proc Rank {key value {follows ""}} {
        lassign [dict get $::tacky_privacy::KEYS $key] default private
        if {$value eq ""} {
            if {$default eq ""} {
                if {$follows in {0 1}} { return [Rank messages_from_strangers $follows] }
                return 1
            }
            set value $default
        }
        expr {$value eq $private ? 0 : 2}
    }

    # This device's value of $key: the account's, else the installation's,
    # else the default (calls_from_strangers' unset kept).
    method Mine {key} {
        if {[catch {tacky_privacy_value $client $key} v]} { set v "" }
        if {$v ni {"" 0 1}} { set v [expr {[string is true -strict $v] ? 1 : 0}] }
        if {$v eq ""} { set v [lindex [dict get $::tacky_privacy::KEYS $key] 0] }
        return $v
    }

    # Whether a value of $key was chosen on this device: the account's own,
    # or the installation's (of before the update, or written since without
    # -acc). calls_from_strangers unset follows messages_from_strangers, so
    # a chosen messages_from_strangers is a choice for it too.
    method Chose {key} {
        if {[$self Own $key] ne ""} { return 1 }
        if {![catch {[$client cget -owner] setting get -key $key} v] && $v ne ""} { return 1 }
        expr {$key eq "calls_from_strangers" && [$self Chose messages_from_strangers]}
    }

    # The first read, key by key (what each key was before it, read for
    # all first: a value taken for one key is no choice for another).
    #  - Nothing chosen here (Chose): this device has no value to bring. It
    #    takes the store's value, whatever its rank (a choice the user made
    #    on a verified device), told as synced with that device, and puts
    #    nothing: no default goes into the store or the account, so a new
    #    device never resets the account and a default nobody chose never
    #    beats a later device's choice. A store with no entry leaves the
    #    key unset, which after the read is the default on every device.
    #  - A choice here meets the store's: the more private wins (a
    #    tombstone is the store's unset, ranked as such; an equal rank keeps
    #    the store's). This device puts its value only where the store holds
    #    none or a less private one, and the value becomes the account's
    #    own; a move of the gate is told even where the stored string stays
    #    (the store's unset over the installation's value).
    #  - A key in $dark (its bucket an unverified own device's, so the
    #    store's value unknown here): nothing is taken; a choice here is put
    #    only when it is the private value, else it stays this device's own,
    #    so the store is never lowered by this read.
    #  - privacy_local: nothing is put or taken; a choice here becomes the
    #    account's own value here.
    method Join {T {dark {}}} {
        set local [$self Local]
        set keys [dict keys $::tacky_privacy::KEYS]
        set taken {}
        foreach key $keys {
            dict set mineOf $key [$self Mine $key]
            dict set choseOf $key [$self Chose $key]
        }
        # The messages_from_strangers an unset calls_from_strangers follows,
        # on each side: this device's, and the store's where it is known
        # (a tombstone is its default).
        set msgsMine [dict get $mineOf messages_from_strangers]
        set msgsTheirs ""
        if {"messages_from_strangers" ni $dark} {
            set me [$T own_get ${::tacky_privacy::PREFIX}messages_from_strangers]
            if {$me ne ""} {
                set msgsTheirs [if {[dict get $me del]} {string cat "0"} else {string trim [dict get $me value]}]
                if {$msgsTheirs ni {0 1}} { set msgsTheirs "" }
            }
        }
        foreach key $keys {
            set mine [dict get $mineOf $key]
            set chose [dict get $choseOf $key]
            set e [expr {$key in $dark ? "" : [$T own_get $::tacky_privacy::PREFIX$key]}]
            set held [expr {$e ne ""}]
            set theirs ""
            if {$held && ![dict get $e del]} {
                set theirs [string trim [dict get $e value]]
                if {$theirs ni {0 1}} { set held 0 }
            }
            if {!$chose} {
                if {!$local && $held && $theirs ne [$self Own $key]} {
                    $self Write $key $theirs [dict get $e dev]
                    lappend taken $key
                }
                continue
            }
            set rMine [Rank $key $mine $msgsMine]
            set rTheirs [Rank $key $theirs $msgsTheirs]
            set win $mine
            set rWin $rMine
            if {!$local && $held && $rTheirs <= $rMine} {
                set win $theirs
                set rWin $rTheirs
            }
            # Over an unknown bucket only the private value itself, never an
            # unset that follows another key.
            if {!$local && !($held && $win eq $theirs)
                    && ($key ni $dark || [Rank $key $win] == 0)} {
                $self Put $key $win
            }
            if {$win ne [$self Own $key] || $rWin != $rMine} {
                if {$rWin != $rMine} {
                    $self Write $key $win [dict get $e dev]
                } else {
                    set Applying 1
                    try { $client setting put $key $win } finally { set Applying 0 }
                }
            }
        }
        # The mark comes last, so every value chosen here is the account's
        # before the installation stops deciding. Where it fails, a value
        # taken above is set back to unset: at the next session's read it
        # must not count as this device's own choice (Chose), which could
        # put it back over a change made on a verified device since.
        if {[catch {$client sync mark_moved verified $::tacky_privacy::TYPE} err]} {
            foreach key $taken {
                set Applying 1
                try { catch {$client setting put $key ""} } finally { set Applying 0 }
            }
            jlog inform "privacy: not marked joined, tried again at the next session: $err"
            return
        }
        $self MarkDevice
        jlog debug "privacy: the choices are the account's now[expr {$local ? " (this device keeps its own)" : ""}]"
    }

    # -- the host's view ----------------------------------------------------

    # PrivacyStatus: whether this device follows the account's values, and
    # the devices that said whether they do.
    method status {} {
        set devices {}
        set T [$self Tier]
        if {$T ne ""} {
            foreach {key e} [$T own_list $::tacky_privacy::DEVICE_PREFIX] {
                set dev [string range $key [string length $::tacky_privacy::DEVICE_PREFIX] end]
                if {![string is entier -strict $dev]} continue
                set local 0
                if {![catch {::tacky::core::json::parse [dict get $e value]} v] && ![catch {dict size $v}]} {
                    set local [expr {[dict getdef $v local false] eq "true"}]
                }
                lappend devices [dict create dev $dev local $local]
            }
        }
        set values [dict create]
        set sources [dict create]
        foreach key [dict keys $::tacky_privacy::KEYS] {
            dict set values $key [tacky_privacy_effective $client $key]
            dict set sources $key [tacky_privacy_source $client $key]
        }
        dict create joined [$self Moved] local [$self Local] devices $devices \
            values $values sources $sources
    }
}
