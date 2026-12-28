package require tacky::core::type
# ::tacky::media::redact: the ICE password, TURN credential and STUN/TURN
# URL userinfo redaction the media layer applies to the engines' own lines.
package require tacky::media
# The capability rules (SECRET_ELEMENTS, SECRET_ATTRS) the XML console
# applies too: one rule set, console.tcl's.
package require tacky::xmpp::session

# What every log line, trace and debug view has blanked before it is
# written or handed to a sink (an embedder's -logproc as much as the file):
# an aesgcm:// URL's key (::tacky::redact::url, tacky/xmpp/client/
# redact.tcl), as `#<redacted>`; a call's ICE password and the ufrag beside
# it, a TURN password or credential and a STUN/TURN URL's user:pass@, in
# any of the spellings an SDP (a=ice-pwd:), an XML attribute (pwd='..',
# password='..'), a JSON key or a dict (password=..) gives them
# (::tacky::media::redact), as `***`; and the value of every secret option
# a trace blanks (-password, -secret, -token, -body, ...:
# ::tacky::redact::secretKeys), as `<redacted>`. A debug line quoting an
# SDP, a media event or a method's arguments thus writes none of them.
proc log_redact {text} {
    # Each rule below needs a colon, a percent sign, a blank or an equals sign.
    # A text with none, or with the padding of base64 as its only ones, is as
    # it was: an id, a number, a key, which is most of what a sealed stanza
    # holds. (Padding after a word that names a secret goes the long way.)
    if {![regexp {[:%=\s]} [string trimright $text =]]
            && ![regexp -nocase {(?:pwd|passwd|password|credential|ufrag|usernamefragment)["']?=+$} $text]} {
        return $text
    }
    set text [::tacky::redact::url $text]
    set text [::tacky::redact::refusedRedirects $text]
    set text [::tacky::redact::keyWords $text]
    set text [::tacky::redact::options $text $::tacky::redact::secretKeys <redacted>]
    ::tacky::media::redact $text
}

# The same over a stanza node, for the stanza dumps and the debug tap
# (debugtap.tcl), done on the node so every sink gets it at every level:
# every text and attribute is passed through log_redact; an attribute that
# names a secret (a Jingle ICE transport's pwd, an XEP-0215 service's
# password, any credential or secret) is blanked whatever it holds; the
# text of a <password/> or <secret/> element (XEP-0077 registration and
# password change, a MUC join's or a bookmark's room password) and the
# values of a form's private field (log_private_field) are blanked; and a
# node an OMEMO decryption produced (omemo.tcl SynthesisePlain marks it
# `decrypted`) keeps only its outer attributes and the shape of its
# children: their text and attribute values are end-to-end plaintext, the
# body first of all, and are blanked whatever they hold.
proc log_redact_node {node {ns ""}} {
    if {[dict exists $node attrs]} {
        dict set node attrs [dict map {k v} [dict get $node attrs] {
            if {[string tolower $k] in $::tacky::xmpp::session::console::SECRET_ATTRS} {
                string cat {[redacted]}
            } else {
                log_redact $v
            }
        }]
    }
    foreach k {body tail} {
        if {[dict exists $node $k]} { dict set node $k [log_redact [dict get $node $k]] }
    }
    if {([dict exists $node decrypted] && [string is true -strict [dict get $node decrypted]])
            || [dict exists $node openpgp_decrypted]} {
        return [log_blank_node $node 1]
    }
    set tag [dict getdef $node tag ""]
    if {$tag in {password secret}} {
        return [log_blank_node $node 1]
    }
    # The capabilities the console hides too, by its rules (console.tcl's
    # SECRET_ELEMENTS): invitation tokens (XEP-0488's <token/> and
    # <revoke/>, a MUX join's or preview's <token/>, XEP-0445's <preauth
    # token/>: room membership, an account on the server), a XEP-0363
    # slot's PUT URL (a signed one on many services lets whoever holds it
    # write the upload), a XEP-0357 node (the device's token or endpoint), a XEP-0448 source's key and iv, a web app's url (mtproto/1's <webapp/>: the
    # user's login for the contact's site). A child inherits
    # its parent's namespace, as a node built with `j` carries none.
    if {[dict getdef $node ns ""] ne ""} { set ns [dict get $node ns] }
    set rule [::tacky::xmpp::session::console::SecretElement $ns $tag]
    switch -- [lindex $rule 0] {
        text { return [log_blank_node $node 1] }
        attrs {
            foreach name [lrange $rule 1 end] {
                if {[dict exists $node attrs $name]} { dict set node attrs $name {[redacted]} }
            }
            if {$tag eq "put"} { set node [log_redact_put $node] }
        }
    }
    if {$tag eq "field" && [log_private_field $node]} {
        dict set node children [lmap c [dict getdef $node children {}] {
            if {[dict getdef $c tag ""] eq "value"} { log_blank_node $c } else { set c }
        }]
    }
    if {[dict exists $node children]} {
        dict set node children [lmap c [dict get $node children] {log_redact_node $c $ns}]
    }
    return $node
}

# A stanza cut to what a log line needs, before log_redact_node walks it:
# its first MAX_NODES elements, in document order, and MAX_CHARS characters
# of text and attributes. An element whose children go past the first keeps
# those before it and a <cut elements='N'/> for the rest of its own; a text
# or attribute past the second is left out whole and its length said, so
# that no part of a secret stays that the redaction would not know. A stanza
# within both is given back as it is. Redacting costs some 40 us an
# element, and a stanza may hold 65,536.
namespace eval ::tacky::logcut {
    variable MAX_NODES 200
    variable MAX_CHARS 16384
}
proc log_cut_node {node {nodes ""} {chars ""}} {
    if {$nodes eq ""} { set nodes $::tacky::logcut::MAX_NODES }
    if {$chars eq ""} { set chars $::tacky::logcut::MAX_CHARS }
    LogCut $node nodes chars
}
proc LogCut {node nodesVar charsVar} {
    upvar 1 $nodesVar nodes $charsVar chars
    incr nodes -1
    foreach k {body tail} {
        if {![dict exists $node $k]} continue
        set n [string length [dict get $node $k]]
        if {$n <= $chars} { incr chars -$n } else { dict set node $k "\[$n characters cut\]" }
    }
    if {[dict exists $node attrs]} {
        dict for {k v} [dict get $node attrs] {
            set n [string length $v]
            if {$n <= $chars} { incr chars -$n } else { dict set node attrs $k "\[$n characters cut\]" }
        }
    }
    set kids [dict getdef $node children {}]
    if {![llength $kids]} { return $node }
    set out {}
    foreach c $kids {
        if {$nodes <= 0} {
            lappend out [dict create tag cut ns "" attrs [dict create elements \
                [expr {[llength $kids] - [llength $out]}]] body "" tail "" children {}]
            break
        }
        lappend out [LogCut $c nodes chars]
    }
    dict set node children $out
    return $node
}

# A XEP-0363 <put/>: its url (or, in version 0.2, its text) and its
# Authorization and Cookie headers blanked, the other headers kept.
proc log_redact_put {put} {
    if {[dict exists $put attrs url]} { dict set put attrs url {[redacted]} }
    if {[string trim [dict getdef $put body ""]] ne ""} { dict set put body {[redacted]} }
    if {[dict exists $put children]} {
        dict set put children [lmap c [dict get $put children] {
            if {[dict getdef $c tag ""] eq "header"
                    && [string tolower [dict getdef [dict getdef $c attrs {}] name ""]] in {authorization cookie}} {
                log_blank_node $c 1
            } else { set c }
        }]
    }
    return $put
}

# A data form's field that holds a secret: one that says so
# (text-private), or one whose var names a password, passphrase, secret or
# token anywhere in it (a MUX service's creation-token), or is `pin`
# or `node` (a push registration's: the device's token or endpoint),
# whatever its type -- a room's
# muc#roomconfig_roomsecret (XEP-0045 10.2) declared text-single, a form's
# old_password with no type. A boolean so named
# (muc#roomconfig_passwordprotectedroom) holds no secret. jlog's RedactXml
# reads the serialised text by the same rule.
proc log_private_field {node} {
    set attrs [dict getdef $node attrs {}]
    set type [dict getdef $attrs type ""]
    if {$type eq "boolean"} { return 0 }
    if {$type eq "text-private"} { return 1 }
    set var [string tolower [dict getdef $attrs var ""]]
    expr {$var in {pin node} || [regexp {password|passphrase|secret|token} $var]}
}

# A decrypted node's text and, below it, its attribute values, as
# `[redacted]`; the tags and namespaces stay, so a dump still shows what
# kind of message it was. `outer` keeps the node's own attributes (its
# from, to, type and id, which came in the clear).
proc log_blank_node {node {outer 0}} {
    if {!$outer && [dict exists $node attrs]} {
        dict set node attrs [dict map {k v} [dict get $node attrs] {string cat {[redacted]}}]
    }
    foreach k {body tail} {
        if {[dict exists $node $k] && [string trim [dict get $node $k]] ne ""} {
            dict set node $k {[redacted]}
        }
    }
    if {[dict exists $node children]} {
        dict set node children [lmap c [dict get $node children] {log_blank_node $c}]
    }
    return $node
}

tacky::type jlog_type {
    # Levels set through setLevel; everything else inherits, resolved per call.
    # Caching a resolved level here would freeze descendants that had already
    # logged when their ancestor moved.
    variable explicit
    variable nativelevel
    variable filewarned 0
    variable logfile ""
    option -logproc
    option -defaultlevel -default warning -configuremethod SetDefaultLevel
    # Past this the log rotates to <path>.1; 0 disables rotation.
    option -maxlogbytes 4194304

    # Shared with the native loggers (libdatachannel / rtc-ma); ordered least
    # to most severe, with "none" last as a silence-everything threshold.
    typevariable LEVELS {verbose debug info warning error fatal none}

    # Each a command prefix taking `level ?callback?`: an implementation's
    # engines share one sink, which the native backends' adapter splits by
    # source (tacky/media/media_native.tcl): libdatachannel, rtcma and
    # rtcmv are datachannel's, webrtc is libtackymedia_webrtc's.
    typevariable NATIVE {
        libdatachannel {::tacky::media::native::set-log-level libdatachannel}
        rtcma          {::tacky::media::native::set-log-level rtcma}
        rtcmv          {::tacky::media::native::set-log-level rtcmv}
        webrtc         {::tacky::media::native::set-log-level webrtc}
    }

    constructor args {
        array set explicit {}
        foreach src [dict keys $NATIVE] {
            set nativelevel($src) none
        }
        $self configurelist $args
    }

    method log {level text args} {
        $self Log -level $level -text $text {*}$args
    }

    method Log {args} {
        array set opts {-obj "" -level debug}
        array set opts $args
        $self CheckLevel $opts(-level)
        # Usually the logger is gonna be invoked from a type's instance,
        # which I hope all will have somewhat descriptive names, so
        # it's handy to include that name if available: the caller's $self
        # when it has one, else the object whose method it is.
        if {$opts(-obj) eq ""} {
            if {[catch {uplevel 2 set self} obj] && [catch {uplevel 2 self} obj]} {
                set obj ""
            }
            set opts(-obj) $obj
        }
        # Will print if the level of the message is bigger than the
        # level of the object
        set objlevel [$self getLevel $opts(-obj)]
        if {[lsearch $LEVELS $opts(-level)] >= [lsearch $LEVELS $objlevel]} {
            # Redacted here, once for every sink (an embedder's -logproc as
            # much as the line format) and at every level: no record leaves
            # with an aesgcm:// URL's key, an ICE password, a TURN
            # credential, a password or a secret option in its text or its
            # stanza, nor with a decrypted message's content (log_redact,
            # log_redact_node). Cut first (log_cut_node).
            if {[info exists opts(-text)]} {
                set opts(-text) [log_redact $opts(-text)]
            }
            if {[info exists opts(-stanza)]} {
                set opts(-stanza) [log_redact_node [log_cut_node $opts(-stanza)]]
            }
            # (our own writers are told that the stanza has been through it)
            if {$options(-logproc) eq ""} {
                # Never stdout: that is the daemon's wire.
                $self stderrWriter [list {*}[array get opts] -redacted 1]
            } elseif {[lindex $options(-logproc) 0] eq $self} {
                {*}$options(-logproc) [list {*}[array get opts] -redacted 1]
            } else {
                {*}$options(-logproc) [array get opts]
            }
        }
    }
    method warn {text args} {
        $self Log -level warning -text $text {*}$args
    }
    method inform {text args} {
        if {![array size explicit] && $options(-defaultlevel) ni {verbose debug info}} return
        $self Log -level info -text $text {*}$args
    }

    # Below every threshold (no object has a level of its own and the
    # default is above it), a debug or info line is dropped before Log's
    # work: the decrypt of every archived OMEMO message says one.
    method debug {text args} {
        if {![array size explicit] && $options(-defaultlevel) ni {verbose debug}} return
        $self Log -level debug -text $text {*}$args
    }

    method error {text args} {
        $self Log -level error -text $text {*}$args
    }

    method getLevel obj {
        set obj [$self NormalizeObj $obj]
        while {1} {
            if {[info exists explicit($obj)]} {
                return $explicit($obj)
            }
            if {![regexp {(.*)\.[^.]+$} $obj -> parent]} {
                return $options(-defaultlevel)
            }
            set obj $parent
        }
    }

    method setLevel {obj level} {
        $self CheckLevel $level
        set explicit([$self NormalizeObj $obj]) $level
    }

    # An unvalidated threshold loses every comparison in Log, so a typo would
    # log everything rather than nothing.
    method SetDefaultLevel {opt level} {
        $self CheckLevel $level
        set options($opt) $level
    }

    method NormalizeObj {obj} {
        # If it's already fully qualified, return as-is
        if {[string match ::* $obj]} {
            return $obj
        }
        # Otherwise, prepend ::
        return ::$obj
    }

    # -- named-arg surface, driven by the `log` module ----------------------
    # The positional methods above stay for the in-process callers; these take
    # the option lists a transport can carry.

    method write {args} {
        array set opts {-obj "" -level "" -text "" -acc ""}
        array set opts $args
        $self CheckLevel $opts(-level)
        # get_level and --debug-level both hand out "none", so a caller piping a
        # configured level through lands here asking for no output.
        if {$opts(-level) eq "none"} {
            return
        }
        # Name it here, or the -obj guess in Log grabs the transport's frame.
        if {$opts(-obj) eq ""} {
            set opts(-obj) frontend
        }
        $self Log -level $opts(-level) -text $opts(-text) \
            -obj $opts(-obj) -acc $opts(-acc)
    }

    method set_level {args} {
        array set opts {-obj "" -level ""}
        array set opts $args
        if {$opts(-obj) eq ""} {
            $self configure -defaultlevel $opts(-level)
        } else {
            $self setLevel $opts(-obj) $opts(-level)
        }
        return
    }

    method get_level {args} {
        array set opts {-obj ""}
        array set opts $args
        if {$opts(-obj) eq ""} {
            return $options(-defaultlevel)
        }
        return [$self getLevel $opts(-obj)]
    }

    # An empty path sends records back to stderr. The writer holds the file
    # open only for the length of a record, so rotation needs no coordination
    # and a host may truncate underneath us; the next record recreates it.
    method set_file {args} {
        array set opts {-path ""}
        array set opts $args
        set logfile $opts(-path)
        if {$logfile eq ""} {
            $self configure -logproc [list $self stderrWriter]
            return
        }
        # Create the parent dir; the per-line writer fails otherwise.
        file mkdir [file dirname $logfile]
        $self MakePrivate $logfile
        # A new file earns a fresh complaint if it turns out to be unwritable.
        set filewarned 0
        $self configure -logproc [list $self fileWriter $logfile]
        return
    }

    # set_file by boolean. The directory is ours here, so it can be restricted.
    method set_enabled {args} {
        array set opts {-enabled 0 -dir ""}
        array set opts $args
        if {![string is boolean -strict $opts(-enabled)]} {
            error "invalid -enabled \"$opts(-enabled)\": must be a boolean"
        }
        if {[string is true $opts(-enabled)]} {
            if {$opts(-dir) eq ""} {
                error "cannot write a log file: no directory configured"
            }
            appdirs_mkprivate $opts(-dir)
            return [$self set_file -path [file join $opts(-dir) tacky.log]]
        }
        return [$self set_file -path ""]
    }

    method get_file {args} {
        return $logfile
    }

    # The tail of the log for a host to show: the last -lines lines of what
    # the file and the generation rotation left in <path>.1 hold together,
    # read from at most the last -bytes bytes of the two, so a file just
    # rotated still shows what came before. -fallback is the file to read
    # when no log is being written (the one set_enabled would write), so a
    # log switched off can still be looked at. The text is the file's as
    # written: secrets never reach it (FormatLine redacts a stanza's, and
    # nothing logs one in clear), so reading it hands out nothing more.
    typevariable READ_LINES 2000
    typevariable READ_MAX_LINES 100000
    typevariable READ_MAX_BYTES 2097152
    method read {args} {
        array set opts [list -lines $READ_LINES -bytes $READ_MAX_BYTES -fallback ""]
        array set opts $args
        foreach o {-lines -bytes} {
            if {![string is wideinteger -strict $opts($o)] || $opts($o) < 1} {
                error "invalid $o \"$opts($o)\": must be a positive integer"
            }
        }
        set lines [expr {min($opts(-lines), $READ_MAX_LINES)}]
        set bytes [expr {min($opts(-bytes), $READ_MAX_BYTES)}]
        set path $logfile
        if {$path eq "" && $opts(-fallback) ne ""
                && ([file isfile $opts(-fallback)] || [file isfile $opts(-fallback).1])} {
            set path $opts(-fallback)
        }
        if {$path eq ""} {
            return [dict create text "" truncated 0 path ""]
        }
        # Newest last: the current file's tail, then what room is left taken
        # from the end of the previous generation, in front of it.
        set data ""
        set whole 1
        set partial 0
        foreach f [list $path $path.1] {
            set want [expr {$bytes - [string length $data]}]
            if {$want <= 0} {
                if {[file isfile $f] && [file size $f] > 0} {
                    set whole 0
                }
                continue
            }
            if {[catch {$self ReadTail $f $want} got]} {
                continue
            }
            lassign $got chunk partial
            set data $chunk$data
            if {$partial} {
                set whole 0
            }
        }
        # A read that began mid-file began mid-line too: drop that partial
        # line, which may also have split a UTF-8 sequence.
        if {$partial} {
            set nl [string first \n $data]
            set data [if {$nl >= 0} {string range $data $nl+1 end}]
        }
        set text [encoding convertfrom -profile replace utf-8 $data]
        set text [string trimright $text \n]
        set all [split $text \n]
        if {[llength $all] > $lines} {
            set all [lrange $all end-[expr {$lines - 1}] end]
            set whole 0
        }
        return [dict create text [join $all \n] truncated [expr {!$whole}] path $path]
    }

    # The last max bytes of a file, as bytes, and whether anything before
    # them was left out.
    method ReadTail {file max} {
        set fd [open $file rb]
        try {
            set size [file size $file]
            set cut [expr {$size > $max}]
            if {$cut} {
                seek $fd [expr {$size - $max}] start
            }
            return [list [read $fd $max] $cut]
        } finally {
            close $fd
        }
    }

    # Omitting -source drives every native logger.
    method set_native_level {args} {
        array set opts {-source "" -level none}
        array set opts $args
        $self CheckLevel $opts(-level)
        foreach src [$self NativeSources $opts(-source)] {
            set cmd [dict get $NATIVE $src]
            # Kept for a library loaded later; see applynative.
            set nativelevel($src) $opts(-level)
            if {[info commands [lindex $cmd 0]] eq ""} continue
            # The command existing is not the same as the library being here:
            # the datachannel adapter is there in a build whose binding is
            # not, and refuses loudly rather than pretending (ROBOTS.md 2.4).
            # A refusal means this source is absent: skip it, leave its
            # recorded level alone, and carry on with the rest. Anything else
            # is a real failure and is raised.
            if {[catch {
                if {$opts(-level) eq "none"} {
                    # Dropping only the callback leaves the library on its own
                    # stderr sink, so the level has to say none too.
                    {*}$cmd none
                } else {
                    {*}$cmd $opts(-level) [list $self nativeLog $src]
                }
            } err]} {
                if {[string match "* is not available in this build*" $err]} {
                    continue
                }
                error $err
            }
            # Native verbosity is the library's job; don't let jlog re-filter.
            # After the call, so a source that refused is not left with jlog's
            # own filter switched off for it.
            $self setLevel $src verbose
        }
        return
    }

    # Apply a level asked for before the library behind the source was loaded.
    method applynative {args} {
        array set opts {-source ""}
        array set opts $args
        foreach src [$self NativeSources $opts(-source)] {
            if {$nativelevel($src) ne "none"} {
                $self set_native_level -source $src -level $nativelevel($src)
            }
        }
        return
    }

    method get_native_level {args} {
        array set opts {-source ""}
        array set opts $args
        if {$opts(-source) eq ""} {
            error "-source is required: one of [join [dict keys $NATIVE] {, }]"
        }
        $self NativeSources $opts(-source)
        return $nativelevel($opts(-source))
    }

    method NativeSources {source} {
        if {$source eq ""} {
            return [dict keys $NATIVE]
        }
        if {![dict exists $NATIVE $source]} {
            error "unknown native log source \"$source\": must be one of\
                [join [dict keys $NATIVE] {, }]"
        }
        return [list $source]
    }

    # Only the file: set_file's directory may be anywhere the caller named, and
    # 0700 on a shared /tmp would be vandalism.
    method MakePrivate {file} {
        catch {
            if {![file exists $file]} {
                close [open $file a]
            }
            if {$::tcl_platform(platform) eq "unix"} {
                file attributes $file -permissions 0600
            }
        }
    }

    method CheckLevel {level} {
        if {$level ni $LEVELS} {
            error "unknown log level \"$level\": must be one of [join $LEVELS {, }]"
        }
    }

    # One record, one write, so concurrent appenders can't interleave a line.
    method FormatLine {opts_list} {
        array set opts {-obj "" -level debug -text "" -acc "" -redacted 0}
        array set opts $opts_list
        set now [tacky::clock milliseconds]
        set ts [clock format [expr {$now / 1000}] -format {%Y-%m-%d %H:%M:%S}]
        append ts [format .%03d [expr {$now % 1000}]]
        set who $opts(-obj)
        if {$opts(-acc) ne ""} {
            set who "$opts(-acc) $who"
        }
        set line "\[$ts $opts(-level)\] $who: $opts(-text)"
        if {[info exists opts(-stanza)]} {
            # Serialised by the same writer the stream uses. It lands on one
            # line: the indenting version was the old Tcl serialiser's, and Tcl no longer
            # writes XML.
            # A record that came some other way than through Log has its stanza
            # redacted here; one of Log's has been, once.
            if {!$opts(-redacted)} { set opts(-stanza) [log_redact_node [log_cut_node $opts(-stanza)]] }
            append line \n [$self RedactXml [::tacky::core::xml::write $opts(-stanza)]]
        }
        # Of any record: no key is written that the line shows.
        return [log_redact $line]
    }

    # Some stanzas carry a secret in clear: the XEP-0077 password change
    # and registration (<password/>), a MUC room password, a <secret/>
    # element, a form's private field (a registration form's password, a
    # passphrase), a Jingle transport's pwd and an XEP-0215 service's
    # password. log_redact_node blanks them on the node, before any sink
    # (Log) and in the debug tap (debugtap.tcl); this is the same over the
    # serialised text, a second pass on what the log file keeps and the
    # tap shows. The stream sends the stanza whole. A field is private by
    # log_private_field's rule.
    method RedactXml {xml} {
        set xml [regsub -all {<(password|secret)(\s[^>]*)?>[^<]*</\1>} $xml {<\1\2>[redacted]</\1>}]
        set xml [regsub -all -nocase {(\s(?:pwd|password|passwd|credential|secret)=)('[^']*'|"[^"]*")} $xml {\1'[redacted]'}]
        set out ""
        set xml [$self RedactMuxTokens $xml]
        # A XEP-0363 slot's PUT URL and its Authorization and Cookie headers.
        set xml [regsub -all {(<put\s[^>]*?url=)('[^']*'|"[^"]*")} $xml {\1'[redacted]'}]
        set xml [regsub -all -nocase {(<header\s[^>]*?name=['"](?:authorization|cookie)['"][^>]*>)[^<]*(</header>)} $xml {\1[redacted]\2}]
        set re {<field\s[^>]*?(?:var=['"](?:[^'"]*(?:password|passphrase|secret|token)[^'"]*|pin|node)['"]|type=['"]text-private['"])[^>]*>.*?</field>}
        while {[regexp -nocase -indices $re $xml m]} {
            lassign $m a b
            append out [string range $xml 0 $a-1]
            set field [string range $xml $a $b]
            if {[regexp {^<field\s[^>]*type=['"]boolean['"]} $field]} {
                append out $field
            } else {
                append out [regsub -all {<value>[^<]*</value>} $field {<value>[redacted]</value>}]
            }
            set xml [string range $xml $b+1 end]
        }
        append out $xml
        return $out
    }

    # A MUX native <join/> or <preview/> (https://ns.another.im/mux/0):
    # the text of each <token/> in it, as log_redact_node blanks it.
    method RedactMuxTokens {xml} {
        set out ""
        set re {<(join|preview)\s[^>]*?https://ns\.another\.im/mux/0[^>]*>.*?</(?:join|preview)>}
        while {[regexp -indices $re $xml m]} {
            lassign $m a b
            append out [string range $xml 0 $a-1] \
                [regsub -all {(<token(?:\s[^>]*)?>)[^<]*(</token>)} [string range $xml $a $b] {\1[redacted]\2}]
            set xml [string range $xml $b+1 end]
        }
        return $out$xml
    }

    # -logproc target: one timestamped line per record on stderr. A process
    # with no stderr (a Windows GUI executable has no standard channels) loses
    # the line rather than throwing into the caller, a constructor among them.
    method stderrWriter {opts_list} {
        catch {puts stderr [$self FormatLine $opts_list]}
    }

    # -logproc target: one file for every account plus native (libdatachannel /
    # rtc-ma) lines. Open/append/close per line so it survives a crash.
    #
    # A log call must never throw into the handler that made it, so an
    # unwritable file costs that record a stderr line instead. Later records
    # still try the file: the cause may be transient.
    method fileWriter {file opts_list} {
        set line [$self FormatLine $opts_list]
        if {[catch {
            # Absent reads as -1, which is also what rotating leaves behind:
            # either way open remakes the file with the umask's mode, not ours.
            set size [expr {[catch {file size $file} n] ? -1 : $n}]
            if {$size >= 0 && $options(-maxlogbytes) > 0
                    && $size >= $options(-maxlogbytes)} {
                # Losing a rotation is survivable; throwing at the caller is not.
                catch {file rename -force $file $file.1}
                set size -1
            }
            set fd [open $file a]
            try {
                puts $fd $line
            } finally {
                close $fd
            }
            if {$size < 0} {
                $self MakePrivate $file
            }
        } err]} {
            if {!$filewarned} {
                set filewarned 1
                catch {puts stderr "jlog: cannot write $file: $err"}
            }
            catch {puts stderr $line}
        }
    }

    # Native log callback sink, invoked as `jlog nativeLog source id level msg`
    # (id unused). jlog shares the native level vocabulary, so a known level
    # passes through unchanged.
    method nativeLog {source id level message} {
        # Never throw back into C, and never lose the record: a library that
        # grew a level gets logged loudly instead.
        if {$level ni $LEVELS} {
            set message "\[$level\] $message"
            set level error
        }
        $self log $level $message -obj ::$source
    }

    # Apply resolved debug settings in this process. Native loggers are wired
    # only where rtc / rtc-ma are loaded, so they're skipped in the process-mode
    # GUI; there the daemon (tackyd-json) calls configureDebug on its
    # own side and captures the native logs.
    method configureDebug {args} {
        array set o {
            -debug-level "" -debug-file ""
            -libdatachannel-debug-level "" -rtcma-debug-level ""
            -rtcmv-debug-level "" -webrtc-debug-level ""
        }
        array set o $args
        if {$o(-debug-level) ne ""} {
            $self configure -defaultlevel $o(-debug-level)
        }
        # Absent flag, not "go to stderr": leave the installed sink alone.
        if {$o(-debug-file) ne ""} {
            $self set_file -path $o(-debug-file)
        }
        foreach {opt src} {
            -libdatachannel-debug-level libdatachannel
            -rtcma-debug-level          rtcma
            -rtcmv-debug-level          rtcmv
            -webrtc-debug-level         webrtc
        } {
            if {$o($opt) ne ""} {
                $self set_native_level -source $src -level $o($opt)
            }
        }
    }
}

if {[info commands jlog] eq ""} {
    jlog_type jlog
}

# The `log` module: the singleton above reached through the tacky API, so a
# frontend writes into the same file as the backend.
tacky::type tacky_log {
    # backend's own cache dir, so an embedded host's sandbox and -transient's temp
    # root each get the log instead of the real user's.
    option -cache-dir -default "" -readonly yes

    tackymethod write {args} { jlog write {*}$args }
    tackymethod set_level {args} { jlog set_level {*}$args }
    tackymethod get_level {args} { jlog get_level {*}$args }
    tackymethod set_native_level {args} { jlog set_native_level {*}$args }
    tackymethod get_native_level {args} { jlog get_native_level {*}$args }
    tackymethod set_file {args} { jlog set_file {*}$args }
    # Ours last: the directory is not the caller's to name.
    tackymethod set_enabled {args} {
        jlog set_enabled {*}$args -dir $options(-cache-dir)
    }
    tackymethod get_file {args} { jlog get_file {*}$args }
    # Ours last too: a host reads the log, never a file it names.
    tackymethod read {args} {
        jlog read {*}$args -fallback [if {$options(-cache-dir) ne ""} {
            file join $options(-cache-dir) tacky.log
        }]
    }
}
