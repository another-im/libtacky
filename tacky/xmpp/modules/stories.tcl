if 0 {
    tacky_stories - XEP-0501 Pubsub Stories, over XEP-0472 Pubsub Social
    Feed (XEP-0501 0.2.0, XEP-0472 0.2.1, both Experimental). Reserved in
    the wire API at 0.9.9-alpha6, the pure procs below since 1.1.6,
    implemented since 1.2.0.

    A story is an item on a person's PEP node
    urn:xmpp:pubsub-social-feed:stories:0: an Atom entry with exactly one
    enclosure, the media uploaded with XEP-0363, its title the caption.
    Ours is published with publish-options (since 1.3.0 XEP-0501 §4.1.1's
    pubsub#type urn:xmpp:pubsub-social-feed:stories:0 and pubsub#item_expire
    from -expires, with access model presence, persist_items, max_items
    max; a service refusing those is asked again with the last three
    alone) and retracted by us when it expires (XEP-0501 §5: a node's
    item_expire is not every server's), its expiry kept in the store so a
    restart retracts what expired meanwhile. The node's item_expire is the
    latest publish's: a server that enforces it takes an earlier story of
    ours by that, our timer by its own -expires.
    Contacts' stories come through the node's +notify (advertised, with the
    node's namespace) or a subscription; they are kept in the store until
    they expire (their <published/> and the node's pubsub#item_expire as
    its disco#info meta-data says, asked once a session per person, since
    1.3.0; a day when it says none; at most 512, since 1.3.0 at most 64 of
    one person's, one pushed out told <Retracted>), so `list` without -jid
    answers every contact's and our own. Ours published on another device
    are kept as ours (since 1.3.0): any device online retracts one when it
    expires. Viewed state is the account's
    (since 1.3.0; before, this device's): a sealed list of ours,
    https://ns.another.im/stories-viewed/0 (docs/protocol/stories-viewed-0.md, pte_seal
    as the chat list's marks), kept in step with the other devices by
    union, each entry until its story expires.

    Tacky API (since 1.2.0):
        tacky stories publish -acc $acc -path $file ?-caption $text? ?-expires $seconds?
                                                   -> the story's id
        tacky stories delete -acc $acc -id $itemId
        tacky stories list -acc $acc ?-jid $bare?  -> list of Story, newest first
        tacky stories mark_viewed -acc $acc -jid $bare -id $itemId

    Events:
        tacky listen stories <Published>   ;# -acc $acc -jid $bare -story $Story
        tacky listen stories <Retracted>   ;# -acc $acc -jid $bare -id $itemId
                                           ;# (retracted by its publisher, or
                                           ;# since 1.3.0 a kept one expired:
                                           ;# at its Story.expires, or at the
                                           ;# first <Ready> after it)

    The pure procs:
        stories::entry_node story     -> the Atom <entry/> of a story dict
        stories::parse_entry node     -> a story dict, or "" for an entry
                                         without exactly one enclosure
                                         (XEP-0501 §4: "MUST have only one")
        stories::node_config ?expire? -> the publish-options fields
                                         {var value ...} of the node

    A story dict: url mime caption (the enclosure's title), atom_id title
    published updated (XEP-0082 strings) and expires (seconds, "" when the
    node's item_expire is what retracts it).
}

namespace eval stories {
    variable NS_NODE urn:xmpp:pubsub-social-feed:stories:0
    variable NS_NOTIFY urn:xmpp:pubsub-social-feed:stories:0+notify
    variable NS_FEED urn:xmpp:pubsub-social-feed:1
    # XEP-0501 §4: stories usually live a day.
    variable DefaultExpire 86400
}

# The Atom entry of a story: one <link rel='enclosure'/> (the media, its
# caption as the link's title), the entry's title the caption too, and
# its <author/> the publisher (RFC 4287 4.1.2: an entry not in a feed with
# one MUST have an author).
proc stories::entry_node {story} {
    set s [dict merge {url "" mime "" caption "" atom_id "" title ""
        published "" updated "" author "" author_jid ""} $story]
    set title [dict get $s title]
    if {$title eq ""} { set title [dict get $s caption] }
    set link [dict create rel enclosure href [dict get $s url]]
    if {[dict get $s mime] ne ""} { dict set link type [dict get $s mime] }
    if {[dict get $s caption] ne ""} { dict set link title [dict get $s caption] }
    microblog::entry_node [dict create atom_id [dict get $s atom_id] \
        title $title published [dict get $s published] \
        updated [dict get $s updated] links [list $link] \
        author [dict get $s author] author_jid [dict get $s author_jid]]
}

proc stories::parse_entry {node} {
    set e [microblog::parse_entry $node]
    set enc [lmap l [dict get $e links] {
        if {[dict getdef $l rel ""] ne "enclosure"} continue
        set l
    }]
    if {[llength $enc] != 1} { return "" }
    set l [lindex $enc 0]
    dict create url [dict getdef $l href ""] mime [dict getdef $l type ""] \
        caption [dict getdef $l title ""] atom_id [dict get $e atom_id] \
        title [dict get $e title] published [dict get $e published] \
        updated [dict get $e updated] expires ""
}

# The stories node's publish-options (XEP-0501 §4): pubsub#type the stories
# namespace, access model presence, and item_expire.
proc stories::node_config {{expire ""}} {
    variable NS_NODE
    variable DefaultExpire
    if {$expire eq ""} { set expire $DefaultExpire }
    list pubsub#type $NS_NODE pubsub#access_model presence \
        pubsub#item_expire $expire
}

tacky::type tacky_stories {
    option -client -readonly yes

    typevariable NS urn:xmpp:pubsub-social-feed:stories:0
    typevariable NS_ATOM http://www.w3.org/2005/Atom
    # Stories of others kept, at most (the newest kept when over), and of
    # them at most MaxPerPublisher of one person's, so one contact's burst
    # takes no other's (R13-XEP-10).
    typevariable MaxSeen 512
    typevariable MaxPerPublisher 64
    typevariable NS_INFO http://jabber.org/protocol/disco#info
    typevariable NS_META http://jabber.org/protocol/pubsub#meta-data
    # A story we are told longer than this is read as this (XEP-0501 §4:
    # usually a day; a week at most here).
    typevariable MaxExpire 604800
    typevariable MaxCaption 1024

    variable client
    # id -> expiry (epoch seconds) of our own stories, kept in the store.
    variable Own {}
    # "jid id" -> Story of the others' we were told or read.
    variable Seen {}
    # "jid id" -> the expiry (epoch seconds) of a story the account viewed,
    # here or on another device (1 before 1.3.0, read as its Seen expiry).
    variable Viewed {}
    typevariable NS_VIEWED https://ns.another.im/stories-viewed/0
    variable Loaded 0
    # id -> the `after` that retracts our own story when it expires.
    variable Timers {}
    # bare JID -> the seconds its stories node keeps an item (its
    # pubsub#item_expire, else a day), learnt this session; and the
    # commands waiting for one asked.
    variable Lifetimes {}
    variable LifetimeWait {}
    # bare JID -> the item events of its waiting for that lifetime, in order.
    variable Pending {}
    # The `after` that tells the next kept story's expiry.
    variable SeenTimer ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client pubsub handler $NS -allowed [mymethod MayPublish] [mymethod OnEvent]
        $client caps addFeature $NS
        $client caps addFeature $NS+notify
        $client bus subscribe $self <Ready> [mymethod OnReady]
        # The viewed list, read at <Ready> only once the account has
        # stories about (-lazy), else at the first one told or listed.
        if {[catch {
            $client pte_seal sync stories-viewed -node $NS_VIEWED -what "viewed stories" \
                -list "a viewed stories list" -signer verified -stamp [mymethod viewedTs] \
                -snapshot [mymethod ViewedItem] -apply [mymethod ApplyViewedItem] -merge 1 \
                -lazy [mymethod UsesStories]
        } err]} {
            jlog debug "stories: viewed state not synced: $err"
        }
    }

    destructor {
        catch {$client pubsub unhandler $NS}
        catch {$client bus unsubscribe $self}
        dict for {id t} $Timers { tacky::clock after cancel $t }
        tacky::clock after cancel $SeenTimer
    }

    # -- state ------------------------------------------------------------------

    method Load {} {
        if {$Loaded} return
        set Loaded 1
        foreach key {own seen viewed} var {Own Seen Viewed} {
            if {![catch {[$client store] module_get_text [$client account_id] stories $key} text]
                    && ![catch {dict size $text}]} {
                set $var $text
            }
        }
        # A 1.2 mark (1) takes its story's expiry, or a day.
        dict for {key at} $Viewed {
            if {![string is entier -strict $at] || $at < 1000000000} {
                set s [dict getdef $Seen $key {}]
                dict set Viewed $key [dict getdef $s expires [expr {[Now] + $::stories::DefaultExpire}]]
            }
        }
    }

    # -- the viewed list (https://ns.another.im/stories-viewed/0, since 1.3.0) --------------

    method UsesStories {} {
        $self Load
        expr {[dict size $Viewed] || [dict size $Seen] || [dict size $Own]}
    }

    method viewedTs {} {
        if {[catch {[$client store] module_get_text [$client account_id] stories viewed_ts} ts]
                || ![string is entier -strict $ts] || $ts < 0} {
            return 0
        }
        return $ts
    }

    method SetViewedTs {ts} {
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] stories viewed_ts $ts]]}
    }

    # A change here: stamped past the clock and the stamp it had, published.
    method ViewedChanged {} {
        set now [tacky::clock microseconds]
        set ts [$self viewedTs]
        $self SetViewedTs [expr {$now > $ts ? $now : $ts + 1}]
        catch {$client pte_seal publish stories-viewed}
    }

    # {ts xml}: the viewed stories not expired, with their expiries, at most
    # MaxSeen of them by Bounded's rule (the reader's: a list longer than
    # the reader keeps would have it publish what it dropped, R13-XEP-4).
    method ViewedItem {} {
        $self Load
        set now [Now]
        set live [dict filter $Viewed script {key at} { expr {$at > $now} }]
        list [$self viewedTs] [::tacky::core::xml::write [j stories -ns $NS_VIEWED {
            dict for {key at} [Bounded $live $MaxSeen] {
                lassign $key jid id
                j story -jid $jid -id $id -expires $at
            }
        }]]
    }

    # The views of $views kept when there are more than $max: the latest to
    # expire, ties by key (stories-viewed-0.md §6), so every device bounds
    # the same set the same way.
    proc Bounded {views max} {
        if {[dict size $views] <= $max} { return $views }
        set order [lsort -integer -decreasing -index 1 \
            [lsort -index 0 [lmap {key at} $views { list $key $at }]]]
        set out {}
        foreach pair [lrange $order 0 $max-1] { dict set out {*}$pair }
        return $out
    }

    # Another device's newer list: its entries joined to ours (a view is
    # never taken back; one both hold keeps the later expiry), each until
    # its expiry, at most a week ahead, the whole bounded as ViewedItem
    # bounds it; one whose jid is no bare JID, whose id is empty or whose
    # expiry passed is left out. 1 when what ours keeps holds a view the
    # list lacks or has a later expiry for, so ours goes up again (stamped
    # past the list's); never for a view the bound dropped, so two devices
    # agree after one round (R13-XEP-4). An error for XML that is no such
    # list.
    method ApplyViewedItem {ts xml from} {
        if {[catch {::tacky::core::xml::parse $xml} node]
                || [dict get $node tag] ne "stories" || [dict get $node ns] ne $NS_VIEWED} {
            error "not a list of $NS_VIEWED"
        }
        $self Load
        set now [Now]
        set theirs {}
        xsearch $node story -script st {
            set jid [xsearch $st -get @jid]
            set id [xsearch $st -get @id]
            set at [xsearch $st -get @expires]
            if {$id eq "" || [string length $id] > 256 || ![jid valid $jid] || [jid resource $jid] ne ""} continue
            if {![string is entier -strict $at] || $at <= $now} continue
            set key [list [jid norm $jid] $id]
            set at [expr {min($at, $now + $MaxExpire)}]
            if {![dict exists $theirs $key] || [dict get $theirs $key] < $at} {
                dict set theirs $key $at
            }
        }
        set theirs [Bounded $theirs $MaxSeen]
        set merged [dict filter $Viewed script {key at} { expr {$at > $now} }]
        dict for {key at} $theirs {
            if {![dict exists $merged $key] || [dict get $merged $key] < $at} {
                dict set merged $key $at
            }
        }
        set merged [Bounded $merged $MaxSeen]
        set extra 0
        dict for {key at} $merged {
            if {![dict exists $theirs $key] || [dict get $theirs $key] < $at} { set extra 1; break }
        }
        set changed [expr {[dict size $merged] != [dict size $Viewed]}]
        dict for {key at} $merged {
            if {![dict exists $Viewed $key] || [dict get $Viewed $key] != $at} { set changed 1 }
            if {![dict exists $Viewed $key] && [dict exists $Seen $key]} { dict set Seen $key viewed 1 }
        }
        if {$changed} {
            set Viewed $merged
            $self Save viewed seen
        }
        $self SetViewedTs [expr {$extra ? $ts + 1 : $ts}]
        return $extra
    }

    method Save {args} {
        set ops {}
        foreach key $args {
            set var [dict get {own Own seen Seen viewed Viewed} $key]
            lappend ops [::tacky::core::storage::op_module_put_text \
                [$client account_id] stories $key [set $var]]
        }
        catch {[$client store] commit $ops}
    }

    proc Now {} { tacky::clock seconds }

    proc Stamp {secs} { clock format $secs -format %Y-%m-%dT%H:%M:%SZ -gmt 1 }

    proc Fail {onerror msg} {
        if {$onerror ne ""} { {*}$onerror $msg } else { jlog warn "stories: $msg" }
    }

    proc Answer {command value} {
        if {$command ne ""} { {*}$command $value }
    }

    method Own {} { jid norm [jid bare [$client cget -jid]] }

    method MayPublish {bare} {
        if {![catch {$client roster itemOf $bare} item] && $item ne ""} { return 1 }
        expr {[$client pubsub subscribed $bare $NS] ne "-"}
    }

    # A Story of an <item/> on $jid's stories node, "" for one that is no
    # story (XEP-0501 §4: exactly one enclosure). It expires a day after
    # it was published, or when we said for our own.
    method StoryOf {jid item {lifetime ""}} {
        set entry [lindex [xsearch $item entry -ns $NS_ATOM] 0]
        if {$entry eq ""} { return "" }
        set s [stories::parse_entry $entry]
        if {$s eq "" || [dict get $s url] eq ""} { return "" }
        set id [xsearch $item -get @id]
        if {$id eq ""} { return "" }
        set published [ParseTimestamp [dict get $s published]]
        # A stamp ahead of our clock is read as now: it would keep the
        # story past its day (and first in every list) for as long as it
        # lies ahead.
        set published [expr {$published eq "" ? [Now] : min($published / 1000000, [Now])}]
        if {$lifetime eq ""} { set lifetime $::stories::DefaultExpire }
        set expires [expr {$published + $lifetime}]
        if {[dict exists $Own $id] && $jid eq [$self Own]} { set expires [dict get $Own $id] }
        dict create id $id jid $jid url [dict get $s url] mime [dict get $s mime] \
            caption [string range [dict get $s caption] 0 $MaxCaption-1] \
            published $published expires $expires \
            viewed [dict exists $Viewed [list $jid $id]]
    }

    # {key published} pairs newest first, ties by key.
    proc Newest {pairs} {
        lsort -integer -decreasing -index 1 [lsort -index 0 $pairs]
    }

    # The expired go (told, Expired); past MaxPerPublisher of one person's
    # their oldest, then past MaxSeen the oldest of all, each told as
    # <Retracted> (since 1.3.0: before, the eviction went unsaid, so the
    # host's view and `list` disagreed) but for the ones in the dict
    # $fresh, just taken in and never told. Kept in the store when any
    # went.
    method Prune {{fresh {}}} {
        $self Expired
        set gone {}
        set by {}
        dict for {key st} $Seen {
            dict lappend by [lindex $key 0] [list $key [dict get $st published]]
        }
        dict for {jid pairs} $by {
            if {[llength $pairs] <= $MaxPerPublisher} continue
            foreach pair [lrange [Newest $pairs] $MaxPerPublisher end] { lappend gone [lindex $pair 0] }
        }
        foreach key $gone { dict unset Seen $key }
        if {[dict size $Seen] > $MaxSeen} {
            set order [Newest [lmap {key st} $Seen { list $key [dict get $st published] }]]
            foreach pair [lrange $order $MaxSeen end] {
                lappend gone [lindex $pair 0]
                dict unset Seen [lindex $pair 0]
            }
        }
        if {[llength $gone]} { $self Save seen }
        foreach key $gone {
            if {[dict exists $fresh $key]} continue
            lassign $key jid id
            $client emit stories <Retracted> -jid $jid -id $id
        }
        # A view lasts as long as its story: another device's may be of one
        # not told here yet.
        set now [Now]
        dict for {key at} $Viewed {
            if {$at <= $now} { dict unset Viewed $key }
        }
        set Viewed [Bounded $Viewed $MaxSeen]
    }

    # Every kept story whose expiry has come goes from the store and is told
    # as <Retracted> (since 1.3.0: before, it went unsaid, Story.expires
    # being the host's to watch); the next expiry is then waited for. A
    # restart tells at its <Ready> what expired meanwhile. Our own expire
    # by their retraction (Expire), whose notification tells them.
    method Expired {} {
        tacky::clock after cancel $SeenTimer
        set SeenTimer ""
        set now [Now]
        set gone {}
        set next ""
        dict for {key s} $Seen {
            set at [dict get $s expires]
            if {$at <= $now} {
                lappend gone $key
            } elseif {$next eq "" || $at < $next} {
                set next $at
            }
        }
        foreach key $gone { dict unset Seen $key }
        if {[llength $gone]} { $self Save seen viewed }
        foreach key $gone {
            lassign $key jid id
            $client emit stories <Retracted> -jid $jid -id $id
        }
        if {$next ne ""} {
            # `after` takes at most a 32-bit count of milliseconds.
            set left [expr {min(($next - $now) * 1000, 2000000000)}]
            set SeenTimer [tacky::clock after $left [list catch [mymethod Expired]]]
        }
    }

    # -- our own stories -----------------------------------------------------------

    method publish {args} {
        set path [dict getdef $args -path ""]
        if {$path eq "" || ![file isfile $path]} { error "stories publish: no file at \"$path\"" }
        set expires [dict getdef $args -expires $::stories::DefaultExpire]
        if {![string is entier -strict $expires] || $expires < 60 || $expires > $MaxExpire} {
            error "stories publish: -expires is seconds from 60 to $MaxExpire, not \"$expires\""
        }
        set caption [dict getdef $args -caption ""]
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client stories publish \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        $client file upload -path $path -command [mymethod OnUploaded $path $caption $expires $command $onerror]
    }

    method OnUploaded {path caption expires command onerror url} {
        if {$url eq ""} {
            Fail $onerror "Could not upload [file tail $path]"
            return
        }
        $self Load
        set id [binary encode hex [::tacky::crypto::random 12]]
        set now [Now]
        set me [$self Own]
        set entry [stories::entry_node [dict create url $url \
            mime [attachment_mime [file tail $path]] caption $caption \
            atom_id "tag:[jid domain $me],[clock format $now -format %Y-%m-%d -gmt 1]:stories-$id" \
            published [Stamp $now] updated [Stamp $now] \
            author [jid username $me] author_jid $me]]
        # The node as XEP-0501 §4.1.1 has it, by publish-options: its
        # pubsub#type, access model presence and item_expire. Its expiry is
        # ours to enforce all the same (XEP-0501 §5: retracted when it
        # expires), as a node's item_expire is not every server's; a service
        # that refuses the type or the expiry is asked again without them.
        $client pubsub Publish $me $NS $id $entry \
            [list {*}[stories::node_config $expires] pubsub#persist_items true pubsub#max_items max] \
            [mymethod OnPublished $now $expires $command] \
            [mymethod OnPublishRefused $me $id $entry $now $expires $command $onerror]
    }

    method OnPublishRefused {me id entry now expires command onerror msg} {
        jlog inform "stories: the stories node refused its type or expiry ($msg); publishing without them"
        $client pubsub Publish $me $NS $id $entry \
            [list pubsub#access_model presence pubsub#persist_items true pubsub#max_items max] \
            [mymethod OnPublished $now $expires $command] $onerror
    }

    method OnPublished {now expires command id} {
        dict set Own $id [expr {$now + $expires}]
        $self Save own
        $self Schedule $id
        Answer $command $id
    }

    # Retract our story $id when it expires, now if it has.
    method Schedule {id} {
        if {[dict exists $Timers $id]} { tacky::clock after cancel [dict get $Timers $id] }
        set left [expr {([dict get $Own $id] - [Now]) * 1000}]
        if {$left < 0} { set left 0 }
        # `after` takes at most a 32-bit count of milliseconds.
        if {$left > 2000000000} { set left 2000000000 }
        dict set Timers $id [tacky::clock after $left [list catch [mymethod Expire $id]]]
    }

    method Expire {id} {
        dict unset Timers $id
        if {![dict exists $Own $id]} return
        if {[dict get $Own $id] > [Now]} { $self Schedule $id; return }
        $self Retract $id "" ""
    }

    method Retract {id command onerror} {
        $client pubsub Retract [$self Own] $NS $id true \
            [mymethod OnRetracted $id $command] \
            [list apply {{self id command onerror msg} {
                # Gone already (another device, the server's item_expire).
                if {[string match "*: item-not-found" $msg]} {
                    $self OnRetracted $id $command ""
                } else {
                    ::tacky_stories::Fail $onerror $msg
                }
            }} $self $id $command $onerror]
    }

    method OnRetracted {id command value} {
        dict unset Own $id
        if {[dict exists $Timers $id]} {
            tacky::clock after cancel [dict get $Timers $id]
            dict unset Timers $id
        }
        $self Save own
        Answer $command ""
    }

    method delete {args} {
        set id [dict getdef $args -id ""]
        if {$id eq ""} { error "stories delete: -id is required" }
        $self Load
        $self Retract $id [dict getdef $args -command ""] [tacky_onerror $client stories delete \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    # A fresh session: our own stories' timers again, and the ones that
    # expired while we were away retracted.
    method OnReady {args} {
        set Lifetimes {}
        $self Load
        dict for {id _} $Own { $self Schedule $id }
        $self Expired
    }

    # -- others' stories -------------------------------------------------------------

    # {*}$cmd SECONDS: how long $jid's stories node keeps an item, its
    # pubsub#item_expire as the node's disco#info meta-data says (XEP-0060
    # §5.4), at most a week; a day when it says none or cannot be read.
    # Asked once a session per person.
    method LifetimeOf {jid cmd} {
        if {[dict exists $Lifetimes $jid]} {
            {*}$cmd [dict get $Lifetimes $jid]
            return
        }
        set first [expr {![dict exists $LifetimeWait $jid]}]
        dict lappend LifetimeWait $jid $cmd
        if {!$first} return
        ::tacky::disco::ask $client $jid [mymethod OnNodeInfo $jid] -node $NS
    }

    method OnNodeInfo {jid stanza} {
        set lifetime [NodeLifetime $stanza]
        dict set Lifetimes $jid $lifetime
        set waiting [dict getdef $LifetimeWait $jid {}]
        dict unset LifetimeWait $jid
        foreach cmd $waiting { {*}$cmd $lifetime }
    }

    # The item_expire of a disco#info answer's meta-data form, bounded: a
    # day for none, 0, or anything that is no number of seconds.
    proc NodeLifetime {stanza} {
        set out $::stories::DefaultExpire
        if {[xsearch $stanza -get @type] ne "result"} { return $out }
        foreach x [xsearch $stanza query x -ns jabber:x:data] {
            set fields {}
            foreach f [xsearch $x field] {
                dict set fields [xsearch $f -get @var] [string trim [xsearch $f value -get body]]
            }
            if {[dict getdef $fields FORM_TYPE ""] ne $::tacky_stories::NS_META} continue
            set v [dict getdef $fields pubsub#item_expire ""]
            if {[regexp {^[0-9]{1,12}$} $v] && $v > 0} {
                set out [expr {min(max($v, 60), $::tacky_stories::MaxExpire)}]
            }
        }
        return $out
    }

    method list {args} {
        $self Load
        catch {$client pte_seal want stories-viewed}
        set who [string trim [dict getdef $args -jid ""]]
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client stories list \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        if {$who eq ""} {
            $self Prune
            set out [dict values $Seen]
            # Our own, as we published them, read from our node.
            $client pubsub Items [$self Own] $NS {} {} \
                [mymethod Lifetime OnListed [$self Own] $out $command] \
                [list apply {{self out command msg} { $self OnListed "" $out $command {items {}} }} \
                    $self $out $command]
            return
        }
        if {![jid valid $who] || [jid resource $who] ne ""} {
            error "stories list: not a bare JID: \"$who\""
        }
        set who [jid norm $who]
        $client pubsub Items $who $NS {} {} [mymethod Lifetime OnListed $who {} $command] \
            [list apply {{command onerror msg} {
                if {[string match "*: item-not-found" $msg]} {
                    ::tacky_stories::Answer $command {}
                } else {
                    ::tacky_stories::Fail $onerror $msg
                }
            }} $command $onerror]
    }

    # $method's arguments and the lifetime of $who's stories, once known.
    method Lifetime {method who args} {
        $self LifetimeOf $who [list apply {{self method who rest lifetime} {
            $self $method $who {*}$rest $lifetime
        }} $self $method $who $args]
    }

    method OnListed {who out command page {lifetime ""}} {
        set now [Now]
        set changed 0
        set fresh {}
        foreach i [dict get $page items] {
            set item [j item -id [dict get $i id] {
                if {[dict get $i payload] ne ""} { j #as-is [::tacky::core::xml::parse [dict get $i payload]] }
            }]
            set s [$self StoryOf $who $item $lifetime]
            if {$s eq "" || [dict get $s expires] <= $now} continue
            lappend out $s
            if {$who ne [$self Own]} {
                set key [list $who [dict get $s id]]
                if {![dict exists $Seen $key]} { dict set fresh $key 1 }
                dict set Seen $key $s
                set changed 1
            }
        }
        if {$changed} { $self Prune $fresh; $self Save seen }
        set sorted [lsort -integer -decreasing -index 1 [lmap s $out { list $s [dict get $s published] }]]
        Answer $command [lmap pair $sorted { lindex $pair 0 }]
    }

    # Viewed by the account: kept until the story expires and published to
    # the other devices (since 1.3.0).
    method mark_viewed {args} {
        $self Load
        set who [string trim [dict getdef $args -jid ""]]
        set id [dict getdef $args -id ""]
        if {![jid valid $who] || $id eq ""} { error "stories mark_viewed: -jid and -id are required" }
        set key [list [jid norm [jid bare $who]] $id]
        set at [expr {[Now] + $MaxExpire}]
        if {[dict exists $Seen $key]} {
            set at [dict get $Seen $key expires]
        } elseif {[lindex $key 0] eq [$self Own] && [dict exists $Own $id]} {
            set at [dict get $Own $id]
        }
        set had [dict exists $Viewed $key]
        dict set Viewed $key $at
        if {[dict exists $Seen $key]} { dict set Seen $key viewed 1 }
        $self Save viewed seen
        if {!$had} { $self ViewedChanged }
        Answer [dict getdef $args -command ""] ""
    }

    # A stories notification: <Published> for each story (kept), <Retracted>
    # for each retract.
    method OnEvent {stanza} {
        $self Load
        set from [jid norm [jid bare [xsearch $stanza -get @from]]]
        set items [lindex [xsearch $stanza event items] 0]
        if {$items eq ""} return
        if {[llength [xsearch $items item]]} {
            dict lappend Pending $from $items
            $self LifetimeOf $from [mymethod OnPending $from]
        } else {
            # A retract while $from's items wait for their lifetime takes
            # the retracted ones out of them (R13-XEP-9: else the retract
            # was applied first, to nothing, and the story was then kept
            # and told though gone from the node).
            if {[dict exists $Pending $from]} {
                set ids [xsearch $items retract -gather @id]
                dict set Pending $from [lmap waiting [dict get $Pending $from] {
                    dict set waiting children [lmap c [dict get $waiting children] {
                        if {[dict get $c tag] eq "item" && [xsearch $c -get @id] in $ids} continue
                        set c
                    }]
                    set waiting
                }]
            }
            $self OnItems $from $items $::stories::DefaultExpire
        }
    }

    # The first of $from's waiting item events, now its lifetime is known.
    method OnPending {from lifetime} {
        set queue [dict getdef $Pending $from {}]
        if {![llength $queue]} return
        if {[llength $queue] > 1} {
            dict set Pending $from [lrange $queue 1 end]
        } else {
            dict unset Pending $from
        }
        $self OnItems $from [lindex $queue 0] $lifetime
    }

    # The stories of one notification kept, then the bound applied once
    # (Prune), then <Published> told for each that stayed: one beyond the
    # bound is neither kept nor told (R13-XEP-10).
    method OnItems {from items lifetime} {
        catch {$client pte_seal want stories-viewed}
        set now [Now]
        set own [expr {$from eq [$self Own]}]
        set told {}
        set fresh {}
        set dirty 0
        foreach i [dict get $items children] {
            switch -- [dict get $i tag] {
                item {
                    set s [$self StoryOf $from $i $lifetime]
                    if {$s eq "" || [dict get $s expires] <= $now} continue
                    set id [dict get $s id]
                    set told [lmap t $told { if {[dict get $t id] eq $id} continue; set t }]
                    if {!$own} {
                        set key [list $from $id]
                        if {![dict exists $Seen $key]} { dict set fresh $key 1 }
                        dict set Seen $key $s
                        set dirty 1
                    } elseif {![dict exists $Own $id]} {
                        # Ours from another device (R13-XEP-14): kept as
                        # ours, its expiry its <published/> and our node's
                        # item_expire, so this device retracts it when it
                        # expires too (one that is gone is item-not-found,
                        # done) and a device that went away leaves none.
                        dict set Own $id [dict get $s expires]
                        $self Save own
                        $self Schedule $id
                    }
                    lappend told $s
                }
                retract {
                    set id [xsearch $i -get @id]
                    if {$id eq ""} continue
                    set told [lmap t $told { if {[dict get $t id] eq $id} continue; set t }]
                    dict unset Seen [list $from $id]
                    dict unset Viewed [list $from $id]
                    set dirty 1
                    if {$own && [dict exists $Own $id]} { $self OnRetracted $id "" "" }
                    $client emit stories <Retracted> -jid $from -id $id
                }
            }
        }
        if {$dirty} {
            $self Prune $fresh
            $self Save seen viewed
        }
        foreach s $told {
            if {!$own && ![dict exists $Seen [list $from [dict get $s id]]]} continue
            $client emit stories <Published> -jid $from -story $s
        }
    }
}
