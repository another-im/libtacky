if 0 {
    tacky_matrix_claims - one-time keys asked of others and given to them, to
    begin an Olm session with (megolm-0 4): the part `claims`.

    Asked (Claim): per device, of the service the other's own server is or
    lists, then of the device itself while it is online (LIVE_WAIT_MS for its
    answer), then the fallback key of its item. A server that said it has none is not asked again this
    stream, a listed one is remembered for a day.

    Given (OnNativeIq): a live claim of another gets one fresh key of this
    device, stored as given before it goes, within bounds a minute, of one
    asker and of all, and of those no message has used yet; past them, and
    while keys of the pool are on their way, the fallback key.

    The face:
      start, stop            the stream came, went
      Claim DEVS CMD         {mxid dev ...}; CMD hears {{mxid dev key} ...}
      OnNativeIq STANZA      an iq of megolm/0 to this device
      LiveUsedOps PUB        the op that says a given key was used
      FullJidOf MXID DEV     the online resource that is that device

    What it holds to: a key counts when that device signed it, whoever hands
    it over; a live one from that very device alone.

    In the store: the row `live` (rows.tcl's head).
}

tacky::type tacky_matrix_claims {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -keypool -readonly yes
    option -olmdevice -readonly yes
    option -olmusers -readonly yes

    variable client
    # The facade (matrix.tcl): everything of the module this part does not own.
    variable matrix
    # The module's rows (rows.tcl).
    variable olmrows
    # The part `users`.
    variable olmusers
    # The part `device`.
    variable olmdevice
    # The part `pool`.
    variable keypool

    # The claims in flight, token -> {left out cmd}; the domains that
    # answered no claim service this session.
    variable ClaimSeq 0
    variable ClaimWait {}
    variable NoClaim {}
    # asker -> the times of its live claims of the last minute; those of all.
    variable ClaimsBy {}
    variable ClaimsAll {}
    # Other domains' listed claim services: domain -> {jid J|"" until MS};
    # the lookups running, domain -> {id wait late jids state timer}.
    variable ListedAt {}
    variable ListedWalk {}
    variable ListedSeq 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set keypool $options(-keypool)
        set olmdevice $options(-olmdevice)
        set olmusers $options(-olmusers)
    }

    destructor {
        $self ListedStop
    }

    method start {} {
        set ClaimWait [dict create]
        set NoClaim [dict create]
        $self ListedStop
    }
    method stop {} { $self ListedStop }

    # Claim one-time keys for DEVS ({mxid dev ...}); CMD hears the list of
    # {mxid dev key} claimed (a KeyObject's key, its signature checked).
    method Claim {devs cmd} {
        if {![llength $devs]} { {*}$cmd {}; return }
        $self ClaimNative $devs $cmd
    }

    # A claim for native devices ({mxid dev ...}): the server's claim, the
    # claim service that server lists, the live claim, the fallback key, in
    # that order per device; CMD hears the {mxid dev key} list. A domain
    # whose server answered that it has no claim service is not asked again
    # this session, until what it lists is due to be looked up again.
    method ClaimNative {devs cmd} {
        set tok [incr ClaimSeq]
        dict set ClaimWait $tok [dict create left [expr {[llength $devs] / 2}] out {} cmd $cmd]
        $self ClaimSlice $tok $devs
    }

    method ClaimSlice {tok devs} {
        # (A new session's claims are its own: ClaimWait was emptied.)
        if {![dict exists $ClaimWait $tok]} return
        set n [expr {2 * $::tacky::xmpp::client::matrix::OLM_SLICE}]
        if {[llength $devs] > $n} { $matrix LaterDo [mymethod ClaimSlice $tok [lrange $devs $n end]] }
        foreach {m d} [lrange $devs 0 $n-1] {
            set jid [$olmusers JidOf $m]
            if {$jid eq ""} { $self ClaimLive $tok $m $d; continue }
            if {[$olmusers HasOwnServer $jid]} {
                set domain [jid domain $jid]
                if {[dict exists $ListedAt $domain]
                        && [tacky::clock milliseconds] >= [dict get $ListedAt $domain until]} {
                    dict unset ListedAt $domain
                    dict unset NoClaim $domain
                }
                if {[dict exists $NoClaim $domain]} {
                    if {[dict get $NoClaim $domain] eq "service-unavailable"} {
                        $self ClaimListed $tok $m $d
                    } else {
                        $self ClaimLive $tok $m $d
                    }
                    continue
                }
            }
            $matrix Iq get $jid [$self ClaimPayload $d] [mymethod OnClaim server $tok $m $d]
        }
    }

    method ClaimPayload {dev} {
        j claim -ns $::tacky::xmpp::client::matrix::NSM { j key -device $dev }
    }

    # The claim of (M, D) at the service the claimed account's own server
    # lists, never one of ours or anybody else's word: the entity of that
    # domain's disco#items with the feature whose JID is lowest, the rule
    # its device follows. Looked up once and remembered (ListedAt); claims
    # that come meanwhile wait for it, LISTED_WAIT_MS at most.
    method ClaimListed {tok m d} {
        set domain [jid domain [$olmusers JidOf $m]]
        if {[dict exists $ListedAt $domain]} {
            $self ClaimFromListed [dict get $ListedAt $domain jid] $tok $m $d
            return
        }
        if {[dict exists $ListedWalk $domain]} {
            if {[dict get $ListedWalk $domain late]} {
                $self ClaimLive $tok $m $d
            } else {
                dict set ListedWalk $domain wait [linsert [dict get $ListedWalk $domain wait] end [list $tok $m $d]]
            }
            return
        }
        set id [incr ListedSeq]
        dict set ListedWalk $domain [dict create id $id wait [list [list $tok $m $d]] late 0 jids {} state {} \
            timer [tacky::clock after $::tacky::xmpp::client::matrix::LISTED_WAIT_MS [mymethod ListedLate $domain $id]]]
        $client disco collect $domain "" [mymethod ListedItems $domain $id] [mymethod ListedFailed $domain $id] 0
    }

    # The lookups of other domains' claim services dropped with the stream
    # their claims went with.
    method ListedStop {} {
        dict for {domain w} $ListedWalk {
            if {[dict get $w timer] ne ""} { tacky::clock after cancel [dict get $w timer] }
        }
        set ListedWalk {}
    }

    method ListedIs {domain id} {
        expr {[dict exists $ListedWalk $domain] && [dict get $ListedWalk $domain id] == $id}
    }

    # The claims stop waiting; the walk goes on for the next ones.
    method ListedLate {domain id} {
        if {![$self ListedIs $domain $id]} return
        set wait [dict get $ListedWalk $domain wait]
        dict set ListedWalk $domain late 1
        dict set ListedWalk $domain wait {}
        dict set ListedWalk $domain timer ""
        foreach w $wait { $self ClaimLive {*}$w }
    }

    method ListedFailed {domain id message} {
        if {[$self ListedIs $domain $id]} { $self ListedDone $domain "" 0 }
    }

    method ListedItems {domain id items} {
        if {![$self ListedIs $domain $id]} return
        set jids {}
        foreach it $items {
            if {[dict get $it node] ne "" || [catch {jid norm [dict get $it jid]} j]} continue
            lappend jids $j
        }
        dict set ListedWalk $domain jids [lrange [::tacky::xmpp::megolm::claim_order $jids] 0 \
            [expr {$::tacky::xmpp::client::matrix::LISTED_MAX - 1}]]
        $self ListedNext $domain $id
    }

    # The lowest JID with the feature once every lower one has answered;
    # until then LISTED_ASKS disco#info at a time, lowest first.
    method ListedNext {domain id} {
        set asked 0
        set sure 1
        foreach j [dict get $ListedWalk $domain jids] {
            set st [dict getdef [dict get $ListedWalk $domain state] $j ""]
            if {$st eq "yes" && !$asked} { $self ListedDone $domain $j $sure; return }
            if {$st eq "unsure"} { set sure 0 }
            if {$st in {yes no unsure}} continue
            if {[incr asked] > $::tacky::xmpp::client::matrix::LISTED_ASKS} return
            if {$st eq "asked"} continue
            dict set ListedWalk $domain state $j asked
            ::tacky::disco::ask $client $j [mymethod ListedInfo $domain $id $j]
            # (An answer kept this session comes at once, and may have
            # ended the walk or gone on with it.)
            if {![$self ListedIs $domain $id]
                    || [dict get $ListedWalk $domain state $j] ne "asked"} return
        }
        if {!$asked} { $self ListedDone $domain "" $sure }
    }

    method ListedInfo {domain id j stanza} {
        if {![$self ListedIs $domain $id]} return
        if {[xsearch $stanza -get @type] eq "result"} {
            set st [expr {$::tacky::xmpp::megolm::F_CLAIM in [xsearch $stanza query feature -gather @var] ? "yes" : "no"}]
        } else {
            set st [expr {[lindex [$matrix ErrorOf $stanza] 0] in {feature-not-implemented item-not-found} ? "no" : "unsure"}]
        }
        dict set ListedWalk $domain state $j $st
        $self ListedNext $domain $id
    }

    # What DOMAIN lists: SVC, or "" for no claim service. Remembered for a
    # day, or an hour when there is none or not everybody answered.
    method ListedDone {domain svc sure} {
        set w [dict get $ListedWalk $domain]
        dict unset ListedWalk $domain
        if {[dict get $w timer] ne ""} { tacky::clock after cancel [dict get $w timer] }
        set keep [expr {$svc ne "" && $sure ? $::tacky::xmpp::client::matrix::LISTED_KEEP_MS
            : $::tacky::xmpp::client::matrix::LISTED_RETRY_MS}]
        dict set ListedAt $domain [dict create jid $svc until [expr {[tacky::clock milliseconds] + $keep}]]
        foreach c [dict get $w wait] { $self ClaimFromListed $svc {*}$c }
    }

    method ClaimFromListed {svc tok m d} {
        if {$svc eq ""} { $self ClaimLive $tok $m $d; return }
        $matrix Iq get $svc [j claim -ns $::tacky::xmpp::client::matrix::NSM -jid [$olmusers JidOf $m] { j key -device $d }] \
            [mymethod OnClaim listed $tok $m $d]
    }

    # The full JID of device DEV of MXID among the resources we see of its
    # account (megolm-0 §1.2's strong rule), "" for none.
    method FullJidOf {mxid dev} {
        set jid [$olmusers JidOf $mxid]
        set d [$olmrows Get device/$mxid/$dev]
        if {$jid eq "" || $d eq ""} { return "" }
        set resources {}
        catch {set resources [dict keys [$client presence resources -jid $jid]]}
        foreach r $resources {
            if {$r eq ""} continue
            if {[::tacky::xmpp::megolm::bound_to $jid/$r $dev [dict get $d ed25519]]} { return $jid/$r }
        }
        return ""
    }

    method ClaimLive {tok m d} {
        set full [$self FullJidOf $m $d]
        if {$full eq "" || $full eq [jid norm [$client cget -jid]]} {
            $self ClaimDone $tok $m $d [$self FallbackOf $m $d]
            return
        }
        $matrix Iq get $full [$self ClaimPayload $d] [mymethod OnClaimLive $full $tok $m $d] \
            -timeout $::tacky::xmpp::client::matrix::LIVE_WAIT_MS
    }

    # The answer of the resource FULL. By megolm-0 §2.1 the device must be
    # §1.2's for that JID, by its keys as they are known now: a node read
    # while the claim was out may have changed or blocked them.
    method OnClaimLive {full tok m d verdict answer} {
        set dev [$olmrows Get device/$m/$d]
        if {$verdict eq "ok" && ($dev eq "" || [dict getdef $dev trust ""] eq "blocked"
                || [catch {jid norm [xsearch $answer -get @from]} from] || $from ne [jid norm $full]
                || ![::tacky::xmpp::megolm::bound_to $full $d [dict get $dev ed25519]])} {
            jlog inform "matrix: a live claim's answer for $m $d is not that device's; not taken"
            set verdict refused
        }
        $self OnClaim live $tok $m $d $verdict $answer
    }

    method FallbackOf {m d} {
        dict getdef [dict getdef [$olmrows Get devx/$m/$d] fallback {}] key ""
    }

    method OnClaim {how tok m d verdict answer} {
        set key ""
        if {$verdict eq "ok"} {
            set dev [$olmrows Get device/$m/$d]
            foreach k [xsearch $answer claim key] {
                if {[xsearch $k -get @device] ne $d || $dev eq ""} continue
                if {[catch {
                    set obj [::tacky::xmpp::matrix::jparse [xsearch $k -get body]]
                    ::tacky::xmpp::matrix::check_key_object $obj $m $d [dict get $dev ed25519]
                } key]} {
                    jlog inform "matrix: a claimed key of $m $d refused: $key"
                    set key ""
                }
                break
            }
        } elseif {$how eq "server"} {
            # No claim service there (RFC 6121: service-unavailable for an
            # iq to a bare JID nobody answers): not asked again this session;
            # on that word alone the service it lists is.
            # (A gateway's user is asked every time: the gateway is the
            # only way to its keys.)
            set jid [$olmusers JidOf $m]
            if {$jid ne "" && [$olmusers HasOwnServer $jid]} {
                dict set NoClaim [jid domain $jid] [lindex $answer 0]
                if {[lindex $answer 0] eq "service-unavailable"} {
                    $self ClaimListed $tok $m $d
                    return
                }
            }
        } elseif {$how eq "listed"} {
            jlog inform "matrix: the claim service for $m gave no key: [ErrorText $answer]"
            if {[lindex $answer 0] in {service-unavailable feature-not-implemented remote-server-not-found
                    remote-server-timeout}} {
                # Gone, or no claim service any more: left alone for a while.
                dict set ListedAt [jid domain [$olmusers JidOf $m]] [dict create jid "" \
                    until [expr {[tacky::clock milliseconds] + $::tacky::xmpp::client::matrix::LISTED_RETRY_MS}]]
            }
        }
        if {$key eq "" && $how in {server listed}} {
            $self ClaimLive $tok $m $d
            return
        }
        if {$key eq ""} { set key [$self FallbackOf $m $d] }
        $self ClaimDone $tok $m $d $key
    }

    method ClaimDone {tok m d key} {
        if {![dict exists $ClaimWait $tok]} return
        set w [dict get $ClaimWait $tok]
        if {$key ne ""} { dict lappend w out [list $m $d $key] }
        dict incr w left -1
        if {[dict get $w left] > 0} {
            dict set ClaimWait $tok $w
            return
        }
        dict unset ClaimWait $tok
        {*}[dict get $w cmd] [dict get $w out]
    }

    # The keys given to live claims and not used yet, of the last 24 hours:
    # {pub {ms asker} ...}, oldest first. One stamped in the future (the clock
    # was put back) counts from now, as PoolSent has it.
    method LiveOpen {now} {
        set out [dict create]
        dict for {pub e} [$olmrows Get live {}] {
            lassign $e at who
            if {$now - $at >= 86400000} continue
            dict set out $pub [list [expr {min($at, $now)}] $who]
        }
        return $out
    }

    proc AskerKey {bare} {
        string range [binary encode base64 [::tacky::crypto::digest sha-256 [encoding convertto utf-8 $bare]]] 0 15
    }

    # A pre-key message used the key PUB of a live claim: it is open no more.
    method LiveUsedOps {pub} {
        set open [$olmrows Get live {}]
        if {$pub eq "" || ![dict exists $open $pub]} { return {} }
        list [$olmrows PutOp live [dict remove $open $pub]]
    }

    # An iq of megolm/0 to this device: a live claim (megolm-0 §4.2). One
    # fresh one-time key per <key/> naming this device, at most
    # CLAIM_PER_MIN a minute per asking account and CLAIM_ALL_PER_MIN in
    # all, at most CLAIM_OPEN_EACH and CLAIM_OPEN of them given and not used
    # in a day, the fallback key over that or while keys of ours wait to be
    # published; <missing/> for any other device. The askers' table drops
    # those with nothing in the last minute when it grows past 256 (a reset
    # of it, until FR13 C7, gave 257 fresh askers a new allowance each).
    method OnNativeIq {stanza} {
        if {![$matrix Enabled] || [$olmdevice Acc] eq "" || [$olmrows OwnDevice] eq ""} { Fail service-unavailable }
        set claim [xsearch $stanza claim -ns $::tacky::xmpp::client::matrix::NSM -get node]
        if {$claim eq "" || [xsearch $stanza -get @type] ne "get"} { Fail feature-not-implemented }
        if {[catch {jid norm [jid bare [xsearch $stanza -get @from]]} asker]} { Fail bad-request }
        set now [tacky::clock milliseconds]
        set recent [lmap t [dict getdef $ClaimsBy $asker {}] { if {$now - $t >= 60000} continue; set t }]
        set ClaimsAll [lmap t $ClaimsAll { if {$now - $t >= 60000} continue; set t }]
        set own [$olmrows OwnDevice]
        set me [$olmrows OwnMxid]
        set ns $::tacky::xmpp::client::matrix::NSM
        set open [$self LiveOpen $now]
        set who [AskerKey $asker]
        set theirs [llength [lsearch -all -index 1 [dict values $open] $who]]
        set kids {}
        set n 0
        foreach k [xsearch $claim key] {
            if {[incr n] > 8} break
            set d [xsearch $k -get @device]
            if {$d ne $own} {
                lappend kids [j missing -device $d]
                continue
            }
            set fresh ""
            if {![$keypool busy] && [llength $recent] < $::tacky::xmpp::client::matrix::CLAIM_PER_MIN
                    && [llength $ClaimsAll] < $::tacky::xmpp::client::matrix::CLAIM_ALL_PER_MIN
                    && $theirs < $::tacky::xmpp::client::matrix::CLAIM_OPEN_EACH
                    && [dict size $open] < $::tacky::xmpp::client::matrix::CLAIM_OPEN
                    && ![llength [::tacky::olm account one_time_keys [$olmdevice Acc]]]} {
                ::tacky::olm account generate_one_time_keys [$olmdevice Acc] 1
                set otks [::tacky::xmpp::matrix::one_time_keys_json [$olmdevice Acc] $me $own]
                set ids [::tacky::xmpp::matrix::jkeys $otks]
                set ops {}
                if {[llength $ids] == 1} {
                    set obj [::tacky::xmpp::matrix::jget $otks [lindex $ids 0]]
                    set fresh [list [lindex $ids 0] [::tacky::xmpp::matrix::jtext $obj]]
                    dict set open [::tacky::xmpp::matrix::jval $obj key] [list $now $who]
                    incr theirs
                    lappend ops [$olmrows PutOp live $open]
                }
                ::tacky::olm account mark_published [$olmdevice Acc]
                $olmrows commit [list [$olmdevice AccountOp] {*}$ops]
                lappend recent $now
                lappend ClaimsAll $now
            }
            if {$fresh ne ""} {
                lappend kids [j key -device $own -id [lindex $fresh 0] -fallback 0 -body [lindex $fresh 1]]
                continue
            }
            set fb [::tacky::xmpp::matrix::jparse [$olmdevice FallbackText]]
            set id [lindex [::tacky::xmpp::matrix::jkeys $fb] 0]
            lappend kids [j key -device $own -id $id -fallback 1 \
                -body [::tacky::xmpp::matrix::jtext [::tacky::xmpp::matrix::jget $fb $id]]]
        }
        dict set ClaimsBy $asker $recent
        if {[dict size $ClaimsBy] > 256} {
            set ClaimsBy [dict filter $ClaimsBy script {k v} {
                expr {[llength $v] && $now - [lindex $v end] < 60000}
            }]
        }
        $client iq respond -for $stanza -payload [j claim -ns $ns { foreach kid $kids { j #as-is $kid } }]
    }

    proc Fail {cond {app ""}} {
        if {$app ne ""} {
            ::tacky::xmpp::fail $cond -app [j $app -ns $::tacky::xmpp::client::matrix::NS]
        }
        ::tacky::xmpp::fail $cond
    }
}
namespace eval ::tacky_matrix_claims { namespace path [list ::tacky_matrix {*}[namespace path]] }
