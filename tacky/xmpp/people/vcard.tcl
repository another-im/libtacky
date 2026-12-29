if 0 {
    tacky_vcard - profiles: XEP-0292 vCard4 over PEP and XEP-0054
    vcard-temp, read and written as one profile (since 1.1.7), and our own
    vcard-temp identity (name, nick, photo) as before.

    The profile (docs/modules/vcard.md has the field mapping and the
    rules; ::tacky::vcardmap below is the mapping):
        tacky vcard get -acc $acc ?-jid $jid? ?-cached 0|1?
            No -jid: our own profile as held, no request (the reply keeps
            every field it had before 1.1.7, `fetched` among them). A JID
            (ours included): its vCard4 item (PEP node urn:xmpp:vcard4, at
            most one item) and its vcard-temp asked at once, stored and
            merged: vCard4 wins whole when there is an item, vcard-temp
            filling only the name fields it lacks; no item, vcard-temp is
            the profile. -cached 1 answers the stored one, nothing sent.
        tacky vcard set -acc $acc ?-fn ..? ?-email {..}? ... ?-access contacts|public?
            Replace the fields given on both cards and publish: the vCard4
            item first (access_model presence or open), then vcard-temp as
            its mirror -- whole when public, FN, N and NICKNAME alone when
            contacts -- unless the server converts (XEP-0398). Every field
            not given, and every element not mapped, is kept.
        tacky vcard visibility -acc $acc
            -> contacts, basic or public (since 1.2.1): who sees our
            profile. Never chosen, it is the vCard4 access read off the
            node (public, else contacts).
        tacky vcard set_visibility -acc $acc -level contacts|basic|public
            The three-way choice of modern XMPP (XEP-0222 access models):
            contacts only; the picture and the nickname public, the rest
            for contacts; everything public. The avatar's two nodes and the
            nick's go to access_model open (basic, public) or presence
            (contacts), node by node (a node not there yet is skipped, and
            later publishes carry the choice), and the vCard4 item is
            published again at public or contacts with its vcard-temp
            mirror. Kept per account.
        tacky listen vcard <Changed> -acc ... -jid $bare
            A profile we hold changed: a vCard4 event (urn:xmpp:vcard4+notify
            is in our caps), a `get` that found it different, our own
            `set`, or a contact's vcard-temp asked again after its
            presence's XEP-0153 photo hash moved.
    Stored per account in pep_items (publisher, node urn:xmpp:vcard4 or
    vcard-temp, item `current`; our own access choice as item `access`),
    slimmed of PHOTO and other binary properties.

    The vcard-temp methods below predate the profile and still work on
    vcard-temp; set_name, set_nick and set_fields carry their change into
    our vCard4 item too when there is one.

    Fetches the vCard on connect, caches it, and allows reading/updating
    the NICKNAME field.

    Tacky API:
        tacky vcard nick -acc $acc
            Returns cached nickname (empty string if not yet fetched)
        tacky vcard set_nick -acc $acc -nick $name -command $cb ?-onerror $ecb?
            Update NICKNAME and republish vCard. -command gets "", -onerror
            the error text.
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
            screen does when the person agrees to be listed in the directory.
            Every other field is preserved. -command gets
            the new {fn given family nickname} dict.
        tacky vcard clear_name -acc $acc -command $cb ?-onerror $ecb?
            Drop FN, N and NICKNAME: unlisted again, the photo stays.
        tacky vcard fetch -acc $acc -jid $jid -command $cb ?-onerror $ecb?
            Another JID's fields, as `get` has them without fetched, all
            empty for a vCard that is not there. What the subscription
            request card shows before anyone accepts.

    Internal (caller is tacky_avatar, XEP-0398 legacy-compat mirror):
        $client vcard set_photo -type $mime -data $bytes ?-command $cb? ?-onerror $ecb?
            Replace or add PHOTO and republish.
        $client vcard clear_photo ?-command $cb? ?-onerror $ecb?
            Drop PHOTO and republish.
        $client vcard reread
            Read our vcard-temp again, after a server that converts
            (XEP-0398) wrote our new PEP avatar into its PHOTO: the cache
            and our presence's XEP-0153 hash follow it.

    Our photo's XEP-0153 hash: whenever the own vCard is read or written,
    the SHA-1 of its PHOTO's BINVAL ("" for none) goes to the presence
    module (presence ownPhoto), whose presence carries it.

    Events:
        tacky listen vcard <Update> -acc ...
}

# -- the profile: XEP-0292 vCard4 and XEP-0054 vcard-temp, one shape --------
#
# ::tacky::vcardmap holds the pure half of the module: no client, no store.
# A profile is a dict of the fields below, every one present, the text ones
# "" and the list ones {} when the card lacks them (docs/modules/vcard.md
# has the mapping table this code is):
#
#   field     vCard4 (urn:ietf:params:xml:ns:vcard-4.0)   vcard-temp
#   fn        fn/text                                     FN
#   given     n/given                                     N/GIVEN
#   family    n/surname                                   N/FAMILY
#   nickname  nickname/text                               NICKNAME
#   email     email/text, each                            EMAIL/USERID, each
#   tel       tel/uri (tel:) or tel/text, each            TEL/NUMBER, each
#   urls      url/uri, each                               URL, each
#   impp      impp/uri, each                              JABBERID (xmpp: only)
#   org       org/text[1]                                 ORG/ORGNAME
#   orgunit   org/text[2..]                               ORG/ORGUNIT
#   title     title/text                                  TITLE
#   role      role/text                                   ROLE
#   bday      bday/date (or date-and-or-time, text)       BDAY
#   desc      note/text                                   DESC
#   tz        tz/text, tz/utc-offset or tz/uri            TZ
#   pronouns  pronouns/text (RFC 9554)                    -- (none)
#   street    adr/street                                  ADR/STREET
#   locality  adr/locality                                ADR/LOCALITY
#   region    adr/region                                  ADR/REGION
#   postcode  adr/code                                    ADR/PCODE
#   country   adr/country                                 ADR/CTRY
#
# plus `url`, the first of urls, which the profile carried alone before
# 1.1.7. Writing replaces only the elements of the fields given: every
# other element of either card (PHOTO, a property this table lacks, an
# extension of anyone's) is kept as it was, and an EMAIL, TEL, URL or IMPP
# whose value stays keeps its element whole, parameters and TYPE flags
# with it.

namespace eval ::tacky::vcardmap {
    variable NS4 urn:ietf:params:xml:ns:vcard-4.0
    variable NODE urn:xmpp:vcard4
    # The text fields, then the list ones.
    variable TEXT {fn given family nickname org orgunit title role bday desc
        tz pronouns street locality region postcode country}
    variable LISTS {email tel urls impp}
    # The fields only the address holds, in vCard4's order of them.
    variable ADR {street locality region postcode country}
    # A peer's card is shown, not stored whole: a text field is cut at
    # MaxText characters (desc at MaxNote) and a list at MaxList entries.
    variable MaxText 1024
    variable MaxNote 8192
    variable MaxList 20
    # A text-valued vCard4 property: the first of these children holds it.
    variable VALUE_TAGS {text uri date date-time date-and-or-time timestamp
        utc-offset language-tag integer float boolean}
    # What a stored copy leaves out: the photo is the avatar module's, and
    # nothing binary is kept twice.
    variable BULKY4 {photo logo sound key}
    variable BULKY_TEMP {PHOTO LOGO SOUND KEY}
}

# An empty profile: every field, none filled.
proc ::tacky::vcardmap::empty {} {
    variable TEXT
    variable LISTS
    set p {}
    foreach f $TEXT { dict set p $f "" }
    foreach f $LISTS { dict set p $f {} }
    dict set p url ""
    return $p
}

# A node of the shape `j` builds, for the procs below that build without it.
proc ::tacky::vcardmap::Node {tag {body ""} {children {}} {ns ""}} {
    dict create tag $tag body $body tail "" children $children ns $ns attrs {}
}

# One line of text from a peer: controls and the invisible format
# characters that could reverse or hide what a profile shows taken out
# (tacky_nick CleanCarried's set), cut at $max. A note keeps its newlines.
proc ::tacky::vcardmap::Clean {value {max ""} {multiline 0}} {
    variable MaxText
    if {$max eq ""} { set max $MaxText }
    if {$multiline} {
        set value [string map {\r\n \n \r \n} $value]
        set value [regsub -all {[\x00-\x09\x0b-\x1f\x7f-\x9f]+} $value " "]
    } else {
        set value [regsub -all {[\x00-\x1f\x7f-\x9f]+} $value " "]
    }
    set value [regsub -all {[­؜᠎​-‏‪-‮⁠-⁤⁦-⁯﻿￹-￻]+} $value ""]
    string range [string trim $value] 0 [expr {$max - 1}]
}

# The first value child's text of a vCard4 property ("" for none).
proc ::tacky::vcardmap::Value4 {prop} {
    variable VALUE_TAGS
    foreach c [dict get $prop children] {
        if {[dict get $c tag] in $VALUE_TAGS} { return [string trim [dict get $c body]] }
    }
    # A property written with its value as its own text.
    string trim [dict get $prop body]
}

# Every value child's text of a vCard4 property, in order.
proc ::tacky::vcardmap::Values4 {prop tag} {
    set out {}
    foreach c [dict get $prop children] {
        if {[dict get $c tag] eq $tag} { lappend out [string trim [dict get $c body]] }
    }
    return $out
}

# The children of $node whose tag is $tag.
proc ::tacky::vcardmap::Kids {node tag} {
    set out {}
    foreach c [dict get $node children] {
        if {[dict get $c tag] eq $tag} { lappend out $c }
    }
    return $out
}

# The body of $node's first $tag child ("" for none).
proc ::tacky::vcardmap::Body {node tag} {
    foreach c [dict get $node children] {
        if {[dict get $c tag] eq $tag} { return [string trim [dict get $c body]] }
    }
    return ""
}

# A tel's value as shown: a tel: URI's number, or its text.
proc ::tacky::vcardmap::TelOf {prop} {
    set v [Value4 $prop]
    if {[string match -nocase tel:* $v]} {
        set v [string range $v 4 end]
        # A tel: URI's parameters (;ext=, ;phone-context=) are not the number.
        set v [lindex [split $v ";"] 0]
    }
    return $v
}

# Bound and clean a profile read off a peer's card.
proc ::tacky::vcardmap::Bound {p} {
    variable TEXT
    variable LISTS
    variable MaxNote
    variable MaxList
    foreach f $TEXT {
        if {$f eq "desc"} {
            dict set p $f [Clean [dict get $p $f] $MaxNote 1]
        } else {
            dict set p $f [Clean [dict get $p $f]]
        }
    }
    foreach f $LISTS {
        set vs {}
        foreach v [dict get $p $f] {
            set v [Clean $v]
            if {$v eq "" || $v in $vs} continue
            lappend vs $v
            if {[llength $vs] >= $MaxList} break
        }
        dict set p $f $vs
    }
    dict set p url [lindex [dict get $p urls] 0]
    return $p
}

# The profile a vCard4 <vcard/> holds ("" reads empty).
proc ::tacky::vcardmap::parse4 {vcard} {
    variable ADR
    set p [empty]
    if {$vcard eq ""} { return $p }
    set fn [lindex [Kids $vcard fn] 0]
    if {$fn ne ""} { dict set p fn [Value4 $fn] }
    set n [lindex [Kids $vcard n] 0]
    if {$n ne ""} {
        dict set p given [join [lsearch -all -inline -not [Values4 $n given] ""] " "]
        dict set p family [join [lsearch -all -inline -not [Values4 $n surname] ""] " "]
    }
    set nick [lindex [Kids $vcard nickname] 0]
    if {$nick ne ""} { dict set p nickname [Value4 $nick] }
    foreach {field tag} {email email urls url impp impp} {
        set vs {}
        foreach prop [Kids $vcard $tag] { lappend vs [Value4 $prop] }
        dict set p $field $vs
    }
    # An email written as a mailto: URI (Gajim and the RFC write text).
    dict set p email [lmap v [dict get $p email] {
        if {[string match -nocase mailto:* $v]} {string range $v 7 end} else {string cat $v}
    }]
    dict set p tel [lmap prop [Kids $vcard tel] { TelOf $prop }]
    set org [lindex [Kids $vcard org] 0]
    if {$org ne ""} {
        set parts [Values4 $org text]
        if {![llength $parts]} { set parts [list [Value4 $org]] }
        dict set p org [lindex $parts 0]
        dict set p orgunit [join [lsearch -all -inline -not [lrange $parts 1 end] ""] ", "]
    }
    foreach {field tag} {title title role role bday bday desc note tz tz pronouns pronouns} {
        set prop [lindex [Kids $vcard $tag] 0]
        if {$prop ne ""} { dict set p $field [Value4 $prop] }
    }
    set adr [lindex [Kids $vcard adr] 0]
    if {$adr ne ""} {
        foreach field $ADR tag {street locality region code country} {
            dict set p $field [join [lsearch -all -inline -not [Values4 $adr $tag] ""] ", "]
        }
    }
    Bound $p
}

# The profile a vcard-temp <vCard/> holds ("" reads empty).
proc ::tacky::vcardmap::parseTemp {vcard} {
    set p [empty]
    if {$vcard eq ""} { return $p }
    dict set p fn [Body $vcard FN]
    set n [lindex [Kids $vcard N] 0]
    if {$n ne ""} {
        dict set p given [Body $n GIVEN]
        dict set p family [Body $n FAMILY]
    }
    dict set p nickname [Body $vcard NICKNAME]
    dict set p email [lmap e [Kids $vcard EMAIL] { Body $e USERID }]
    dict set p tel [lmap t [Kids $vcard TEL] { Body $t NUMBER }]
    dict set p urls [lmap u [Kids $vcard URL] { string trim [dict get $u body] }]
    set impp {}
    foreach jj [Kids $vcard JABBERID] {
        set v [string trim [dict get $jj body]]
        if {$v ne ""} { lappend impp xmpp:[::tacky::XmppUriPath $v] }
    }
    dict set p impp $impp
    set org [lindex [Kids $vcard ORG] 0]
    if {$org ne ""} {
        dict set p org [Body $org ORGNAME]
        dict set p orgunit [join [lsearch -all -inline -not \
            [lmap u [Kids $org ORGUNIT] { string trim [dict get $u body] }] ""] ", "]
    }
    foreach {field tag} {title TITLE role ROLE bday BDAY desc DESC tz TZ} {
        dict set p $field [Body $vcard $tag]
    }
    set adr [lindex [Kids $vcard ADR] 0]
    if {$adr ne ""} {
        foreach field {street locality region postcode country} \
                tag {STREET LOCALITY REGION PCODE CTRY} {
            dict set p $field [Body $adr $tag]
        }
    }
    Bound $p
}

# One profile out of both cards. A vCard4 item, when there is one, is the
# person's profile as they last wrote it: every field comes from it, and
# vcard-temp fills only the name fields it leaves empty (a vcard-temp copy
# is often older, and one written under "contacts only" holds the name
# alone). With no vCard4 item vcard-temp is the profile. Answers the
# profile with `source` vcard4, vcardtemp or "" (neither card exists).
proc ::tacky::vcardmap::merge {v4 temp} {
    if {$v4 ne ""} {
        set p [parse4 $v4]
        set t [parseTemp $temp]
        foreach f {fn given family nickname} {
            if {[dict get $p $f] eq ""} { dict set p $f [dict get $t $f] }
        }
        dict set p source vcard4
        return $p
    }
    set p [parseTemp $temp]
    dict set p source [expr {$temp ne "" ? "vcardtemp" : ""}]
    return $p
}

# The fields a `set` names, normalised: text trimmed, lists of trimmed
# non-empty values with duplicates dropped; `url` alone is the one-entry
# urls list it was before 1.1.7.
proc ::tacky::vcardmap::Changes {given} {
    variable TEXT
    variable LISTS
    set out {}
    if {[dict exists $given url] && ![dict exists $given urls]} {
        dict set given urls [list [dict get $given url]]
    }
    dict unset given url
    foreach {f v} $given {
        if {$f in $TEXT} {
            if {$f eq "desc"} {
                dict set out $f [string trim [string map {\r\n \n} $v]]
            } else {
                dict set out $f [string trim $v]
            }
        } elseif {$f in $LISTS} {
            set vs {}
            foreach x $v {
                set x [string trim $x]
                if {$x ne "" && $x ni $vs} { lappend vs $x }
            }
            dict set out $f $vs
        }
    }
    return $out
}

# -- writing vCard4 --------------------------------------------------------

# A text property: <tag><text>v</text></tag>.
proc ::tacky::vcardmap::Text4 {tag value {valueTag text}} {
    Node $tag "" [list [Node $valueTag $value]]
}

# BDAY: a date when it is one (YYYY-MM-DD, --MM-DD, YYYYMMDD), else text.
proc ::tacky::vcardmap::Bday4 {value} {
    if {[regexp {^(\d{4}-\d{2}-\d{2}|--\d{2}-?\d{2}|\d{8}|\d{4}-\d{2}|\d{4})$} $value]} {
        return [Text4 bday $value date]
    }
    Text4 bday $value text
}

# TZ: an offset as utc-offset (RFC 6351 asks for +hhmm), a name as text.
proc ::tacky::vcardmap::Tz4 {value} {
    if {[regexp {^([+-])(\d{2}):?(\d{2})$} $value -> s h m]} {
        return [Text4 tz $s$h$m utc-offset]
    }
    Text4 tz $value text
}

# TEL: a tel: URI when the number is one (digits, +, and the visual
# separators RFC 3966 allows), else the number as text.
proc ::tacky::vcardmap::Tel4 {value} {
    if {[regexp {^\+?[0-9][0-9().-]*$} $value]} {
        return [Text4 tel tel:$value uri]
    }
    Text4 tel $value text
}

# The new element of one value of a list field.
proc ::tacky::vcardmap::ListElem4 {field value} {
    switch -- $field {
        email { Text4 email $value }
        tel   { Tel4 $value }
        urls  { Text4 url $value uri }
        impp  { Text4 impp $value uri }
    }
}

# The value one element of a list field holds, as the profile has it.
proc ::tacky::vcardmap::ListValue4 {field prop} {
    if {$field eq "tel"} { return [TelOf $prop] }
    Value4 $prop
}

# Replace the elements of one list field: kept whole when their value
# stays, new ones added, all where the first of them stood.
proc ::tacky::vcardmap::ReplaceList4 {children field values} {
    set tag [dict get {email email tel tel urls url impp impp} $field]
    set old {}
    set at -1
    set rest {}
    foreach c $children {
        if {[dict get $c tag] eq $tag} {
            if {$at < 0} { set at [llength $rest] }
            set v [ListValue4 $field $c]
            if {![dict exists $old $v]} { dict set old $v $c }
            continue
        }
        lappend rest $c
    }
    set new {}
    foreach v $values {
        if {[dict exists $old $v]} {
            lappend new [dict get $old $v]
        } else {
            lappend new [ListElem4 $field $v]
        }
    }
    if {$at < 0} { set at [llength $rest] }
    linsert $rest $at {*}$new
}

# Replace every $tag property with $new ("" drops them), where the first
# stood (at the end when there was none).
proc ::tacky::vcardmap::ReplaceProp {children tag new} {
    set out {}
    set done 0
    foreach c $children {
        if {[dict get $c tag] eq $tag} {
            if {!$done && $new ne ""} { lappend out $new }
            set done 1
            continue
        }
        lappend out $c
    }
    if {!$done && $new ne ""} { lappend out $new }
    return $out
}

# Replace the first $tag property with $new ("" drops it), the others of
# its kind (a second address, a second organisation) kept.
proc ::tacky::vcardmap::ReplaceFirst {children tag new} {
    set out {}
    set done 0
    foreach c $children {
        if {!$done && [dict get $c tag] eq $tag} {
            if {$new ne ""} { lappend out $new }
            set done 1
            continue
        }
        lappend out $c
    }
    if {!$done && $new ne ""} { lappend out $new }
    return $out
}

# Set the text of $prop's $tag children to the one $value, keeping the
# rest of $prop (its parameters, the other components).
proc ::tacky::vcardmap::SetComponent {prop tag value} {
    set kids {}
    set done 0
    foreach c [dict get $prop children] {
        if {[dict get $c tag] eq $tag} {
            if {!$done} { lappend kids [dict replace $c body $value children {}] }
            set done 1
            continue
        }
        lappend kids $c
    }
    if {!$done} { lappend kids [Node $tag $value] }
    dict set prop children $kids
}

# A vCard4 <vcard/> with $changes (field -> value, as Changes answers)
# applied to $vcard ("" for a new one).
proc ::tacky::vcardmap::apply4 {vcard changes} {
    variable NS4
    variable ADR
    if {$vcard eq ""} { set vcard [Node vcard "" {} $NS4] }
    set old [parse4 $vcard]
    set kids [dict get $vcard children]
    # The name: <n> edited in place, made with all five components.
    if {[dict exists $changes given] || [dict exists $changes family]} {
        set given [dict getdef $changes given [dict get $old given]]
        set family [dict getdef $changes family [dict get $old family]]
        set n [lindex [Kids $vcard n] 0]
        if {$n eq ""} {
            set n [Node n "" [list [Node surname] [Node given] [Node additional] \
                [Node prefix] [Node suffix]]]
        }
        set n [SetComponent $n surname $family]
        set n [SetComponent $n given $given]
        set empty 1
        foreach c [dict get $n children] {
            if {[string trim [dict get $c body]] ne ""} { set empty 0 }
        }
        set kids [ReplaceProp $kids n [expr {$empty ? "" : $n}]]
    }
    foreach {field tag} {fn fn nickname nickname title title role role desc note
            pronouns pronouns} {
        if {![dict exists $changes $field]} continue
        set v [dict get $changes $field]
        set kids [ReplaceProp $kids $tag [expr {$v eq "" ? "" : [Text4 $tag $v]}]]
    }
    if {[dict exists $changes bday]} {
        set v [dict get $changes bday]
        set kids [ReplaceProp $kids bday [expr {$v eq "" ? "" : [Bday4 $v]}]]
    }
    if {[dict exists $changes tz]} {
        set v [dict get $changes tz]
        set kids [ReplaceProp $kids tz [expr {$v eq "" ? "" : [Tz4 $v]}]]
    }
    if {[dict exists $changes org] || [dict exists $changes orgunit]} {
        set org [dict getdef $changes org [dict get $old org]]
        set unit [dict getdef $changes orgunit [dict get $old orgunit]]
        set new ""
        if {$org ne "" || $unit ne ""} {
            set parts [list [Node text $org]]
            if {$unit ne ""} { lappend parts [Node text $unit] }
            set prev [lindex [Kids $vcard org] 0]
            set new [Node org "" [concat [Kids [expr {$prev eq "" ? [Node org] : $prev}] parameters] $parts]]
        }
        set kids [ReplaceFirst $kids org $new]
    }
    foreach field {email tel urls impp} {
        if {[dict exists $changes $field]} {
            set kids [ReplaceList4 $kids $field [dict get $changes $field]]
        }
    }
    set adrChanged 0
    foreach f $ADR { if {[dict exists $changes $f]} { set adrChanged 1 } }
    if {$adrChanged} {
        set adr [lindex [Kids $vcard adr] 0]
        if {$adr eq ""} {
            set adr [Node adr "" [lmap t {pobox ext street locality region code country} { Node $t }]]
        }
        foreach f $ADR tag {street locality region code country} {
            if {[dict exists $changes $f]} {
                set adr [SetComponent $adr $tag [dict get $changes $f]]
            }
        }
        set empty 1
        foreach c [dict get $adr children] {
            if {[dict get $c tag] ne "parameters" && [string trim [dict get $c body]] ne ""} { set empty 0 }
        }
        set kids [ReplaceFirst $kids adr [expr {$empty ? "" : $adr}]]
    }
    dict set vcard children $kids
    return $vcard
}

# -- writing vcard-temp ----------------------------------------------------

# What "contacts only" keeps of the public vcard-temp copy: the name and
# the photo, nothing else -- a whitelist (the final audit of 2026-10-27,
# L11), so an element this module never writes (GEO, LABEL, NOTE, UID,
# X-..., left there by an earlier public card or another client) goes too.
namespace eval ::tacky::vcardmap {
    variable TEMP_PUBLIC {FN N NICKNAME PHOTO}
}

# Set or drop a text element of vcard-temp (one at $tag, or $tag's $sub).
proc ::tacky::vcardmap::TempText {children tag sub value} {
    set out {}
    set done 0
    foreach c $children {
        if {[dict get $c tag] ne $tag} { lappend out $c; continue }
        if {$sub eq ""} {
            if {$value ne "" && !$done} { lappend out [dict replace $c body $value children {}] }
            set done 1
            continue
        }
        if {$value eq ""} {
            dict set c children [lmap k [dict get $c children] {
                if {[dict get $k tag] eq $sub} continue
                set k
            }]
        } else {
            set c [SetComponent $c $sub $value]
        }
        set done 1
        set content 0
        foreach k [dict get $c children] {
            if {[string trim [dict get $k body]] ne "" || [llength [dict get $k children]]} { set content 1 }
        }
        if {$content} { lappend out $c }
    }
    if {!$done && $value ne ""} {
        if {$sub eq ""} {
            lappend out [Node $tag $value]
        } else {
            lappend out [Node $tag "" [list [Node $sub $value]]]
        }
    }
    return $out
}

# Replace the vcard-temp elements of a list field.
proc ::tacky::vcardmap::TempList {children field values} {
    switch -- $field {
        email { set tag EMAIL; set inner USERID; set flag INTERNET }
        tel   { set tag TEL; set inner NUMBER; set flag VOICE }
        urls  { set tag URL; set inner ""; set flag "" }
        impp  {
            set tag JABBERID; set inner ""; set flag ""
            # Only an xmpp: address has a vcard-temp element.
            set values [lmap v $values {
                if {![string match -nocase xmpp:* $v]} continue
                ::tacky::XmppUriPathJid [string range $v 5 end]
            }]
            set values [lrange $values 0 0]
        }
    }
    set old {}
    set at -1
    set rest {}
    foreach c $children {
        if {[dict get $c tag] eq $tag} {
            if {$at < 0} { set at [llength $rest] }
            set v [if {$inner eq ""} {string trim [dict get $c body]} else {Body $c $inner}]
            if {![dict exists $old $v]} { dict set old $v $c }
            continue
        }
        lappend rest $c
    }
    set new {}
    foreach v $values {
        if {[dict exists $old $v]} {
            lappend new [dict get $old $v]
        } elseif {$inner eq ""} {
            lappend new [Node $tag $v]
        } else {
            lappend new [Node $tag "" [list [Node $flag] [Node $inner $v]]]
        }
    }
    if {$at < 0} { set at [llength $rest] }
    linsert $rest $at {*}$new
}

# A vcard-temp <vCard/> with $changes applied to $vcard ("" for a new one).
# $access contacts leaves only FN, N, NICKNAME and PHOTO (TEMP_PUBLIC;
# every other element goes, given or not, written by us or not), since a
# vcard-temp copy is anyone's to read; public writes them all.
proc ::tacky::vcardmap::applyTemp {vcard changes access} {
    variable TEMP_PUBLIC
    if {$vcard eq ""} { set vcard [Node vCard "" {} vcard-temp] }
    set kids [dict get $vcard children]
    if {[dict exists $changes fn]} {
        set kids [TempText $kids FN "" [dict get $changes fn]]
    }
    foreach {field sub} {given GIVEN family FAMILY} {
        if {[dict exists $changes $field]} {
            set kids [TempText $kids N $sub [dict get $changes $field]]
        }
    }
    if {[dict exists $changes nickname]} {
        set kids [TempText $kids NICKNAME "" [dict get $changes nickname]]
    }
    if {$access eq "contacts"} {
        set kids [lmap c $kids {
            if {[dict get $c tag] ni $TEMP_PUBLIC} continue
            set c
        }]
        dict set vcard children $kids
        return $vcard
    }
    foreach {field tag sub} {org ORG ORGNAME orgunit ORG ORGUNIT title TITLE ""
            role ROLE "" bday BDAY "" desc DESC "" tz TZ ""
            street ADR STREET locality ADR LOCALITY region ADR REGION
            postcode ADR PCODE country ADR CTRY} {
        if {[dict exists $changes $field]} {
            set kids [TempText $kids $tag $sub [dict get $changes $field]]
        }
    }
    foreach field {email tel urls impp} {
        if {[dict exists $changes $field]} {
            set kids [TempList $kids $field [dict get $changes $field]]
        }
    }
    dict set vcard children $kids
    return $vcard
}

# A card as it is stored: the photo and every other binary property left
# out (the avatar module keeps the picture).
proc ::tacky::vcardmap::slim {vcard} {
    variable BULKY4
    variable BULKY_TEMP
    if {$vcard eq ""} { return "" }
    set drop [concat $BULKY4 $BULKY_TEMP]
    dict set vcard children [lmap c [dict get $vcard children] {
        if {[dict get $c tag] in $drop} continue
        set c
    }]
    return $vcard
}


tacky::type tacky_vcard {

    variable client
    variable CachedVCard ""
    # Whether the server's last word on our vcard-temp was that it offers
    # none (OnFetchResult): the vCard4 item is then our whole profile.
    variable TempOff 0

    # XEP-0292: our own <vcard/> as the server holds it ("" for none) and
    # whether it has been read (or written) this session.
    variable OwnV4 ""
    variable OwnV4Known 0
    # Our vCard4 publishes go out one at a time, each card built when it
    # leaves (Publish4): {changes access mirror done} each waiting, and
    # whether one is out (its refusal's recovery, a configure and a second
    # publish, included).
    variable V4Queue {}
    variable V4Busy 0
    # The writes of our vcard-temp likewise (InLine): each reads the card and
    # writes it back whole, and a second one that read it before the first
    # had written put it back without the first one's change (a picture and a
    # name set together, and the picture gone).
    variable TempQueue {}
    variable TempBusy 0
    variable TempTurn 0
    # What to wait between the reads of our card for the new PHOTO (reread),
    # and 1 once a server that says it writes it let all of that pass.
    typevariable REREAD_MS {50 100 200 400 800}
    variable PhotoNeverCame 0
    # bare JID -> the XEP-0153 photo hash its presence last carried
    # (PhotoHash), at most MaxHashes of them.
    variable PhotoHashes {}
    # token -> {jid whats outcomes command onerror} of a `get` in flight.
    variable Refreshing
    variable Seq 0

    typevariable NODE4 urn:xmpp:vcard4
    typevariable NS4 urn:ietf:params:xml:ns:vcard-4.0
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable NS_OWNER http://jabber.org/protocol/pubsub#owner
    typevariable CONVERSION urn:xmpp:pep-vcard-conversion:0
    typevariable MaxHashes 512
    # The refusals that say vcard-temp is not a thing the server offers.
    typevariable NOT_OFFERED {service-unavailable feature-not-implemented}
    typevariable NO_CARDS "The server keeps no profile: it offers neither vcard-temp nor PEP"
    # An error that says the card is not there, or not ours to read: what
    # the person shows us is nothing, which is an answer, not a failure.
    typevariable NONE_CONDITIONS {item-not-found service-unavailable
        feature-not-implemented forbidden not-authorized not-allowed
        presence-subscription-required registration-required
        subscription-required recipient-unavailable bad-request}

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        array set Refreshing {}
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self pubsub:<OwnInfo> [mymethod OnOwnInfo]
        # A stranger's card is not taken from an event (pubsub.tcl
        # -contacts); `get` asks anyone's.
        $client pubsub handler $NODE4 -contacts [mymethod OnV4Event]
        $client pubsub old $NODE4 ask
        $client caps addFeature ${NODE4}+notify
        # XEP-0292 7: the vCard4 namespace itself too.
        $client caps addFeature urn:ietf:params:xml:ns:vcard-4.0
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client pubsub unhandler $NODE4}
    }

    method OnReady {args} {
        $self Fetch
    }

    method OnDisconnect {args} {
        set CachedVCard ""
        set OwnV4 ""
        set OwnV4Known 0
        set PhotoHashes {}
        set PhotoNeverCame 0
        # What waits is for a session that is gone; the publish out is
        # answered (failed) by the iq layer, and frees the line then.
        set V4Queue {}
    }

    # A write of our vcard-temp, begun once the ones before it are answered.
    # $do ends in Over exactly once, whatever comes of it; an error it raises
    # before that goes to $onerror. The avatar's publish goes out in this
    # line too (avatar.tcl): where the server writes the PHOTO from it, a
    # change that had read the card before put the old picture back, and into
    # PEP as well.
    method InLine {do onerror} {
        lappend TempQueue [list $do $onerror]
        $self NextTemp
    }

    method NextTemp {} {
        if {$TempBusy || ![llength $TempQueue]} return
        set TempQueue [lassign $TempQueue next]
        set TempBusy 1
        incr TempTurn
        $self Step {*}$next
    }

    method Over {next args} {
        set TempBusy 0
        try {
            if {$next ne ""} { {*}$next {*}$args }
        } finally {
            $self NextTemp
        }
    }

    # Part of the turn that is on: an error ends the turn, or everything
    # behind it would wait for ever. One raised after Over is not the line's.
    method Step {do onerror args} {
        set turn $TempTurn
        try {
            {*}$do {*}$args
        } on error {err opts} {
            if {!$TempBusy || $TempTurn ne $turn} { return -options $opts $err }
            jlog error "vcard: a change of our card failed: $err"
            $self Over $onerror $err
        }
    }

    # Our card read for the turn that is on, then $do (Fetch).
    method ReadInLine {do onerror {without ""}} {
        if {$without ne ""} { set without [mymethod Over $without] }
        $client iq request \
            -to [jid bare [$client cget -jid]] \
            -payload [j vCard -ns vcard-temp] \
            -command [mymethod Step \
                [mymethod OnFetchResult $do [mymethod Over $onerror] $without] $onerror]
    }

    # A change to the card as the server holds it, in line: $do makes it.
    method Change {do onerror without} {
        $self InLine [mymethod ReadInLine $do $onerror $without] $onerror
    }

    # Return cached nickname.
    tackymethod nick {args} {
        if {$CachedVCard eq "" && $TempOff} { return [dict get [$self Fields [$client bare]] nickname] }
        if {$CachedVCard eq ""} {return ""}
        xsearch $CachedVCard NICKNAME -get body
    }

    # Update NICKNAME and republish the full vCard.
    method set_nick {args} {
        $client RefuseAnonymous "publish a vCard"
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client vcard set_nick $opts(-command) $opts(-onerror)]
        $self Change [mymethod DoSetNick $opts(-nick) $opts(-command) $opts(-onerror)] \
            $opts(-onerror) [mymethod NickWithoutTemp $opts(-nick) $opts(-command) $opts(-onerror)]
    }

    method DoSetNick {nick command onerror args} {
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
            -command [mymethod Over [mymethod OnNickResult $nick $command $onerror]]
    }

    # The older writers where the server offers no vcard-temp (issue #153):
    # the change goes into our vCard4 item, made when there is none, at the
    # access last chosen, and the answer is the one they always gave. A
    # vcard-temp refused so only as it is written (NotOffered) comes here too.
    method NickWithoutTemp {nick command onerror} {
        $self SetOwnV4 [::tacky::vcardmap::Changes [list nickname $nick]] "" [Answering $command ""] $onerror
    }
    method NameWithoutTemp {fields command onerror} {
        $self SetOwnV4 [::tacky::vcardmap::Changes $fields] "" [Answering $command $fields] $onerror
    }
    method FieldsWithoutTemp {given command onerror} {
        $self SetOwnV4 [::tacky::vcardmap::Changes $given] "" [mymethod AnswerCard $command] $onerror
    }

    # $command called with $value, whatever it is given.
    proc Answering {command value} {
        if {$command eq ""} { return "" }
        list apply {{command value args} { {*}$command $value }} $command $value
    }

    # set_fields' answer out of our profile: a vcard-temp's fields.
    method AnswerCard {command profile} {
        if {$command eq ""} return
        set card [CardFields ""]
        foreach f [dict keys $card] { dict set card $f [dict get $profile $f] }
        {*}$command $card
    }

    # Whether STANZA refuses our vcard-temp as a thing the server does not
    # offer, which it then does not (TempOff).
    method NotOffered {stanza} {
        if {[xsearch $stanza -get @type] ne "error"
                || [dict get [stanza_error $stanza] condition] ni $NOT_OFFERED} { return 0 }
        set TempOff 1
        set CachedVCard ""
        return 1
    }

    method OnNickResult {nick command onerror stanza} {
        if {[$self NotOffered $stanza]} { $self NickWithoutTemp $nick $command $onerror; return }
        if {[xsearch $stanza -get @type] eq "result"} {
            $self MirrorV4 [list nickname $nick]
        }
        $self OnPublishResult $command $onerror $stanza
    }

    # -- the name fields -----------------------------------------------------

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
        foreach {field path} $::tacky_vcard::TextFields {
            set v ""
            if {$vcard ne ""} { set v [string trim [xsearch $vcard {*}$path -get body]] }
            dict set out $field $v
        }
        return $out
    }

    method set_fields {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client vcard set_fields $opts(-command) $opts(-onerror)]
        set given {}
        foreach field [concat email tel [dict keys $TextFields]] {
            if {[dict exists $args -$field]} { dict set given $field [dict get $args -$field] }
        }
        $self Change [mymethod DoSetFields $given $opts(-command) $opts(-onerror)] \
            $opts(-onerror) [mymethod FieldsWithoutTemp $given $opts(-command) $opts(-onerror)]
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
            -command [mymethod Over [mymethod OnFieldsResult $given $command $onerror]]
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

    method OnFieldsResult {given command onerror stanza} {
        if {[$self NotOffered $stanza]} { $self FieldsWithoutTemp $given $command $onerror; return }
        if {[xsearch $stanza -get @type] eq "result"} {
            $self KeepOwnTemp
            $self MirrorV4 $given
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
        catch {$client presence ownPhoto [$self OwnPhotoHash]}
    }

    # The SHA-1 of the PHOTO in our card as last read, "" for none.
    method OwnPhotoHash {} {
        if {$CachedVCard eq ""} { return "" }
        set b64 [string map {\n "" \r "" " " "" \t ""} \
            [xsearch $CachedVCard PHOTO BINVAL -get body]]
        if {$b64 eq "" || [catch {binary decode base64 $b64} raw]} { return "" }
        ::tacky::xmpp::sha1hex $raw
    }

    method set_name {args} {
        array set opts {-fn "" -given "" -family "" -nickname "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client vcard set_name $opts(-command) $opts(-onerror)]
        set fields [dict create fn $opts(-fn) given $opts(-given) \
            family $opts(-family) nickname $opts(-nickname)]
        $self Change [mymethod DoSetName $fields $opts(-command) $opts(-onerror)] \
            $opts(-onerror) [mymethod NameWithoutTemp $fields $opts(-command) $opts(-onerror)]
    }

    method clear_name {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client vcard clear_name $opts(-command) $opts(-onerror)]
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
            -command [mymethod Over [mymethod OnNameResult $fields $command $onerror]]
    }

    method OnNameResult {fields command onerror stanza} {
        if {[$self NotOffered $stanza]} { $self NameWithoutTemp $fields $command $onerror; return }
        if {[xsearch $stanza -get @type] eq "result"} {
            $self KeepOwnTemp
            $self MirrorV4 $fields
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
        set opts(-onerror) [tacky_onerror $client vcard fetch $opts(-command) $opts(-onerror)]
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
            if {$onerror ne ""} { {*}$onerror [stanza_error_text $stanza] }
            return
        }
        set vcards [xsearch $stanza vCard]
        set fields [CardFields [expr {[llength $vcards] ? [lindex $vcards 0] : ""}]]
        if {$command ne ""} { {*}$command $fields }
    }

    # XEP-0398 legacy-compat mirror: tacky_avatar calls this after a PEP
    # avatar publish when the server does not advertise
    # urn:xmpp:pep-vcard-conversion:0, so contacts on vcard-temp-only
    # clients still see the current photo. -data "" clears it (also used
    # by clear_photo below). Where the server offers no vcard-temp there is
    # nothing to mirror to and nobody who reads it: the picture is in PEP
    # already, so that is no failure (since 1.5.0).
    method set_photo {args} {
        array set opts {-type image/png -data "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client vcard set_photo $opts(-command) $opts(-onerror)]
        set do [list $opts(-type) $opts(-data) $opts(-command) $opts(-onerror)]
        $self Change [mymethod DoSetPhoto {*}$do] $opts(-onerror) [Answering $opts(-command) ""]
    }

    # Our card read again after the server had the avatar's publish, or its
    # taking away, to write into it. HASHES, the new picture's: read until
    # the PHOTO is one of them, with REREAD_MS between, and before any
    # change that waits in the line (InLine). Openfire answers the publish
    # first and writes the PHOTO after it, so a nickname set that read the
    # card in between put the old picture back. A server that let all of
    # REREAD_MS pass is waited for no more, but read once a picture, until
    # its card has one.
    method reread {{hashes {}}} {
        if {![llength $hashes]} {
            $self Fetch
            return
        }
        set waits $REREAD_MS
        if {$PhotoNeverCame} { set waits {} }
        set TempQueue [linsert $TempQueue 0 [list [mymethod AwaitPhoto $hashes $waits] ""]]
        $self NextTemp
    }

    method AwaitPhoto {hashes waits} {
        $self ReadInLine [mymethod PhotoRead $hashes $waits] ""
    }

    method PhotoRead {hashes waits} {
        set in [expr {[$self OwnPhotoHash] in $hashes}]
        if {$in || ![llength $waits]} {
            set PhotoNeverCame [expr {!$in}]
            $self Over ""
            return
        }
        set waits [lassign $waits ms]
        $client after $ms [mymethod Step [mymethod AwaitPhoto $hashes $waits] ""]
    }

    method clear_photo {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client vcard clear_photo $opts(-command) $opts(-onerror)]
        $self set_photo -data "" -command $opts(-command) -onerror $opts(-onerror)
    }

    # snit reserves "type" as a magic method-arglist name, so the MIME
    # type parameter here is mimeType, not type.
    method DoSetPhoto {mimeType rawData command onerror args} {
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
            -command [mymethod Over [mymethod OnPhotoResult $command $onerror]]
    }

    method OnPhotoResult {command onerror stanza} {
        if {[$self NotOffered $stanza]} {
            if {$command ne ""} { {*}$command "" }
            return
        }
        $self OnPublishResult $command $onerror $stanza
    }

    # Every change republishes the whole vCard, so it starts from the one on
    # the server, read again each time rather than taken from CachedVCard:
    # the server may have changed it since (ejabberd's mod_avatar writes our
    # PEP avatar into its PHOTO, another device writes it too), and a
    # vcard-temp written back without that PHOTO makes mod_avatar empty the
    # XEP-0084 metadata -- the picture gone for everyone (the tester on
    # 0.7.17: "You set an avatar, all fine, then you change the name -- the
    # avatar is gone"). $onerror (given the error text) runs instead of
    # $command when that cannot be read. $without runs instead of either when
    # the server does not offer vcard-temp at all (issue #153): the callers
    # then have the vCard4 item alone (TempOff).
    method Fetch {{command ""} {onerror ""} {without ""}} {
        $client iq request \
            -to [jid bare [$client cget -jid]] \
            -payload [j vCard -ns vcard-temp] \
            -command [mymethod OnFetchResult $command $onerror $without]
    }

    method OnFetchResult {command onerror without stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            # Only item-not-found says there is no vCard.  A timeout or any
            # other refusal says nothing about what the server holds, and
            # publishing over it from an empty one would erase FN, N, EMAIL
            # and PHOTO: the change fails and the cache stays unfetched.
            # service-unavailable and feature-not-implemented say vcard-temp
            # is not offered: it is then neither written nor mirrored to, so
            # there is nothing to erase, and the vCard4 item is the profile.
            set err [stanza_error $stanza]
            if {[dict get $err condition] ne "item-not-found"} {
                if {[$self NotOffered $stanza] && $without ne ""} {
                    $client emit vcard <Update>
                    {*}$without
                    return
                }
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
        set TempOff 0
        $self KeepOwnTemp
        $client emit vcard <Update>
        $self AnnouncePhoto
        if {$command ne ""} {
            {*}$command
        }
    }

    # Our vcard-temp as now held goes to the store, the profile's half.
    method KeepOwnTemp {} {
        if {$CachedVCard eq ""} return
        set own [$client bare]
        set before [$self Fields $own]
        $self Keep $own temp $CachedVCard
        $self Announce $own $before
    }

    method OnPublishResult {command onerror stanza} {
        set type_ [xsearch $stanza -get @type]
        if {$type_ eq "result"} {
            $self KeepOwnTemp
            $client emit vcard <Update>
            $self AnnouncePhoto
            if {$command ne ""} { {*}$command "" }
        } else {
            # The cache already holds the change the server refused; the next
            # one starts again from what the server has.
            set CachedVCard ""
            if {$onerror ne ""} { {*}$onerror [ErrorText [stanza_error $stanza]] }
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

    # -- the profile (XEP-0292 + XEP-0054) ------------------------------------

    # The stored copy of $jid's card, a node or "": $what v4 (the vCard4
    # item) or temp (the vcard-temp).
    method Stored {jid what} {
        set node [expr {$what eq "v4" ? $NODE4 : "vcard-temp"}]
        set xml [[$client store] pep_item_text [$client account_id] $jid $node current]
        if {$xml eq "" || [catch {::tacky::core::xml::parse $xml} n]} { return "" }
        return $n
    }

    # When $jid's cards were last stored (milliseconds), 0 for never.
    method StoredAt {jid} {
        set at 0
        foreach node [list $NODE4 vcard-temp] {
            set a [[$client store] pep_item_at [$client account_id] $jid $node current]
            if {$a ne "" && $a > $at} { set at $a }
        }
        return $at
    }

    # Store $jid's card ($what v4 or temp), slimmed; a card with nothing in
    # it, or "", is no card and removes the stored one.
    method Keep {jid what vcard} {
        set node [expr {$what eq "v4" ? $NODE4 : "vcard-temp"}]
        set acc [$client account_id]
        if {$vcard eq "" || ![llength [dict get $vcard children]]} {
            set op [::tacky::core::storage::op_pep_remove $acc $jid $node current]
        } else {
            set xml [::tacky::core::xml::write [::tacky::vcardmap::slim $vcard]]
            set op [::tacky::core::storage::op_pep_put $acc $jid $node current \
                [encoding convertto utf-8 $xml]]
        }
        [$client store] commit [list $op]
    }

    # Who may read our vCard4 item, as last chosen or read off the node:
    # contacts, public, or "" when not known.
    method Access {} {
        [$client store] pep_item_text [$client account_id] [$client bare] $NODE4 access
    }

    method KeepAccess {access} {
        [$client store] commit [list [::tacky::core::storage::op_pep_put \
            [$client account_id] [$client bare] $NODE4 access [encoding convertto utf-8 $access]]]
    }

    # $jid's profile fields, both stored cards merged (vcardmap merge).
    method Fields {jid} {
        ::tacky::vcardmap::merge [$self Stored $jid v4] [$self Stored $jid temp]
    }

    # The profile `get` and `set` answer.
    method Profile {jid fetched} {
        set p [$self Fields $jid]
        dict set p jid $jid
        dict set p fetched $fetched
        dict set p updated [$self StoredAt $jid]
        dict set p access [expr {$jid eq [$client bare] ? [$self Access] : ""}]
        return $p
    }

    # Tell the host when $jid's profile is no longer $before (what Fields
    # answered before the change).
    method Announce {jid before} {
        if {[$self Fields $jid] ne $before} {
            $client emit vcard <Changed> -jid $jid
        }
    }

    # vcard get ?-jid J? ?-cached B?: with no JID our own profile as held
    # (no request); with one, both of its cards asked afresh -- the vCard4
    # item from its PEP and the vcard-temp from its bare JID -- stored, and
    # the merged profile answered; -cached 1 answers the stored one with
    # nothing sent. A card the server will not give (item-not-found,
    # forbidden, ...) is no card; a failure (a timeout, no route) keeps what
    # was stored, and when both fail the stored profile is answered with
    # fetched 0.
    method get {args} {
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client vcard get \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        set jid [dict getdef $args -jid ""]
        set own [$client bare]
        if {$jid eq ""} {
            # Our own as held: the old reply's fields, the profile's beside them.
            set p [$self Profile $own [expr {$CachedVCard ne "" || ($TempOff && $OwnV4Known)}]]
            if {$command ne ""} { {*}$command $p; return }
            return $p
        }
        set jid [jid norm [jid bare $jid]]
        if {$jid eq ""} { error "not a JID" }
        if {[string is true -strict [dict getdef $args -cached 0]]} {
            set p [$self Profile $jid 0]
            if {$command ne ""} { {*}$command $p; return }
            return $p
        }
        if {$jid eq $own} {
            set next [mymethod FetchOwnV4 [mymethod AnswerOwn $command] $onerror]
            $self Fetch $next $onerror $next
            return
        }
        $self Refresh $jid {v4 temp} $command $onerror
    }

    method AnswerOwn {command} {
        if {$command ne ""} { {*}$command [$self Profile [$client bare] 1] }
    }

    # Ask $jid for the cards named in $whats (v4, temp); answer $command
    # with the profile once every answer is in.
    method Refresh {jid whats command onerror} {
        set token [incr Seq]
        set Refreshing($token) [dict create jid $jid whats $whats outcomes {} \
            command $command onerror $onerror]
        foreach what $whats {
            if {$what eq "v4"} {
                set payload [j pubsub -ns $NS_PUBSUB {
                    j items -node $NODE4 -max_items 1
                }]
            } else {
                set payload [j vCard -ns vcard-temp]
            }
            $client iq request -type get -to $jid -payload $payload \
                -command [mymethod OnRefresh $token $what]
        }
    }

    method OnRefresh {token what stanza} {
        if {![info exists Refreshing($token)]} return
        set r $Refreshing($token)
        if {[xsearch $stanza -get @type] eq "error"} {
            set err [stanza_error $stanza]
            if {[dict get $err condition] in $NONE_CONDITIONS} {
                set outcome [list ok ""]
            } else {
                set outcome [list fail [ErrorText $err]]
            }
        } elseif {$what eq "v4"} {
            set item [lindex [xsearch $stanza pubsub items item] end]
            set card ""
            if {$item ne ""} { set card [lindex [xsearch $item vcard -ns $NS4] 0] }
            set outcome [list ok $card]
        } else {
            set outcome [list ok [lindex [xsearch $stanza vCard] 0]]
        }
        dict set r outcomes $what $outcome
        set Refreshing($token) $r
        if {[dict size [dict get $r outcomes]] < [llength [dict get $r whats]]} return
        unset Refreshing($token)
        set jid [dict get $r jid]
        set fetched 0
        set before [$self Fields $jid]
        dict for {w o} [dict get $r outcomes] {
            if {[lindex $o 0] eq "ok"} {
                set fetched 1
                $self Keep $jid $w [lindex $o 1]
            }
        }
        $self Announce $jid $before
        set command [dict get $r command]
        if {$command ne ""} { {*}$command [$self Profile $jid $fetched] }
    }

    # Our own vCard4 item, read into OwnV4; then $command (no arguments).
    # Only item-not-found (or a server with no PEP) says there is none: any
    # other refusal leaves it unknown and reaches $onerror, so a `set` never
    # writes over an item it could not read. A server that refuses the item
    # as a thing it does not offer may only be without PEP for now, so what
    # is held stays unknown (asked again by the next `set`); where it offers
    # no vcard-temp either (TempOff) there is no profile to read or write,
    # which is $onerror's.
    method FetchOwnV4 {{command ""} {onerror ""}} {
        if {[$client pubsub pep] eq "unsupported"} {
            if {$TempOff} {
                if {$onerror ne ""} { {*}$onerror $NO_CARDS }
                return
            }
            set OwnV4 ""
            set OwnV4Known 1
            if {$command ne ""} { {*}$command }
            return
        }
        $client iq request -type get -to [$client bare] -payload [j pubsub -ns $NS_PUBSUB {
            j items -node $NODE4 -max_items 1
        }] -command [mymethod OnOwnV4 $command $onerror]
    }

    method OnOwnV4 {command onerror stanza} {
        set card ""
        set known 1
        if {[xsearch $stanza -get @type] eq "error"} {
            set err [stanza_error $stanza]
            set known [expr {[dict get $err condition] eq "item-not-found"}]
            if {!$known && ($TempOff
                    || [dict get $err condition] ni {feature-not-implemented service-unavailable})} {
                if {$onerror ne ""} { {*}$onerror [ErrorText $err] }
                return
            }
        } else {
            set item [lindex [xsearch $stanza pubsub items item] end]
            if {$item ne ""} { set card [lindex [xsearch $item vcard -ns $NS4] 0] }
        }
        set own [$client bare]
        set before [$self Fields $own]
        set OwnV4 $card
        set OwnV4Known $known
        $self Keep $own v4 $card
        $self Announce $own $before
        if {$command ne ""} { {*}$command }
    }

    # Our PEP service is known: read our own item and who may read it.
    method OnOwnInfo {args} {
        if {[dict getdef $args -pep ""] ne "supported"} return
        $self FetchOwnV4
        $client iq request -type get -payload [j pubsub -ns $NS_OWNER {
            j configure -node $NODE4
        }] -command [mymethod OnOwnConfig]
    }

    # The node's access model, as `access` has it: open is public, any
    # narrower model (presence, roster, whitelist, authorize) contacts.
    method OnOwnConfig {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} return
        set x [xsearch $stanza pubsub configure x -ns jabber:x:data -get node]
        if {$x eq ""} return
        set model ""
        foreach f [dict get [::tacky::forms::parse $x] fields] {
            if {[dict get $f var] eq "pubsub#access_model"} {
                set model [lindex [dict get $f value] 0]
            }
        }
        if {$model eq ""} return
        $self KeepAccess [expr {$model eq "open" ? "public" : "contacts"}]
    }

    # A vCard4 event (pubsub.tcl has judged the sender): the newest item is
    # the card; a retraction, purge or deletion leaves none.
    method OnV4Event {stanza} {
        set from [jid norm [jid bare [xsearch $stanza -get @from]]]
        set event [lindex [xsearch $stanza event] 0]
        set own [expr {$from eq [$client bare]}]
        if {[llength [xsearch $event purge]] || [llength [xsearch $event delete]]
                || [llength [xsearch $event items retract]]} {
            set card ""
        } else {
            set item [lindex [xsearch $event items item] end]
            if {$item eq ""} return
            set card [lindex [xsearch $item vcard -ns $NS4] 0]
            if {$card eq ""} {
                jlog debug "vcard: ignoring an item from '$from' with no <vcard xmlns='$NS4'/>"
                return
            }
        }
        set before [$self Fields $from]
        $self Keep $from v4 $card
        if {$own} {
            set OwnV4 $card
            set OwnV4Known 1
        }
        $self Announce $from $before
        # A name field the new item leaves empty is filled from the
        # vcard-temp copy we hold (merge), which the person may have
        # changed with it: asked again, so a cleared name does not come
        # back from the older copy (a nickname cleared with
        # an empty item and an empty <NICKNAME/> stayed in Contact info).
        if {!$own} {
            set temp [$self Stored $from temp]
            if {$temp ne ""} {
                set p4 [::tacky::vcardmap::parse4 $card]
                set pt [::tacky::vcardmap::parseTemp $temp]
                foreach f {fn given family nickname} {
                    if {[dict get $p4 $f] eq "" && [dict get $pt $f] ne ""} {
                        $self Refresh $from temp "" ""
                        break
                    }
                }
            }
        }
    }

    # XEP-0153: a contact's presence carried a photo hash (presence.tcl
    # calls this for contacts and our own account). A hash that moved says
    # the vcard-temp changed: one we hold a copy of is asked again. The
    # first hash seen of a JID this session only records it.
    method PhotoHash {jid stanza} {
        set x [lindex [xsearch $stanza x -ns vcard-temp:x:update] 0]
        if {$x eq "" || ![llength [xsearch $x photo]]} return
        set hash [string trim [xsearch $x photo -get body]]
        set jid [jid norm [jid bare $jid]]
        if {$jid eq [$client bare]} return
        set seen [dict exists $PhotoHashes $jid]
        set moved [expr {$seen && [dict get $PhotoHashes $jid] ne $hash}]
        dict unset PhotoHashes $jid
        dict set PhotoHashes $jid $hash
        if {[dict size $PhotoHashes] > $MaxHashes} {
            dict unset PhotoHashes [lindex [dict keys $PhotoHashes] 0]
        }
        if {$moved && [$self Stored $jid temp] ne ""} {
            $self Refresh $jid temp "" ""
        }
    }

    # -- profile visibility (since 1.2.1) --------------------------------
    #
    # contacts, basic (picture and nickname public) or public, kept as
    # module state vcard/visibility once chosen.

    typevariable PICTURE_NODES {urn:xmpp:avatar:data urn:xmpp:avatar:metadata
        http://jabber.org/protocol/nick}

    # The level of a set_visibility still under way, "" with none: what is
    # published meanwhile goes by it already.
    variable AskedLevel ""

    method Chosen {} {
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] vcard visibility]}
        expr {$v in {contacts basic public} ? $v : ""}
    }

    tackymethod visibility {args} {
        set v [$self Chosen]
        if {$v ne ""} { return $v }
        expr {[$self Access] eq "public" ? "public" : "contacts"}
    }

    # The publish-options the avatar's and the nick's publishes carry: none
    # until a level is chosen (the server's default model, presence on the
    # usual servers), then its access model.
    method PictureFields {} {
        set v $AskedLevel
        if {$v eq ""} { set v [$self Chosen] }
        if {$v eq ""} { return {} }
        list pubsub#access_model [expr {$v eq "contacts" ? "presence" : "open"}]
    }

    method set_visibility {args} {
        set level [dict getdef $args -level ""]
        if {$level ni {contacts basic public}} {
            error "level must be contacts, basic or public, not \"$level\""
        }
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client vcard set_visibility $command \
            [dict getdef $args -onerror ""]]
        set AskedLevel $level
        # A wider level is kept before the first node opens: broken off
        # half way, `visibility` must not say less than what is open.
        set wide {contacts basic public}
        if {[lsearch $wide $level] > [lsearch $wide [$self visibility]]} { $self StoreLevel $level }
        set onerror [mymethod VisibilityRefused $level $onerror]
        set nodes [expr {[$client pubsub pep] eq "unsupported" ? {} : $PICTURE_NODES}]
        $self VisibilityNodes $nodes [expr {$level eq "contacts" ? "presence" : "open"}] \
            [mymethod VisibilityCard $level $command $onerror] $onerror
    }

    method VisibilityRefused {level onerror args} {
        if {$AskedLevel eq $level} { set AskedLevel "" }
        if {$onerror ne ""} { {*}$onerror {*}$args }
    }

    # The level, kept once the server has taken all of it (a wider one from
    # the start): `visibility` never says less than what is open.
    method KeepLevel {level command args} {
        if {$AskedLevel eq $level} { set AskedLevel "" }
        $self StoreLevel $level
        if {$command ne ""} { {*}$command "" }
    }

    method StoreLevel {level} {
        [$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] vcard visibility $level]]
    }

    # Each node that is there reconfigured in turn; one not there is
    # skipped: its first publish carries the model. Any other answer to the
    # request for its form (a refusal, a fault, none in time) leaves the
    # node as it was, maybe open to everyone, so it fails the call.
    method VisibilityNodes {nodes model done onerror args} {
        if {![llength $nodes]} { {*}$done; return }
        set node [lindex $nodes 0]
        set rest [lrange $nodes 1 end]
        $client iq request -type get \
            -payload [j pubsub -ns http://jabber.org/protocol/pubsub#owner { j configure -node $node }] \
            -command [mymethod OnVisibilityForm $node $rest $model $done $onerror]
    }

    method OnVisibilityForm {node rest model done onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            jlog inform "vcard: $node not reconfigured ([stanza_error_text $stanza])"
            if {[dict get [stanza_error $stanza] condition] eq "item-not-found"} {
                $self VisibilityNodes $rest $model $done $onerror
            } else {
                {*}$onerror "vcard set_visibility: $node could not be changed: [stanza_error_text $stanza]"
            }
            return
        }
        $client pubsub set_configuration -jid [$client bare] -node $node \
            -values [list pubsub#access_model $model] \
            -command [mymethod VisibilityNodes $rest $model $done $onerror] \
            -onerror $onerror
    }

    method VisibilityCard {level command onerror args} {
        set access [expr {$level eq "public" ? "public" : "contacts"}]
        set done [mymethod KeepLevel $level $command]
        if {[$self Fields [$client bare]] eq "" && !$OwnV4Known} {
            $self KeepAccess $access
            {*}$done
            return
        }
        $self set -access $access -command $done -onerror $onerror
    }

    # vcard set ?-FIELD VALUE ..? ?-access contacts|public?: the fields given
    # replaced on both our cards; every other field and element kept. The
    # vCard4 item goes to PEP first, at access_model presence (contacts) or
    # open (public); then the vcard-temp is written to mirror it, whole for
    # public and only FN, N and NICKNAME for contacts (vcard-temp is
    # anyone's to read), unless the server converts vcard-temp from the
    # vCard4 node itself (XEP-0398), where the vCard4 item is all. With no
    # -access the last choice stays (contacts when none is known). On a
    # server with no PEP only a public profile can be written (vcard-temp
    # alone). Answers the profile as `get` has our own.
    method set {args} {
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client vcard set \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        set access [dict getdef $args -access ""]
        if {$access ni {"" contacts public}} {
            error "access must be contacts or public, not \"$access\""
        }
        set given {}
        foreach f [concat $::tacky::vcardmap::TEXT $::tacky::vcardmap::LISTS url] {
            if {[dict exists $args -$f]} { dict set given $f [dict get $args -$f] }
        }
        set changes [::tacky::vcardmap::Changes $given]
        foreach {f v} $changes {
            if {$f in $::tacky::vcardmap::LISTS} {
                if {[llength $v] > $::tacky::vcardmap::MaxList} {
                    error "$f: at most $::tacky::vcardmap::MaxList entries"
                }
                foreach x $v {
                    if {[string length $x] > $::tacky::vcardmap::MaxText} { error "$f: an entry is too long" }
                }
            } else {
                set max [expr {$f eq "desc" ? $::tacky::vcardmap::MaxNote : $::tacky::vcardmap::MaxText}]
                if {[string length $v] > $max} { error "$f: longer than $max characters" }
            }
        }
        set next [mymethod SetOwnV4 $changes $access $command $onerror]
        if {$CachedVCard eq ""} {
            $self Fetch $next $onerror $next
        } else {
            {*}$next
        }
    }

    method SetOwnV4 {changes access command onerror} {
        set next [mymethod SetPublish4 $changes $access $command $onerror]
        if {!$OwnV4Known} {
            $self FetchOwnV4 $next $onerror
        } else {
            {*}$next
        }
    }

    method SetPublish4 {changes access command onerror} {
        if {$access eq ""} { set access [$self Access] }
        if {$access eq ""} { set access contacts }
        if {[$client pubsub pep] eq "unsupported"} {
            if {$access eq "contacts"} {
                if {$onerror ne ""} {
                    {*}$onerror "The server offers no PEP service: only a public profile can be written"
                }
                return
            }
            if {$TempOff} {
                if {$onerror ne ""} { {*}$onerror $NO_CARDS }
                return
            }
            $self SetTemp $changes $access $command $onerror
            return
        }
        $self Publish4 $changes $access 0 [mymethod OnSet4 $access $command $onerror]
    }

    # Publish our vCard4 item: $changes applied to the card as held when it
    # goes out, at $access, then {*}$done card stanza. One at a time: a
    # publish refused for its options is configured and sent again by
    # pubsub.tcl, and a second card sent meanwhile would land before that
    # retry, which would then put the older card back over it. A $mirror
    # (what a vcard-temp write carries into the item) whose changes the
    # item already holds is not sent: a server that converts vcard-temp
    # into vCard4 (Prosody's mod_vcard_legacy) has announced that item to
    # us before answering the write, and publishing it back is an echo that
    # can only lose to the server's own (a node configured otherwise).
    method Publish4 {changes access mirror done} {
        lappend V4Queue [list $changes $access $mirror $done]
        if {!$V4Busy} { $self Next4 }
    }

    method Next4 {} {
        while {[llength $V4Queue]} {
            lassign [lindex $V4Queue 0] changes access mirror done
            set V4Queue [lrange $V4Queue 1 end]
            if {$mirror && ($OwnV4 eq "" || [Holds $OwnV4 $changes])} continue
            set card [::tacky::vcardmap::apply4 $OwnV4 $changes]
            set model [expr {$access eq "public" ? "open" : "presence"}]
            set V4Busy 1
            $client pubsub publishItem $NODE4 [j item -id current { j #as-is $card }] \
                [list pubsub#access_model $model] [mymethod OnPublished4 $card $done]
            return
        }
    }

    method OnPublished4 {card done stanza} {
        set V4Busy 0
        try {
            {*}$done $card $stanza
        } finally {
            $self Next4
        }
    }

    # Whether the vCard4 $card already has every field of $changes (as
    # vcardmap Changes answers them) at that value.
    proc Holds {card changes} {
        set p [::tacky::vcardmap::parse4 $card]
        dict for {f v} $changes {
            if {![dict exists $p $f] || [dict get $p $f] ne $v} { return 0 }
        }
        return 1
    }

    method OnSet4 {access command onerror card stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            if {$onerror ne ""} { {*}$onerror [ErrorText [stanza_error $stanza]] }
            return
        }
        set own [$client bare]
        set before [$self Fields $own]
        set OwnV4 $card
        set OwnV4Known 1
        $self Keep $own v4 $card
        $self Announce $own $before
        $self KeepAccess $access
        # vcard-temp mirrors the item now published: every field it holds.
        set all [::tacky::vcardmap::parse4 $card]
        dict unset all url
        $self SetTemp [::tacky::vcardmap::Changes $all] $access $command $onerror
    }

    # A server with XEP-0398's urn:xmpp:pep-vcard-conversion:0 may build
    # the vcard-temp copy from the PEP nodes itself: Prosody's
    # mod_vcard_legacy does, for the whole profile. XEP-0398 covers only the
    # avatar, though, and ejabberd (and anotherim-server), which advertise
    # it, convert the avatar alone, so a vcard-temp-only reader (Kaidan
    # 0.16) found no name there. Our vcard-temp is read
    # again instead (SetTempConverted): when it already holds the name
    # fields the item now has, the server converted and nothing is written;
    # else FN, N and NICKNAME are written to it, as a server without the
    # feature has the name written. Under "contacts only" the rest of the
    # promise rests on the bridge serving vcard-temp by the vCard4 node's
    # presence access model, which XEP-0398 does not require and libtacky
    # cannot check (L11: documented, not
    # verified; Prosody's mod_vcard_legacy is the case in point).
    method SetTemp {changes access command onerror} {
        if {$TempOff} {
            # The item is the whole profile now: the copy kept of a
            # vcard-temp the server had once fills in no name any more.
            set own [$client bare]
            set before [$self Fields $own]
            $self Keep $own temp ""
            $self Announce $own $before
            $self AnswerOwn $command
            return
        }
        $self InLine [mymethod WriteTemp $changes $access $command $onerror] $onerror
    }

    method WriteTemp {changes access command onerror} {
        if {$CachedVCard eq ""} {
            # Dropped since (another write refused, the link lost): never
            # written from nothing over a card not read.
            $self ReadInLine [mymethod WriteTemp $changes $access $command $onerror] $onerror \
                [mymethod SetTemp $changes $access $command $onerror]
            return
        }
        if {[$client pubsub ownFeature $CONVERSION] eq "supported"} {
            $self ReadInLine [mymethod SetTempConverted $changes $access $command $onerror] $onerror
            return
        }
        set card [::tacky::vcardmap::applyTemp $CachedVCard $changes $access]
        if {$card eq $CachedVCard} {
            $self Over [mymethod AnswerOwn $command]
            return
        }
        $client iq request -type set -payload $card \
            -command [mymethod Over [mymethod OnSetTemp $card $command $onerror]]
    }

    # The name of $changes written to our vcard-temp, just read again, on a
    # converting server that left it out (SetTemp).
    method SetTempConverted {changes access command onerror} {
        set names {}
        foreach f {fn given family nickname} {
            if {[dict exists $changes $f]} { dict set names $f [dict get $changes $f] }
        }
        # Converted when all four fields are ours: a vcard-temp write on a
        # server that converts it back into the vCard4 item
        # (mod_vcard_legacy) would put a narrower card over the item, so
        # nothing is written where the server shows it has our name; one
        # field that differs shows a server that converts the avatar alone
        # (issue #123).
        set held [::tacky::vcardmap::parseTemp $CachedVCard]
        set converted 1
        set n [expr {$OwnV4 eq "" ? "" : [lindex [::tacky::vcardmap::Kids $OwnV4 n] 0]}]
        dict for {f v} $names {
            if {[dict get $held $f] eq $v} continue
            # Of several <given/>s or <surname/>s mod_vcard_legacy converts
            # the first.
            if {$n ne "" && $f in {given family}} {
                set all [::tacky::vcardmap::Values4 $n [dict get {given given family surname} $f]]
                if {[llength $all] > 1 && [dict get $held $f] eq [lindex $all 0]} continue
            }
            set converted 0
        }
        if {$converted} {
            $self Over [mymethod AnswerOwn $command]
            return
        }
        set card [::tacky::vcardmap::applyTemp $CachedVCard $names $access]
        $client iq request -type set -payload $card \
            -command [mymethod Over [mymethod OnSetTemp $card $command $onerror]]
    }

    method OnSetTemp {card command onerror stanza} {
        # The item is published: a mirror the server does not offer is no
        # failure.
        if {[$self NotOffered $stanza] && $OwnV4 ne ""} { $self AnswerOwn $command; return }
        if {[xsearch $stanza -get @type] ne "result"} {
            set CachedVCard ""
            if {$onerror ne ""} { {*}$onerror [ErrorText [stanza_error $stanza]] }
            return
        }
        set own [$client bare]
        set before [$self Fields $own]
        set CachedVCard $card
        $self Keep $own temp $card
        $self Announce $own $before
        $client emit vcard <Update>
        $self AnnouncePhoto
        $self AnswerOwn $command
    }

    # The older vcard-temp writers (set_name, set_nick, set_fields) carry
    # what they changed into our vCard4 item too, when we have one, so the
    # profile others read first does not keep the old value. Nothing is
    # created where there is no item; a refusal is only logged.
    method MirrorV4 {changes} {
        if {$OwnV4 eq "" || [$client pubsub pep] eq "unsupported"} return
        set access [$self Access]
        if {$access eq ""} { set access contacts }
        $self Publish4 [::tacky::vcardmap::Changes $changes] $access 1 [mymethod OnMirrored]
    }

    method OnMirrored {card stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            jlog warn "vcard: the vCard4 item kept its old fields: [ErrorText [stanza_error $stanza]]"
            return
        }
        set own [$client bare]
        set before [$self Fields $own]
        set OwnV4 $card
        $self Keep $own v4 $card
        $self Announce $own $before
    }
}
