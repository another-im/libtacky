if 0 {
    taco_vcard - manages vcard-temp for the user's own identity.

    Fetches the vCard on connect, caches it, and allows reading/updating
    the NICKNAME field.

    Tacky API:
        tacky vcard nick -acc $acc
            Returns cached nickname (empty string if not yet fetched)
        tacky vcard set_nick -acc $acc -nick $name -command $cb
            Update NICKNAME and republish vCard
            Callback: {*}$cb ok "" | {*}$cb error $msg
        tacky vcard get -acc $acc
            The own vCard's fields as cached: {fn given family nickname
            email tel url org orgunit title role bday desc fetched}; email
            and tel are lists (every EMAIL's USERID, every TEL's NUMBER),
            the rest text; fetched is 0 until the server has answered.
        tacky vcard set_fields -acc $acc ?-email {a ...}? ?-tel {n ...}?
              ?-url U? ?-org O? ?-orgunit U? ?-title T? ?-role R? ?-bday B?
              ?-desc D? -command $cb ?-onerror $ecb?
            Replace the fields given ("" or {} drops one) and publish;
            every field not given, and every element this module does not
            read (ADR, PHOTO, an extension of anyone's), is kept as it was.
            An EMAIL or TEL whose address is kept keeps its TYPE flags; a
            new one is <EMAIL><INTERNET/><USERID/></EMAIL>, <TEL><VOICE/>
            <NUMBER/></TEL>. -command gets the fields as `get` has them.
        tacky vcard set_name -acc $acc -fn $fn -given $g -family $f ?-nickname $n? \
              -command $cb ?-onerror $ecb?
            Publish FN, N/GIVEN, N/FAMILY (and NICKNAME) -- what the profile
            screen does when the person agrees to be listed in the directory
            (docs/discovery.md). Every other field is preserved. -command gets
            the new {fn given family nickname} dict.
        tacky vcard clear_name -acc $acc -command $cb ?-onerror $ecb?
            Drop FN, N and NICKNAME: unlisted again, the photo stays.
        tacky vcard fetch -acc $acc -jid $jid -command $cb ?-onerror $ecb?
            Another JID's fields, as `get` has them without fetched, all
            empty for a vCard that is not there. What the subscription
            request card shows before anyone accepts.

    Internal (caller is taco_avatar, XEP-0398 legacy-compat mirror):
        $client vcard set_photo -type $mime -data $bytes ?-command $cb?
            Replace or add PHOTO and republish.
        $client vcard clear_photo ?-command $cb?
            Drop PHOTO and republish.

    Our photo's XEP-0153 hash: whenever the own vCard is read or written,
    the SHA-1 of its PHOTO's BINVAL ("" for none) goes to the presence
    module (presence ownPhoto), whose presence carries it.

    Events:
        tacky listen vcard <Update> -acc ...
}

package require sha1

snit::type taco_vcard {

    variable client
    variable CachedVCard ""

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
    }

    destructor {
        catch {$client bus unsubscribe $self}
    }

    method OnReady {args} {
        $self Fetch
    }

    method OnDisconnect {args} {
        set CachedVCard ""
    }

    # Return cached nickname.
    tackymethod nick {args} {
        if {$CachedVCard eq ""} {return ""}
        xsearch $CachedVCard NICKNAME -get body
    }

    # Update NICKNAME and republish the full vCard.
    method set_nick {args} {
        array set opts {-command ""}
        array set opts $args
        if {$CachedVCard eq ""} {
            $self Fetch [mymethod DoSetNick $opts(-nick) $opts(-command)] \
                [$self StatusError $opts(-command)]
        } else {
            $self DoSetNick $opts(-nick) $opts(-command)
        }
    }

    method DoSetNick {nick command args} {
        # Replace or add NICKNAME child
        set children [dict get $CachedVCard children]
        set newChildren {}
        set found 0
        foreach child $children {
            if {[dict get $child tag] eq "NICKNAME"} {
                dict set child body $nick
                set found 1
            }
            lappend newChildren $child
        }
        if {!$found} {
            lappend newChildren [j NICKNAME -body $nick]
        }
        dict set CachedVCard children $newChildren

        $client iq request -type set \
            -payload $CachedVCard \
            -command [mymethod OnPublishResult $command]
    }

    # -- the name fields (docs/discovery.md) ---------------------------------

    # {fn given family nickname} read off one vCard node.
    proc NameFields {vcard} {
        if {$vcard eq ""} {
            return [dict create fn "" given "" family "" nickname ""]
        }
        dict create \
            fn [string trim [xsearch $vcard FN -get body]] \
            given [string trim [xsearch $vcard N GIVEN -get body]] \
            family [string trim [xsearch $vcard N FAMILY -get body]] \
            nickname [string trim [xsearch $vcard NICKNAME -get body]]
    }

    # -- the other common fields (XEP-0054) -----------------------------------

    # field -> the element path it is read from and written to. email and
    # tel are lists, one element each.
    typevariable TextFields {
        url     {URL}
        org     {ORG ORGNAME}
        orgunit {ORG ORGUNIT}
        title   {TITLE}
        role    {ROLE}
        bday    {BDAY}
        desc    {DESC}
    }

    # Every field `get` and `fetch` answer, read off one vCard node.
    proc CardFields {vcard} {
        set out [NameFields $vcard]
        set emails {}
        set tels {}
        if {$vcard ne ""} {
            foreach e [xsearch $vcard EMAIL] {
                set a [string trim [xsearch $e USERID -get body]]
                if {$a ne ""} { lappend emails $a }
            }
            foreach t [xsearch $vcard TEL] {
                set n [string trim [xsearch $t NUMBER -get body]]
                if {$n ne ""} { lappend tels $n }
            }
        }
        dict set out email $emails
        dict set out tel $tels
        foreach {field path} $::taco_vcard::TextFields {
            set v ""
            if {$vcard ne ""} { set v [string trim [xsearch $vcard {*}$path -get body]] }
            dict set out $field $v
        }
        return $out
    }

    method set_fields {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set given {}
        foreach field [concat email tel [dict keys $TextFields]] {
            if {[dict exists $args -$field]} { dict set given $field [dict get $args -$field] }
        }
        if {$CachedVCard eq ""} {
            $self Fetch [mymethod DoSetFields $given $opts(-command) $opts(-onerror)] \
                $opts(-onerror)
        } else {
            $self DoSetFields $given $opts(-command) $opts(-onerror)
        }
    }

    method DoSetFields {given command onerror args} {
        set children [dict get $CachedVCard children]
        foreach {field value} $given {
            switch -- $field {
                email { set children [ReplaceList $children EMAIL USERID INTERNET $value] }
                tel   { set children [ReplaceList $children TEL NUMBER VOICE $value] }
                default {
                    set children [ReplaceText $children \
                        [dict get $TextFields $field] [string trim $value]]
                }
            }
        }
        dict set CachedVCard children $children
        $client iq request -type set \
            -payload $CachedVCard \
            -command [mymethod OnFieldsResult $command $onerror]
    }

    # EMAIL/TEL: one element per value, in the order given; an element whose
    # value stays is kept whole (its TYPE flags with it), a new one gets
    # $flag. Where the first of them stood is where the list goes.
    proc ReplaceList {children tag inner flag values} {
        set old {}
        set at -1
        set rest {}
        foreach c_ $children {
            if {[dict get $c_ tag] eq $tag} {
                if {$at < 0} { set at [llength $rest] }
                dict set old [string trim [xsearch $c_ $inner -get body]] $c_
                continue
            }
            lappend rest $c_
        }
        set new {}
        foreach v $values {
            set v [string trim $v]
            if {$v eq ""} continue
            if {[dict exists $old $v]} {
                lappend new [dict get $old $v]
            } else {
                lappend new [j $tag { j $flag; j $inner -body $v }]
            }
        }
        if {$at < 0} { set at [llength $rest] }
        return [linsert $rest $at {*}$new]
    }

    # A text field at $path (one element, or ORG's child): set in place,
    # added when missing, dropped when empty (ORG going too once it holds
    # nothing).
    proc ReplaceText {children path value} {
        set top [lindex $path 0]
        set sub [lindex $path 1]
        set out {}
        set done 0
        foreach c_ $children {
            if {[dict get $c_ tag] ne $top} { lappend out $c_; continue }
            if {$sub eq ""} {
                if {$value ne "" && !$done} {
                    dict set c_ body $value
                    dict set c_ children {}
                    lappend out $c_
                }
                set done 1
                continue
            }
            set kids {}
            foreach k [dict get $c_ children] {
                if {[dict get $k tag] eq $sub} {
                    if {$value ne "" && !$done} { dict set k body $value; lappend kids $k }
                    set done 1
                    continue
                }
                lappend kids $k
            }
            if {!$done && $value ne ""} { lappend kids [j $sub -body $value]; set done 1 }
            if {[llength $kids]} { lappend out [dict replace $c_ children $kids] }
        }
        if {!$done && $value ne ""} {
            if {$sub eq ""} {
                lappend out [j $top -body $value]
            } else {
                lappend out [j $top { j $sub -body $value }]
            }
        }
        return $out
    }

    method OnFieldsResult {command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "result"} {
            $client emit vcard <Update>
            $self AnnouncePhoto
            if {$command ne ""} { {*}$command [CardFields $CachedVCard] }
            return
        }
        # The server refused: the cache must not claim what was not published.
        set CachedVCard ""
        if {$onerror ne ""} { {*}$onerror [ErrorText [stanza_error $stanza]] }
    }

    # XEP-0153: our photo's hash, for our presence.
    method AnnouncePhoto {} {
        if {$CachedVCard eq ""} return
        set hash ""
        set b64 [string map {\n "" \r "" " " "" \t ""} \
            [xsearch $CachedVCard PHOTO BINVAL -get body]]
        if {$b64 ne "" && ![catch {binary decode base64 $b64} raw]} {
            set hash [::sha1::sha1 -hex $raw]
        }
        catch {$client presence ownPhoto $hash}
    }

    tackymethod get {args} {
        set fields [CardFields $CachedVCard]
        dict set fields fetched [expr {$CachedVCard ne ""}]
        return $fields
    }

    method set_name {args} {
        array set opts {-fn "" -given "" -family "" -nickname "" -command "" -onerror ""}
        array set opts $args
        set fields [dict create fn $opts(-fn) given $opts(-given) \
            family $opts(-family) nickname $opts(-nickname)]
        if {$CachedVCard eq ""} {
            $self Fetch [mymethod DoSetName $fields $opts(-command) $opts(-onerror)] \
                $opts(-onerror)
        } else {
            $self DoSetName $fields $opts(-command) $opts(-onerror)
        }
    }

    method clear_name {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        $self set_name -command $opts(-command) -onerror $opts(-onerror)
    }

    method DoSetName {fields command onerror args} {
        # FN, N and NICKNAME are replaced as a set; everything else -- PHOTO
        # above all -- is kept where it was.
        set newChildren {}
        foreach child [dict get $CachedVCard children] {
            if {[dict get $child tag] in {FN N NICKNAME}} continue
            lappend newChildren $child
        }
        dict with fields {
            if {$fn ne ""} { lappend newChildren [j FN -body $fn] }
            if {$given ne "" || $family ne ""} {
                lappend newChildren [j N {
                    if {$family ne ""} { j FAMILY -body $family }
                    if {$given ne ""} { j GIVEN -body $given }
                }]
            }
            if {$nickname ne ""} { lappend newChildren [j NICKNAME -body $nickname] }
        }
        dict set CachedVCard children $newChildren
        $client iq request -type set \
            -payload $CachedVCard \
            -command [mymethod OnNameResult $fields $command $onerror]
    }

    method OnNameResult {fields command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "result"} {
            $client emit vcard <Update>
            $self AnnouncePhoto
            if {$command ne ""} { {*}$command $fields }
            return
        }
        # The server refused: the cache must not claim what was not published.
        set CachedVCard ""
        if {$onerror ne ""} { {*}$onerror [ErrorText [stanza_error $stanza]] }
    }

    method fetch {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set target [jid bare [dict get $args -jid]]
        $client iq request -type get -to $target \
            -payload [j vCard -ns vcard-temp] \
            -command [mymethod OnFetchOther $opts(-command) $opts(-onerror)]
    }

    method OnFetchOther {command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            set err [stanza_error $stanza]
            # No vCard at all is an empty answer, not a failure: the person
            # has published nothing, which is a thing the caller shows.
            if {[dict get $err condition] in {item-not-found service-unavailable}} {
                if {$command ne ""} { {*}$command [CardFields ""] }
                return
            }
            set errText [dict get $err text]
            if {$errText eq ""} { set errText [dict get $err condition] }
            if {$onerror ne ""} { {*}$onerror $errText }
            return
        }
        set vcards [xsearch $stanza vCard]
        set fields [CardFields [expr {[llength $vcards] ? [lindex $vcards 0] : ""}]]
        if {$command ne ""} { {*}$command $fields }
    }

    # XEP-0398 legacy-compat mirror: taco_avatar calls this after a PEP
    # avatar publish when the server does not advertise
    # urn:xmpp:pep-vcard-conversion:0, so contacts on vcard-temp-only
    # clients still see the current photo. -data "" clears it (also used
    # by clear_photo below).
    method set_photo {args} {
        array set opts {-type image/png -data "" -command ""}
        array set opts $args
        if {$CachedVCard eq ""} {
            $self Fetch [mymethod DoSetPhoto $opts(-type) $opts(-data) $opts(-command)] \
                [$self StatusError $opts(-command)]
        } else {
            $self DoSetPhoto $opts(-type) $opts(-data) $opts(-command)
        }
    }

    method clear_photo {args} {
        array set opts {-command ""}
        array set opts $args
        $self set_photo -data "" -command $opts(-command)
    }

    # snit reserves "type" as a magic method-arglist name, so the MIME
    # type parameter here is mimeType, not type.
    method DoSetPhoto {mimeType rawData command} {
        # Replace or drop the PHOTO child; every other field is preserved.
        set children [dict get $CachedVCard children]
        set newChildren {}
        foreach child $children {
            if {[dict get $child tag] eq "PHOTO"} continue
            lappend newChildren $child
        }
        if {$rawData ne ""} {
            set base64Data [binary encode base64 -maxlen 0 $rawData]
            lappend newChildren [j PHOTO {
                j TYPE -body $mimeType
                j BINVAL -body $base64Data
            }]
        }
        dict set CachedVCard children $newChildren

        $client iq request -type set \
            -payload $CachedVCard \
            -command [mymethod OnPublishResult $command]
    }

    # The -onerror form of a `{*}$cb ok|error $msg` callback, "" for none.
    method StatusError {command} {
        if {$command eq ""} { return "" }
        return [list {*}$command error]
    }

    # Every change republishes the whole vCard, so it starts from the one on
    # the server: $onerror (given the error text) runs instead of $command
    # when that cannot be read.
    method Fetch {{command ""} {onerror ""}} {
        $client iq request \
            -to [jid bare [$client cget -jid]] \
            -payload [j vCard -ns vcard-temp] \
            -command [mymethod OnFetchResult $command $onerror]
    }

    method OnFetchResult {command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            # Only item-not-found says there is no vCard.  A timeout or any
            # other refusal says nothing about what the server holds, and
            # publishing over it from an empty one would erase FN, N, EMAIL
            # and PHOTO: the change fails and the cache stays unfetched.
            set err [stanza_error $stanza]
            if {[dict get $err condition] ne "item-not-found"} {
                $client emit vcard <Update>
                if {$onerror ne ""} { {*}$onerror [ErrorText $err] }
                return
            }
            set CachedVCard [j vCard -ns vcard-temp]
        } else {
            set vcards [xsearch $stanza vCard]
            if {[llength $vcards] > 0} {
                set CachedVCard [lindex $vcards 0]
            } else {
                set CachedVCard [j vCard -ns vcard-temp]
            }
        }
        $client emit vcard <Update>
        $self AnnouncePhoto
        if {$command ne ""} {
            {*}$command
        }
    }

    method OnPublishResult {command stanza} {
        set type_ [xsearch $stanza -get @type]
        if {$type_ eq "result"} {
            $client emit vcard <Update>
            $self AnnouncePhoto
            if {$command ne ""} { {*}$command ok "" }
        } else {
            # The cache already holds the change the server refused; the next
            # one starts again from what the server has.
            set CachedVCard ""
            if {$command ne ""} { {*}$command error [ErrorText [stanza_error $stanza]] }
        }
    }

    # The text of a stanza_error dict: the server's words, else the condition.
    proc ErrorText {err} {
        set errText [dict get $err text]
        if {$errText eq ""} {
            set errText [dict get $err condition]
            if {$errText eq "unknown"} { set errText "vCard update failed" }
        }
        return $errText
    }
}
