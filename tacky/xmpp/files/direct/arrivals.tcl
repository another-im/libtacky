# XEP-0234 in: an offer taken in, its checks in the order a peer sees their
# refusals, the row it makes and its thumbnail; the user's Accept or Decline,
# and our answer.

tacky::type tacky_jinglefile_arrivals {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes
    # Its sessions (sessions.tcl).
    option -sessions -readonly yes

    variable client
    variable facade
    variable sessions

    typevariable NS_AXOLOTL eu.siacs.conversations.axolotl
    typevariable GCM_TAG_LEN 16
    typevariable OFFER_SLACK_MS     30000

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
        set sessions $options(-sessions)
    }

    destructor { cancel_instance_timers $selfns }

    # A session-initiate carrying a file-transfer description (calls.tcl
    # sends every such one here, and every action for a sid we hold).
    method HandleSessionInitiate {stanza jingle sid from} {
        if {[$sessions holds $sid]} {
            $sessions IqError $stanza conflict
            return
        }
        if {![jid valid $from] || [jid resource $from] eq ""} {
            $sessions IqError $stanza bad-request
            return
        }
        set content [lindex [xsearch $jingle content -gather node] 0]
        # (another content of the offer may be the file's: that is no offer of ours)
        set desc [if {$content ne ""} {xsearch $content description -ns $::tacky_jinglefile::NS_FT -get node}]
        set fileNode [if {$desc ne ""} {xsearch $desc file -get node}]
        if {$content eq "" || $desc eq "" || $fileNode eq ""} {
            $sessions IqError $stanza bad-request
            return
        }
        set cname [xsearch $content -get @name]
        set name [attachment_display_name [xsearch $fileNode name -get body]]
        set size [xsearch $fileNode size -get body]
        set mime [xsearch $fileNode media-type -get body]
        if {$name eq "" || ![::tacky::xmpp::isint $size] || $size < 0 || $cname eq ""} {
            $sessions IqError $stanza bad-request
            return
        }
        # Under JET the <file/> crosses the server in clear and nothing
        # authenticates it, while the row it makes is shown as encrypted:
        # the offered type is not taken (the server could name an active
        # one, such as text/html, for the sender's PDF), the name's own
        # mapping stands in (never an active type), and the row says its
        # name is unauthenticated (name_unauthenticated).
        set security [xsearch $content security -ns $::tacky_jinglefile::NS_JET -get node]
        if {$mime eq "" || $security ne ""} { set mime [attachment_mime $name] }
        # An empty file never completes: the receiver completes on its last
        # byte and the sender's AllSent wants a size, and no byte would
        # cross; nothing of ours offers one (message.tcl's send_file refuses
        # it), so a peer's is refused at once rather than left to the
        # timers at both ends.
        if {$size == 0} {
            jlog inform "direct transfer $sid from $from: an empty file is refused"
            $sessions IqError $stanza not-acceptable
            return
        }
        # Each incoming session holds a row, a timer and, accepted, a peer
        # connection and a .part: past INCOMING_PER_PEER from one account or
        # INCOMING_MAX in all, one more is refused as XEP-0166 §6.3.2 has a
        # responder without the resources refuse it.
        if {![$self IncomingRoom $from]} {
            jlog inform "direct transfer $sid from $from refused: too many incoming sessions"
            $sessions IqError $stanza resource-constraint
            return
        }
        # Taken past the cap: remembered now, so one refused with
        # resource-constraint (type wait) and sent again with its sid is no
        # replay.
        $facade SeenInitiate $sid $from
        # XEP-0234 §5: senders=responder asks us for a file we hold.
        if {[xsearch $content -get @senders] eq "responder"} {
            $facade HandleRequest $stanza $jingle $sid $from $content $fileNode
            return
        }
        set bare [jid bare $from]
        # The stranger rule (message.tcl StrangerBlocked)
        # holds for a file as for a message or a call (calls.tcl
        # HandleJmiPropose): an offer from anyone would make a row, ask its
        # thumbnail of the offerer and wait for an answer, as often as
        # anyone cares to send one. It is refused as an IQ nobody handles
        # is, which says no more than that. Our own devices are never
        # strangers.
        # A room's occupant (room/nick of a room we are in, joining,
        # bookmarked or subscribed to) is refused as calls.tcl refuses its
        # call (FromRoomOccupant there, asked here: every initiate comes
        # through calls.tcl): a direct transfer is between accounts, and
        # the room's bare JID, which the stranger rule admits for the
        # room's sake, would let anyone in a public room file an offer
        # under the room's chat as if posted there and, with autofetch
        # `always`, have a data channel give our addresses to them.
        if {![catch {$client calls FromRoomOccupant $from $stanza} occupant] && $occupant} {
            jlog debug "direct transfer $sid from $from refused: an occupant of a room, not an account"
            $sessions IqError $stanza service-unavailable
            return
        }
        if {![jid matches-bare $from [$client cget -jid]]
                && [tacky_stranger $client $bare $stanza 1]} {
            jlog debug "direct transfer $sid from $bare refused: no subscription and messages_from_strangers is off"
            $sessions IqError $stanza service-unavailable
            $client emit message <Blocked> -from $bare -reason stranger
            return
        }
        set s [$sessions NewSession $sid $from 0 recv]
        dict set s content_name $cname
        dict set s name $name
        dict set s size $size
        dict set s mime $mime
        # The row goes under the sender's bare JID.
        dict set s chat [jid norm $bare]
        dict set s desc $desc
        # XEP-0234 §5: the <hash/> the offer names, of the bytes that will
        # cross (the ciphertext under JET), checked before the file is taken.
        dict set s offered_hashes [hash_nodes $fileNode]
        # JET: openable, or the session ends before anything else happens.
        if {$security ne "" && $size > $::tacky_jinglefile::JET_MAX} {
            # Sealed and checked whole in memory: refused before the key is
            # opened, which would spend the ratchet's message key.
            jlog inform "direct transfer $sid from $from: a JET file of $size bytes is past $::tacky_jinglefile::JET_MAX"
            $sessions IqError $stanza not-acceptable
            return
        }
        if {$security ne ""} {
            set encNode [$client omemo FindEncrypted $security]
            set cipher [xsearch $security -get @cipher]
            # JET-OMEMO 2 by its type and an OMEMO 2 element; XEP-0396 by an
            # OMEMO 0.3 one, under AES-128-GCM only.
            set v2 [expr {[xsearch $security -get @type] eq $::tacky_jinglefile::NS_JET_OMEMO2}]
            set why ""
            if {$encNode eq "" || ![$facade HaveJet]} {
                set why "no JET here"
            } elseif {$v2 && (![$facade HaveJet2] || [dict get $encNode ns] ne "urn:xmpp:omemo:2"
                    || [CipherKeyLen $cipher] eq "")} {
                set why "no JET-OMEMO 2 here for $cipher"
            } elseif {!$v2 && ([CipherKeyLen $cipher] != $::tacky_jinglefile::JET_KEY_LEN
                    || [dict get $encNode ns] ne $NS_AXOLOTL)} {
                set why "no XEP-0396 here for $cipher"
            } elseif {[xsearch $security -get @name] ne $cname} {
                # XEP-0391 §4: the <security/> names the content it keys; one
                # naming another is not this file's key.
                set why "the security element names another content"
            } elseif {$v2 && [lindex [set kt [$facade OpenJet2 $sid $cname $cipher $encNode $from]] 0] ne "ok"} {
                set why [lindex $kt 1]
            } elseif {$v2} {
                set kt [lrange $kt 1 end]
            } elseif {[catch {$client omemo openKeyTransport $encNode $bare} kt]} {
                set why $kt
            } elseif {[dict get $kt status] ne "ok"} {
                set why "[dict get $kt status] [dict getdef $kt reason {}]"
            }
            if {$why eq "" && [dict getdef $kt trust ""] in {untrusted compromised}} {
                # The ratchet opened it, but from a device the user refused:
                # a file from it is refused as its messages are.
                set why "a device marked [dict get $kt trust]"
            }
            if {$why ne ""} {
                jlog inform "direct transfer $sid from $from: cannot open its JET key ($why)"
                $sessions AckIq $stanza
                $sessions SendTerminate $sid $from security-error
                return
            }
            dict set s jet 1
            dict set s jet_profile [expr {$v2 ? "v2" : "legacy"}]
            dict set s cipher $cipher
            dict set s key [dict get $kt key]
            dict set s iv [dict get $kt iv]
            # The opening device's key, as a message's row keeps it: the row
            # says untrusted_sender while the user does not trust it (omemo
            # senderUntrusted: not Usable, an undecided key without blind
            # trust or beside a verified one included), and such a file is
            # never fetched unasked.
            dict set s omemo_fp [dict getdef $kt fingerprint ""]
        }
        dict set s wiresize [expr {[dict get $s jet] ? $size + $GCM_TAG_LEN : $size}]
        lassign [$facade Pick $jingle $from $content [$facade SealWanted $from]] transport verdict fields
        if {$verdict ne "ok"} {
            if {$fields ne ""} { jlog inform "direct transfer $sid from $from refused: $fields" }
            $sessions AckIq $stanza
            $sessions SendTerminate $sid $from [expr {$transport eq "" ? "unsupported-transports" : "security-error"}]
            return
        }
        set s [dict merge $s [dict create transport $transport] $fields]
        $sessions put $sid $s
        $sessions AckIq $stanza
        # The start of this very file from an earlier session with this
        # peer, kept for a resume: the accept asks for the rest (<range/>).
        $facade TakePartial $sid
        # The row, then the transfer the host sees it through.
        set att [ShareAttachment -name $name -size $size -mime $mime]
        dict set att url ""
        dict set att p2p 1
        dict set att p2p_sid $sid
        # XEP-0264: the offer's thumbnail, drawn now when its bytes are kept
        # already, else asked of the offerer once the row exists
        # (OnThumbnail): at once when the autofetch policy admits the
        # offerer, else only when the offer is accepted (Accept), as asking
        # tells the offerer this device is here and looking.
        set thumb [$self OfferedThumbnail $fileNode $s]
        if {$thumb ne ""} {
            dict set att thumb_width [dict get $thumb width]
            dict set att thumb_height [dict get $thumb height]
            set kept [$client bob get [dict get $thumb cid]]
            if {$kept ne {}} {
                set uri [thumb_data_uri [dict get $thumb mime] [lindex $kept 1]]
                if {$uri ne ""} { dict set att thumb $uri; set thumb "" }
            }
        }
        set enc [expr {[dict get $s jet] ? "omemo" : ""}]
        if {[dict get $s jet]} { dict set att name_unauthenticated 1 }
        set ts [$client message insert_p2p_offer -chat [dict get $s chat] -from $from \
            -att $att -encryption $enc -sender_fp [dict get $s omemo_fp]]
        $sessions set $sid row_ts $ts
        $sessions rowOf $sid [dict get $s chat] $ts $from
        $facade KeepOffer $sid
        if {$thumb ne ""} {
            $sessions set $sid thumb_fetch [list [dict get $thumb cid] [dict get $thumb mime]]
            if {[$client file AutofetchAllowed $from]} { $self FetchThumbnail $sid }
        }
        # Its first <Update> already says `offered`, never `active`.
        set id [$client file p2p_open -direction download -state offered \
            -transport [$sessions TransportName [dict get $s transport]] \
            -peer $from -total $size -sid $sid -message $ts -chat [dict get $s chat]]
        $sessions set $sid transfer_id $id
        # No offer is accepted by itself, whoever sent it and
        # whatever the autofetch policy says: the accept stands a transport
        # up (a data channel's ICE, SOCKS5 candidates and dials), which
        # tells the sender this device's addresses, so it is the user's tap
        # (`file accept`). An HTTP file's auto-download is another path.
        $sessions set $sid state offered
        $sessions set $sid offer_timer \
            [tacky::clock after [$self OfferTtlMs] [mymethod OnOfferExpired $sid]]
    }

    # Whether one more incoming session from $from fits under
    # INCOMING_PER_PEER and INCOMING_MAX.
    method IncomingRoom {from} {
        set bare [jid norm [jid bare $from]]
        set all 0
        set peer 0
        dict for {sid s} [$sessions all] {
            if {[dict get $s initiator]} continue
            incr all
            if {[jid norm [jid bare [dict get $s peer]]] eq $bare} { incr peer }
        }
        return [expr {$peer < $::tacky_jinglefile::INCOMING_PER_PEER && $all < $::tacky_jinglefile::INCOMING_MAX}]
    }

    # Ask the offerer for its offer's thumbnail (base/bob.tcl, fetch), once.
    method FetchThumbnail {sid} {
        set s [$sessions get $sid]
        if {[dict get $s thumb_fetch] eq ""} return
        lassign [dict get $s thumb_fetch] cid mime
        $sessions set $sid thumb_fetch ""
        $client bob fetch [dict get $s peer] $cid \
            [mymethod OnThumbnail [dict get $s chat] [dict get $s row_ts] $mime]
    }

    # {cid mime width height} of the XEP-0264 thumbnail an offer names by a
    # cid, or "": none, one that is not a cid, a type we would not draw, or
    # an offer under JET (whose picture must not cross the server in clear,
    # which the fetch would make it).
    method OfferedThumbnail {fileNode s} {
        if {[dict get $s jet]} { return "" }
        set t [xsearch $fileNode thumbnail -ns $::tacky_jinglefile::NS_THUMBS -get node]
        if {$t eq ""} { return "" }
        set uri [xsearch $t -get @uri]
        set mime [string tolower [xsearch $t -get @media-type]]
        if {![regexp {^cid:(.+)$} $uri -> cid] || ![::tacky::bob::valid $cid] || ![is_thumb_mime $mime]} {
            return ""
        }
        set out [dict create cid $cid mime $mime width 0 height 0]
        foreach k {width height} {
            set v [xsearch $t -get @$k]
            if {[::tacky::xmpp::isint $v] && $v > 0 && $v < 100000} { dict set out $k $v }
        }
        return $out
    }

    # The offer's thumbnail came back checked (base/bob.tcl, fetch): onto
    # its row, which may have outlived the session.
    method OnThumbnail {chat ts mime blob} {
        if {$blob eq {}} return
        set uri [thumb_data_uri $mime [lindex $blob 1]]
        if {$uri eq ""} return
        catch {$client message MarkP2pThumb -chat $chat -timestamp $ts -thumb $uri}
    }

    # The offer ran out here first. offer_timeout is each installation's
    # own, so the sender may still be waiting (its timeout longer than
    # ours plus the slack): the session ends `timeout`, as the sender's
    # own clock would end it, never `decline`, so the sender sends the
    # file through the server (HandleSessionTerminate: `timeout` in state
    # `offering` falls back) and our row says `expired`: a decline here
    # would lose the file.
    method OnOfferExpired {sid} {
        if {![$sessions holds $sid]} return
        if {[$sessions get $sid state] ne "offered"} return
        $sessions set $sid offer_timer ""
        $sessions Fail $sid expired timeout 0
    }

    # accept -sid SID (through `file accept -id`): stand the transport up.
    method accept {args} {
        array set opts {-sid ""}
        array set opts $args
        set sid $opts(-sid)
        if {![$sessions holds $sid]} { error "no such transfer" }
        if {[$sessions get $sid state] ne "offered"} return
        $self Accept $sid
    }

    # decline -sid SID (through `file decline -id`).
    method decline {args} {
        array set opts {-sid ""}
        array set opts $args
        set sid $opts(-sid)
        if {![$sessions holds $sid]} { error "no such transfer" }
        if {[$sessions get $sid state] ne "offered"} return
        set s [$sessions get $sid]
        $sessions SendTerminate $sid [dict get $s peer] decline
        $sessions EndRow $sid declined
        $client file p2pFail [dict get $s transfer_id] declined
        $sessions Teardown $sid
    }

    method Accept {sid} {
        set s [$sessions get $sid]
        catch {tacky::clock after cancel [dict get $s offer_timer]}
        $sessions set $sid offer_timer ""
        $sessions set $sid state connecting
        # The transfer is under way from the user's tap on:
        # its <Update>s say `active`, not `offered`, so a host stops asking
        # for an accept. Every transport goes through here.
        $client file p2pState [dict get $s transfer_id] active
        $self FetchThumbnail $sid
        $sessions ArmConnectTimer $sid
        if {[catch {$facade OpenPart $sid} err]} {
            $sessions Fail $sid "cannot write: $err" failed-application 0
            return
        }
        [$facade way [dict get $s transport]] answer $sid accept
    }

    # The session-accept: the description echoed, our transport.
    method ShipAccept {sid transportNode} {
        set s [$sessions get $sid]
        set me [$client cget -jid]
        set cname [dict get $s content_name]
        set jingle [j jingle -ns $::tacky_jinglefile::NS_JINGLE -action session-accept -sid $sid \
                -responder $me {
            j content -creator initiator -senders [dict get $s senders] -name $cname {
                j #as-is [$self AcceptDescription $s]
                j #as-is $transportNode
            }
        }]
        $client iq request -type set -to [dict get $s peer] -payload $jingle \
            -command [mymethod OnAcceptAck $sid]
    }

    method OnAcceptAck {sid stanza} {
        if {![$sessions holds $sid]} return
        if {[xsearch $stanza -get @type] ne "error"} {
            [$facade way [$sessions get $sid transport]] answered $sid
            return
        }
        $sessions Fail $sid "session-accept rejected" "" 0
    }

    # The description a session-accept echoes: the offer's, with a <range/>
    # added to its <file/> when we resume it.
    method AcceptDescription {s} {
        set desc [dict get $s desc]
        set off [dict get $s range_offset]
        if {$off <= 0 || [dict get $s direction] ne "recv"} { return $desc }
        set kids {}
        foreach k [dict get $desc children] {
            if {[dict get $k tag] eq "file"} {
                dict lappend k children [j range -ns $::tacky_jinglefile::NS_FT -offset $off]
            }
            lappend kids $k
        }
        dict set desc children $kids
        return $desc
    }

    method OfferTtlMs {} {
        if {$::tacky_jinglefile::OFFER_TTL_MS ne ""} { return $::tacky_jinglefile::OFFER_TTL_MS }
        return [expr {[tacky_offer_timeout_ms $client] + $OFFER_SLACK_MS}]
    }
}
namespace eval ::tacky_jinglefile_arrivals { namespace path [list ::tacky_jinglefile {*}[namespace path]] }
