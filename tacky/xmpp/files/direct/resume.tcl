# A file asked for again (XEP-0234 section 5) and a start kept to go on from: the
# offers and sends remembered, both bounded, in the account's store.
#
# A received offer that named a hash we compute is remembered with its
# row (module state p2p_offer: the offering device, the file's name,
# size, type and hashes), and a plain file we sent with its row
# (p2p_sent, under the receiver's bare JID and the wire's sha-256, with
# the full JID it went to). When
# the transfer of such an offer ends without the file -- declined,
# cancelled, failed, expired -- the host may ask the offering device for
# it again (`file request_direct`, Request): a session-initiate with
# senders=responder whose <file/> names the hashes. The device serves
# it only from p2p_sent -- a file it sent to that same full JID (not
# another resource of the account: anyone the peer's server lets speak
# as one would otherwise have it), still at its path and still hashing
# to what was asked (hashed again only once it was written to since, its size
# and time kept beside it: a request is the peer's to repeat) -- and answers
# anything else with cancel and <file-not-available/>; nothing else of
# its disk can be named. A JET file is neither remembered nor served
# (its bytes were under a key of that session only).
#
# A plain receive that fails after its first bytes keeps its .part
# (p2p_partial, under the peer's bare JID, the hash and the size; at
# most PARTIALS_MAX, the oldest dropped) unless the peer or the user
# ended it or the bytes did not verify. The next offer or request of
# the same file from that JID takes it: the accept, or the request,
# carries <range offset=N/>, and the sender starts at N. The whole file
# is verified at the end as ever.

tacky::type tacky_jinglefile_resume {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes
    # Its sessions (sessions.tcl).
    option -sessions -readonly yes

    variable client
    variable facade
    variable sessions

    typevariable NS_FT_ERR  urn:xmpp:jingle:apps:file-transfer:errors:0
    # Kept for asking again and resuming (Request, MaybeKeepPartial).
    typevariable SENT_MAX     64

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
        set sessions $options(-sessions)
    }

    destructor { cancel_instance_timers $selfns }

    # Request -chat CHAT -timestamp TS: ask the device that offered the
    # row's file for it again. Answers the transfer's id, or an error
    # saying why not.
    method Request {args} {
        array set opts {-chat "" -timestamp ""}
        array set opts $args
        set chat $opts(-chat)
        set ts $opts(-timestamp)
        set info [$self StateGet p2p_offer "$chat|$ts"]
        if {$info eq ""} { error "no direct offer to ask again for" }
        dict for {other os} [$sessions all] {
            if {[dict get $os chat] eq $chat && [dict get $os row_ts] eq $ts} {
                error "a transfer of it is in progress"
            }
        }
        set peer [dict get $info peer]
        set size [dict get $info size]
        set transports [$facade Transports $peer $size]
        if {[llength $transports] == 0} {
            error "the offering device is not online, or offers no transport we can use"
        }
        set sid [$sessions NewSid]
        set s [$sessions NewSession $sid $peer 1 recv]
        dict set s senders responder
        dict set s chat $chat
        dict set s row_ts $ts
        dict set s name [dict get $info name]
        dict set s size $size
        dict set s mime [dict get $info mime]
        dict set s offered_hashes [dict get $info hashes]
        dict set s wiresize $size
        dict set s transports $transports
        dict set s transport [lindex $transports 0]
        dict set s seal [$facade SealWanted $peer]
        $sessions put $sid $s
        $sessions rowOf $sid $chat $ts $peer
        $self TakePartial $sid
        if {[catch {$facade OpenPart $sid} err]} {
            $sessions forget $sid
            error "cannot write: $err"
        }
        set id [$client file p2p_open -direction download \
            -transport [$sessions TransportName [dict get $s transport]] \
            -peer $peer -total $size -sid $sid -message $ts -chat $chat]
        $sessions set $sid transfer_id $id
        catch {$client message MarkP2pRetry -chat $chat -timestamp $ts -sid $sid}
        $sessions ArmConnectTimer $sid
        $sessions set $sid state offering
        [$facade way [dict get $s transport]] offer $sid initiate
        return $id
    }

    # A session-initiate with senders=responder: the peer asks for a file.
    method HandleRequest {stanza jingle sid from content fileNode} {
        set bare [jid norm [jid bare $from]]
        set cname [xsearch $content -get @name]
        set found ""
        foreach pair [hash_nodes $fileNode] {
            lassign $pair algo value
            if {$algo ne "sha-256"} continue
            set found [$self StateGet p2p_sent "$bare|sha-256|$value"]
            if {$found ne ""} { set want $value; break }
        }
        # Asked by the very device it was sent to (an entry from before the
        # device was kept names none, and is served to nobody), held, at its
        # path, the same bytes: only then is it served.
        if {$found ne "" && (![dict exists $found peer]
                || [jid norm [dict get $found peer]] ne [jid norm $from]
                || [llength [xsearch $content security -ns $::tacky_jinglefile::NS_JET]] > 0
                || ![$self StillSent $sid "$bare|sha-256|$want" $found $want])} {
            set found ""
        }
        if {$found eq ""} {
            jlog inform "direct transfer $sid: $from asked for a file we do not hold for it"
            $sessions AckIq $stanza
            $sessions SendTerminate $sid $from cancel [j file-not-available -ns $NS_FT_ERR]
            return
        }
        set s [$sessions NewSession $sid $from 0 send]
        dict set s senders responder
        dict set s content_name $cname
        dict set s desc [xsearch $content description -ns $::tacky_jinglefile::NS_FT -get node]
        dict set s chat [dict get $found chat]
        dict set s row_ts [dict get $found ts]
        dict set s name [dict get $found name]
        dict set s mime [dict get $found mime]
        dict set s path [dict get $found path]
        dict set s wirepath [dict get $found path]
        dict set s size [file size [dict get $found path]]
        dict set s wiresize [dict get $s size]
        dict set s wire_hash $want
        lassign [$facade Pick $jingle $from $content [$facade SealWanted $from]] transport verdict fields
        if {$verdict ne "ok"} {
            if {$fields ne ""} { jlog inform "direct transfer $sid: $from's request refused: $fields" }
            $sessions AckIq $stanza
            $sessions SendTerminate $sid $from [expr {$transport eq "" ? "unsupported-transports" : "security-error"}]
            return
        }
        set s [dict merge $s [dict create transport $transport] $fields]
        $sessions put $sid $s
        $sessions AckIq $stanza
        $facade TakeRange $sid $fileNode
        set id [$client file p2p_open -direction upload \
            -transport [$sessions TransportName [dict get $s transport]] \
            -peer $from -total [dict get $s size] -path [dict get $s path] -sid $sid \
            -message [dict get $s row_ts] -chat [dict get $s chat]]
        $sessions set $sid transfer_id $id
        jlog inform "direct transfer $sid: $from asked again for [dict get $s name]; sending it"
        $sessions set $sid state connecting
        $sessions ArmConnectTimer $sid
        [$facade way [dict get $s transport]] answer $sid accept
    }

    # The offer of a received session, kept with its row for Request when it
    # named a hash we compute and is not under JET.
    method KeepOffer {sid} {
        set s [$sessions get $sid]
        if {[dict get $s jet] || [dict get $s row_ts] eq ""} return
        set hashes [dict get $s offered_hashes]
        if {[hash_check $hashes ""] eq "unknown"} return
        $self StatePut p2p_offer "[dict get $s chat]|[dict get $s row_ts]" \
            [dict create peer [dict get $s peer] name [dict get $s name] size [dict get $s size] \
                mime [dict get $s mime] hashes $hashes ts [dict get $s row_ts]]
        $self StateTrim p2p_offer $::tacky_jinglefile::OFFER_MAX
    }

    # Whether the file of FOUND, the entry KEY of p2p_sent, still hashes to
    # WANT. Read whole only where its size is the same and its time is not (or
    # neither was kept, an entry from before 1.5): then the new time is kept,
    # and a file that is another now loses its entry.
    method StillSent {sid key found want} {
        lassign [FileStat [dict get $found path]] size mtime
        if {$size eq "" || $size != [dict getdef $found size $size]} { return 0 }
        if {[dict getdef $found mtime ""] eq $mtime} { return 1 }
        if {[$facade WireHash $sid [dict get $found path]] ne $want} {
            $self StateDrop p2p_sent $key
            return 0
        }
        $self StatePut p2p_sent $key [dict replace $found size $size mtime $mtime]
        return 1
    }

    # {size mtime} of the file PATH, {} for none.
    proc FileStat {path} {
        if {![file isfile $path] || [catch {file stat $path st}]} { return {} }
        list $st(size) $st(mtime)
    }

    # A plain file we sent, for a request from its receiver (HandleRequest).
    method KeepSent {sid} {
        set s [$sessions get $sid]
        if {[dict get $s wire_hash] eq ""} return
        set key "[jid norm [jid bare [dict get $s peer]]]|sha-256|[dict get $s wire_hash]"
        $self StatePut p2p_sent $key [dict create path [dict get $s path] chat [dict get $s chat] \
            ts [dict get $s row_ts] name [dict get $s name] mime [dict get $s mime] \
            peer [dict get $s peer] {*}[if {[llength [set st [FileStat [dict get $s path]]]]} {
                list size [lindex $st 0] mtime [lindex $st 1]
            }]]
        $self StateTrim p2p_sent $SENT_MAX
    }

    # The resume key of a receive: the peer's bare JID, a hash of the file
    # we compute, the wire size; "" when there is none or under JET.
    method ResumeKey {sid} {
        set s [$sessions get $sid]
        if {[dict get $s jet]} { return "" }
        foreach pair [dict get $s offered_hashes] {
            lassign $pair algo value
            if {$algo in [hash_algos]} {
                return "[jid norm [jid bare [dict get $s peer]]]|$algo|$value|[dict get $s wiresize]"
            }
        }
        return ""
    }

    # A kept start of this file, taken by the session: its .part, the count,
    # the offset its <range/> asks from.
    method TakePartial {sid} {
        set key [$self ResumeKey $sid]
        $sessions set $sid resume_key $key
        if {$key eq ""} return
        set part [$self StateGet p2p_partial $key]
        if {$part eq ""} return
        $self StateDrop p2p_partial $key
        if {![file isfile $part]} return
        set n [file size $part]
        if {$n <= 0 || $n >= [$sessions get $sid wiresize]} {
            catch {file delete -- $part}
            return
        }
        $sessions set $sid part $part
        $sessions set $sid received $n
        $sessions set $sid range_offset $n
    }

    # A receive that failed after its first bytes keeps them for a resume,
    # unless it was ended on purpose or its bytes were refused.
    method MaybeKeepPartial {sid why} {
        set s [$sessions get $sid]
        set key [dict get $s resume_key]
        if {$key eq "" || [dict get $s part] eq "" || ![file isfile [dict get $s part]]} return
        if {$why in {cancelled declined unconfirmed "checksum mismatch" "more bytes than announced"}
                || [string match "cannot *" $why]} return
        $facade shut $sid
        if {[file size [dict get $s part]] <= 0} return
        $sessions set $sid keep_part 1
        $self StatePut p2p_partial $key [dict get $s part]
        # At most PARTIALS_MAX starts are kept; the oldest go, files and all.
        set all [$self StateList p2p_partial]
        if {[dict size $all] > $::tacky_jinglefile::PARTIALS_MAX} {
            set aged {}
            dict for {k p} $all {
                lappend aged [list [expr {[file exists $p] ? [file mtime $p] : 0}] $k $p]
            }
            foreach e [lrange [lsort -integer -index 0 $aged] 0 end-$::tacky_jinglefile::PARTIALS_MAX] {
                lassign $e - k p
                catch {file delete -- $p}
                $self StateDrop p2p_partial $k
            }
        }
    }

    # Module state of this account (the store's), text values.
    method StateGet {module key} {
        if {[catch {[$client store] module_get_text [$client account_id] $module $key} v]} { return "" }
        return $v
    }

    method StatePut {module key value} {
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] $module $key $value]]}
    }

    method StateDrop {module key} {
        catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
            [$client account_id] $module $key]]}
    }

    method StateList {module} {
        set out [dict create]
        if {[catch {[$client store] module_prefix [$client account_id] $module} rows]} { return $out }
        foreach {k v} $rows { dict set out $k [encoding convertfrom utf-8 $v] }
        return $out
    }

    # The oldest (by row timestamp) past $max go.
    method StateTrim {module max} {
        set all [$self StateList $module]
        if {[dict size $all] <= $max} return
        set aged {}
        dict for {k v} $all {
            set ts [dict getdef $v ts 0]
            if {![::tacky::xmpp::isint $ts]} { set ts 0 }
            lappend aged [list $ts $k]
        }
        # By number: a row timestamp is microseconds, and a seeded or old
        # entry's ts may be shorter (or 0), which sorts wrongly as a string.
        foreach e [lrange [lsort -integer -index 0 $aged] 0 end-$max] {
            $self StateDrop $module [lindex $e 1]
        }
    }
}
namespace eval ::tacky_jinglefile_resume { namespace path [list ::tacky_jinglefile {*}[namespace path]] }
