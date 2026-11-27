package require sha1

# tacky_tags - the chat list's tags: folders, as a named set of
# display filters a host narrows its list of conversations by. The user
# (2026-10-05): "Tags is basically set of filters (where All chats is no
# filter at all; Unread is 'unread only'; etc), and we can also create and
# edit custom filters, i.e. to filter by account, by JID part, by roster
# groups, etc -- to be simple but extensible. Default set of filters should
# be non-editable. Remember that tag is just a set of display filters."
#
# One list for the installation, over every account at once (the chat list
# the hosts draw holds every account's rows): a tag is {id name filter
# builtin}. The three built-in tags are fixed and never editable:
#   all          All chats     {}              everything
#   unread       Unread        {unread 1}      chats with unread messages, or marked unread
#   groupchats   Group chats   {kind muc}      rooms
# The custom ones are the user's, in the order they were made, each with
# an id this module made (`t` and 8 hex digits) that stays through edits
# and across devices.
#
# A filter is a dict of criteria, every one present required to hold (AND),
# an empty dict matching everything. The keys this version knows:
#   accounts  a list of account bare JIDs: only their chats
#   groups    a list of roster groups: a contact in at least one of them
#   jid       a glob the chat's bare JID matches, case-insensitively
#   kind      chat (a contact or a room PM) | muc (a room)
#   bot       1: only chats whose row is a bot's (ChatEntry.bot); 0: only
#             chats whose row is not (since 1.2.0)
#   channel   1: only rooms that are broadcast channels (ChatEntry.channel);
#             0: only chats whose row is not one (since 1.2.0)
#   muted     1: only muted chats; 0: only chats that are not muted
#   unread    1: only chats with unread messages or marked unread
#             (chatlist.tcl marked_unread, since 1.2.14); 0: only chats
#             with neither
#   chats     a list of chat bare JIDs always shown (Telegram's "Included
#             chats"), whatever the selectors below say
#   exclude   a list of chat bare JIDs never shown (Telegram's "Excluded
#             chats"), whatever else holds
#   chat_accounts     a dict {chat: accounts} narrowing a chat of `chats`
#             to the accounts (bare JIDs) it was picked on: listed there it
#             is shown only on those accounts' rows; a chat it does not name
#             is shown on every account's (since 1.3.0)
#   exclude_accounts  the same for `exclude`: an excluded chat it names is
#             left out only on those accounts (since 1.3.0)
# The criteria come in three kinds (Matches): `exclude`, `accounts`,
# `muted` and `unread` hold for every chat, a listed one too (Telegram's
# "exclude muted" and "exclude read" leave out an included chat as well);
# a chat in `chats` is then shown (on the accounts `chat_accounts` gives
# it, if any); any other is shown when the selectors
# (`groups`, `jid`, `kind`, `bot`, `channel`) all hold, and -- with no selector -- only when
# the tag lists no chats (a tag of three chosen chats is those three, not
# every chat). Without `chats` and `exclude` this is the plain AND of
# v1.0.0-beta2.
# `set` refuses any other key, so a host cannot store a criterion nothing
# applies; a key another device's newer client wrote is kept as it came and
# ignored by `match` here, so it survives this device's edits. The rule is
# Matches below; a host that holds the chat rows applies the same one to
# them itself (the client's own matcher), and `match` answers it over
# every signed-in account's `chatlist get` as the reference. A host's
# mirror follows it key for key: a key added here is added there in the
# same release.
#
# With `bot` and `channel` a host's tag editor offers four kinds of chat
# (anotherim-js #84): People {kind chat bot 0}, Bots {kind chat bot 1},
# Groups {kind muc channel 0} and Channels {kind muc channel 1}.
#
# The active tag is this device's alone (the installation setting
# tags_active, `all` until chosen): which tab is in front is not something
# another device wants to follow.
#
# Persistence: the custom list is the installation setting tags_custom, as
# the XML the PEP item carries once opened, and tags_ts its stamp
# (microseconds, the last change's, here or on the device that made it):
#   <tags xmlns='https://ns.another.im/tags/0'>
#     <tag id='tdeadbeef' name='Work'>
#       <kind>chat</kind><bot>0</bot><jid>*@example.com</jid><unread>1</unread>
#       <muted>0</muted><group>Colleagues</group>...<account>me@example.com</account>...
#     </tag>...
#   </tags>
# one element per criterion, `groups` and `accounts` as one <group/> or
# <account/> per value, `chats` and `exclude` as one <chat/> or <exclude/>
# per chat, or per chat and account when `chat_accounts` or
# `exclude_accounts` names the chat: <chat acc='me@example.com'>bob@x</chat>
# (since 1.3.0; an older version ignores the attribute and so shows the
# chat on every account, and drops it when it saves the tag again).
#
# Two devices' lists are merged, never one taken whole over the other
# (since 1.3.0-rc3): a device that changed its list while away (or before
# its read of the node came back) used to publish it over the workspaces
# another device made meanwhile, and they were lost on every device. Each
# tag carries the stamp of its last change (<tag ts='...'/>), and a tag
# removed leaves its id and the stamp of the removal (<removed id='...'
# ts='...'/>, kept 180 days) beside the tags. A list from another device,
# newer or older, is merged with ours (Merge): a tag either side has is
# kept, at the version with the newer stamp, unless a removal stamped no
# older than it names it; the order is the newer list's, a tag only the
# older one has after the tag it follows there. A merge the node's list
# lacks goes up again, stamped past it. A tag of a version before
# 1.3.0-rc3, written without a stamp, counts as changed at its list's
# stamp; such a version still takes a newer list whole, so a tag it
# removed comes back from a device that merges, and nothing is lost.
#
# Sync is a synced list of pte_seal.tcl's on every account, declared by
# chatlist.tcl: each account's private PEP node https://ns.another.im/tags/0 holds the
# whole list in one item, sealed to the account's own devices and signed by
# the publishing one, so the server reads nothing and can plant nothing (read
# only when signed by this device or one of ours the user verified: pte_seal
# -signer verified); the lists register here (attach) and are told to publish when the list
# changes. A list read from any account's node is merged
# here (applyRemote) and passed on to the other accounts' nodes.
#
# Verbs (process-wide, no -acc):
#   tacky tags list                          -> list of Tag
#   tacky tags active                        -> id
#   tacky tags select -id I                  -> ""
#   tacky tags set ?-id I? -name N -filter F -> the Tag
#   tacky tags remove -id I ?-gone B?        -> ""
#   tacky tags order -ids L                  -> list of Tag
#   tacky tags match -id I ?-acc A?          -> list of {acc A jid J}
# Event:
#   tags <Changed> -tags {...} -active I     the list or the active tag moved
#
# Workspaces (since 1.3.0-rc1): a host draws each custom tag as a
# workspace -- a view with its own symbol, colour, notification setting and
# rules -- and the tag is the record, extended by these keys:
#   symbol        one glyph the host draws the workspace by
#   color         a palette name: blue green teal purple pink red orange grey
#   notify        all | mentions | none: the workspace's own notifications
#   theme, accent, shape, wallpaper (since 1.3.0): its appearance, applied
#                 by the host while it is in front -- theme auto | light |
#                 dark, accent #rrggbb, shape round | rounded | square (the
#                 avatars'), wallpaper pattern | plain | none | `image URL`
#                 (an aesgcm:// picture on the personal storage)
#   auto          `default` for Default; `account <acc>` or
#                 `room <acc> <room>` on a record a version before
#                 1.3.0-rc7 made by itself (`migrate` turns those into
#                 ordinary workspaces or takes them away); kept through `set`
#   skip_accounts a list of accounts whose chats it never shows
#   types         a list of kinds of chat it shows (any of them): people,
#                 bots, groups, channels, rooms (a MUX room's channels),
#                 secret (OTR and MTProto secret chats); ChatType
#   skip_types    kinds of chat it never shows
#   domains       a list of domains, `*.example.org` for its subdomains too:
#                 only chats of one of them
#   skip_domains  domains whose chats it never shows
# The rule's order (Matches): an account left out or not taken, then a chat
# left out by hand, then one added by hand, then the kinds and domains,
# then the older selectors. `types` and `domains` are selectors (a tag of
# chats added by hand and a kind shows both), the skip_ keys are not.
# The lists go on the wire as one element each with the values between
# spaces (<types>people bots</types>), the shape a version before
# 1.3.0-rc1 keeps for a key it does not know and writes back as it came,
# so an older device that saves the list keeps them (and matches without
# them: such a workspace looks wider there).
# Workspaces are the user's alone (since 1.3.0-rc7; the user,
# 2026-11-27: "a workspace exists only because the user made it"): this
# version makes none by itself. Versions 1.3.0-rc1..rc6 made one per MUX
# room joined and one per account (`ensure`, the record's `auto` key);
# `migrate` takes those the user never changed away and turns the others
# into ordinary workspaces (the host judges which; tags-0.md §3e). Either
# way the key is remembered as deleted (`Gone`, synced as
# <gone ts='T'>K</gone> beside the tags), so an older device, whose
# `ensure` refuses a gone key and whose merge drops a tag that still
# carries one, does not make it again. An older record's id is `t` and the
# first 8 hex digits of the SHA-1 of its key.
#
# The Workspaces switch (since 1.3.0-rc7): `enabled`, synced beside the
# tags as <switch on='1' ts='T'/>, the newest choice winning. Off, a host
# shows one list, every chat, and no workspace UI; the workspaces stay in
# the list and come back when it is turned on. Until a device sets it, it
# reads on while the list has a workspace the user made (not Default, not
# an older version's own, kept by `migrate` or not) with a colour or a
# symbol, which a 1.3 host's editor gives and an older version's tag
# (0.8's) lacks; off otherwise; the user's removal of the last
# such workspace while it reads on sets it on, so the rail stays. A
# version before 1.3.0-rc7 drops the element when it saves the list; the
# devices of this version keep it through the merge.
#
# Empty workspaces go (since 1.3.0-rc7; the user, 2026-11-27: "when you
# leave a MUX, clean up the workspaces where it was the only thing; and
# cleaning up empty workspaces in general is a good idea"): a chat that
# stops being one of the list's (a row gone, a chat closed, a room left:
# chatlist.tcl Live) sweeps the list soon after, and a host sweeps it at
# its start (`workspaces sweep`). A workspace showing no chat is removed,
# not as deleted (an auto key may come back), unless it is Default, has
# rules that may take a chat yet, or was changed in the last 24 hours and
# never had a chat this device knows of (Sweep). The removal is synced like any other; only the
# device that made it tells workspaces <Swept>.
#
# A workspace's description (since 1.3.0-rc7):`description`, one line the
# host draws under its name, blanks folded, at most 200 characters.
#
# A workspace's pins (since 1.3.0-rc1): `pins`, the chats pinned in that
# workspace, first pinned first, each {acc A jid J} (the account, and the
# chat JID as the chat list keys it: bare, room@service?join, room/nick),
# changed by the workspaces' `pin`, `unpin` and `move`, never by `set`
# (which keeps the tag's own). A workspace without the key has never had
# pins of its own: it shows the pins of the account lists (chatlist.tcl's
# `pinned`, the chatpins node an older device still reads and writes) of the
# chats it shows, and its first change takes those as its own list (in
# place order, an equal place in the order of the accounts) before it
# changes it: every pin of before becomes a pin of every workspace that
# shows its chat, in the same order. The account lists are not written
# from here, so a pin made in one workspace stays out of the others; an
# older device keeps showing and editing the account lists it had. On the
# wire `pins` is one element, the pins between spaces, each `ACC/CHAT` (the
# first / ends the account; %, space and the other blanks of a nick
# percent-encoded): <pins>me@x.example/bob@y.example me@x.example/r@m.example?join</pins>;
# an empty <pins/> is a workspace whose pins were all taken off (a version
# before 1.3.0-rc1 that saves the list drops it, and the workspace shows
# the account lists' pins again). There is no limit on how many.
#
# The Default workspace (since 1.3.0-rc5): a host of workspaces always
# has one at least. The first `workspaces` verb on an installation (the
# installation setting workspaces_default, 1 since) makes Default -- every
# chat of every account, `auto default`, the id `t` and the first 8 hex
# digits of the SHA-1 of `default` on every device -- first among the
# workspaces the user had, and puts it in front where the built-in `all`
# was (a 0.9 beta's Everything). Its own stamp is 1, older than any
# change: a rename or a removal made on any device wins over a Default
# another one makes. From then on (EnsureDefault) the last workspace cannot
# be removed by the user, and a list left empty otherwise (a sweep, a
# migrate, a list from another device) gets Default back. A removed
# Default is not remembered as gone (Gone): its removal stamp keeps it
# away. A version before 1.3.0-rc5 drops the `auto` it does not know and
# shows Default as a workspace of its own like any other. It is named
# Chats; one read under its first name, Default, never changed (its
# stamp 1), is Chats too (Parse).
#
# A workspace's category rules (since 1.3.0-rc4): `room_categories`, a
# list of {acc A room R categories {C ..}}, a MUX room on an account and
# headings of its channel list (the space node's channel `category`). A
# channel row of that room (ChatEntry mux_room) whose heading
# (mux_category) is one of them is shown as a chat of `chats` is: after
# the keys that hold for every chat, whatever the selectors say, and a
# workspace of rules and no selector shows those channels alone. A
# channel moved to another heading leaves the workspace when its row
# learns it (mux.tcl keeps the heading from the room's list, its
# notifications and the channel's disco#info). On the wire one element,
# each rule's headings one word each, `ACC/ROOM/HEADING` between spaces
# (the heading's %, spaces and other blanks percent-encoded):
# <room_categories>me@x.example/desk@mux.example/New me@x.example/desk@mux.example/In%20progress</room_categories>.
# A version before it keeps the element as an unknown criterion's text,
# writes it back and matches without it (a workspace of rules alone shows
# every chat there).

tacky::type tacky_tags {
    option -owner -readonly yes

    typevariable NS https://ns.another.im/tags/0
    typevariable CUSTOM_KEY tags_custom
    typevariable TS_KEY tags_ts
    typevariable ACTIVE_KEY tags_active
    # 1 once a host of workspaces ran here: Default made, and kept (since 1.3.0-rc5).
    typevariable DEFAULT_KEY workspaces_default
    # Default's name; a host may draw it in the user's language until the
    # user renames it (tags-0.md §3c).
    typevariable DEFAULT_NAME Chats
    # id name filter, in the order the hosts draw them.
    typevariable BUILTIN {
        all        {All chats}   {}
        unread     {Unread}      {unread 1}
        groupchats {Group chats} {kind muc}
    }
    typevariable FILTER_KEYS {accent accounts auto bot channel chat_accounts chats color description domains exclude exclude_accounts groups jid kind muted notify pins room_categories shape skip_accounts skip_domains skip_types symbol theme types unread wallpaper}
    # The workspace keys whose lists travel as one element, values between
    # spaces (since 1.3.0-rc1).
    typevariable WORD_KEYS {domains skip_accounts skip_domains skip_types types}
    typevariable TYPES {people bots groups channels rooms secret}
    typevariable COLORS {blue green teal purple pink red orange grey}
    typevariable NOTIFY {all mentions none}
    # A workspace's appearance (since 1.3.0): its light or dark, its avatars'
    # shape (absent: people round, rooms a rounded square, the host's).
    typevariable THEMES {auto light dark}
    typevariable SHAPES {round rounded square}
    # The per-chat account lists and the chat list each narrows.
    typevariable PICK_ACCOUNT_KEYS {chat_accounts chats exclude_accounts exclude}
    # The list criteria and the element each value is written as.
    typevariable LIST_KEYS {accounts account chats chat exclude exclude groups group}
    # The criteria that pick chats; with none of them a tag that lists
    # chats shows those alone.
    typevariable SELECTOR_KEYS {groups jid kind bot channel types domains}

    variable backend
    # The custom tags, each {id I name N filter F}, as made.
    variable Custom {}
    # The list's stamp, microseconds; 0 for a list never written.
    variable Ts 0
    # The auto keys of the workspaces the user deleted (since 1.3.0-rc1).
    variable Gone {}
    # auto key -> the stamp of its deletion (since 1.3.0-rc7; none for one
    # an older version wrote).
    variable GoneTs {}
    # The Workspaces switch (`enabled`, since 1.3.0-rc7): 0 or 1, and the
    # stamp of that choice, synced beside the tags; 0 for never set (the
    # switch then reads as Derived says).
    variable Switch 0
    variable SwitchTs 0
    # id -> the stamp of the tag's last change, for every custom tag; and
    # id -> the stamp of its removal, for the tags removed (since 1.3.0-rc3).
    variable Stamps {}
    variable Removed {}
    # id -> tag: the list as it was stamped last, against which Changed
    # tells the tags it changed.
    variable Last {}
    # The synced tags list of every live account (attach/detach; chatlist.tcl).
    variable Agents {}
    # 1 while the installation keeps a workspace at least (DEFAULT_KEY).
    variable Floor 0
    # Empty workspaces (Sweep, since 1.3.0-rc7): "acc chat" -> 1 for the
    # chats seen go this session, the accounts removed here this session,
    # and the sweep waiting for a burst of them to end.
    variable Went {}
    # id -> 1 for the workspaces a sweep found showing a chat this session.
    variable Had {}
    variable AccsGone {}
    variable SweepTimer ""
    # A workspace changed this recently that names no chat is kept empty.
    typevariable YOUNG_US 86400000000
    typevariable SWEEP_MS 1500

    constructor args {
        $self configurelist $args
        set backend $options(-owner)
        $self Load
    }

    destructor {
        if {$SweepTimer ne ""} { tacky::clock after cancel $SweepTimer }
    }

    # -- the list -------------------------------------------------------

    tackymethod list {args} {
        return [$self All]
    }

    # Every tag with its builtin flag, built-ins first.
    method All {} {
        set out {}
        foreach {id name filter} $BUILTIN {
            lappend out [dict create id $id name $name filter $filter builtin 1]
        }
        foreach t $Custom {
            lappend out [dict merge $t {builtin 0}]
        }
        return $out
    }

    # The tag $id, or "" for none.
    method Find {id} {
        foreach t [$self All] {
            if {[dict get $t id] eq $id} { return $t }
        }
        return ""
    }

    proc IsBuiltin {id} {
        foreach {one name filter} $BUILTIN {
            if {$one eq $id} { return 1 }
        }
        return 0
    }

    # -- the active tag -------------------------------------------------

    tackymethod active {args} {
        return [$self ActiveId]
    }

    # The chosen id while it names a tag, otherwise (a custom tag removed
    # on another device, say) the fallback.
    method ActiveId {} {
        set id [$self Setting $ACTIVE_KEY]
        if {$id eq "" || [$self Find $id] eq ""} { return [$self Fallback] }
        return $id
    }

    # What stands in front when the chosen tag is gone: `all`, or with
    # workspaces kept (Floor) the first of them.
    method Fallback {} {
        if {$Floor && [llength $Custom]} { return [dict get [lindex $Custom 0] id] }
        return all
    }

    tackymethod select {args} {
        set id [IdArg select $args]
        if {[$self Find $id] eq ""} { error "no such tag: $id" }
        # Against the id kept, not ActiveId's fallback: choosing all while
        # the kept id names a tag removed elsewhere must replace it, or that
        # tag would come back in front when another device restores it.
        set kept [$self Setting $ACTIVE_KEY]
        if {$id eq $kept || ($kept eq "" && $id eq "all")} { return "" }
        $backend setting set -key $ACTIVE_KEY -value $id
        $self Emit
        return ""
    }

    # -- editing --------------------------------------------------------

    tackymethod set {args} {
        array set opts {-id "" -name "" -filter {}}
        array set opts $args
        set name [string trim $opts(-name)]
        if {$name eq ""} { error "tags set needs -name" }
        set id $opts(-id)
        set given $opts(-filter)
        if {[catch {dict size $given}]} { error "tags set: -filter is not a dict" }
        # The criteria another device's newer client wrote into the tag
        # being changed: this version can neither apply nor edit them, so
        # they stay as they came whether the host sends them back (the
        # filter as `list` gave it) or leaves them out.
        set foreign {}
        if {$id ne "" && [set at [$self CustomIndex $id]] >= 0} {
            dict for {key value} [dict get [lindex $Custom $at] filter] {
                if {$key ni $FILTER_KEYS} {
                    dict set foreign $key $value
                    dict unset given $key
                }
            }
        }
        # `auto` is what made the tag (Default, an older version's) and
        # `pins` the pin verbs': what a host sends is ignored, the tag's own
        # kept.
        dict unset given auto
        dict unset given pins
        set filter [dict merge [$self Normalize $given 1] $foreign]
        if {$id ne "" && [set at [$self CustomIndex $id]] >= 0} {
            foreach key {auto pins} {
                if {[dict exists [lindex $Custom $at] filter $key]} {
                    dict set filter $key [dict get [lindex $Custom $at] filter $key]
                }
            }
        }
        if {$id eq ""} {
            set id [$self NewId]
            lappend Custom [dict create id $id name $name filter $filter]
        } else {
            if {[IsBuiltin $id]} { error "a built-in tag cannot be changed: $id" }
            set at [$self CustomIndex $id]
            if {$at < 0} { error "no such tag: $id" }
            set Custom [lreplace $Custom $at $at \
                [dict create id $id name $name filter $filter]]
        }
        $self Changed
        return [$self Find $id]
    }

    tackymethod remove {args} {
        array set opts {-gone 1}
        array set opts $args
        set id [IdArg remove $args]
        if {[IsBuiltin $id]} { error "a built-in tag cannot be removed: $id" }
        set at [$self CustomIndex $id]
        if {$at < 0} { error "no such tag: $id" }
        set gone [AsBool $opts(-gone)]
        # The last workspace stays (since 1.3.0-rc5): the user removes it
        # only while another one is there; one its cause went from (a room
        # left: -gone 0) goes, and Default comes back in its place.
        if {$Floor && $gone && [llength $Custom] == 1} {
            error "the last workspace cannot be removed: $id"
        }
        # An older version's auto workspace removed is gone, -gone 0 too
        # (since 1.3.0-rc7): this version makes none again, and an older
        # device must not either. Default is kept away by its removal's
        # stamp alone.
        set f [dict get [lindex $Custom $at] filter]
        if {[dict exists $f auto] && [dict get $f auto] ne "default"} {
            $self MarkGone [dict get $f auto]
        }
        set before [$self Enabled]
        set Custom [lreplace $Custom $at $at]
        $self KeepSwitch $before
        set active [$self Setting $ACTIVE_KEY]
        if {$active eq $id} { $backend setting set -key $ACTIVE_KEY -value [$self Fallback] }
        $self Changed
        $self EnsureDefault 0
        return ""
    }

    # Default (the module header), made when there is none and $migrate
    # (the first `workspaces` verb here) or the list is empty while the
    # installation keeps one (Floor). Made by the first verb its own stamp
    # is 1, so what any device did to it wins; made again for a list left
    # empty it is a change like any other, newer than the removals that
    # emptied it. A list stamped before goes up with it; a list never
    # written (a new installation) stays unwritten, so a device's first
    # read takes the node's list as newer and merges Default into it. 1
    # when made.
    method EnsureDefault {migrate} {
        if {!$Floor} { return 0 }
        if {!$migrate && [llength $Custom]} { return 0 }
        foreach t $Custom {
            if {[dict exists $t filter auto] && [dict get $t filter auto] eq "default"} { return 0 }
        }
        set id [DefaultId]
        if {[$self CustomIndex $id] >= 0} { return 0 }
        set Custom [linsert $Custom 0 [dict create id $id name $DEFAULT_NAME filter {auto default}]]
        dict unset Removed $id
        set at [lsearch -exact $Gone default]
        if {$at >= 0} { set Gone [lreplace $Gone $at $at] }
        set active [$self Setting $ACTIVE_KEY]
        if {$active in {"" all} || [$self Find $active] eq ""} {
            $backend setting set -key $ACTIVE_KEY -value $id
        }
        if {$Ts > 0} {
            set now [tacky::clock microseconds]
            set Ts [expr {$now > $Ts ? $now : $Ts + 1}]
            $self StampChanges $Ts
        } else {
            set Last [ById $Custom]
        }
        if {$migrate || $Ts == 0} { dict set Stamps $id 1 }
        $self Save
        $self Emit
        if {$Ts > 0} { $self Publish "" }
        return 1
    }

    # Default's id, the same on every device.
    proc DefaultId {} {
        return t[string range [::sha1::sha1 -hex default] 0 7]
    }

    # The id an older version gave its own workspace of auto key $key.
    proc AutoId {key} {
        return t[string range [::sha1::sha1 -hex $key] 0 7]
    }

    # A host of workspaces is here (every `workspaces` verb, before it
    # runs): the first time on this installation Default is made and kept
    # from then on (the module header).
    method WorkspacesHost {} {
        if {$Floor} { return }
        # A store not open yet keeps nothing: the next verb tries again.
        if {[catch {$backend setting set -key $DEFAULT_KEY -value 1}]} { return }
        set Floor 1
        $self EnsureDefault 1
    }

    # $auto deleted for good now: gone, stamped.
    method MarkGone {auto} {
        if {$auto ni $Gone} { lappend Gone $auto }
        dict set GoneTs $auto [tacky::clock microseconds]
    }

    # -- the Workspaces switch (since 1.3.0-rc7) ------------------------

    # Whether the list has a workspace the user made as a workspace: not
    # Default, not one an older version made by itself (`auto`, or `migrate`
    # made it ordinary: its id is a gone key's), and with a colour or a
    # symbol (since 1.3.0-rc7; the user, 2026-11-28: a 0.8 upgrade starts
    # off). A workspace editor gives every workspace a colour; a tag of a
    # version before 1.3.0-rc1 (0.8's tags) can carry neither, and
    # nothing gives it one but the user's own edit.
    method UserMade {} {
        set older [lmap k $Gone { AutoId $k }]
        foreach t $Custom {
            set f [dict get $t filter]
            if {[dict exists $f auto] || [dict get $t id] in $older} continue
            foreach key {color symbol} {
                if {[dict exists $f $key] && [dict get $f $key] ne ""} { return 1 }
            }
        }
        return 0
    }

    # The switch as it reads: as set on any device, else on while the user
    # has a workspace of their own.
    method Enabled {} {
        if {$SwitchTs > 0} { return $Switch }
        return [$self UserMade]
    }

    # A removal while the switch was never set: the switch read on before
    # ($before) and would read off now, so it is set on -- the user's last
    # workspace going does not hide the rail. Stamped with the change.
    method KeepSwitch {before} {
        if {$SwitchTs > 0 || !$before || [$self UserMade]} return
        set Switch 1
        set SwitchTs [tacky::clock microseconds]
    }

    # The Workspaces switch (the module header): with -on, set for every
    # device (newest choice wins); answers 0 or 1. Told as <Changed>.
    method Switched {args} {
        foreach opt [dict keys $args] {
            if {$opt ne "-on"} { error "workspaces enabled: unknown option $opt" }
        }
        if {![dict exists $args -on]} { return [$self Enabled] }
        set on [dict get $args -on]
        if {![string is boolean -strict $on]} {
            error "workspaces enabled: -on must be a boolean, got \"$on\""
        }
        set on [expr {$on ? 1 : 0}]
        if {$SwitchTs > 0 && $Switch == $on} { return $on }
        set now [tacky::clock microseconds]
        set Switch $on
        set SwitchTs [expr {$now > $SwitchTs ? $now : $SwitchTs + 1}]
        $self Changed
        return $on
    }

    # -- what older versions made by themselves (since 1.3.0-rc7) -------

    # The workspaces an older version made by itself (`auto` room or
    # account), the host's judgement of each passed: -remove those the
    # user never changed, -keep the others. One to remove that carries
    # anything the user gives a workspace (a key beyond its account, its
    # room's chats and its name) is kept instead. A kept one becomes an
    # ordinary workspace: its `auto` dropped, its account and (a room's)
    # the room's own chat written out, so it shows what it showed. Both
    # remember the key as gone (the module header). Ids that are no such
    # workspace are passed over; one named in neither stays as it is (a
    # host that cannot judge it now, an account not on this device).
    # Answers {removed {ids} kept {ids}}.
    method Migrate {args} {
        foreach opt [dict keys $args] {
            if {$opt ni {-remove -keep}} { error "workspaces migrate: unknown option $opt" }
        }
        set remove [expr {[dict exists $args -remove] ? [dict get $args -remove] : {}}]
        set keep [expr {[dict exists $args -keep] ? [dict get $args -keep] : {}}]
        set removed {}
        set kept {}
        set out {}
        foreach t $Custom {
            set id [dict get $t id]
            set f [dict get $t filter]
            set auto [expr {[dict exists $f auto] ? [NormAuto [dict get $f auto]] : ""}]
            if {[lindex $auto 0] ni {room account} || ($id ni $remove && $id ni $keep)} {
                lappend out $t
                continue
            }
            $self MarkGone $auto
            if {$id in $remove && ![UserTouched $f $auto]} {
                lappend removed $id
                continue
            }
            lappend kept $id
            dict set t filter [Ordinary $f $auto]
            lappend out $t
        }
        if {![llength $removed] && ![llength $kept]} {
            return [dict create removed {} kept {}]
        }
        set Custom $out
        if {[$self Setting $ACTIVE_KEY] in $removed} {
            set d [DefaultId]
            set to [expr {[$self CustomIndex $d] >= 0 ? $d : [$self Fallback]}]
            $backend setting set -key $ACTIVE_KEY -value $to
        }
        $self Changed
        $self EnsureDefault 0
        return [dict create removed $removed kept $kept]
    }

    # Whether an older version's workspace of auto key $auto carries
    # anything the user gave it: a key beyond `auto`, its one account and
    # (a room's) chats.
    proc UserTouched {f auto} {
        set acc [lindex $auto 1]
        dict for {key value} $f {
            if {$value eq ""} continue
            switch -- $key {
                auto {}
                accounts { if {$value ne [list $acc]} { return 1 } }
                chats { if {[lindex $auto 0] ne "room"} { return 1 } }
                default { return 1 }
            }
        }
        return 0
    }

    # $f of auto key $auto as an ordinary workspace's: no `auto`, its
    # account named, a room's own chat among its chats (first).
    proc Ordinary {f auto} {
        dict unset f auto
        lassign $auto kind acc room
        if {![dict exists $f accounts] || ![llength [dict get $f accounts]]} {
            dict set f accounts [list $acc]
        }
        if {$kind eq "room"} {
            set chats [expr {[dict exists $f chats] ? [dict get $f chats] : {}}]
            if {$room ni $chats} { dict set f chats [linsert $chats 0 $room] }
        }
        return [dict create {*}[lsort -stride 2 $f]]
    }

    # -- empty workspaces (since 1.3.0-rc7) ------------------------------

    # A chat of account $acc stopped being one of the list's (chatlist.tcl
    # Lived: its row gone, closed, its room left): remembered for this
    # session (a row gone leaves no trace to tell it by) and a sweep soon,
    # one for a burst (a MUX room's every channel left at once).
    method chatGone {acc chat} {
        set a [NormJid $acc]
        set c [NormChat $chat]
        if {$a eq "" || $c eq ""} return
        dict set Went "$a $c" 1
        $self SweepSoon
    }

    # Account $acc was removed from this device: a workspace of its chats
    # alone (`accounts` naming it, or only accounts no longer here) goes
    # at the sweep.
    method accountGone {acc} {
        set a [NormJid $acc]
        if {$a eq ""} return
        if {$a ni $AccsGone} { lappend AccsGone $a }
        $self SweepSoon
    }

    method SweepSoon {} {
        if {!$Floor} return
        if {$SweepTimer ne ""} { tacky::clock after cancel $SweepTimer }
        set SweepTimer [tacky::clock after $SWEEP_MS [mymethod SweepTimed]]
    }

    method SweepTimed {} {
        set SweepTimer ""
        if {[catch {$self Sweep} err]} {
            jlog warn "workspaces: the sweep of empty workspaces failed: $err"
        }
    }

    # Remove every workspace that shows no chat (tags-0.md §3f); an older
    # version's own one (an auto key) as deleted, so an older device does
    # not make it again. Kept:
    # Default; one that shows a chat of the list, or may on an account
    # this device cannot read now; one of rules that may take a future
    # chat while their subject is there (a selector, a roster group,
    # a room's headings, "every chat" of accounts still here); one changed
    # in the last 24 hours that never had a chat as far as this session
    # knows (HadChat: the user may be about to fill it). A chat named by
    # hand counts as there unless this session saw it go (chatGone): a
    # list from another device names chats of accounts this one may not
    # have, or of rooms only that device is in. The one in front, removed, gives
    # way to Default. Tells workspaces <Swept> with the removed ones;
    # answers them, each {id I name N}.
    method Sweep {} {
        if {!$Floor} { return {} }
        set here {}
        foreach acc [$backend account list] { lappend here [NormJid $acc] }
        # acc -> {client entries}, for each account whose list is readable.
        set rows {}
        set unknown {}
        foreach acc [$backend account list] {
            set a [NormJid $acc]
            if {[catch {$backend account live_client -acc $acc} client] || $client eq ""
                    || [catch {$client chatlist get} entries]} {
                lappend unknown $a
                continue
            }
            set live {}
            if {[catch {$client chatlist LiveCtx} ctx]} { set ctx "" }
            foreach entry $entries {
                lappend live [expr {![catch {$client chatlist Live $entry $ctx} l] && $l == 1}]
            }
            dict set rows $a [list $entries $live]
        }
        set now [tacky::clock microseconds]
        set going {}
        foreach t $Custom {
            set f [dict get $t filter]
            set id [dict get $t id]
            if {[dict exists $f auto] && [dict get $f auto] eq "default"} continue
            if {[$self Occupied $f $rows $unknown]} {
                dict set Had $id 1
                continue
            }
            if {[$self RuleStands $f $rows $here $unknown]} continue
            set at [expr {[dict exists $Stamps $id] ? [dict get $Stamps $id] : 0}]
            if {$at > $now - $YOUNG_US && ![$self HadChat $id $f]} continue
            lappend going $t
        }
        if {![llength $going]} { return {} }
        set ids [lmap t $going {dict get $t id}]
        foreach t $going {
            set f [dict get $t filter]
            if {[dict exists $f auto] && [dict get $f auto] ne "default"} {
                $self MarkGone [dict get $f auto]
            }
        }
        set before [$self Enabled]
        set kept {}
        foreach t $Custom {
            if {[dict get $t id] ni $ids} { lappend kept $t }
        }
        set Custom $kept
        $self KeepSwitch $before
        if {[$self Setting $ACTIVE_KEY] in $ids} {
            set d [DefaultId]
            set to [expr {[$self CustomIndex $d] >= 0 ? $d : [$self Fallback]}]
            $backend setting set -key $ACTIVE_KEY -value $to
        }
        $self Changed
        $self EnsureDefault 0
        set out [lmap t $going {dict create id [dict get $t id] name [dict get $t name]}]
        $backend emit workspaces <Swept> -removed $out
        return $out
    }

    # Whether a workspace of $filter shows a chat of the list (chatlist
    # Live) on a readable account, may show one on an account not readable
    # now, or names by hand a chat this session did not see go.
    method Occupied {f rows unknown} {
        foreach a $unknown {
            if {[Covers $f $a]} { return 1 }
        }
        dict for {a pair} $rows {
            lassign $pair entries live
            foreach entry $entries l $live {
                if {$l && [Covers $f $a] && [Matches $f $a $entry]} { return 1 }
            }
        }
        # A chat named by hand is absent only once this session saw it go
        # (chatGone): a row here that never was one of the list's (a room
        # another device is in and this one never joined, a chat closed
        # before this session) says nothing of the other devices (since 1.3.0-rc7).
        foreach c [Picked $f] {
            set went 0
            dict for {a pair} $rows {
                if {[dict exists $Went "$a $c"]} { set went 1; break }
            }
            if {!$went} { return 1 }
        }
        return 0
    }

    # Whether workspace $id of $f had a chat, as far as this session
    # knows: a sweep found it showing one, a chat it names went, or the
    # accounts it names were removed here.
    method HadChat {id f} {
        if {[dict exists $Had $id]} { return 1 }
        foreach c [Picked $f] {
            foreach k [dict keys $Went] {
                if {[lindex $k 1] eq $c} { return 1 }
            }
        }
        if {[dict exists $f accounts]} {
            foreach a [dict get $f accounts] {
                if {$a in $AccsGone} { return 1 }
            }
        }
        if {[dict exists $f auto] && [lindex [dict get $f auto] 0] eq "account"
                && [lindex [dict get $f auto] 1] in $AccsGone} {
            return 1
        }
        return 0
    }

    # The chats a workspace names by hand: those added, a room's own.
    proc Picked {f} {
        set picked [expr {[dict exists $f chats] ? [dict get $f chats] : {}}]
        if {[dict exists $f auto] && [lindex [dict get $f auto] 0] eq "room"} {
            lappend picked [lindex [dict get $f auto] 2]
        }
        return $picked
    }

    # Whether a workspace of $filter may show chats of account $a.
    proc Covers {f a} {
        if {[dict exists $f skip_accounts] && $a in [dict get $f skip_accounts]} { return 0 }
        if {[dict exists $f accounts] && [llength [dict get $f accounts]] && $a ni [dict get $f accounts]} { return 0 }
        if {[dict exists $f auto] && [lindex [dict get $f auto] 0] in {room account}
                && [lindex [dict get $f auto] 1] ne $a} {
            return 0
        }
        return 1
    }

    # Whether the workspace names its chats by hand: chats added, a room's
    # (auto `room`), a room's headings.
    proc HandPicked {f} {
        expr {([dict exists $f chats] && [llength [dict get $f chats]])
            || [dict exists $f room_categories]
            || ([dict exists $f auto] && [lindex [dict get $f auto] 0] eq "room")}
    }

    # Whether an empty workspace's rules may take a chat yet: a selector
    # (kinds, domains, a JID pattern, bots, channels), or a roster group
    # that any of its accounts still has (one it names that this device
    # cannot read counts as having it); a room's headings while the room
    # is one of the list's; "every chat" (no selector, nothing by hand) of
    # the accounts it names while one of them is here or was not removed
    # here this session -- of every account, always.
    method RuleStands {f rows here unknown} {
        set others 0
        set groups 0
        foreach key $SELECTOR_KEYS {
            if {![dict exists $f $key] || [dict get $f $key] eq ""} continue
            if {$key eq "groups"} { set groups 1 } else { set others 1 }
        }
        if {$others} { return 1 }
        if {$groups} {
            set named [expr {[dict exists $f accounts] ? [dict get $f accounts] : {}}]
            if {![llength $named]} { return 1 }
            foreach a $named {
                if {![dict exists $rows $a]} { return 1 }
                foreach entry [lindex [dict get $rows $a] 0] {
                    set mine [expr {[dict exists $entry groups] ? [dict get $entry groups] : {}}]
                    foreach g [dict get $f groups] {
                        if {$g in $mine} { return 1 }
                    }
                }
            }
            return 0
        }
        if {[dict exists $f room_categories]} {
            foreach rule [dict get $f room_categories] {
                set a [dict get $rule acc]
                set r [dict get $rule room]
                if {$a in $unknown} { return 1 }
                if {![dict exists $rows $a]} continue
                lassign [dict get $rows $a] entries live
                foreach entry $entries l $live {
                    if {!$l} continue
                    regsub {\?join$} [dict get $entry jid] {} bare
                    if {[string tolower $bare] eq $r
                            || ([dict exists $entry mux_room] && [string tolower [dict get $entry mux_room]] eq $r)} {
                        return 1
                    }
                }
            }
        }
        if {[HandPicked $f]} { return 0 }
        set named [expr {[dict exists $f accounts] ? [dict get $f accounts] : {}}]
        if {[dict exists $f auto] && [lindex [dict get $f auto] 0] eq "account"} {
            lappend named [lindex [dict get $f auto] 1]
        }
        if {![llength $named]} { return 1 }
        set removed 0
        foreach a $named {
            if {$a in $here} { return 1 }
            if {$a in $AccsGone} { set removed 1 }
        }
        return [expr {!$removed}]
    }

    # `account <acc>`, `room <acc> <room>` (the JIDs bare and lowercased)
    # or `default` (Default, since 1.3.0-rc5); "" for anything else.
    proc NormAuto {value} {
        set words [regexp -all -inline {\S+} $value]
        if {$words eq "default"} { return default }
        switch -- [lindex $words 0] {
            account {
                if {[llength $words] != 2} { return "" }
                set a [NormJid [lindex $words 1]]
                if {$a eq ""} { return "" }
                return "account $a"
            }
            room {
                if {[llength $words] != 3} { return "" }
                set a [NormJid [lindex $words 1]]
                set r [NormChat [lindex $words 2]]
                if {$a eq "" || $r eq ""} { return "" }
                return "room $a $r"
            }
        }
        return ""
    }

    # Put the custom tags in the order of $ids (built-ins stay first and are
    # not named); a custom tag $ids leaves out keeps its place after the
    # named ones, in the order it had. An id that is no custom tag is
    # refused. Synced as any other change.
    tackymethod order {args} {
        if {![dict exists $args -ids]} { error "tags order needs -ids" }
        set ids [dict get $args -ids]
        set seen {}
        set out {}
        foreach id $ids {
            if {[IsBuiltin $id]} { error "a built-in tag cannot be moved: $id" }
            set at [$self CustomIndex $id]
            if {$at < 0} { error "no such tag: $id" }
            if {$id in $seen} continue
            lappend seen $id
            lappend out [lindex $Custom $at]
        }
        foreach t $Custom {
            if {[dict get $t id] ni $seen} { lappend out $t }
        }
        if {$out ne $Custom} {
            set Custom $out
            $self Changed
        }
        return [$self All]
    }

    proc IdArg {verb opts} {
        if {![dict exists $opts -id] || [dict get $opts -id] eq ""} {
            error "tags $verb needs -id"
        }
        return [dict get $opts -id]
    }

    method CustomIndex {id} {
        set at 0
        foreach t $Custom {
            if {[dict get $t id] eq $id} { return $at }
            incr at
        }
        return -1
    }

    # An id no tag has: `t` and 8 hex digits of randomness.
    method NewId {} {
        while 1 {
            set id t[binary encode hex [tacky::crypto::random 4]]
            if {[$self Find $id] eq ""} { return $id }
        }
    }

    # The filter as kept: every value in its canonical form, a key whose
    # value is empty dropped (no criterion), the booleans 0|1, the JID lists
    # bare and lowercase, the group names trimmed. With $strict, a key this
    # version does not know or a value that is none of a key's is refused;
    # without it (a list from another device) the key is kept as it came
    # and the value dropped.
    method Normalize {filter strict} {
        if {[catch {dict size $filter}]} { error "tags set: -filter is not a dict" }
        set out {}
        foreach key [lsort [dict keys $filter]] {
            set value [dict get $filter $key]
            switch -- $key {
                unread - muted - bot - channel {
                    if {![string is boolean -strict $value]} {
                        if {!$strict} continue
                        error "tags set: $key must be a boolean, got \"$value\""
                    }
                    dict set out $key [expr {$value ? 1 : 0}]
                }
                kind {
                    if {$value eq ""} continue
                    if {$value ni {chat muc}} {
                        if {!$strict} continue
                        error "tags set: kind must be chat or muc, got \"$value\""
                    }
                    dict set out kind $value
                }
                jid {
                    set value [string trim $value]
                    if {$value ne ""} { dict set out jid $value }
                }
                groups {
                    set groups {}
                    foreach g $value {
                        set g [string trim $g]
                        if {$g ne "" && $g ni $groups} { lappend groups $g }
                    }
                    if {[llength $groups]} { dict set out groups $groups }
                }
                chats - exclude {
                    set jids {}
                    foreach a $value {
                        set n [NormChat $a]
                        if {$n ne "" && $n ni $jids} { lappend jids $n }
                    }
                    if {[llength $jids]} { dict set out $key $jids }
                }
                chat_accounts - exclude_accounts {
                    if {[catch {dict size $value}]} {
                        if {!$strict} continue
                        error "tags set: $key must be a dict of chat to accounts"
                    }
                    set picks {}
                    dict for {chat accs} $value {
                        set chat [NormChat $chat]
                        if {$chat eq ""} continue
                        foreach a [NormAccounts $accs] {
                            if {![dict exists $picks $chat] || $a ni [dict get $picks $chat]} {
                                dict lappend picks $chat $a
                            }
                        }
                    }
                    # A chat with no account left is picked on every one:
                    # no entry.
                    if {[dict size $picks]} { dict set out $key $picks }
                }
                accounts {
                    set accounts [NormAccounts $value]
                    if {[llength $accounts]} { dict set out accounts $accounts }
                }
                skip_accounts {
                    set accounts [NormAccounts $value]
                    if {[llength $accounts]} { dict set out skip_accounts $accounts }
                }
                types - skip_types {
                    set kept {}
                    foreach w $value {
                        set w [string tolower [string trim $w]]
                        if {$w eq "" || $w in $kept} continue
                        # A kind a newer version knows stays from another
                        # device (it matches nothing here).
                        if {$w ni $TYPES && $strict} {
                            error "tags set: $key takes [join $TYPES {, }], got \"$w\""
                        }
                        lappend kept $w
                    }
                    if {[llength $kept]} { dict set out $key $kept }
                }
                domains - skip_domains {
                    set kept {}
                    foreach d $value {
                        set d [string tolower [string trim $d]]
                        regsub {^@} $d {} d
                        if {$d eq "" || $d in $kept} continue
                        if {![regexp {^(\*\.)?[^\s@/*]+$} $d]} {
                            if {!$strict} continue
                            error "tags set: $key takes domains, got \"$d\""
                        }
                        lappend kept $d
                    }
                    if {[llength $kept]} { dict set out $key $kept }
                }
                description {
                    # One line (since 1.3.0-rc7): blanks folded, at most
                    # 200 characters.
                    set value [string trim [regsub -all {\s+} $value " "]]
                    if {$value eq ""} continue
                    if {[string length $value] > 200} {
                        if {!$strict} { set value [string range $value 0 199] } else {
                            error "tags set: description is at most 200 characters"
                        }
                    }
                    dict set out description $value
                }
                symbol {
                    set value [string trim $value]
                    if {$value eq ""} continue
                    if {[string length $value] > 4 || [regexp {\s} $value]} {
                        if {!$strict} continue
                        error "tags set: symbol must be one glyph, got \"$value\""
                    }
                    dict set out symbol $value
                }
                color - notify {
                    set value [string tolower [string trim $value]]
                    if {$value eq ""} continue
                    set allowed [expr {$key eq "color" ? $COLORS : $NOTIFY}]
                    if {$value ni $allowed} {
                        if {!$strict} continue
                        error "tags set: $key takes [join $allowed {, }], got \"$value\""
                    }
                    dict set out $key $value
                }
                theme - shape {
                    set value [string tolower [string trim $value]]
                    if {$value eq ""} continue
                    set allowed [expr {$key eq "theme" ? $THEMES : $SHAPES}]
                    if {$value ni $allowed} {
                        if {!$strict} continue
                        error "tags set: $key takes [join $allowed {, }], got \"$value\""
                    }
                    dict set out $key $value
                }
                accent {
                    set value [string tolower [string trim $value]]
                    if {$value eq ""} continue
                    if {![regexp {^#[0-9a-f]{6}$} $value]} {
                        if {!$strict} continue
                        error "tags set: accent takes a colour as #rrggbb, got \"$value\""
                    }
                    dict set out accent $value
                }
                wallpaper {
                    # pattern, plain or none; or `image` and the picture's
                    # aesgcm:// URL on the personal storage (the list is
                    # sealed to our devices, the key with it).
                    set value [string trim $value]
                    if {$value eq ""} continue
                    set ok [expr {$value in {pattern plain none}}]
                    if {!$ok && [regexp {^image (\S+)$} $value -> url]} {
                        set ok [expr {[string length $url] <= 1024
                            && ![catch {aesgcm_parse $url} parsed] && $parsed ne ""}]
                    }
                    if {!$ok} {
                        if {!$strict} continue
                        error "tags set: wallpaper takes pattern, plain, none or \"image aesgcm://...\", got \"$value\""
                    }
                    dict set out wallpaper $value
                }
                auto {
                    set value [NormAuto $value]
                    if {$value ne ""} { dict set out auto $value }
                }
                pins {
                    # Kept when empty too: the workspace's own list, every
                    # pin taken off (an absent key is no list of its own).
                    set kept {}
                    foreach p $value {
                        if {[catch {dict get $p acc} a] || [catch {dict get $p jid} c]} continue
                        set one [NormPin $a $c]
                        if {$one ne "" && $one ni $kept} { lappend kept $one }
                    }
                    dict set out pins $kept
                }
                room_categories {
                    set rules [NormRules $value $strict]
                    if {[llength $rules]} { dict set out room_categories $rules }
                }
                default {
                    if {$strict} { error "tags set: unknown filter key \"$key\"" }
                    if {$value ne ""} { dict set out $key $value }
                }
            }
        }
        # An account list for a chat its list does not name narrows
        # nothing: refused from a host, dropped from another device.
        foreach {key list} $PICK_ACCOUNT_KEYS {
            if {![dict exists $out $key]} continue
            set listed [expr {[dict exists $out $list] ? [dict get $out $list] : {}}]
            set picks {}
            dict for {chat accs} [dict get $out $key] {
                if {$chat in $listed} {
                    dict set picks $chat $accs
                } elseif {$strict} {
                    error "tags set: $key names $chat, which $list does not list"
                }
            }
            if {[dict size $picks]} {
                dict set out $key $picks
            } else {
                dict unset out $key
            }
        }
        return $out
    }

    # A chat as the lists keep it: bare, lowercased, a room as the list keys
    # it (?join) the room; "" for nothing.
    proc NormChat {a} {
        regsub {\?join$} [string trim $a] {} a
        set n [NormJid $a]
        if {$n eq ""} { set n [string tolower $a] }
        return $n
    }

    # {acc A jid J} as `pins` keeps a pin: the account bare and lowercased,
    # the chat JID as the chat list keys it (bare, room@service?join, or a
    # room's room/nick, its nick as it is); "" for what is no such pair.
    proc NormPin {acc chat} {
        set a [NormJid $acc]
        set chat [string trim $chat]
        set join [regsub {\?join$} $chat {} chat]
        if {$a eq "" || $chat eq "" || [string match -nocase urn:* $chat]
                || [string match -nocase https://* $chat]
                || [catch {jid norm $chat} c] || ![jid valid $c]} {
            return ""
        }
        if {$join} { set c [jid bare $c]?join }
        return [list acc $a jid $c]
    }

    # `pins` as the wire carries it: ACC/CHAT between spaces.
    proc PinWords {pins} {
        join [lmap p $pins {
            string cat [dict get $p acc] / [string map {% %25 " " %20 \t %09 \n %0A \r %0D} [dict get $p jid]]
        }] " "
    }

    # The pins of <pins/>'s text; a word with no account before a / left out.
    proc PinsFromWords {text} {
        set out {}
        foreach w [regexp -all -inline {\S+} $text] {
            set at [string first / $w]
            if {$at <= 0} continue
            lappend out [list acc [string range $w 0 [expr {$at - 1}]] \
                jid [PctDecode [string range $w [expr {$at + 1}] end]]]
        }
        return $out
    }

    proc PctDecode {s} {
        set out ""
        while {[regexp -indices {%([0-9A-Fa-f]{2})} $s m h]} {
            append out [string range $s 0 [expr {[lindex $m 0] - 1}]]
            append out [format %c [scan [string range $s {*}$h] %x]]
            set s [string range $s [expr {[lindex $m 1] + 1}] end]
        }
        return $out$s
    }

    # `room_categories` as kept (since 1.3.0-rc4): {acc A room R categories
    # {C ..}} with the account and room bare and lowercased, one rule per
    # account and room (a second one's headings joining the first's), the
    # headings trimmed, unique, in the order given. With $strict a rule that
    # is no such dict, names no JID or no heading is refused; without it
    # (another device's list) it is dropped.
    proc NormRules {value strict} {
        if {[catch {llength $value}]} {
            if {$strict} { error "tags set: room_categories must be a list of rules" }
            return {}
        }
        set out {}
        set order {}
        foreach r $value {
            if {[catch {dict get $r acc} a] || [catch {dict get $r room} room]
                    || [catch {dict get $r categories} cats] || [catch {llength $cats}]} {
                if {$strict} { error "tags set: a room_categories rule is {acc A room R categories {C ..}}" }
                continue
            }
            set a [NormJid $a]
            set room [NormJid $room]
            set kept {}
            foreach c $cats {
                set c [string trim $c]
                if {$c ne "" && $c ni $kept} { lappend kept $c }
            }
            if {$a eq "" || $room eq "" || ![llength $kept]} {
                if {$strict} { error "tags set: a room_categories rule needs an account, a room and a heading" }
                continue
            }
            set k [list $a $room]
            if {![dict exists $out $k]} {
                lappend order $k
                dict set out $k {}
            }
            foreach c $kept {
                if {$c ni [dict get $out $k]} { dict lappend out $k $c }
            }
        }
        lmap k $order { dict create acc [lindex $k 0] room [lindex $k 1] categories [dict get $out $k] }
    }

    # `room_categories` as the wire carries it: ACC/ROOM/HEADING between
    # spaces, one word per heading.
    proc RuleWords {rules} {
        set words {}
        foreach r $rules {
            foreach c [dict get $r categories] {
                lappend words [string cat [dict get $r acc] / [dict get $r room] / \
                    [string map {% %25 " " %20 \t %09 \n %0A \r %0D} $c]]
            }
        }
        join $words " "
    }

    # The rules of <room_categories/>'s text (lenient: Normalize groups and
    # checks them); a word without an account, a room and a heading is
    # left out.
    proc RulesFromWords {text} {
        set out {}
        foreach w [regexp -all -inline {\S+} $text] {
            if {![regexp {^([^/]+)/([^/]+)/(.+)$} $w -> a room c]} continue
            lappend out [list acc $a room $room categories [list [PctDecode $c]]]
        }
        return $out
    }

    # Whether a row is a channel a rule of $filter takes (since
    # 1.3.0-rc4): a MUX channel (mux_room) of a rule's room on the row's
    # account $me, under one of the rule's headings (mux_category).
    proc RuleHits {filter me entry} {
        if {![dict exists $filter room_categories]} { return 0 }
        if {![dict exists $entry mux_room] || [dict get $entry mux_room] eq ""} { return 0 }
        set room [NormJid [dict get $entry mux_room]]
        set cat [expr {[dict exists $entry mux_category] ? [string trim [dict get $entry mux_category]] : ""}]
        if {$cat eq ""} { return 0 }
        foreach r [dict get $filter room_categories] {
            if {[catch {dict get $r acc} a] || [catch {dict get $r room} rr]
                    || [catch {dict get $r categories} cats]} continue
            if {$a eq $me && $rr eq $room && $cat in $cats} { return 1 }
        }
        return 0
    }

    # A list of accounts as the filters keep them: bare, lowercased, unique.
    # What is no JID stays (lowercased) and names no account, so the tag
    # shows nothing of it; dropped, it would leave a list that names no
    # account and so every account's chats.
    proc NormAccounts {value} {
        set accounts {}
        foreach a $value {
            set n [NormJid $a]
            if {$n eq ""} { set n [string tolower [string trim $a]] }
            if {$n ne "" && $n ni $accounts} { lappend accounts $n }
        }
        return $accounts
    }

    # A bare JID as the filters compare it; "" for what is no JID.
    proc NormJid {j} {
        set j [string trim $j]
        if {$j eq "" || [catch {jid norm [jid bare $j]} out]} { return "" }
        return $out
    }

    # -- a workspace's pins (since 1.3.0-rc1) ---------------------------

    # pin, unpin or move (workspaces' verbs) in the custom tag -id: -acc and
    # -jid name the chat, move's -place is its 1-based place in the
    # workspace's pins (before the first is the first, after the foot the
    # foot). The workspace's pins, after: its own list, taken from the
    # account lists' on its first change (InheritedPins). A change that
    # changes nothing writes nothing.
    method pinChange {verb opts} {
        set id [expr {[dict exists $opts -id] ? [dict get $opts -id] : ""}]
        if {$id eq ""} { error "workspaces $verb needs -id" }
        if {[IsBuiltin $id]} { error "a built-in tag has no pins: $id" }
        set at [$self CustomIndex $id]
        if {$at < 0} { error "no such tag: $id" }
        foreach key {-acc -jid} {
            if {![dict exists $opts $key] || [dict get $opts $key] eq ""} {
                error "workspaces $verb needs $key"
            }
        }
        set pin [NormPin [dict get $opts -acc] [dict get $opts -jid]]
        if {$pin eq ""} { error "workspaces $verb: no chat JID: [dict get $opts -jid]" }
        if {$verb eq "move" && (![dict exists $opts -place]
                || ![string is entier -strict [dict get $opts -place]])} {
            error "workspaces move needs -place, an integer"
        }
        set tag [lindex $Custom $at]
        set filter [dict get $tag filter]
        set pins [expr {[dict exists $filter pins] ? [dict get $filter pins] : [$self InheritedPins $filter]}]
        set was [lsearch -exact $pins $pin]
        set new $pins
        switch -- $verb {
            pin   { if {$was < 0} { lappend new $pin } }
            unpin { if {$was >= 0} { set new [lreplace $pins $was $was] } }
            move {
                if {$was < 0} { error "not pinned in $id: [dict get $pin jid]" }
                set to [expr {[dict get $opts -place] - 1}]
                if {$to < 0} { set to 0 }
                if {$to > [llength $pins] - 1} { set to [expr {[llength $pins] - 1}] }
                if {$to != $was} { set new [linsert [lreplace $pins $was $was] $to $pin] }
            }
        }
        if {$new ne $pins} {
            dict set tag filter [dict create {*}[lsort -stride 2 [dict replace $filter pins $new]]]
            set Custom [lreplace $Custom $at $at $tag]
            $self Changed
        }
        return $new
    }

    # The pins a workspace with no list of its own shows: the chats it
    # shows that their account's list pins (chatlist `pinned`), by place,
    # an equal place in the order of the accounts.
    method InheritedPins {filter} {
        set rows {}
        set n 0
        foreach acc [$backend account list] {
            incr n
            if {[catch {$backend account live_client -acc $acc} client] || $client eq ""} continue
            if {[catch {$client chatlist get} entries]} continue
            foreach entry $entries {
                if {![dict exists $entry pinned] || ![string is entier -strict [dict get $entry pinned]]
                        || [dict get $entry pinned] < 1} continue
                if {![Matches $filter $acc $entry]} continue
                set one [NormPin $acc [dict get $entry jid]]
                if {$one ne ""} { lappend rows [list [dict get $entry pinned] $n $one] }
            }
        }
        set out {}
        foreach r [lsort -integer -index 0 [lsort -integer -index 1 $rows]] {
            if {[lindex $r 2] ni $out} { lappend out [lindex $r 2] }
        }
        return $out
    }

    # -- matching -------------------------------------------------------

    tackymethod match {args} {
        array set opts {-acc ""}
        array set opts $args
        set id [IdArg match $args]
        set tag [$self Find $id]
        if {$tag eq ""} { error "no such tag: $id" }
        set filter [dict get $tag filter]
        set accounts [expr {$opts(-acc) ne "" ? [list $opts(-acc)] : [$backend account list]}]
        set out {}
        foreach acc $accounts {
            set client [$backend account live_client -acc $acc]
            if {$client eq ""} continue
            foreach entry [$client chatlist get] {
                if {[Matches $filter $acc $entry]} {
                    lappend out [dict create acc $acc jid [dict get $entry jid]]
                }
            }
        }
        return $out
    }

    # Whether one chat row (a chatlist entry of account $acc) satisfies every
    # criterion of $filter. The one rule, mirrored by the hosts' own
    # matchers, which must stay in step with it.
    proc Matches {filter acc entry} {
        regsub {\?join$} [dict get $entry jid] {} bare
        set bare [string tolower $bare]
        set me [NormJid $acc]
        if {[dict exists $filter skip_accounts] && $me in [dict get $filter skip_accounts]} {
            return 0
        }
        if {[dict exists $filter exclude] && $bare in [dict get $filter exclude]
                && [PickedOn $filter exclude_accounts $bare $me]} {
            return 0
        }
        if {[dict exists $filter accounts] && [llength [dict get $filter accounts]]
                && $me ni [dict get $filter accounts]} {
            return 0
        }
        if {[dict exists $filter unread]} {
            # A chat marked unread counts as one (since 1.2.14), as the
            # hosts' own Unread filters count it.
            set has [expr {[dict get $entry unread] > 0
                || ([dict exists $entry marked_unread] && [AsBool [dict get $entry marked_unread]])}]
            if {$has != [AsBool [dict get $filter unread]]} { return 0 }
        }
        if {[dict exists $filter muted]} {
            if {[MutedNow $entry] != [AsBool [dict get $filter muted]]} { return 0 }
        }
        set listed [expr {[dict exists $filter chats] ? [dict get $filter chats] : {}}]
        if {$bare in $listed && [PickedOn $filter chat_accounts $bare $me]} { return 1 }
        # A channel a category rule takes (since 1.3.0-rc4), as a chat of
        # `chats`.
        if {[RuleHits $filter $me $entry]} { return 1 }
        if {[llength $listed] || [dict exists $filter room_categories]} {
            set selectors 0
            foreach key $SELECTOR_KEYS {
                if {[dict exists $filter $key] && [dict get $filter $key] ne ""} { incr selectors }
            }
            if {!$selectors} { return 0 }
        }
        # The workspace rules (since 1.3.0-rc1): kinds and domains left
        # out, then the ones taken.
        set type [ChatType $entry]
        set domain [DomainOf [dict get $entry jid]]
        if {[dict exists $filter skip_types] && $type in [dict get $filter skip_types]} { return 0 }
        if {[dict exists $filter skip_domains] && [DomainHits [dict get $filter skip_domains] $domain]} { return 0 }
        if {[dict exists $filter types] && [llength [dict get $filter types]]
                && $type ni [dict get $filter types]} {
            return 0
        }
        if {[dict exists $filter domains] && [llength [dict get $filter domains]]
                && ![DomainHits [dict get $filter domains] $domain]} {
            return 0
        }
        if {[dict exists $filter kind] && [dict get $filter kind] ne ""
                && [dict get $entry kind] ne [dict get $filter kind]} {
            return 0
        }
        # A bot's row, a broadcast channel's (ChatEntry.bot, .channel; a
        # row without the flag is neither).
        foreach key {bot channel} {
            if {[dict exists $filter $key] && [dict get $filter $key] ne ""} {
                set flag [expr {[dict exists $entry $key] && [AsBool [dict get $entry $key]]}]
                if {$flag != [AsBool [dict get $filter $key]]} { return 0 }
            }
        }
        if {[dict exists $filter jid] && [dict get $filter jid] ne ""} {
            if {![string match -nocase [Glob [dict get $filter jid]] $bare]} { return 0 }
        }
        if {[dict exists $filter groups] && [llength [dict get $filter groups]]} {
            set mine [expr {[dict exists $entry groups] ? [dict get $entry groups] : {}}]
            set hit 0
            foreach g [dict get $filter groups] {
                if {$g in $mine} { set hit 1; break }
            }
            if {!$hit} { return 0 }
        }
        return 1
    }

    # The kind of chat a row is, for `types` and `skip_types` (since
    # 1.3.0-rc1): secret (an OTR or MTProto secret chat), rooms (a MUX
    # room's channel), channels or groups (a room or a MIX channel, by its
    # `channel` flag), bots or people (anyone else, by `bot`).
    proc ChatType {entry} {
        set kind [expr {[dict exists $entry kind] ? [dict get $entry kind] : "chat"}]
        if {$kind in {secret mtproto}} { return secret }
        if {[dict exists $entry mux_room] && [dict get $entry mux_room] ne ""} { return rooms }
        if {$kind in {muc mix}} {
            return [expr {[dict exists $entry channel] && [AsBool [dict get $entry channel]] ? "channels" : "groups"}]
        }
        return [expr {[dict exists $entry bot] && [AsBool [dict get $entry bot]] ? "bots" : "people"}]
    }

    # The domain of a chat JID (a full one, a room's with ?join), lowercased.
    proc DomainOf {jid} {
        regsub {\?join$} $jid {} jid
        regsub {/.*$} $jid {} jid
        set at [string last @ $jid]
        return [string tolower [string range $jid [expr {$at + 1}] end]]
    }

    # Whether $domain is one of $list: equal, or under a `*.` one.
    proc DomainHits {list domain} {
        foreach d $list {
            if {[string match {\*.*} $d]} {
                set base [string range $d 2 end]
                if {$domain eq $base || [string match *.$base $domain]} { return 1 }
            } elseif {$domain eq $d} {
                return 1
            }
        }
        return 0
    }

    # Whether the chat $bare of `chats` or `exclude` holds on account $me:
    # on every account unless the filter's $key names it, then on those.
    proc PickedOn {filter key bare me} {
        if {![dict exists $filter $key]} { return 1 }
        set picks [dict get $filter $key]
        if {[catch {dict exists $picks $bare} has] || !$has} { return 1 }
        set accs [dict get $picks $bare]
        if {![llength $accs]} { return 1 }
        return [expr {$me in $accs}]
    }

    # Whether a row is muted now: its `muted`, unless its `muted_until`
    # (chatlist, RFC 3339) has passed since the row was built -- the hosts
    # read a row the same way.
    proc MutedNow {entry} {
        if {![dict exists $entry muted] || ![AsBool [dict get $entry muted]]} { return 0 }
        set until [expr {[dict exists $entry muted_until] ? [dict get $entry muted_until] : ""}]
        if {$until in {"" never}} { return 1 }
        if {[catch {clock scan $until -format %Y-%m-%dT%H:%M:%SZ -gmt 1} at]} { return 1 }
        expr {$at > [tacky::clock seconds]}
    }

    proc AsBool {value} {
        expr {[string is boolean -strict $value] && $value}
    }

    # The pattern for `string match` in which only * and ? are wildcards,
    # as the hosts' mirror reads it: [ ] and \ stand for themselves, so an
    # XEP-0106 escaped JID (a\40b@gateway) matches itself.
    proc Glob {pattern} {
        string map {\\ \\\\ [ \\[ ] \\]} $pattern
    }

    # -- persistence and sync -------------------------------------------

    # The installation setting $key, "" when unset or unreadable (a store
    # not open yet answers an error, which reads as nothing kept).
    method Setting {key} {
        if {[catch {$backend setting get -key $key} v]} { return "" }
        return $v
    }

    method Load {} {
        set Custom {}
        set Ts 0
        set ts [$self Setting $TS_KEY]
        if {[string is entier -strict $ts] && $ts > 0} { set Ts $ts }
        set Gone {}
        set GoneTs {}
        set Switch 0
        set SwitchTs 0
        set xml [$self Setting $CUSTOM_KEY]
        set Stamps {}
        set Removed {}
        if {$xml ne "" && ![catch {$self Parse $xml} list]} {
            set Custom $list
            lassign [$self ParseExtras $xml] Gone GoneTs Switch SwitchTs
            lassign [$self ParseStamps $xml $list $Ts] Stamps Removed
        }
        set Last [ById $Custom]
        set Floor [expr {[$self Setting $DEFAULT_KEY] eq "1"}]
        $self EnsureDefault 0
    }

    # The settings were replaced underneath (storage import): read the list
    # again and tell it, as a restart would (interop issue 1, M21).
    method Reload {} {
        $self Load
        $self Emit
    }

    method Save {} {
        $backend setting set -key $CUSTOM_KEY -value [$self Serialize]
        $backend setting set -key $TS_KEY -value $Ts
    }

    # A change made here: a fresh stamp, saved, announced, published by
    # every account.
    method Changed {} {
        set now [tacky::clock microseconds]
        set Ts [expr {$now > $Ts ? $now : $Ts + 1}]
        $self StampChanges $Ts
        $self Save
        $self Emit
        $self Publish ""
    }

    method Emit {} {
        $backend emit tags <Changed> -tags [$self All] -active [$self ActiveId]
        # The successor's name for the same list (tacky_workspaces below).
        $backend emit workspaces <Changed> -tags [$self All] -active [$self ActiveId]
        # A workspace's notification setting is in each account's push mute
        # lists (push.tcl MuteLists): they are looked at again.
        foreach acc [$backend account list] {
            if {[catch {$backend account live_client -acc $acc} client] || $client eq ""} continue
            catch {$client push MuteChanged}
        }
    }

    # {filter notify room ...}: every workspace with a notification setting
    # of its own (since 1.3.0-rc1), for push.tcl's mute lists (Shows), room
    # its SingleMux answer; none while the Workspaces switch is off (since
    # 1.3.0-rc7: one list, no workspace's setting holds).
    method notifyFilters {} {
        if {![$self Enabled]} { return {} }
        set out {}
        foreach t $Custom {
            set f [dict get $t filter]
            if {[dict exists $f notify] && [dict get $f notify] in $NOTIFY} {
                lappend out $f [dict get $f notify] [$self SingleMux $f]
            }
        }
        return $out
    }

    # {acc room} when the workspace of $f holds one MUX room and nothing
    # else, "" otherwise: every chat of the list its rules take now is
    # the lobby or a channel of one room, on one account. The host draws
    # such a workspace as that room, every channel of it in the workspace
    # (Shows). Never Default, an account's workspace (its one account and
    # look keys alone), one with category rules (part of a room on
    # purpose) or one that takes nothing; an `auto` room record is its
    # room's. A row not known as a channel (no mux_room) counts only as
    # the room's own row.
    method SingleMux {f} {
        if {[dict exists $f auto]} {
            set auto [dict get $f auto]
            if {[lindex $auto 0] eq "room"} { return [lrange $auto 1 2] }
            if {[lindex $auto 0] in {default account}} { return "" }
        }
        if {[dict exists $f room_categories] && [llength [dict get $f room_categories]]} { return "" }
        if {[SoloAccount $f]} { return "" }
        set acc ""
        set room ""
        set loose {}
        foreach a [$backend account list] {
            if {[catch {$backend account live_client -acc $a} client] || $client eq ""} continue
            if {[catch {$client chatlist get} entries]} continue
            if {[catch {$client chatlist LiveCtx} ctx]} { set ctx "" }
            set me [NormJid $a]
            foreach entry $entries {
                if {[catch {$client chatlist Live $entry $ctx} live] || $live != 1 || ![Shown $entry]} continue
                if {![Matches $f $a $entry]} continue
                if {[dict exists $entry mux_room] && [dict get $entry mux_room] ne ""} {
                    set r [string tolower [regsub {\?join$} [dict get $entry mux_room] {}]]
                    if {$room eq ""} {
                        set acc $me
                        set room $r
                    } elseif {$acc ne $me || $room ne $r} {
                        return ""
                    }
                } else {
                    lappend loose $me $entry
                }
            }
        }
        if {$room eq ""} { return "" }
        foreach {me entry} $loose {
            if {$me ne $acc || ![OfRoom $entry $room]} { return "" }
        }
        return [list $acc $room]
    }

    # Whether the host's list draws a one-to-one row (a room's is as Live
    # says): one with a message or activity, a secret chat, a draft, the
    # chat with ourselves -- not a contact never written with.
    proc Shown {entry} {
        if {[dict exists $entry groupchat] && [AsBool [dict get $entry groupchat]]} { return 1 }
        if {[dict exists $entry last_activity] && [string is entier -strict [dict get $entry last_activity]]
                && [dict get $entry last_activity] > 0} { return 1 }
        if {[dict exists $entry last_message] && [dict get $entry last_message] ne ""} { return 1 }
        if {[dict exists $entry kind] && [dict get $entry kind] eq "secret"} { return 1 }
        if {[dict exists $entry draft] && [dict get $entry draft] ne ""} { return 1 }
        expr {[dict exists $entry self] && [AsBool [dict get $entry self]]}
    }

    # Whether $f names one account and nothing else but look keys: that
    # account's workspace.
    proc SoloAccount {f} {
        if {![dict exists $f accounts] || [llength [dict get $f accounts]] != 1} { return 0 }
        dict for {k v} $f {
            if {$k in {auto symbol color notify theme accent shape wallpaper description pins accounts}} continue
            if {$v eq "" || $v eq "0"} continue
            return 0
        }
        return 1
    }

    # Whether a row is MUX room $room's (bare, lowercased): one of its
    # channels, or its own row.
    proc OfRoom {entry room} {
        if {[dict exists $entry mux_room] && [dict get $entry mux_room] ne ""} {
            return [expr {[string tolower [regsub {\?join$} [dict get $entry mux_room] {}]] eq $room}]
        }
        if {![dict exists $entry groupchat] || ![AsBool [dict get $entry groupchat]]} { return 0 }
        expr {[string tolower [regsub {\?join$} [dict get $entry jid] {}]] eq $room}
    }

    # Whether a workspace of $filter, $room its SingleMux answer, takes a
    # row of account $acc: its rules do, or the row is of its one room.
    proc Shows {filter room acc entry} {
        if {[Matches $filter $acc $entry]} { return 1 }
        if {$room eq "" || [NormJid $acc] ne [lindex $room 0]} { return 0 }
        OfRoom $entry [lindex $room 1]
    }

    # The list's stamp, for an agent to tell an older item from a newer.
    method ts {} { return $Ts }

    # {ts xml}: what an agent publishes.
    method snapshot {} {
        return [list $Ts [$self Serialize]]
    }

    method attach {agent} {
        if {$agent ni $Agents} { lappend Agents $agent }
    }

    method detach {agent} {
        set at [lsearch -exact $Agents $agent]
        if {$at >= 0} { set Agents [lreplace $Agents $at $at] }
    }

    # Every account's node but $except's takes the list.
    method Publish {except} {
        foreach agent $Agents {
            if {$agent eq $except} continue
            catch {$agent publish}
        }
    }

    # The tags that changed since the last stamp take $ts, and the ids
    # gone from the list a removal stamped $ts.
    method StampChanges {ts} {
        set now [ById $Custom]
        dict for {id t} $now {
            if {![dict exists $Last $id] || [dict get $Last $id] ne $t} {
                dict set Stamps $id $ts
                dict unset Removed $id
            }
        }
        dict for {id t} $Last {
            if {![dict exists $now $id]} {
                dict set Removed $id $ts
                dict unset Stamps $id
            }
        }
        set Last $now
        set Removed [PruneRemoved $Removed]
    }

    # A list read from account $from's node, stamped $ts, merged with ours
    # (the module header): what it adds or changes is applied here and
    # passed on to the other accounts. 1 when the merge has something the
    # node's list lacks (the list then goes up on $from's node, stamped past
    # it: pte_seal -merge), 0 otherwise; an error for XML that is no tags
    # list. A list stamped as ours is ours.
    method applyRemote {ts xml from} {
        if {![string is entier -strict $ts] || $ts <= 0 || $ts == $Ts} { return 0 }
        set list [$self Parse $xml]
        lassign [$self ParseStamps $xml $list $ts] rStamps rRemoved
        lassign [$self ParseExtras $xml] rGone rGoneTs rSwitch rSwitchTs
        set newer [expr {$ts > $Ts}]
        lassign [Merge $Custom $Stamps $Removed $list $rStamps $rRemoved $newer] mList mStamps mRemoved
        # Deleted auto workspaces are kept from both sides: a version before
        # 1.3.0-rc1 that saved the list dropped them.
        set mGone $Gone
        foreach k $rGone {
            if {$k ni $mGone} { lappend mGone $k }
        }
        # Each deletion at its newest; the switch as last set (since 1.3.0-rc7).
        set mGoneTs [MaxMerge $GoneTs $rGoneTs]
        lassign [expr {$rSwitchTs > $SwitchTs ? [list $rSwitch $rSwitchTs] : [list $Switch $SwitchTs]}] mSwitch mSwitchTs
        # An older version's auto workspace one side deleted (<gone/>: the
        # user, a sweep, `migrate`) and an older device made again
        # meanwhile (its ensure, before its read of the node came back)
        # stays deleted. One `migrate` kept here as an ordinary workspace
        # (the same id, no `auto`) stays as kept, stamped past the stale
        # copy, so every device ends with it.
        set mine [ById $Custom]
        set kept {}
        foreach t $mList {
            set f [dict get $t filter]
            set id [dict get $t id]
            if {[dict exists $f auto] && [dict get $f auto] in $mGone} {
                if {[dict exists $mine $id] && ![dict exists $mine $id filter auto]} {
                    lappend kept [dict get $mine $id]
                    set at [expr {[dict exists $mStamps $id] ? [dict get $mStamps $id] : 0}]
                    dict set mStamps $id [expr {$at + 1}]
                    continue
                }
                dict unset mStamps $id
                continue
            }
            lappend kept $t
        }
        set mList $kept
        set merged [$self SerializeState $mList $mStamps $mRemoved $mGone [list $mGoneTs $mSwitch $mSwitchTs]]
        set moved [expr {$merged ne [$self SerializeState $Custom $Stamps $Removed $Gone [list $GoneTs $Switch $SwitchTs]]}]
        set lacks [expr {$merged ne [$self SerializeState $list $rStamps $rRemoved $rGone [list $rGoneTs $rSwitch $rSwitchTs]]}]
        if {!$moved && !$newer} { return $lacks }
        set Custom $mList
        set Stamps $mStamps
        set Removed $mRemoved
        set Gone $mGone
        set GoneTs $mGoneTs
        set Switch $mSwitch
        set SwitchTs $mSwitchTs
        set Last [ById $Custom]
        if {$lacks || !$newer} {
            # Past both lists, for every device to take the merge as newer.
            set now [tacky::clock microseconds]
            set top [expr {$ts > $Ts ? $ts : $Ts}]
            set Ts [expr {$now > $top ? $now : $top + 1}]
        } else {
            set Ts $ts
        }
        $self Save
        if {$moved} { $self Emit }
        $self Publish $from
        # A list left empty (an older device removed the last workspace):
        # Default again, published to every node.
        $self EnsureDefault 0
        return $lacks
    }

    # {list stamps removed}: our list ($list, $stamps, $removed) merged with
    # another device's ($rList, $rStamps, $rRemoved), $newer when theirs is
    # the newer list (the module header).
    proc Merge {list stamps removed rList rStamps rRemoved newer} {
        set mine [ById $list]
        set theirs [ById $rList]
        set gone $removed
        dict for {id at} $rRemoved {
            if {![dict exists $gone $id] || [dict get $gone $id] < $at} { dict set gone $id $at }
        }
        set keep {}
        set kStamps {}
        foreach id [concat [dict keys $mine] [dict keys $theirs]] {
            if {[dict exists $keep $id]} continue
            set a [expr {![dict exists $mine $id] ? -1 : [dict exists $stamps $id] ? [dict get $stamps $id] : 0}]
            set b [expr {![dict exists $theirs $id] ? -1 : [dict exists $rStamps $id] ? [dict get $rStamps $id] : 0}]
            if {$b > $a || ($b == $a && $newer)} {
                set t [dict get $theirs $id]
                set at $b
            } else {
                set t [dict get $mine $id]
                set at $a
            }
            if {[dict exists $gone $id] && [dict get $gone $id] >= $at} continue
            dict set keep $id $t
            dict set kStamps $id $at
            dict unset gone $id
        }
        # The newer list's order; a tag only the older one has after the
        # tag it follows there (first when it follows none kept).
        if {$newer} {
            set first $rList
            set second $list
        } else {
            set first $list
            set second $rList
        }
        set order {}
        foreach t $first {
            set id [dict get $t id]
            if {[dict exists $keep $id] && $id ni $order} { lappend order $id }
        }
        set prev ""
        foreach t $second {
            set id [dict get $t id]
            if {[dict exists $keep $id] && $id ni $order} {
                set at [expr {$prev eq "" ? 0 : [lsearch -exact $order $prev] + 1}]
                set order [linsert $order $at $id]
            }
            if {$id in $order} { set prev $id }
        }
        set out {}
        set outStamps {}
        foreach id $order {
            lappend out [dict get $keep $id]
            dict set outStamps $id [dict get $kStamps $id]
        }
        return [list $out $outStamps [PruneRemoved $gone]]
    }

    # Two dicts of key -> stamp, each key at its newer stamp.
    proc MaxMerge {a b} {
        dict for {k at} $b {
            if {![dict exists $a $k] || [dict get $a $k] < $at} { dict set a $k $at }
        }
        return $a
    }

    # id -> tag for the tags of $list.
    proc ById {list} {
        set out {}
        foreach t $list { dict set out [dict get $t id] $t }
        return $out
    }

    # The removals younger than 180 days, sorted by id: a device away
    # longer than that may bring a tag removed meanwhile back.
    proc PruneRemoved {removed} {
        set floor [expr {[tacky::clock microseconds] - 180 * 86400 * 1000000}]
        set out {}
        foreach id [lsort [dict keys $removed]] {
            if {[dict get $removed $id] >= $floor} { dict set out $id [dict get $removed $id] }
        }
        return $out
    }

    # {stamps removed} of the list $xml, whose tags are $list: each tag's
    # own stamp, $ts (the list's) for one written without (a version before
    # 1.3.0-rc3); the removals it carries.
    method ParseStamps {xml list ts} {
        set node [::tacky::core::xml::parse $xml]
        set given {}
        set removed {}
        foreach child [dict get $node children] {
            switch -- [dict get $child tag] {
                tag {
                    set at [xsearch $child -get @ts]
                    set id [xsearch $child -get @id]
                    if {[string is entier -strict $at] && $at > 0 && ![dict exists $given $id]} {
                        dict set given $id $at
                    }
                }
                removed {
                    set id [xsearch $child -get @id]
                    set at [xsearch $child -get @ts]
                    if {$id ne "" && ![IsBuiltin $id] && [string is entier -strict $at] && $at > 0
                            && (![dict exists $removed $id] || [dict get $removed $id] < $at)} {
                        dict set removed $id $at
                    }
                }
            }
        }
        set stamps {}
        foreach t $list {
            set id [dict get $t id]
            dict set stamps $id [expr {[dict exists $given $id] ? [dict get $given $id] : $ts}]
            dict unset removed $id
        }
        return [list $stamps [PruneRemoved $removed]]
    }

    # The custom list as the item carries it (the module header).
    method Serialize {} {
        return [$self SerializeState $Custom $Stamps $Removed $Gone [list $GoneTs $Switch $SwitchTs]]
    }

    # $extras: {goneTs switch switchTs} (since 1.3.0-rc7) -- a deletion's
    # stamp on its <gone/>, the Workspaces switch as <switch/> once a
    # device set it.
    method SerializeState {custom stamps removed gone {extras {}}} {
        lassign $extras goneTs switch switchTs
        return [::tacky::core::xml::write [j tags -ns $NS {
            foreach k $gone {
                if {[dict exists $goneTs $k]} {
                    j gone -ts [dict get $goneTs $k] -body $k
                } else {
                    j gone -body $k
                }
            }
            if {$switchTs ne "" && $switchTs > 0} {
                j switch -on $switch -ts $switchTs
            }
            dict for {id at} $removed { j removed -id $id -ts $at }
            foreach t $custom {
                set id [dict get $t id]
                set at [expr {[dict exists $stamps $id] ? [dict get $stamps $id] : ""}]
                j tag -id $id -name [dict get $t name] -ts $at {
                    set filter [dict get $t filter]
                    dict for {key value} $filter {
                        if {$key in {chat_accounts exclude_accounts}} continue
                        if {$key in {chats exclude}} {
                            set one [dict get $LIST_KEYS $key]
                            set picks [expr {[dict exists $filter ${one}_accounts]
                                ? [dict get $filter ${one}_accounts] : {}}]
                            foreach v $value {
                                if {[dict exists $picks $v] && [llength [dict get $picks $v]]} {
                                    foreach a [dict get $picks $v] { j $one -acc $a -body $v }
                                } else {
                                    j $one -body $v
                                }
                            }
                        } elseif {[dict exists $LIST_KEYS $key]} {
                            set one [dict get $LIST_KEYS $key]
                            foreach v $value { j $one -body $v }
                        } elseif {$key eq "pins"} {
                            j pins -body [PinWords $value]
                        } elseif {$key eq "room_categories"} {
                            j room_categories -body [RuleWords $value]
                        } elseif {$key in $WORD_KEYS} {
                            j $key -body [join $value " "]
                        } else {
                            j $key -body $value
                        }
                    }
                }
            }
        }]]
    }

    # {gone goneTs switch switchTs} of $xml: the deleted auto keys, the
    # stamps of the deletions that carry one, and the Workspaces switch
    # with its stamp (0 0 when the list has none; since 1.3.0-rc7).
    method ParseExtras {xml} {
        set gone [$self ParseGone $xml]
        set node [::tacky::core::xml::parse $xml]
        set goneTs {}
        set switch 0
        set switchTs 0
        foreach child [dict get $node children] {
            set at [xsearch $child -get @ts]
            if {![string is entier -strict $at] || $at <= 0} continue
            switch -- [dict get $child tag] {
                gone {
                    set k [NormAuto [xsearch $child -get body]]
                    if {$k ni $gone} continue
                    if {![dict exists $goneTs $k] || [dict get $goneTs $k] < $at} {
                        dict set goneTs $k $at
                    }
                }
                switch {
                    if {$at <= $switchTs} continue
                    set switchTs $at
                    set v [xsearch $child -get @on]
                    set switch [expr {[string is boolean -strict $v] && $v ? 1 : 0}]
                }
            }
        }
        return [list $gone $goneTs $switch $switchTs]
    }

    # The deleted auto workspaces $xml names (<gone/> beside the tags).
    method ParseGone {xml} {
        set node [::tacky::core::xml::parse $xml]
        set out {}
        foreach child [dict get $node children] {
            if {[dict get $child tag] ne "gone"} continue
            set k [NormAuto [xsearch $child -get body]]
            if {$k ni [concat {""} default $out]} { lappend out $k }
        }
        return $out
    }

    # The custom list in $xml; an error when it is no <tags/> of ours. A
    # <tag/> with no id, a built-in's id, an id seen before or no name is
    # left out; a criterion is one child element each, <group/> and
    # <account/> gathering into their lists, and a key this version does
    # not know kept as its text (Normalize, lenient).
    method Parse {xml} {
        set node [::tacky::core::xml::parse $xml]
        if {[dict get $node tag] ne "tags" || [dict get $node ns] ne $NS} {
            error "not a tags list"
        }
        set out {}
        set seen {}
        xsearch $node tag -script tagNode {
            set id [xsearch $tagNode -get @id]
            set name [string trim [xsearch $tagNode -get @name]]
            if {$id eq "" || $name eq "" || [IsBuiltin $id] || $id in $seen} continue
            set filter {}
            # chat or exclude -> {jid: accounts}; a chat written once
            # without acc is on every account whatever else names it.
            set picks {chat {} exclude {}}
            set anyAcc {chat {} exclude {}}
            foreach child [dict get $tagNode children] {
                set key [dict get $child tag]
                set value [xsearch $child -get body]
                switch -- $key {
                    group   { dict lappend filter groups $value }
                    account { dict lappend filter accounts $value }
                    chat - exclude {
                        dict lappend filter [expr {$key eq "chat" ? "chats" : "exclude"}] $value
                        set chat [NormChat $value]
                        set acc [xsearch $child -get @acc]
                        if {$acc eq ""} {
                            dict lappend anyAcc $key $chat
                        } else {
                            dict set picks $key $chat [concat \
                                [expr {[dict exists $picks $key $chat] ? [dict get $picks $key $chat] : {}}] \
                                [list $acc]]
                        }
                    }
                    pins    { dict set filter pins [PinsFromWords $value] }
                    room_categories { dict set filter room_categories [RulesFromWords $value] }
                    default { dict set filter $key $value }
                }
            }
            foreach key {chat exclude} {
                set out1 {}
                dict for {chat accs} [dict get $picks $key] {
                    if {$chat ni [dict get $anyAcc $key]} { dict set out1 $chat $accs }
                }
                if {[dict size $out1]} { dict set filter ${key}_accounts $out1 }
            }
            set filter [$self Normalize $filter 0]
            # Default's first name (1.3.0-rc5 development builds) reads as
            # today's when never changed, its stamp still 1: Chats (§3c). A
            # name the user gave it, Default too, is kept.
            if {$name eq "Default" && [xsearch $tagNode -get @ts] eq "1"
                    && [dict exists $filter auto] && [dict get $filter auto] eq "default"} {
                set name $DEFAULT_NAME
            }
            lappend seen $id
            lappend out [dict create id $id name $name filter $filter]
        }
        return $out
    }
}

# tacky_workspaces - the workspaces' API (since 1.3.0-rc1): the tags'
# verbs under the successor's name, one list behind both. The `tags`
# module is deprecated since 1.3.0-rc1 and kept working for older hosts;
# a host written now uses this one (`workspaces <Changed>` is told with
# every `tags <Changed>`).
#   tacky workspaces list | active | select | set | remove | order | match
#                                                       as `tags` takes them
#   tacky workspaces enabled ?-on B?                    -> 0 or 1, the Workspaces switch
#   tacky workspaces migrate ?-remove L? ?-keep L?      -> {removed L kept L}, an older version's own workspaces
#   tacky workspaces sweep                              -> the empty ones removed (tacky_tags Sweep)
#   tacky workspaces pin -id I -acc A -jid J            -> the workspace's pins
#   tacky workspaces unpin -id I -acc A -jid J          -> the workspace's pins
#   tacky workspaces move -id I -acc A -jid J -place N  -> the workspace's pins
# The pins verbs are this module's alone (tacky_tags pinChange; the
# header's "A workspace's pins"). Every verb first has the installation
# keep a workspace at least (Default; the header's "The Default workspace").
tacky::type tacky_workspaces {
    option -owner -readonly yes

    # A host that speaks this module draws workspaces: Default is made
    # and kept (tacky_tags WorkspacesHost, since 1.3.0-rc5).
    method Host {} { $options(-owner) tags WorkspacesHost }

    tackymethod list {args} { $self Host; return [$options(-owner) tags list {*}$args] }
    tackymethod active {args} { $self Host; return [$options(-owner) tags active {*}$args] }
    tackymethod select {args} { $self Host; return [$options(-owner) tags select {*}$args] }
    tackymethod set {args} { $self Host; return [$options(-owner) tags set {*}$args] }
    tackymethod remove {args} { $self Host; return [$options(-owner) tags remove {*}$args] }
    tackymethod order {args} { $self Host; return [$options(-owner) tags order {*}$args] }
    tackymethod match {args} { $self Host; return [$options(-owner) tags match {*}$args] }
    tackymethod enabled {args} { $self Host; return [$options(-owner) tags Switched {*}$args] }
    tackymethod migrate {args} { $self Host; return [$options(-owner) tags Migrate {*}$args] }
    tackymethod sweep {args} {
        $self Host
        if {[llength $args]} { error "workspaces sweep takes no arguments" }
        return [$options(-owner) tags Sweep]
    }
    tackymethod pin {args} { $self Host; return [$options(-owner) tags pinChange pin $args] }
    tackymethod unpin {args} { $self Host; return [$options(-owner) tags pinChange unpin $args] }
    tackymethod move {args} { $self Host; return [$options(-owner) tags pinChange move $args] }
}
