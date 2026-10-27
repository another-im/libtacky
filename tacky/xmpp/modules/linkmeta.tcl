if 0 {
    tacky_linkmeta - XEP-0511 Link Metadata, version 0.1.1 (2026-02-27).
    A skeleton since 1.1.6: nothing is sent, read or fetched.

    A link preview rides in the message beside the body as an
    <rdf:Description rdf:about=IRI> (http://www.w3.org/1999/02/22-rdf-syntax-ns#)
    of OpenGraph (https://ogp.me/ns#) properties: og:title, og:description,
    og:url, og:image (several), ogi:alt (https://ogp.me/ns#image:), og:video,
    og:type, og:site_name; one per link and language (xml:lang). The XEP
    defines no disco feature, and none is advertised.

    What it will do: under the setting `link_previews` (never, sender,
    always; reserved at 0.9.9-alpha6), attach a preview to a link we send
    (`sender`, `always`) and show those a received message carries
    (`always`) as Message.link_metadata. A received preview's image is shown
    only when it is a `data:` URI the sender attached: Tacky never fetches a
    URL a sender named (XEP-0511 7).

    Tacky API (reserved since 1.1.6, reserved.tcl):
        tacky linkmeta preview -acc $acc -url $url    -> LinkMetadata
            The preview Tacky would attach to $url, for a composer to show
            before the message goes. Answers "not implemented: linkmeta
            preview (XEP-0511; reserved in the API at 1.1.6)" and fetches
            nothing.

    The wire form, pure procs over nodes (called by nothing yet):
        linkmeta::description meta  -> the <rdf:Description/> of a dict
                                       {about IRI ?lang L? ?title T?
                                       ?description D? ?url U? ?images {I ..}?
                                       ?alt A? ?video V? ?type T? ?site_name S?}
        linkmeta::parse msgNode     -> the message's descriptions, in order,
                                       each that dict with every key present
                                       ('' or {} when absent); one with no
                                       rdf:about is skipped; at most 16
        linkmeta::to_link_metadata meta
                                    -> the LinkMetadata of one (url title
                                       description site image), image only a
                                       data: URI, else ''
}

namespace eval linkmeta {
    variable NS_RDF http://www.w3.org/1999/02/22-rdf-syntax-ns#
    variable NS_OG https://ogp.me/ns#
    variable NS_OGI https://ogp.me/ns#image:
    variable NS_XML http://www.w3.org/XML/1998/namespace
    # The single-valued og: properties, by dict key.
    variable PROPS {title title description description url url video video
                    type type site_name site_name}
    variable MAX 16
}

proc linkmeta::description {meta} {
    variable NS_RDF
    variable NS_OG
    variable NS_OGI
    variable NS_XML
    variable PROPS
    set about [dict getdef $meta about ""]
    if {$about eq ""} { error "a link description names its IRI (about)" }
    set d [j Description -ns $NS_RDF]
    dict set d attrs [list $NS_RDF about] $about
    if {[dict getdef $meta lang ""] ne ""} {
        dict set d attrs [list $NS_XML lang] [dict get $meta lang]
    }
    foreach key {title description url} {
        if {[dict getdef $meta $key ""] ne ""} {
            dict lappend d children [j [dict get $PROPS $key] -ns $NS_OG -body [dict get $meta $key]]
        }
    }
    foreach image [dict getdef $meta images {}] {
        dict lappend d children [j image -ns $NS_OG -body $image]
    }
    if {[dict getdef $meta alt ""] ne ""} {
        dict lappend d children [j alt -ns $NS_OGI -body [dict get $meta alt]]
    }
    foreach key {video type site_name} {
        if {[dict getdef $meta $key ""] ne ""} {
            dict lappend d children [j [dict get $PROPS $key] -ns $NS_OG -body [dict get $meta $key]]
        }
    }
    return $d
}

proc linkmeta::parse {msgNode} {
    variable NS_RDF
    variable NS_OG
    variable NS_OGI
    variable NS_XML
    variable PROPS
    variable MAX
    set out {}
    foreach d [dict getdef $msgNode children {}] {
        if {[dict get $d tag] ne "Description" || [dict get $d ns] ne $NS_RDF} continue
        set attrs [dict get $d attrs]
        set about [string trim [dict getdef $attrs [list $NS_RDF about] ""]]
        if {$about eq ""} continue
        set meta [dict create about $about lang [dict getdef $attrs [list $NS_XML lang] ""] \
            title "" description "" url "" images {} alt "" video "" type "" site_name ""]
        foreach p [dict getdef $d children {}] {
            set tag [dict get $p tag]
            set ns [dict get $p ns]
            set text [string trim [dict get $p body]]
            if {$ns eq $NS_OGI && $tag eq "alt"} {
                dict set meta alt $text
            } elseif {$ns ne $NS_OG} {
                continue
            } elseif {$tag eq "image"} {
                if {$text ne ""} { dict lappend meta images $text }
            } elseif {[dict exists $PROPS $tag]} {
                dict set meta [dict get $PROPS $tag] $text
            }
        }
        lappend out $meta
        if {[llength $out] >= $MAX} break
    }
    return $out
}

proc linkmeta::to_link_metadata {meta} {
    set image ""
    foreach i [dict getdef $meta images {}] {
        if {[string match -nocase data:* $i]} { set image $i; break }
    }
    dict create url [dict get $meta about] title [dict getdef $meta title ""] \
        description [dict getdef $meta description ""] \
        site [dict getdef $meta site_name ""] image $image
}

snit::type tacky_linkmeta {
    option -client -readonly yes

    constructor args {
        $self configurelist $args
    }

    tackymethod preview {args} {
        tacky_not_implemented "linkmeta preview" XEP-0511 1.1.6
    }

    # Store hooks of the skeleton, empty and called by nothing: where an
    # implementation will read a received message's descriptions into its
    # row (Message.link_metadata, under `link_previews`) and attach ours to
    # an outgoing one.
    method OnMessage {chat msgNode} {}
    method Attach {chat stanza} { return $stanza }
}
