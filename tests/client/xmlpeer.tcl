# xmlpeer.tcl - the XML a *server* has to speak, for the peer that plays one.
#
# This was lib/xmpprw/xmpprw.tcl until 2026-09-18: an expat reader over tdom
# and a serialiser, from when Tcl owned the socket and the stream. Rust owns
# both now (ROBOTS.md 7.3), and the client side of the tree handles no XML at
# all -- a stanza reaches it as a node and leaves as a node.
#
# tests/client/fakepeer.tcl is the exception, and not an exception to the rule:
# it is not the client. It listens on a loopback port and plays the server, and
# a server speaks XML on the wire whatever the client is written in. So the
# reader and the writer live here, in the test tree, where the peer is -- and
# `tacky/` ships without an XML parser, which is also why `tdom` left the bundled
# DEPS.
#
# Nothing in tacky/ may require this package. It is here to be a server.

package provide tacky::xmlpeer 0.1
package require tdom
package require tacky::core::type
package require control
package require tacky::xmpp
namespace eval ::jab {}

proc xesc {content} {
    string map {
        < &lt;
        > &gt;
        & &amp;
        \" &quot;
        ' &apos;
    } $content
}
# Tag and attribute names go out raw - there is no escape for them, so a
# name that isn't well-formed has to be refused. Anything above ASCII is
# left alone: none of it is significant to the parser.
proc xname {name} {
    if {$name eq ""
        || [regexp {[[:space:][:cntrl:]<>&"'/=?!]} $name]
        || [string match {[-.0-9]*} $name]} {
        error "Invalid XML name: $name"
    }
    return $name
}


tacky::type xmppreader {
    # command prefix for each read
    # for the header and stanza it's a j object
    # for footer and eof it's ""
    option -command -default control::no-op
    option -error-command -default control::no-op
    option -header-command -default control::no-op
    option -footer-command -default control::no-op
    
    # zap whitespaces (you don't want this in real life circumstance)
    option -zap -default no

    # Per-stanza caps; tripping one throws, which OnReadable turns into a
    # stream teardown. Defaults sit well above any real XMPP stanza.
    option -max-stanza-size -default 1048576
    option -max-depth -default 100
    option -max-elements -default 65536

    # (optional) channel that will be parsed when you call `start`
    option -channel

    # Internal note:
    # Reader lifecycle: OnReadable yields to the event loop via pause
    # + after idle to not hog cpu when we're in single threading mode
    # (e.g. STARTTLS triggers CreateReader inside feed).  Two
    # layers prevent a stale timer from firing on a dead reader:
    #   pause  - cancels any pending after timer up front
    #   start  - guards against a channel cleared by cancelRead

    variable Expat
    variable Cb
    variable NodeList
    variable AfterID ""
    variable CurSize 0
    variable CurElems 0

    constructor {args} {
        install expat using expat $self.expat -namespace -final no \
            -elementstartcommand [mymethod OnElemStart]\
            -elementendcommand [mymethod OnElemEnd] \
            -characterdatacommand [mymethod OnCdata]
        set Expat $self.expat
        set NodeList {}
        $self configurelist $args
        
        if {$options(-channel) ne ""} {
            fconfigure $options(-channel) -blocking no
        }
    }
    
    method OnReadable {} {
        if {[catch {set chunk [read $options(-channel)]} err]} {
            jlog debug "Read error: $::errorInfo"
            {*}$options(-error-command) "Read error: $::errorInfo"
            $self pause
            return
        }

        if {$chunk eq "" && [chan eof $options(-channel)]} {
            $self pause
            {*}$options(-error-command) -
            return
        }
        # RFC 6120 4.9.3.13 bad-format: the stream is unusable, and the
        # half-built stanza left in NodeList would swallow every later
        # one as a child. Let the transport tear the session down.
        if {[catch {$self feed $chunk} err]} {
            set NodeList {}
            $self pause
            {*}$options(-error-command) "XML parse error: $err"
            return
        }
        # Yield to the event loop between reads so Tk can process
        # paint/scroll events. Without this, back-to-back readable
        # events (e.g. 1000+ MUC presences) starve the UI.
        $self pause
        set AfterID [after idle [mymethod start]]
    }
    
    method start {} {
        if {$options(-channel) eq ""} return
        fileevent  $options(-channel) readable [mymethod OnReadable]
    }

    method pause {} {
        after cancel $AfterID
        set AfterID ""
        catch {fileevent $options(-channel) readable {}}
    }
    
    method feed {data} {
        $Expat parse $data
    }
    
    destructor {
        after cancel $AfterID
        $self pause
        catch {$Expat delete}
    }
    
    method OnElemStart {tag attrs} {
        # A top-level stanza begins with only the stream root on the stack.
        if {[llength $NodeList] == 1} {
            set CurSize 0
            set CurElems 0
        }
        if {[llength $NodeList] >= 1} {
            incr CurElems
            incr CurSize [expr {[string length $tag] + [string length $attrs]}]
            if {$CurSize > $options(-max-stanza-size)
                || $CurElems > $options(-max-elements)
                || [llength $NodeList] >= $options(-max-depth)} {
                error "stanza exceeds parser limits (size $CurSize\
                    depth [llength $NodeList] elems $CurElems)"
            }
        }

        set ns {}
        regexp {(.*):(.*)} $tag -> ns tag
        set node [list tag $tag ns $ns children {} attrs {}]
        
        foreach {attrName attrVal} $attrs {
            set attrNs {}
            if {[regexp {(.*):(.*)} $attrName -> attrNs attrName]} {
                dict set node attrs [list $attrNs $attrName]  $attrVal
            } else {
                dict set node attrs $attrName  $attrVal
            }
        }
        if {[llength $NodeList] == 0} {
            dict set node body {}
            dict set node tail {}
            # Push before dispatching: a header handler that throws must
            # not leave the stream root off the stack.
            lappend NodeList $node
            $self Dispatch $options(-header-command) $node
            return
        }
        lappend NodeList $node
    }

    # Unwinding into expat abandons the rest of the parse buffer and
    # makes Tcl drop the channel's readable handler, leaving the reader
    # permanently deaf. Report via bgerror instead and keep parsing.
    method Dispatch {cmd node} {
        if {[catch {{*}$cmd $node} res opts]} {
            after idle [list return -options $opts $res]
        }
    }
    
    method OnElemEnd tag {
        # Pop the last element from the list and add it as the last
        # child to the now-last element
        set node [lpop NodeList end]
        if {![dict exists $node body]} {
            dict set node body {}
        }
        if {![dict exists $node tail]} {
            dict set node tail {}
        }
        if {[llength $NodeList] > 1} {
            set parent [lpop NodeList end]
            dict lappend parent children $node
            lappend NodeList $parent
        } elseif {[llength $NodeList] == 1} {
            $self Dispatch $options(-command) $node
        }  elseif {[llength $NodeList] == 0} {
            $self Dispatch $options(-footer-command) {}
        }
    }
    
    method OnCdata cdata {
        if {$options(-zap) && [string is space $cdata]} {
            return
        }
        incr CurSize [string length $cdata]
        if {$CurSize > $options(-max-stanza-size)} {
            error "stanza body exceeds parser limit (size $CurSize)"
        }
        set node [lpop NodeList end]
        if {[dict get $node children] eq ""} {
            dict append node body $cdata
        } else {
            set children [dict get $node children]
            dict unset node children
            set child [lpop children end]
            dict append child tail $cdata
            lappend children $child
            dict set node children $children
        }
        lappend NodeList $node
    }

    typevariable String

    typemethod string {args} {
        set xmlString [lindex $args end]
        set args [lrange $args 0 end-1]
        $type $type.tmp {*}$args -command [list set [mytypevar String]]
        $type.tmp feed <dummy>$xmlString</dummy>
        $type.tmp destroy
        set tmp $String
        unset String
        set tmp
    }
}

proc ::jab::readChannel {chan args} {
    variable Readers
    set Readers($chan) [xmppreader reader.[incr ::Counter] -channel $chan {*}$args]
    $Readers($chan) start
}

proc ::jab::cancelRead {chan} {
    variable Readers
    if {[info exists Readers($chan)]} {
        set reader $Readers($chan)
        unset Readers($chan)
        $reader pause
        # Clear channel so the deferred destructor won't remove a
        # replacement reader's fileevent on the same channel.
        $reader configure -channel ""
        after idle [list $reader destroy]
    }
}

proc ::jab::header {{chan ""} args} {
    set attrs {xml:lang en version 1.0 xmlns jabber:client
        xmlns:stream http://etherx.jabber.org/streams}
    set attrs [dict merge $attrs $args]
    set res "<stream:stream [GetAttrsString $attrs -1]>"

    if {$chan ne ""} {
        puts -nonewline $chan $res
        flush $chan
    }
    set res
}


interp alias {} jwrite {} ::jab::write

proc ::jab::GetAttrsString {attrs {indent 0} {Prefixes {
            http://www.w3.org/XML/1998/namespace xml
            http://etherx.jabber.org/streams stream
    }}} {
    set res ""
    foreach {k v} $attrs {
        if {[lindex $k 1] ne ""} {
            # Doing this because I stumbled upon
            # http://www.w3.org/1999/02/22-rdf-syntax-ns# in my message
            # history, even though I was told xmpp doesn't use attr
            # prefixes Expat doesn't seem to let us know what the original
            # prefix is so we make up our own...  An attr's namespace
            # prefix can only be specified as a separate attr. We put that
            # helper attr directly before the helper attr.  Xml is made by
            # mentally ill people.
            set attrNs [lindex $k 0]
            if {[dict exists $Prefixes $attrNs]} {
                set prefix [dict get $Prefixes [lindex $k 0]]
            } else {
                set prefix pref[incr ::Counter]
                lappend res "xmlns:$prefix='[xesc $attrNs]' "
            }
            
            set k $prefix:[lindex $k 1] 
        }
        lappend res "[xname $k]='[xesc $v]'"
    }
    set out [join $res " "]
    if {$indent > -1 && [string length $out] > 20} {
        set attrIndent \n[string repeat " " $indent]
        set out [join $res $attrIndent]
    }
    set out
}

proc ::jab::write {args} {
    set indent -1
    set chan ""

    switch -- [llength $args] {
        1 {
            set stanza [lindex $args 0]
        }
        2 {
            if {[lindex $args 0] eq "-pretty"} {
                set indent 0
            } else {
                set chan [lindex $args 0]
            }
        }
        3 {
            lassign $args - chan stanza
            set indent 0
        }
        default {
            error "Usage: jwrite ?-pretty? ?\$chan? \$stanza"
        }
    }
    
    set stanza [lindex $args end]
    
    set prefixes {
            http://www.w3.org/XML/1998/namespace xml
            http://etherx.jabber.org/streams stream
    }

    set res [::jab::_write $stanza $indent $prefixes ""]
    
    if {$chan ne ""} {
        puts -nonewline $chan $res
        flush $chan
    }
    
    set res
}

proc ::jab::_write {stanza indentN prefixes prevNs} {
    set indent ""
    if {$indentN > -1} {
        set indent \n[string repeat " " $indentN]
        incr indentN
    }
    set tag [xname [dict get $stanza tag]]
    if {[dict exists $prefixes [dict get $stanza ns]]} {
        set tag [dict get $prefixes [dict get $stanza ns]]:$tag
    }
    
    append res "$indent<$tag"

    set attrsIndentN -1

    if {$indentN > -1} {
        set attrsIndentN [expr {$indentN + [string length "<$tag"]}]
    }
    
    if {[dict get $stanza ns] ne "" && [dict get $stanza ns] ne $prevNs} {
        set prevNs [dict get $stanza ns]
        append res " " xmlns='[xesc [dict get $stanza ns]]'
        if {$indentN > -1 && [dict get $stanza attrs] ne ""} {
            append res \n [string repeat " " [expr {$attrsIndentN - 1}]]
        }
    }
    
    if {[dict get $stanza attrs] ne ""} {
        append res " " [GetAttrsString [dict get $stanza attrs] $attrsIndentN ]
    }
    
    if {[dict get $stanza body] ne ""
        || [dict get $stanza children] ne ""} {

        append res >[xesc [dict get $stanza body]]
        foreach child [dict get $stanza children] {
            append res [::jab::_write $child $indentN $prefixes $prevNs]
        }
        
        # Only for pretty mode: if no children and content is short, closing tag on the same line
        set ClosingIndent $indent
        if {[dict get $stanza children] eq "" && [string length [dict get $stanza body]] < 30} {
            set ClosingIndent ""
        }

        append res $ClosingIndent</$tag>[xesc [dict get $stanza tail]]
    } else {
        append res />
    }   
    set res
}
