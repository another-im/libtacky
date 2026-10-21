# tacky_autofetch - the hosts whose files a host fetches without asking:
# the user's whitelist. The user (2026-10-11): "We should have whitelist of
# servers to download, and using right click - we can check smth like auto
# download from server.name.tld - and then all inbound pictures from this
# server will be auto downloaded", then "For all files which size do not
# exceed the client's limit. List should sync across device. But size limit
# won't. Only whitelist."
#
# One list for the installation, over every account at once, as the
# hosts' other automatic-fetch settings are the installation's: a host
# name each, lowercase, in the order added. What a host does with it is
# the host's: a file whose URL names a listed host, exactly, is fetched
# without asking as long as it is no larger than that host's own size
# limit, which stays on each device and is no part of this list. A host
# name is the DNS name or address a URL carries (`files.example.org`,
# `192.0.2.7`): letters, digits, hyphens and dots, at most 253 of them, no
# empty label, a trailing dot dropped. A subdomain is no part of its
# parent: each host is added on its own.
#
# Persistence: the list is the installation setting autofetch_hosts, as
# the XML the PEP item carries once opened, and autofetch_hosts_ts its
# stamp (microseconds, the last change's, here or on the device that made
# it):
#   <hosts xmlns='urn:tacky:autofetch:0'>
#     <host name='files.example.org'/>...
#   </hosts>
# The stamp decides between devices: the newer list wins whole, an equal
# one is ours (last writer wins, as the tags list).
#
# Sync is a synced list of pte_seal.tcl's on every account, declared by
# file.tcl, as the tags' is: each account's private PEP node
# urn:tacky:autofetch:0 holds the whole list in one item, sealed to the
# account's own devices and signed by the publishing one, so the server can
# neither read it nor plant a host of its own; a list is read only when
# this device or another of ours the user verified signed it (pte_seal
# -signer verified), so a device the server added to our OMEMO device list
# under blind trust cannot plant one either; the lists register here
# (attach) and are told to publish when the list changes. A
# newer list read from any account's node is applied here (applyRemote)
# and passed on to the other accounts' nodes. Without an OMEMO identity the
# list stays on this device.
#
# Verbs (process-wide, no -acc):
#   tacky autofetch hosts            -> list of host names
#   tacky autofetch add -host H      -> the list
#   tacky autofetch remove -host H   -> the list
# Event:
#   autofetch <Changed> -hosts {...} the list changed, here or elsewhere

snit::type tacky_autofetch {
    option -owner -readonly yes

    typevariable NS urn:tacky:autofetch:0
    typevariable HOSTS_KEY autofetch_hosts
    typevariable TS_KEY autofetch_hosts_ts

    variable backend
    # The host names, as added.
    variable Hosts {}
    # The list's stamp, microseconds; 0 for a list never written.
    variable Ts 0
    # The synced host list of every live account (attach/detach; file.tcl).
    variable Agents {}

    constructor args {
        $self configurelist $args
        set backend $options(-owner)
        $self Load
    }

    # -- the list -------------------------------------------------------

    tackymethod hosts {args} {
        return $Hosts
    }

    tackymethod add {args} {
        set host [HostArg add $args]
        if {$host ni $Hosts} {
            lappend Hosts $host
            $self Changed
        }
        return $Hosts
    }

    tackymethod remove {args} {
        set host [HostArg remove $args]
        set at [lsearch -exact $Hosts $host]
        if {$at >= 0} {
            set Hosts [lreplace $Hosts $at $at]
            $self Changed
        }
        return $Hosts
    }

    proc HostArg {verb opts} {
        if {![dict exists $opts -host] || [string trim [dict get $opts -host]] eq ""} {
            error "autofetch $verb needs -host"
        }
        set raw [dict get $opts -host]
        set host [Norm $raw]
        if {$host eq ""} { error "autofetch $verb: \"$raw\" is no host name" }
        return $host
    }

    # The host name as the list keeps it, or "" for what is none: trimmed,
    # lowercase, without a trailing dot; letters, digits, hyphens and dots,
    # no empty label, at most 253 characters.
    proc Norm {host} {
        set host [string tolower [string trim $host]]
        regsub {\.$} $host {} host
        if {$host eq "" || [string length $host] > 253
                || ![regexp {^[a-z0-9-]+(\.[a-z0-9-]+)*$} $host]} {
            return ""
        }
        return $host
    }

    # -- persistence and sync -------------------------------------------

    # The installation setting $key, "" when unset or unreadable (a store
    # not open yet answers an error, which reads as nothing kept).
    method Setting {key} {
        if {[catch {$backend setting get -key $key} v]} { return "" }
        return $v
    }

    method Load {} {
        set Hosts {}
        set Ts 0
        set ts [$self Setting $TS_KEY]
        if {[string is entier -strict $ts] && $ts > 0} { set Ts $ts }
        set xml [$self Setting $HOSTS_KEY]
        if {$xml ne "" && ![catch {Parse $xml} list]} { set Hosts $list }
    }

    method Save {} {
        $backend setting set -key $HOSTS_KEY -value [$self Serialize]
        $backend setting set -key $TS_KEY -value $Ts
    }

    # A change made here: a fresh stamp, saved, announced, published by
    # every account.
    method Changed {} {
        set now [clock microseconds]
        set Ts [expr {$now > $Ts ? $now : $Ts + 1}]
        $self Save
        $self Emit
        $self Publish ""
    }

    method Emit {} {
        $backend emit autofetch <Changed> -hosts $Hosts
    }

    # The list's stamp, for an agent to tell an older item from a newer.
    method ts {} { return $Ts }

    # {ts xml}: what an agent publishes.
    method snapshot {} {
        return [list $Ts [$self Serialize]]
    }

    method attach {agent} {
        if {$agent ni $Agents} { lappend Agents $agent }
    }

    method detach {agent} {
        set at [lsearch -exact $Agents $agent]
        if {$at >= 0} { set Agents [lreplace $Agents $at $at] }
    }

    # Every account's node but $except's takes the list.
    method Publish {except} {
        foreach agent $Agents {
            if {$agent eq $except} continue
            catch {$agent publish}
        }
    }

    # A list read from account $from's node, stamped $ts: applied when it is
    # newer than ours, whole, and passed on to the other accounts. 1 when
    # applied, 0 for one not newer; an error for XML that is no host list.
    method applyRemote {ts xml from} {
        if {![string is entier -strict $ts] || $ts <= $Ts} { return 0 }
        set list [Parse $xml]
        set Hosts $list
        set Ts $ts
        $self Save
        $self Emit
        $self Publish $from
        return 1
    }

    # The list as the item carries it (the module header).
    method Serialize {} {
        set hosts $Hosts
        return [::tacky::core::xml::write [j hosts -ns $NS {
            foreach h $hosts { j host -name $h }
        }]]
    }

    # The host names in $xml; an error when it is no <hosts/> of ours. A
    # name that is no host name is left out, a repeated one kept once.
    proc Parse {xml} {
        set node [::tacky::core::xml::parse $xml]
        if {[dict get $node tag] ne "hosts" || [dict get $node ns] ne $NS} {
            error "not a host list"
        }
        set out {}
        xsearch $node host -script hostNode {
            set h [Norm [xsearch $hostNode -get @name]]
            if {$h ne "" && $h ni $out} { lappend out $h }
        }
        return $out
    }
}
