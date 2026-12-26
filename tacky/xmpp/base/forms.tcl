# Until 2026-10-07 this was lib/backend/modules/form.tcl, among backend's client
# modules, although it is a pure protocol helper with no client and no backend
# in it; moved here as forms.tcl, sourced by xmpp.tcl after node.tcl and
# xsearch.tcl, so a host with no backend (a component) can use it too. The
# namespace and its commands are unchanged.
#
# XEP-0004 data forms as plain dicts. A form has a type (form/submit/cancel/
# result), optional title and instructions (every <instructions> of the form,
# one per line), a fields list, and for a result
# form the table it reports (XEP-0004 3.4): `reported`, the columns as
# {var type label} dicts, and `items`, one row per <item>, each a list of
# {var value} dicts (value a list, like a field's). Each field is a dict of
# var, type, label, required, desc (the <desc> body, "" when absent) and value
# (always a list of strings, so single and multi-value fields read the same),
# plus optional options and media. The media dict is a reference (XEP-0221):
# {cid type} for XEP-0231 bits of binary, whose byte payload lives with
# whoever owns the form, not in here; and/or {uri uri_type uris} for an
# https rendering the host may fetch (plain http: is passed over); width and
# height when the element gave them.
#
# A field's var is its key, and what an answer is sent under. A fixed field
# may have none (XEP-0004 3.2) and gets a synthetic _fixedN key, never sent
# as a submission (serialize drops every fixed field) and never written as
# a `var` attribute (offer writes the field, not the synthetic key); any
# other field without one is kept for display with var "" and is never
# written by either (nothing could answer to it). Boolean values read and
# go up as 1 or 0, whatever spelling (true/false) came.
#
#   ::tacky::forms::parse NODE          -> form dict, from an <x jabber:x:data> node
#   ::tacky::forms::serialize FORM      -> a bare submit <x> node (the answer a
#                                          client sends; fixed fields dropped)
#   ::tacky::forms::offer FORM          -> an <x> node as the form's owner offers
#                                          it (a component's ad-hoc stage), media too
#   ::tacky::forms::apply FORM VALUES   -> FORM filled from {var value ..}, type submit
#   ::tacky::forms::unknown FORM VALUES -> the vars of VALUES with something in
#                                          them that no field of FORM has, which
#                                          apply passes over
#   ::tacky::forms::validate FORM       -> one line per problem, "" when none
#   ::tacky::forms::restore OLD NEW     -> NEW with OLD's values in its empty fields
#   ::tacky::forms::mediaMap FORM       -> {cid var ..} of the fields with media
#   ::tacky::forms::fromRegister QUERY  -> the <x> of a jabber:iq:register query
#                                          (XEP-0077): its data form, else its
#                                          legacy fields made into one
#   ::tacky::forms::registerForm QUERY  -> that <x> parsed, with `legacy` 1 when
#                                          it was made from the legacy fields
#   ::tacky::forms::toRegister FORM     -> the <query jabber:iq:register> that
#                                          answers a filled FORM: the legacy
#                                          field elements when its `legacy` is
#                                          1, else the data form

namespace eval ::tacky {}
namespace eval ::tacky::forms {}

# XML <x jabber:x:data> node -> form dict.
proc ::tacky::forms::parse {formNode} {
    set type [xsearch $formNode -get @type]
    if {$type eq ""} {
        set type form
    }
    set form [dict create type $type fields {}]

    set title [xsearch $formNode title -get body]
    if {$title ne ""} {
        dict set form title $title
    }
    # XEP-0004 3.1: a form may carry several <instructions>, each a line.
    set instructions [xsearch $formNode instructions -gather body]
    if {[llength $instructions]} {
        dict set form instructions [join $instructions \n]
    }

    set fields {}
    set fixedCounter 0
    foreach fieldNode [xsearch $formNode field] {
        set ftype [xsearch $fieldNode -get @type]
        if {[dict exists $fieldNode attrs var] && [dict get $fieldNode attrs var] ne ""} {
            set var [dict get $fieldNode attrs var]
        } elseif {$ftype eq "fixed"} {
            # var is optional for fixed fields; synthesise an internal key
            set var _fixed[incr fixedCounter]
        } else {
            # Required on every other field: nothing can answer this one.
            set var ""
        }

        set field [dict create var $var type text-single]
        foreach k {type label} {
            if {[dict exists $fieldNode attrs $k]} {
                dict set field $k [dict get $fieldNode attrs $k]
            }
        }
        if {![dict exists $field label]} {
            dict set field label $var
        }
        dict set field required [expr {[xsearch $fieldNode required] ne ""}]

        # Values are always a list, one element per <value> child.
        set vals {}
        xsearch $fieldNode value -script vnode {
            lappend vals [xsearch $vnode -get body]
        }
        if {[dict get $field type] eq "boolean"} {
            set vals [lmap v $vals { Boolean $v }]
        }
        dict set field value $vals

        # Options (list-single / list-multi)
        set opts {}
        foreach optNode [xsearch $fieldNode option] {
            set optLabel [xsearch $optNode -get @label]
            set optValue [xsearch $optNode value -get body]
            if {$optLabel eq ""} {
                set optLabel $optValue
            }
            lappend opts [dict create label $optLabel value $optValue]
        }
        if {[llength $opts] > 0} {
            dict set field options $opts
        }

        # <desc>: the field's help text (XEP-0004 3.2), "" when it has none.
        dict set field desc [string trim [xsearch $fieldNode desc -get body]]

        # Media (XEP-0221): a <media> holds one <uri> per rendering. The
        # first cid: one (XEP-0231, the payload inline in the same stanza)
        # is ours to decode, as `cid` and `type`. Every https: one is kept in
        # `uris` as {type uri}, the first also as `uri` and `uri_type`, for
        # the host, which may fetch it through `http download` -- the
        # account's HTTP rules, its pins and https only -- when the user
        # wants it (a XEP-0158 challenge often offers the image both ways, or
        # only by URL); Tacky never dials a URL a form names by itself (a
        # captcha service would learn the address of whoever merely looked
        # at the form). Plain http: and other schemes are passed over. The
        # <media>'s width and height (the rendering's size in pixels) ride
        # along when given. Never an error: this runs inside an iq callback,
        # and a throw there would leave the host's request unanswered.
        set mediaNode [xsearch $fieldNode media -get node]
        if {$mediaNode ne ""} {
            set media {}
            set uris {}
            foreach uriNode [xsearch $mediaNode uri] {
                set uri [string trim [dict get $uriNode body]]
                set utype [xsearch $uriNode -get @type]
                if {[regexp {^cid:(.+)$} $uri -> cid]} {
                    if {![dict exists $media cid]} {
                        dict set media cid $cid
                        dict set media type $utype
                    }
                } elseif {[regexp -nocase {^https://[^\s]+$} $uri]} {
                    lappend uris [dict create type $utype uri $uri]
                }
            }
            if {[llength $uris]} {
                if {![dict exists $media type]} {
                    dict set media type [dict get [lindex $uris 0] type]
                }
                dict set media uri [dict get [lindex $uris 0] uri]
                dict set media uri_type [dict get [lindex $uris 0] type]
                dict set media uris $uris
            }
            if {[dict exists $media cid] || [dict exists $media uri]} {
                foreach dim {width height} {
                    set v [string trim [xsearch $mediaNode -get @$dim]]
                    # xs:unsignedShort (XEP-0221 §6), and 0 sizes nothing.
                    if {[regexp {^[0-9]{1,5}$} $v] && $v > 0 && $v <= 65535} {
                        dict set media $dim $v
                    }
                }
                dict set field media $media
            }
        }

        lappend fields $field
    }
    dict set form fields $fields

    # A result form's table (XEP-0004 3.4): <reported> names the columns,
    # each <item> is one row of <field>s. Both empty on any other form.
    set reported {}
    xsearch $formNode reported field -script f {
        set var [xsearch $f -get @var]
        set label [xsearch $f -get @label]
        if {$label eq ""} { set label $var }
        set ftype [xsearch $f -get @type]
        if {$ftype eq ""} { set ftype text-single }
        lappend reported [dict create var $var type $ftype label $label]
    }
    dict set form reported $reported
    set items {}
    xsearch $formNode item -script itemNode {
        set row {}
        xsearch $itemNode field -script f {
            set vals {}
            xsearch $f value -script vnode {
                lappend vals [xsearch $vnode -get body]
            }
            lappend row [dict create var [xsearch $f -get @var] value $vals]
        }
        lappend items $row
    }
    dict set form items $items
    return $form
}

# XEP-0004 3.3: a boolean is 0, 1, false or true; the dicts say 1 or 0.
# Anything else is kept as it came, for validate to name.
proc ::tacky::forms::Boolean {v} {
    switch -- [string tolower [string trim $v]] {
        1 - true { return 1 }
        0 - false { return 0 }
    }
    return $v
}

# Shared by serialize and offer: a result form's <reported> columns and
# <item> rows (XEP-0004 3.4), as ready-made nodes for `j #as-is`. Empty for
# any other type. A table built by hand may leave out what parse always
# fills in: a column's type is text-single then, an empty label is not
# written, and a row's field without a value has no <value/>.
proc ::tacky::forms::TableNodes {form} {
    if {![dict exists $form type] || [dict get $form type] ne "result"} { return {} }
    set nodes {}
    set reported [dict getdef $form reported {}]
    if {[llength $reported]} {
        lappend nodes [j reported {
            foreach col $reported {
                set col [dict merge {var "" type text-single label ""} $col]
                set colArgs [list -var [dict get $col var] -type [dict get $col type]]
                if {[dict get $col label] ne ""} { lappend colArgs -label [dict get $col label] }
                j field {*}$colArgs
            }
        }]
    }
    foreach row [dict getdef $form items {}] {
        lappend nodes [j item {
            foreach f $row {
                set f [dict merge {var "" value {}} $f]
                j field -var [dict get $f var] {
                    foreach v [dict get $f value] { j value -body $v }
                }
            }
        }]
    }
    return $nodes
}

# form dict -> a bare submit <x> node; the caller adds the <query> wrapper.
# Fixed fields are dropped, hidden ones kept so FORM_TYPE round-trips, and a
# field with no var is never sent. A cancel carries no fields (XEP-0004 3.1:
# the form-submitting entity is only saying it will not fill it in). A
# result form's <reported> and <item> rows go up too (XEP-0004 3.4,
# TableNodes above) -- a form-submitting entity may itself be answering a
# search with results of its own (XEP-0055).
proc ::tacky::forms::serialize {form} {
    set type [dict getdef $form type submit]
    if {$type eq "form"} {
        set type submit
    }
    j x -ns jabber:x:data -type $type {
        if {$type ne "cancel"} {
            foreach field [dict get $form fields] {
                if {[dict get $field type] eq "fixed" || [dict get $field var] eq ""} {
                    continue
                }
                j field -type [dict get $field type] -var [dict get $field var] {
                    foreach v [dict get $field value] {
                        j value -body $v
                    }
                }
            }
            foreach n [TableNodes $form] { j #as-is $n }
        }
    }
}

# form dict -> an <x jabber:x:data> node as the entity that owns the form
# offers it (the ad-hoc responder's use, XEP-0050): type kept as given
# (form or result; "form" when absent), <title>, one <instructions> per
# line (the reverse of parse's join), every field including fixed ones --
# a synthetic _fixedN var (parse's own marker for a fixed field the XML
# gave none) is never written as `var`, and any other field whose var is
# truly "" (nothing could ever answer it) is left out entirely, as
# serialize does.
# Each field carries its type, var, a label only when it differs from the
# var (parse's fallback made them equal otherwise), <desc> when it has
# one, <required/> when set, every value (a fixed field's constant one
# included), and one <option label=L><value>V</value></option> per option
# (XEP-0004 3.3). A fixed field built by hand with no var at all (XEP-0004
# 3.2 lets it have none: a heading, a line of text) is written without one. A result form's <reported> and <item> rows (XEP-0004 3.4)
# are appended, through the same TableNodes serialize uses.
#
# A field's `media` (XEP-0221) is written as a <media
# xmlns='urn:xmpp:media-element'> after <desc> and <required/>, one <uri
# type=T> per rendering (MediaUris), with width and height when the dict has
# them: parse's own shape, so parse[offer[form]] keeps it. The payload is
# not here: a cid: rendering's bytes are the host's to serve (XEP-0231,
# urn:xmpp:bob), an https one's the host's server's.
# A field's `media` dict (parse's shape, above) as what offer writes:
# {{{uri U type T} ..} {-width W -height H}}. The cid: rendering first (the
# payload the host serves over XEP-0231), then every one in `uris`, else the
# single `uri`/`uri_type`. Every rendering needs its MIME type (XEP-0221's
# <uri type>), and a media dict with none to write is the host's bug: an
# error, like any other form that cannot go on the wire.
proc ::tacky::forms::MediaUris {field} {
    set media [dict get $field media]
    set var [dict get $field var]
    set uris {}
    if {[dict exists $media cid] && [dict get $media cid] ne ""} {
        set type [dict getdef $media type ""]
        lappend uris [dict create uri cid:[dict get $media cid] type $type]
    }
    if {[dict exists $media uris] && [llength [dict get $media uris]]} {
        foreach u [dict get $media uris] {
            if {[catch {dict size $u}] || ![dict exists $u uri]} {
                error "offer: field \"$var\": every media uris entry needs a uri"
            }
            lappend uris [dict create uri [dict get $u uri] \
                type [dict getdef $u type ""]]
        }
    } elseif {[dict exists $media uri] && [dict get $media uri] ne ""} {
        lappend uris [dict create uri [dict get $media uri] \
            type [dict getdef $media uri_type ""]]
    }
    if {![llength $uris]} {
        error "offer: field \"$var\": its media names no cid, uri or uris"
    }
    foreach u $uris {
        if {[dict get $u type] eq ""} {
            error "offer: field \"$var\": media \"[dict get $u uri]\" has no type"
        }
    }
    set dims {}
    foreach dim {width height} {
        if {[dict exists $media $dim]} {
            set v [dict get $media $dim]
            if {![regexp {^[0-9]{1,5}$} $v] || $v <= 0 || $v > 65535} {
                error "offer: field \"$var\": media $dim must be an integer from 1 to 65535"
            }
            lappend dims -$dim $v
        }
    }
    return [list $uris $dims]
}

proc ::tacky::forms::offer {form} {
    set type [dict getdef $form type ""]
    if {$type eq ""} { set type form }
    j x -ns jabber:x:data -type $type {
        if {[dict exists $form title] && [dict get $form title] ne ""} {
            j title -body [dict get $form title]
        }
        if {[dict exists $form instructions] && [dict get $form instructions] ne ""} {
            foreach line [split [dict get $form instructions] \n] {
                j instructions -body $line
            }
        }
        # A field built by hand may leave out what parse always fills in.
        foreach field [dict getdef $form fields {}] {
            set field [dict merge {var "" type text-single desc "" required 0 value {}} $field]
            set var [dict get $field var]
            set ftype [dict get $field type]
            if {$var eq "" && $ftype ne "fixed"} continue
            set opts [list -type $ftype]
            if {$var ne "" && !($ftype eq "fixed" && [regexp {^_fixed[0-9]+$} $var])} { lappend opts -var $var }
            if {[dict exists $field label] && [dict get $field label] ne $var
                    && [dict get $field label] ne ""} {
                lappend opts -label [dict get $field label]
            }
            set media [if {[dict exists $field media]} {MediaUris $field}]
            j field {*}$opts {
                set desc [dict get $field desc]
                if {$desc ne ""} { j desc -body $desc }
                if {[dict get $field required]} { j required }
                if {$media ne ""} {
                    lassign $media muris mdims
                    j media -ns urn:xmpp:media-element {*}$mdims {
                        foreach u $muris { j uri -type [dict get $u type] -body [dict get $u uri] }
                    }
                }
                foreach v [dict get $field value] { j value -body $v }
                if {[dict exists $field options]} {
                    foreach opt [dict get $field options] {
                        set oopts {}
                        if {[dict exists $opt label] && [dict get $opt label] ne ""} {
                            lappend oopts -label [dict get $opt label]
                        }
                        j option {*}$oopts {
                            j value -body [dict get $opt value]
                        }
                    }
                }
            }
        }
        foreach n [TableNodes $form] { j #as-is $n }
    }
}

# Fill field values from a {var value ...} map and mark the form submit.
# Multi-value types take the input as a list; others keep it as one value.
# A boolean's answer is normalised to 1 or 0.
proc ::tacky::forms::apply {form values} {
    dict set form type submit
    set fields {}
    foreach field [dict get $form fields] {
        set var [dict get $field var]
        if {$var ne "" && [dict exists $values $var]} {
            set raw [dict get $values $var]
            if {[dict get $field type] in {list-multi jid-multi text-multi}} {
                dict set field value $raw
            } elseif {[dict get $field type] eq "boolean"} {
                dict set field value [list [Boolean $raw]]
            } else {
                dict set field value [list $raw]
            }
        }
        lappend fields $field
    }
    dict set form fields $fields
    return $form
}

# The answers of a {var value ...} map that FORM has no field for: apply
# leaves them out, so a caller whose user gave them says so. An empty one
# answers nothing and is not named.
proc ::tacky::forms::unknown {form values} {
    set vars [lmap field [dict get $form fields] { dict get $field var }]
    set out {}
    dict for {var value} $values {
        if {$var ni $vars && [string trim $value] ne ""} { lappend out $var }
    }
    return $out
}

# What is wrong with a filled form before it goes up, as one line per
# problem ("" when nothing is): a required field left empty (XEP-0004 3.2),
# a boolean that is not one, a single-valued field given several values.
# The form-processing entity has the last word; this only spares a round
# trip for what it would refuse anyway.
proc ::tacky::forms::validate {form} {
    set problems {}
    foreach field [dict get $form fields] {
        set type [dict get $field type]
        if {$type eq "fixed" || [dict get $field var] eq ""} continue
        set label [dict get $field label]
        set vals [dict get $field value]
        if {[dict get $field required] && [string trim [join $vals ""]] eq ""} {
            lappend problems "$label is required"
            continue
        }
        if {$type in {list-multi jid-multi text-multi}} continue
        if {[llength $vals] > 1} {
            lappend problems "$label takes one value"
        } elseif {$type eq "boolean" && [llength $vals] && [lindex $vals 0] ni {0 1}} {
            lappend problems "$label is not a yes or no"
        }
    }
    return [join $problems \n]
}

# Copy field values from an old form into a refetched one, but only for fields
# that have no value yet in the new form. Preserves user input across a resend.
proc ::tacky::forms::restore {old new} {
    set oldvals {}
    foreach field [dict get $old fields] {
        if {[dict get $field var] ne "" && [llength [dict get $field value]] > 0} {
            dict set oldvals [dict get $field var] [dict get $field value]
        }
    }
    set fields {}
    foreach field [dict get $new fields] {
        set var [dict get $field var]
        if {$var ne "" && [llength [dict get $field value]] == 0 && [dict exists $oldvals $var]} {
            dict set field value [dict get $oldvals $var]
        }
        lappend fields $field
    }
    dict set new fields $fields
    return $new
}

# {cid var ...} lookup of the fields carrying media, for BOB payload matching.
proc ::tacky::forms::mediaMap {form} {
    set result {}
    foreach field [dict get $form fields] {
        if {[dict exists $field media cid]} {
            lappend result [dict get $field media cid] [dict get $field var]
        }
    }
    return $result
}

# -- XEP-0077 In-Band Registration -------------------------------------------
#
# One form for both ways a registration form comes (an account's at its
# server, register.tcl; a service's, such as a gateway's, search.tcl): a
# data form when the query carries one (XEP-0077 5), else the query's
# legacy field elements (3.1) made into a form of the same shape, each
# labelled by its element name, <password/> private, <key/> hidden (the
# server's token, returned as it came). Answered back the same way it came,
# which registerForm's `legacy` says and a host passes back with the form: a
# data form as a data form, all its fields with it, whether or not it has a
# FORM_TYPE; the elements as elements. A query with both is its data form (5:
# the legacy fields beside it are for a client that reads no form).

namespace eval ::tacky::forms {
    variable RegisterFields {
        username password nick name first last email address city state
        zip phone url date misc text key
    }
}

proc ::tacky::forms::fromRegister {query} {
    variable RegisterFields
    set x [xsearch $query x -ns jabber:x:data -get node]
    if {$x ne ""} { return $x }
    set instructions ""
    if {[xsearch $query instructions -get node] ne ""} {
        set instructions [xsearch $query instructions -get body]
    }
    # Only the 3.1 field elements are fields: <registered/>, <remove/>,
    # <data/> (XEP-0231), <x/> (an OOB redirect) and whatever else a server
    # adds are not questions for the user.
    set fields {}
    foreach child [dict get $query children] {
        set ctag [dict get $child tag]
        if {$ctag ni $RegisterFields || [dict get $child ns] ni {jabber:iq:register ""}} continue
        lappend fields $child
    }
    j x -ns jabber:x:data -type form {
        if {$instructions ne ""} {
            j instructions -body $instructions
        }
        foreach child $fields {
            set ctag [dict get $child tag]
            set ftype [switch -- $ctag {
                password { list text-private }
                key { list hidden }
                default { list text-single }
            }]
            set val [dict get $child body]
            j field -var $ctag -type $ftype -label $ctag {
                if {$val ne ""} {
                    j value -body $val
                }
            }
        }
    }
}

proc ::tacky::forms::registerForm {query} {
    set form [parse [fromRegister $query]]
    if {[xsearch $query x -ns jabber:x:data -get node] eq ""} { dict set form legacy 1 }
    return $form
}

proc ::tacky::forms::toRegister {form} {
    variable RegisterFields
    if {![string is true -strict [dict getdef $form legacy 0]]} {
        set x [serialize $form]
        return [j query -ns jabber:iq:register { j #as-is $x }]
    }
    j query -ns jabber:iq:register {
        foreach field [dict get $form fields] {
            set var [dict get $field var]
            # Only the 3.1 elements can carry an answer.
            if {$var ni $RegisterFields} continue
            set vals [dict get $field value]
            if {[llength $vals] > 0} {
                j $var -body [lindex $vals 0]
            } else {
                j $var
            }
        }
    }
}
