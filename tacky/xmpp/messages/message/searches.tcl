if 0 {
    tacky_message_searches - a search of the messages, in the store and by
    the archive (XEP-0431): the message module's part `searches`.

    The face:
      ingest CHAT RESULT   an archive's page of hits, stored; their rows
    and of the API search.

    The store's search is a match over the bodies already here, and the only
    one that sees what came sealed, which the server holds as ciphertext. The
    archive's hits are stored too, each an island: nothing is known of what
    is around it, so it gets a hole on either side and paging across it asks
    the archive again. A hit stored already is answered as it stands.

    Asked of the module: IngestMamBatch, FlushRuns, EmitTail, unreadspans
    storedSpan, strangers withheld; pages tagged and tagLive; NoSession,
    ArchiveErrorText.
}

tacky::type tacky_message_searches {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    # search ?-chat $jid? -query "text" ?-source local|remote|both? ?-limit 20?
    #        ?-before $ts ?-before_chat_jid $jid?? ?-before_id $id?
    #        ?-field $var? ?-tag $tag? -command $cb ?-onerror $cb?
    #
    # The callback gets a dict: messages, complete, last, last_chat_jid,
    # last_id. No -chat is every chat of the account, of the store alone, as
    # an archive's query is of one archive: another source is refused.
    #   local    the store (the default), paged by -before, a timestamp,
    #            exclusive; with no -chat by the pair -before and
    #            -before_chat_jid
    #   remote   the archive, paged by -before_id. One that has no full text
    #            fails, rather than answering without the term
    #   both     the archive for what it adds to the store, then the store's
    #            answer, so one rule matched it all; the store alone where the
    #            archive cannot, and for a page after the first, which walks a
    #            result set already fetched
    # While the host says there is no network, `both` is `local`, and `remote`
    # fails at once rather than wait for a session.
    method search {args} {
        array set opts {-limit 20 -tag "" -field "" -source local -chat ""
            -before "" -before_chat_jid "" -before_id "" -onerror ""}
        array set opts $args
        set chatJid $opts(-chat)
        set source $opts(-source)
        set query $opts(-query)
        set callback $opts(-command)
        if {$chatJid eq "" && $source ne "local"} { error "search: -source \"$source\" needs a -chat" }
        $self CheckCursor $source $chatJid $opts(-before) $opts(-before_chat_jid) $opts(-before_id)

        lassign [$message pages tagged $opts(-tag) $callback \
            [tacky_onerror $client message search $callback $opts(-onerror)]] callback onerror

        set offline [$message NoSession]
        if {$source eq "both" && ($offline || $opts(-before) ne "")} { set source local }
        switch -exact -- $source {
            local { $self Local $chatJid $query $opts(-limit) $opts(-before) $opts(-before_chat_jid) $callback }
            both {
                set callback [$client mam telling $callback]
                $self Remote $chatJid $query $opts(-limit) "" $opts(-field) \
                    [$client mam answering [mymethod OnBoth $chatJid $query $opts(-limit) $opts(-tag) $callback] $onerror]
            }
            remote {
                if {$offline} {
                    if {$onerror ne ""} { {*}$onerror [NotConnected] }
                    return
                }
                set callback [$client mam telling $callback]
                set onerror [$client mam telling $onerror]
                $self Remote $chatJid $query $opts(-limit) $opts(-before_id) $opts(-field) \
                    [$client mam answering [mymethod OnRemote $chatJid $query $opts(-tag) $callback $onerror] $onerror]
            }
            default { error "search: unknown -source \"$source\"" }
        }
    }

    # A store cursor read as an archive's would page nothing rather than
    # fail: SQLite ranks INTEGER below TEXT, so `timestamp < $id` matches
    # every row.
    method CheckCursor {source chatJid before beforeChat beforeId} {
        set wrong [if {$source eq "remote"} {
            if {$before ne "" || $beforeChat ne ""} { string cat "-source \"remote\" pages with -before_id" }
        } elseif {$beforeId ne ""} {
            string cat "-before_id needs -source \"remote\""
        } elseif {$before ne "" && ![string is entier -strict $before]} {
            string cat "-before is a timestamp, got \"$before\""
        } elseif {$chatJid ne ""} {
            if {$beforeChat ne ""} { string cat "-before_chat_jid belongs to a search with no -chat" }
        } elseif {($before eq "") != ($beforeChat eq "")} {
            string cat "an account-wide cursor is -before and -before_chat_jid together"
        }]
        if {$wrong ne ""} { error "search: $wrong" }
    }

    # === The store ===

    method Local {chatJid query limit before beforeChat callback} {
        set cursor $before
        if {$chatJid eq "" && $before ne ""} { set cursor [list $before $beforeChat] }
        set rows [$store search $chatJid $query -limit $limit -before $cursor]
        set last ""
        set lastChat ""
        if {[llength $rows]} {
            set last [dict get [lindex $rows end] timestamp]
            if {$chatJid eq ""} { set lastChat [dict get [lindex $rows end] chat_jid] }
        }
        {*}$callback [dict create messages [$self Matched $rows $query] \
            complete [expr {[llength $rows] < $limit}] \
            last $last last_chat_jid $lastChat last_id ""]
    }

    # Where each hit matched, so that no host matches a second time by rules
    # of its own. Offsets are into what the row shows, the body as sent or a
    # caption: a match in what is not drawn (an attachment's address, a stem
    # the archive matched by) has none rather than a wrong one.
    method Matched {rows query} {
        lmap row $rows {
            if {[dict exists $row content]} {
                set shown [expr {[dict get $row content type] eq "media" ? "caption" : "body"}]
                dict set row content matches [search_match_ranges [dict get $row content $shown] $query]
            }
            set row
        }
    }

    # === The archive ===

    # An empty $before is RSM's "newest page", not an absent cursor.
    method Remote {chatJid query limit before field callback} {
        $client mam queryChat $chatJid -fulltext $query -max $limit -before $before \
            {*}[if {$field ne ""} { list -field-var $field }] -command $callback
    }

    method OnBoth {chatJid query limit tag callback result} {
        if {![$message pages tagLive $tag]} return
        if {![dict exists $result error]} { $self ingest $chatJid $result }
        $self Local $chatJid $query $limit "" "" $callback
    }

    # A search the caller cancelled was answered by the cancel: nothing more,
    # an error included.
    method OnRemote {chatJid query tag callback onerror result} {
        if {![$message pages tagLive $tag]} return
        if {[dict exists $result error]} {
            if {$onerror eq ""} return
            set condition [dict getdef $result error_condition ""]
            {*}$onerror [if {$condition eq "fulltext-unsupported"} {
                string cat "This server cannot search its archive"
            } else {
                $message ArchiveErrorText $condition
            }]
            return
        }
        set rows [$self ingest $chatJid $result]
        {*}$callback [dict create messages [$self Matched $rows $query] \
            complete [dict get $result complete] \
            last "" last_chat_jid "" last_id [dict get $result last]]
    }

    # Read as any page of the archive is (ahead of its turn while a catch-up
    # is under way). The rows come in the archive's order; a hit left sealed
    # is its placeholder, one with nothing to show is none.
    method ingest {chatJid result} {
        if {[$message strangers withheld $chatJid $result]} { return {} }
        lassign [$message IngestMamBatch $chatJid $result] parsed fresh
        if {[llength $fresh]} {
            set inserted [dict get [$store store $fresh] inserted]
            $message FlushRuns
            foreach ts $inserted {
                foreach side {older newer} { $store hole add $chatJid $side $ts }
            }
            $message ReadByOwn $chatJid $inserted
            if {[llength $inserted]} { $message EmitTail $chatJid }
        }
        concat {*}[lmap at [$message unreadspans storedSpan $chatJid $parsed] {
            $store get ids $chatJid [list [dict get $at timestamp]]
        }]
    }
}
# The message module's own procs by their bare names.
namespace eval ::tacky_message_searches { namespace path [list ::tacky_message {*}[namespace path]] }
