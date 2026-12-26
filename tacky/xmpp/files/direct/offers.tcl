# XEP-0234 out: a file of ours offered. The keys it waits for, the file as it goes
# on the wire, the session-initiate, and what the peer's accept says of it.

tacky::type tacky_jinglefile_offers {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes
    # Its sessions (sessions.tcl).
    option -sessions -readonly yes

    variable client
    variable facade
    variable sessions

    typevariable NS_HASHES  urn:xmpp:hashes:2

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
        set sessions $options(-sessions)
    }

    destructor { cancel_instance_timers $selfns }

    # send -id TS -chat CHAT -to FULL -path P -att DICT -encrypt 0|1
    #      -command CB
    # (its callers name the send's -oid too, which nothing here asks.)
    # Starts a direct transfer of the file at -path to -to. Returns 1 when a
    # session was started (the -command will be called exactly once with
    # `ok URL`, `failed REASON FALLBACK` or `cancelled`), 0 when nothing
    # direct is possible right now and the caller should upload instead.
    # An OMEMO chat whose keys are still being fetched (the first file after
    # a sign-in) starts a session in state `keys`: the transfer is there
    # for the host to show and cancel, the peer hears nothing yet, and the
    # offer goes once OMEMO has the keys (OnOmemoKeys), else the file goes
    # by upload after KEYS_WAIT_MS.
    method send {args} {
        array set opts {-id "" -chat "" -to "" -path "" -att {} \
            -encrypt 0 -command ""}
        array set opts $args
        set path $opts(-path)
        set full $opts(-to)
        if {$full eq "" || ![jid valid $full] || [jid resource $full] eq ""} { return 0 }
        if {![file isfile $path] || ![file readable $path]} { return 0 }
        set size [file size $path]
        if {[llength [$facade Transports $full $size]] == 0} { return 0 }
        set jet [expr {$opts(-encrypt) ? 1 : 0}]
        set keys {}
        if {$jet} {
            lassign [$self JetKeys $full $size] got keys
            if {$got eq "no"} {
                jlog inform "direct transfer to $full: $keys; uploading instead"
                return 0
            }
        }
        set sid [$sessions NewSid]
        set att $opts(-att)
        set name [dict getdef $att name [file tail $path]]
        if {$name eq ""} { set name [file tail $path] }
        set mime [dict getdef $att mime [attachment_mime $name]]
        set s [$sessions NewSession $sid $full 1 send]
        dict set s transfer_id $opts(-id)
        dict set s chat $opts(-chat)
        dict set s row_ts $opts(-id)
        dict set s name $name
        dict set s size $size
        dict set s mime $mime
        dict set s path $path
        dict set s jet $jet
        dict set s cmd $opts(-command)
        # XEP-0264 in the offer's <file/>: the host's thumbnail, served by
        # cid (XEP-0231: an IQ has room for one payload, so the bytes are
        # fetched, never inlined). Not under JET: the description and the
        # fetch cross the server in clear, and the picture would with them.
        if {!$jet} {
            lassign [thumb_data_parts [dict getdef $att thumb ""]] tMime tData
            if {$tData ne "" && [thumb_data_uri $tMime $tData] ne ""} {
                set cid [$client bob put [string tolower $tMime] [binary decode base64 -strict $tData]]
                dict set s thumb [dict create cid $cid mime $tMime \
                    width [dict getdef $att thumb_width 0] height [dict getdef $att thumb_height 0]]
            }
        }
        $sessions put $sid $s
        if {$jet && $got eq "wait"} {
            jlog inform "direct transfer $sid to $full: waiting for keys ($keys)"
            $sessions set $sid state keys
            $self OpenTransfer $sid [lindex [$facade Transports $full $size] 0]
            # The host's reaction to the transfer may have cancelled it.
            if {[$sessions holds $sid]} {
                $sessions set $sid timer \
                    [tacky::clock after $::tacky_jinglefile::KEYS_WAIT_MS [mymethod TryKeys $sid 1]]
            }
            return 1
        }
        if {[catch {$self PrepareWire $sid $keys} err]} {
            $sessions forget $sid
            jlog inform "direct transfer to $full: $err; uploading instead"
            return 0
        }
        $self OpenTransfer $sid [$sessions get $sid transport]
        $self Offer $sid
        return 1
    }

    # The key material a file of $size bytes to $full goes under: {ok
    # KEYS}, KEYS {jet_profile cipher key iv security} of the session;
    # {wait WHY} while OMEMO still fetches what it needs; {no WHY}.
    method JetKeys {full size} {
        # XEP-0391 §3: JET only to a peer that says it speaks it, with
        # the OMEMO envelope we wrap the key in. A peer without it would
        # take the ciphertext for the file.
        if {$::tacky_jinglefile::NS_JET ni [$facade PeerFeatures $full]} { return {no "the device takes no JET"} }
        if {$size > $::tacky_jinglefile::JET_MAX} { return [list no "$size bytes is past JET's $::tacky_jinglefile::JET_MAX"] }
        set bare [jid bare $full]
        # The profile is chosen once the peer's lists are in, every one its
        # chat may use, answered or refused: with the OMEMO 2 list still on
        # its way a device on both read as one of OMEMO 0.3 alone, and its
        # file's key went under that.
        if {[catch {$client omemo RequireLists $bare} err opts]
                && [lindex [dict getdef $opts -errorcode {}] 0] eq "TACKY_OMEMO_NOT_READY"} {
            return [list wait "no JET key ($err)"]
        }
        lassign [$facade JetProfile $full] profile cipher
        if {$profile eq ""} { return {no "the device takes no JET we speak"} }
        set security ""
        if {[catch {
            if {$profile eq "v2"} {
                # The secret is drawn here and sealed into the initiate
                # (ShipInitiate, Jet2Security), which names the content it
                # is bound to; whether OMEMO 2 reaches the peer is asked now.
                $client omemo PlanWith $bare v2
                set key [tacky::omemo::random [CipherKeyLen $cipher]]
                set iv [tacky::omemo::random $::tacky_jinglefile::JET_IV_LEN]
            } else {
                set kt [$client omemo keyTransport $bare $::tacky_jinglefile::JET_KEY_LEN]
                set key [dict get $kt key]
                set iv [dict get $kt iv]
                set security [dict get $kt enc]
            }
        } err opts]} {
            set wait [expr {[lindex [dict getdef $opts -errorcode {}] 0] eq "TACKY_OMEMO_NOT_READY"}]
            return [list [expr {$wait ? "wait" : "no"}] "no JET key ($err)"]
        }
        return [list ok [dict create jet_profile $profile cipher $cipher \
            key $key iv $iv security $security]]
    }

    # OMEMO has something new, of a peer or (<SelfReady>, no -jid) of our
    # own account: the sends waiting for keys look again.
    method OnOmemoKeys {args} {
        set jid [dict getdef $args -jid ""]
        foreach sid [$sessions ids] {
            if {![$sessions holds $sid] || [$sessions get $sid state] ne "keys"} continue
            if {$jid ne "" && ![jid matches-bare $jid [$sessions get $sid peer]]} continue
            $self TryKeys $sid
        }
    }

    # A send in state `keys` offered now that its keys are there, sent by
    # upload when none will come or ($last) none came in time, else still
    # waiting. What the device takes is read again: it, or the OMEMO
    # profile its lists decide, may have changed meanwhile.
    method TryKeys {sid {last 0}} {
        if {![$sessions holds $sid]} return
        set s [$sessions get $sid]
        if {[dict get $s state] ne "keys"} return
        lassign [$self JetKeys [dict get $s peer] [dict get $s size]] got keys
        # Settled meanwhile, by an event OMEMO raised as it was asked.
        if {![$sessions holds $sid] || [$sessions get $sid state] ne "keys"} return
        if {$got eq "wait" && !$last} return
        if {$got ne "ok"} {
            $sessions Fail $sid $keys "" 1
            return
        }
        $sessions CancelConnectTimer $sid
        if {[catch {$self PrepareWire $sid $keys} err]} {
            $sessions Fail $sid $err "" 1
            return
        }
        $sessions set $sid state new
        $client file p2pTransport [dict get $s transfer_id] \
            [$sessions TransportName [$sessions get $sid transport]]
        if {[$sessions holds $sid]} { $self Offer $sid }
    }

    # What a send's offer names: the transports, the JET key ($keys, {} for
    # a plain file) and the bytes that cross -- the file, or its ciphertext
    # under that key -- with their hash. Raises when there is none.
    method PrepareWire {sid keys} {
        set s [dict merge [$sessions get $sid] $keys]
        set full [dict get $s peer]
        set path [dict get $s path]
        set transports [$facade Transports $full [dict get $s size]]
        if {![llength $transports]} { error "the device takes no direct transfer any more" }
        dict set s seal [$facade SealWanted $full]
        dict set s transports $transports
        dict set s transport [lindex $transports 0]
        $sessions put $sid $s
        if {[dict get $s jet]} {
            if {[catch {$self EncryptToCache $sid $path [dict get $s key] [dict get $s iv]} wire]} {
                error "encrypt failed ($wire)"
            }
            $sessions set $sid wirepath $wire
        } else {
            $sessions set $sid wirepath $path
        }
        $sessions set $sid wiresize [file size [$sessions get $sid wirepath]]
        # The hash the offer and the checksum carry: of the bytes that cross,
        # which under JET is the ciphertext (a hash of the plaintext in a
        # description the server reads would let it confirm a file it
        # knows).
        $sessions set $sid wire_hash [$self WireHash $sid [$sessions get $sid wirepath]]
        # A plain file sent is one its receiver may ask for again (Request).
        if {![dict get $s jet]} { $facade KeepSent $sid }
    }

    # The file module's transfer of a send, the host's view of it.
    method OpenTransfer {sid transport} {
        set s [$sessions get $sid]
        $client file p2p_open -id [dict get $s transfer_id] -direction upload \
            -transport [$sessions TransportName $transport] \
            -peer [dict get $s peer] -total [dict get $s size] -path [dict get $s path] \
            -sid $sid -message [dict get $s transfer_id] -chat [dict get $s chat]
    }

    # The offer on the session's first transport.
    method Offer {sid} {
        # The offer waits for the user's tap at the other end for the
        # offer timeout (OfferWaitMs); the transport's own minute starts at
        # the accept (HandleSessionAccept).
        $self ArmOfferWait $sid
        $sessions set $sid state offering
        [$facade way [$sessions get $sid transport]] offer $sid initiate
    }

    # The session-initiate: description, JET security, the transport node.
    method ShipInitiate {sid transportNode} {
        set s [$sessions get $sid]
        set me [$client cget -jid]
        set cname [dict get $s content_name]
        # JET-OMEMO 2: the secret sealed now, bound to this session and
        # content; a seal that cannot be made sends the file by upload.
        if {[dict get $s jet] && [dict get $s jet_profile] eq "v2"} {
            if {[catch {$facade Jet2Security $sid $cname} security]} {
                $sessions Fail $sid "no OMEMO 2 key transport: $security" "" 1
                return
            }
            dict set s security $security
            $sessions set $sid security $security
        }
        set jingle [j jingle -ns $::tacky_jinglefile::NS_JINGLE -action session-initiate -sid $sid \
                -initiator $me {
            j content -creator initiator -senders [dict get $s senders] -name $cname {
                j #as-is [$self DescriptionNode $s]
                if {[dict get $s jet]} {
                    # XEP-0396's type is the OMEMO 0.3 element's namespace,
                    # as Conversations sends it; ours names the profile.
                    set type [if {[dict get $s jet_profile] eq "v2"} {string cat $::tacky_jinglefile::NS_JET_OMEMO2} else {dict get [dict get $s security] ns}]
                    j security -ns $::tacky_jinglefile::NS_JET -name $cname -cipher [dict get $s cipher] \
                            -type $type {
                        j #as-is [dict get $s security]
                    }
                }
                j #as-is $transportNode
            }
        }]
        jlog debug "direct transfer $sid: session-initiate to [dict get $s peer] ([dict get $s transport])"
        $client iq request -type set -to [dict get $s peer] -payload $jingle \
            -command [mymethod OnInitiateAck $sid]
    }

    method OnInitiateAck {sid stanza} {
        if {![$sessions holds $sid]} return
        if {[xsearch $stanza -get @type] ne "error"} return
        set condition [dict get [stanza_error $stanza] condition]
        # A peer that answers with an error never had the session: the
        # transport is not the fault, but nothing direct is possible.
        $sessions Fail $sid "session-initiate rejected ($condition)" "" 1
    }

    # The session-accept from the peer: its transport is the answer for
    # our pc, or the go-ahead for IBB. One accept answers our initiate
    # (XEP-0166 §7.2.11): the responder has none to take, and a session
    # past `offering` has had its answer, so a second one is out of order
    # -- taken, it would re-run the range, open the wire file again over
    # the channel in flight and, over IBB, open a stream already open.
    method HandleSessionAccept {stanza jingle sid from} {
        set s [$sessions get $sid]
        if {![dict get $s initiator] || [dict get $s state] ni {offering replacing}} {
            $sessions IqError $stanza out-of-order
            return
        }
        $sessions AckIq $stanza
        # The answer came: the transport has its minute from now (an offer
        # waited for the tap under ArmOfferWait).
        if {[dict get $s state] eq "offering"} { $sessions ArmConnectTimer $sid }
        # XEP-0234 §6: the receiver's <range/>, where it already has the
        # file's start (a resumed transfer).
        if {[dict get $s direction] eq "send"} {
            $self TakeRange $sid [xsearch $jingle content description file -get node]
        }
        # An accept crossing our transport-replace (the initiate's pc
        # failed before its answer arrived): the session is accepted, its
        # range taken, but the transport answered is the one given up;
        # the transport-accept the peer owes carries the one that counts.
        if {[dict get $s state] eq "replacing"} {
            jlog debug "direct transfer $sid: session-accept crossed our transport-replace; awaiting the transport-accept"
            return
        }
        [$facade way [dict get $s transport]] accepted $sid $jingle $from
    }

    # A <range offset/> in a <file/>: the sender starts there. Not under
    # JET (the ciphertext is under this session's key, the start the
    # receiver kept under another's), and only strictly inside the file; a
    # <range/>'s length, a part of the file only, is not honoured: the rest
    # of the file follows the offset, and the receiver checks the whole.
    method TakeRange {sid fileNode} {
        if {$fileNode eq ""} return
        set off [xsearch $fileNode range -get @offset]
        if {$off eq "" || [$sessions get $sid jet]} return
        if {[::tacky::xmpp::isint $off] && $off > 0 && $off < [$sessions get $sid wiresize]} {
            $sessions set $sid range_offset $off
        }
    }

    # The <file/> of our initiate: an offer's (the file we send: its hash,
    # its thumbnail) or a request's (XEP-0234 §5, the file we want: the
    # hashes it was offered with, and a <range/> when we hold its start).
    method DescriptionNode {s} {
        set request [expr {[dict get $s direction] eq "recv"}]
        return [j description -ns $::tacky_jinglefile::NS_FT {
            j file -ns $::tacky_jinglefile::NS_FT {
                j media-type -ns $::tacky_jinglefile::NS_FT -body [dict get $s mime]
                j name -ns $::tacky_jinglefile::NS_FT -body [dict get $s name]
                j size -ns $::tacky_jinglefile::NS_FT -body [dict get $s size]
                if {$request} {
                    foreach pair [dict get $s offered_hashes] {
                        j hash -ns $NS_HASHES -algo [lindex $pair 0] -body [lindex $pair 1]
                    }
                    if {[dict get $s range_offset] > 0} {
                        j range -ns $::tacky_jinglefile::NS_FT -offset [dict get $s range_offset]
                    }
                } elseif {[dict get $s wire_hash] ne ""} {
                    j hash -ns $NS_HASHES -algo sha-256 -body [dict get $s wire_hash]
                }
                set t [dict get $s thumb]
                if {$t ne ""} {
                    set dims {}
                    foreach k {width height} {
                        set v [dict get $t $k]
                        if {[::tacky::xmpp::isint $v] && $v > 0} { lappend dims -$k $v }
                    }
                    j thumbnail -ns $::tacky_jinglefile::NS_THUMBS -uri cid:[dict get $t cid] \
                        -media-type [dict get $t mime] {*}$dims
                }
            }
        }]
    }

    # A JET send's ciphertext, staged under the cache dir.
    # A piece at a time (media_encrypt_file): a 720 MB file is never held
    # whole.
    method EncryptToCache {sid path key iv} {
        set dir [file join [$client file Root -cache-dir] attachments p2p]
        file mkdir $dir
        set tmp [file join $dir $sid.enc]
        ::tacky::omemo::media_encrypt_file $key $iv $path $tmp
        return $tmp
    }

    # The sha-256 of a file's bytes, base64 as XEP-0300 carries it.
    method WireHash {sid path} {
        if {[catch {sha256_file_b64 $path} h]} { return "" }
        return $h
    }

    # An offer of ours waiting for the receiver's answer: the offer
    # timeout, not the connect timer's minute, which would run on into
    # the transport's retries while the receiver still shows Accept.
    # Unanswered by then, the session is
    # ended `timeout`, which ends the receiver's offer (`expired`), and
    # the file goes by upload (OnOfferUnanswered).
    method ArmOfferWait {sid} {
        $sessions CancelConnectTimer $sid
        $sessions set $sid timer [tacky::clock after [$self OfferWaitMs] [mymethod OnOfferUnanswered $sid]]
    }

    method OfferWaitMs {} {
        if {$::tacky_jinglefile::OFFER_WAIT_MS ne ""} { return $::tacky_jinglefile::OFFER_WAIT_MS }
        return [tacky_offer_timeout_ms $client]
    }

    method OnOfferUnanswered {sid} {
        if {![$sessions holds $sid]} return
        $sessions set $sid timer ""
        if {[$sessions get $sid state] ne "offering"} {
            $sessions OnConnectTimeout $sid
            return
        }
        $sessions Fail $sid "the offer was not answered within [expr {[$self OfferWaitMs] / 1000}] s" \
            timeout [expr {[$sessions get $sid direction] eq "send"}]
    }
}
namespace eval ::tacky_jinglefile_offers { namespace path [list ::tacky_jinglefile {*}[namespace path]] }
