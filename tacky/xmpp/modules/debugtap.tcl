tacky::type tacky_debugtap {
    option -owner -default ""

    variable TapId 0
    variable Taps -array {}       ;# id -> {connKey, conn}
    variable ConnTaps -array {}   ;# connKey -> list of tap IDs

    tackymethod on {args} {
        if {[dict exists $args -acc]} {
            set jid [dict get $args -acc]
            set connKey acc:$jid
            set connCmd [list [$options(-owner) client $jid] conn]
        } elseif {[dict exists $args -token]} {
            set tok [dict get $args -token]
            set connKey reg:$tok
            set session [$options(-owner) register session -token $tok]
            set connCmd [list $session conn]
        } else {
            error "debugtap on needs -acc or -token"
        }

        set id [incr TapId]
        set Taps($id) [dict create connKey $connKey conn $connCmd]
        lappend ConnTaps($connKey) $id
        if {[llength $ConnTaps($connKey)] == 1} {
            {*}$connCmd configure -ondebugstanza \
                [mymethod OnDebugStanza $connKey]
        }
        return $id
    }

    method off {args} {
        set tapId [dict get $args -tap]
        if {![info exists Taps($tapId)]} return
        set connKey [dict get $Taps($tapId) connKey]
        set connCmd [dict get $Taps($tapId) conn]

        set idx [lsearch -exact $ConnTaps($connKey) $tapId]
        if {$idx >= 0} {
            set ConnTaps($connKey) [lreplace $ConnTaps($connKey) $idx $idx]
        }

        if {[llength $ConnTaps($connKey)] == 0} {
            catch { {*}$connCmd configure -ondebugstanza "" }
            unset ConnTaps($connKey)
        }
        unset Taps($tapId)
    }

    # -stanza is a parsed node, or XML text as a JSON host sends it (the
    # schema's type), parsed here as the stream would read it: inside the
    # jabber:client default namespace, so a console's <iq/> needs no xmlns.
    # Text that is not exactly one element is refused with nothing sent.
    # A request (since 1.3.9): answers 1 once the stanza is handed to the
    # stream, the refusal as its error, so a console knows it went.
    tackymethod write {args} {
        array set opts $args
        if {![info exists Taps($opts(-tap))]} {
            error "debugtap write: no such tap: $opts(-tap)"
        }
        set stanza $opts(-stanza)
        if {[string match <* [string trimleft $stanza]]} {
            if {[catch {
                ::tacky::core::xml::parse "<stream xmlns='jabber:client'>$stanza</stream>"
            } parsed]} {
                error "debugtap write: not a stanza: $parsed"
            }
            set kids [dict get $parsed children]
            if {[llength $kids] != 1} {
                error "debugtap write: not a stanza: [llength $kids] elements"
            }
            set stanza [lindex $kids 0]
        }
        {*}[dict get $Taps($opts(-tap)) conn] writeStanza $stanza
        return 1
    }

    # A console is a debug view a host may keep, so the stanza reaches it
    # as the log has it (jlog.tcl): an aesgcm:// URL's key blanked
    # (log_redact_node), then the secrets the log file blanks in the text
    # (jlog's RedactXml: <password/>, <secret/>, a form's private field),
    # the rest as it went over the wire. The text is read back only when
    # RedactXml changed it, so an ordinary stanza is passed on as it came;
    # one it changed into text that does not read back keeps only its
    # shape (log_blank_node). A stanza of more than 2000 elements or
    # 256 Ki characters is cut there first, and says so (log_cut_node).
    method OnDebugStanza {connKey dir stanza} {
        if {![info exists ConnTaps($connKey)]} return
        set stanza [log_redact_node [log_cut_node $stanza 2000 262144]]
        if {![catch {::tacky::core::xml::write $stanza} xml]} {
            set redacted [jlog RedactXml $xml]
            if {$redacted ne $xml && [catch {::tacky::core::xml::parse $redacted} parsed]} {
                set stanza [log_blank_node $stanza 1]
            } elseif {$redacted ne $xml} {
                set stanza $parsed
            }
        }
        foreach id $ConnTaps($connKey) {
            $options(-owner) emit debugtap <Stanza> \
                -tap $id -dir $dir -stanza $stanza
        }
    }
}
