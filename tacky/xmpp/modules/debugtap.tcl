snit::type tacky_debugtap {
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

    method write {args} {
        array set opts $args
        if {![info exists Taps($opts(-tap))]} {
            error "debugtap write: no such tap: $opts(-tap)"
        }
        {*}[dict get $Taps($opts(-tap)) conn] writeStanza $opts(-stanza)
    }

    # A console is a debug view a host may keep, so the stanza reaches it
    # as the log has it (jlog.tcl): an aesgcm:// URL's key blanked
    # (log_redact_node), then the secrets the log file blanks in the text
    # (jlog's RedactXml: <password/>, <secret/>, a form's private field),
    # the rest as it went over the wire. The text is read back only when
    # RedactXml changed it, so an ordinary stanza is passed on as it came;
    # one it changed into text that does not read back keeps only its
    # shape (log_blank_node).
    method OnDebugStanza {connKey dir stanza} {
        if {![info exists ConnTaps($connKey)]} return
        set stanza [log_redact_node $stanza]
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
