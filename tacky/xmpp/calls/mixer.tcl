if 0 {
    tacky_calls_mixer - XEP-0298 on a call: what its mixer says of who is in
    it. The documents themselves are coin.tcl's.

    XEP-0298 Coin (since 1.2.0).

    A call's peer that mixes it says so with <conference-info
    xmlns='urn:xmpp:coin:1' isfocus='true'/> in its session-initiate,
    session-accept or a session-info (OnFocus), and sends RFC 4575
    conference-info documents in IQ sets, with or without a <jingle sid/>
    naming the session (OnConferenceIq). A document is taken only from the
    call's peer, the one its sid names or else its one call with that
    peer; it is merged by version into the call's ConferenceInfo (state
    full replaces it, partial updates users and their endpoints by
    entity, a user or endpoint state deleted removes it, a document state
    deleted empties it; an older or equal version is ignored), answered by
    conference_info and told as <ConferenceInfo>. A user whose entity is
    no xmpp:, sip:, sips: or tel: URI is dropped by coin::parse_info;
    whose a URI is stays the mixer's word, not verified.
    urn:xmpp:coin:1 is advertised; we mix
    nothing ourselves (group calls are XEP-0272 Muji).
}

tacky::type tacky_calls_mixer {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls
    variable record

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
        set record $calls.record
    }

    destructor { cancel_instance_timers $selfns }

    method OnFocus {sid from jingleNode} {
        if {![$calls PeerMatches $sid $from]} return
        set f [coin::parse_focus $jingleNode]
        if {$f eq ""} return
        if {[$record get $sid focus] == $f} return
        $record set $sid focus $f
        $client emit calls <ConferenceInfo> -sid $sid -info [$self ConferenceOf $sid]
    }

    method OnConferenceIq {stanza} {
        set from [xsearch $stanza -get @from]
        set sid [xsearch $stanza jingle -ns $::tacky_jingle::NS_JINGLE -get @sid]
        if {$sid eq ""} {
            set found {}
            dict for {s call} [$record all] {
                if {[$calls PeerMatches $s $from]} { lappend found $s }
            }
            if {[llength $found] == 1} { set sid [lindex $found 0] }
        }
        if {$sid eq "" || ![$calls PeerMatches $sid $from]} {
            $calls IqError $stanza unknown-session
            return
        }
        set doc [coin::parse_info $stanza]
        if {$doc eq ""} {
            $calls IqError $stanza bad-request
            return
        }
        $calls AckIq $stanza
        if {[$self MergeConference $sid $doc]} {
            $client emit calls <ConferenceInfo> -sid $sid -info [$self ConferenceOf $sid]
        }
    }

    # Merge a parsed document into the call's; 1 when it changed anything.
    method MergeConference {sid doc} {
        set cur [$record get $sid conference]
        set v [dict get $doc version]
        if {$cur ne "" && [::tacky::xmpp::isint $v]
                && [::tacky::xmpp::isint [dict get $cur version]]
                && $v <= [dict get $cur version]} {
            return 0
        }
        switch -- [dict get $doc state] {
            deleted {
                set new [dict replace $doc users {}]
            }
            partial {
                if {$cur eq ""} {
                    set new [dict replace $doc state full]
                    dict set new users [lmap u [dict get $doc users] {
                        if {[dict get $u state] eq "deleted"} continue
                        set u
                    }]
                } else {
                    set new $cur
                    foreach k {entity version subject display user_count} {
                        if {[dict get $doc $k] ne ""} { dict set new $k [dict get $doc $k] }
                    }
                    dict set new users [coin_merge_list [dict get $cur users] \
                        [dict get $doc users] user]
                }
            }
            default {
                set new [dict replace $doc users [lmap u [dict get $doc users] {
                    if {[dict get $u state] eq "deleted"} continue
                    set u
                }]]
            }
        }
        $record set $sid conference $new
        return 1
    }

    # The call's ConferenceInfo as the wire answers it.
    method ConferenceOf {sid} {
        set c [$record get $sid conference]
        set out [dict create focus [$record get $sid focus] users {}]
        if {$c eq ""} { return $out }
        dict set out entity [dict get $c entity]
        dict set out subject [dict get $c subject]
        foreach k {version user_count} {
            if {[::tacky::xmpp::isint [dict get $c $k]]} { dict set out $k [dict get $c $k] }
        }
        dict set out users [lmap u [dict get $c users] {
            dict create entity [dict get $u entity] display [dict get $u display] \
                endpoints [lmap ep [dict get $u endpoints] {
                    dict create entity [dict get $ep entity] display [dict get $ep display] \
                        status [dict get $ep status] \
                        media [lmap m [dict get $ep media] {
                            dict create id [dict get $m id] type [dict get $m type] \
                                display [dict get $m display] status [dict get $m status]
                        }]
                }]
        }]
        return $out
    }

    method conference_info {args} {
        set sid [dict get $args -sid]
        if {![$record has $sid]} { error "conference_info: no such call $sid" }
        $self ConferenceOf $sid
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_mixer { namespace path [list ::tacky_calls {*}[namespace path]] }
