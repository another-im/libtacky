if 0 {
    tacky_calls_category - XEP-0507 on a call: whether a video shows a
    camera or a screen, ours and the peer's. The categories themselves are
    jinglecategory.tcl's.

    XEP-0507 Jingle Content Category (since 1.2.0).

    set_screen_share marks the call's video contents with their category
    (calls/jinglecategory.tcl: slides for a shared screen, speaker for
    the camera) in a description-info naming each content, its RTP
    <description media='video'/> carrying only the <category/> (XEP-0166
    7.2.5's informational payload; XEP-0507 defines no exchange of its
    own, and our session-initiate and session-accept carry none, a video
    with no category being the camera), and tells <ScreenShare> for us.
    The pixels are the host's to switch (its capture into the same
    track), but where the backend captures the screen (set_video -source
    screen) -enabled 0 ends that capture too, our video off (since 1.5.0):
    nobody is told a share is over while it goes on. The peer's categories,
    in its session-initiate or session-accept (NotePeerCategory) or a
    description-info (HandleDescriptionInfo), are CallRow.category and a
    change of them <ScreenShare> for the peer. Nothing is advertised:
    XEP-0507 defines no feature.
}

tacky::type tacky_calls_category {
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

    method set_screen_share {args} {
        set sid [$calls SessionFor set_screen_share [dict get $args -sid]]
        set on [expr {[string is true -strict [dict get $args -enabled]] ? 1 : 0}]
        if {[$record get $sid share]} {
            if {!$on} { $calls ScreenStop $sid }
            return
        }
        if {$on && [$record get $sid vsource] ne "screen" && ![$record get $sid screen]
                && [$calls ScreenBeside $sid]} {
            $calls ScreenStart $sid [dict getdef $args -parent_window ""]
            return
        }
        if {!$on && [$record get $sid vsource] eq "screen" && [$calls can ownsPc]} {
            $calls EndShare $sid
            return
        }
        set refs [$calls ContentsOf $sid video]
        if {![llength $refs]} { error "set_screen_share: call $sid has no video" }
        if {[$record get $sid screen] == $on} return
        $record set $sid screen $on
        set names [jinglecategory::for_content [expr {$on ? "screen" : "camera"}]]
        set jingle [j jingle -ns $::tacky_jingle::NS_JINGLE {
            foreach {name creator} $refs {
                j content -creator $creator -name $name {
                    j description -ns $::tacky_jingle::NS_RTP -media video {
                        foreach n [jinglecategory::nodes $names] { j #as-is $n }
                    }
                }
            }
        }]
        set jingle [jingle_action $jingle description-info $sid]
        # Through the seam: a Matrix call's driver has no form for it, and
        # the gateway's JID is no Jingle peer.
        $calls SendJingle $sid $jingle
        $client emit calls <ScreenShare> -sid $sid -jid [jid bare [$client cget -jid]] -enabled $on
        return
    }

    # CallRow.category: what the peer's video shows, on a call with video.
    method CategoryField {sid call} {
        set video 0
        dict for {name c} [dict get $call contents] {
            if {[dict get $c media] eq "video" && ![dict get $c removed]
                    && [dict getdef $c screen ""] eq ""} { set video 1; break }
        }
        if {!$video} { return {} }
        list category [expr {[dict get $call peer_category] eq "screen" ? "screen" : "camera"}]
    }

    # The categories the peer's video descriptions in $jingle carry: screen
    # when one is slides, camera for speaker or main, "" when none says.
    proc PeerVideoCategory {jingle} {
        set out ""
        foreach {- c} [jingle_contents $jingle] {
            foreach d [xsearch $c description -ns $::tacky_jingle::NS_RTP] {
                if {[xsearch $d -get @media] ne "video"} continue
                set k [jinglecategory::content [jinglecategory::parse $d]]
                if {$k eq "screen"} { return screen }
                if {$k ne ""} { set out $k }
            }
        }
        return $out
    }

    # Only the call's peer's: a session-initiate is read here after its
    # handler, which may have refused it (a third party naming our sid).
    method NotePeerCategory {sid jingle from} {
        if {![$calls PeerMatches $sid $from]} return
        set k [PeerVideoCategory [$calls WithoutScreens $sid $jingle]]
        if {$k eq ""} return
        $self SetPeerCategory $sid $k
    }

    method SetPeerCategory {sid k} {
        set was [expr {[$record get $sid peer_category] eq "screen"}]
        $record set $sid peer_category $k
        set now [expr {$k eq "screen"}]
        if {$now != $was} {
            $client emit calls <ScreenShare> -sid $sid \
                -jid [jid bare [$record get $sid peer]] -enabled $now
        }
    }

    # A description-info: the peer's categories, when that is all it says
    # (every content's description a video one carrying nothing but
    # <category/>); anything else is not understood (XEP-0166 7.2.5).
    method HandleDescriptionInfo {stanza jingle sid from} {
        set ok 0
        foreach {- c} [jingle_contents $jingle] {
            set d [lindex [xsearch $c description -ns $::tacky_jingle::NS_RTP] 0]
            if {$d eq "" || [xsearch $d -get @media] ne "video"} { set ok 0; break }
            set others [lmap k [dict get $d children] {
                if {[dict get $k ns] eq $::jinglecategory::NS} continue
                set k
            }]
            if {[llength $others] || ![llength [jinglecategory::parse $d]]} { set ok 0; break }
            set ok 1
        }
        if {!$ok} {
            $calls IqError $stanza unsupported-info
            return
        }
        $calls AckIq $stanza
        set jingle [$calls WithoutScreens $sid $jingle]
        if {[xsearch $jingle content] eq ""} return
        $self SetPeerCategory $sid [PeerVideoCategory $jingle]
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_category { namespace path [list ::tacky_calls {*}[namespace path]] }
