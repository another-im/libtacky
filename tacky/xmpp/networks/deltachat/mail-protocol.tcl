# tacky::xmpp::chatmail -- the chatmail messages of Delta Chat (chatmail
# spec 0.37, chatmail core's src/mimefactory.rs and src/mimeparser.rs), both
# ways, with no XMPP: what networks/deltachat/deltachat.tcl puts inside an encrypted mail
# (or into a cleartext one's <mime>) and what it reads out of one. The
# OpenPGP layer is the module's (tacky::openpgp); this package sees
# the plaintext MIME only.
#
#   chatmail::compose OPTS        -> {message BYTES body BYTES headers {{N v} ...}}
#       message: the whole inner message, every header protected (RFC 9788:
#                the top entity's Content-Type has protected-headers="v1"
#                hp="cipher", HP-Outer copies of what the gateway writes
#                outside) -- what gets encrypted;
#       body:    the content entity alone, for a cleartext mail's <mime>;
#       headers: the headers a cleartext mail needs outside (Chat-*,
#                In-Reply-To, References, Secure-Join*, Ephemeral-Timer),
#                for its <header>s.
#     OPTS (a dict; all optional but from and msgid):
#       from {name N addr A}   to {A ...} (the recipients)   msgid   date (unix)
#       subject   text   quote (the replied-to text, quoted on top)
#       in_reply_to MSGID   references {MSGID ...}
#       files {{name N mime M data BYTES} ...}   sticker 0|1
#       voice 0|1   duration MS   location {lat L lon L}
#       reaction {EMOJI ...} (to in_reply_to; {} retracts)   edit_of MSGID
#       delete_of {MSGID ...}   mdn_for {MSGID ...} (an RFC 8098 receipt for
#       them, the others as Additional-Message-IDs)
#       request_mdn 0|1   ephemeral SECONDS
#       group {id G name N ?name_stamp UNIX? ?past {A ...}? ?stamps {UNIX ...}? ?fprs {FPR ...}?}:
#       name_stamp when the name was given (Chat-Group-Name-Timestamp), past the past members (Chat-Group-Past-Members), stamps when each of
#       `to` was added and then each of past removed
#       (Chat-Group-Member-Timestamps), fprs their keys in the same order, of
#       `to` alone or of both (Chat-Group-Member-Fpr); in an encrypted mail only
#       member_added A   member_removed A   member_added_fpr F
#       member_removed_fpr F (their keys)
#       name_changed OLDNAME   group_avatar FILENAME|0
#       user_avatar BYTES|0   securejoin {Secure-Join V Secure-Join-Auth V ...}
#       autocrypt VALUE (the inner Autocrypt header)   gossip {VALUE ...}
#       extra {{Name value} ...} (more protected headers, written as given:
#       a call's Chat-Content and Chat-Webrtc-*)
#       protect 0|1 (default 1)   chat_version 0|1 (default 1: Chat-Version)
#   chatmail::read BYTES ?OUTER?  -> what a message says (the dict below); OUTER
#       the outer headers the gateway relayed ({name value ...} lower-cased),
#       read under the inner ones (RFC 9788: a protected header wins)
#   chatmail::decrypt CT SECRET ?-sender A? ?-peer STATE? ?-self KEY? ?-own 0|1? ?-max BYTES?
#       -> {read R signer FPR signer_key KEY authorized 0|1 skipped {KEY ...}
#           step_signer FPR step_key KEY}:
#       an encrypted mail (CT, binary OpenPGP) opened with SECRET and read
#       (R is chatmail::read's dict of the inner message alone). The keys a
#       signature may be by: -self (our own public key, for our own mail)
#       or else -peer's verified and Autocrypt keys (an autocrypt peer
#       state; never a gossiped key). SIGNER is a verified signature's
#       fingerprint among those ("" for none) and AUTHORIZED 1 then: only
#       such a mail may change a group or gossip keys. A sender with no
#       verified key whose mail is signed by the key in its own inner
#       Autocrypt header gets that signer (a key change), not authorized.
#       -max: a plaintext over it does not open (DECRYPT).
#       Unless -own 1, an inner From other than -sender leaves it unsigned.
#       STEP_SIGNER and STEP_KEY are the signature's for a SecureJoin step
#       alone: SIGNER, or for a step of a sender whose verified key did not
#       sign it the key in the mail's inner Autocrypt header, that a contact
#       who has a new key can be verified again (the code's fingerprint and
#       AUTH decide). They sign no row and authorize nothing.
#       SKIPPED the verify keys the binding could not use (not keys). Errors
#       {CHATMAIL DECRYPT}, chatmail::read's {CHATMAIL MIME ...}
#   chatmail::date RFC5322        -> unix seconds, or "" when it does not parse
#   chatmail::rfcdate UNIX        -> an RFC 5322 date, UTC
#   chatmail::unflow TEXT DELSP   -> format=flowed text joined (RFC 3676)
#   chatmail::footer TEXT         -> {text footer}, cut at the "-- " line
#   chatmail::vcard TEXT          -> {email E fn F key BYTES} of a contact card
#   chatmail::kml TEXT            -> {lat L lon L} of a message.kml, or ""
#
# chatmail::read's dict: msgid from {name N addr A} to {A ...} cc {A ...} date subject
# text quote in_reply_to references files {{name mime data part} ...}
# sticker voice duration reaction (a list of emoji, or "" for none)
# is_reaction edit_of delete_of mdn_for report (1 for an RFC 8098 report: with
# no mdn_for it is about no mail, core's keyupdate) request_mdn ephemeral group {id name
# name_stamp member_added member_removed member_removed_fpr name_changed avatar past {ADDR ...} stamps {ADDR UNIX GONE ...}
# fprs {ADDR FPR ...} past_fprs {ADDR FPR ...}} user_avatar securejoin
# (securejoin::step's dict) autocrypt (the inner header's value) gossip
# {VALUE ...} location vcards {{email fn key} ...} forwarded protected
# headers (the merged header dict, lower-cased names) cut (0, or the bytes of
# a text of which TEXT is the beginning alone, MAX_TEXT).

package require tacky::crypto
package require tacky::core::clock
namespace eval ::tacky::xmpp::chatmail {
    variable dir [file dirname [info script]]
    # The headers a cleartext mail carries outside (mail-0.md "Device →
    # gateway"): the gateway's whitelist.
    variable OUTSIDE {chat-* in-reply-to references secure-join* autocrypt-gossip ephemeral-timer}
    variable EDIT_MARK "✏️"
    # The text of a mail kept as a message's (characters; the rest is cut).
    variable MAX_TEXT [expr {128 * 1024}]
    # A contact card or a place read; larger ones stay files.
    variable MAX_CARD [expr {256 * 1024}]
    # A mail's plaintext is at most EXPAND times its ciphertext, or
    # EXPAND_FREE: OpenPGP compresses, and a few kilobytes of it open to
    # any size.
    variable EXPAND 32
    variable EXPAND_FREE [expr {1024 * 1024}]
}
source [file join $::tacky::xmpp::chatmail::dir mime.tcl]
source [file join $::tacky::xmpp::chatmail::dir autocrypt.tcl]
source [file join $::tacky::xmpp::chatmail::dir securejoin.tcl]
source [file join $::tacky::xmpp::chatmail::dir groups.tcl]
package provide tacky::xmpp::chatmail 0.1


proc ::tacky::xmpp::chatmail::rfcdate {unix} {
    clock format $unix -format "%a, %d %b %Y %H:%M:%S +0000" -timezone :UTC -locale C
}

proc ::tacky::xmpp::chatmail::date {value} {
    set v [string trim [regsub {\(.*\)} $value ""]]
    if {![regexp {(\d{1,2})\s+([A-Za-z]{3})[a-z]*\s+(\d{2,4})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([+-]\d{4}|[A-Za-z]+)?} \
            $v -> d mon y hh mm ss zone]} {
        return ""
    }
    set months {jan 1 feb 2 mar 3 apr 4 may 5 jun 6 jul 7 aug 8 sep 9 oct 10 nov 11 dec 12}
    set m [dict getdef $months [string tolower $mon] ""]
    if {$m eq ""} { return "" }
    if {[string length $y] == 2} { set y [expr {$y < 50 ? 2000 + $y : 1900 + $y}] }
    if {$ss eq ""} { set ss 0 }
    set off 0
    if {[regexp {^([+-])(\d{2})(\d{2})$} $zone -> sg zh zm]} {
        set off [expr {(1 - 2 * ($sg eq "-")) * ([scan $zh %d] * 3600 + [scan $zm %d] * 60)}]
    }
    if {[catch {clock scan [format "%04d-%02d-%02d %02d:%02d:%02d" $y $m [scan $d %d] [scan $hh %d] [scan $mm %d] [scan $ss %d]] \
            -format "%Y-%m-%d %H:%M:%S" -timezone :UTC} t]} {
        return ""
    }
    expr {$t - $off}
}

proc ::tacky::xmpp::chatmail::unflow {text delsp} {
    set out ""
    set lines [split [string map {"\r\n" "\n"} $text] "\n"]
    set n [llength $lines]
    for {set i 0} {$i < $n} {incr i} {
        set l [lindex $lines $i]
        if {[string index $l 0] eq " "} { set l [string range $l 1 end] }
        if {$l ne "-- " && [string index $l end] eq " " && $i < $n - 1} {
            if {$delsp} { set l [string range $l 0 end-1] }
            append out $l
        } else {
            append out $l "\n"
        }
    }
    string range $out 0 end-1
}

proc ::tacky::xmpp::chatmail::footer {text} {
    set t [string map {"\r\n" "\n"} $text]
    if {[string range $t 0 3] eq "-- \n" || $t eq "-- "} { return [list "" [string range $t 4 end]] }
    set i [string first "\n-- \n" $t]
    if {$i < 0} {
        if {[string range $t end-3 end] eq "\n-- "} { return [list [string range $t 0 end-4] ""] }
        return [list $t ""]
    }
    list [string range $t 0 [expr {$i - 1}]] [string range $t [expr {$i + 5}] end]
}

# A line of the text itself that begins with "-- " is no footer's: core puts
# a zero width space after its first dash and takes it out again (simplify.rs
# escape_message_footer_marks).
proc ::tacky::xmpp::chatmail::EscapeFooter {text} {
    string range [string map [list "\n-- " "\n-\u200b- "] "\n$text"] 1 end
}
proc ::tacky::xmpp::chatmail::UnescapeFooter {text} {
    string range [string map [list "\n-\u200b-" "\n--"] "\n$text"] 1 end
}

# A leading block of "> " lines and the blank after it: {quote rest}.
proc ::tacky::xmpp::chatmail::CutQuote {text} {
    set lines [split $text "\n"]
    set q {}
    set i 0
    # An attribution line ("On ..., x wrote:") right before the quote.
    if {[llength $lines] > 1 && [regexp {:\s*$} [lindex $lines 0]]
            && [string match ">*" [lindex $lines 1]]} {
        set i 1
    }
    set start $i
    while {$i < [llength $lines] && [string match ">*" [lindex $lines $i]]} {
        lappend q [regsub {^> ?} [lindex $lines $i] ""]
        incr i
    }
    if {![llength $q]} { return [list "" $text] }
    while {$i < [llength $lines] && [string trim [lindex $lines $i]] eq ""} { incr i }
    list [join $q "\n"] [join [lrange $lines $i end] "\n"]
}

proc ::tacky::xmpp::chatmail::Quoted {text} {
    join [lmap l [split $text "\n"] { expr {$l eq "" ? ">" : "> $l"} }] "\n"
}

proc ::tacky::xmpp::chatmail::IsOutside {name} {
    variable OUTSIDE
    set n [string tolower $name]
    foreach p $OUTSIDE { if {[string match $p $n]} { return 1 } }
    return 0
}

proc ::tacky::xmpp::chatmail::compose {opts} {
    variable EDIT_MARK
    set o [dict merge {from {} to {} msgid "" date "" subject "" text "" quote ""
        in_reply_to "" references {} files {} sticker 0 voice 0 duration ""
        location {} reaction -none- edit_of "" delete_of {} mdn_for "" request_mdn 0
        ephemeral "" group {} member_added "" member_removed "" member_added_fpr "" member_removed_fpr "" name_changed ""
        group_avatar "" user_avatar "" securejoin {} autocrypt "" gossip {} extra {} protect 1 chat_version 1} $opts]
    set M ::tacky::xmpp::chatmail::mime
    set from [dict get $o from]
    set fromAddr [string tolower [dict get $from addr]]
    set date [dict get $o date]
    if {$date eq ""} { set date [tacky::clock seconds] }
    set group [dict get $o group]
    set gid [dict getdef $group id ""]
    set gname [dict getdef $group name ""]
    set subject [dict get $o subject]
    if {$subject eq ""} {
        set subject $gname
        if {$gid eq ""} {
            set who [dict getdef $from name ""]
            set subject "Message from [if {$who ne ""} {string cat $who} else {string cat $fromAddr}]"
        }
    }

    # Headers, in mimefactory.rs's order where it matters.
    set h {}
    set to [dict get $o to]
    if {[dict get $o chat_version]} { lappend h [list Chat-Version 1.0] }
    if {$gid ne ""} {
        lappend h [list Chat-Group-ID $gid] [list Chat-Group-Name [$M encodeWord $gname]]
        if {[dict getdef $group name_stamp ""] ne ""} { lappend h [list Chat-Group-Name-Timestamp [dict get $group name_stamp]] }
        foreach {k name} {member_added Chat-Group-Member-Added member_added_fpr Chat-Group-Member-Added-Fpr
                member_removed Chat-Group-Member-Removed member_removed_fpr Chat-Group-Member-Removed-Fpr} {
            if {[dict get $o $k] ne ""} { lappend h [list $name [dict get $o $k]] }
        }
        if {[dict get $o name_changed] ne ""} { lappend h [list Chat-Group-Name-Changed [$M encodeWord [dict get $o name_changed]]] }
        if {[dict get $o group_avatar] ne ""} { lappend h [list Chat-Group-Avatar [dict get $o group_avatar]] }
        # The list as core states it (mimefactory.rs render_headers).
        if {[dict get $o protect]} {
            foreach {k name sep} {past Chat-Group-Past-Members ", " stamps Chat-Group-Member-Timestamps " "
                    fprs Chat-Group-Member-Fpr " "} {
                if {[llength [dict getdef $group $k {}]]} { lappend h [list $name [join [dict get $group $k] $sep]] }
            }
        }
    }
    if {[dict get $o in_reply_to] ne ""} { lappend h [list In-Reply-To "<[dict get $o in_reply_to]>"] }
    set refs [dict get $o references]
    if {![llength $refs] && [dict get $o in_reply_to] ne ""} { set refs [list [dict get $o in_reply_to]] }
    if {[llength $refs]} { lappend h [list References [join [lmap r $refs { string cat < $r > }] " "]] }
    if {[dict get $o edit_of] ne ""} { lappend h [list Chat-Edit "<[dict get $o edit_of]>"] }
    if {[llength [dict get $o delete_of]]} {
        lappend h [list Chat-Delete [join [lmap r [dict get $o delete_of] { string cat < $r > }] " "]]
    }
    if {[dict get $o request_mdn]} { lappend h [list Chat-Disposition-Notification-To $fromAddr] }
    if {[dict get $o ephemeral] ne "" && [dict get $o ephemeral] > 0} {
        lappend h [list Ephemeral-Timer [dict get $o ephemeral]]
    }
    if {[dict get $o sticker]} { lappend h [list Chat-Content sticker] }
    if {[dict get $o voice]} { lappend h [list Chat-Voice-Message 1] }
    if {[dict get $o duration] ne ""} { lappend h [list Chat-Duration [dict get $o duration]] }
    foreach {k v} [dict get $o securejoin] { lappend h [list $k $v] }
    foreach x [dict get $o extra] { lappend h [list [lindex $x 0] [lindex $x 1]] }
    set ua [dict get $o user_avatar]
    if {$ua eq "0"} {
        lappend h [list Chat-User-Avatar 0]
    } elseif {$ua ne ""} {
        # Spaces every 76 characters for the fold (base64 readers skip them):
        # no header line over RFC 5322's 998.
        lappend h [list Chat-User-Avatar "base64:[join [regexp -all -inline {.{1,76}} [binary encode base64 $ua]] { }]"]
    }
    foreach g [dict get $o gossip] { lappend h [list Autocrypt-Gossip $g] }

    # The content.
    set reaction [dict get $o reaction]
    if {[dict get $o mdn_for] ne ""} {
        set text [$M entity -type text/plain -body "This is a receipt notification."]
        set more [lmap id [lrange [dict get $o mdn_for] 1 end] { string cat < $id > }]
        set report [$M entity -type message/disposition-notification -raw 1 \
            -body "Original-Message-ID: <[lindex [dict get $o mdn_for] 0]>\r\n[expr {[llength $more]
                ? "Additional-Message-IDs: [join $more "\r\n "]\r\n" : ""}]Disposition: manual-action/MDN-sent-automatically; displayed\r\n"]
        set body [MultipartBody "multipart/report" {report-type disposition-notification} [list $text $report]]
    } elseif {$reaction ne "-none-"} {
        set body [ContentEntity text/plain {} [join $reaction " "] reaction]
    } else {
        set text [dict get $o text]
        if {[dict get $o edit_of] ne ""} { set text "$EDIT_MARK$text" }
        set text [EscapeFooter $text]
        if {[dict get $o quote] ne ""} { set text "[Quoted [dict get $o quote]]\n\n$text" }
        if {[llength [dict get $o delete_of]] && $text eq ""} { set text "Message deleted" }
        # As typed, and no format=flowed said of it (core's mimefactory.rs):
        # a reader of that joins lines and takes spaces off.
        set textPart [ContentEntity text/plain {} $text ""]
        set parts {}
        foreach f [dict get $o files] {
            set mt [dict getdef $f mime application/octet-stream]
            if {![regexp {^[a-z0-9.+-]+/[a-z0-9.+-]+$} $mt]} { set mt application/octet-stream }
            lappend parts [$M entity -type $mt -disposition attachment -filename [dict get $f name] \
                -bytes 1 -body [dict get $f data]]
        }
        if {[llength [dict get $o location]]} {
            lappend parts [$M entity -type application/vnd.google-earth.kml+xml \
                -disposition attachment -filename message.kml \
                -body [Kml [dict get $o location] $date]]
        }
        if {[llength $parts]} {
            set body [MultipartBody multipart/mixed {} [list $textPart {*}$parts]]
        } else {
            set body $textPart
        }
    }

    # The cleartext form: the content entity, and the headers that go
    # outside as <header>s.
    set outside [lmap x $h { if {![IsOutside [lindex $x 0]]} continue; set x }]

    # The protected form: every header inside the top entity.
    set top {}
    lappend top [list Date [rfcdate $date]] [list From [$M mailbox [dict getdef $from name ""] $fromAddr]]
    if {[llength $to]} {
        lappend top [list To [join [lmap t $to { string tolower $t }] ", "]]
    } else {
        lappend top [list To "\"hidden-recipients\": ;"]
    }
    lappend top [list Message-ID "<[dict get $o msgid]>"] [list Subject [$M encodeWord $subject]]
    if {[dict get $o autocrypt] ne ""} { lappend top [list Autocrypt [dict get $o autocrypt]] }
    lappend top {*}$h
    if {[dict get $o protect]} {
        lappend top [list HP-Outer "Message-ID: <[dict get $o msgid]>"] \
            [list HP-Outer "Subject: \[...\]"] [list HP-Outer "To: \"hidden-recipients\": ;"]
    }
    set message [Protect $body $top [dict get $o protect]]
    dict create message $message body $body headers $outside
}

# A text entity's bytes (Content-Disposition D when not "").
proc ::tacky::xmpp::chatmail::ContentEntity {type params text disp} {
    set args [list -type $type -params $params -body $text]
    if {$disp ne ""} { lappend args -disposition $disp }
    ::tacky::xmpp::chatmail::mime::entity {*}$args
}

proc ::tacky::xmpp::chatmail::MultipartBody {type params parts} {
    ::tacky::xmpp::chatmail::mime::entity -type $type -params $params -parts $parts
}

# BODY (an entity's bytes) with HEADERS put on its own header block and,
# protected, protected-headers="v1" hp="cipher" on its Content-Type.
proc ::tacky::xmpp::chatmail::Protect {body headers protect} {
    set M ::tacky::xmpp::chatmail::mime
    lassign [::tacky::xmpp::chatmail::mime::SplitHead $body] head rest
    set lines {}
    foreach x $headers { lappend lines [$M fold [lindex $x 0] [lindex $x 1]] }
    lappend lines "MIME-Version: 1.0"
    # The entity's own header lines, folded as written; Content-Type gains
    # the RFC 9788 parameters.
    set own [split [string map {"\r\n" "\n"} [string trimright $head "\r\n"]] "\n"]
    # A folded Content-Type continues on the next lines: the parameters go
    # at the end of its last one.
    set out {}
    set inCt 0
    set ctEnd -1
    foreach l $own {
        if {[string index $l 0] in {" " "\t"}} {
            if {$inCt} { set ctEnd [llength $out] }
        } else {
            set inCt [string match -nocase content-type:* $l]
            if {$inCt} { set ctEnd [llength $out] }
        }
        lappend out $l
    }
    if {$protect && $ctEnd >= 0} {
        lset out $ctEnd "[string trimright [lindex $out $ctEnd] {; }]; protected-headers=\"v1\"; hp=\"cipher\""
    }
    return "[join [concat $lines $out] "\r\n"]\r\n\r\n$rest"
}

proc ::tacky::xmpp::chatmail::Kml {loc date} {
    set when [clock format $date -format "%Y-%m-%dT%H:%M:%SZ" -timezone :UTC]
    set lat [dict get $loc lat]
    set lon [dict get $loc lon]
    if {![string is double -strict $lat] || ![string is double -strict $lon]} {
        return -code error -errorcode {CHATMAIL BAD_LOCATION} "a location needs numbers"
    }
    string cat {<?xml version="1.0" encoding="UTF-8"?>} "\n" \
        {<kml xmlns="http://www.opengis.net/kml/2.2"><Document><Placemark>} \
        "<Timestamp><when>$when</when></Timestamp>" \
        "<Point><coordinates>[format %.6f $lon],[format %.6f $lat]</coordinates></Point>" \
        {</Placemark></Document></kml>}
}

proc ::tacky::xmpp::chatmail::kml {text} {
    if {![regexp {<coordinates[^>]*>\s*([-+0-9.eE]+)\s*,\s*([-+0-9.eE]+)} $text -> lon lat]} { return "" }
    if {![string is double -strict $lat] || ![string is double -strict $lon]
            || abs($lat) > 90 || abs($lon) > 180} { return "" }
    dict create lat $lat lon $lon
}

proc ::tacky::xmpp::chatmail::vcard {text} {
    set out [dict create email "" fn "" key ""]
    set lines {}
    # Unfold (RFC 6350 3.2).
    set cur ""
    foreach l [split [string map {"\r\n" "\n"} $text] "\n"] {
        if {[string index $l 0] in {" " "\t"}} {
            append cur [string range $l 1 end]
        } else {
            lappend lines $cur
            set cur $l
        }
    }
    lappend lines $cur
    foreach l $lines {
        set c [string first : $l]
        if {$c <= 0} continue
        set name [string toupper [lindex [split [string range $l 0 [expr {$c - 1}]] ";"] 0]]
        set v [string range $l [expr {$c + 1}] end]
        switch -- $name {
            EMAIL { if {[dict get $out email] eq ""} { dict set out email [string tolower [string trim $v]] } }
            FN { dict set out fn [string map {\\, , \\; ; \\n "\n" \\\\ \\} $v] }
            KEY {
                regsub {^data:[^,]*,} $v "" v
                if {![catch {binary decode base64 -strict [regsub -all {\s} $v ""]} b]} {
                    dict set out key $b
                }
            }
        }
    }
    return $out
}

# The last part of a file name a mail states, "" for one that has none.
proc ::tacky::xmpp::chatmail::FileName {name} {
    set name [file tail [string map {\\ /} $name]]
    if {$name in {"" . ..}} { return "" }
    return $name
}

# {name N size S} of the file a mail says is to come (core's PostMsgMetadata,
# JSON), "" each where it does not say. The sender's word, for showing alone:
# its other fields are not read.
proc ::tacky::xmpp::chatmail::PostFile {json} {
    set out [dict create name "" size ""]
    if {$json eq "" || [string length $json] > 4096} { return $out }
    catch { set json [encoding convertfrom -profile strict utf-8 $json] }
    if {[catch {::tacky::core::json::parse -null "" [mime::words $json]} m] || [catch {dict size $m}]} { return $out }
    set name [regsub -all {[\x00-\x1F\x7F]} [dict getdef $m filename ""] ""]
    if {![catch {FileName $name} name]} { dict set out name [string range $name 0 254] }
    set size [dict getdef $m size ""]
    if {[regexp {^[0-9]{1,18}$} $size]} { dict set out size [scan $size %lld] }
    return $out
}

# The lower-cased header dict of an entity: the first value of each name,
# Autocrypt-Gossip and HP-Outer kept as lists apart.
proc ::tacky::xmpp::chatmail::HeaderDict {e} {
    set out {}
    set ac 0
    foreach x [dict get $e headers] {
        set n [string tolower [lindex $x 0]]
        if {$n eq "autocrypt"} { incr ac }
        if {$n in {autocrypt-gossip hp-outer}} continue
        if {![dict exists $out $n]} { dict set out $n [lindex $x 1] }
    }
    # Autocrypt Level 1 2.1: more than one Autocrypt header, none counts.
    if {$ac > 1} { dict unset out autocrypt }
    return $out
}

proc ::tacky::xmpp::chatmail::read {bytes {outer {}}} {
    variable EDIT_MARK
    variable MAX_TEXT
    variable MAX_CARD
    set M ::tacky::xmpp::chatmail::mime
    set top [$M parse $bytes]
    set protected [expr {[dict getdef [dict get $top params] protected-headers ""] ne ""}]
    # Inner headers over the outer ones (RFC 9788 4.3: the protected value
    # wins, an outer one never fills a protected message's From, To or
    # Subject).
    # RFC 9788: a protected message's headers are its inner ones alone;
    # OUTER (the gateway's) fills in nothing there.
    set h [dict create {*}[concat {*}[lmap {k v} $outer { list [string tolower $k] $v }]]]
    if {$protected} { set h {} }
    set h [dict merge $h [HeaderDict $top]]
    set gossip [$M headers $top Autocrypt-Gossip]

    set from [$M address [dict getdef $h from ""]]
    set fromAddr [lindex $from 1]
    set out [dict create msgid [$M msgid [dict getdef $h message-id ""]] \
        from [dict create name [lindex $from 0] addr $fromAddr] \
        to [lmap a [$M addresses [dict getdef $h to ""]] { lindex $a 1 }] \
        cc [lmap a [$M addresses [dict getdef $h cc ""]] { lindex $a 1 }] \
        date [date [dict getdef $h date ""]] \
        subject [$M words [dict getdef $h subject ""]] \
        text "" quote "" \
        in_reply_to [lindex [$M msgids [dict getdef $h in-reply-to ""]] 0] \
        references [$M msgids [dict getdef $h references ""]] \
        files {} sticker 0 voice 0 duration "" reaction "" is_reaction 0 \
        edit_of [$M msgid [dict getdef $h chat-edit ""]] \
        delete_of [$M msgids [dict getdef $h chat-delete ""]] \
        mdn_for {} report 0 request_mdn [expr {[string trim [dict getdef $h chat-disposition-notification-to ""]] ne ""}] \
        ephemeral "" group {} user_avatar "" \
        securejoin [::tacky::xmpp::chatmail::securejoin::step $h] \
        autocrypt [dict getdef $h autocrypt ""] gossip $gossip location "" vcards {} \
        forwarded 0 cut 0 is_post 0 post_id "" post_file [dict create name "" size ""] protected $protected headers $h]
    # A file over some 140 kB is two mails of core's (mimefactory.rs,
    # PreMessageMode): the first has the text, names the second and says what
    # comes; the second is the message, its text left out. Read from inside
    # the encryption alone.
    if {$protected} {
        dict set out is_post [expr {[string trim [dict getdef $h chat-is-post-message ""]] eq "1"}]
        dict set out post_id [$M msgid [dict getdef $h chat-post-message-id ""]]
        if {[dict get $out post_id] ne ""} {
            dict set out post_file [PostFile [dict getdef $h chat-post-message-metadata ""]]
        }
    }
    if {[llength [dict get $out delete_of]] == 0 && [dict exists $h chat-delete]} {
        set d [string trim [dict get $h chat-delete]]
        if {$d ne ""} { dict set out delete_of [list $d] }
    }
    set eph [string trim [dict getdef $h ephemeral-timer ""]]
    if {[string is entier -strict $eph] && $eph >= 0 && $eph < 2**31} { dict set out ephemeral $eph }
    if {[string tolower [string trim [dict getdef $h chat-content ""]]] eq "sticker"} { dict set out sticker 1 }
    if {[string trim [dict getdef $h chat-voice-message ""]] eq "1"} { dict set out voice 1 }
    set dur [string trim [dict getdef $h chat-duration ""]]
    # Milliseconds, between core's own bounds (mimeparser.rs: under a day).
    if {[string is entier -strict $dur] && $dur > 0 && $dur < 86400000} { dict set out duration $dur }

    # The group.
    set gid [::tacky::xmpp::chatmail::groups::find $h [dict get $out msgid] \
        [list [dict get $out in_reply_to]] [dict get $out references]]
    if {$gid ne ""} {
        set gav [string trim [dict getdef $h chat-group-avatar ""]]
        set stamp [string trim [dict getdef $h chat-group-name-timestamp ""]]
        dict set out group [dict create id $gid \
            name [$M words [dict getdef $h chat-group-name ""]] \
            member_added [string tolower [$M msgid [dict getdef $h chat-group-member-added ""]]] \
            member_removed [string tolower [$M msgid [dict getdef $h chat-group-member-removed ""]]] \
            member_removed_fpr [string toupper [string trim [dict getdef $h chat-group-member-removed-fpr ""]]] \
            name_stamp [if {[regexp {^[0-9]{1,12}$} $stamp]} {scan $stamp %lld}] \
            name_changed [expr {[dict exists $h chat-group-name-changed]}] \
            avatar $gav past {} stamps {} fprs {} past_fprs {}]
        # Today's core says of every member when they were added, of the past
        # ones when they were removed, and which key is whose; the lists go
        # with To and Chat-Group-Past-Members, or say nothing. The keys may
        # be To's alone (core's receive_imf.rs asks for no more).
        set to [dict get $out to]
        set past [lmap a [$M addresses [dict getdef $h chat-group-past-members ""]] { lindex $a 1 }]
        dict set out group past $past
        set who [list {*}$to {*}$past]
        set stamps [split [regsub -all {\s+} [string trim [dict getdef $h chat-group-member-timestamps ""]] " "] " "]
        if {[llength $who] && [llength $stamps] == [llength $who]
                && ![llength [lsearch -all -inline -not -regexp $stamps {^[0-9]{1,12}$}]]} {
            set n 0
            foreach a $who s $stamps {
                dict set out group stamps [list {*}[dict get $out group stamps] $a [scan $s %lld] [expr {$n >= [llength $to]}]]
                incr n
            }
        }
        set fprs [split [regsub -all {\s+} [string trim [dict getdef $h chat-group-member-fpr ""]] " "] " "]
        if {[llength $to] && [llength $fprs] >= [llength $to]
                && ![llength [lsearch -all -inline -not -regexp $fprs {^[0-9A-Fa-f]{40}([0-9A-Fa-f]{24})?$}]]} {
            foreach a $to f [lrange $fprs 0 [llength $to]-1] {
                dict set out group fprs [list {*}[dict get $out group fprs] $a [string toupper $f]]
            }
            foreach a $past f [lrange $fprs [llength $to] [llength $who]-1] {
                if {$f ne "" && $a ne ""} { dict set out group past_fprs [list {*}[dict get $out group past_fprs] $a [string toupper $f]] }
            }
        }
    }

    # The parts: an MDN, a reaction, the text and the files.
    if {[dict get $top type] eq "multipart/report"
            && [dict getdef [dict get $top params] report-type ""] eq "disposition-notification"} {
        dict set out report 1
        foreach p [$M leaves $top] {
            if {[dict get $p type] eq "message/disposition-notification"} {
                set f [$M Headers [dict get $p body]]
                set ids [$M msgids [lindex [$M Find $f Original-Message-ID] 0]]
                lappend ids {*}[$M msgids [lindex [$M Find $f Additional-Message-IDs] 0]]
                dict set out mdn_for $ids
            }
        }
        return $out
    }
    set textDone 0
    set idx 0
    foreach p [$M leaves $top] {
        incr idx
        set type [dict get $p type]
        set disp [dict get $p disposition]
        # A header inside a part (older Delta Chat put Chat-User-Avatar there).
        set pua [$M header $p Chat-User-Avatar]
        if {$pua ne "" && [dict get $out user_avatar] eq ""} { dict set out user_avatar [Avatar $pua] }
        if {$disp eq "reaction"} {
            dict set out is_reaction 1
            dict set out reaction [lmap e [split [string trim [string range [$M text $p] 0 4095]]] { if {$e eq ""} continue; set e }]
            continue
        }
        set fname [dict getdef [dict get $p dparams] filename [dict getdef [dict get $p params] name ""]]
        if {$type eq "text/plain" && $disp ne "attachment" && !$textDone} {
            # Cut before it is decoded and unfolded, with no character halved:
            # at a line's end, or before the last one of UTF-8 where that
            # would leave too little.
            set size [string length [dict get $p body]]
            if {$size > 4 * $MAX_TEXT} {
                set b [string range [dict get $p body] 0 [expr {4 * $MAX_TEXT - 1}]]
                set nl [string last "\n" $b]
                if {$nl >= 3 * $MAX_TEXT} {
                    set b [string range $b 0 $nl]
                } else {
                    regsub {[\xC0-\xFF][\x80-\xBF]{0,3}$} $b "" b
                }
                dict set p body $b
            }
            set t [$M text $p]
            if {[string tolower [dict getdef [dict get $p params] format ""]] eq "flowed"} {
                set t [unflow $t [expr {[string tolower [dict getdef [dict get $p params] delsp no]] eq "yes"}]]
            }
            lassign [footer $t] t sign
            set t [string trimright $t "\n"]
            # Whole when what was cut is after the signature's mark.
            if {[string length $t] > $MAX_TEXT || ($size > 4 * $MAX_TEXT && $sign eq "")} { dict set out cut $size }
            if {[string length $t] > $MAX_TEXT} { set t [string range $t 0 [expr {$MAX_TEXT - 1}]] }
            if {[string match "---------- Forwarded message ----------\n*" $t]} {
                dict set out forwarded 1
                set t [join [lrange [split $t "\n"] 2 end] "\n"]
                set t [string trimleft $t "\n"]
            }
            if {[dict get $out in_reply_to] ne "" || [dict get $out edit_of] ne ""} {
                lassign [CutQuote $t] q t
                dict set out quote $q
            }
            if {[dict get $out edit_of] ne ""} {
                set t [string trimleft $t]
                if {[string first $EDIT_MARK $t] == 0} {
                    set t [string range $t [string length $EDIT_MARK] end]
                } elseif {[string index $t 0] eq "✏"} {
                    set t [string range $t 1 end]
                }
            }
            dict set out text [UnescapeFooter [string trim $t "\n"]]
            set textDone 1
            continue
        }
        if {$type eq "text/html" && $disp ne "attachment"} continue
        if {$type in {application/pgp-keys application/pgp-signature}} continue
        if {$fname eq ""} {
            if {[string match text/* $type] && !$textDone} continue
            set fname "file$idx"
        }
        set fname [FileName [$M words $fname]]
        if {$fname eq ""} { set fname "file$idx" }
        set data [dict get $p body]
        set lname [string tolower $fname]
        if {$lname in {message.kml location.kml} && [string length $data] <= $MAX_CARD} {
            set loc [kml [encoding convertfrom utf-8 $data]]
            if {$loc ne "" && $lname eq "message.kml"} { dict set out location $loc }
            continue
        }
        if {($type in {text/vcard text/x-vcard} || [string match *.vcf $lname])
                && [string length $data] <= $MAX_CARD && [llength [dict get $out vcards]] < 16} {
            dict lappend out vcards [vcard [$M Convert $data utf-8]]
        }
        dict lappend out files [dict create name $fname mime $type data $data part $idx]
    }
    set ua [string trim [dict getdef $h chat-user-avatar ""]]
    if {$ua ne ""} { dict set out user_avatar [Avatar $ua] }
    return $out
}

# One encrypted mail opened and read, with the rules of who signed it.
proc ::tacky::xmpp::chatmail::decrypt {ct secret args} {
    set o [dict merge {-sender "" -peer {} -self "" -own 0 -max ""} $args]
    foreach k [dict keys $o] {
        if {$k ni {-sender -peer -self -own -max}} {
            return -code error -errorcode {CHATMAIL USAGE} "chatmail decrypt: unknown option $k"
        }
    }
    # The one command here that needs the binding.
    package require tacky::openpgp
    set sender [string tolower [dict get $o -sender]]
    set own [string is true -strict [dict get $o -own]]
    # The keys a signature may be by: ours for our own mail, else the
    # sender's verified and Autocrypt keys -- never a gossiped one.
    set verify {}
    set verified ""
    if {[dict get $o -self] ne ""} {
        lappend verify [dict get $o -self]
    } else {
        set st [autocrypt::state]
        set st [dict merge $st [dict get $o -peer]]
        set verified [dict get $st verified_key]
        foreach k {verified_key public_key} {
            if {[dict get $st $k] ne ""} { lappend verify [dict get $st $k] }
        }
    }
    variable EXPAND
    variable EXPAND_FREE
    set max [expr {min($::tacky::xmpp::chatmail::mime::MAX_BYTES,
        max($EXPAND_FREE, $EXPAND * [string length $ct]))}]
    if {[dict get $o -max] ne ""} { set max [expr {min($max, [dict get $o -max])}] }
    if {[catch {::tacky::openpgp decrypt $ct -key $secret -max $max -verify $verify} d]} {
        return -code error -errorcode {CHATMAIL DECRYPT} "the message could not be decrypted"
    }
    set skipped [lmap i [dict getdef $d skipped {}] { lindex $verify $i }]
    # An encrypted mail's headers are the inner ones alone; nothing the
    # gateway wrote outside fills one in.
    set r [read [dict get $d plain] {}]
    # The signer counts only with a signature that verified (signed_by
    # alone is an unverified claim); SIGNERKEY the key that verified it.
    set signer ""
    set signerKey ""
    if {[dict get $d valid]} {
        set signer [string toupper [dict get $d signed_by]]
        foreach k $verify {
            if {![catch {::tacky::openpgp fingerprint $k} f] && [string toupper $f] eq $signer} {
                set signerKey $k
            }
        }
        if {$signerKey eq ""} { set signer "" }
    }
    # AUTHORIZED: the signer is a key known before this mail (the verified
    # one, or the Autocrypt key held): only such a mail may change a group
    # or gossip keys.
    set authorized [expr {$signer ne ""}]
    # A first contact's (or an unverified contact's changed) key: the
    # mail's own inner, signed Autocrypt header for the sender, checked by
    # opening the mail again against that key alone -- never for a sender
    # with a verified key (only that key speaks for them), and only for a
    # key not tried already. Such a signer is a plain Autocrypt key change:
    # it signs the mail, it authorizes nothing.
    set stepSigner $signer
    set stepKey $signerKey
    set isStep [expr {[dict get $r securejoin step] ne ""}]
    if {$signer eq "" && !$own && ($verified eq "" || $isStep)} {
        set ac [autocrypt parse [dict get $r autocrypt]]
        if {$ac ne "" && [dict get $ac addr] eq $sender && [dict get $ac keydata] ni $verify
                && ![catch {::tacky::openpgp fingerprint [dict get $ac keydata]} f]
                && ![catch {::tacky::openpgp decrypt $ct -key $secret -max $max \
                        -verify [list [dict get $ac keydata]]} d2]
                && [dict get $d2 valid]} {
            set stepSigner [string toupper $f]
            set stepKey [dict get $ac keydata]
            if {$verified eq ""} {
                set signer $stepSigner
                set signerKey $stepKey
            }
        }
    }
    # The inner From is the sender's own word; the envelope is the
    # gateway's. A mismatch is a forwarded or forged message: unsigned.
    if {!$own && [dict get $r from addr] ne $sender} {
        set signer ""
        set signerKey ""
        set authorized 0
        set stepSigner ""
        set stepKey ""
    }
    if {!$isStep} {
        set stepSigner ""
        set stepKey ""
    }
    dict create read $r signer $signer signer_key $signerKey authorized $authorized skipped $skipped \
        step_signer $stepSigner step_key $stepKey
}

# Chat-User-Avatar's value: "0" (removed), the image bytes of base64:..., or
# "" (an old-style attachment name, not taken).
proc ::tacky::xmpp::chatmail::Avatar {v} {
    set v [string trim $v]
    if {$v eq "0"} { return 0 }
    if {[string match -nocase base64:* $v]} {
        set b [::tacky::xmpp::chatmail::mime::B64Decode [string range $v 7 end]]
        if {[string length $b] > 0 && [string length $b] <= 262144} { return $b }
    }
    return ""
}

namespace eval ::tacky::xmpp::chatmail {
    namespace export *
    namespace ensemble create
}
