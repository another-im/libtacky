# What an address is, before anything is done with it (`roster identify`,
# since 1.3.0-rc7): a person on a server that answers, someone on a
# gateway, a room or channel, a server or component, an address whose
# server cannot be reached, or no address at all. The roster module asks;
# the procs here only read the answers.
#
# Two XEP-0030 disco#info answers decide it, both through the account's own
# server (its s2s reaches the other side, so the account's proxy and Tor
# hold as for every stanza, and nothing else is contacted): the domain's,
# and for an address with a localpart the bare JID's, asked at once.
#
#   the address does not parse        invalid      (jid why's words; also
#                                                  a domain no DNS name or
#                                                  IP literal spells)
#   the domain's answer is
#     remote-server-not-found or
#     remote-server-timeout (ours too) unreachable  the server's condition
#   jid-malformed from the server     invalid
#   no localpart                      service      the domain's identity;
#                                                  protocol muc, mux or mix
#                                                  for a room service
#   the bare JID names a conference   room         protocol muc, mux (the
#                                                  #room or #channel form,
#                                                  or a MUX service) or mix
#                                                  (conference/mix: told
#                                                  so a host does not try
#                                                  a MUC join; MIX itself
#                                                  is parked for 2.0)
#   a localpart on a room service     room         exists 0: no such room
#                                                  (yet)
#   a localpart on a gateway          gateway      the gateway's JID and type
#   anything else                     user         a person on a server that
#                                                  answers; whether the
#                                                  account exists is not
#                                                  known (servers answer
#                                                  the same for a stranger
#                                                  and for nobody)
#
# Reply (AddressIdentity): {kind jid protocol category type name gateway
# exists mux_room reason text}, every field always there ("" or 0).

namespace eval ::tacky::identify {
    variable NS_INFO http://jabber.org/protocol/disco#info
    variable NS_MUX https://ns.another.im/mux/0
    variable NS_MIX urn:xmpp:mix:core:1
    variable NS_MUC http://jabber.org/protocol/muc
    # The conditions that say the address's server is not there for us.
    variable UNREACHABLE {remote-server-not-found remote-server-timeout}
}

# A fresh answer, every field at its empty value.
proc ::tacky::identify::answer {kind args} {
    dict merge [dict create kind $kind jid "" protocol "" category "" type "" \
        name "" gateway "" exists 0 mux_room "" reason "" text ""] $args
}

# The address typed, pasted or read from a link, as the bare JID to ask
# about: {jid BARE} or {error WORDS}. Outer white space is dropped (what a
# field or a paste carries along), an xmpp: URI is its path (RFC 5122; the
# query is the host's to read), a resource is let go. What is left must be
# a JID we may write (jid why) whose domain is a DNS name or an IP literal.
proc ::tacky::identify::parse {address} {
    set text [string trim $address]
    if {$text eq ""} { return {error "the address is empty"} }
    if {[regexp -nocase {^xmpp:} $text]} {
        if {[catch {::tacky::XmppUri $text} uri]} { return [list error $uri] }
        set text [dict get $uri jid]
        if {$text eq ""} { return {error "the link names no address"} }
    }
    if {[regexp {\s} $text]} { return {error "an address holds no space"} }
    if {[string index $text 0] eq "@"} { return {error "the address has an empty name before the @"} }
    if {![jid valid $text]} {
        set why [jid why $text]
        if {$why eq ""} { set why "it is not an address" }
        return [list error $why]
    }
    set why [jid why $text]
    if {$why ne ""} { return [list error $why] }
    set domain [jid domain $text]
    set why [DomainWhy $domain]
    if {$why ne ""} { return [list error $why] }
    if {[catch {jid norm [jid bare $text]} bare]} { return [list error $bare] }
    return [list jid $bare]
}

# Why a domain is no name a server could have, "" when it may be one: an IP
# literal, or labels of at most 63 bytes (RFC 1035 2.3.4), none empty and
# none starting or ending with a hyphen (RFC 5891 4.2.3.1), the whole at
# most 253 bytes. A label of other letters is IDNA's to judge, the server's.
proc ::tacky::identify::DomainWhy {domain} {
    if {[regexp {^\[[0-9A-Fa-f:.]+\]$} $domain]} { return "" }
    if {[regexp {^\d{1,3}(\.\d{1,3}){3}$} $domain]} { return "" }
    set d [string trimright $domain .]
    if {$d eq ""} { return "the address has no server" }
    if {[string length [encoding convertto utf-8 $d]] > 253} { return "the server's name is too long" }
    foreach label [split $d .] {
        if {$label eq ""} { return "the server's name has an empty part" }
        if {[string length [encoding convertto utf-8 $label]] > 63} {
            return "a part of the server's name is too long"
        }
        if {[string index $label 0] eq "-" || [string index $label end] eq "-"} {
            return "a part of the server's name starts or ends with a hyphen"
        }
        if {[regexp {[\x00-\x2c\x2e\x2f\x3a-\x40\x5b-\x60\x7b-\x7f]} $label]} {
            return "the server's name holds a character no name has"
        }
    }
    return ""
}

# An answer's identities, {category type name} each, and features: "" for an
# error or no answer.
proc ::tacky::identify::Info {stanza} {
    variable NS_INFO
    if {$stanza eq "" || [xsearch $stanza -get @type] ne "result"} {
        return [dict create ids {} features {}]
    }
    set query [lindex [xsearch $stanza query -ns $NS_INFO] 0]
    if {$query eq ""} { return [dict create ids {} features {}] }
    set ids {}
    foreach i [xsearch $query identity] {
        set a [dict get $i attrs]
        lappend ids [list [dict getdef $a category ""] [dict getdef $a type ""] [dict getdef $a name ""]]
    }
    dict create ids $ids features [lsort -unique [xsearch $query feature -gather @var]]
}

# The first identity of category $cat (and type $type when given), or "".
proc ::tacky::identify::Identity {ids cat {type ""}} {
    foreach i $ids {
        if {[lindex $i 0] eq $cat && ($type eq "" || [lindex $i 1] eq $type)} { return $i }
    }
    return ""
}

# Which room service a domain's answer names, "" for none: mux (it
# advertises https://ns.another.im/mux/0), mix (conference/mix or the MIX
# feature) or muc (conference/text, or the MUC feature beside a conference
# identity). A server's or a gateway's own identity speaks first: a server
# that also hosts rooms at its own domain, or a gateway that also carries
# its network's groups as rooms, is still where people are.
proc ::tacky::identify::ServiceProtocol {info} {
    variable NS_MUX
    variable NS_MIX
    variable NS_MUC
    set ids [dict get $info ids]
    set features [dict get $info features]
    if {[Identity $ids server] ne "" || [Identity $ids gateway] ne ""} { return "" }
    if {$NS_MUX in $features} { return mux }
    if {[Identity $ids conference mix] ne "" || $NS_MIX in $features} { return mix }
    if {[Identity $ids conference text] ne ""} { return muc }
    if {[Identity $ids conference] ne "" && $NS_MUC in $features} { return muc }
    return ""
}

# A stanza's error condition and words, or "" for a result.
proc ::tacky::identify::Error {stanza} {
    if {$stanza eq "" || [xsearch $stanza -get @type] ne "error"} { return "" }
    stanza_error $stanza
}

# The verdict on $bare from the domain's disco#info answer and, for an
# address with a localpart, the bare JID's ("" when not asked).
proc ::tacky::identify::classify {bare domainStanza {bareStanza ""}} {
    variable UNREACHABLE
    variable NS_MUX
    set local [jid username $bare]
    set derr [Error $domainStanza]
    set berr [Error $bareStanza]
    foreach e [list $derr $berr] {
        if {$e ne "" && [dict get $e condition] eq "jid-malformed"} {
            return [answer invalid reason jid-malformed \
                text [if {[dict get $e text] ne ""} {dict get $e text} else {string cat "the server refused the address"}]]
        }
    }
    if {$derr ne "" && [dict get $derr condition] in $UNREACHABLE} {
        return [answer unreachable jid $bare reason [dict get $derr condition] text [dict get $derr text]]
    }
    set dinfo [Info $domainStanza]
    set dids [dict get $dinfo ids]
    set svc [ServiceProtocol $dinfo]
    set gw [Identity $dids gateway]
    if {$local eq ""} {
        set main $gw
        if {$main eq ""} { set main [Identity $dids server] }
        if {$main eq "" && $svc ne ""} { set main [Identity $dids conference] }
        if {$main eq ""} { set main [lindex $dids 0] }
        lassign $main cat type name
        return [answer service jid $bare protocol $svc category $cat type $type name $name]
    }
    set binfo [Info $bareStanza]
    set conf [Identity [dict get $binfo ids] conference]
    if {$conf ne ""} {
        lassign $conf cat type name
        set protocol muc
        set muxRoom ""
        set mi [::tacky::mux::room_info $bare $bareStanza]
        if {$mi ne "" && [dict get $mi is_room]} {
            set protocol mux
            set muxRoom $bare
        } elseif {$mi ne "" && [dict exists $mi channel]} {
            set protocol mux
            set muxRoom [jid norm [dict get $mi channel room]]
        } elseif {$svc eq "mux" || $NS_MUX in [dict get $binfo features]} {
            set protocol mux
        } elseif {$type eq "mix" || $svc eq "mix"} {
            set protocol mix
        }
        return [answer room jid $bare protocol $protocol category $cat type $type \
            name $name exists 1 mux_room $muxRoom]
    }
    if {$svc ne ""} {
        # No room answered at a room service: none of that name (yet).
        lassign [Identity $dids conference] cat type
        return [answer room jid $bare protocol $svc category $cat type $type exists 0 \
            reason [if {$berr eq ""} {string cat ""} else {dict get $berr condition}]]
    }
    if {$gw ne ""} {
        lassign $gw cat type name
        return [answer gateway jid $bare category $cat type $type name $name \
            gateway [jid domain $bare]]
    }
    return [answer user jid $bare]
}
