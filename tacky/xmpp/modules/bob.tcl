# taco_bob - XEP-0231 Bits of Binary, for any entity ($client: a client's
# taco_client, or a component's entity): the blobs we serve by cid, and, for
# a client, the ones we keep or fetch of someone else's.
#
# Two halves, both over tacky/xmpp/bob.tcl's primitives (::tacky::bob::*),
# this module's whole implementation:
#
#   $E bob put TYPE BYTES ?-max-age S?   -> cid, served from now on (this
#       session): a client's thumbnail (jinglefile.tcl), a component's QR
#       code (tackygram's STORAGE.md stage). The feature is announced
#       (`$client caps addFeature`, same as any other module) and an
#       <iq type='get'><data cid=../></iq> for it is answered from the store;
#       any other cid is item-not-found.
#   $E bob get CID                       -> {mime base64} of a cid we serve
#       or, for a client, have kept from a fetch; {} for neither.
#   $E bob drop CID                      -> stop serving it.
#   $E bob data CID                      -> the <data/> node (::tacky::bob::data)
#       for a cid we serve, as `tacky::xmpp::component bob H data CID` and
#       modules/adhoc.tcl's STAGE `data {CID ..}` both want it; a cid we do
#       not serve is a Tcl error (the caller's bug, not a wire refusal).
#
# The client's receiving side (moved from file.tcl's BobPublish/OnBobGet/
# BobGet/BobKeep/BobFetch, 2026-10-07's split): a thumbnail not inlined in a
# stanza is the only thing fetched here today (jinglefile.tcl, message.tcl),
# so `keep` still gates on is_thumb_mime/thumb_max_bytes (file.tcl) the way
# BobKeep did; a future caller wanting another shape of blob kept is reason
# to lift that, not to re-add it elsewhere.
#
#   $E bob keep -node DATA                -> {mime base64} of an inbound
#       <data/> checked against its own cid and kept for its max-age, or {}
#       for one refused (not base64, too big, the wrong hash, not a type we
#       draw). XEP-0231 §3: max-age 0 is not cached.
#   $E bob fetch -from FULL -cid CID -command CB -> CB gets {mime base64}
#       or {}; a kept blob (served or fetched already) answers at once, a
#       second fetch of a cid already in flight from the same peer waits on
#       the first.
#
# `keep`/`fetch`'s cache survives a reconnect only for a client (module state
# `bob`, [$client store]); a component has none, so what it is asked for by
# `fetch` is asked again every time -- moot today, since nothing calls
# `fetch` on a component (component/bob.tcl offers put/get/drop/data alone).

snit::type taco_bob {
    option -client -readonly yes

    typevariable NS urn:xmpp:bob
    typevariable BOB_MAX_AGE 86400

    variable client
    variable Store
    variable Waiters -array {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set Store [::tacky::bob::store new]
        array set Waiters {}
        # A client's caps.addFeature (deferred to <DiscoReady>; bob loads
        # before disco in modules/client.tcl's `set mods`, caps right
        # before bob). A component has no caps module (none shared yet):
        # straight onto disco, already wired by the time a part's New runs
        # (component.tcl's Parts order is disco, bob, adhoc).
        if {[catch {$client caps addFeature $NS}]} {
            $client disco feature $NS
        }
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
        return [::tacky::bob::store put $Store $mime $bytes {*}$args]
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
        if {![string is entier -strict $expires] || $expires <= [clock seconds]} {
            catch {[$client store] commit [list [::tacky::storage::op_module_delete \
                [$client account_id] bob $cid]]}
            return {}
        }
        return [list $mime $b64]
    }

    # An <iq type='get'><data xmlns='urn:xmpp:bob' cid=.../></iq>: a cid we
    # serve, or item-not-found (the shared failure rule, tacky/xmpp/fail.tcl:
    # both routers answer it).
    method OnGet {stanza} {
        set node [::tacky::bob::answer $Store $stanza]
        if {$node eq ""} { ::tacky::xmpp::fail item-not-found }
        $client iq respond -for $stanza -payload $node
    }

    method keep {args} {
        array set opts {-node ""}
        array set opts $args
        set node $opts(-node)
        set cid [xsearch $node -get @cid]
        set mime [string tolower [xsearch $node -get @type]]
        if {$mime ne "" && ![is_thumb_mime $mime]} { return {} }
        if {[catch {::tacky::bob::check $cid [xsearch $node -get body] [thumb_max_bytes]} bytes]} {
            return {}
        }
        set b64 [binary encode base64 $bytes]
        set age [xsearch $node -get @max-age]
        if {![string is entier -strict $age] || $age < 0} { set age $BOB_MAX_AGE }
        # XEP-0231 §3: max-age 0 is not to be cached.
        if {$age > 0 && [::tacky::bob::store get $Store $cid] eq {} && [$self HasStore]} {
            catch {[$client store] commit [list [::tacky::storage::op_module_put_text \
                [$client account_id] bob $cid [list $mime $b64 [expr {[clock seconds] + $age}]]]]}
        }
        return [list $mime $b64]
    }

    method fetch {args} {
        array set opts {-from "" -cid "" -command ""}
        array set opts $args
        set cid $opts(-cid)
        set cmd $opts(-command)
        set have [$self get $cid]
        if {$have ne {} || $opts(-from) eq "" || ![jid valid $opts(-from)] || ![::tacky::bob::valid $cid]} {
            if {$cmd ne ""} { after idle [list {*}$cmd $have] }
            return
        }
        set key $opts(-from)|$cid
        if {[info exists Waiters($key)]} {
            lappend Waiters($key) $cmd
            return
        }
        set Waiters($key) [list $cmd]
        $client iq request -type get -to $opts(-from) \
            -payload [j data -ns $NS -cid $cid] \
            -command [mymethod OnFetched $key $cid]
    }

    method OnFetched {key cid stanza} {
        set waiters [expr {[info exists Waiters($key)] ? $Waiters($key) : {}}]
        unset -nocomplain Waiters($key)
        set got {}
        if {[xsearch $stanza -get @type] eq "result"} {
            set node [xsearch $stanza data -ns $NS -get node]
            # The answer names the cid we asked for, or it is not the answer.
            if {$node ne "" && [xsearch $node -get @cid] eq $cid} {
                set got [$self keep -node $node]
            }
        }
        foreach cmd $waiters {
            if {$cmd ne ""} { catch {{*}$cmd $got} }
        }
    }
}
