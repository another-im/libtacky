# jet-omemo/2: the file's key in the offer's security element, sealed to the
# device under OMEMO 2, and opened.

tacky::type tacky_jinglefile_jet {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes
    # Its sessions (sessions.tcl).
    option -sessions -readonly yes

    variable client
    variable facade
    variable sessions

    # How far, in seconds, a JET-OMEMO 2 envelope's <time/> may be from the
    # clock here either way (the proposal's section 5.2): a session-initiate
    # is answered as it arrives, so its secret was sealed just before.
    typevariable JET2_TIME_SKEW 300

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
        set sessions $options(-sessions)
    }

    destructor { cancel_instance_timers $selfns }

    # JET-OMEMO 2's key transport (docs/proposals/jet-omemo-2.md): the
    # session's key and IV, as <secret/> bound to the session, the content
    # and the cipher, in an OMEMO 2 envelope for the peer's devices.
    method Jet2Security {sid cname} {
        set s [$sessions get $sid]
        set secret [j secret -ns $::tacky_jinglefile::NS_JET_OMEMO2 -sid $sid -name $cname \
            -cipher [dict get $s cipher] \
            -body [binary encode base64 "[dict get $s key][dict get $s iv]"]]
        return [$client omemo encrypt_content [jid bare [dict get $s peer]] [list $secret]]
    }

    # A JET-OMEMO 2 <security/>'s secret opened (HandleSessionInitiate):
    # {ok key K iv V device D trust T fingerprint F} or {failed WHY}. The
    # envelope as the proposal's section 5.2 has it: <from/> the sender
    # (decrypt_content), <to/> present and us (a 1:1 message may leave it
    # out; a secret may not), its <time/> present and within JET2_TIME_SKEW
    # of the clock here, no <body/> in its <content/> (section 6, rule 6),
    # and exactly one <secret/> bound to this session, content and cipher.
    method OpenJet2 {sid cname cipher encNode from} {
        set kt [$client omemo decrypt_content $encNode [jid bare $from]]
        if {[dict get $kt status] ne "ok"} {
            return [list failed "[dict get $kt status] [dict getdef $kt reason {}]"]
        }
        set env [dict get $kt envelope]
        if {[dict get $env to] eq ""} {
            return [list failed "the envelope names no recipient"]
        }
        if {[dict get $env has_body]} {
            return [list failed "the envelope carries a body"]
        }
        set t [dict get $env time]
        if {$t eq "" || abs($t - [tacky::clock seconds]) > $JET2_TIME_SKEW} {
            return [list failed "the envelope's time is not within [expr {$JET2_TIME_SKEW / 60}] minutes of now"]
        }
        set secrets [lmap c [dict get $kt content] {
            if {[dict get $c tag] ne "secret" || [dict get $c ns] ne $::tacky_jinglefile::NS_JET_OMEMO2} continue
            set c
        }]
        if {[llength $secrets] != 1} {
            return [list failed "the envelope holds [llength $secrets] secrets"]
        }
        set secret [lindex $secrets 0]
        # Bound to this session, this content and this cipher: a secret cut
        # from another initiate, or a cipher attribute the server changed,
        # is refused.
        foreach {attr want} [list sid $sid name $cname cipher $cipher] {
            if {[xsearch $secret -get @$attr] ne $want} {
                return [list failed "the secret names another $attr"]
            }
        }
        set keyLen [CipherKeyLen $cipher]
        if {[catch {binary decode base64 -strict [string trim [dict get $secret body]]} bytes]
                || [string length $bytes] != $keyLen + $::tacky_jinglefile::JET_IV_LEN} {
            return [list failed "the secret is no [expr {8 * $keyLen}]-bit key and IV"]
        }
        return [list ok key [string range $bytes 0 $keyLen-1] iv [string range $bytes $keyLen end] \
            device [dict get $kt device] trust [dict get $kt trust] \
            fingerprint [dict getdef $kt fingerprint ""]]
    }
}
namespace eval ::tacky_jinglefile_jet { namespace path [list ::tacky_jinglefile {*}[namespace path]] }
