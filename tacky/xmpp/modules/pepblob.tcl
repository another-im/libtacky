# tacky_pep_blob - a picture published on PEP as XEP-0084 publishes an
# avatar: its bytes an item of a data node under their SHA-1, a metadata
# item elsewhere naming them. What the cover (cover.tcl) and the profile
# style's wallpaper (profilestyle.tcl) share: which JIDs the host shows
# (`visible`, our own always), a picture announced for a JID not shown
# parked until it is, the bytes fetched, checked against their hash and
# kept per hash (module state DATA-MODULE) while some JID's row names
# them, and a fetch cut by a disconnect asked again at <Ready>. Each
# module keeps its own metadata: how it is read, published and stored
# (module state META-MODULE, a dict per JID).
#
#   tacky_pep_blob NAME -client C -data-node NODE -data-module MOD
#           -meta-module MOD -max-bytes N -label WORD -hash-of CMD
#           -updated CMD
#       -hash-of {*}CMD META     -> the hash a JID's stored row names, ""
#                                  for none (META "" too)
#       -updated {*}CMD JID      JID's picture (or the look naming it)
#                                  changed or came in: the module's <Update>
#       -label                   the picture's word in the log ("cover")
#   $b visible JID / invisible JID   the host shows JID or no longer does
#   $b isVisible JID          -> 1 when shown, or our own
#   $b take JID HASH ?EARLY?  JID's row now names HASH ("" none): told at
#                             once when held (or none), fetched when shown
#                             (told first too with EARLY 1), else parked
#   $b forget JID             JID has no picture: nothing parked for it
#   $b bytes HASH             -> the bytes kept under HASH, "" when none
#   $b has HASH               -> 1 when they are kept
#   $b putOp HASH DATA        -> the store op keeping DATA under HASH
#   $b release OLD ?NEW?      OLD's bytes dropped unless a row names them

tacky::type tacky_pep_blob {
    option -client -readonly yes
    option -data-node -readonly yes
    option -data-module -readonly yes
    option -meta-module -readonly yes
    option -max-bytes -readonly yes
    option -label -readonly yes
    option -hash-of -readonly yes
    option -updated -readonly yes

    variable client
    variable VisibleJids {}
    # JID -> hash announced while the JID was not shown: fetched on its
    # next `visible`.
    variable Parked {}
    # {jid hash} -> 1 for a data fetch on its way.
    variable DataAsked {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self <Ready> [mymethod OnReady]
    }

    destructor {
        catch {$client bus unsubscribe $self}
    }

    # The marks survive: they are what the host shows, not the session's.
    method OnDisconnect {args} {
        set Parked {}
        set DataAsked {}
    }

    # A visible JID (our own included) whose row names bytes nothing holds
    # -- a fetch cut by the disconnect -- is asked again.
    method OnReady {args} {
        set jids [dict keys $VisibleJids]
        lappend jids [$client bare]
        foreach jid [lsort -unique $jids] {
            set hash [$self HashOf $jid]
            if {$hash ne "" && ![$self has $hash]} { $self FetchData $jid $hash }
        }
    }

    method Meta {jid} {
        [$client store] module_get_text [$client account_id] $options(-meta-module) $jid
    }

    method HashOf {jid} {
        {*}$options(-hash-of) [$self Meta $jid]
    }

    method visible {jid} {
        dict set VisibleJids $jid 1
        if {[dict exists $Parked $jid]} {
            set hash [dict get $Parked $jid]
            dict unset Parked $jid
            $self FetchData $jid $hash
            return
        }
        if {[$self Meta $jid] eq ""} return
        set hash [$self HashOf $jid]
        if {$hash eq "" || [$self has $hash]} {
            {*}$options(-updated) $jid
        } else {
            $self FetchData $jid $hash
        }
    }

    method invisible {jid} {
        dict unset VisibleJids $jid
    }

    method isVisible {jid} {
        expr {[dict exists $VisibleJids $jid] || $jid eq [$client bare]}
    }

    method take {jid hash {early 0}} {
        if {$hash eq "" || [$self has $hash]} {
            dict unset Parked $jid
            {*}$options(-updated) $jid
        } elseif {[$self isVisible $jid]} {
            if {$early} { {*}$options(-updated) $jid }
            $self FetchData $jid $hash
        } else {
            dict set Parked $jid $hash
        }
    }

    method forget {jid} {
        dict unset Parked $jid
    }

    method FetchData {jid hash} {
        if {[dict exists $DataAsked [list $jid $hash]]} return
        dict set DataAsked [list $jid $hash] 1
        set node $options(-data-node)
        $client iq request -to $jid -payload \
            [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node $node { j item -id $hash }
            }] -command [mymethod OnDataResult $jid $hash]
    }

    method OnDataResult {jid hash stanza} {
        dict unset DataAsked [list $jid $hash]
        if {[xsearch $stanza -get @type] eq "error"} return
        set max $options(-max-bytes)
        set what "$jid's $options(-label)"
        set b64 [xsearch $stanza pubsub items item data -ns $options(-data-node) -get body]
        if {$b64 eq ""} return
        set b64 [string map {\n "" \r "" " " "" \t ""} $b64]
        if {[string length $b64] > ($max + 2) / 3 * 4} {
            jlog error "Dropping $what: over the $max byte cap"
            return
        }
        if {[catch {binary decode base64 -strict $b64} data] || $data eq ""} {
            jlog error "Dropping $what: not base64"
            return
        }
        # Stored under the hash, shared by every JID naming it: bytes that
        # are not that image are nobody's.
        if {[::sha1::sha1 -hex $data] ne $hash} {
            jlog error "Dropping $what: not the image $hash"
            return
        }
        # The row may have moved on while this was asked.
        if {[$self HashOf $jid] ne $hash} return
        [$client store] commit [list [$self putOp $hash $data]]
        {*}$options(-updated) $jid
    }

    # ---- the bytes ----

    method bytes {hash} {
        [$client store] module_get [$client account_id] $options(-data-module) $hash
    }

    method has {hash} {
        expr {[$self bytes $hash] ne ""}
    }

    # The store op keeping $data under $hash, for a commit of the module's.
    method putOp {hash data} {
        ::tacky::core::storage::op_module_put [$client account_id] $options(-data-module) $hash $data
    }

    method release {old {new ""}} {
        if {$old eq "" || $old eq $new} return
        foreach {key value} [[$client store] module_prefix [$client account_id] $options(-meta-module)] {
            if {[{*}$options(-hash-of) [encoding convertfrom utf-8 $value]] eq $old} return
        }
        [$client store] commit [list \
            [::tacky::core::storage::op_module_delete [$client account_id] $options(-data-module) $old]]
    }
}
