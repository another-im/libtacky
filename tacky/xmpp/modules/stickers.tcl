# tacky_stickers - XEP-0449 Stickers (0.2.0): the account's sticker packs,
# kept in its store and on its own PEP node, and a sticker sent as a message.
#
# tacky stickers packs -acc $acc                 -> list of StickerPack
#     The packs the account holds, in the order they came, each with `held`
#     1 and `uri` its import URI on the account's own node ('' for a
#     restricted one, which is never published there).
# tacky stickers fetch_pack -acc $acc -uri $uri   -> StickerPack
#     The pack at $uri (as import_pack takes it), read and checked as
#     import_pack does, but neither kept nor published: a preview. `uri` is
#     $uri, `held` whether the account holds a pack of that id that
#     verifies (since 1.1.5: one kept unverified under that id is not).
# tacky stickers catalogue -acc $acc ?-jid $service? ?-refresh 0|1?
#                                                -> list of StickerPack
#     The public packs: the items of node urn:xmpp:stickers:0 on $service,
#     by default pubsub.<the account's domain>, each read as a pack (one
#     that does not read, or is served under an item id its hash does not
#     make, is left out), with `uri` its URI there and `held`. A service or
#     node that is not there is the empty list; another refusal the error.
#     Since 1.1.5 the node must be the server's: where its meta-data names
#     owners (ejabberd), each is the service's domain, a component under
#     it, or an admin address the domain lists (XEP-0157), and its
#     publish_model is not open; else the list is empty. A deployment lets
#     an admin (or its gateway) make the node before any user can, or
#     lists that admin in its admin-addresses.
#     Nothing is cached: each call reads the node (-refresh changes
#     nothing). Since 1.2.11 a service that pages the items (XEP-0059
#     inside <pubsub/>, as a gateway serving its users' sticker
#     sets may) is read page by page (CataloguePage); -jid may name such
#     a gateway, whose packs' URIs fetch_pack and import_pack take as any. An admin publishes to it with `tackyd stickers publish`
#     (tacky/programs/stickers.tcl).
# tacky stickers import_pack -acc $acc -uri $uri -> the pack's id
#     $uri is the XEP's pubsub item URI,
#     xmpp:JID?pubsub;action=retrieve;node=NODE;item=ID (the item fetched
#     from that JID's node), or an https: URL whose document is the <pack/>
#     (or an <item/> holding one); plain http only to this machine, as for
#     every transfer. The pack is kept under the hash its publisher
#     declares; the item id must be that hash's first 24 characters, and a
#     pack with no <hash/> is refused. Our own computation (PackHash) is
#     checked beside it and warns when it differs; since 1.1.5 such a pack
#     is kept here alone, never published, and makes no pack of its id
#     seen elsewhere `held`, so the real one can still be imported over it.
#     A pack that verifies is kept, published to the account's own node
#     under the same item id unless it carries <restricted/> or comes
#     from a gateway the account is registered with (since 1.2.14, kept as
#     restricted: its stickers are the gateway's links for this account),
#     and <PacksChanged> goes out.
#     Answered once kept; the publish follows, and one the server refuses
#     is tried again at every fresh <Ready> (the pack stays held).
# tacky stickers add -acc $acc -url $url|-path $path ?-name $text? ?-pack_id $id?
#                                                -> the sticker's id
#     One image at an https: URL, fetched (at most MaxStickerBytes), or a
#     file on this machine, uploaded (XEP-0363, as message send_file
#     uploads) for its URL; its
#     sha-256 taken and its media type and size in pixels read off its
#     first bytes (PNG, WebP, GIF, JPEG; AVIF by type alone), added as an
#     item to the pack $pack_id names, or to the account's "My stickers"
#     (made when there is none). -name is the sticker's text, its <desc/>
#     (the fallback body a sticker goes out with), by default the file's
#     name without its extension. A pack that changes has a new hash and so
#     a new id: the new item is published and the old one retracted, and
#     <PacksChanged> goes out. The same file already in the pack changes
#     nothing and answers its id.
# tacky stickers add_files -acc $acc -paths $list ?-pack_id $id?
#                                                -> {ids LIST pack_id ID}
#     Since 1.1.2: several files on this machine (1 to MaxCreateFiles, each
#     read as add -path reads one, all before any upload; no -name, each
#     named by its file) uploaded in turn and added to the pack add would
#     take in one republish, answering every sticker's id and the pack's id
#     after the add (its new one when it changed).
# tacky stickers remove -acc $acc -pack_id $id -sticker_id $sid
#                                                -> {pack_id ID}
#     Since 1.1.2: take one sticker out of a pack (not a restricted one):
#     the pack, hashed again, has a new id, the new item is published and
#     the old one retracted as add does, <PacksChanged> goes out, and the
#     answer is the new id. The last sticker of a pack is refused (that is
#     remove_pack's).
# tacky stickers create_pack -acc $acc -name $name ?-summary $text?
#                            -files {{path P ?name N?} ...}  -> the pack's id
#     A new pack of the images at those paths (1 to MaxCreateFiles, each
#     at most MaxStickerBytes, read as add reads one): each uploaded in
#     turn (XEP-0363), its <desc/> its name or else its file's name without
#     the extension, the pack hashed (PackHash), kept, published to the
#     account's own node as import_pack publishes, and <PacksChanged>. The
#     same file twice is one sticker. Internal: -catalogue JID publishes it
#     as item <id> of urn:xmpp:stickers:0 on that pubsub service instead
#     (the node created first, with CatalogueConfig, when it is not there),
#     and keeps nothing: what `tackyd stickers publish` does.
# tacky stickers remove_pack -acc $acc -id $id
#     Forget a pack and retract it from the account's own node; answered
#     once the server has (its refusal is the error; the pack is gone here
#     all the same).
# tacky stickers send -acc $acc -jid $chat -pack_id $id -sticker_id $sid
#                    ?-silent 0|1? ?-at $timestamp_us?
#                    ?-reply_to_id $id? ?-reply_to_ts $ts?  -> the row's timestamp
#     (-silent and -at as message send takes them, since 1.1.4; the reply
#     as message send takes it, since 1.2.22: a XEP-0461 <reply/> with no
#     quote, the body being the picture's fallback)
#     `message send` with the sticker: the <sticker pack=.../> and a
#     XEP-0447 <file-sharing/> built from the pack's item (message.tcl
#     StickerNodes), content that rides inside the OMEMO envelope in an
#     encrypted chat, and a body that is the picture for a reader without
#     stickers (message.tcl StickerFallbackWire: the url and an OOB in the
#     clear, an encrypted copy's aesgcm:// url under OMEMO), the row's body
#     the sticker's name; stored, retried and confirmed as every send is.
#
# tacky listen stickers <PacksChanged>   ;# -acc $acc
#
# The account's own node. On every fresh <Ready> the node's items are read
# and every pack the store lacks is taken (another device's import); a pack
# held here that the server once took and the node no longer has is
# forgotten (another device removed it), and one it never took (its publish
# refused, or not answered) is published again; while
# online, the node's events do the same (pubsub.tcl -own-only), a
# retraction forgets its pack (not a restricted one, on no node), and a purge or deletion of the node forgets
# every pack that was on it (a restricted one, never published, stays, as
# does one whose publish the server has not taken). A pack whose stickers
# are on a host of a gateway the account is registered with (GatewayHosted,
# since 1.2.14: one imported from a gateway before 1.2.14 kept it as
# restricted) is retracted from the node there and kept as restricted,
# never taken or published again as a pack of the account's own.
# The disco features are urn:xmpp:stickers:0 and its +notify. A pack is
# published with publish-options persist_items, max_items max and
# access_model open (the XEP's SHOULD: others may fetch what we share), and
# a node that refuses them (precondition-not-met) is configured to them
# and takes the item again (pubsub publishItem), without options when the
# server will not have them.
#
# Receiving a sticker is the message module's: a <sticker/> beside a
# <file-sharing/> marks the row `sticker` 1 with the pack it names
# (message.tcl ParseSticker), the share its attachment as for any file.

tacky::type tacky_stickers {
    typevariable NS urn:xmpp:stickers:0
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable NS_META urn:xmpp:file:metadata:0
    typevariable NS_SFS urn:xmpp:sfs:0
    typevariable NS_HASHES urn:xmpp:hashes:2
    typevariable NS_URLDATA http://jabber.org/protocol/url-data
    typevariable XML_LANG {http://www.w3.org/XML/1998/namespace lang}
    # The XEP-0300 functions a pack may be hashed with (tacky::crypto).
    typevariable Algos {sha-256 sha-512 sha3-256 sha3-512 blake2b-256 blake2b-512}
    typevariable OwnPackName "My stickers"
    # Bounds on what is taken from a peer or a URL.
    typevariable MaxPackBytes 1048576
    typevariable MaxStickerBytes 4194304
    typevariable MaxStickers 512
    # The most files one create_pack takes.
    typevariable MaxCreateFiles 120
    typevariable FetchTimeoutMs 30000
    # A paged catalogue (XEP-0059 on the items, as a gateway serving its
    # users' sticker sets pages them) is read this many pages at most.
    typevariable MaxCataloguePages 25
    typevariable CataloguePageMax 20
    # A later page of a whole walk that fails is asked once more after
    # this wait (a gateway still deriving the page's packs answers
    # resource-constraint) before the walk ends with what came before.
    typevariable CatalogueRetryMs 3000
    typevariable PublishOptions {pubsub#persist_items true pubsub#max_items max
                                 pubsub#access_model open}
    # A catalogue node's configuration (create_pack -catalogue): anyone
    # reads it, its publishers alone write it, and it keeps every pack.
    typevariable CatalogueConfig {pubsub#access_model open pubsub#persist_items true
                                  pubsub#max_items max pubsub#publish_model publishers}
    typevariable NS_PUBSUB_OWNER http://jabber.org/protocol/pubsub#owner
    # A catalogue that is not there: these answers are the empty list.
    typevariable Absent {item-not-found service-unavailable remote-server-not-found
                         feature-not-implemented recipient-unavailable}

    variable client
    option -client -readonly yes
    # uri -> {jid J info I}: what fetch_pack read this session (J the JID
    # it came from, "" for an https: document), asked again from here; a
    # new session, or an event of J's node, drops it.
    variable PackCache {}
    # The catalogue pages waiting to be asked again (OnCatalogue's retry):
    # key -> after id, cancelled with the module.
    variable RetryTimers {}
    variable RetrySeq 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        # Every JID's events: our own node's change the store, anyone
        # else's only drop what fetch_pack keeps of that JID's packs.
        $client pubsub handler $NS [mymethod OnNotification]
        # No +notify (2026-11-06): with it every contact's packs came at
        # every initial presence, 11 events and 84 KB on the user's
        # account, none of them read. A contact's pack is fetched when the
        # host asks for it (fetch_pack); our own node is read at <Ready>
        # and followed live by an explicit subscription (SubscribeOwn).
        $client caps addFeature $NS
        $client bus subscribe $self <Ready> [mymethod OnReady]
    }

    destructor {
        # A page waiting to be asked again would call into a module that is
        # gone (the TG5B review of 1.2.14, L5).
        dict for {k aid} $RetryTimers { tacky::clock after cancel $aid }
        catch {$client bus unsubscribe $self}
        catch {$client pubsub unhandler $NS}
    }

    # -- the host's calls ----------------------------------------------------

    tackymethod packs {args} {
        set db [$self Db]
        set acc [$client account_id]
        set own [jid bare [$client cget -jid]]
        set out {}
        foreach {id hash name summary restricted} [$db eval {
                SELECT id, hash, name, summary, restricted FROM sticker_pack
                WHERE account_id = $acc ORDER BY position}] {
            set stickers {}
            foreach {sid shash mime sname size width height urls suggest} [$db eval {
                    SELECT id, hash, mime, name, size, width, height, urls, suggest
                    FROM sticker WHERE account_id = $acc AND pack_id = $id ORDER BY position}] {
                lappend stickers [dict create id $sid hash $shash mime $mime name $sname \
                    size $size width $width height $height \
                    url [lindex $urls 0] suggest $suggest]
            }
            set uri [expr {$restricted ? "" : [StickerPackUri $own $NS $id]}]
            lappend out [dict create id $id hash $hash name $name summary $summary \
                restricted $restricted held 1 uri $uri stickers $stickers]
        }
        return $out
    }

    method import_pack {args} {
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client stickers import_pack \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        $self Retrieve import_pack [dict get $args -uri] \
            [mymethod Import [$self AtGateway [dict get $args -uri]]] $command $onerror
    }

    # Whether the pack at $uri is a gateway's: an xmpp: URI whose JID's
    # domain is a roster item at subscription to or both, as XEP-0100
    # registration leaves a transport (a gateway's own catalogue, or a
    # contact behind it).
    method AtGateway {uri} {
        if {![regexp -nocase {^xmpp:} [string trim $uri]]} { return 0 }
        if {[catch {jid domain [dict get [::tacky::XmppUri [string trim $uri]] jid]} dom]} { return 0 }
        if {[string equal -nocase $dom [jid domain [$client cget -jid]]]} { return 0 }
        if {[catch {$client roster subscription -jid $dom} sub]} { return 0 }
        expr {$sub in {to both}}
    }

    method fetch_pack {args} {
        set uri [string trim [dict get $args -uri]]
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client stickers fetch_pack \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        if {[dict exists $PackCache $uri]} {
            set info [dict get $PackCache $uri info]
            Answer $command [PackView $info $uri [$self HeldVerified [dict get $info id]]]
            return
        }
        $self Retrieve fetch_pack $uri [mymethod Preview $uri] $command $onerror
    }

    # The pack fetch_pack was asked for, read as Import reads it, and kept
    # for the session.
    method Preview {uri pack itemId command onerror} {
        if {[catch {ParsePack $pack} info]} {
            Fail $onerror "The sticker pack cannot be read: $info"
            return
        }
        if {$itemId ne "" && $itemId ne [dict get $info id]} {
            Fail $onerror "The sticker pack is served as item $itemId, but its <hash/> makes its id [dict get $info id]"
            return
        }
        set from ""
        if {[regexp -nocase {^xmpp:} $uri] && ![catch {::tacky::XmppUri $uri} parsed]} {
            catch {set from [jid norm [jid bare [dict get $parsed jid]]]}
        }
        dict set PackCache $uri [dict create jid $from info $info]
        Answer $command [PackView $info $uri [$self HeldVerified [dict get $info id]]]
    }

    # What fetch_pack keeps of $jid's packs, dropped: its node changed.
    method DropCached {jid} {
        set PackCache [dict filter $PackCache script {uri v} {
            expr {[dict get $v jid] ne $jid}
        }]
    }

    # The <pack/> at $uri, an xmpp: pubsub item URI or an https: URL, handed
    # to $then as `{*}$then PACK ITEMID $command $onerror` (ITEMID "" for a
    # document that names none); a fetch that fails goes to $onerror. A URI
    # that is neither is the error, raised now, named for $who.
    method Retrieve {who uri then command onerror} {
        set uri [string trim $uri]
        if {[regexp -nocase {^xmpp:} $uri]} {
            if {[catch {::tacky::XmppUri $uri} parsed]} {
                error "stickers $who: $parsed"
            }
            set from [dict get $parsed jid]
            set params [dict get $parsed params]
            set node [dict getdef $params node ""]
            set item [dict getdef $params item ""]
            if {[dict get $parsed action] ne "pubsub" || ![jid valid $from]
                    || $node eq "" || $item eq ""} {
                error "stickers $who: not a pubsub item URI (xmpp:JID?pubsub;action=retrieve;node=...;item=...): $uri"
            }
            $client iq request -type get -to $from \
                -payload [j pubsub -ns $NS_PUBSUB {
                    j items -node $node { j item -id $item }
                }] \
                -command [mymethod OnItemFetched $from $node $item $then $command $onerror]
            return
        }
        if {[regexp -nocase {^https?://} $uri]} {
            $self Fetch $uri "" $MaxPackBytes [mymethod OnDocumentFetched $uri $then $command $onerror]
            return
        }
        error "stickers $who: give an xmpp: pubsub item URI or an https: URL, not \"$uri\""
    }

    method OnItemFetched {from node itemId then command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            Fail $onerror "Could not fetch the sticker pack $itemId from $from: [stanza_error_text $stanza]"
            return
        }
        set item [lindex [xsearch $stanza pubsub items item @id $itemId] 0]
        set pack [expr {$item eq "" ? "" : [lindex [xsearch $item pack -ns $NS] 0]}]
        if {$pack eq ""} {
            Fail $onerror "$from has no sticker pack $itemId on $node"
            return
        }
        {*}$then $pack $itemId $command $onerror
    }

    method OnDocumentFetched {uri then command onerror result} {
        if {[dict get $result status] ne "ok" || [dict get $result code] < 200
                || [dict get $result code] > 299} {
            Fail $onerror "Could not fetch the sticker pack at $uri: [FetchError $result]"
            return
        }
        if {[catch {::tacky::core::xml::parse [string trim [dict get $result body]]} doc]} {
            Fail $onerror "The document at $uri is not XML: $doc"
            return
        }
        set itemId ""
        set pack ""
        if {[dict get $doc tag] eq "pack" && [dict get $doc ns] eq $NS} {
            set pack $doc
        } elseif {[dict get $doc tag] eq "item"} {
            set itemId [xsearch $doc -get @id]
            set pack [lindex [xsearch $doc pack -ns $NS] 0]
        }
        if {$pack eq ""} {
            Fail $onerror "The document at $uri holds no <pack xmlns='$NS'/>"
            return
        }
        {*}$then $pack $itemId $command $onerror
    }

    # -- the catalogue -------------------------------------------------------

    method catalogue {args} {
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client stickers catalogue \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        set service [string trim [dict getdef $args -jid ""]]
        if {$service eq ""} {
            set service pubsub.[jid domain [$client cget -jid]]
        }
        if {![jid valid $service]} {
            error "stickers catalogue: not a JID: \"$service\""
        }
        # The host's own paging (since 1.2.14; M-13 of the tackygram 0.5
        # audit: a gateway's 200 sets were walked in full, minutes, before
        # one was listed): `pages` N reads N pages at most, from after the
        # item `after` names, and any page that fails is the call's error.
        set after [string trim [dict getdef $args -after ""]]
        set limit [dict getdef $args -pages 0]
        if {![string is entier -strict $limit] || $limit < 0 || $limit > $MaxCataloguePages} {
            error "stickers catalogue: pages is 0 to $MaxCataloguePages, not \"$limit\""
        }
        $self CataloguePage [dict create service $service items {} pages 0 after $after \
            limit $limit retried 0] $command $onerror
    }

    # One page of the catalogue's items: the first with no <set/> (a
    # service that does not page answers them all), each later one after
    # the last item id the previous page named (XEP-0059, since 1.2.11: a
    # gateway serving its users' sticker sets may page them). $walk is
    # {service items pages after limit retried}: what came so far, the
    # pages read, the item to read after, the host's page count (0: all),
    # and whether this page was asked again.
    method CataloguePage {walk command onerror} {
        set after [dict get $walk after]
        set paged [expr {$after ne "" || [dict get $walk limit] > 0}]
        $client iq request -type get -to [dict get $walk service] \
            -payload [j pubsub -ns $NS_PUBSUB {
                j items -node $::tacky_stickers::NS
                if {$paged} {
                    set rsm [list -max $::tacky_stickers::CataloguePageMax]
                    if {$after ne ""} { lappend rsm -after $after }
                    j #as-is [::tacky::rsm::request {*}$rsm]
                }
            }] \
            -command [mymethod OnCatalogue $walk $command $onerror]
    }

    method CatalogueRetry {k walk command onerror} {
        dict unset RetryTimers $k
        $self CataloguePage $walk $command $onerror
    }

    method OnCatalogue {walk command onerror stanza} {
        dict with walk {}
        if {[xsearch $stanza -get @type] ne "result"} {
            # A later page of a whole walk that fails is asked once more
            # (L-22 of the tackygram 0.5 audit), then ends the walk with
            # what came before; the host's own paging gets the error.
            if {$pages > 0 && $limit == 0} {
                if {!$retried} {
                    dict set walk retried 1
                    jlog inform "stickers: the catalogue $service's page after $after: [stanza_error_text $stanza]; asked again in $CatalogueRetryMs ms"
                    set k [incr RetrySeq]
                    dict set RetryTimers $k [tacky::clock after $CatalogueRetryMs \
                        [mymethod CatalogueRetry $k $walk $command $onerror]]
                    return
                }
                jlog warn "stickers: the catalogue $service's page after $after: [stanza_error_text $stanza] twice; listed the [llength $items] items before it"
                $self CatalogueItems $service $items $command
                return
            }
            if {$pages > 0} {
                Fail $onerror "Could not read the sticker packs of $service after $after: [stanza_error_text $stanza]"
                return
            }
            if {[dict get [stanza_error $stanza] condition] in $Absent} {
                Answer $command {}
                return
            }
            Fail $onerror "Could not read the sticker packs of $service: [stanza_error_text $stanza]"
            return
        }
        set got [xsearch $stanza pubsub items item]
        lappend items {*}$got
        incr pages
        set page [::tacky::rsm::parse [xsearch $stanza pubsub -get node]]
        set last [expr {$page eq {} ? "" : [dict get $page last]}]
        if {[llength $got] && $last ne "" && $last ne $after
                && [::tacky::rsm::more $page [llength $items]]
                && ($limit == 0 || $pages < $limit)} {
            if {$pages < $MaxCataloguePages} {
                $self CataloguePage [dict create service $service items $items pages $pages \
                    after $last limit $limit retried 0] $command $onerror
                return
            }
            jlog inform "stickers: the catalogue $service has more than $pages pages; listed the first $pages"
        }
        $self CatalogueItems $service $items $command
    }

    # The catalogue's items read as packs, then whose node it is.
    method CatalogueItems {service items command} {
        set out {}
        set seen {}
        foreach item $items {
            set itemId [xsearch $item -get @id]
            set pack [lindex [xsearch $item pack -ns $NS] 0]
            if {$pack eq "" || [catch {ParsePack $pack} info]
                    || [dict get $info id] ne $itemId || $itemId in $seen} {
                jlog debug "stickers: the catalogue $service's item $itemId is no pack; left out"
                continue
            }
            lappend seen $itemId
            lappend out [PackView $info [StickerPackUri $service $NS $itemId] [$self HeldVerified $itemId]]
        }
        if {![llength $out]} {
            Answer $command $out
            return
        }
        # Whose node it is, before anything of it is listed (CatalogueOwners).
        $client iq request -type get -to $service \
            -payload [j query -ns http://jabber.org/protocol/disco#info -node $NS] \
            -command [mymethod OnCatalogueMeta $service $out $command]
    }

    # The catalogue is the server's: a node any local user could make first
    # (ejabberd's `pubsub_createnode: allow: local`) is theirs, and was
    # listed to every user as the server's (the audit of 2026-10-26 #17).
    # Where the node's meta-data (XEP-0060 5.4) names its owners, as
    # ejabberd's does, each must be the server's (CatalogueOwnerOk): the
    # service's domain or a component under it (a gateway, the pubsub
    # service) as such, else an admin address the domain lists (XEP-0157
    # admin-addresses); and its publish_model must not be open. A node
    # that fails is listed as no catalogue at all. Where the meta-data
    # names none (Prosody's, whose nodes only admins make by default), or
    # cannot be read, the node is taken as the server's.
    method OnCatalogueMeta {service out command stanza} {
        set owners {}
        set publishers {}
        set model ""
        if {[xsearch $stanza -get @type] eq "result"} {
            foreach x [xsearch $stanza query x -ns jabber:x:data] {
                if {[lindex [FormValues $x FORM_TYPE] 0] ne "http://jabber.org/protocol/pubsub#meta-data"} continue
                set owners [FormValues $x pubsub#owner]
                set publishers [FormValues $x pubsub#publisher]
                set model [lindex [FormValues $x pubsub#publish_model] 0]
            }
        }
        if {![llength $owners]} {
            Answer $command $out
            return
        }
        set domain [CatalogueDomain $service]
        if {$model eq "open"} {
            jlog warn "stickers: the catalogue node on $service lets anyone publish (publish_model open); not listed"
            Answer $command {}
            return
        }
        # Whoever the meta-data says may publish is held to the owner's rule
        # too: the user who made the node can hand its ownership to the
        # domain and keep a publisher affiliation (ejabberd lets an owner add
        # owners, and demote itself once there are two), and would still
        # fill the catalogue (the audit of 2026-10-27 N3, after 2026-10-26 #17).
        set others [lmap o [concat $owners $publishers] {
            if {[CatalogueOwnerOk $o $domain {}]} continue
            set o
        }]
        if {![llength $others]} {
            Answer $command $out
            return
        }
        $client iq request -type get -to $domain \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command [mymethod OnCatalogueAdmins $service $domain $others $out $command]
    }

    method OnCatalogueAdmins {service domain others out command stanza} {
        set admins {}
        if {[xsearch $stanza -get @type] eq "result"} {
            foreach x [xsearch $stanza query x -ns jabber:x:data] {
                if {[lindex [FormValues $x FORM_TYPE] 0] ne "http://jabber.org/network/serverinfo"} continue
                foreach a [FormValues $x admin-addresses] {
                    if {[regexp -nocase {^xmpp:([^?#]+)} $a -> who]
                            && ![catch {jid norm [jid bare $who]} who]} {
                        lappend admins $who
                    }
                }
            }
        }
        foreach o $others {
            if {![CatalogueOwnerOk $o $domain $admins]} {
                jlog warn "stickers: the catalogue node on $service is owned by $o, who is none of $domain's admins; not listed"
                Answer $command {}
                return
            }
        }
        Answer $command $out
    }

    # The domain a catalogue service is the server's of: pubsub.example.org's
    # example.org (its first label off), a bare domain's itself.
    proc CatalogueDomain {service} {
        set d [jid domain $service]
        set parts [split $d .]
        expr {[llength $parts] > 2 ? [join [lrange $parts 1 end] .] : $d}
    }

    # Whether $owner may own the catalogue of $domain: the domain or a
    # component under it (no localpart), or one of $admins.
    proc CatalogueOwnerOk {owner domain admins} {
        if {[catch {jid norm [jid bare $owner]} o] || $o eq ""} { return 0 }
        set domain [string tolower $domain]
        if {[jid username $o] eq ""} {
            return [expr {$o eq $domain || [string match *.$domain $o]}]
        }
        expr {$o in $admins}
    }

    # The values of field $var in data form $x, as a list; {} when absent.
    proc FormValues {x var} {
        foreach f [xsearch $x field] {
            if {[xsearch $f -get @var] eq $var} { return [xsearch $f value -gather body] }
        }
        return {}
    }

    # Verify, keep, publish (unless restricted) and announce a pack fetched
    # for an import; $itemId is the id it was served under ("" for none).
    method Import {gateway pack itemId command onerror} {
        if {[catch {ParsePack $pack} info]} {
            Fail $onerror "The sticker pack cannot be read: $info"
            return
        }
        set id [dict get $info id]
        if {$itemId ne "" && $itemId ne $id} {
            Fail $onerror "The sticker pack is served as item $itemId, but its <hash/> makes its id $id"
            return
        }
        # A pack only declares its id: one that names a pack held already
        # replaces it only when it is the same pack, or when tacky's own
        # hash agrees with what it declares.
        if {[$self Has $id] && ![dict get $info verified]
                && [$self PackXml $id] ne [dict get $info xml]} {
            Fail $onerror "The sticker pack declares the id $id of a different pack held here; not imported"
            return
        }
        # A gateway's pack is kept as restricted (L-21, below): never on our
        # node, at <Ready> neither (OnOwnItems), and `uri` "" in `packs`.
        if {$gateway} { dict set info restricted 1 }
        if {[catch {$self Keep $info} err]} {
            Fail $onerror "The sticker pack cannot be kept: $err"
            return
        }
        # A pack whose <hash/> tacky's own does not confirm is kept here
        # alone: published, it served under a real pack's id whatever its
        # publisher put in it, to our contacts and every device of ours
        # (the audit of 2026-10-26 #16).
        #
        # Nor one imported from a gateway (since 1.2.14; L-21 of the
        # tackygram 0.5 audit): its stickers are links the gateway made for
        # this account (tackygram's /tg/s/, a signed token of the user's
        # Telegram session, valid a year); published to our open node, every
        # contact who took the pack downloaded through this user's session,
        # and after an unlink or the year every sticker failed with nothing
        # to renew it. Kept here, as restricted; another device of ours
        # imports it from the gateway itself.
        if {$gateway} {
            jlog inform "stickers: pack $id from a gateway kept here, not published"
        } elseif {![dict get $info restricted] && [dict get $info verified]} {
            $self Publish $id $pack
        }
        $client emit stickers <PacksChanged>
        Answer $command $id
    }

    method remove_pack {args} {
        set id [dict get $args -id]
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client stickers remove_pack \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        if {![$self Has $id]} {
            error "stickers remove_pack: no sticker pack \"$id\""
        }
        $self Forget $id
        $client emit stickers <PacksChanged>
        $self Retract $id [list apply {{command onerror id stanza} {
            if {[xsearch $stanza -get @type] eq "error"} {
                set why [stanza_error_text $stanza]
                if {[dict get [stanza_error $stanza] condition] ne "item-not-found"} {
                    ::tacky_stickers::Fail $onerror "Could not retract the sticker pack $id: $why"
                    return
                }
            }
            ::tacky_stickers::Answer $command ""
        }} $command $onerror $id]
    }

    method add {args} {
        set url [string trim [dict getdef $args -url ""]]
        set path [dict getdef $args -path ""]
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client stickers add \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        if {($url eq "") == ($path eq "")} {
            error "stickers add: give -url or -path, one of them"
        }
        if {$url ne "" && ![regexp -nocase {^https?://[^/?#]+} $url]} {
            error "stickers add: -url must be an https: URL (plain http only to this machine), not \"$url\""
        }
        set packId [dict getdef $args -pack_id ""]
        if {$packId ne ""} {
            if {![$self Has $packId]} {
                error "stickers add: no sticker pack \"$packId\""
            }
            if {[$self Restricted $packId]} {
                error "stickers add: the sticker pack \"$packId\" is restricted"
            }
        }
        set name [string trim [dict getdef $args -name ""]]
        if {$path ne ""} {
            # A file here: read and checked now, uploaded for its URL.
            set img [ReadImage $path "stickers add"]
            if {$name eq ""} { set name [dict get $img desc] }
            $self Upload $path [mymethod OnStickerUploaded $img $name $packId $command $onerror] $onerror
            return
        }
        # The image's bytes land in a file: a memory answer is text (UTF-8,
        # tacky::http Complete) and would not be the image. A backend that
        # writes no file (the browser worker's `memory`, `none`) cannot add.
        set backend [[$client cget -owner] transfer cget -backend]
        if {$backend ni {builtin host}} {
            error "stickers add: the transfer backend `$backend` writes no files; the image cannot be fetched here"
        }
        set tmp [file tempfile tmpPath tackysticker-]
        close $tmp
        $self Fetch $url $tmpPath $MaxStickerBytes \
            [mymethod OnStickerFetched $url $tmpPath $name $packId $command $onerror]
    }

    method OnStickerUploaded {img name packId command onerror url} {
        $self AddImage $url [dict get $img bytes] $name $packId $command $onerror
    }

    # Several files here: every one read and checked before anything is
    # uploaded, then uploaded in turn and added in one republish.
    method add_files {args} {
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client stickers add_files \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        set paths [dict get $args -paths]
        if {[dict exists $args -name]} {
            error "stickers add_files: -name names one sticker (add's); each file here is named by its file"
        }
        if {[llength $paths] == 0 || [llength $paths] > $MaxCreateFiles} {
            error "stickers add_files: [llength $paths] files, 1 to $MaxCreateFiles"
        }
        set packId [dict getdef $args -pack_id ""]
        if {$packId ne ""} {
            if {![$self Has $packId]} {
                error "stickers add_files: no sticker pack \"$packId\""
            }
            if {[$self Restricted $packId]} {
                error "stickers add_files: the sticker pack \"$packId\" is restricted"
            }
        }
        set imgs [lmap p $paths {
            if {$p eq ""} { error "stickers add_files: an empty path in -paths" }
            dict replace [ReadImage $p "stickers add_files"] path $p
        }]
        $self AddNext $imgs {} $packId $command $onerror
    }

    # add_files: upload the first of $imgs, then the rest; $entries the
    # {url bytes name} uploaded so far. With none left, they are added.
    method AddNext {imgs entries packId command onerror} {
        if {[llength $imgs] == 0} {
            $self AddImages $entries $packId $command $onerror 1
            return
        }
        set img [lindex $imgs 0]
        $self Upload [dict get $img path] [list apply {{self imgs entries packId command onerror url} {
            set img [lindex $imgs 0]
            lappend entries [list $url [dict get $img bytes] [dict get $img desc]]
            $self AddNext [lrange $imgs 1 end] $entries $packId $command $onerror
        }} $self $imgs $entries $packId $command $onerror] $onerror
    }

    method OnStickerFetched {url path name packId command onerror result} {
        try {
            if {[dict get $result status] ne "ok" || [dict get $result code] < 200
                    || [dict get $result code] > 299} {
                Fail $onerror "Could not fetch the sticker at $url: [FetchError $result]"
                return
            }
            set f [open $path rb]
            set bytes [read $f]
            close $f
        } finally {
            file delete -force $path
        }
        if {[string length $bytes] == 0} {
            Fail $onerror "The sticker at $url is empty"
            return
        }
        if {[ImageInfo $bytes] eq ""} {
            Fail $onerror "The file at $url is not an image a sticker can be (PNG, WebP, GIF, JPEG or AVIF)"
            return
        }
        if {$name eq ""} {
            set name [file rootname [attachment_display_name $url]]
            if {$name eq ""} { set name sticker }
        }
        $self AddImage $url $bytes $name $packId $command $onerror
    }

    # Add the image $bytes, fetched from $url, as sticker $name of pack
    # $packId ("" for our own): add's second half.
    method AddImage {url bytes name packId command onerror} {
        $self AddImages [list [list $url $bytes $name]] $packId $command $onerror 0
    }

    # Add each {url bytes name} of $entries, in order, to pack $packId (""
    # for our own) in one republish. An image already in the pack (or given
    # twice) is added once. $command hears the first sticker's id (add's
    # answer), or with $multi {ids {SID ...} pack_id ID}, ID the pack's id
    # after the add (add_files').
    method AddImages {entries packId command onerror multi} {
        # The pack it goes to: the one named, else ours by its name.
        if {$packId eq ""} {
            set packId [$self OwnPackId]
        }
        if {$packId ne "" && ![$self Has $packId]} {
            Fail $onerror "The sticker pack $packId went while the sticker was fetched"
            return
        }
        set have {}
        if {$packId ne ""} {
            set old [::tacky::core::xml::parse [$self PackXml $packId]]
            foreach item [xsearch $old item -ns $NS] {
                foreach pair [hash_nodes [lindex [xsearch $item file -ns $NS_META] 0]] {
                    if {[lindex $pair 0] eq "sha-256"} { lappend have [lindex $pair 1] }
                }
            }
        } else {
            set old [j pack -ns $NS { j name -ns $::tacky_stickers::NS -body $::tacky_stickers::OwnPackName }]
        }
        set ids {}
        set items {}
        foreach entry $entries {
            lassign $entry url bytes name
            lassign [ImageInfo $bytes] mime width height
            set hash [binary encode base64 [::tacky::crypto::digest sha-256 $bytes]]
            lappend ids $hash
            if {$hash in $have} continue
            lappend have $hash
            lappend items [NewItem $mime $name [string length $bytes] $width $height $hash $url]
        }
        if {[llength $items] == 0} {
            # Nothing new: the pack, and so its id, as it was.
            Answer $command [expr {$multi ? [dict create ids $ids pack_id $packId] : [lindex $ids 0]}]
            return
        }
        if {[llength [xsearch $old item -ns $NS]] + [llength $items] > $MaxStickers} {
            Fail $onerror "The sticker pack is full ($MaxStickers stickers)"
            return
        }
        set pack $old
        foreach item $items { set pack [WithItem $pack $item] }
        # Written and read back, so every element names its namespace as
        # one off the wire does.
        set pack [::tacky::core::xml::parse [::tacky::core::xml::write $pack]]
        set info [ParsePack $pack]
        set newId [dict get $info id]
        set replaces ""
        if {$packId ne ""} {
            set replaces [$self Replace $packId $info]
        } else {
            $self Keep $info
        }
        # The old item goes only once the new one is on the node, so a
        # refused publish leaves the node with the pack it had (and the next
        # <Ready> publishes the new one again, OnOwnItems).
        $self Publish $newId $pack $replaces
        $client emit stickers <PacksChanged>
        Answer $command [expr {$multi ? [dict create ids $ids pack_id $newId] : [lindex $ids 0]}]
    }

    # One sticker out of a pack: the pack without its item, hashed again,
    # under its new id in the same place (Replace), published with the old
    # item retracted once the server has it, as AddImages does.
    method remove {args} {
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client stickers remove \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        set packId [dict get $args -pack_id]
        set stickerId [dict get $args -sticker_id]
        if {![$self Has $packId]} {
            error "stickers remove: no sticker pack \"$packId\""
        }
        if {[$self Restricted $packId]} {
            error "stickers remove: the sticker pack \"$packId\" is restricted"
        }
        set old [::tacky::core::xml::parse [$self PackXml $packId]]
        set items [xsearch $old item -ns $NS]
        set drop ""
        foreach item $items {
            if {![catch {ParseItem $item} st] && [dict get $st id] eq $stickerId} {
                set drop $item
                break
            }
        }
        if {$drop eq ""} {
            error "stickers remove: the sticker pack \"$packId\" has no sticker \"$stickerId\""
        }
        if {[llength $items] == 1} {
            error "stickers remove: \"$stickerId\" is the last sticker of the pack \"$packId\"; remove the pack with remove_pack"
        }
        set pack [WithoutItem $old $drop]
        set pack [::tacky::core::xml::parse [::tacky::core::xml::write $pack]]
        set info [ParsePack $pack]
        set newId [dict get $info id]
        set replaces [$self Replace $packId $info]
        $self Publish $newId $pack $replaces
        $client emit stickers <PacksChanged>
        Answer $command [dict create pack_id $newId]
    }

    # -- making a pack ---------------------------------------------------------

    method create_pack {args} {
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client stickers create_pack \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        set name [string trim [dict get $args -name]]
        set summary [string trim [dict getdef $args -summary ""]]
        set catalogue [string trim [dict getdef $args -catalogue ""]]
        if {$name eq ""} { error "stickers create_pack: the pack needs a name" }
        if {$catalogue ne "" && ![jid valid $catalogue]} {
            error "stickers create_pack: not a JID: \"$catalogue\""
        }
        set files [dict get $args -files]
        if {[llength $files] == 0} { error "stickers create_pack: no files" }
        if {[llength $files] > $MaxCreateFiles} {
            error "stickers create_pack: [llength $files] files, at most $MaxCreateFiles"
        }
        # Every file read and checked before anything is uploaded; the same
        # image twice is one sticker.
        set imgs {}
        set hashes {}
        foreach f $files {
            if {[catch {dict get $f path} path] || $path eq ""} {
                error "stickers create_pack: each file is {path P ?name N?}"
            }
            set img [ReadImage $path "stickers create_pack"]
            set desc [string trim [dict getdef $f name ""]]
            if {$desc ne ""} { dict set img desc $desc }
            if {[dict get $img hash] in $hashes} continue
            lappend hashes [dict get $img hash]
            dict set img path $path
            lappend imgs $img
        }
        # Progress, so a host can show "Uploading n of m" over a long make
        # (anotherim-js #39): once now with done 0, then after each upload.
        $client emit stickers <CreateProgress> -done 0 -total [llength $imgs] -name $name
        $self CreateNext $name $summary $catalogue $imgs {} $command $onerror
    }

    # Upload the first of $imgs, then the rest; $items the pack's items so
    # far. With none left, the pack is made.
    method CreateNext {name summary catalogue imgs items command onerror} {
        if {[llength $imgs] == 0} {
            $self CreateDone $name $summary $catalogue $items $command $onerror
            return
        }
        set img [lindex $imgs 0]
        $self Upload [dict get $img path] \
            [mymethod OnCreateUploaded $name $summary $catalogue $imgs $items $command $onerror] \
            $onerror
    }

    method OnCreateUploaded {name summary catalogue imgs items command onerror url} {
        set img [lindex $imgs 0]
        lassign [ImageInfo [dict get $img bytes]] mime width height
        lappend items [NewItem $mime [dict get $img desc] [string length [dict get $img bytes]] \
            $width $height [dict get $img hash] $url]
        set done [llength $items]
        $client emit stickers <CreateProgress> -done $done \
            -total [expr {$done + [llength $imgs] - 1}] -name $name
        $self CreateNext $name $summary $catalogue [lrange $imgs 1 end] $items $command $onerror
    }

    method CreateDone {name summary catalogue items command onerror} {
        set pack [MakePack $name $summary $items]
        if {[catch {ParsePack $pack} info]} {
            Fail $onerror "The sticker pack cannot be made: $info"
            return
        }
        set id [dict get $info id]
        if {$catalogue ne ""} {
            $self PublishCatalogue $catalogue $id $pack $command $onerror
            return
        }
        if {[catch {$self Keep $info} err]} {
            Fail $onerror "The sticker pack cannot be kept: $err"
            return
        }
        $self Publish $id $pack
        $client emit stickers <PacksChanged>
        Answer $command $id
    }

    # Upload the file at $path (XEP-0363, as `message send_file` uploads):
    # $then hears its URL, $onerror why it failed.
    method Upload {path then onerror} {
        $client file upload -path $path -command [list apply {{then onerror path url} {
            if {$url eq ""} {
                ::tacky_stickers::Fail $onerror "Could not upload [file tail $path]"
                return
            }
            {*}$then $url
        }} $then $onerror $path]
    }

    # -- a catalogue's node ------------------------------------------------------

    # Publish $pack as item $id of the catalogue node on $service: the node
    # made first with CatalogueConfig (one that is there already is a
    # conflict, and taken as it is; a server that refuses max_items=max is
    # asked again without it), then the item. $command hears the id.
    method PublishCatalogue {service id pack command onerror} {
        $self CreateCatalogue $service $CatalogueConfig \
            [mymethod OnCatalogueNode $service $id $pack $command $onerror 1]
    }

    method CreateCatalogue {service config then} {
        $client iq request -type set -to $service -command $then \
            -payload [j pubsub -ns $NS_PUBSUB {
                j create -node $::tacky_stickers::NS
                j configure {
                    j x -ns jabber:x:data -type submit {
                        j field -var FORM_TYPE -type hidden {
                            j value -body http://jabber.org/protocol/pubsub#node_config
                        }
                        foreach {var value} $config {
                            j field -var $var { j value -body $value }
                        }
                    }
                }
            }]
    }

    method OnCatalogueNode {service id pack command onerror first stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            set cond [dict get [stanza_error $stanza] condition]
            if {$cond ne "conflict" && $first} {
                jlog inform "stickers: $service would not make the catalogue node ($cond); again without max_items"
                set config [dict remove $CatalogueConfig pubsub#max_items]
                $self CreateCatalogue $service $config \
                    [mymethod OnCatalogueNode $service $id $pack $command $onerror 0]
                return
            }
            if {$cond ne "conflict"} {
                jlog warn "stickers: $service would not make the catalogue node: [stanza_error_text $stanza]; publishing all the same"
            }
        }
        $client iq request -type set -to $service \
            -payload [j pubsub -ns $NS_PUBSUB {
                j publish -node $::tacky_stickers::NS {
                    j item -id $id { j #as-is $pack }
                }
            }] \
            -command [list apply {{service id command onerror stanza} {
                if {[xsearch $stanza -get @type] eq "error"} {
                    ::tacky_stickers::Fail $onerror "$service would not take the sticker pack: [stanza_error_text $stanza]"
                    return
                }
                ::tacky_stickers::Answer $command $id
            }} $service $id $command $onerror]
    }

    tackymethod send {args} {
        set chat [dict get $args -jid]
        set packId [dict get $args -pack_id]
        set stickerId [dict get $args -sticker_id]
        set db [$self Db]
        set acc [$client account_id]
        if {![$self Has $packId]} {
            error "stickers send: no sticker pack \"$packId\""
        }
        set row [$db eval {SELECT hash, mime, name, size, width, height, urls FROM sticker
                           WHERE account_id = $acc AND pack_id = $packId AND id = $stickerId
                           ORDER BY position LIMIT 1}]
        if {[llength $row] == 0} {
            error "stickers send: the pack \"$packId\" has no sticker \"$stickerId\""
        }
        lassign $row hash mime name size width height urls
        set url [lindex $urls 0]
        if {$url eq ""} {
            error "stickers send: the sticker \"$stickerId\" has no source to send"
        }
        # Every hash the pack's item states, as it states them.
        set item [$self ItemOf $packId $stickerId]
        set hashes [hash_nodes [lindex [xsearch $item file -ns $NS_META] 0]]
        set att [dict merge [attachment_dict $url] [dict create type image mime $mime \
            size $size width $width height $height desc $name hashes $hashes]]
        # A reply (since 1.2.22): -reply_to_id, or the deprecated
        # -reply_to_ts for a row with no id, as message send takes them.
        set reply {}
        foreach opt {-reply_to_id -reply_to_ts} {
            if {[dict getdef $args $opt ""] ne ""} { lappend reply $opt [dict get $args $opt] }
        }
        $client message send -acc [dict get $args -acc] -chat $chat -body $name \
            -sticker [dict create pack $packId attachment $att] \
            -silent [dict getdef $args -silent 0] -at [dict getdef $args -at ""] {*}$reply
    }

    # -- the account's own node ----------------------------------------------

    method OnReady {args} {
        set PackCache {}
        # An anonymous account keeps no sticker packs (since 1.3.0-rc1).
        if {![catch {$client anonymous} anon] && $anon} return
        $client iq request -type get \
            -payload [j pubsub -ns $NS_PUBSUB { j items -node $::tacky_stickers::NS }] \
            -command [mymethod OnOwnItems]
        $self SubscribeOwn
    }

    # Our other devices' changes live: with no +notify in our caps the
    # server no longer pushes our own node's events, so this session
    # subscribes to it explicitly (XEP-0060 6.1, to our bare JID), once
    # per <Ready>. A server that refuses PEP subscriptions leaves it to
    # the next sign-in's read; contacts' nodes are never subscribed to.
    method SubscribeOwn {} {
        set own [jid bare [$client cget -jid]]
        $client iq request -type set -to $own \
            -payload [j pubsub -ns $NS_PUBSUB {
                j subscribe -node $::tacky_stickers::NS -jid $own
            }] \
            -command [mymethod OnSubscribed]
    }

    method OnSubscribed {stanza} {
        if {[xsearch $stanza -get @type] ne "error"} return
        set condition [dict get [stanza_error $stanza] condition]
        if {$condition in {feature-not-implemented forbidden service-unavailable not-allowed}} return
        jlog debug "stickers: our own node could not be subscribed to ($condition); packs follow at the next sign-in"
    }

    # The node is the account's list: its packs this store lacks are
    # taken, and every unrestricted pack held here that the server once
    # took (`published`) and the node no longer has is forgotten (another
    # device removed it, or `add` moved it to a new id while this one was
    # offline). A pack the server never took is no pack another device
    # removed: it is published again (its import was answered as kept),
    # and the pack it takes the place of (`replaces`) is not taken back
    # meanwhile. One the node has is published. A node that is not there
    # (item-not-found) holds nothing, but forgets nothing either; another
    # error (no PEP) leaves the store as it is.
    method OnOwnItems {stanza} {
        set db [$self Db]
        set acc [$client account_id]
        if {[xsearch $stanza -get @type] ne "result"} {
            if {[dict get [stanza_error $stanza] condition] ne "item-not-found"} return
            set node 0
            set items {}
        } else {
            set node 1
            set items [xsearch $stanza pubsub items item]
        }
        set replaced [$db eval {SELECT replaces FROM sticker_pack WHERE account_id = $acc
                                AND restricted = 0 AND published = 0 AND replaces != ''}]
        set changed 0
        set onNode {}
        set hosts {}
        foreach item $items {
            set itemId [xsearch $item -get @id]
            # A gateway's pack an import before 1.2.14 published (the TG5B
            # review of 1.2.14, L4): its links are the gateway's for this
            # account, so it leaves the open node and stays here restricted.
            set pack [lindex [xsearch $item pack -ns $NS] 0]
            if {$pack ne "" && ![catch {ParsePack $pack} info]
                    && [$self GatewayHosted $info hosts]} {
                incr changed [$self Unpublish $itemId $info]
                continue
            }
            lappend onNode $itemId
            if {$itemId in $replaced} continue
            incr changed [$self TakeOwn $item]
        }
        foreach {id published replaces xml} [$db eval {
                SELECT id, published, replaces, xml FROM sticker_pack
                WHERE account_id = $acc AND restricted = 0}] {
            set pack [::tacky::core::xml::parse $xml]
            if {![catch {ParsePack $pack} info] && [$self GatewayHosted $info hosts]} {
                if {$id in $onNode} continue
                $self Restrict $id
                set changed 1
                continue
            }
            if {$id in $onNode} {
                if {!$published} { $self Published $id $replaces }
            } elseif {!$published} {
                # One that does not verify is never published (Import).
                if {![PackVerifies $pack]} continue
                jlog inform "stickers: the pack $id was never taken by our node; publishing it again"
                $self Publish $id $pack $replaces
            } elseif {$node} {
                $self Forget $id
                set changed 1
            }
        }
        if {$changed} { $client emit stickers <PacksChanged> }
    }

    # Whether a pack's stickers are on a host of a gateway the account is
    # registered with: a URL's host, or a domain it is under (not ours or
    # one above ours), a roster item at subscription to or both, as
    # import_pack's AtGateway takes a gateway. $hostsVar caches each
    # host's answer for the caller's walk. A gateway whose HTTP side is on
    # another host is not known by this.
    method GatewayHosted {info hostsVar} {
        upvar 1 $hostsVar hosts
        set own [string tolower [jid domain [$client cget -jid]]]
        foreach st [dict get $info stickers] {
            foreach url [dict get $st urls] {
                set host [attachment_url_host $url]
                if {$host eq ""} continue
                if {![dict exists $hosts $host]} {
                    set at 0
                    set labels [split [string trimright $host .] .]
                    for {set i 0} {$i < [llength $labels] - 1} {incr i} {
                        set dom [join [lrange $labels $i end] .]
                        if {[host_within $own $dom]} break
                        if {![catch {$client roster subscription -jid $dom} sub]
                                && $sub in {to both}} {
                            set at 1
                            break
                        }
                    }
                    dict set hosts $host $at
                }
                if {[dict get $hosts $host]} { return 1 }
            }
        }
        return 0
    }

    # A gateway's pack $id found on our own node ($info, its parse): kept
    # here as restricted (in place, or taken when the store lacks it) and
    # its item retracted. 1 (the packs changed).
    method Unpublish {id info} {
        jlog inform "stickers: pack $id on our own node is a gateway's; retracted, kept here as restricted"
        if {[$self Has $id]} {
            $self Restrict $id
        } else {
            dict set info restricted 1
            if {[catch {$self Keep $info} err]} {
                jlog warn "stickers: the gateway's pack $id cannot be kept: $err"
            }
        }
        $self Retract $id [list apply {{id stanza} {
            if {[xsearch $stanza -get @type] ne "result"} {
                jlog warn "stickers: the gateway's pack $id was not retracted from our node: [stanza_error_text $stanza]"
            }
        }} $id]
        return 1
    }

    # Pack $id held here, kept as restricted from now on: never published.
    method Restrict {id} {
        set db [$self Db]
        set acc [$client account_id]
        $db eval {UPDATE sticker_pack SET restricted = 1, published = 0
                  WHERE account_id = $acc AND id = $id}
    }

    # One item of our own node: kept, as published, when it verifies and is
    # new here. Answers 1 when it was kept.
    method TakeOwn {item} {
        set itemId [xsearch $item -get @id]
        set pack [lindex [xsearch $item pack -ns $NS] 0]
        if {$pack eq "" || [$self Has $itemId]} { return 0 }
        if {[catch {ParsePack $pack} info] || [dict get $info id] ne $itemId} {
            jlog warn "stickers: the pack $itemId on our own node has no <hash/> or one that does not make that id; not taken"
            return 0
        }
        if {[catch {$self Keep $info 1} err]} {
            jlog warn "stickers: the pack $itemId on our own node cannot be kept: $err"
            return 0
        }
        return 1
    }

    # An event of a node urn:xmpp:stickers:0: another JID's (a server that
    # sends them without +notify, or a host's own subscription) drops what
    # fetch_pack keeps of it and changes nothing else; our own node's
    # changes the store as the read at <Ready> does.
    method OnNotification {stanza} {
        set from [xsearch $stanza -get @from]
        catch {$self DropCached [jid norm [jid bare $from]]}
        if {![jid fromMe $from [$client cget -jid]]} {
            # Still the host's where it subscribed to that node there.
            catch {$client pubsub Generic $from $NS [lindex [xsearch $stanza event] 0] $stanza}
            return
        }
        set event [lindex [xsearch $stanza event] 0]
        set changed 0
        if {[llength [xsearch $event purge]] || [llength [xsearch $event delete]]} {
            set db [$self Db]
            set acc [$client account_id]
            foreach id [$db eval {SELECT id FROM sticker_pack
                                  WHERE account_id = $acc AND restricted = 0 AND published = 1}] {
                $self Forget $id
                set changed 1
            }
        }
        foreach r [xsearch $event items retract] {
            set id [xsearch $r -get @id]
            # A restricted pack is on no node: its retraction is a gateway
            # pack's leaving it (Unpublish), here or on another device.
            if {$id ne "" && [$self Has $id] && ![$self Restricted $id]} {
                $self Forget $id
                set changed 1
            }
        }
        foreach item [xsearch $event items item] {
            incr changed [$self TakeOwn $item]
        }
        if {$changed} { $client emit stickers <PacksChanged> }
    }

    # Publish a pack as item $id of our node. Once the server has taken it
    # the pack is `published` and the item of the pack it took the place of
    # ($replaces, "" for none) is retracted; a refusal leaves it unpublished,
    # for the next <Ready> to publish again (OnOwnItems).
    method Publish {id pack {replaces ""}} {
        set item [j item -id $id { j #as-is $pack }]
        $client pubsub publishItem $NS $item $PublishOptions \
            [mymethod OnPublished $id $replaces]
    }

    method OnPublished {id replaces stanza} {
        if {[xsearch $stanza -get @type] ne "error"} {
            $self Published $id $replaces
            return
        }
        jlog warn "stickers: could not publish the pack $id: [stanza_error_text $stanza]"
    }

    # The server holds pack $id: it is marked published, and the pack it
    # took the place of is retracted -- the one its row names, else
    # $replaces (its row may be gone: replaced again, or removed). A pack
    # still waiting to take the place of that one now takes $id's.
    method Published {id replaces} {
        set db [$self Db]
        set acc [$client account_id]
        set row [$db eval {SELECT replaces FROM sticker_pack WHERE account_id = $acc AND id = $id}]
        if {[llength $row] && [lindex $row 0] ne ""} { set replaces [lindex $row 0] }
        $db eval {UPDATE sticker_pack SET published = 1, replaces = ''
                  WHERE account_id = $acc AND id = $id}
        if {$replaces eq "" || $replaces eq $id} return
        $db eval {UPDATE sticker_pack SET replaces = $id WHERE account_id = $acc
                  AND replaces = $replaces AND published = 0 AND id != $id}
        $self RetractOld $replaces
    }

    method RetractOld {id} {
        $self Retract $id [list apply {{id stanza} {
            if {[xsearch $stanza -get @type] eq "error"} {
                jlog warn "stickers: could not retract the old pack $id: [stanza_error_text $stanza]"
            }
        }} $id]
    }

    method Retract {id command} {
        $client iq request -type set -command $command \
            -payload [j pubsub -ns $NS_PUBSUB {
                j retract -node $::tacky_stickers::NS -notify true { j item -id $id }
            }]
    }

    # -- the store -------------------------------------------------------------

    method Db {} { [$client store] db }

    method Has {id} {
        set acc [$client account_id]
        [$self Db] exists {SELECT 1 FROM sticker_pack WHERE account_id = $acc AND id = $id}
    }

    # Whether the account holds pack $id as a pack that verifies
    # (PackVerifies): what `held` says of a pack seen elsewhere (fetch_pack,
    # catalogue). A pack kept unverified under a declared id is no reason
    # not to offer the real one, whose import replaces it (Import).
    method HeldVerified {id} {
        set xml [$self PackXml $id]
        if {$xml eq "" || [catch {::tacky::core::xml::parse $xml} pack]} { return 0 }
        PackVerifies $pack
    }

    method Restricted {id} {
        set acc [$client account_id]
        expr {[[$self Db] onecolumn {SELECT restricted FROM sticker_pack
                                    WHERE account_id = $acc AND id = $id}] == 1}
    }

    method PackXml {id} {
        set acc [$client account_id]
        [$self Db] onecolumn {SELECT xml FROM sticker_pack WHERE account_id = $acc AND id = $id}
    }

    # The <item/> of pack $packId whose sticker is $stickerId, "" for none.
    method ItemOf {packId stickerId} {
        set pack [::tacky::core::xml::parse [$self PackXml $packId]]
        foreach item [xsearch $pack item -ns $NS] {
            if {![catch {ParseItem $item} st] && [dict get $st id] eq $stickerId} {
                return $item
            }
        }
        return ""
    }

    # The account's own pack add() fills: the first one named OwnPackName
    # that is not restricted, "" for none.
    method OwnPackId {} {
        set acc [$client account_id]
        set name $OwnPackName
        [$self Db] onecolumn {SELECT id FROM sticker_pack WHERE account_id = $acc
                              AND name = $name AND restricted = 0 ORDER BY position LIMIT 1}
    }

    # Keep a verified pack (ParsePack) at the end of the list, or in its
    # place when it is here already; $published 1 when it is on our node.
    method Keep {info {published 0}} {
        set db [$self Db]
        set acc [$client account_id]
        set id [dict get $info id]
        $db transaction {
            set pos [$db onecolumn {SELECT position FROM sticker_pack
                                    WHERE account_id = $acc AND id = $id}]
            if {$pos eq ""} {
                set pos [$db onecolumn {SELECT coalesce(max(position), 0) + 1 FROM sticker_pack
                                        WHERE account_id = $acc}]
            }
            $self Write $id $pos $info $published
        }
    }

    # Put a changed pack (a new id), not yet published, in the place of
    # pack $oldId. Answers the id of the pack on our node it replaces:
    # $oldId when the server took that one, else the one $oldId was itself
    # to replace (the node still holds it), else $oldId.
    method Replace {oldId info} {
        set db [$self Db]
        set acc [$client account_id]
        set newId [dict get $info id]
        $db transaction {
            lassign [$db eval {SELECT position, published, replaces FROM sticker_pack
                               WHERE account_id = $acc AND id = $oldId}] pos published replaces
            if {$published || $replaces eq ""} { set replaces $oldId }
            if {$replaces eq $newId} { set replaces "" }
            $db eval {DELETE FROM sticker WHERE account_id = $acc AND pack_id = $oldId}
            $db eval {DELETE FROM sticker_pack WHERE account_id = $acc AND id = $oldId}
            $self Write $newId $pos $info 0 $replaces
        }
        return $replaces
    }

    method Write {id pos info {published 0} {replaces ""}} {
        set db [$self Db]
        set acc [$client account_id]
        # Every column here is TEXT or INTEGER, in a STRICT table, and a
        # value that is a Tcl byte array (what `binary encode` answers) is
        # bound as a BLOB: each goes in as text.
        set id [AsText $id]
        dict for {k v} $info {
            if {$k ne "stickers"} { dict set info $k [AsText $v] }
        }
        dict set info stickers [lmap st [dict get $info stickers] {
            dict map {k v} $st { AsText $v }
        }]
        dict with info {
            $db eval {DELETE FROM sticker WHERE account_id = $acc AND pack_id = $id}
            $db eval {INSERT OR REPLACE INTO sticker_pack
                          (account_id, id, hash, name, summary, restricted, position, xml,
                           published, replaces)
                      VALUES ($acc, $id, $hash, $name, $summary, $restricted, $pos, $xml,
                          $published, $replaces)}
            set n 0
            foreach st $stickers {
                incr n
                set sid [dict get $st id]
                set shash [dict get $st hash]
                set mime [dict get $st mime]
                set sname [dict get $st name]
                set size [dict get $st size]
                set width [dict get $st width]
                set height [dict get $st height]
                set urls [dict get $st urls]
                set suggest [dict get $st suggest]
                $db eval {INSERT INTO sticker (account_id, pack_id, position, id, hash, mime,
                              name, size, width, height, urls, suggest)
                          VALUES ($acc, $id, $n, $sid, $shash, $mime, $sname, $size, $width,
                              $height, $urls, $suggest)}
            }
        }
    }

    method Forget {id} {
        set db [$self Db]
        set acc [$client account_id]
        $db transaction {
            $db eval {DELETE FROM sticker WHERE account_id = $acc AND pack_id = $id}
            $db eval {DELETE FROM sticker_pack WHERE account_id = $acc AND id = $id}
        }
    }

    # -- fetching ------------------------------------------------------------

    # One GET through the backend's transfer object, for this account (its
    # certificates and its route): into $path, or into memory when $path is
    # "". $command hears the transfer's result dict.
    method Fetch {url path maxBytes command} {
        set file [expr {$path eq "" ? {} : [list -file $path]}]
        [$client cget -owner] transfer request -method GET -url $url {*}$file \
            -max-bytes $maxBytes -timeout $FetchTimeoutMs \
            -acc [jid bare [$client cget -jid]] \
            -command [list apply {{command token result} { {*}$command $result }} $command]
    }

    proc AsText {v} { encoding convertfrom utf-8 [encoding convertto utf-8 $v] }

    proc FetchError {result} {
        if {[dict get $result status] eq "ok"} { return "HTTP [dict get $result code]" }
        set why [dict getdef $result error ""]
        if {$why eq ""} { set why [dict getdef $result message ""] }
        return $why
    }

    proc Answer {command value} {
        if {$command ne ""} { {*}$command $value }
    }

    proc Fail {onerror msg} {
        if {$onerror ne ""} {
            {*}$onerror $msg
        } else {
            jlog warn "stickers: $msg"
        }
    }

    # -- the pack ------------------------------------------------------------

    # A <pack/> read: {id hash verified name summary restricted xml
    # stickers}. Its identity is what its publisher declares: `hash` its own
    # <hash/> as given and `id` that hash's first 24 characters, which the
    # caller holds the item id to. Our PackHash of it is computed beside it
    # and never decides: `verified` 1 when it agrees, else 0 with one
    # warning naming the pack (a function we do not compute counts as not
    # agreeing), since a reading of §4.3.2 that differs from ours must not
    # cost the user a pack; such a pack is kept but never published, and
    # never makes a pack of its id seen elsewhere `held` (Import,
    # HeldVerified). `stickers` is each item's ParseItem, in order.
    # Errors, saying why, only on a pack with no <hash/> (or one that is no
    # base64 of at least 24 characters), with no items or too many, and on
    # an item ParseItem refuses.
    # Whether tacky's own PackHash of a <pack/> is what its first <hash/>
    # declares (ParsePack's `verified`, quietly); 0 for a function tacky
    # does not compute.
    proc PackVerifies {pack} {
        foreach h [xsearch $pack hash -ns $NS_HASHES] {
            set algo [string tolower [xsearch $h -get @algo]]
            if {$algo ni $Algos
                    || [catch {binary decode base64 -strict [string trim [dict get $h body]]} want]
                    || [catch {PackHash $pack $algo} made]} { return 0 }
            return [expr {$made eq $want}]
        }
        return 0
    }

    proc ParsePack {pack} {
        set claim ""
        set algo ""
        foreach h [xsearch $pack hash -ns $NS_HASHES] {
            set claim [string trim [dict get $h body]]
            set algo [string tolower [xsearch $h -get @algo]]
            break
        }
        if {$claim eq ""} { error "it has no <hash/>" }
        if {[string length $claim] < 24 || [catch {binary decode base64 -strict $claim} want]} {
            error "its <hash/> is not base64: $claim"
        }
        set items [xsearch $pack item -ns $NS]
        if {[llength $items] == 0} { error "it has no stickers" }
        if {[llength $items] > $MaxStickers} { error "it has more than $MaxStickers stickers" }
        set stickers [lmap item $items { ParseItem $item }]
        set id [string range $claim 0 23]
        set name [Text $pack name]
        if {$algo ni $Algos} {
            set verified 0
            jlog warn "stickers: pack $id ($name) is hashed with \"$algo\", which tacky does not compute; kept under its declared hash unchecked"
        } else {
            set made [binary encode base64 [PackHash $pack $algo]]
            set verified [expr {$made eq [binary encode base64 $want]}]
            if {!$verified} {
                jlog warn "stickers: pack $id ($name) declares hash $claim, tacky computes $made; kept under its declared hash"
            }
        }
        dict create id $id hash $claim verified $verified \
            name $name summary [Text $pack summary] \
            restricted [expr {[llength [xsearch $pack restricted -ns $NS]] > 0}] \
            xml [::tacky::core::xml::write $pack] stickers $stickers
    }

    # One <item/> of a pack: {id hash mime name size width height urls
    # suggest}. Its <file/> must carry a <desc/> with no xml:lang (its name)
    # and a hash; its id is the base64 of its sha-256, or of its first hash
    # when it has none, `hash` that hash as algo:base64, `urls` the https
    # sources of its <sources/>.
    proc ParseItem {item} {
        set file [lindex [xsearch $item file -ns $NS_META] 0]
        if {$file eq ""} { error "a sticker has no <file/>" }
        set desc [Desc $file]
        if {$desc eq ""} { error "a sticker has no <desc/>" }
        set hashes [hash_nodes $file]
        if {[llength $hashes] == 0} { error "the sticker \"$desc\" has no hash" }
        set pick [lindex $hashes 0]
        foreach pair $hashes {
            if {[lindex $pair 0] eq "sha-256"} { set pick $pair; break }
        }
        set size [string trim [xsearch $file size -get body]]
        if {![string is entier -strict $size] || $size < 0 || $size >= 2**53} { set size 0 }
        set att [MergeFileMetadata {width 0 height 0} $file]
        set urls {}
        foreach target [xsearch $item sources -ns $NS_SFS url-data -gather @target] {
            if {[StickerUrl $target]} { lappend urls $target }
        }
        dict create id [lindex $pick 1] hash [join $pick :] \
            mime [string trim [xsearch $file media-type -get body]] name $desc \
            size $size width [dict get $att width] height [dict get $att height] \
            urls $urls suggest [xsearch $item suggest -gather body]
    }

    # Whether a pack's source is one a sticker may be sent with in a
    # cleartext <url-data/>: https, or plain http to this machine (what the
    # transfer allows). Never an aesgcm:// URL, whose fragment is its key.
    proc StickerUrl {url} {
        if {[regexp -nocase {^https://[^/?#\s]+} $url]} { return 1 }
        regexp -nocase {^http://(127(\.[0-9]+){3}|localhost|\[::1\])(:[0-9]+)?(/|$)} $url
    }

    # The <desc/> of a <file/> that carries no xml:lang.
    proc Desc {file} {
        foreach d [xsearch $file desc] {
            if {[Lang $d] eq ""} { return [dict get $d body] }
        }
        return ""
    }

    # A pack's <name/> or <summary/> to show: the one with no xml:lang, else
    # the first.
    proc Text {pack tag} {
        set all [xsearch $pack $tag -ns $NS]
        foreach n $all {
            if {[Lang $n] eq ""} { return [dict get $n body] }
        }
        if {[llength $all]} { return [dict get [lindex $all 0] body] }
        return ""
    }

    proc Lang {node} {
        set attrs [dict get $node attrs]
        if {[dict exists $attrs $XML_LANG]} { return [dict get $attrs $XML_LANG] }
        return [dict getdef $attrs xml:lang ""]
    }

    # XEP-0449 §4.3.2, to the letter: the raw digest under $algo of
    #   Meta     each <name/> and <summary/> as its element name, its
    #            xml:lang and its text, each followed by 0x1f, the whole
    #            followed by 0x1e; these sorted bytewise and joined, then
    #            0x1c;
    #   Stickers each <item/> as its <file/>'s <desc/> text and 0x1e, then
    #            its <file/>'s <hash/>es, each its algo and its text each
    #            followed by 0x1f, the whole followed by 0x1e, sorted
    #            bytewise and joined, then 0x1d; these sorted bytewise and
    #            joined, then 0x1c;
    # Meta then Stickers, every text UTF-8. Text is taken as it stands, not
    # trimmed.
    proc PackHash {pack algo} {
        set U \x1f; set R \x1e; set G \x1d; set F \x1c
        set meta {}
        foreach child [dict get $pack children] {
            set tag [dict get $child tag]
            if {$tag ni {name summary} || [dict get $child ns] ne $NS} continue
            lappend meta [encoding convertto utf-8 \
                "$tag$U[Lang $child]$U[dict get $child body]$U$R"]
        }
        set stickers {}
        foreach item [xsearch $pack item -ns $NS] {
            set file [lindex [xsearch $item file -ns $NS_META] 0]
            set hs {}
            foreach h [xsearch $file hash -ns $NS_HASHES] {
                lappend hs [encoding convertto utf-8 \
                    "[xsearch $h -get @algo]$U[dict get $h body]$U$R"]
            }
            lappend stickers [string cat [encoding convertto utf-8 "[Desc $file]$R"] \
                [join [lsort $hs] ""] $G]
        }
        set bytes [string cat [join [lsort $meta] ""] $F [join [lsort $stickers] ""] $F]
        return [::tacky::crypto::digest $algo $bytes]
    }

    # $pack with $item appended after its last <item/>, and its <hash/> made
    # anew (sha-256) at its end.
    # $pack without the child $item, its <hash/> made again.
    proc WithoutItem {pack item} {
        set kids {}
        set gone 0
        foreach child [dict get $pack children] {
            if {[dict get $child tag] eq "hash" && [dict get $child ns] eq $NS_HASHES} continue
            if {!$gone && $child eq $item} { set gone 1; continue }
            lappend kids $child
        }
        dict set pack children $kids
        set h [binary encode base64 [PackHash $pack sha-256]]
        dict lappend pack children [j hash -ns $NS_HASHES -algo sha-256 -body $h]
        return $pack
    }

    proc WithItem {pack item} {
        set kids {}
        set last -1
        foreach child [dict get $pack children] {
            if {[dict get $child tag] eq "hash" && [dict get $child ns] eq $NS_HASHES} continue
            lappend kids $child
            if {[dict get $child tag] eq "item"} { set last [expr {[llength $kids] - 1}] }
        }
        if {$last < 0} {
            lappend kids $item
        } else {
            set kids [linsert $kids [expr {$last + 1}] $item]
        }
        dict set pack children $kids
        set h [binary encode base64 [PackHash $pack sha-256]]
        dict lappend pack children [j hash -ns $NS_HASHES -algo sha-256 -body $h]
        return $pack
    }

    # A new pack named $name (with $summary unless "") of $items, its
    # <hash/> (sha-256) last; written and read back, as one off the wire.
    proc MakePack {name summary items} {
        set pack [j pack -ns $NS {
            j name -ns $::tacky_stickers::NS -body $name
            if {$summary ne ""} { j summary -ns $::tacky_stickers::NS -body $summary }
        }]
        foreach item $items { dict lappend pack children $item }
        set h [binary encode base64 [PackHash \
            [::tacky::core::xml::parse [::tacky::core::xml::write $pack]] sha-256]]
        dict lappend pack children [j hash -ns $NS_HASHES -algo sha-256 -body $h]
        ::tacky::core::xml::parse [::tacky::core::xml::write $pack]
    }

    # One pack item: the XEP-0446 <file/> (media type, desc, size,
    # dimensions when known, the sha-256) and $url as its one source.
    proc NewItem {mime desc size width height hash url} {
        j item -ns $NS {
            j file -ns $::tacky_stickers::NS_META {
                j media-type -body $mime
                j desc -body $desc
                j size -body $size
                if {$width > 0 && $height > 0} { j dimensions -body ${width}x$height }
                j hash -ns $::tacky_stickers::NS_HASHES -algo sha-256 -body $hash
            }
            j sources -ns $::tacky_stickers::NS_SFS {
                j url-data -ns $::tacky_stickers::NS_URLDATA -target $url
            }
        }
    }

    # The image file at $path, read for a sticker: {bytes hash desc}, its
    # sha-256 in base64 and its name without the extension. An error, named
    # for $who, when it is not readable, empty, past MaxStickerBytes or no
    # image ImageInfo takes.
    proc ReadImage {path who} {
        if {![file isfile $path] || ![file readable $path]} {
            error "$who: cannot read \"$path\""
        }
        set size [file size $path]
        if {$size == 0} { error "$who: \"$path\" is empty" }
        if {$size > $MaxStickerBytes} {
            error "$who: \"$path\" is $size bytes, a sticker at most $MaxStickerBytes"
        }
        set f [open $path rb]
        try { set bytes [read $f] } finally { close $f }
        if {[ImageInfo $bytes] eq ""} {
            error "$who: \"$path\" is not an image a sticker can be (PNG, WebP, GIF, JPEG or AVIF)"
        }
        set desc [file rootname [file tail $path]]
        if {$desc eq ""} { set desc sticker }
        dict create bytes $bytes desc $desc \
            hash [binary encode base64 [::tacky::crypto::digest sha-256 $bytes]]
    }

    # A pack read by ParsePack as the host sees it (StickerPack), with its
    # `uri` and whether the account holds it.
    proc PackView {info uri held} {
        set stickers [lmap st [dict get $info stickers] {
            dict create id [dict get $st id] hash [dict get $st hash] mime [dict get $st mime] \
                name [dict get $st name] size [dict get $st size] width [dict get $st width] \
                height [dict get $st height] url [lindex [dict get $st urls] 0] \
                suggest [dict get $st suggest]
        }]
        dict create id [dict get $info id] hash [dict get $info hash] name [dict get $info name] \
            summary [dict get $info summary] restricted [dict get $info restricted] \
            held [expr {$held ? 1 : 0}] uri $uri stickers $stickers
    }

    # {mime width height} of an image read off its first bytes, the size 0
    # 0 where it is not cheap to read; {} for none we take.
    proc ImageInfo {bytes} {
        set w 0; set h 0
        if {[string range $bytes 0 7] eq "\x89PNG\r\n\x1a\n"} {
            if {[string range $bytes 12 15] eq "IHDR"} {
                binary scan $bytes @16IuIu w h
            }
            return [list image/png $w $h]
        }
        if {[string range $bytes 0 3] eq "RIFF" && [string range $bytes 8 11] eq "WEBP"} {
            switch -- [string range $bytes 12 15] {
                "VP8 " {
                    if {[binary scan $bytes @26susu w h] == 2} {
                        set w [expr {$w & 0x3fff}]; set h [expr {$h & 0x3fff}]
                    }
                }
                VP8L {
                    if {[binary scan $bytes @21iu b] == 1} {
                        set w [expr {($b & 0x3fff) + 1}]
                        set h [expr {(($b >> 14) & 0x3fff) + 1}]
                    }
                }
                VP8X {
                    if {[binary scan $bytes @24cucucucucucu a b c d e f] == 6} {
                        set w [expr {1 + ($a | ($b << 8) | ($c << 16))}]
                        set h [expr {1 + ($d | ($e << 8) | ($f << 16))}]
                    }
                }
            }
            return [list image/webp $w $h]
        }
        if {[string range $bytes 0 5] in {GIF87a GIF89a}} {
            binary scan $bytes @6susu w h
            return [list image/gif $w $h]
        }
        if {[string range $bytes 0 1] eq "\xff\xd8"} {
            # The first start-of-frame marker (C0..CF, not C4 C8 CC).
            set at 2
            set n [string length $bytes]
            while {$at + 8 < $n} {
                binary scan $bytes @${at}cucuSu ff marker len
                if {$ff != 0xff} break
                if {$marker in {0xd8 0x01} || ($marker >= 0xd0 && $marker <= 0xd7)} {
                    incr at 2
                    continue
                }
                if {$marker >= 0xc0 && $marker <= 0xcf && $marker ni {0xc4 0xc8 0xcc}} {
                    binary scan $bytes @[expr {$at + 5}]SuSu h w
                    break
                }
                incr at [expr {2 + $len}]
            }
            return [list image/jpeg $w $h]
        }
        if {[string range $bytes 4 7] eq "ftyp" && [string range $bytes 8 11] in {avif avis}} {
            return [list image/avif 0 0]
        }
        return {}
    }
}
