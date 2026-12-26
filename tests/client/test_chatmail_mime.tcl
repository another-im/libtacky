# ::tacky::xmpp::chatmail (tacky/xmpp/networks/deltachat/): the chatmail messages with
# no XMPP -- the MIME reader and writer, compose/read round trips, the
# fixtures under fixtures/chatmail (shapes chatmail core's mimefactory.rs
# writes: a protected reply with a file, a reaction, an MDN, a group's
# member-added, SecureJoin's cleartext vc-request), Autocrypt Level 1's
# header and update rules, SecureJoin's codes and steps, and the group rules.
# protocols: chatmail
package require tcltest
namespace import ::tcltest::*
package require tacky::crypto
package require tacky::xmpp::chatmail
fconfigure stdout -encoding utf-8
fconfigure stderr -encoding utf-8

namespace eval ::t {
    variable C ::tacky::xmpp::chatmail
    variable M ::tacky::xmpp::chatmail::mime
    variable A ::tacky::xmpp::chatmail::autocrypt
    variable S ::tacky::xmpp::chatmail::securejoin
    variable G ::tacky::xmpp::chatmail::groups
    variable dir [file join [file dirname [info script]] fixtures chatmail]
    proc fixture {name} {
        variable dir
        set f [open [file join $dir $name] rb]
        set b [read $f]
        close $f
        return $b
    }
}

# ---- MIME ---------------------------------------------------------------------

test chatmail-mime-headers-unfold-and-params {
    folded headers join; RFC 2231 continuations and charsets join; quoted values unquote
} -body {
    set e [$::t::M parse "Subject: one\r\n two\r\nContent-Type: text/plain;\r\n charset=\"utf-8\"\r\nContent-Disposition: attachment; filename*0*=utf-8''%E2%9C%93; filename*1=.txt\r\n\r\nbody"]
    list [$::t::M header $e subject] [dict get $e type] [dict get $e params] \
        [dict get $e disposition] [dict get $e dparams filename] [dict get $e body]
} -result [list "one two" text/plain {charset utf-8} attachment "✓.txt" body]

test chatmail-mime-encoded-words {
    RFC 2047 B and Q words decode, adjacent words join, plain text passes
} -body {
    list [$::t::M words "=?utf-8?B?TXkgR3LDvHBwZQ==?="] \
        [$::t::M words "=?iso-8859-1?Q?caf=E9?= =?utf-8?Q?_bar?="] \
        [$::t::M words "plain"]
} -result [list "My Grüppe" "café bar" plain]

test chatmail-mime-addresses {
    mailboxes with names, quoted names with commas, groups and the hidden-recipients group
} -body {
    list [$::t::M address {"Bob, Jr." <Bob@Example.org>}] \
        [$::t::M addresses {a@x.org, "C D" <c@y.org>, =?utf-8?B?w4Q=?= <e@z.org>}] \
        [$::t::M addresses {"hidden-recipients": ;}] \
        [$::t::M msgids {<a@b> <c@d>}] [$::t::M msgid " <x@y> "]
} -result [list {{Bob, Jr.} bob@example.org} {{{} a@x.org} {{C D} c@y.org} {Ä e@z.org}} {} {a@b c@d} x@y]

test chatmail-mime-limits-refuse {
    nesting over 8 and more than 128 entities are refused, never truncated
} -body {
    set deep "x"
    for {set i 0} {$i < 10} {incr i} {
        set deep "Content-Type: multipart/mixed; boundary=\"b$i\"\r\n\r\n--b$i\r\n$deep\r\n--b$i--\r\n"
    }
    set r1 [catch {$::t::M parse $deep} e1 o1]
    set many "Content-Type: multipart/mixed; boundary=\"q\"\r\n\r\n"
    for {set i 0} {$i < 200} {incr i} { append many "--q\r\n\r\npart\r\n" }
    append many "--q--\r\n"
    set r2 [catch {$::t::M parse $many} e2 o2]
    list $r1 [lrange [dict get $o1 -errorcode] 0 2] $r2 [lrange [dict get $o2 -errorcode] 0 2]
} -result {1 {CHATMAIL MIME TOO_DEEP} 1 {CHATMAIL MIME TOO_MANY}}

test chatmail-mime-entity-round-trip {
    a written multipart parses back: text 7bit, utf-8 text and a binary file base64, filename* for a non-ASCII name
} -body {
    set bin [binary format c* {0 1 2 255 254 10 13}]
    set t1 [$::t::M entity -type text/plain -body "hello"]
    set t2 [$::t::M entity -type text/plain -body "привет"]
    set f [$::t::M entity -type application/octet-stream -disposition attachment -filename "файл.bin" -body $bin]
    set e [$::t::M parse [$::t::M entity -type multipart/mixed -parts [list $t1 $t2 $f]]]
    set p [dict get $e parts]
    list [llength $p] [$::t::M text [lindex $p 0]] [$::t::M text [lindex $p 1]] \
        [expr {[dict get [lindex $p 2] body] eq $bin}] [dict get [lindex $p 2] dparams filename] \
        [string match *base64* [$::t::M entity -type text/plain -body "привет"]]
} -result [list 3 hello привет 1 файл.bin 1]

test chatmail-mime-an-entity-without-headers {
    a part, or a message, that begins with an empty line has no headers: its first paragraph is text, and a line of it sets no decoding
} -body {
    set e [$::t::M parse "Content-Type: multipart/mixed; boundary=b\r\n\r\n--b\r\n\r\nfirst paragraph\r\nContent-Transfer-Encoding: base64\r\n\r\naGlkZGVu\r\n--b\n\nsecond\n\nend\n--b--"]
    set top [$::t::M parse "\r\nSubject: no header\r\nFrom: a@x.org\r\n\r\nrest"]
    list [lmap p [dict get $e parts] { list [dict get $p headers] [dict get $p body] }] \
        [dict get $top headers] [dict get $top body]
} -result [list [list [list {} "first paragraph\r\nContent-Transfer-Encoding: base64\r\n\r\naGlkZGVu"] [list {} "second\n\nend"]] \
    {} "Subject: no header\r\nFrom: a@x.org\r\n\r\nrest"]

# ---- reading the fixtures -----------------------------------------------------

test chatmail-read-a-protected-reply-with-a-file {
    the inner headers win, the quote and the footer are cut, flowed text joins, the file, the avatar, the MDN request and the gossip are read
} -body {
    set r [$::t::C read [::t::fixture reply-with-file.eml] {from bob@example.org subject {[...]}}]
    list [dict get $r msgid] [dict get $r from] [dict get $r to] [dict get $r date] \
        [dict get $r subject] [dict get $r text] [dict get $r quote] [dict get $r in_reply_to] \
        [lmap f [dict get $r files] { list [dict get $f name] [dict get $f mime] [string length [dict get $f data]] }] \
        [string length [dict get $r user_avatar]] [dict get $r request_mdn] [llength [dict get $r gossip]] \
        [dict get $r protected]
} -result [list Mr.aB3dE6gH9jK@example.org {name {Bob Example} addr bob@example.org} ann@example.net \
    1794909600 {Message from Bob Example} "Sure, let's meet at noon. =" "what about\ntomorrow?" \
    Mr.Qz9rT2wX5yZ@example.net {{map.png image/png 16}} 8 1 1 1]

test chatmail-read-a-reaction {
    Content-Disposition: reaction is an RFC 9078 reaction to In-Reply-To
} -body {
    set r [$::t::C read [::t::fixture reaction.eml]]
    list [dict get $r is_reaction] [dict get $r reaction] [dict get $r in_reply_to] [dict get $r text]
} -result [list 1 [list 👍] Mr.Qz9rT2wX5yZ@example.net ""]

test chatmail-read-an-mdn {
    multipart/report disposition-notification names the message displayed
} -body {
    dict get [$::t::C read [::t::fixture mdn.eml]] mdn_for
} -result Mr.Qz9rT2wX5yZ@example.net

test chatmail-read-a-member-added {
    a group message: the id, the name decoded, the member added
} -body {
    set r [$::t::C read [::t::fixture group-member-added.eml]]
    set g [dict get $r group]
    list [dict get $g id] [dict get $g name] [dict get $g member_added] [dict get $r to] [dict get $r text]
} -result [list 12345uvwxyZ "My Grüppe" dave@example.com {ann@example.net bob@example.org dave@example.com} "I added dave@example.com."]

test chatmail-read-a-vc-request {
    the cleartext first step: request with the INVITENUMBER, whatever Secure-Join says
} -body {
    set r [$::t::C read [::t::fixture vc-request.eml]]
    set s [dict get $r securejoin]
    list [dict get $s step] [dict get $s kind] [dict get $s inv]
} -result {request vc k8Fq2mZx-Lw_9Rt4Yp1aBcDe}

# ---- compose -> read --------------------------------------------------------

test chatmail-compose-protects-every-header {
    the top entity carries protected-headers v1 and hp cipher, From with its name, the HP-Outer copies, Chat-Version; the cleartext form lists only the whitelisted headers
} -body {
    set c [$::t::C compose {from {name "Ann Ä" addr ann@example.net} to {bob@example.org}
        msgid Mr.x1x2x3x4x5x6@example.net date 1794909600 text "hi" in_reply_to Mr.p@example.org
        request_mdn 1 autocrypt "addr=ann@example.net; keydata=AAAA"}]
    set e [$::t::M parse [dict get $c message]]
    list [dict get $e params protected-headers] [dict get $e params hp] \
        [$::t::M address [$::t::M header $e From]] [$::t::M headers $e HP-Outer] \
        [$::t::M header $e Chat-Version] [lmap h [dict get $c headers] { lindex $h 0 }] \
        [string match "Content-Type: text/plain*" [dict get $c body]]
} -result [list v1 cipher {{Ann Ä} ann@example.net} \
    {{Message-ID: <Mr.x1x2x3x4x5x6@example.net>} {Subject: [...]} {To: "hidden-recipients": ;}} \
    1.0 {Chat-Version In-Reply-To References Chat-Disposition-Notification-To} 1]

test chatmail-compose-read-round-trips {
    text with a quote, a sticker file, voice, an edit, a deletion, a reaction, an MDN and a group change all read back as written
} -body {
    set base {from {name Ann addr ann@example.net} to {bob@example.org} msgid Mr.r0und7r1p0@example.net date 1794909600}
    set out {}
    set r [$::t::C read [dict get [$::t::C compose [dict merge $base {text "yes\n-- not a footer?" quote "q1\nq2" in_reply_to Mr.t@example.org}]] message]]
    lappend out [dict get $r text] [dict get $r quote]
    set r [$::t::C read [dict get [$::t::C compose [dict merge $base {sticker 1 files {{name s.webp mime image/webp data RIFF}}}]] message]]
    lappend out [dict get $r sticker] [lmap f [dict get $r files] { dict get $f name }]
    set r [$::t::C read [dict get [$::t::C compose [dict merge $base {voice 1 duration 4200 files {{name v.opus mime audio/ogg data OggS}}}]] message]]
    lappend out [dict get $r voice] [dict get $r duration]
    set r [$::t::C read [dict get [$::t::C compose [dict merge $base {edit_of Mr.old@example.net in_reply_to Mr.old@example.net text "fixed"}]] message]]
    lappend out [dict get $r edit_of] [dict get $r text]
    set r [$::t::C read [dict get [$::t::C compose [dict merge $base {delete_of {Mr.gone@example.net}}]] message]]
    lappend out [dict get $r delete_of]
    set r [$::t::C read [dict get [$::t::C compose [dict merge $base {reaction {❤️} in_reply_to Mr.t@example.org}]] message]]
    lappend out [dict get $r reaction] [dict get $r is_reaction]
    set r [$::t::C read [dict get [$::t::C compose [dict merge $base {reaction {} in_reply_to Mr.t@example.org}]] message]]
    lappend out [dict get $r is_reaction] [dict get $r reaction]
    set r [$::t::C read [dict get [$::t::C compose [dict merge $base {mdn_for Mr.t@example.org}]] message]]
    lappend out [dict get $r mdn_for]
    set r [$::t::C read [dict get [$::t::C compose [dict merge $base {group {id abcdefghijk name "Team"} member_removed carol@example.com text "bye carol" msgid Gr.abcdefghijk.x1@example.net}]] message]]
    lappend out [dict get $r group id] [dict get $r group name] [dict get $r group member_removed]
    set r [$::t::C read [dict get [$::t::C compose [dict merge $base {location {lat 52.5 lon 13.4} text "here"}]] message]]
    lappend out [dict get $r location]
    set out
} -result [list "yes\n-- not a footer?" "q1\nq2" 1 s.webp 1 4200 Mr.old@example.net fixed Mr.gone@example.net \
    [list ❤️] 1 1 {} Mr.t@example.org abcdefghijk Team carol@example.com {lat 52.500000 lon 13.400000}]

test chatmail-compose-text-of-latin-letters-is-utf-8 {
    a text whose letters are all below U+0100 goes out as UTF-8, as any other does, not as Latin-1 bytes under a utf-8 label
} -body {
    lmap text [list "\u00e9" "T\u00f5esti \u00fcks \u00f6\u00f6" "\u00c3\u00a9" "\u017e\u00e9"] {
        set e [$::t::M parse [$::t::M entity -type text/plain -body $text]]
        expr {[dict get $e body] eq [encoding convertto utf-8 $text] && [$::t::M text $e] eq $text}
    }
} -result {1 1 1 1}

test chatmail-an-attached-text-file-keeps-its-bytes {
    a text file's bytes go as they are: another charset, line ends of its own, no utf-8 label put on them
} -body {
    lmap bytes [list "caf\xe9\nx\r\n" "a\nb\n" "\xc3\xa9"] {
        set e [$::t::M parse [$::t::M entity -type text/plain -bytes 1 -disposition attachment -filename a.txt -body $bytes]]
        list [expr {[dict get $e body] eq $bytes}] [dict get $e params]
    }
} -result {{1 {}} {1 {}} {1 {}}}

test chatmail-read-a-vcard-teaches-a-key {
    a contact card attachment: EMAIL, FN and KEY read; the card is a file as well
} -body {
    set key [binary format c* {1 2 3 4}]
    set card "BEGIN:VCARD\r\nVERSION:4.0\r\nEMAIL:Eve@Example.org\r\nFN:Eve\\, E.\r\nKEY:data:application/pgp-keys;base64,[binary encode base64 $key]\r\nEND:VCARD\r\n"
    set r [$::t::C read [dict get [$::t::C compose [dict create from {addr ann@example.net} msgid Mr.vc4rdvc4rd@example.net \
        files [list [list name eve.vcf mime text/vcard data $card]]]] message]]
    set v [lindex [dict get $r vcards] 0]
    list [dict get $v email] [dict get $v fn] [expr {[dict get $v key] eq $key}] [llength [dict get $r files]]
} -result [list eve@example.org "Eve, E." 1 1]

test chatmail-dates {
    RFC 5322 dates with zones and without seconds; rfcdate is read back
} -body {
    list [$::t::C date "Mon, 17 Nov 2026 12:00:00 +0200"] [$::t::C date "17 Nov 2026 10:00 GMT"] \
        [$::t::C date [$::t::C rfcdate 1794909600]] [$::t::C date "garbage"]
} -result {1794909600 1794909600 1794909600 {}}

# ---- Autocrypt --------------------------------------------------------------

test chatmail-autocrypt-header-parse {
    a good header; an unknown critical attribute, a missing keydata or addr, bad base64 are ignored; _ attributes are not critical
} -body {
    set k [binary encode base64 [binary format c* {9 8 7}]]
    list [$::t::A parse "addr=Bob@Example.org; prefer-encrypt=mutual; keydata=$k"] \
        [$::t::A parse "addr=bob@example.org; foo=1; keydata=$k"] \
        [$::t::A parse "addr=bob@example.org"] [$::t::A parse "keydata=$k"] \
        [$::t::A parse "addr=bob@example.org; keydata=!!!"] \
        [dict get [$::t::A parse "addr=bob@example.org; _x=1; keydata=$k"] prefer]
} -result [list [dict create addr bob@example.org prefer mutual keydata [binary format c* {9 8 7}]] {} {} {} {} nopreference]

test chatmail-autocrypt-update-rules {
    Level 1 2.3: a newer header replaces, an older one does not, a message without one moves last_seen only; a header for another address is none; gossip only fills gossip_key; recommend follows
} -body {
    set h1 [dict create addr bob@x.org prefer mutual keydata K1]
    set h2 [dict create addr bob@x.org prefer nopreference keydata K2]
    set st [$::t::A update {} bob@x.org $h1 100 1000]
    set out [list [dict get $st public_key] [$::t::A recommend $st]]
    set st [$::t::A update $st bob@x.org $h2 50 1000]
    lappend out [dict get $st public_key]
    set st [$::t::A update $st bob@x.org "" 200 1000]
    lappend out [dict get $st public_key] [dict get $st last_seen]
    set st [$::t::A update $st bob@x.org [dict create addr eve@x.org prefer mutual keydata K3] 300 1000]
    lappend out [dict get $st public_key]
    set st [$::t::A update $st bob@x.org $h2 5000 1000]
    lappend out [dict get $st public_key] [dict get $st autocrypt_timestamp] [$::t::A recommend $st]
    set g [$::t::A gossip {} [dict create addr carol@x.org prefer mutual keydata G1] 10 1000]
    lappend out [dict get [$::t::A key $g] source] [$::t::A recommend $g] [$::t::A recommend {}]
    set stale [$::t::A update [$::t::A update {} bob@x.org $h1 100 10000000] bob@x.org "" 9000000 10000000]
    lappend out [$::t::A recommend $stale]
} -result {K1 encrypt K1 K1 200 K1 K2 1000 available gossip discourage disable discourage}

test chatmail-autocrypt-verified-key-wins {
    a verified key is used over a later Autocrypt header
} -body {
    set st [dict merge [$::t::A state] {verified_key V}]
    set st [$::t::A update $st bob@x.org [dict create addr bob@x.org prefer mutual keydata K9] 10 100]
    list [$::t::A key $st] [dict get $st public_key]
} -result {{key V source verified} K9}

# ---- SecureJoin -------------------------------------------------------------

test chatmail-securejoin-codes-round-trip {
    a contact code and a group code, OPENPGP4FPR and i.delta.chat, parse back; names with spaces and non-ASCII survive
} -body {
    set fpr [string repeat AB12 10]
    set c [$::t::S code -fpr $fpr -addr ann@example.net -name "Ann Ä" -inv inv12345678 -auth auth1234567]
    set g [$::t::S link -fpr $fpr -addr ann@example.net -inv inv12345678 -auth auth1234567 -group "Our Team" -gid abcdefghijk]
    set pc [$::t::S parse $c]
    set pg [$::t::S parse $g]
    list $c [dict get $pc name] [dict get $pc inv] [dict get $pc auth] [dict get $pc v3] \
        [dict get $pg gid] [dict get $pg group] [dict get $pg addr] [dict get $pg fpr]
} -result [list "OPENPGP4FPR:[string repeat AB12 10]#a=ann%40example.net&n=Ann+%C3%84&i=inv12345678&s=auth1234567" \
    "Ann Ä" inv12345678 auth1234567 0 abcdefghijk "Our Team" ann@example.net [string repeat AB12 10]]

test chatmail-securejoin-parse-delta-chat-codes {
    Delta Chat's v3 link with i= reads as classic; %23 for #; a code with no INVITENUMBER is v3 only; garbage and broadcasts are refused
} -body {
    set fpr [string repeat 0123456789 4]
    set v3 [$::t::S parse "https://i.delta.chat/#$fpr&v=3&i=AAAAAAAAAAA&s=BBBBBBBBBBB&a=bob%40nine.testrun.org&n=Bob"]
    set pct [$::t::S parse "openpgp4fpr:$fpr%23a=bob%40x.org&i=AAAAAAAAAAA&s=BBBBBBBBBBB"]
    set noinv [$::t::S parse "OPENPGP4FPR:$fpr#a=bob%40x.org&s=BBBBBBBBBBB"]
    set bad {}
    foreach code [list "hello" "OPENPGP4FPR:XYZ#a=b%40c.d&i=1&s=2" "OPENPGP4FPR:$fpr#a=bob%40x.org&i=AAA" \
            "OPENPGP4FPR:$fpr#a=bob%40x.org&b=Chan&x=abcdefghijk&j=AAA&s=BBB"] {
        lappend bad [lindex [list [catch {$::t::S parse $code} e o] [dict getdef $o -errorcode ""]] 1]
    }
    list [dict get $v3 v3] [dict get $v3 inv] [dict get $v3 addr] [dict get $pct addr] \
        [dict get $noinv v3] [lsort -unique $bad]
} -result {1 AAAAAAAAAAA bob@nine.testrun.org bob@x.org 1 {{CHATMAIL SECUREJOIN BAD_CODE}}}

test chatmail-securejoin-steps {
    the step of each header set, chatmail core's names
} -body {
    set out {}
    foreach h {
        {secure-join vc-request secure-join-invitenumber XYZ}
        {secure-join vg-auth-required}
        {secure-join vc-request-with-auth secure-join-auth A secure-join-fingerprint "ab cd"}
        {secure-join vc-contact-confirm}
        {secure-join vg-member-added}
        {secure-join vc-pubkey}
        {secure-join vc-contact-confirm-received}
        {secure-join something}
        {}
    } {
        set s [$::t::S step $h]
        lappend out [list [dict get $s step] [dict get $s kind]]
    }
    lappend out [dict get [$::t::S step {secure-join vc-request-with-auth secure-join-fingerprint "ab cd"}] fpr]
    set out
} -result {{request vc} {auth-required vg} {request-with-auth vc} {contact-confirm vc} {member-added vg} {pubkey vc} {deprecated vc} {unknown vc} {{} vc} ABCD}

test chatmail-securejoin-tokens {
    tokens are 24 base64url characters and differ
} -body {
    set a [$::t::S token]
    set b [$::t::S token]
    list [regexp {^[A-Za-z0-9_-]{24}$} $a] [expr {$a ne $b}]
} -result {1 1}

# ---- groups -----------------------------------------------------------------

test chatmail-groups-find-and-msgid {
    the id from Chat-Group-ID, then Message-ID, In-Reply-To, References; msgid shapes
} -body {
    list [$::t::G find {chat-group-id abcdefghijk} "" {} {}] \
        [$::t::G find {} Gr.zzzzzzzzzzz.1@x {} {}] \
        [$::t::G find {} Mr.1@x {Gr.yyyyyyyyyyy.2@x} {}] \
        [$::t::G find {chat-group-id short} Mr.1@x {} {Gr.wwwwwwwwwww.3@x}] \
        [$::t::G find {} Mr.1@x {} {}] \
        [regexp {^Mr\.[A-Za-z0-9_-]{24}@d\.org$} [$::t::G msgid d.org]] \
        [regexp {^Gr\.abcdefghijk\.[A-Za-z0-9_-]{24}@d\.org$} [$::t::G msgid d.org abcdefghijk]] \
        [$::t::G idOk [$::t::G newId]]
} -result {abcdefghijk zzzzzzzzzzz yyyyyyyyyyy wwwwwwwwwww {} 1 1 1}

test chatmail-groups-member-rules {
    first message: From and To; Member-Added adds the missing; Removed removes exactly one; other messages change nothing
} -body {
    set r [$::t::G apply {} {} a@x {b@x c@x} a@x 1]
    set out [list [dict get $r members]]
    set r [$::t::G apply [dict get $r members] {chat-group-member-added <d@x>} b@x {a@x c@x d@x e@x} a@x 0]
    lappend out [dict get $r members] [dict get $r changes]
    set r [$::t::G apply [dict get $r members] {chat-group-member-removed c@x} b@x {a@x d@x} a@x 0]
    lappend out [dict get $r members]
    set r [$::t::G apply [dict get $r members] {} b@x {z@x} a@x 0]
    lappend out [dict get $r members]
} -result {{a@x b@x c@x} {a@x b@x c@x d@x e@x} {{added d@x} {added e@x}} {a@x b@x d@x e@x} {a@x b@x d@x e@x}}

test chatmail-mime-header-block-bounded {
    M4: a header block over 1 MiB is refused before it is split
} -body {
    set big "X-Pad: [string repeat a 1100000]\r\n\r\nbody"
    list [catch {$::t::M parse $big} e o] [lrange [dict get $o -errorcode] 0 2]
} -result {1 {CHATMAIL MIME TOO_LARGE}}

# What a hostile mail of the largest size may cost: each shape is refused or
# read in a time that does not grow with the square of it. The bound is far
# over what each takes (under a second); the first form of the reader took
# 22 s for the boundary of dashes and 9 s for the parts of nothing.
proc ::t::hostile {name} {
    set mixed "Content-Type: multipart/mixed; boundary=b\r\n\r\n"
    set big [expr {47 * 1024 * 1024}]
    set qp "Content-Transfer-Encoding: quoted-printable\r\n\r\n"
    switch -- $name {
        dashes { return "Content-Type: multipart/mixed; boundary=[string repeat - 120]\r\n\r\n[string repeat - $big]" }
        dash-lines { return "Content-Type: multipart/mixed; boundary=[string repeat - 60]\r\n\r\n[string repeat [string repeat - 70]\n [expr {$big / 71}]]" }
        empty-parts { return "$mixed[string repeat "--b\r\n\r\n" 5000000]" }
        structured {
            set ps ""
            for {set i 0} {$i < 120} {incr i} { append ps "--b\r\nContent-Type: a/b; [string repeat {a=b;} 4000]\r\n\r\nx\r\n" }
            return $mixed$ps
        }
        addresses { return "To: [string repeat a@b.c, 40000]\r\n\r\nx" }
        long-list { return "To: [string repeat , 300000]\r\n\r\nx" }
        quoted { return "Content-Type: a/b\r\n$qp[string repeat = 4000000]" }
        headers { return "[string repeat "A: b\r\n" 170000]\r\nx" }
        parts-headers {
            set ps ""
            for {set i 0} {$i < 100} {incr i} { append ps "--b\r\nX: [string repeat a 50000]\r\n\r\nx\r\n" }
            return $mixed$ps
        }
        open-parts {
            set ps ""
            for {set i 0} {$i < 120} {incr i} { append ps "--b\r\nContent-Type: multipart/mixed; boundary=c\r\n\r\nx\r\n" }
            return "$mixed$ps[string repeat \n [expr {$big - 10000}]]"
        }
        boundary { return "Content-Type: multipart/mixed; boundary=[string repeat a 129]\r\n\r\nx" }
    }
}
test chatmail-mime-hostile-shapes-are-bounded {
    the largest mail of each hostile shape is refused, or read, without holding the caller
} -body {
    lmap n {dashes dash-lines empty-parts structured addresses long-list quoted headers parts-headers open-parts boundary} {
        set m [::t::hostile $n]
        set at [clock milliseconds]
        set failed [catch {$::t::C read $m} e o]
        set took [expr {[clock milliseconds] - $at}]
        list $n [expr {$failed ? [lindex [dict get $o -errorcode] 2] : "read"}] [expr {$took < 8000 ? "" : "$took ms"}]
    }
} -result {{dashes read {}} {dash-lines BAD {}} {empty-parts TOO_MANY {}} {structured TOO_LARGE {}} {addresses TOO_MANY {}} {long-list TOO_LARGE {}} {quoted TOO_LARGE {}} {headers TOO_MANY {}} {parts-headers TOO_LARGE {}} {open-parts read {}} {boundary BAD {}}}

# The most memory the process held while BODY ran, over what it held before
# it, in MiB (Linux: the mark is set back by /proc/self/clear_refs).
testConstraint memorymark [expr {![catch {
    set f [open /proc/self/clear_refs w]
    puts $f 5
    close $f
}]}]
proc ::t::grew {body} {
    set st {{k} {
        set f [open /proc/self/status]
        set d [::read $f]
        close $f
        regexp "$k:\\s+(\\d+)" $d -> v
        expr {$v / 1024}
    }}
    set f [open /proc/self/clear_refs w]
    puts $f 5
    close $f
    set was [apply $st VmRSS]
    uplevel 1 $body
    expr {[apply $st VmHWM] - $was}
}
test chatmail-mime-nesting-costs-no-more-than-the-part {
    a large part inside eight levels of multipart is read in about the memory the part alone takes
} -constraints memorymark -body {
    set size [expr {20 * 1048576}]
    set m "Content-Type: text/plain\r\n\r\n[string repeat "0123456789 abcdefghijklmnopqrstu\r\n" [expr {$size / 34}]]"
    for {set i 0} {$i < 8} {incr i} {
        set m "Content-Type: multipart/mixed; boundary=b$i\r\n\r\n--b$i\r\n$m\r\n--b$i--\r\n"
    }
    set m [binary format a* $m]
    set mib [::t::grew { set r [$::t::C read $m] }]
    list [dict get $r cut] [expr {$mib < 6 * $size / 1048576 ? "" : "$mib MiB"}]
} -cleanup { unset -nocomplain m r } -result [list [expr {20 * 1048576 / 34 * 34}] {}]

proc ::t::composed {text args} {
    dict get [$::t::C compose [dict merge [dict create from {name B addr b@x.org} to a@x.org msgid m1@x.org text $text] $args]] message
}
test chatmail-text-arrives-as-typed {
    spaces at a line's ends, quote signs, "From " and a line of "-- " come through whole, in a mail, a reply and a correction, ASCII or not
} -body {
    set t "line one \nline two\n  indented\n>not a quote\nFrom here\n-- \nafter the dashes\n-- x\nlast"
    set out {}
    foreach text [list $t "-- \n$t" "$t é" [string repeat "long words " 200]] {
        foreach o {{} {in_reply_to m0@x.org quote "said\n\nbefore"} {edit_of m0@x.org}} {
            set r [$::t::C read [::t::composed $text {*}$o]]
            lappend out [expr {[dict get $r text] eq $text ? "" : [dict get $r text]}] [dict get $r quote]
        }
    }
    lsort -unique $out
} -result [list {} "said\n\nbefore"]

test chatmail-text-is-written-and-read-as-core-does {
    core 2.73's form: no format=flowed, a zero width space in a line of "-- "; core's older one, flowed, is read still, its signature cut
} -body {
    set m [encoding convertfrom utf-8 [::t::composed "a \n-- b"]]
    set new [$::t::C read [encoding convertto utf-8 "Chat-Version: 1.0\r\nContent-Type: text/plain; charset=utf-8\r\n\r\na \r\n  b\r\n-\u200b- \r\nc\r\n\r\n-- \r\nsigned"]]
    set old [$::t::C read "Chat-Version: 1.0\r\nContent-Type: text/plain; charset=utf-8; format=flowed; delsp=no\r\n\r\na \r\nb\r\n >c\r\n\r\n-- \r\nsigned"]
    list [string match *flowed* $m] [string match "*[binary encode base64 [encoding convertto utf-8 "a \n-\u200b- b"]]*" $m] \
        [dict get $new text] [dict get $old text]
} -result [list 0 1 "a \n  b\n-- \nc" "a b\n>c"]

test chatmail-text-is-cut-not-halved {
    a text over the bound is cut to it, and no character is halved on the way
} -body {
    set line [encoding convertto utf-8 "[string repeat é 99]\n"]
    set r [$::t::C read "Content-Type: text/plain; charset=utf-8\r\n\r\n[string repeat $line 9000]"]
    list [expr {[string length [dict get $r text]] <= 128 * 1024}] [regexp {[^é\n]} [dict get $r text]]
} -result {1 0}

test chatmail-a-folded-card-is-read-once {
    a contact card of many folded lines is unfolded in one pass; one over 256 KiB stays a file and is not read as a card
} -body {
    set c "BEGIN:VCARD\r\nEMAIL:a@b.c\r\nFN:A\r\n[string repeat " x\r\n" 50000]END:VCARD\r\n"
    set r [$::t::C read "Content-Type: text/vcard; name=a.vcf\r\n\r\n$c"]
    set big [$::t::C read "Content-Type: text/vcard; name=a.vcf\r\n\r\n$c[string repeat " x\r\n" 60000]"]
    list [dict get [lindex [dict get $r vcards] 0] email] [string length [dict get [lindex [dict get $r vcards] 0] fn]] \
        [llength [dict get $big vcards]] [llength [dict get $big files]]
} -result {a@b.c 50001 0 1}

test chatmail-written-headers-carry-no-line-breaks {
    L1: a CR or LF in a header value or filename we write becomes a space; msg-ids with bad characters are dropped
} -body {
    set e [$::t::M entity -type application/octet-stream -disposition attachment \
        -filename "a\r\nX-Evil: 1.bin" -headers [list [list Subject "hi\r\nX-Evil: 2"]] -body x]
    list [regexp {\nX-Evil} $e] [$::t::M msgids "<a@b> <bad\"id@x>"] [$::t::M msgid "<x\r\n@y>"]
} -result {0 a@b {}}

test chatmail-two-autocrypt-headers-count-for-none {
    L2: a message with two Autocrypt headers has none
} -body {
    set r [$::t::C read "From: a@b.c\r\nAutocrypt: addr=a@b.c; keydata=AAAA\r\nAutocrypt: addr=a@b.c; keydata=BBBB\r\nContent-Type: text/plain\r\n\r\nhi"]
    dict get $r autocrypt
} -result {}

cleanupTests
