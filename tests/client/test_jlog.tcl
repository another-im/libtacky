package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

# -- level resolution ------------------------------------------------------
#
# On a private instance: these move levels around, and the singleton is what
# the rest of the suite logs through.

proc jlog_probe {} {
    jlog_type create jprobe -defaultlevel warning \
        -logproc {apply {{opts} {lappend ::jlog_seen $opts}}}
    set ::jlog_seen {}
}

set probe {
    -setup {jlog_probe}
    -cleanup {jprobe destroy; unset -nocomplain ::jlog_seen}
}

test jlog-inherit-after-child-logged {a parent level reaches a child that already logged} \
    {*}$probe -body {
        # Resolve the child before the parent moves.
        jprobe getLevel ::a.b
        jprobe setLevel ::a debug
        jprobe getLevel ::a.b
    } -result debug

test jlog-explicit-child-wins {an explicit child level survives a parent change} \
    {*}$probe -body {
        jprobe setLevel ::a.b error
        jprobe setLevel ::a debug
        jprobe getLevel ::a.b
    } -result error

test jlog-normalizes-both-ways {setLevel on a bare name reaches a bare child} \
    {*}$probe -body {
        jprobe setLevel gui verbose
        list [jprobe getLevel gui.chatarea] [jprobe getLevel ::gui.chatarea]
    } -result {verbose verbose}

test jlog-defaultlevel-applies-late {changing -defaultlevel reaches objects that already logged} \
    {*}$probe -body {
        jprobe getLevel ::a.b
        jprobe configure -defaultlevel verbose
        jprobe getLevel ::a.b
    } -result verbose

test jlog-defaultlevel-rejected-at-construction {a bad -defaultlevel never reaches an instance} \
    -body {
        jlog_type create jbad -defaultlevel dbeug
    } -cleanup {
        catch {jbad destroy}
    } -returnCodes error -match glob -result {*unknown log level "dbeug"*}

test jlog-configuredebug-rejects-unknown-level {--debug-level is not a way around the check} \
    {*}$probe -body {
        jprobe configureDebug -debug-level dbeug
    } -returnCodes error -match glob -result {unknown log level "dbeug"*}

test jlog-set_level-rejects-unknown-for-subtree {a bad level is refused for an object too} \
    {*}$probe -body {
        jprobe setLevel ::a dbeug
    } -returnCodes error -match glob -result {unknown log level "dbeug"*}

# stdout is the daemon's wire (tackyd-json's length-prefixed frames). In a child, to tell the
# two channels apart.
test jlog-no-logproc-avoids-stdout {a logger with no sink writes to stderr, not stdout} \
    -setup {
        set root [file normalize [file join [file dirname [info script]] .. ..]]
        set child [makeFile [subst -nocommands {
            lappend auto_path [file join $root tacky] \
                {*}[glob -nocomplain -type d [file join $root _build/ext *]]
            package require tacky::xmpp::client
            jlog_type create t -defaultlevel debug
            t log error "sink probe" -obj ::c
        }] jlog-sink.tcl]
        set outfile [file join [temporaryDirectory] jlog-sink.out]
        set errfile [file join [temporaryDirectory] jlog-sink.err]
    } -body {
        exec [info nameofexecutable] $child > $outfile 2> $errfile
        list [string match "*sink probe*" [viewFile jlog-sink.out]] \
             [string match "*sink probe*" [viewFile jlog-sink.err]]
    } -cleanup {
        removeFile jlog-sink.tcl
        file delete -force $outfile $errfile
    } -result {0 1}

# A Windows GUI executable has no standard channels: the stderr sink then
# loses its line, and the caller (the backend's constructor at boot) goes on.
test jlog-no-stderr-does-not-throw {with no stderr channel a record is dropped, not raised} \
    -setup {
        set root [file normalize [file join [file dirname [info script]] .. ..]]
        set child [makeFile [subst -nocommands {
            lappend auto_path [file join $root tacky] \
                {*}[glob -nocomplain -type d [file join $root _build/ext *]]
            package require tacky::xmpp::client
            jlog_type create t -defaultlevel debug
            close stderr
            t log error "sink probe" -obj ::c
            puts survived
        }] jlog-nostderr.tcl]
    } -body {
        exec [info nameofexecutable] $child
    } -cleanup {
        removeFile jlog-nostderr.tcl
    } -result survived

# -- write -----------------------------------------------------------------

test jlog-write-rejects-unknown-level {write rejects a level outside the vocabulary} \
    {*}$probe -body {
        jprobe write -level chatty -text hi
    } -returnCodes error -match glob -result {unknown log level "chatty"*}

test jlog-log-rejects-unknown-level {a misspelled level is refused, not dropped} \
    {*}$probe -body {
        jprobe log warnign "vanishes without this"
    } -returnCodes error -match glob -result {unknown log level "warnign"*}

test jlog-native-unknown-level-survives {an unknown native level is logged, not lost} \
    {*}$probe -body {
        jprobe setLevel ::rtcma debug
        jprobe nativeLog rtcma 0 trace "from the future"
        set rec [lindex $::jlog_seen 0]
        list [dict get $rec -level] [dict get $rec -text]
    } -result {error {[trace] from the future}}

test jlog-write-none-is-silent {write drops a record at the silence threshold} \
    {*}$probe -body {
        jprobe setLevel frontend verbose
        jprobe write -level none -text hi
        llength $::jlog_seen
    } -result 0

test jlog-write-defaults-obj {write without -obj does not guess from the calling frame} \
    {*}$probe -body {
        jprobe setLevel frontend debug
        jprobe write -level debug -text hi
        dict get [lindex $::jlog_seen 0] -obj
    } -result frontend

# -- line format -----------------------------------------------------------

test jlog-format-timestamp-and-acc {a line carries date, milliseconds and the account} \
    {*}$probe -body {
        jprobe FormatLine {-level error -text boom -obj ::c -acc user@example.com}
    } -match regexp \
      -result {^\[\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3} error\] user@example\.com ::c: boom$}

test jlog-format-omits-empty-acc {an accountless line has no stray separator} \
    {*}$probe -body {
        string match {*] ::c: boom} [jprobe FormatLine {-level error -text boom -obj ::c}]
    } -result 1

# -- what a stanza's line costs ---------------------------------------------

# Redacting is the dear part of a debug line: a sealed message has some forty
# elements, and a catch-up logs thousands of them.
test jlog-a-stanza-is-redacted-once \
    {a stanza logged to the file or to stderr goes through the redaction once an element, not again as its line is written; a record handed to FormatLine alone still goes through it} \
    {*}$probe -body {
        set path [makeFile {} jlog-once.log]
        jprobe setLevel ::c debug
        jprobe set_file -path $path
        set stanza [j message -from romeo@montague.lit/garden {
            j encrypted -ns eu.siacs.conversations.axolotl { j header -sid 1 { j key -rid 2 -body AAAA } }
            j password -body SECRET1
        }]
        set ::jlog_nodes 0
        trace add execution log_redact_node enter {apply {args { incr ::jlog_nodes }}}
        try {
            jprobe log debug "stanza in" -obj ::c -stanza $stanza
            set logged $::jlog_nodes
            set line [jprobe FormatLine [list -level debug -text "stanza in" -obj ::c -stanza $stanza]]
        } finally {
            trace remove execution log_redact_node enter {apply {args { incr ::jlog_nodes }}}
        }
        set fh [open $path r]; set text [read $fh]; close $fh
        list $logged [expr {$::jlog_nodes - $logged}] [regexp SECRET $text] [string match *<key* $text] [regexp SECRET $line]
    } -cleanup {
        jprobe destroy
        removeFile jlog-once.log
        unset -nocomplain ::jlog_seen ::jlog_nodes
    } -result {5 5 0 1 0}

test jlog-the-short-way-past-the-rules-changes-nothing \
    {a text handed back without asking the redaction's rules is one that none of them would have touched} -body {
        set odd {}
        foreach t [list {} 0123456789abcdef QUJDREVG== pwd== PWD=== x/ice-pwd== {pwd"==} pwd'== credential== ufrag== password= code= {?code=} {&access_token=x} a=b \
                aesgcm://h/x#key aesgcm%3A%2F%2Fh%2Fx%23key {xmpp:a@b?register;preauth=T} {?join;password=T} \
                turn:user:pw@host stuns:u:p@h {Cand[a:b:c:1:2:3]} ice-pwd:abc pwd:abc {"icePwd":"abc"} pwd=abc \
                "-password\tx" "-key\nx" "session_key\u00a0AAAABBBBCCCCDDDD" "k AAAABBBBCCCCDDDDEEEE" \
                {redirect refused: https://h/x}] {
            set full [::tacky::redact::url $t]
            set full [::tacky::redact::refusedRedirects $full]
            set full [::tacky::redact::keyWords $full]
            set full [::tacky::redact::options $full $::tacky::redact::secretKeys <redacted>]
            set full [::tacky::media::redact $full]
            if {[log_redact $t] ne $full} { lappend odd $t }
        }
        set odd
    } -result {}

# -- choosing the sink -----------------------------------------------------

# Every stanza is logged at debug level as it went over the wire; the secrets
# some carry are blanked in the line (review 2026-09-29 tcl M16).
test jlog-format-blanks-stanza-secrets \
    {register and MUC passwords, a <secret/> element and private form fields are blanked} \
    {*}$probe -body {
        set lines {}
        foreach xml {
            {<iq xmlns='jabber:client' type='set' id='a'><query xmlns='jabber:iq:register'><username>al</username><password>SECRET1</password></query></iq>}
            {<presence xmlns='jabber:client' to='r@muc/n'><x xmlns='http://jabber.org/protocol/muc'><password>SECRET2</password></x></presence>}
            {<iq xmlns='jabber:client' type='set' id='b'><pubsub xmlns='http://jabber.org/protocol/pubsub'><publish node='urn:example:secrets'><item><secret>SECRET3</secret></item></publish></pubsub></iq>}
            {<iq xmlns='jabber:client' type='set' id='c'><command xmlns='http://jabber.org/protocol/commands'><x xmlns='jabber:x:data' type='submit'><field var='passphrase'><value>SECRET4</value></field><field var='device' type='text-private'><value>SECRET5</value></field><field var='nick'><value>kept</value></field></x></command></iq>}
        } {
            lappend lines [jprobe FormatLine [list -level debug -text "stanza out" -obj ::c \
                -stanza [::tacky::core::xml::parse $xml]]]
        }
        set all [join $lines \n]
        list [regexp {SECRET} $all] [regexp {<value>kept</value>} $all] \
            [regexp {<username>al</username>} $all]
    } -result {0 1 1}

# A form field is private by its var as well as by its type: a room's secret
# that the room declared text-single, an old password with no type. Ported
# from tacky 997728d.
test jlog-format-blanks-fields-named-for-a-secret \
    {a field whose var names a password or secret is blanked whatever its type, and a boolean so named is kept} \
    {*}$probe -body {
        set xml {<iq xmlns='jabber:client' type='set' id='d' to='room@muc'><query xmlns='http://jabber.org/protocol/muc#owner'><x xmlns='jabber:x:data' type='submit'><field var='muc#roomconfig_roomsecret' type='text-single'><value>SECRET6</value></field><field var='Old_Password'><value>SECRET7</value></field><field var='muc#roomconfig_passwordprotectedroom' type='boolean'><value>1</value></field><field var='muc#roomconfig_roomname'><value>Balcony</value></field></x></query></iq>}
        set line [jprobe FormatLine [list -level debug -text "stanza out" -obj ::c \
            -stanza [::tacky::core::xml::parse $xml]]]
        list [regexp {SECRET} $line] [regexp {<value>1</value>} $line] \
            [regexp {<value>Balcony</value>} $line]
    } -result {0 1 1}

# An aesgcm:// URL's fragment is the file's key (XEP-0454): no record
# carries it, whatever logged it -- a module's text, a host's `log write`,
# a stanza dump of a message that came in the clear -- and whichever sink
# takes the record: a -logproc of the embedder's, the line format, the file.
test jlog-record-carries-no-aesgcm-key \
    {an aesgcm:// fragment in a record's text or stanza reaches neither the -logproc, nor the line, nor the log file} \
    {*}$probe -body {
        set frag [string repeat 0a 12][string repeat 1b 32]
        set stanza [j message -from romeo@montague.lit/garden -type chat {
            j body -body "aesgcm://up.example/pic.png#$frag"
            j x -ns jabber:x:oob { j url -body "AESGCM://up.example/pic.png#$frag" }
            j url-data -ns http://jabber.org/protocol/url-data -target "aesgcm://up.example/pic.png#$frag"
        }]
        jprobe setLevel ::c verbose
        jprobe log debug "download of aesgcm://up.example/pic.png#$frag failed" -obj ::c -stanza $stanza
        jprobe write -level error -text "host saw aesgcm://up.example/pic.png#$frag" -obj ::c
        set recs $::jlog_seen
        set lines [lmap r $recs {jprobe FormatLine $r}]
        set path [makeFile {} jlog-aesgcm.log]
        jprobe set_file -path $path
        jprobe log debug "aesgcm://up.example/pic.png#$frag" -obj ::c -stanza $stanza
        set fh [open $path r]; set text [read $fh]; close $fh
        set dumps [lmap r $recs {expr {[dict exists $r -stanza] ? [::tacky::core::xml::write [dict get $r -stanza]] : ""}}]
        list [regexp $frag $recs] [regexp $frag $dumps] [regexp $frag $lines] [regexp $frag $text] \
            [regexp $frag [dict get [jprobe read] text]] \
            [string match {*aesgcm://up.example/pic.png#<redacted>*} $text]
    } -cleanup {
        removeFile jlog-aesgcm.log
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result {0 0 0 0 0 1}

# A Matrix file's mxc:// url carries its key the same way (matrix.tcl).
test jlog-record-carries-no-mxc-key \
    {an mxc:// fragment in a record's text or stanza is redacted like an aesgcm:// one} \
    {*}$probe -body {
        set frag [string repeat 0a 16][string repeat 1b 32][string repeat 2c 32]
        set stanza [j message -from romeo@montague.lit/garden -type chat {
            j body -body "mxc://matrix.org/abc#$frag"
            j url-data -ns http://jabber.org/protocol/url-data -target "MXC://matrix.org/abc#$frag"
        }]
        jprobe setLevel ::c verbose
        jprobe log debug "download of mxc://matrix.org/abc#$frag failed" -obj ::c -stanza $stanza
        set recs $::jlog_seen
        set lines [lmap r $recs {jprobe FormatLine $r}]
        set dumps [lmap r $recs {expr {[dict exists $r -stanza] ? [::tacky::core::xml::write [dict get $r -stanza]] : ""}}]
        list [regexp $frag $recs] [regexp $frag $dumps] [regexp $frag $lines] \
            [regexp {mxc://matrix.org/abc#<redacted>} $lines]
    } -cleanup {
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result {0 0 0 1}

# A debug line quoting a storage request names the host's device keys: K1
# as -key and -deviceKey, and on a store split into two tiers (2026-10-20)
# the main tier's K2 as -mainKey and -mainDeviceKey, which with data.keys
# opens every archive. Neither reaches a record or the line (the review of
# 2026-10-20 found K2 written in the clear beside a blanked K1).
test jlog-record-carries-no-device-keys \
    {-key, -deviceKey, -mainKey and -mainDeviceKey in a record's text reach neither the -logproc nor the line} \
    {*}$probe -body {
        jprobe setLevel ::c verbose
        jprobe log debug "storage unlock -pin 123456 -deviceKey K1SECRETaaaa -mainDeviceKey K2SECRETbbbb -mainKey K2SECRETbbbb -command x" -obj ::c
        jprobe log debug "storage split -key K1SECRETaaaa -mainKey K2SECRETbbbb" -obj ::c
        set lines [lmap r $::jlog_seen {jprobe FormatLine $r}]
        list [regexp {SECRET} $::jlog_seen] [regexp {SECRET} $lines] \
            [string match {*-deviceKey <redacted> -mainDeviceKey <redacted> -mainKey <redacted> -command x*} [lindex $lines 0]] \
            [string match {*split -key <redacted> -mainKey <redacted>*} [lindex $lines 1]]
    } -result {0 0 1 1}

# A XEP-0448 source carries the file's key and iv as elements of their own
# (urn:xmpp:esfs:0), beside the https URL: a stanza dump blanks them,
# decrypted or not; the rest of the source stays.
test jlog-stanza-dump-blanks-an-esfs-key-and-iv \
    {the <key/> and <iv/> of an esfs source are blanked in a dumped stanza, its cipher and url kept} \
    {*}$probe -body {
        set stanza [j message -from romeo@montague.lit/garden -type chat {
            j file-sharing -ns urn:xmpp:sfs:0 {
                j sources {
                    j encrypted -ns urn:xmpp:esfs:0 -cipher urn:xmpp:ciphers:aes-256-gcm-nopadding:0 {
                        j key -ns urn:xmpp:esfs:0 -body S0VZLUtFWS1LRVktS0VZLUtFWS1LRVkK
                        j iv -ns urn:xmpp:esfs:0 -body SVYtSVYtSVYtSVYK
                        j sources -ns urn:xmpp:sfs:0 {
                            j url-data -ns http://jabber.org/protocol/url-data -target https://up.example/x.png
                        }
                    }
                }
            }
        }]
        jprobe setLevel ::c verbose
        jprobe log debug "stanza in" -obj ::c -stanza $stanza
        set line [jprobe FormatLine [lindex $::jlog_seen 0]]
        list [regexp {S0VZ|SVYt} $line] [regexp {<key[^>]*>\[redacted\]</key>} $line] \
            [regexp {<iv[^>]*>\[redacted\]</iv>} $line] \
            [string match {*cipher='urn:xmpp:ciphers:aes-256-gcm-nopadding:0'*target='https://up.example/x.png'*} $line]
    } -result {0 1 1 1}

# A XEP-0363 slot's PUT URL and its Authorization and Cookie headers are
# the upload's capability (anyone holding them can write the file): a
# stanza dump and the debug tap blank them, the GET URL and other headers
# kept.
test jlog-stanza-dump-blanks-an-upload-slots-put-url-and-headers \
    {the <put/> url and its Authorization and Cookie <header/>s of an HTTP upload slot are blanked in a dumped stanza, by the node pass and the text pass; the get url and the Expires header stay} \
    {*}$probe -body {
        set stanza [j iq -type result -from upload.montague.lit -id u1 {
            j slot -ns urn:xmpp:http:upload:0 {
                j put -url https://up.montague.lit/put/SIGNATUREsecret/x.png {
                    j header -name Authorization -body "Basic QUxBRERJTjpvcGVuc2VzYW1lSECRET"
                    j header -name Cookie -body "foo=COOKIEsecret"
                    j header -name Expires -body "Tue, 08 Dec 2026 10:00:00 GMT"
                }
                j get -url https://up.montague.lit/get/x.png
            }
        }]
        jprobe setLevel ::c verbose
        jprobe log debug "stanza in" -obj ::c -stanza $stanza
        set line [jprobe FormatLine [lindex $::jlog_seen 0]]
        set tap [::tacky::core::xml::write [log_redact_node $stanza]]
        set text [jprobe RedactXml [::tacky::core::xml::write $stanza]]
        list [regexp {SECRET|secret} $line] [regexp {SECRET|secret} $tap] [regexp {SECRET|secret} $text] \
            [string match {*get url='https://up.montague.lit/get/x.png'*} $line] \
            [string match {*Tue, 08 Dec 2026*} $line]
    } -result {0 0 0 1 1}

test jlog-trace-blanks-an-uploads-bytes \
    {the -data of a method in a trace is blanked as a -body is, where it stands and where it recurs; -data-dir is not it} \
    -body {
        set out [::tacky::redact::trace "failed on opaquebytes\n\"\$self upload -secret_body 1 -data opaquebytes -data-dir /here\""]
        list [regexp opaquebytes $out] [string match {*-data <redacted> -data-dir /here*} $out]
    } -result {0 1}

# Matrix key words in a trace (audit 2026-11-02, F2's "For other owners"):
# a typed dict `session_key {s VALUE}` or `k {s VALUE}`, or the word pair
# with the value bare, has its value blanked where it stands and where it
# recurs; a `k` that is no key word is left alone.
test jlog-trace-blanks-typed-dict-key-words \
    {session_key {s ..} and k {s ..} in a trace are blanked, and so is each value where it recurs} \
    -body {
        set v1 [string repeat AAAA 11]
        set v2 [string repeat BBBB 11]
        set t "while executing\n\"OnKey !r session_key {s $v1} k {s $v2}\"\n(value $v1)"
        set out [::tacky::redact::trace $t]
        list [regexp {AAAA|BBBB} $out] \
            [string match {*session_key {s <redacted>} k {s <redacted>}*} $out]
    } -result {0 1}

test jlog-trace-blanks-plain-key-word-pairs \
    {session_key VALUE and k VALUE as bare word pairs are blanked; a loop's k, a short value and kk are kept} \
    -body {
        set v1 [string repeat CCCC 11]
        set v2 [string repeat DDDD 11]
        set t "x session_key $v1 y\n{k $v2}\nforeach k \$list\nk short\nkk [string repeat EEEE 5]"
        set out [::tacky::redact::trace $t]
        list [regexp {CCCC|DDDD} $out] [regexp {EEEE} $out] \
            [string match {*foreach k $list*} $out] [string match {*k short*} $out]
    } -result {0 1 1 1}

# Invitation tokens (audit 2026-11-02 W2-3): XEP-0488's <token/> and
# <revoke/>, XEP-0445's <preauth token/>, and the preauth, password and
# ibr-token parameters of an xmpp: URI.
test jlog-stanza-dump-blanks-invitation-tokens \
    {a muc-token-invite <token/> and <revoke/>, and a pars <preauth token/>, are blanked in a dumped stanza} \
    {*}$probe -body {
        set stanza [j iq -type result -from room@muc.example -id t1 {
            j tokens -ns urn:xmpp:muc-token-invite:0 {
                j token -ns urn:xmpp:muc-token-invite:0 -body TOKENFFFF1
                j revoke -ns urn:xmpp:muc-token-invite:0 -body TOKENFFFF2
            }
            j preauth -ns urn:xmpp:pars:0 -token TOKENFFFF3
        }]
        jprobe setLevel ::c verbose
        jprobe log debug "stanza in" -obj ::c -stanza $stanza
        set line [jprobe FormatLine [lindex $::jlog_seen 0]]
        list [regexp {TOKENFFFF} $line] [regexp {token='\[redacted\]'} $line]
    } -result {0 1}

# A MUX service's invite token in the native <join/> and <preview/>, and
# its creation-token form field (review of feat/mux-client, H1).
test jlog-stanza-dump-blanks-mux-join-preview-and-creation-tokens \
    {a MUX <join/>'s and <preview/>'s <token/> and a creation-token field are blanked in a dumped stanza, by the node pass and by the text pass alone} \
    {*}$probe -body {
        set join [j iq -type set -to room@mux.example -id j1 {
            j join -ns https://ns.another.im/mux/0 {
                j nick -ns http://jabber.org/protocol/nick -body Juliet
                j token -body TOKENMMMM1
                j subscribe -channel room.dev@mux.example -level all
            }
        }]
        set preview [j iq -type get -to room@mux.example -id p1 {
            j preview -ns https://ns.another.im/mux/0 { j token -body TOKENMMMM2 }
        }]
        set create [j iq -type set -to mux.example -id c1 {
            j create -ns https://ns.another.im/mux/0 -room proj {
                j x -ns jabber:x:data -type submit {
                    j field -var creation-token { j value -body TOKENMMMM3 }
                    j field -var name { j value -body Project }
                }
            }
        }]
        jprobe setLevel ::c verbose
        set lines {}
        foreach st [list $join $preview $create] {
            set ::jlog_seen {}
            jprobe log debug "stanza out" -obj ::c -stanza $st
            lappend lines [jprobe FormatLine [lindex $::jlog_seen 0]]
        }
        set text [jprobe RedactXml [join [lmap st [list $join $preview $create] {
            ::tacky::core::xml::write $st }] ""]]
        list [regexp {TOKENMMMM} [join $lines]] [regexp {TOKENMMMM} $text] \
            [string match {*Juliet*room.dev@mux.example*} [lindex $lines 0]] \
            [string match {*Project*} [lindex $lines 2]]
    } -result {0 0 1 1}

test jlog-uri-invitation-parameters-are-blanked \
    {preauth, password and ibr-token in an xmpp: URI are blanked in a log line and a trace, the rest of the URI kept} \
    {*}$probe -body {
        set uris {xmpp:juliet@example.lit?roster;preauth=GGGG1234;ibr=y
            xmpp:room@muc.example.lit?join;password=GGGG5678
            xmpp:example.lit?register;ibr-token=GGGG9012}
        jprobe setLevel ::c verbose
        jprobe log debug "link [join $uris { }]" -obj ::c
        set line [jprobe FormatLine [lindex $::jlog_seen 0]]
        set tr [::tacky::redact::trace "parse_uri -uri [lindex $uris 0]"]
        list [regexp {GGGG} $line] [regexp {GGGG} $tr] \
            [string match {*?roster;preauth=<redacted>;ibr=y*} $line] \
            [string match {*?join;password=<redacted>*} $line]
    } -result {0 0 1 1}

test jlog-set_file-redirects {set_file points later records at the new file} \
    {*}$probe -body {
        set path [makeFile {} jlog-set_file.log]
        jprobe set_file -path $path
        jprobe setLevel ::c debug
        jprobe log error "to the file" -obj ::c
        set fh [open $path r]
        set text [read $fh]
        close $fh
        list [string match "*::c: to the file*" $text] [jprobe get_file]
    } -cleanup {
        removeFile jlog-set_file.log
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -match glob -result {1 *jlog-set_file.log}

test jlog-set_file-empty-returns-to-stderr {an empty path drops the file sink} \
    {*}$probe -body {
        jprobe set_file -path [makeFile {} jlog-set_file.log]
        jprobe set_file -path ""
        list [jprobe get_file] [lindex [jprobe cget -logproc] end]
    } -cleanup {
        removeFile jlog-set_file.log
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result {{} stderrWriter}

test jlog-set_enabled-names-the-file {enabling puts tacky.log in the given directory} \
    {*}$probe -body {
        set dir [makeDirectory jlog-cache]
        jprobe set_enabled -enabled 1 -dir $dir
        string equal [jprobe get_file] [file join $dir tacky.log]
    } -cleanup {
        removeDirectory jlog-cache
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result 1

test jlog-set_enabled-off-returns-to-stderr {disabling drops the file sink} \
    {*}$probe -body {
        jprobe set_enabled -enabled 1 -dir [makeDirectory jlog-cache]
        jprobe set_enabled -enabled 0
        list [jprobe get_file] [lindex [jprobe cget -logproc] end]
    } -cleanup {
        removeDirectory jlog-cache
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result {{} stderrWriter}

# Without a cache dir the file would land in the process's cwd.
test jlog-set_enabled-needs-a-directory {enabling with no directory refuses} \
    {*}$probe -body {
        jprobe set_enabled -enabled 1
    } -cleanup {
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -returnCodes error -result {cannot write a log file: no directory configured}

test jlog-set_enabled-rejects-non-boolean {enabling takes only a boolean} \
    {*}$probe -body {
        jprobe set_enabled -enabled maybe
    } -cleanup {
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -returnCodes error -match glob -result {invalid -enabled "maybe"*}

# An embedded host names a cache dir backend honours; the log follows it there.
test log-set_enabled-uses-backend-cache-dir {the module logs into backend's cache dir} \
    -setup {set logdir [makeDirectory jlog-cache]} -body {
        tacky_log create logprobe -cache-dir $logdir
        logprobe set_enabled -enabled 1 -dir /should/be/overridden
        string equal [jlog get_file] [file join $logdir tacky.log]
    } -cleanup {
        jlog set_file -path ""
        logprobe destroy
        removeDirectory jlog-cache
    } -result 1

# -- native loggers --------------------------------------------------------
#
# libdatachannel, rtcma and rtcmv are the datachannel backend's engines, one
# sink split by the adapter (tacky::media::native); a source whose command is
# not there keeps its level for later, so only the refiltering test needs the
# real binding.

set native {
    -setup {jlog_probe}
    -cleanup {
        jprobe set_native_level -level none
        jprobe destroy
        unset -nocomplain ::jlog_seen
    }
}

test jlog-set_native_level-round-trips {a source reads back the level it was set to} \
    {*}$native -body {
        jprobe set_native_level -source rtcma -level debug
        list [jprobe get_native_level -source rtcma] \
             [jprobe get_native_level -source libdatachannel]
    } -result {debug none}

test jlog-set_native_level-covers-every-source {omitting -source drives them all} \
    {*}$native -body {
        jprobe set_native_level -level info
        list [jprobe get_native_level -source rtcma] \
             [jprobe get_native_level -source libdatachannel]
    } -result {info info}

test jlog-set_native_level-none-turns-off {none reads back as off} \
    {*}$native -body {
        jprobe set_native_level -source rtcma -level verbose
        jprobe set_native_level -source rtcma -level none
        jprobe get_native_level -source rtcma
    } -result none

test jlog-set_native_level-stops-jlog-refiltering {the library's own filter is the only one} \
    -constraints nativeMedia {*}$native -body {
        package require tacky::media::native
        jprobe set_native_level -source rtcma -level debug
        jprobe getLevel ::rtcma
    } -result verbose

test jlog-set_native_level-rejects-unknown-source {a bad source name is refused} \
    {*}$native -body {
        jprobe set_native_level -source telepathy -level debug
    } -returnCodes error -match glob -result {unknown native log source "telepathy"*}

# webrtc lives in a library loaded later, if at all: the level is kept for
# it (applynative applies it once the library registers) and its absence is
# not an error.
test jlog-set_native_level-keeps-a-level-for-a-library-not-yet-loaded \
    {a source whose library is not here yet takes the level quietly} \
    {*}$native -body {
        jprobe set_native_level -source webrtc -level debug
        jprobe get_native_level -source webrtc
    } -result debug

test jlog-get_native_level-needs-a-source {there is no single native level to report} \
    {*}$native -body {
        jprobe get_native_level
    } -returnCodes error -match glob -result {-source is required*}

# -- writer robustness -----------------------------------------------------

test jlog-file-failure-does-not-throw {an unwritable log file never throws into the caller} \
    {*}$probe -body {
        # A path under a plain file cannot be opened, on any platform.
        set blocker [makeFile {} jlog-blocker]
        jprobe fileWriter [file join $blocker nested.log] {-level error -text boom -obj ::c}
        return reached
    } -cleanup {
        removeFile jlog-blocker
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result reached

# ~46 bytes a line, so 100 of them cross a 4k cap exactly once: a second
# rotation would need roughly twice as many.
proc jlog_fill {n} {
    jprobe setLevel ::c debug
    for {set i 0} {$i < $n} {incr i} {
        jprobe log error "record $i" -obj ::c
    }
}

test jlog-rotate-moves-the-old-records {past the cap the earlier records are in .1} \
    {*}$probe -body {
        set path [file join [makeDirectory jlog-rot] app.log]
        jprobe configure -maxlogbytes 4096
        jprobe set_file -path $path
        jlog_fill 100
        list [string match "*record 0*" [viewFile app.log [file join [temporaryDirectory] jlog-rot]]] \
             [string match "*record 0*" [viewFile app.log.1 [file join [temporaryDirectory] jlog-rot]]] \
             [string match "*record 99*" [viewFile app.log [file join [temporaryDirectory] jlog-rot]]]
    } -cleanup {
        removeDirectory jlog-rot
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result {0 1 1}

test jlog-rotate-disabled-by-zero {a zero cap leaves the file alone} \
    {*}$probe -body {
        set path [file join [makeDirectory jlog-rot] app.log]
        jprobe configure -maxlogbytes 0
        jprobe set_file -path $path
        jlog_fill 100
        list [string match "*record 0*" [viewFile app.log [file join [temporaryDirectory] jlog-rot]]] \
             [file exists $path.1]
    } -cleanup {
        removeDirectory jlog-rot
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result {1 0}

test jlog-rotate-keeps-both-private {neither generation is left world-readable} \
    -constraints unix {*}$probe -body {
        set path [file join [makeDirectory jlog-rot] app.log]
        jprobe configure -maxlogbytes 4096
        jprobe set_file -path $path
        jlog_fill 100
        list [string range [file attributes $path -permissions] end-2 end] \
             [string range [file attributes $path.1 -permissions] end-2 end]
    } -cleanup {
        removeDirectory jlog-rot
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result {600 600}

test jlog-set_file-creates-private-file {a log file is readable only by its owner} \
    -constraints unix {*}$probe -body {
        jprobe set_file -path [file join [makeDirectory jlog-perm] app.log]
        string range [file attributes [jprobe get_file] -permissions] end-2 end
    } -cleanup {
        removeDirectory jlog-perm
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result 600

test jlog-file-recreated-stays-private {a log deleted underneath comes back owner-only} \
    -constraints unix {*}$probe -body {
        jprobe set_file -path [file join [makeDirectory jlog-perm] app.log]
        file delete [jprobe get_file]
        jprobe setLevel ::c debug
        jprobe log error "recreated" -obj ::c
        string range [file attributes [jprobe get_file] -permissions] end-2 end
    } -cleanup {
        removeDirectory jlog-perm
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result 600

# -- the log module over each transport ------------------------------------

tacky_test log-get_level-default {get_level with no -obj reports the default level} \
    -body {
        wait_call tacky log get_level
    } -result warning

tacky_test log-set_level-roundtrip {a level set for an object reads back for its children} \
    -body {
        tacky log set_level -obj ::probe -level verbose
        list [wait_call tacky log get_level -obj ::probe] \
             [wait_call tacky log get_level -obj ::probe.child]
    } -result {verbose verbose}

tacky_test log-set_level-rejects-unknown {a bad level reaches -onerror across the wire} \
    -body {
        wait_call_error tacky log set_level -obj ::probe -level chatty
    } -match glob -result {unknown log level "chatty"*}

tacky_test log-write-sugar {the level-first sugar reaches write across the wire} \
    -body {
        # Silenced first, so the record never reaches the suite's own output.
        tacky log set_level -obj gui.testcase -level none
        tacky log warning "quiet please" -obj gui.testcase
        return reached
    } -result reached

# get_level hands out "none" and set_level takes it, so a caller piping a
# configured level into write will sooner or later pass it one.
tacky_test log-write-takes-a-level-from-get_level {writing at a level the API returned does not throw} \
    -body {
        tacky log set_level -obj gui.testcase -level none
        tacky log [wait_call tacky log get_level -obj gui.testcase] \
            "goes nowhere" -obj gui.testcase
        return reached
    } -result reached

# -- reading the log back (log read) ---------------------------------------

test jlog-read-answers-the-newest-lines {read -lines answers the last lines, oldest first} \
    {*}$probe -body {
        jprobe set_file -path [file join [makeDirectory jlog-read] app.log]
        jlog_fill 10
        set r [jprobe read -lines 3]
        list [regsub -all {\[[^]]*\] } [dict get $r text] {}] \
             [dict get $r truncated] [string equal [dict get $r path] [jprobe get_file]]
    } -cleanup {
        removeDirectory jlog-read
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result [list "::c: record 7\n::c: record 8\n::c: record 9" 1 1]

test jlog-read-whole-file-is-not-truncated {a log within both bounds comes back whole} \
    {*}$probe -body {
        jprobe set_file -path [file join [makeDirectory jlog-read] app.log]
        jlog_fill 3
        set r [jprobe read]
        list [llength [split [dict get $r text] \n]] [dict get $r truncated] \
             [string match "*record 0*record 2" [dict get $r text]]
    } -cleanup {
        removeDirectory jlog-read
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result {3 0 1}

test jlog-read-puts-the-rotated-file-in-front {a log just rotated still shows what came before} \
    {*}$probe -body {
        set path [file join [makeDirectory jlog-read] app.log]
        jprobe configure -maxlogbytes 4096
        jprobe set_file -path $path
        jlog_fill 100
        set lines [split [dict get [set r [jprobe read -lines 1000]] text] \n]
        list [file exists $path.1] [llength $lines] [dict get $r truncated] \
             [string match "*record 0" [lindex $lines 0]] \
             [string match "*record 99" [lindex $lines end]]
    } -cleanup {
        removeDirectory jlog-read
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result {1 100 0 1 1}

test jlog-read-byte-bound-leaves-out-the-cut-line {a read that starts mid-line drops that line} \
    {*}$probe -body {
        jprobe set_file -path [file join [makeDirectory jlog-read] app.log]
        jlog_fill 20
        set r [jprobe read -bytes 100]
        set lines [split [dict get $r text] \n]
        list [dict get $r truncated] [expr {[llength $lines] >= 1}] \
             [lsearch -not -glob $lines {\[*}] [string match "*record 19" [lindex $lines end]]
    } -cleanup {
        removeDirectory jlog-read
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result {1 1 -1 1}

test jlog-read-byte-bound-reaches-into-the-rotated-file {the byte bound spans both generations} \
    {*}$probe -body {
        set path [file join [makeDirectory jlog-read] app.log]
        jprobe configure -maxlogbytes 4096
        jprobe set_file -path $path
        jlog_fill 100
        # The current file holds the few records since rotation; the rest of
        # the budget comes from the end of .1, cut mid-line.
        set budget [expr {[file size $path] + 200}]
        set r [jprobe read -bytes $budget]
        set lines [split [dict get $r text] \n]
        list [dict get $r truncated] [lsearch -not -glob $lines {\[*}] \
             [expr {[string length [dict get $r text]] <= $budget}] \
             [string match "*record 99" [lindex $lines end]]
    } -cleanup {
        removeDirectory jlog-read
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result {1 -1 1 1}

test jlog-read-without-a-file-is-empty {no log file answers nothing, not an error} \
    {*}$probe -body {
        jprobe set_file -path ""
        jprobe read
    } -cleanup {
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result {text {} truncated 0 path {}}

test jlog-read-falls-back-to-a-log-switched-off {a log no longer written can still be read} \
    {*}$probe -body {
        set path [file join [makeDirectory jlog-read] app.log]
        jprobe set_file -path $path
        jlog_fill 2
        jprobe set_file -path ""
        set r [jprobe read -fallback $path]
        list [string equal [dict get $r path] $path] \
             [string match "*record 0*record 1" [dict get $r text]]
    } -cleanup {
        removeDirectory jlog-read
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result {1 1}

test jlog-read-replaces-bytes-that-are-not-utf8 {a stray byte from a native library does not fail the read} \
    {*}$probe -body {
        set path [file join [makeDirectory jlog-read] app.log]
        set fd [open $path wb]
        puts -nonewline $fd "ok \xff\xfe line\n\xc3\xa9t\xc3\xa9\n"
        close $fd
        jprobe set_file -path $path
        dict get [jprobe read] text
    } -cleanup {
        removeDirectory jlog-read
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result "ok �� line\nété"

test jlog-read-rejects-a-bound-that-is-not-positive {a zero or non-numeric bound is refused} \
    {*}$probe -body {
        list [catch {jprobe read -lines 0} e1] $e1 [catch {jprobe read -bytes lots} e2] $e2
    } -cleanup {
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result {1 {invalid -lines "0": must be a positive integer} 1 {invalid -bytes "lots": must be a positive integer}}

test jlog-read-caps-a-bound-past-the-maximum {an oversized bound is clamped, not refused} \
    {*}$probe -body {
        jprobe set_file -path [file join [makeDirectory jlog-read] app.log]
        jlog_fill 2
        dict get [jprobe read -lines 999999999 -bytes 999999999999] truncated
    } -cleanup {
        removeDirectory jlog-read
        jprobe destroy
        unset -nocomplain ::jlog_seen
    } -result 0

# The module names the file to fall back to; a host cannot point it elsewhere.
test log-read-falls-back-to-backend-cache-dir-only {the module reads its own tacky.log, never one the host names} \
    -setup {
        set logdir [makeDirectory jlog-cache]
        set other [makeFile "secret elsewhere" jlog-other.log]
        jlog set_file -path ""
        set fd [open [file join $logdir tacky.log] w]
        puts $fd "\[old\] from before"
        close $fd
    } -body {
        tacky_log create logprobe -cache-dir $logdir
        set r [logprobe read -fallback $other]
        list [string equal [dict get $r path] [file join $logdir tacky.log]] [dict get $r text]
    } -cleanup {
        logprobe destroy
        removeFile jlog-other.log
        removeDirectory jlog-cache
    } -result {1 {[old] from before}}

tacky_test log-read-over-the-wire {a host reads back a line it wrote} \
    -setup {
        set logdir [makeDirectory jlog-wire]
        jlog set_file -path [file join $logdir wire.log]
    } -body {
        tacky log write -level error -text "seen from the host" -obj gui.logread
        set r [wait_call tacky log read -lines 1]
        list [string match "*gui.logread: seen from the host" [dict get $r text]] \
             [dict get $r path]
    } -cleanup {
        jlog set_file -path ""
        removeDirectory jlog-wire
    } -match glob -result {1 */jlog-wire/wire.log}

test log-read-json-shape {log read's reply goes over the wire typed} \
    -setup {package require tacky::core::wire} \
    -body {
        ::tacky::core::wire::jsonify convert log/read [dict create text "a\nb" truncated 1 path /x/tacky.log]
    } -result {{"text":"a\nb","truncated":true,"path":"/x/tacky.log"}}
