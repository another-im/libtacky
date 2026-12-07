# Frame E2EE on the host and remote backends (since 1.3.0): the frame
# transform and key ring verbs of tacky::media, what they tell the app (a mock
# host) and the page (a mock page), the states coming back, and the
# backend-neutral driver tacky::media::e2ee over both modes with a stub
# cryptor in place of the library's own.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::media
package require tacky::media::host
package require tacky::media::remote
package require tacky::media::e2ee

proc fe_host {args} { lappend ::fe_host $args }
proc fe_page {args} { lappend ::fe_page $args }
proc fe_pc {ev} { lappend ::fe_events $ev }
proc fe_onstate {args} { lappend ::fe_states $args }

# The library's cryptor as the transform mode sees it: every call recorded,
# `transform` answering two addresses.
proc fe_cryptor {verb args} {
    lappend ::fe_crypt [list $verb {*}$args]
    if {$verb eq "transform"} { return {140000000001 140000000002} }
    return
}

set ::fe_key [string repeat \x2a 32]

proc fe_reset {} {
    set ::fe_host {}
    set ::fe_page {}
    set ::fe_events {}
    set ::fe_states {}
    set ::fe_crypt {}
}

proc fe_host_setup {modes} {
    set ::fe_was [::tacky::media backend]
    fe_reset
    ::tacky::media open host -emit fe_host -frame-e2ee $modes
    ::tacky::media createPeer p1 -command fe_pc
    set ::fe_host {}
}

proc fe_page_setup {modes} {
    set ::fe_was [::tacky::media backend]
    fe_reset
    ::tacky::media open remote -frame-e2ee $modes
    ::tacky::media createPeer p1 -command fe_pc -sid rtc-1 -emit fe_page
}

proc fe_cleanup {} {
    foreach s [::tacky::media::e2ee::sessions] { ::tacky::media::e2ee::close $s }
    ::tacky::media close
    if {$::fe_was ne ""} { ::tacky::media open $::fe_was }
}

proc fe_host_send {args} {
    ::tacky::media::host::event [dict create pc p1 {*}$args]
}

# -- capabilities -----------------------------------------------------------

test frame-e2ee-host-declares-what-it-was-opened-with \
    {-frame-e2ee names the modes; an app that said nothing has neither} -body {
        set out {}
        foreach modes {{} cryptor transform {cryptor transform}} {
            fe_host_setup $modes
            lappend out [::tacky::media capability frameCryptor] \
                [::tacky::media capability frameTransform]
            fe_cleanup
        }
        set out
    } -result {0 0 1 0 0 1 1 1}

test frame-e2ee-page-declares-what-it-was-opened-with \
    {the page's -frame-e2ee works as the app's} -body {
        fe_page_setup cryptor
        list [::tacky::media capability frameCryptor] [::tacky::media capability frameTransform]
    } -cleanup fe_cleanup -result {1 0}

test frame-e2ee-unknown-mode-refused {a mode neither backend knows is an open error} -body {
    set ::fe_was [::tacky::media backend]
    list [catch {::tacky::media open host -emit fe_host -frame-e2ee sframe} err] $err
} -cleanup {
    if {$::fe_was ne ""} { ::tacky::media open $::fe_was }
} -result {1 {host media backend: -frame-e2ee takes transform and cryptor, not sframe}}

test frame-e2ee-verbs-need-the-capability {a backend without it throws, naming the flag} -body {
    fe_host_setup {}
    list [catch {::tacky::media openKeyRing r1} e1] $e1 \
        [catch {::tacky::media setFrameTransform p1 -fn 1 -ctx 2} e2] $e2 $::fe_host
} -cleanup fe_cleanup -result {1 {openKeyRing: the host media backend has no frameCryptor} 1 {setFrameTransform: the host media backend has no frameTransform} {}}

# -- the app: commands out --------------------------------------------------

test frame-e2ee-host-transform-goes-out {setFrameTransform names the pc and both addresses} -body {
    fe_host_setup transform
    ::tacky::media setFrameTransform p1 -fn 140000000001 -ctx 140000000002
    ::tacky::media setFrameTransform p1 -fn 0 -ctx 99
    set ::fe_host
} -cleanup fe_cleanup -result {{-op setFrameTransform -pc p1 -fn 140000000001 -ctx 140000000002} {-op setFrameTransform -pc p1 -fn 0 -ctx 0}}

test frame-e2ee-transform-address-checked {an address is a non-negative decimal integer} -body {
    fe_host_setup transform
    list [catch {::tacky::media setFrameTransform p1 -fn 0x10 -ctx 1} err] $err $::fe_host
} -cleanup fe_cleanup -result {1 {setFrameTransform: -fn must be an address (a decimal integer), not 0x10} {}}

test frame-e2ee-host-key-ring-goes-out \
    {the ring opens with LiveKit's parameters, keys go base64, the index and ratchet by participant} -body {
        fe_host_setup cryptor
        ::tacky::media openKeyRing call1
        ::tacky::media setFrameKey call1 -participant @ann:hs:DEV -index 3 -key $::fe_key
        ::tacky::media setFrameKeyIndex call1 -participant @ann:hs:DEV -index 3
        ::tacky::media ratchetFrameKey call1 -participant @bob:hs:DEV -index 0
        ::tacky::media setSifTrailer call1 -trailer "SIF"
        ::tacky::media closeKeyRing call1
        ::tacky::media closeKeyRing call1
        set ::fe_host
    } -cleanup fe_cleanup -result [list \
        {-op openKeyRing -ring call1 -keyDerivation HKDF -ratchetSalt LKFrameEncryptionKey -ratchetWindowSize 8 -failureTolerance 10 -keyRingSize 256 -sharedKey 0} \
        [list -op setFrameKey -ring call1 -participant @ann:hs:DEV -index 3 -key [binary encode base64 [string repeat * 32]]] \
        {-op setFrameKeyIndex -ring call1 -participant @ann:hs:DEV -index 3} \
        {-op ratchetFrameKey -ring call1 -participant @bob:hs:DEV -index 0} \
        {-op setSifTrailer -ring call1 -trailer U0lG} \
        {-op closeKeyRing -ring call1}]

test frame-e2ee-key-checks {a key is 32 bytes, an index 0..255, a ring open, a participant named} -body {
    fe_host_setup cryptor
    ::tacky::media openKeyRing call1
    set ::fe_host {}
    set out {}
    foreach args [list \
            [list call1 -participant a -index 0 -key short] \
            [list call1 -participant a -index 256 -key $::fe_key] \
            [list call1 -participant "" -index 0 -key $::fe_key] \
            [list nosuch -participant a -index 0 -key $::fe_key]] {
        catch {::tacky::media setFrameKey {*}$args} err
        lappend out $err
    }
    lappend out $::fe_host
} -cleanup fe_cleanup -result {{setFrameKey: -key must be 32 bytes} {setFrameKey: -index must be 0..255, not 256} {setFrameKey: -participant required} {setFrameKey: no key ring nosuch} {}}

test frame-e2ee-ring-options-checked {openKeyRing refuses a ring size past 256 and a ring open twice} -body {
    fe_host_setup cryptor
    set a [catch {::tacky::media openKeyRing r -key-ring-size 512} e1]
    ::tacky::media openKeyRing r -ratchet-window 10 -failure-tolerance -1
    set b [catch {::tacky::media openKeyRing r} e2]
    list $a $e1 $b $e2 [lindex $::fe_host 0]
} -cleanup fe_cleanup -result {1 {openKeyRing: -key-ring-size must be 1..256, not 512} 1 {openKeyRing: r is open} {-op openKeyRing -ring r -keyDerivation HKDF -ratchetSalt LKFrameEncryptionKey -ratchetWindowSize 10 -failureTolerance -1 -keyRingSize 256 -sharedKey 0}}

test frame-e2ee-host-cryptor-carries-the-mid \
    {a receiver's cryptor names the mid the app reported for the peer's track; ours is its handle} -body {
        fe_host_setup cryptor
        ::tacky::media openKeyRing call1
        fe_host_send type track track TR_7 kind video mid 3
        set ::fe_host {}
        ::tacky::media setFrameCryptor p1 TR_7 -ring call1 -participant bob -direction recv
        ::tacky::media setFrameCryptor p1 video -ring call1 -participant ann -direction send -enabled 0
        set ::fe_host
    } -cleanup fe_cleanup -result {{-op setFrameCryptor -pc p1 -track TR_7 -mid 3 -direction recv -ring call1 -participant bob -enabled 1} {-op setFrameCryptor -pc p1 -track video -mid video -direction send -ring call1 -participant ann -enabled 0}}

test frame-e2ee-cryptor-checks {a cryptor needs a pc, an open ring, a participant and a direction} -body {
    fe_host_setup cryptor
    ::tacky::media openKeyRing call1
    set ::fe_host {}
    set out {}
    foreach args {
        {nopc a -ring call1 -participant x -direction send}
        {p1 a -ring nope -participant x -direction send}
        {p1 a -ring call1 -direction send}
        {p1 a -ring call1 -participant x -direction both}
    } {
        catch {::tacky::media setFrameCryptor {*}$args} err
        lappend out $err
    }
    lappend out $::fe_host
} -cleanup fe_cleanup -result {{setFrameCryptor: no such pc nopc} {setFrameCryptor: no key ring nope} {setFrameCryptor: -participant required} {setFrameCryptor: -direction must be send or recv} {}}

# -- the app: states back ---------------------------------------------------

test frame-e2ee-host-state-reaches-the-pc {a cryptor's state reaches the pc's caller as it stands} -body {
    fe_host_setup cryptor
    fe_host_send type frameCryptorState track TR_7 participant bob state missingKey
    set ::fe_events
} -cleanup fe_cleanup -result {{pc p1 type frameCryptorState track TR_7 participant bob state missingKey}}

test frame-e2ee-host-state-checked \
    {a state LiveKit does not have, or one with no participant, is a non-fatal error} -body {
        fe_host_setup cryptor
        fe_host_send type frameCryptorState track TR_7 participant bob state broken
        fe_host_send type frameCryptorState track TR_7 state ok
        lmap ev $::fe_events { dict get $ev reason }
    } -cleanup fe_cleanup -result {{frameCryptorState state broken is not one of new, ok, encryptionFailed, decryptionFailed, missingKey, keyRatcheted, internalError} {frameCryptorState event has no participant}}

# -- the page ---------------------------------------------------------------

test frame-e2ee-page-ring-events \
    {the ring's events go out on its own emit, snake_case, the key base64} -body {
        fe_page_setup cryptor
        ::tacky::media openKeyRing call1 -emit fe_page
        ::tacky::media setFrameKey call1 -participant bob -index 1 -key $::fe_key
        ::tacky::media setFrameKeyIndex call1 -participant bob -index 1
        ::tacky::media ratchetFrameKey call1 -participant bob -index 1
        ::tacky::media setSifTrailer call1 -trailer "SIF"
        ::tacky::media closeKeyRing call1
        set ::fe_page
    } -cleanup fe_cleanup -result [list \
        {<MediaKeyRingOpen> -ring call1 -key_derivation HKDF -ratchet_salt LKFrameEncryptionKey -ratchet_window 8 -failure_tolerance 10 -key_ring_size 256} \
        [list <MediaFrameKey> -ring call1 -participant bob -index 1 -key [binary encode base64 [string repeat * 32]]] \
        {<MediaFrameKeyIndex> -ring call1 -participant bob -index 1} \
        {<MediaFrameRatchet> -ring call1 -participant bob -index 1} \
        {<MediaSifTrailer> -ring call1 -trailer U0lG} \
        {<MediaKeyRingClose> -ring call1}]

test frame-e2ee-page-ring-needs-emit {a ring on the page needs -emit and is not left open without} -body {
    fe_page_setup cryptor
    list [catch {::tacky::media openKeyRing call1} err] $err \
        [catch {::tacky::media setFrameKey call1 -participant b -index 0 -key $::fe_key} e2] $e2
} -cleanup fe_cleanup -result {1 {remote media backend: openKeyRing needs -emit} 1 {setFrameKey: no key ring call1}}

test frame-e2ee-page-cryptor-waits-for-the-pc \
    {a cryptor said of a pc the page has not opened follows its <MediaOpen>} -body {
        fe_page_setup cryptor
        ::tacky::media openKeyRing call1 -emit fe_page
        set ::fe_page {}
        ::tacky::media setFrameCryptor p1 audio -ring call1 -participant ann -direction send
        set before $::fe_page
        ::tacky::media setLocalDescription p1
        list $before $::fe_page
    } -cleanup fe_cleanup -result {{} {{<MediaOpen> -sid rtc-1 -role offer -video 0 -ice_servers {}} {<MediaFrameCryptor> -sid rtc-1 -track audio -mid audio -direction send -ring call1 -participant ann -enabled 1}}}

test frame-e2ee-page-cryptor-carries-the-room \
    {an open room pc's cryptor names the room as its other events do} -body {
        fe_page_setup cryptor
        ::tacky::media createPeer p2 -command fe_pc -sid rtc-2 -emit fe_page \
            -room hall@muc.example -participant hall@muc.example/bob
        ::tacky::media openKeyRing call1 -emit fe_page
        ::tacky::media setRemoteDescription p2 -sdp v=0 -type offer
        set ::fe_page {}
        ::tacky::media setFrameCryptor p2 TR_1 -ring call1 -participant bob -direction recv -mid 4
        set ::fe_page
    } -cleanup fe_cleanup -result {{<MediaFrameCryptor> -sid rtc-2 -room hall@muc.example -participant hall@muc.example/bob -track TR_1 -mid 4 -direction recv -ring call1 -participant bob -enabled 1}}

test frame-e2ee-page-transform-event {the page's transform names the pc's sid and both addresses} -body {
    fe_page_setup transform
    ::tacky::media setLocalDescription p1
    set ::fe_page {}
    ::tacky::media setFrameTransform p1 -fn 12 -ctx 65536
    set ::fe_page
} -cleanup fe_cleanup -result {{<MediaFrameTransform> -sid rtc-1 -fn 12 -ctx 65536}}

test frame-e2ee-page-report-finds-the-pc-by-sid \
    {frame_state reaches the pc created with that sid; another sid is dropped; a bad state throws} -body {
        fe_page_setup cryptor
        ::tacky::media::remote::frame_report rtc-1 TR_1 bob decryptionFailed
        ::tacky::media::remote::frame_report rtc-9 TR_1 bob ok
        list $::fe_events [catch {::tacky::media::remote::frame_report rtc-1 TR_1 bob nope} err] $err
    } -cleanup fe_cleanup -result {{{pc p1 type frameCryptorState track TR_1 participant bob state decryptionFailed}} 1 {frame_state: -state nope is not one of new, ok, encryptionFailed, decryptionFailed, missingKey, keyRatcheted, internalError}}

test frame-e2ee-page-close-closes-rings {closing the backend closes a ring still open} -body {
    fe_page_setup cryptor
    ::tacky::media openKeyRing call1 -emit fe_page
    set ::fe_page {}
    ::tacky::media close
    set ::fe_page
} -cleanup fe_cleanup -result {{<MediaKeyRingClose> -ring call1}}

# -- the driver ---------------------------------------------------------------

test frame-e2ee-driver-mode {transform with a cryptor and the capability, else cryptor, else none} -body {
    set out {}
    foreach modes {{cryptor transform} transform cryptor {}} {
        fe_host_setup $modes
        lappend out [::tacky::media::e2ee::mode -cryptor fe_cryptor] [::tacky::media::e2ee::mode]
        fe_cleanup
    }
    set out
} -result {transform cryptor transform {} cryptor cryptor {} {}}

test frame-e2ee-driver-neither-opens-nothing \
    {a backend with neither mode: open answers "" and nothing is sent} -body {
        fe_host_setup {}
        list [::tacky::media::e2ee::open call1 -self ann -cryptor fe_cryptor] \
            [::tacky::media::e2ee::sessions] $::fe_host $::fe_crypt
    } -cleanup fe_cleanup -result {{} {} {} {}}

test frame-e2ee-driver-cryptor-mode \
    {keys and bindings become the app's key ring commands; our sender is keyed as -self} -body {
        fe_host_setup cryptor
        ::tacky::media::e2ee::open call1 -self ann -ratchet-window 10
        ::tacky::media::e2ee::set_key call1 ann 0 $::fe_key
        ::tacky::media::e2ee::bind call1 p1 audio -direction send
        ::tacky::media::e2ee::bind call1 p1 TR_2 -direction recv -participant bob -mid 2
        ::tacky::media::e2ee::use_key call1 ann 0
        ::tacky::media::e2ee::ratchet call1 bob 0
        ::tacky::media::e2ee::sif call1 X
        ::tacky::media::e2ee::unbind call1 p1 TR_2
        ::tacky::media::e2ee::close call1
        lmap c $::fe_host { lrange $c 1 1 }
    } -cleanup fe_cleanup -result {openKeyRing setFrameKey setFrameCryptor setFrameCryptor setFrameKeyIndex ratchetFrameKey setSifTrailer setFrameCryptor setFrameCryptor closeKeyRing}

test frame-e2ee-driver-cryptor-close-disables \
    {close turns off each cryptor still bound before the ring goes} -body {
        fe_host_setup cryptor
        ::tacky::media::e2ee::open call1 -self ann
        ::tacky::media::e2ee::bind call1 p1 audio -direction send
        set ::fe_host {}
        ::tacky::media::e2ee::close call1
        ::tacky::media::e2ee::close call1
        set ::fe_host
    } -cleanup fe_cleanup -result {{-op setFrameCryptor -pc p1 -track audio -mid audio -direction send -ring e2ee:call1 -participant ann -enabled 0} {-op closeKeyRing -ring e2ee:call1}}

test frame-e2ee-driver-transform-mode \
    {keys stay in the library's cryptor; each pc gets the transform once, and loses it at close} -body {
        fe_host_setup {cryptor transform}
        ::tacky::media::e2ee::open call1 -self ann -cryptor fe_cryptor
        ::tacky::media::e2ee::set_key call1 ann 0 K
        ::tacky::media::e2ee::bind call1 p1 audio -direction send
        ::tacky::media::e2ee::bind call1 p1 TR_2 -direction recv -participant bob
        ::tacky::media::e2ee::use_key call1 ann 0
        ::tacky::media::e2ee::ratchet call1 bob 1
        ::tacky::media::e2ee::sif call1 S
        ::tacky::media::e2ee::unbind call1 p1 TR_2
        ::tacky::media::e2ee::close call1
        fe_host_send type frameTransformOff
        list $::fe_crypt $::fe_host
    } -cleanup fe_cleanup -result {{{set_key ann 0 K} transform {bind p1 audio ann send} {bind p1 TR_2 bob recv} {use_key ann 0} {ratchet bob 1} {sif S} {unbind p1 TR_2} close} {{-op setFrameTransform -pc p1 -fn 140000000001 -ctx 140000000002} {-op setFrameTransform -pc p1 -fn 0 -ctx 0}}}

test frame-e2ee-host-transform-context-outlives-the-apps-last-call \
    {on the host the cryptor (and the contexts the hooks were given) is released only once the app answers frameTransformOff for every hook taken off, by setFrameTransform 0 or by closePeer; an answer for an earlier hook of a pc named again does not release the later one, and the page's is released at once} -body {
        fe_host_setup {transform}
        ::tacky::media createPeer p2 -command fe_pc
        ::tacky::media::e2ee::open call1 -self ann -cryptor fe_cryptor
        ::tacky::media::e2ee::attach call1 p1
        ::tacky::media::e2ee::attach call1 p2
        # As a call's teardown does: the pcs first, then the frame E2EE.
        ::tacky::media closePeer p2
        ::tacky::media::e2ee::close call1
        set out [list [lsearch -inline $::fe_crypt close]]
        fe_host_send type frameTransformOff
        lappend out [lsearch -inline $::fe_crypt close]
        ::tacky::media::host::event [dict create pc p2 type frameTransformOff]
        lappend out [lsearch -inline $::fe_crypt close] [llength $::fe_events]
        # p1 named again for the next call before the old hook's answer.
        set ::fe_crypt {}
        ::tacky::media::e2ee::open call2 -self ann -cryptor fe_cryptor
        ::tacky::media::e2ee::attach call2 p1
        ::tacky::media::e2ee::open call3 -self ann -cryptor fe_cryptor
        ::tacky::media::e2ee::close call2
        ::tacky::media::e2ee::attach call3 p1
        ::tacky::media::e2ee::close call3
        fe_host_send type frameTransformOff
        lappend out [lsearch -all -inline $::fe_crypt close]
        fe_host_send type frameTransformOff
        lappend out [lsearch -all -inline $::fe_crypt close]
        # The page runs a frame only under a context still held: at once.
        set was $::fe_was
        ::tacky::media close
        fe_page_setup {transform}
        set ::fe_was $was
        set ::fe_crypt {}
        ::tacky::media::e2ee::open call4 -self ann -cryptor fe_cryptor
        ::tacky::media::e2ee::attach call4 p1
        ::tacky::media::e2ee::close call4
        lappend out [lsearch -inline $::fe_crypt close]
    } -cleanup fe_cleanup -result {{} {} close 0 close {close close} close}

test frame-e2ee-driver-states-tell-the-edges \
    {the policy hears a participant go bad once and come back once; keyRatcheted between changes nothing} -body {
        fe_host_setup cryptor
        ::tacky::media::e2ee::open call1 -self ann -on-state fe_onstate
        foreach st {new ok missingKey decryptionFailed missingKey keyRatcheted ok ok} {
            ::tacky::media::e2ee::frame_state call1 \
                [dict create pc p1 type frameCryptorState track T participant bob state $st]
        }
        ::tacky::media::e2ee::frame_state call1 {pc p1 type track track T}
        ::tacky::media::e2ee::frame_state nosuch \
            {pc p1 type frameCryptorState track T participant bob state missingKey}
        list $::fe_states [::tacky::media::e2ee::status call1]
    } -cleanup fe_cleanup -result {{{call1 bob missingKey} {call1 bob ok}} {bob ok}}

test frame-e2ee-driver-checks {a call open twice, no -self, a bind without a direction} -body {
    fe_host_setup cryptor
    ::tacky::media::e2ee::open call1 -self ann
    list [catch {::tacky::media::e2ee::open call1 -self ann} e1] $e1 \
        [catch {::tacky::media::e2ee::open call2} e2] $e2 \
        [catch {::tacky::media::e2ee::bind call1 p1 audio} e3] $e3 \
        [catch {::tacky::media::e2ee::set_key nosuch a 0 k} e4] $e4
} -cleanup fe_cleanup -result {1 {frame e2ee: call1 is open} 1 {frame e2ee: -self required} 1 {frame e2ee bind: -direction must be send or recv} 1 {frame e2ee: no call nosuch}}

# -- an SFU call's legs (since 1.3.0) ------------------------------------------

test frame-e2ee-sfu-caps-declared-as-announced \
    {-sfu-caps names what the app's and the page's pcs do for an SFU call (multiReceive, recvonlyOffer, sendonly); unsaid, none; another word is an open error} -body {
        set ::fe_was [::tacky::media backend]
        set out {}
        foreach {backend caps} {host {} host {multiReceive sendonly} remote {recvonlyOffer multiReceive sendonly}} {
            set emit [expr {$backend eq "host" ? {-emit fe_host} : {}}]
            ::tacky::media open $backend {*}$emit -sfu-caps $caps
            lappend out [lmap c {multiReceive recvonlyOffer sendonly} { ::tacky::media capability $c }]
        }
        lappend out [catch {::tacky::media open host -emit fe_host -sfu-caps simulcast} err] $err
    } -cleanup {
        ::tacky::media open host -emit fe_host -sfu-caps {}
        ::tacky::media open remote -sfu-caps {}
        ::tacky::media close
        if {$::fe_was ne ""} { ::tacky::media open $::fe_was }
    } -result {{0 0 0} {1 0 1} {1 1 1} 1 {host media backend: -sfu-caps takes multiReceive, recvonlyOffer, sendonly, not simulcast}}

test frame-e2ee-host-sfu-leg-in-create-peer \
    {createPeer -sfu publisher|subscriber reaches the app as createPeer's sfu; a pc of no SFU call, or another word, has none} -body {
        fe_host_setup {}
        ::tacky::media createPeer p2 -command fe_pc -sfu publisher
        ::tacky::media createPeer p3 -command fe_pc -sfu subscriber -room r@x -participant r@x/me
        ::tacky::media createPeer p4 -command fe_pc -sfu mesh
        set ::fe_host
    } -cleanup fe_cleanup -result {{-op createPeer -pc p2 -iceServers {} -sfu publisher} {-op createPeer -pc p3 -iceServers {} -room r@x -participant r@x/me -sfu subscriber} {-op createPeer -pc p4 -iceServers {}}}

test frame-e2ee-page-sfu-leg-in-media-open \
    {the page's <MediaOpen> of an SFU leg carries -sfu (a TURN URL's credentials moved out as for any pc); the subscriber's comes with the server's offer, and a pc of no SFU call has none} -body {
        fe_page_setup {}
        ::tacky::media createPeer p2 -command fe_pc -sid rtc-2 -emit fe_page -sfu subscriber \
            -ice-servers {turn:u:p@turn.example.org:3478}
        ::tacky::media setRemoteDescription p2 -sdp v=0 -type offer
        ::tacky::media setLocalDescription p1
        set ::fe_page
    } -cleanup fe_cleanup -result {{<MediaOpen> -sid rtc-2 -role answer -video 0 -ice_servers {{urls turn:turn.example.org:3478 username u credential p}} -sfu subscriber} {<MediaRemote> -sid rtc-2 -sdp v=0 -type offer} {<MediaOpen> -sid rtc-1 -role offer -video 0 -ice_servers {}}}
