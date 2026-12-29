# tacky_disco - XEP-0030 Service Discovery, both halves, for any entity: a
# client (tacky_client) or a component (tacky::xmpp::component's entity). It
# uses only the entity interface (kind, cget -jid, iq request/handler/respond,
# bus, emit, log), so the same file serves both.
#
# == Asking (the front end's plain question about one entity) ==
#
# The search module walks the domain once and keeps the services; caps keeps
# the server's own features. This is the plain question a client asks about
# any one entity when it wants to know more -- what a gateway is, what a
# room offers, what a service lists under a node (a gateway's commands, its
# rooms) -- answered as data and never cached, so a screen that asks again
# sees what the entity says now.
#
#   tacky disco info -acc $acc -jid $jid ?-node $node? -command $cb ?-onerror $ecb?
#       {identities {{category C type T name N lang L} ...} features {var ...}
#        forms {<form dict> ...}}
#       Identities in the entity's order (lang is the xml:lang, "" when the
#       identity has none: an entity may name itself once per language),
#       features sorted, and forms the XEP-0128 extended information -- each
#       <x jabber:x:data/> as forms.tcl parses it, its FORM_TYPE among the
#       fields -- in the entity's order. (The wire name is
#       `disco info`; snit reserves `info`, so client.tcl delegates it to
#       `describe`.)
#   tacky disco items -acc $acc -jid $jid ?-node $node? -command $cb ?-onerror $ecb?
#       {{jid J name N node X} ...}, in the entity's order; `name` and `node`
#       are "" when the item has none. A gateway's item list is the user's
#       chats there (XEP-0100); a node it does not
#       have is item-not-found, an entity that lists nothing at all answers
#       feature-not-implemented (XEP-0030 3.2). Both mean "nothing here" to a
#       browser, so they are an empty list to -command, with the condition
#       reported as
#         tacky listen disco <Empty> -acc $acc
#             -jid J -node N -condition C
#       and in the log. Any other refusal goes to -onerror.
#       A paged answer (XEP-0059: a <set/> with a <last/> short of its
#       <count/>) is followed page by page, up to MAX_PAGES, and -command
#       hears the whole list. A listing that breaks off -- a later page
#       refused, or too many pages -- hands -command what came and says so:
#         tacky listen disco <Truncated> -acc $acc
#             -jid J -node N -received K -count C -reason R
#       (count "" when the entity gave none; reason the stanza condition
#       or too-many-pages).
#   A refusal reaches -onerror as the server's text, or the fallback with
#   the stanza condition in parentheses.
#   `$E disco collect JID NODE CMD ONERROR ?ANNOUNCE?` is the same walk for a
#   module (search's domain walk), with no <Empty> when ANNOUNCE is 0.
#   `$E disco ask JID ?-node N? ?-fresh 1? -command CMD` is a module's
#   disco#info: one request per entity on the wire, its answer shared and
#   kept for the session (the method's comment).
#
# == Answering (what this entity says of itself) ==
#
# The module installs the disco#info and disco#items handlers when it is
# made, so every entity answers both. What it answers is a table of nodes,
# node "" being the entity itself with no node attribute; whoever registers
# something under a node shares the table (caps the client's identity and
# features, adhoc its commands node, bob its feature, a component's host its
# own), and a node is nothing special: one built by a module answers exactly
# like one a host built by hand.
#
#   $E disco identity CATEGORY TYPE ?-name N? ?-lang L? ?-node NODE?
#                                           add one (repeats are kept)
#   $E disco feature VAR ?VAR ..? ?-node NODE?     add (a set: once each)
#   $E disco form FORMDICT ?-node NODE?     XEP-0128 extended information,
#                                           offered as a result form; one
#                                           ::tacky::forms::offer cannot write
#                                           is an error here, at registration
#   $E disco listing -list LIST ?-node NODE?
#   $E disco listing -command CMD ?-node NODE?
#                                           the node's disco#items: LIST
#                                           {{jid J ?name N? ?node X?} ..}, or
#                                           {*}CMD FROM NODE -> LIST
#   $E disco entity CMD                     requests to an address other than
#                                           the entity's own (a component's
#                                           user@D or D/res): {*}CMD info|items
#                                           TO NODE FROM -> {identities ..
#                                           features .. forms ..} | LIST;
#                                           "" drops it
#   $E disco forget ?-node NODE?            a node's registrations, all of them
#   $E disco remove identity CATEGORY TYPE ?-node NODE?
#   $E disco remove feature VAR ?-node NODE?
#   $E disco remove listing ?-node NODE?    one registration at a time
#   $E disco remove form FORM_TYPE ?-node NODE?
#                                           the forms whose FORM_TYPE field
#                                           names FORM_TYPE (since 1.2.0)
#   $E disco alias NODE ?QUERY? | unalias NODE
#                                           NODE answers disco#info as the
#                                           entity itself does (caps' node#ver),
#                                           or with QUERY, a kept <query/>;
#                                           disco#items on it is item-not-found
#   $E disco has NODE -> 1|0                whether NODE answers disco#info
#   $E disco query ?-node NODE?             the <query/> disco#info answers for
#                                           NODE of the entity itself (no node
#                                           attribute for ""; caps hashes it)
#   $E disco serve ping                     XEP-0199: answer pings, from anyone
#   $E disco serve version ?-name N? ?-version V? ?-os O? ?-allow CMD?
#                                           XEP-0092; -version defaults to the
#                                           library's, the OS is told only when
#                                           -os names one
#   $E disco serve time ?-allow CMD?        XEP-0202: the device's offset and UTC
#   $E disco unserve ping|version|time
#       Each served answer advertises its feature on the entity itself. -allow
#       is {*}CMD FROM -> 1|0 (FROM the requester's JID as it came); a 0, a
#       throw or a non-boolean is service-unavailable, which XEP-0092 §2
#       allows an entity that does not want to say. Without -allow, everyone.
#
# The entity itself (node "") always lists disco#info and disco#items and
# the served features; while nobody registered an identity there it carries
# -default-identity ({category C type T name N}, "" for none: a component's
# wiring sets `component generic` named by its -name). Other nodes, aliases
# aside, and the entity callback's answers get neither.
#
# disco#info answers identities sorted by category, type, lang and name
# (lang written as xml:lang), features sorted and unique, then the forms.
# A node nobody registered is item-not-found; disco#items on the entity
# itself with nothing registered is an empty list. Which address is "the
# entity itself": for a client, whatever reaches it (the server routes only
# its own JIDs to it); for a component, its domain with no localpart and no
# resource, anything else going to the entity callback (item-not-found
# without one). FROM handed to a callback is the requester's prepared bare
# JID. A callback may refuse with the error rule (::tacky::xmpp::fail, or a
# component's `fail`): the router answers that error; any other throw is
# internal-server-error.
#
# Every change of a node's registrations publishes `<DiscoChanged> NODE` on
# the entity's bus (caps hashes the entity itself again), and the module
# publishes `<DiscoReady> DISCO` once made (DISCO the module's own command,
# since the entity's `disco` is installed only after), so a module made
# before it (a client installs caps before disco) can register then.
#
# A client answers today what caps advertised: its identity and features
# (caps registers them on node ""), its node#ver (caps' alias), pings, and
# its version and time to its own resources and roster contacts (caps' -allow).
# A component answers what its host and its modules registered.

if {[info commands ::tacky::rsm::parse] eq ""} {
    source [file join [file dirname [info script]] .. base rsm.tcl]
}

# A module's disco#info of $jid through its entity's `disco ask` (shared
# and kept for the session), or as a plain request on an entity built
# without the disco module (a test's): {*}$cmd STANZA either way.
namespace eval ::tacky::disco {}

# The release this tree is (SoftwareVersion).
namespace eval ::tacky { variable LibraryVersion 1.5-rc8 }
proc ::tacky::disco::ask {client jid cmd args} {
    if {![catch {$client has disco} has] && $has} {
        $client disco ask $jid -command $cmd {*}$args
        return
    }
    set nodeAttr {}
    if {[dict exists $args -node] && [dict get $args -node] ne ""} {
        set nodeAttr [list -node [dict get $args -node]]
    }
    $client iq request -type get -to $jid \
        -payload [j query -ns http://jabber.org/protocol/disco#info {*}$nodeAttr] \
        -command $cmd
}

tacky::type tacky_disco {
    variable client

    option -client -readonly yes
    # {category C type T name N} for the entity itself while it has no
    # identity registered, or "" for none.
    option -default-identity -default ""

    typevariable NS_ITEMS http://jabber.org/protocol/disco#items
    typevariable NS_INFO  http://jabber.org/protocol/disco#info
    typevariable NS_STANZAS urn:ietf:params:xml:ns:xmpp-stanzas

    # node -> {identities {..} features {..} forms {..} ?items {list L}|{cmd C}?}
    variable Nodes {}
    # node -> how it answers disco#info: "" as the entity itself does now,
    # else the <query/> kept for it
    variable Aliases {}
    # The entity callback, or "".
    variable Entity ""
    # ping|version|time -> the served answer's options
    variable Served {}

    typevariable ServedFeature -array {
        ping    urn:xmpp:ping
        version jabber:iq:version
        time    urn:xmpp:time
    }
    typevariable ServedNs -array {
        ping    urn:xmpp:ping
        version jabber:iq:version
        time    urn:xmpp:time
    }

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client iq handler get $NS_INFO [mymethod OnInfo]
        $client iq handler get $NS_ITEMS [mymethod OnItems]
        # The shared answers (ask) are this session's: a stream that ends
        # takes them with it.
        $client bus subscribe $self <Disconnect> [mymethod ForgetAnswers]
        $client bus subscribe $self <Interrupted> [mymethod ForgetAnswers]
        # The module itself rides along: the entity's `disco` is not
        # installed until this constructor returns.
        $client bus publish <DiscoReady> $self
    }

    destructor {
        foreach timer [list $CarriedTimer $OwedTimer] {
            if {$timer ne ""} { catch {tacky::clock after cancel $timer} }
        }
        catch {$client bus unsubscribe $self}
        catch {$client iq unhandler get $NS_INFO}
        catch {$client iq unhandler get $NS_ITEMS}
        foreach what [dict keys $Served] {
            catch {$client iq unhandler get $ServedNs($what)}
        }
    }

    # -- asking ------------------------------------------------------------

    method Describe {args} {
        array set opts {-command "" -onerror "" -node ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client disco Describe $opts(-command) $opts(-onerror)]
        set jid [dict get $args -jid]
        set done [mymethod OnInfoAnswer $opts(-command) $opts(-onerror) $jid $opts(-node)]
        # A service's answer is the one kept for the session (ask), up to
        # CARRY_MS: a host asks at each unlock. What refused is asked again,
        # and so is anybody else (a room, a contact's device), whose word
        # may have changed with nobody telling.
        if {$jid ne "" && [string first @ $jid] < 0 && [string first / $jid] < 0} {
            set key [list [AnswerKey $jid] $opts(-node)]
            # (One from before a lock that is still to be handed out is in
            # Carried, or on its entry.)
            set entry [dict getdef $Answers $key [dict getdef $Carried $key {}]]
            set stanza [dict getdef $entry stanza [dict getdef $entry carried ""]]
            set kept [expr {$stanza ne "" && [xsearch $stanza -get @type] eq "result"
                && [tacky::clock milliseconds] - [dict get $entry at] < $CARRY_MS}]
            if {$kept} {
                lappend Owed [list {*}$done $stanza]
                if {$OwedTimer eq ""} { set OwedTimer [tacky::clock after idle [mymethod handOwed]] }
            } else {
                $self ask $jid -node $opts(-node) -fresh [expr {$stanza ne ""}] -command $done
            }
            return
        }
        set nodeAttr {}
        if {$opts(-node) ne ""} { set nodeAttr [list -node $opts(-node)] }
        $client iq request -type get -to $jid \
            -payload [j query -ns $NS_INFO {*}$nodeAttr] -command $done
    }

    # Describe's kept answers, given once the event loop is idle, or as the
    # client goes (client.tcl shutdown, HandOver), as the iq layer answers
    # what is still out.
    variable Owed {}
    variable OwedTimer ""
    method handOwed {} {
        if {$OwedTimer ne ""} { tacky::clock after cancel $OwedTimer; set OwedTimer "" }
        set owed $Owed
        set Owed {}
        foreach cmd $owed {
            if {[catch $cmd err]} { $self Log error "disco info: a kept answer's handler failed: $err" }
        }
    }

    # The answer goes to the host, and on the bus as disco:<Info> -jid J
    # -node N -identities {...} for a module that learns from what the
    # host asked (caps: whether a contact is a bot).
    method OnInfoAnswer {command onerror jid node stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            $self Fail $onerror $stanza "The entity did not describe itself"
            return
        }
        set query [xsearch $stanza query -ns $NS_INFO -get node]
        set identities {}
        set features {}
        set forms {}
        if {$query ne ""} {
            xsearch $query identity -script i {
                lappend identities [dict create \
                    category [xsearch $i -get @category] \
                    type [xsearch $i -get @type] \
                    name [xsearch $i -get @name] \
                    lang [XmlLang $i]]
            }
            set features [lsort [xsearch $query feature -gather @var]]
            foreach x [xsearch $query x -ns jabber:x:data] {
                lappend forms [::tacky::forms::parse $x]
            }
        }
        $client bus publish disco:<Info> -jid $jid -node $node -identities $identities
        if {$command ne ""} {
            {*}$command [dict create identities $identities features $features forms $forms]
        }
    }

    # $E disco ask JID ?-node N? ?-fresh 1? -command CMD
    #   The disco#info a module needs of an entity (a server's features, a
    #   gateway's identity, our own account's PEP), asked once a session
    #   for every module that needs it: {*}CMD STANZA with the answer, a
    #   result or an error, exactly as an iq request's -command gets it.
    #   One request is on the wire per JID and node at a time, its answer
    #   handed to every module that asked meanwhile, and a result (or a
    #   refusal of type cancel, which the entity will repeat) kept until the
    #   stream ends, so the next module that asks is answered at once. A
    #   timeout or a wait error is handed on and not kept. -fresh 1 asks
    #   the entity again even when an answer is kept (a refresh the user
    #   asked for), sharing one already in flight. Up to 1.2.0-beta2 each module
    #   asked its own: a fresh bind of a phone with a Telegram gateway and
    #   a few rooms sent 44 disco#info, the gateway alone asked seven times
    #   and the conference service once per room (an Android log of
    #   2026-11-03). `Describe`, the host's question, takes a service's answer
    #   from here for up to CARRY_MS and asks everybody else every time.
    variable Answers {}
    # The answers this session's client had before a lock (sessionTake): the
    # key -> {stanza S at MS}, handed out as if asked now, once the event
    # loop is idle, so no module hears one inside the <Ready> it asks in.
    variable Carried {}
    variable CarriedTimer ""
    typevariable CARRY_MS 3600000

    # What servers, gateways and our own account said, for this session's
    # client after a lock (client.tcl SessionNotesLeave): no older than
    # CARRY_MS, since nothing tells of a gateway's new software. Not a
    # room's: its settings may change while the call tier is in no room.
    method sessionNotes {} {
        set own [AnswerKey [jid bare [$client cget -jid]]]
        set now [tacky::clock milliseconds]
        set out {}
        dict for {key entry} [dict merge [dict map {key e} $Carried { dict merge $e {state done} }] $Answers] {
            if {[dict get $entry state] ne "done" || $now - [dict get $entry at] >= $CARRY_MS} continue
            # What refused may be back.
            if {[xsearch [dict get $entry stanza] -get @type] ne "result"} continue
            if {[string first @ [lindex $key 0]] >= 0 && [lindex $key 0] ne $own} continue
            lappend out $key [dict create at [dict get $entry at] stanza [dict get $entry stanza] \
                caps [$client heldCaps [lindex $key 0]]]
        }
        return $out
    }
    method sessionTake {text} {
        set now [tacky::clock milliseconds]
        # One that has said other capabilities meanwhile is asked, as Forget
        # has it.
        set Carried [dict filter $text script {key e} {
            expr {$now - [dict get $e at] < $CARRY_MS && [$client heldCaps [lindex $key 0]] eq [dict get $e caps]}
        }]
    }

    method HandCarried {} {
        set CarriedTimer ""
        foreach key [dict keys $Answers] {
            # (An answer's handler may have asked this one afresh.)
            set entry [dict getdef $Answers $key {}]
            if {![dict exists $entry carried]} continue
            $self OnAsked $key [dict get $entry carried] [dict get $entry at]
        }
    }

    method ask {jid args} {
        array set opts {-node "" -fresh 0 -command ""}
        array set opts $args
        set key [list [AnswerKey $jid] $opts(-node)]
        set waiters {}
        if {[dict exists $Answers $key]} {
            set entry [dict get $Answers $key]
            if {[dict get $entry state] eq "asking" && $opts(-fresh) && [dict exists $entry carried]} {
                set waiters [dict get $entry waiters]
            } elseif {[dict get $entry state] eq "asking"} {
                dict lappend entry waiters $opts(-command)
                dict set Answers $key $entry
                return
            }
            if {!$opts(-fresh) && ![llength $waiters]} {
                if {$opts(-command) ne ""} { {*}$opts(-command) [dict get $entry stanza] }
                return
            }
        }
        if {[dict exists $Carried $key]} {
            set had [dict get $Carried $key]
            dict unset Carried $key
            if {!$opts(-fresh) && [tacky::clock milliseconds] - [dict get $had at] < $CARRY_MS} {
                dict set Answers $key [dict create state asking waiters [list $opts(-command)] \
                    carried [dict get $had stanza] at [dict get $had at]]
                if {$CarriedTimer eq ""} { set CarriedTimer [tacky::clock after idle [mymethod HandCarried]] }
                return
            }
        }
        dict set Answers $key [dict create state asking waiters [list {*}$waiters $opts(-command)]]
        set nodeAttr {}
        if {$opts(-node) ne ""} { set nodeAttr [list -node $opts(-node)] }
        $client iq request -type get -to $jid \
            -payload [j query -ns $NS_INFO {*}$nodeAttr] \
            -command [mymethod OnAsked $key]
    }

    method OnAsked {key stanza {at ""}} {
        if {![dict exists $Answers $key]} return
        set waiters [dict get $Answers $key waiters]
        set keep [expr {[xsearch $stanza -get @type] eq "result"
            || [xsearch $stanza error -get @type] eq "cancel"}]
        if {$keep} {
            dict set Answers $key [dict create state done stanza $stanza \
                at [expr {$at eq "" ? [tacky::clock milliseconds] : $at}]]
        } else {
            dict unset Answers $key
        }
        foreach cmd $waiters {
            if {$cmd eq ""} continue
            if {[catch {{*}$cmd $stanza} err]} {
                $self Log error "disco ask [lindex $key 0]: an answer's handler failed: $err"
            }
        }
    }

    # The stream ended: what the entities said is to be asked again on the
    # next one. Requests still out keep their waiters (the iq layer answers
    # them, from a resume or with its timeout).
    method ForgetAnswers {args} {
        set Carried {}
        dict for {key entry} $Answers {
            if {[dict get $entry state] eq "done"} { dict unset Answers $key }
        }
    }

    # $jid's capabilities changed (caps OnPresence: a new XEP-0115 ver from
    # the same full JID): what it answered is to be asked again, at every
    # node. A request out keeps its waiters. Since 1.2.14 (L-19 of the
    # tackygram 0.5 audit): a gateway that turns its own upload service on
    # or off says so in a new ver, and the file module's kept answer chose
    # copying through our server until the stream ended.
    method Forget {jid} {
        set bare [AnswerKey $jid]
        set Carried [dict filter $Carried script {key -} { expr {[lindex $key 0] ne $bare} }]
        dict for {key entry} $Answers {
            if {[lindex $key 0] eq $bare && [dict get $entry state] eq "done"} {
                dict unset Answers $key
            }
        }
    }

    proc AnswerKey {jid} {
        if {$jid ne "" && ![catch {jid compared $jid} c]} { return $c }
        return $jid
    }

    # A node's xml:lang: the wire spells it in the XML namespace, a node
    # built here as the plain name.
    proc XmlLang {node} {
        set attrs [dict get $node attrs]
        foreach key {{http://www.w3.org/XML/1998/namespace lang} xml:lang} {
            if {[dict exists $attrs $key]} { return [dict get $attrs $key] }
        }
        return ""
    }

    # Pages of a paged listing (XEP-0059) are followed to the end, at most
    # MAX_PAGES of them: an entity that answers with a <set/> whose <last/>
    # leaves items still to come is asked again after that <last/>.
    typevariable MAX_PAGES 50

    method items {args} {
        array set opts {-command "" -onerror "" -node ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client disco items $opts(-command) $opts(-onerror)]
        $self collect [dict get $args -jid] $opts(-node) $opts(-command) $opts(-onerror)
    }

    # The Tcl side of `disco items`, for a module that walks a listing too
    # (search's domain walk): every page, then {*}$command $items. With
    # announce 0 an empty listing is not reported as <Empty>: the walk is
    # the module's, not the host's. With
    # announce `whole` neither is it, and $command gets a second word: 1 for
    # a whole listing, 0 for one cut short or refused.
    method collect {jid node command onerror {announce 1}} {
        $self ItemsPage $jid $node $command $onerror {} {} 1 $announce
    }

    # $count: the <count/> an earlier page gave, so a later page that fails
    # still says how many there were.
    method ItemsPage {jid node command onerror have after page {announce 1} {count ""}} {
        set nodeAttr {}
        if {$node ne ""} { set nodeAttr [list -node $node] }
        $client iq request -type get -to $jid \
            -payload [j query -ns $NS_ITEMS {*}$nodeAttr {
                if {$after ne ""} { j #as-is [::tacky::rsm::request -after $after] }
            }] \
            -command [mymethod OnItemsAnswer $jid $node $command $onerror $have $after $page $announce $count]
    }

    # The conditions that mean an empty listing rather than a failure.
    typevariable EMPTY_CONDITIONS {item-not-found feature-not-implemented}

    method OnItemsAnswer {jid node command onerror have after page announce count stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set err [::tacky::xmpp::stanza_error $stanza]
            if {$page > 1} {
                # A later page failed: what came is kept, and said to be short.
                $self Truncated $jid $node $have $count [dict get $err condition] $command $announce
                return
            }
            if {[dict get $err condition] ni $EMPTY_CONDITIONS} {
                $self Fail $onerror $stanza "The entity lists nothing"
                return
            }
            $self Log debug "disco items $jid[expr {$node ne "" ? " node $node" : ""}]: [dict get $err condition], listing nothing"
            if {$announce eq "1"} {
                $client emit disco <Empty> -jid $jid -node $node -condition [dict get $err condition]
            }
            if {$command ne ""} { {*}$command {} {*}[expr {$announce eq "whole" ? 0 : {}}] }
            return
        }
        set query [xsearch $stanza query -ns $NS_ITEMS -get node]
        set got 0
        if {$query ne ""} {
            xsearch $query item -script it {
                set ij [xsearch $it -get @jid]
                if {$ij eq ""} continue
                incr got
                lappend have [dict create jid $ij \
                    name [xsearch $it -get @name] node [xsearch $it -get @node]]
            }
        }
        set rsm [expr {$query eq "" ? {} : [::tacky::rsm::parse $query]}]
        if {[dict getdef $rsm count ""] ne ""} { set count [dict get $rsm count] }
        # More to come: a <last/> that moves on, and a page that brought
        # something (a responder repeating itself would loop for ever).
        set more [::tacky::rsm::more $rsm [llength $have]]
        if {$more && $got > 0
                && [dict get $rsm last] ne $after} {
            if {$page >= $MAX_PAGES} {
                $self Truncated $jid $node $have $count too-many-pages $command $announce
                return
            }
            $self ItemsPage $jid $node $command $onerror $have [dict get $rsm last] \
                [expr {$page + 1}] $announce $count
            return
        }
        # Not whole when it stopped short: a page saying there is more that
        # leads nowhere, or an empty one before <count/> was reached.
        if {!$got && $count ne "" && [llength $have] < $count} { set more 1 }
        if {$command ne ""} { {*}$command $have {*}[expr {$announce eq "whole" ? !$more : {}}] }
    }

    # A listing that could not be read to its end: the items that came, and
    # disco <Truncated> so a browser does not take them for all of it.
    method Truncated {jid node have count reason command {announce 1}} {
        $self Log warn "disco items $jid: listing cut short after [llength $have] items ($reason)"
        $client emit disco <Truncated> -jid $jid -node $node \
            -received [llength $have] -count $count -reason $reason
        if {$command ne ""} { {*}$command $have {*}[expr {$announce eq "whole" ? 0 : {}}] }
    }

    method Fail {onerror stanza fallback} {
        set text $fallback
        if {$stanza ne ""} {
            set err [::tacky::xmpp::stanza_error $stanza]
            if {[dict get $err text] ne ""} {
                set text [dict get $err text]
            } elseif {[dict get $err condition] ne "unknown"} {
                set text "$fallback ([dict get $err condition])"
            }
        }
        if {$onerror ne ""} { {*}$onerror $text }
    }

    method Log {level text} { $client log $level $text }

    # -- answering: the table ----------------------------------------------

    proc Opts {usage allowed argv} {
        if {[llength $argv] % 2} { error "wrong # args: should be \"$usage\"" }
        set out {}
        foreach {k v} $argv {
            if {$k ni $allowed} { error "unknown option \"$k\": should be \"$usage\"" }
            dict set out $k $v
        }
        return $out
    }

    proc List {nd key} {
        if {[dict exists $nd $key]} { return [dict get $nd $key] }
        return {}
    }

    method NodeOf {node} {
        if {[dict exists $Nodes $node]} { return [dict get $Nodes $node] }
        return [dict create identities {} features {} forms {}]
    }

    # Store a node's dict; one left with no identity, feature, form or
    # listing drops out of the table, so it answers item-not-found again.
    method Store {node nd} {
        if {![llength [List $nd identities]] && ![llength [List $nd features]]
                && ![llength [List $nd forms]] && ![dict exists $nd items]} {
            dict unset Nodes $node
        } else {
            dict set Nodes $node $nd
        }
        $self Changed $node
    }

    method Changed {node} {
        $client bus publish <DiscoChanged> $node
    }

    method identity {category itype args} {
        set o [Opts "identity CATEGORY TYPE ?-name N? ?-lang L? ?-node NODE?" \
            {-name -lang -node} $args]
        if {$category eq "" || $itype eq ""} { error "identity: CATEGORY and TYPE are required" }
        set node [dict getdef $o -node ""]
        set nd [$self NodeOf $node]
        dict lappend nd identities [dict create category $category type $itype \
            name [dict getdef $o -name ""] lang [dict getdef $o -lang ""]]
        $self Store $node $nd
    }

    # VAR ?VAR ..? with -node NODE anywhere among them. (No method here
    # that is not the wire's takes a bare `args`: tools/api reads one as a
    # wire verb.)
    method feature {first args} {
        set args [linsert $args 0 $first]
        set node ""
        set vars {}
        for {set i 0} {$i < [llength $args]} {incr i} {
            set a [lindex $args $i]
            if {$a eq "-node"} {
                if {$i + 1 >= [llength $args]} { error "feature: -node requires a value" }
                set node [lindex $args [incr i]]
            } else {
                lappend vars $a
            }
        }
        if {![llength $vars]} { error "feature: at least one VAR is required" }
        set nd [$self NodeOf $node]
        set feats [List $nd features]
        set before [llength $feats]
        foreach v $vars {
            if {$v ni $feats} { lappend feats $v }
        }
        if {[llength $feats] == $before && [dict exists $Nodes $node]} return
        dict set nd features $feats
        $self Store $node $nd
    }

    method form {formdict args} {
        set o [Opts "form FORMDICT ?-node NODE?" {-node} $args]
        if {[catch {dict size $formdict}]} { error "form: FORMDICT must be a dict" }
        # Offered on every disco#info of the node: one offer cannot write is
        # the registrar's error here, not internal-server-error there.
        if {[catch {::tacky::forms::offer [dict merge $formdict {type result}]} e]} {
            error "form: FORMDICT cannot be offered: $e"
        }
        set node [dict getdef $o -node ""]
        set nd [$self NodeOf $node]
        dict lappend nd forms $formdict
        $self Store $node $nd
    }

    method listing {how value args} {
        set o [Opts "listing -list LIST|-command CMD ?-node NODE?" {-list -command -node} \
            [linsert $args 0 $how $value]]
        if {[dict exists $o -list] == [dict exists $o -command]} {
            error "listing: one of -list LIST or -command CMD is required"
        }
        set node [dict getdef $o -node ""]
        set nd [$self NodeOf $node]
        if {[dict exists $o -list]} {
            dict set nd items [list list [dict get $o -list]]
        } else {
            set cmd [dict get $o -command]
            if {[catch {llength $cmd} n] || !$n} { error "listing: -command needs a command prefix" }
            dict set nd items [list cmd $cmd]
        }
        $self Store $node $nd
    }

    method entity {cmd} { set Entity $cmd }

    method forget {{opt ""} {node ""}} {
        if {$opt ne "" && $opt ne "-node"} { error "wrong # args: should be \"forget ?-node NODE?\"" }
        if {![dict exists $Nodes $node]} return
        dict unset Nodes $node
        $self Changed $node
    }

    # Drops every identity of the node matching CATEGORY and TYPE.
    method {remove identity} {category itype args} {
        set node [dict getdef [Opts "remove identity CATEGORY TYPE ?-node NODE?" {-node} $args] -node ""]
        if {![dict exists $Nodes $node]} return
        set nd [$self NodeOf $node]
        dict set nd identities [lmap id [List $nd identities] {
            if {[dict get $id category] eq $category && [dict get $id type] eq $itype} continue
            set id
        }]
        $self Store $node $nd
    }

    method {remove feature} {var args} {
        set node [dict getdef [Opts "remove feature VAR ?-node NODE?" {-node} $args] -node ""]
        if {![dict exists $Nodes $node]} return
        set nd [$self NodeOf $node]
        dict set nd features [lsearch -all -inline -not -exact [List $nd features] $var]
        $self Store $node $nd
    }

    # Drops every form of the node whose hidden FORM_TYPE field's value is
    # $formType.
    method {remove form} {formType args} {
        set node [dict getdef [Opts "remove form FORM_TYPE ?-node NODE?" {-node} $args] -node ""]
        if {![dict exists $Nodes $node]} return
        set nd [$self NodeOf $node]
        dict set nd forms [lmap f [List $nd forms] {
            if {[FormTypeOf $f] eq $formType} continue
            set f
        }]
        $self Store $node $nd
    }

    # The value of a form dict's FORM_TYPE field, "" for none.
    proc FormTypeOf {formdict} {
        foreach field [dict getdef $formdict fields {}] {
            if {[dict getdef $field var ""] eq "FORM_TYPE"} {
                return [lindex [dict getdef $field value ""] 0]
            }
        }
        return ""
    }

    method {remove listing} {args} {
        set node [dict getdef [Opts "remove listing ?-node NODE?" {-node} $args] -node ""]
        if {![dict exists $Nodes $node]} return
        set nd [$self NodeOf $node]
        dict unset nd items
        $self Store $node $nd
    }

    method alias {node {query ""}} {
        if {$node eq ""} { error "alias: NODE is required" }
        dict set Aliases $node $query
    }

    method unalias {node} { dict unset Aliases $node }

    method has {node} {
        expr {$node eq "" || [dict exists $Aliases $node] || [dict exists $Nodes $node]}
    }

    method nodes {} { dict keys $Nodes }

    method query {{opt ""} {node ""}} {
        if {$opt ne "" && $opt ne "-node"} { error "wrong # args: should be \"query ?-node NODE?\"" }
        if {![$self has $node]} { error "query: no node \"$node\"" }
        set kept [dict getdef $Aliases $node ""]
        if {$kept ne ""} { return $kept }
        if {$node eq "" || [dict exists $Aliases $node]} {
            set nd [$self Root]
        } else {
            set nd [$self NodeOf $node]
        }
        return [BuildInfo $nd $node]
    }

    # What the entity itself (no node) answers beyond its registrations
    # (XEP-0030 3.1 and 8): the two disco features and the served ones
    # always, and -default-identity while nobody registered an identity.
    method Root {} {
        set nd [$self NodeOf ""]
        set feats [concat [List $nd features] [list $NS_INFO $NS_ITEMS]]
        foreach what [dict keys $Served] { lappend feats $ServedFeature($what) }
        dict set nd features $feats
        if {![llength [List $nd identities]] && $options(-default-identity) ne ""} {
            dict set nd identities [list [dict merge {category "" type "" name "" lang ""} \
                $options(-default-identity)]]
        }
        return $nd
    }

    # -- answering: the handlers -------------------------------------------

    # Whether a request addressed to TO is for the entity itself: a client's
    # everything (only its own JIDs reach it), a component's domain with no
    # localpart and no resource.
    method IsSelf {to} {
        if {[$client kind] eq "client"} { return 1 }
        if {$to eq "" || [catch {jid explode $to e}]} { return 0 }
        return [expr {$e(username) eq "" && $e(resource) eq ""}]
    }

    # The prepared bare JID of a requester, "" for none or not a JID.
    proc Bare {from} {
        if {$from eq "" || ![jid valid $from]} { return "" }
        if {[catch {jid compared [jid bare $from]} bare]} { return "" }
        return $bare
    }

    method Refuse {stanza condition} {
        $client iq respond -type error -for $stanza -payload [j error -type cancel {
            j $condition -ns $NS_STANZAS
        }]
    }

    method OnInfo {stanza} {
        set to [xsearch $stanza -get @to]
        set node [xsearch $stanza query -ns $NS_INFO -get @node]
        if {[$self IsSelf $to]} {
            if {![$self has $node]} {
                $self Refuse $stanza item-not-found
                return
            }
            $client iq respond -for $stanza -payload [$self query -node $node]
            return
        }
        if {$Entity eq ""} {
            $self Refuse $stanza item-not-found
            return
        }
        set result [{*}$Entity info $to $node [Bare [xsearch $stanza -get @from]]]
        if {[catch {dict size $result}]} {
            error "the entity callback's info answer is not a dict"
        }
        $client iq respond -for $stanza -payload [BuildInfo $result $node]
    }

    method OnItems {stanza} {
        set to [xsearch $stanza -get @to]
        set from [Bare [xsearch $stanza -get @from]]
        set node [xsearch $stanza query -ns $NS_ITEMS -get @node]
        if {[$self IsSelf $to]} {
            if {$node ne "" && ![dict exists $Nodes $node]} {
                $self Refuse $stanza item-not-found
                return
            }
            set nd [$self NodeOf $node]
            set items {}
            if {[dict exists $nd items]} {
                lassign [dict get $nd items] kind value
                set items [expr {$kind eq "cmd" ? [{*}$value $from $node] : $value}]
            }
            $client iq respond -for $stanza -payload [BuildItems $items $node]
            return
        }
        if {$Entity eq ""} {
            $self Refuse $stanza item-not-found
            return
        }
        set items [{*}$Entity items $to $node $from]
        $client iq respond -for $stanza -payload [BuildItems $items $node]
    }

    # Identities sorted by category, then type, then xml:lang, then name
    # (XEP-0115's own ordering, for a stable answer): a stable sort applied
    # from the least significant key to the most keeps ties in registration
    # order.
    proc SortIdentities {ids} {
        set tagged [lmap id $ids {
            list [dict get $id category] [dict get $id type] [dict get $id lang] [dict get $id name] $id
        }]
        foreach i {3 2 1 0} { set tagged [lsort -index $i $tagged] }
        return [lmap t $tagged { lindex $t 4 }]
    }

    # ND is a node's dict or an entity callback's answer: a key left out
    # reads as empty, and an identity without name or lang has none.
    proc BuildInfo {nd node} {
        upvar ::tacky_disco::NS_INFO NS_INFO
        set ids {}
        foreach id [List $nd identities] {
            lappend ids [dict merge {category "" type "" name "" lang ""} $id]
        }
        set identities [SortIdentities $ids]
        set features [lsort -unique [List $nd features]]
        set forms [List $nd forms]
        set nodeAttr {}
        if {$node ne ""} { set nodeAttr [list -node $node] }
        return [j query -ns $NS_INFO {*}$nodeAttr {
            foreach id $identities {
                set idArgs [list -category [dict get $id category] -type [dict get $id type]]
                if {[dict get $id name] ne ""} { lappend idArgs -name [dict get $id name] }
                if {[dict get $id lang] ne ""} { lappend idArgs -xml:lang [dict get $id lang] }
                j identity {*}$idArgs
            }
            foreach f $features { j feature -var $f }
            foreach form $forms {
                j #as-is [::tacky::forms::offer [dict merge $form [dict create type result]]]
            }
        }]
    }

    proc BuildItems {items node} {
        upvar ::tacky_disco::NS_ITEMS NS_ITEMS
        set nodeAttr {}
        if {$node ne ""} { set nodeAttr [list -node $node] }
        return [j query -ns $NS_ITEMS {*}$nodeAttr {
            foreach it $items {
                set it [dict merge {jid "" name "" node ""} $it]
                set args {}
                foreach k {jid name node} {
                    if {[dict get $it $k] ne ""} { lappend args -$k [dict get $it $k] }
                }
                j item {*}$args
            }
        }]
    }

    # -- answering: ping, version, time --------------------------------------

    method {serve ping} {} {
        $self Serve ping {} [mymethod OnPing]
    }

    method {serve version} {args} {
        set o [Opts "serve version ?-name N? ?-version V? ?-os O? ?-allow CMD?" \
            {-name -version -os -allow} $args]
        $self Serve version [dict merge {-name "" -version "" -os "" -allow ""} $o] \
            [mymethod OnVersion]
    }

    method {serve time} {args} {
        set o [Opts "serve time ?-allow CMD?" {-allow} $args]
        $self Serve time [dict merge {-allow ""} $o] [mymethod OnTime]
    }

    method Serve {what opts handler} {
        set had [dict exists $Served $what]
        dict set Served $what $opts
        $client iq handler get $ServedNs($what) $handler
        if {!$had} { $self Changed "" }
    }

    method unserve {what} {
        if {$what ni {ping version time}} {
            error "unserve: expected ping, version or time, got \"$what\""
        }
        if {![dict exists $Served $what]} return
        dict unset Served $what
        $client iq unhandler get $ServedNs($what)
        $self Changed ""
    }

    method served {} { dict keys $Served }

    # Whether a served answer's -allow lets FROM have it; a throw or an
    # answer that is no boolean denies, and is logged.
    method Allowed {what from} {
        set allow [dict get $Served $what -allow]
        if {$allow eq ""} { return 1 }
        if {[catch {{*}$allow $from} ok] || ![string is boolean -strict $ok]} {
            $self Log warn "disco: the $what -allow callback failed or answered no boolean: $ok"
            return 0
        }
        return [string is true -strict $ok]
    }

    # XEP-0199: a ping is answered with an empty result, from anyone (a
    # server checking the link, a room checking we are still in it, a
    # contact); it carries nothing to trust or keep. One of our own devices'
    # says there is news of it that the server may have held back
    # (messages/mds.tcl).
    method OnPing {stanza} {
        $client iq respond -for $stanza -payload ""
        $client bus publish disco:<Pinged> -from [xsearch $stanza -get @from]
    }

    # XEP-0092: the name and the version, and the OS only when one was
    # given (§3 leaves it out freely, and it says too much).
    method OnVersion {stanza} {
        if {![$self Allowed version [xsearch $stanza -get @from]]} {
            $self Refuse $stanza service-unavailable
            return
        }
        set o [dict get $Served version]
        set version [dict get $o -version]
        if {$version eq ""} { set version [SoftwareVersion] }
        set os [dict get $o -os]
        $client iq respond -for $stanza -payload [j query -ns jabber:iq:version {
            j name -body [dict get $o -name]
            j version -body $version
            if {$os ne ""} { j os -body $os }
        }]
    }

    # The library's version: ::tacky::version when a build or a host sets
    # one, else the release this tree is, LibraryVersion (the README's
    # "Version" line, which a release bumps together with it; test_caps
    # holds the two equal). Until 1.2.1 it fell back to the packages'
    # version, 0.1, which every build answered.
    proc SoftwareVersion {} {
        if {[info exists ::tacky::version] && $::tacky::version ne ""} {
            return $::tacky::version
        }
        return $::tacky::LibraryVersion
    }

    # XEP-0202. The clock and the zone an answer reads, as seams: Now "" is
    # the system clock (seconds), Zone "" the device's own zone; a test sets
    # either (Zone takes what `clock format -timezone` does: +0530,
    # :Europe/Paris).
    typevariable Now ""
    typevariable Zone ""

    # The device's offset from UTC at $secs as XEP-0082's TZD, always signed
    # hours and minutes (+00:00 for UTC itself, the form §3 shows).
    proc Tzo {secs} {
        upvar ::tacky_disco::Zone Zone
        # Not expr's ?: -- it would read +0530 as the number 530.
        set tz :localtime
        if {$Zone ne ""} { set tz $Zone }
        set z [clock format $secs -format %z -timezone $tz]
        return "[string range $z 0 2]:[string range $z 3 4]"
    }

    # {tzo utc} now: the offset, and UTC as RFC 3339 with no fractions.
    proc TimeNow {} {
        upvar ::tacky_disco::Now Now
        set secs [expr {$Now eq "" ? [tacky::clock seconds] : $Now}]
        return [list [Tzo $secs] \
            [clock format $secs -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]]
    }

    method OnTime {stanza} {
        if {![$self Allowed time [xsearch $stanza -get @from]]} {
            $self Refuse $stanza service-unavailable
            return
        }
        lassign [TimeNow] tzo utc
        $client iq respond -for $stanza -payload [j time -ns urn:xmpp:time {
            j tzo -body $tzo
            j utc -body $utc
        }]
    }
}
