#!/usr/bin/env tclsh
# xsearch - search and filter over node dicts.
#
# A node is what tacky/xmpp's `j` builds and what the stream core hands
# over for every stanza; there is no XML here and no text to parse -- this is
# dict navigation with a path syntax, which is why it stays in Tcl while the
# XML does not.
#
# Until 2026-10-07 this sat among backend's client modules
# (lib/backend/modules/xsearch.tcl), although it is a pure protocol helper with
# no client and no backend in it; moved here, sourced by xmpp.tcl after
# node.tcl, so a host with no backend (a component) can use it too. The
# command and its name are unchanged.
#
# Work with nodes as dicts:
# {tag name body text tail text children {list} ns {} attrs {key val ...}}
#
# The commands, global as the tree has always called them:
#
#   xsearch NODE ?FILTER ..? ?-gather FIELDS? ?-get FIELDS? ?-script VAR BODY?
#       -> the nodes the filters keep, in order; with -gather the FIELDS of
#          each, with -get those of the first ({} when none), with -script
#          BODY run once per node with VAR set to it and nothing returned
#       FILTER: a child tag, * (every child), N (the Nth child), @attr (has
#       the attribute), @attr VALUE (has it with that value), or -body, -ns,
#       -tag or -tail VALUE; FIELDS: one of body tag ns tail @attr node, or
#       a list of them
#   applyFilter NODES FILTER            -> the nodes one tag, *, N or @attr step keeps
#   filterByAttr NODES ATTR             -> the NODES that carry ATTR
#   filterByAttrValue NODES ATTR VALUE  -> the NODES whose ATTR is VALUE
#   filterByField NODES FIELD VALUE     -> the NODES whose FIELD (body ns tag tail) is VALUE
#   extractFields NODE FIELDS           -> FIELDS' values, a list (one field: its value)
#   extractSingleField NODE FIELD       -> one field's value, {} when absent
#   xsearch_general NODE ?FILTER ..? ?-gather FIELDS? ?-get FIELDS? ?-script VAR BODY?
#       -> what xsearch answers, by the general walk alone: xsearch answers
#          the shapes nearly every call has (-get FIELD, TAG, TAG -ns NS)
#          itself and hands every other call to this
#   xsearch_native                      -> nothing; puts the core extension's
#          faster xsearch in place of the Tcl one, where it is loaded

# Tcl 9 only (ROBOTS.md 2.1).

# Main xsearch implementation
# Usage: xsearch node ?filter ...? ?-gather fields? ?-get fields? ?-script varName body?

if 0 {
    # Get all id attrs
    xsearch $node level1 -gather @id

    # Get first level1's id attr  
    xsearch $node level1 -get @id

    # Find level1 tags where id="a"
    xsearch $node level1 @id a -get tag

    # Get all nested level2 bodies
    xsearch $node level1 level2 -gather body

    # Process each node
    xsearch $node level1 -script node {
        puts [dict get $node attrs id]
    }

    # Filter then navigate
    xsearch $node * @id a level2 @name first -get body
} 
# The shapes nearly every call has -- `-get FIELD`, `TAG`, `TAG -ns NS`,
# `TAG -get FIELD` and `TAG -ns NS -get FIELD`, with a plain tag and one
# plain field -- are answered here without the general walk below, which
# parses its arguments afresh each call: a catch-up asks some 60 of them per
# archived message. Anything else, and any tag or field these checks do not
# vouch for, takes the general walk, whose answer is the same
# (test_xsearch.tcl compares the two).
proc xsearch {node args} {
    switch -- [llength $args] {
        1 {
            set t [lindex $args 0]
            if {[info exists ::XsTag($t)] || [XsPlainTag $t]} {
                set out {}
                foreach c [dict get $node children] {
                    if {[dict get $c tag] eq $t} { lappend out $c }
                }
                return $out
            }
        }
        2 {
            lassign $args o f
            if {$o eq "-get" && ([info exists ::XsAttr($f)] || [XsPlainField $f])} {
                if {[set a $::XsAttr($f)] ne ""} { return [dict getdef $node attrs $a {}] }
                return [XsField $node $f]
            }
        }
        3 {
            lassign $args t o v
            if {$o eq "-ns" && ([info exists ::XsTag($t)] || [XsPlainTag $t])} {
                set out {}
                foreach c [dict get $node children] {
                    if {[dict get $c tag] eq $t && [dict getdef $c ns {}] eq $v && [dict exists $c ns]} {
                        lappend out $c
                    }
                }
                return $out
            }
            if {$o eq "-get" && ([info exists ::XsTag($t)] || [XsPlainTag $t])
                    && ([info exists ::XsAttr($v)] || [XsPlainField $v])} {
                foreach c [dict get $node children] {
                    if {[dict get $c tag] eq $t} {
                        if {[set a $::XsAttr($v)] ne ""} { return [dict getdef $c attrs $a {}] }
                        return [XsField $c $v]
                    }
                }
                return {}
            }
        }
        5 {
            lassign $args t o ns g f
            if {$o eq "-ns" && $g eq "-get" && ([info exists ::XsTag($t)] || [XsPlainTag $t])
                    && ([info exists ::XsAttr($f)] || [XsPlainField $f])} {
                foreach c [dict get $node children] {
                    if {[dict get $c tag] eq $t && [dict getdef $c ns {}] eq $ns && [dict exists $c ns]} {
                        if {[set a $::XsAttr($f)] ne ""} { return [dict getdef $c attrs $a {}] }
                        return [XsField $c $f]
                    }
                }
                return {}
            }
        }
    }
    tailcall xsearch_general $node {*}$args
}

# The tags and fields xsearch has found plain: nearly every call spells one of
# a few hundred, and the two regexps were most of what a call cost. XsAttr
# holds a field's attribute name, "" for a node key. No more are kept than
# XS_MAX: a tag may be made of what a peer sent.
array set ::XsTag {}
array set ::XsAttr {}
set ::XS_MAX 2000

# A tag the general walk takes as a tag filter whatever follows it: a
# letter first, then letters, digits and - _ . : (no *, @, - or number).
proc XsPlainTag {t} {
    if {![regexp {^[[:alpha:]][-\w.:]*$} $t]} { return 0 }
    if {[array size ::XsTag] >= $::XS_MAX} { array unset ::XsTag }
    set ::XsTag($t) 1
}

# One field, spelled plainly: @attr, or a node key (body tag ns tail node).
proc XsPlainField {f} {
    if {![regexp {^@?[[:alpha:]][-\w.:]*$} $f]} { return 0 }
    if {[array size ::XsAttr] >= $::XS_MAX} { array unset ::XsAttr }
    set ::XsAttr($f) [if {[string index $f 0] eq "@"} { string range $f 1 end }]
    return 1
}

# extractSingleField for a plain node key.
proc XsField {node f} {
    if {$f eq "node"} { return $node }
    return [dict getdef $node $f {}]
}

# The general walk: every filter, option and field xsearch's header names.
proc xsearch_general {node args} {
    set results [list $node]
    set gatherFields {}
    set getFields {}
    set scriptBody {}
    set varName {}
    
    set i 0
    while {$i < [llength $args]} {
        set arg [lindex $args $i]
        
        # Handle options
        if {$arg eq "-gather"} {
            incr i
            set gatherFields [lindex $args $i]
            incr i
            continue
        } elseif {$arg eq "-get"} {
            incr i
            set getFields [lindex $args $i]
            incr i
            continue
        } elseif {$arg eq "-script"} {
            incr i
            set varName [lindex $args $i]
            incr i
            set scriptBody [lindex $args $i]
            incr i
            continue
        }

        # Check if this is a field value filter (-field value)
        # Known filterable fields: body, ns, tag, tail
        if {[regexp {^-(body|ns|tag|tail)$} $arg -> fieldName]} {
            if {($i + 1) < [llength $args]} {
                set nextArg [lindex $args [expr {$i + 1}]]
                # Value can be anything including strings starting with -
                set results [filterByField $results $fieldName $nextArg]
                incr i 2
                continue
            }
        }

        # Check if this is an attribute value filter (@attr value)
        # This happens when current arg is @attr and next arg is the value
        if {[string match "@*" $arg] && ($i + 1) < [llength $args]} {
            set nextArg [lindex $args [expr {$i + 1}]]
            # Only a keyword ends the filter early, so a value may start with -
            if {$nextArg ni {-gather -get -script -body -ns -tag -tail}} {
                # This is an attribute value filter
                set attrName [string range $arg 1 end]
                set attrValue $nextArg
                set results [filterByAttrValue $results $attrName $attrValue]
                incr i 2
                continue
            }
        }
        
        # Apply normal filter (tag name, position, wildcard, or attribute existence)
        set results [applyFilter $results $arg]
        incr i
    }
    
    # Handle -script option
    if {$scriptBody ne ""} {
        foreach result $results {
            uplevel 1 [list set $varName $result]
            uplevel 1 $scriptBody
        }
        return
    }
    
    # Handle -gather option
    if {$gatherFields ne ""} {
        set gathered {}
        foreach result $results {
            lappend gathered [extractFields $result $gatherFields]
        }
        return $gathered
    }
    
    # Handle -get option
    if {$getFields ne ""} {
        if {[llength $results] > 0} {
            return [extractFields [lindex $results 0] $getFields]
        }
        return {}
    }
    
    # Return results as-is
    return $results
}

# Apply a single filter to a list of nodes
# Returns a list of nodes that match the filter
proc applyFilter {nodes filter} {
    set newResults {}
    
    # Check if filter is a number (position filter)
    if {[string is integer -strict $filter]} {
        foreach node $nodes {
            set children [dict get $node children]
            if {$filter >= 0 && $filter < [llength $children]} {
                lappend newResults [lindex $children $filter]
            }
        }
        return $newResults
    }
    
    # Check if filter is an attribute filter (@attr) - just existence check
    # This is used when we want to filter nodes that have a specific attribute
    if {[string match "@*" $filter]} {
        set attrName [string range $filter 1 end]
        return [filterByAttr $nodes $attrName]
    }
    
    # Check if filter is a tag name or wildcard
    if {$filter eq "*"} {
        # Match any tag - return all children
        foreach node $nodes {
            set children [dict get $node children]
            foreach child $children {
                lappend newResults $child
            }
        }
        return $newResults
    }
    
    # Tag name filter - search in children
    foreach node $nodes {
        set children [dict get $node children]
        foreach child $children {
            if {[dict get $child tag] eq $filter} {
                lappend newResults $child
            }
        }
    }
    return $newResults
}

# Filter nodes by attribute existence
proc filterByAttr {nodes attrName} {
    set filtered {}
    foreach node $nodes {
        set attrs [dict get $node attrs]
        if {[dict exists $attrs $attrName]} {
            lappend filtered $node
        }
    }
    return $filtered
}

# Filter nodes by attribute value
proc filterByAttrValue {nodes attrName attrValue} {
    set filtered {}
    foreach node $nodes {
        set attrs [dict get $node attrs]
        if {[dict exists $attrs $attrName]} {
            if {[dict get $attrs $attrName] eq $attrValue} {
                lappend filtered $node
            }
        }
    }
    return $filtered
}

# Filter nodes by field value (body, ns, tag, tail)
proc filterByField {nodes fieldName fieldValue} {
    set filtered {}
    foreach node $nodes {
        if {[dict exists $node $fieldName]} {
            if {[dict get $node $fieldName] eq $fieldValue} {
                lappend filtered $node
            }
        }
    }
    return $filtered
}

# Extract field values from a node
proc extractFields {node fields} {
    # Handle list of fields
    if {[llength $fields] > 1} {
        set values {}
        foreach field $fields {
            lappend values [extractSingleField $node $field]
        }
        return $values
    }
    
    # Single field
    return [extractSingleField $node $fields]
}

# Extract a single field value from a node
proc extractSingleField {node field} {
    # A field is spelled the same in a filter and here, so -body is taken to
    # mean body.
    if {[string index $field 0] eq "-"} {
        set field [string range $field 1 end]
    }
    switch -glob $field {
        "@*" {
            # Check if field is an attribute (@attr)
            set attrName [string range $field 1 end]
            set attrs [dict get $node attrs]
            if {[dict exists $attrs $attrName]} {
                return [dict get $attrs $attrName]
            }
            return {}
        }
        "node" {
            # Return the whole node if field is "node"
            return $node
        }
        * {
            # Regular field from node dict
            if {[dict exists $node $field]} {
                return [dict get $node $field]
            }
            return {}
        }
    }
}

# The same command from tackycore (tacky::core::xml::find, ext/core/xml.c),
# which looks the five shapes up some five times as fast and hands any other
# call to xsearch_general. It takes xsearch's place once the native part is
# there: here, or when tacky::xmpp::client has loaded it; a program without it
# keeps the Tcl one above.
proc xsearch_native {} {
    if {[info commands ::tacky::core::xml::find] eq ""} return
    rename ::xsearch {}
    rename ::tacky::core::xml::find ::xsearch
}
xsearch_native
