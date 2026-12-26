# tacky_bob - XEP-0231 Bits of Binary, for any entity ($client: a client's
# tacky_client, or a component's entity): the blobs we serve by cid, and, for
# a client, the ones we keep or fetch of someone else's.
#
# Two halves, both over tacky/xmpp/base/bob-element.tcl's primitives (::tacky::bob::*),
# this module's whole implementation:
#
#   $E bob put TYPE BYTES ?-max-age S?   -> cid, served from now on (this
#       session): a client's thumbnail (jinglefile.tcl), a component's QR
#       code (a gateway's sign-in). An <iq type='get'><data cid=../></iq>
#       for it is answered from the store from the start (any other cid is
#       item-not-found); the feature itself is announced only once something
#       is actually served (see below), never from an entity that would only
#       ever answer item-not-found.
#   $E bob get CID                       -> {mime base64} of a cid we serve
#       or, for a client, have kept from a fetch; {} for neither.
#   $E bob drop CID                      -> stop serving it.
#   $E bob data CID                      -> the <data/> node (::tacky::bob::data)
#       for a cid we serve, as `tacky::xmpp::component bob H data CID` and
#       discovery/adhoc.tcl's STAGE `data {CID ..}` both want it; a cid we do
#       not serve is a Tcl error (the caller's bug, not a wire refusal).
#
# The client's receiving side (moved from file.tcl's BobPublish/OnBobGet/
# BobGet/BobKeep/BobFetch, 2026-10-07's split): a thumbnail not inlined in a
# stanza is the only thing fetched here today (jinglefile.tcl, message.tcl),
# so `keep` still gates on is_thumb_mime/thumb_max_bytes (datauris.tcl) the way
# BobKeep did; a future caller wanting another shape of blob kept is reason
# to lift that, not to re-add it elsewhere.
#
#   $E bob keep DATA                      -> {mime base64} of an inbound
#       <data/> checked against its own cid and kept for its max-age (a day
#       at most, BOB_MAX_AGE), or {} for one refused (not base64, too big,
#       the wrong hash, no type or not a type we draw). XEP-0231 §3:
#       max-age 0 is not cached. Expired blobs are swept on a keep.
#   $E bob fetch FULL CID CB                     -> CB gets {mime base64}
#       or {}; a kept blob (served or fetched already) answers at once, a
#       second fetch of a cid already in flight from the same peer waits on
#       the first, and past BOB_FETCH_MAX_PER_PEER in flight to one bare JID
#       the answer is {} without asking.
#
# `keep`/`fetch`'s cache survives a reconnect only for a client (module state
# `bob`, [$client store]); a component has none, so what it is asked for by
# `fetch` is asked again every time -- moot today, since nothing calls
# `fetch` on a component (services/component/component-bob.tcl offers put/get/drop/data alone).
#
# The feature: a client always carried it (file.tcl did, unconditionally,
# before this split; `$client caps addFeature` here keeps that, deferred to
# <DiscoReady> as caps.tcl defers every feature). A component has no caps
# module to hold it unflushed the same way, and advertising urn:xmpp:bob
# before anything is served would be a lie disco#info cannot take back
# before the next request; so there the feature waits for the first
# successful `put`, straight onto disco (already wired by the time a part's
# New runs, component.tcl's Parts order being disco, bob, adhoc).

tacky::type tacky_bob {
    option -client -readonly yes

    typevariable NS urn:xmpp:bob
    # How long a kept blob lives: the default for a <data/> without a
    # max-age, and the most a peer's max-age is taken for. A peer's own
    # max-age was kept as given, so a contact's thumbnails could stay for
    # years; a thumbnail is fetched again
    # after a day at worst.
    typevariable BOB_MAX_AGE 86400
    # Expired blobs are swept from the store at most this often (on a
    # `keep`), since one is deleted on reading only when that exact cid is
    # asked for again.
    typevariable BOB_SWEEP_SECONDS 3600
    # Fetches in flight to one bare JID: each distinct cid a peer names is an
    # IQ, held for the IQ timeout, so a peer naming many could keep that many
    # requests of ours waiting (N18). A message carries a thumbnail or a
    # few; past 8 a fetch answers {} at once.
    typevariable BOB_FETCH_MAX_PER_PEER 8

    variable client
    variable Store
    variable Waiters -array {}
    # bare JID -> fetches in flight to it.
    variable InFlight -array {}
    variable LastSweep 0
    # Whether the feature is announced yet: a client's is, from the start
    # (caps.addFeature below); a component's waits for Announce, called by
    # the first successful `put`.
    variable Announced 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set Store [::tacky::bob::store new]
        array set Waiters {}
        # A client's caps.addFeature (deferred to <DiscoReady>, as every
        # feature is; file.tcl carried urn:xmpp:bob unconditionally before
        # this split, so a client keeps doing so). A component has no caps
        # module to hold it unflushed the same way, so there Announce waits
        # for something to actually be served.
        if {![catch {$client caps addFeature $NS}]} { set Announced 1 }
        $client iq handler get $NS [mymethod OnGet]
    }

    destructor {
        catch {$client iq unhandler get $NS}
        catch {::tacky::bob::store destroy $Store}
    }

    # Whether the entity keeps module state across a reconnect: a client
    # does ([$client store]), a component does not.
    method HasStore {} { return [expr {![catch {$client store}]}] }

    # snit reserves the argument name "type" (its own type-name variable):
    # mime here, TYPE in the header, is the same thing.
    method put {mime bytes args} {
        set cid [::tacky::bob::store put $Store $mime $bytes {*}$args]
        $self Announce
        return $cid
    }

    # The feature, the first time anything is actually served (a client
    # already carries it from construction, Announced 1 there already).
    method Announce {} {
        if {$Announced} return
        set Announced 1
        $client disco feature $NS
    }

    method drop {cid} {
        ::tacky::bob::store drop $Store $cid
        return
    }

    method data {cid} {
        set e [::tacky::bob::store get $Store $cid]
        if {$e eq {}} { error "not served: $cid" }
        return [::tacky::bob::data $cid [dict get $e type] [dict get $e bytes] [dict get $e max-age]]
    }

    method get {cid} {
        set e [::tacky::bob::store get $Store $cid]
        if {$e ne {}} {
            return [list [dict get $e type] [binary encode base64 [dict get $e bytes]]]
        }
        if {$cid eq "" || ![$self HasStore]} { return {} }
        if {[catch {[$client store] module_get_text [$client account_id] bob $cid} text]
                || $text eq ""} {
            return {}
        }
        lassign $text mime b64 expires
        if {![::tacky::xmpp::isint $expires] || $expires <= [tacky::clock seconds]} {
            catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
                [$client account_id] bob $cid]]}
            return {}
        }
        return [list $mime $b64]
    }

    # An <iq type='get'><data xmlns='urn:xmpp:bob' cid=.../></iq>: a cid we
    # serve, or item-not-found (the shared failure rule, tacky/xmpp/base/fail.tcl:
    # both routers answer it).
    method OnGet {stanza} {
        set node [::tacky::bob::answer $Store $stanza]
        if {$node eq ""} { ::tacky::xmpp::fail item-not-found }
        $client iq respond -for $stanza -payload $node
    }

    method keep {node} {
        set cid [xsearch $node -get @cid]
        set mime [string tolower [xsearch $node -get @type]]
        if {$mime eq "" || ![is_thumb_mime $mime]} { return {} }
        if {[catch {::tacky::bob::check $cid [xsearch $node -get body] [thumb_max_bytes]} bytes]} {
            return {}
        }
        set b64 [binary encode base64 $bytes]
        set age [xsearch $node -get @max-age]
        if {![::tacky::xmpp::isint $age] || $age < 0 || $age > $BOB_MAX_AGE} {
            set age $BOB_MAX_AGE
        }
        # XEP-0231 §3: max-age 0 is not to be cached.
        if {$age > 0 && [::tacky::bob::store get $Store $cid] eq {} && [$self HasStore]} {
            $self Sweep
            catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client account_id] bob $cid [list $mime $b64 [expr {[tacky::clock seconds] + $age}]]]]}
        }
        return [list $mime $b64]
    }

    # Delete the kept blobs whose time has passed, once per
    # BOB_SWEEP_SECONDS.
    method Sweep {} {
        set now [tacky::clock seconds]
        if {$now - $LastSweep < $BOB_SWEEP_SECONDS} return
        set LastSweep $now
        set ops {}
        if {[catch {[$client store] module_prefix [$client account_id] bob} rows]} return
        foreach {cid value} $rows {
            set expires [lindex [encoding convertfrom utf-8 $value] 2]
            if {![::tacky::xmpp::isint $expires] || $expires <= $now} {
                lappend ops [::tacky::core::storage::op_module_delete [$client account_id] bob $cid]
            }
        }
        if {[llength $ops]} { catch {[$client store] commit $ops} }
    }

    method fetch {from cid cmd} {
        set have [$self get $cid]
        if {$have ne {} || $from eq "" || ![jid valid $from] || ![::tacky::bob::valid $cid]} {
            if {$cmd ne ""} { tacky::clock after idle [list {*}$cmd $have] }
            return
        }
        set key $from|$cid
        if {[info exists Waiters($key)]} {
            lappend Waiters($key) $cmd
            return
        }
        set peer [jid norm [jid bare $from]]
        if {[info exists InFlight($peer)] && $InFlight($peer) >= $BOB_FETCH_MAX_PER_PEER} {
            catch {jlog inform "bob: $BOB_FETCH_MAX_PER_PEER fetches already in flight to $peer; not asking for $cid"}
            if {$cmd ne ""} { tacky::clock after idle [list {*}$cmd {}] }
            return
        }
        incr InFlight($peer)
        set Waiters($key) [list $cmd]
        $client iq request -type get -to $from \
            -payload [j data -ns $NS -cid $cid] \
            -command [mymethod OnFetched $key $cid $peer]
    }

    method OnFetched {key cid peer stanza} {
        if {[info exists InFlight($peer)] && [incr InFlight($peer) -1] <= 0} {
            unset InFlight($peer)
        }
        set waiters [expr {[info exists Waiters($key)] ? $Waiters($key) : {}}]
        unset -nocomplain Waiters($key)
        set got {}
        if {[xsearch $stanza -get @type] eq "result"} {
            set node [xsearch $stanza data -ns $NS -get node]
            # The answer names the cid we asked for, or it is not the answer.
            if {$node ne "" && [xsearch $node -get @cid] eq $cid} {
                set got [$self keep $node]
            }
        }
        foreach cmd $waiters {
            if {$cmd ne ""} { catch {{*}$cmd $got} }
        }
    }
}
