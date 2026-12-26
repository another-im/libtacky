# A Conversations backup (.ceb) imported (conversations-import.tcl, account
# import_conversations_backup): the file read in both versions Conversations
# has written, every refusal of a file that is not one, and the OMEMO device
# it carries made this account's -- proved end to end, a peer whose session
# with the Conversations device was under way reading and being read after
# the move, and one who fetched that device's bundle before it starting a
# session with the device here.
#
# The fixtures are written here, as Conversations writes them
# (ExportBackupWorker.java, ExportBackupService.java of 2.12.0; see
# conversations-import.tcl's header): the DataOutputStream header, PBKDF2-HMAC-SHA1 of
# the password (1024 iterations, 16 bytes), AES-128-GCM with the tag after
# the ciphertext, gzip, and inside either Gson's JSON rows (version 2) or
# the INSERT statements (version 1). The OMEMO rows are libsignal-protocol-
# java's records, encoded here from LocalStorageProtocol.proto's field
# numbers, out of the keys and the session of a stand-in device (an
# omemo_test_peer: the same ratchet libsignal's wire behaviour is held to in
# tacky-omemo's tests). No file a real Conversations wrote is among them.
# protocols: omemo

package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client
package require tacky::mockconn
package require tacky::omemoharness

namespace eval ::ceb {
    variable NULL "\x00null"
    variable ME alice@example.com
    variable ROMEO romeo@montague.lit
    variable CAROL carol@example.net
    variable ROOM room@conference.example.com
    variable PASSWORD "s3cret 'pässwörd'"
    variable DEVICE 1111
    variable RDEV 4242
    variable CDEV 5555
    # When the backup's newest signed pre-key was made (ms): a year and more
    # before the clock, so the first connect rotates it, unless a test sets
    # it to now.
    variable SpkStamp 1764000000000
}

# ---- writing a .ceb as Conversations does ----------------------------------

proc ::ceb::utf {s} {
    set b [encoding convertto utf-8 $s]
    string cat [binary format Su [string length $b]] $b
}

proc ::ceb::header {version app jid ts iv salt} {
    string cat [binary format I $version] [utf $app] [utf $jid] [binary format W $ts] $iv $salt
}

# The whole file: the header, then gzip(content) sealed under the password.
proc ::ceb::seal {version content {password ""} {app Conversations} {jid ""}} {
    variable PASSWORD
    variable ME
    if {$password eq ""} { set password $PASSWORD }
    if {$jid eq ""} { set jid $ME }
    set iv [tacky::crypto::random 12]
    set salt [tacky::crypto::random 16]
    set key [tacky::crypto::pbkdf2 sha-1 [encoding convertto utf-8 $password] $salt 1024 16]
    set zipped [zlib gzip [encoding convertto utf-8 $content]]
    string cat [header $version $app $jid 1764000000000 $iv $salt] \
        [tacky::crypto::aead_seal $key $iv "" $zipped]
}

proc ::ceb::write {bytes} {
    set path [file join [temporaryDirectory] ceb-[incr ::ceb::seq].ceb]
    set fh [open $path wb]
    puts -nonewline $fh $bytes
    close $fh
    return $path
}

# Version 2's rows: Gson's JsonWriter over the cursor -- every value a string
# or null, the account's `options` a number.
proc ::ceb::json {rows} {
    variable NULL
    set out {}
    foreach {table values} $rows {
        set vs {}
        foreach {c v} $values {
            if {$v eq $NULL} {
                lappend vs $c null
            } elseif {$c eq "options" && $table eq "accounts"} {
                lappend vs $c $v
            } else {
                lappend vs $c [tacky::core::json::string $v]
            }
        }
        lappend out [tacky::core::json::object table [tacky::core::json::string $table] \
            values [tacky::core::json::object {*}$vs]]
    }
    tacky::core::json::array {*}$out
}

# Version 1's statements: the account's one INSERT (a value quoted unless
# NULL or the options' number), then each table's rows 20 to a statement,
# a value of digits alone bare, the identities' `trusted` left out.
proc ::ceb::sql {rows} {
    variable NULL
    set q [list apply {{v} { string cat ' [string map {' ''} $v] ' }}]
    set out ""
    set byTable [dict create]
    foreach {table values} $rows { dict lappend byTable $table $values }
    dict for {table list} $byTable {
        if {$table eq "accounts"} {
            foreach values $list {
                set vals [lmap {c v} $values {
                    expr {$v eq $NULL ? "NULL" : $c eq "options" ? $v : [{*}$q $v]}
                }]
                append out "INSERT INTO accounts([join [dict keys $values] ,]) VALUES([join $vals ,]);\n"
            }
            continue
        }
        for {set i 0} {$i < [llength $list]} {incr i 20} {
            set page [lrange $list $i $i+19]
            set cols [lsearch -all -inline -not -exact [dict keys [lindex $page 0]] trusted]
            set tuples [lmap values $page {
                set vals [lmap c $cols {
                    set v [dict get $values $c]
                    expr {$v eq $NULL ? "NULL" : [regexp {^[0-9]+$} $v] ? $v : [{*}$q $v]}
                }]
                string cat ( [join $vals ,] )
            }]
            append out "INSERT INTO $table\([join $cols ,]) VALUES[join $tuples ,];\n"
        }
    }
    return $out
}

# ---- libsignal's records (LocalStorageProtocol.proto) ------------------------

proc ::ceb::varint {v} {
    set out ""
    while {$v >= 0x80} {
        append out [binary format c [expr {($v & 0x7f) | 0x80}]]
        set v [expr {$v >> 7}]
    }
    append out [binary format c $v]
}
proc ::ceb::pbu {num v} { string cat [varint [expr {$num << 3}]] [varint $v] }
proc ::ceb::pbb {num data} {
    string cat [varint [expr {($num << 3) | 2}]] [varint [string length $data]] $data
}
proc ::ceb::pbf64 {num v} { string cat [varint [expr {($num << 3) | 1}]] [binary format w $v] }
proc ::ceb::pub {secret} {
    string cat \x05 [tacky::crypto::x25519 $secret [binary format c1x31 9]]
}
# android.util.Base64.DEFAULT: lines of 76, each ending in a newline.
proc ::ceb::b64 {bytes} {
    set t [binary encode base64 $bytes]
    set out ""
    for {set i 0} {$i < [string length $t]} {incr i 76} {
        append out [string range $t $i $i+75] "\n"
    }
    return $out
}

# The fields of a protobuf message (tacky-omemo's records): num -> values.
proc ::ceb::fields {bytes} {
    set out [dict create]
    foreach {n t v} [::tacky_ceb::PbFields $bytes test] { dict lappend out $n $v }
    return $out
}
proc ::ceb::f1 {fields n {default ""}} {
    if {![dict exists $fields $n]} { return $default }
    lindex [dict get $fields $n] 0
}

# A stand-in device's store (store.rs to_bytes) as Conversations' rows:
# {identity {pub priv} signed {{id pub priv sig}..} prekeys {{id pub priv}..}}.
proc ::ceb::deviceKeys {peer} {
    set f [fields [$peer store_bytes]]
    set idSec [f1 $f 1]
    set signed {}
    foreach n {2 3} {
        if {![dict exists $f $n]} continue
        set s [fields [f1 $f $n]]
        lappend signed [list [f1 $s 1] [pub [f1 $s 2]] [f1 $s 2] [f1 $s 3]]
    }
    set prekeys [lmap p [dict getdef $f 4 {}] {
        set p [fields $p]
        list [f1 $p 1] [pub [f1 $p 2]] [f1 $p 2]
    }]
    dict create identity [list [pub $idSec] $idSec] signed $signed prekeys $prekeys
}

# A tacky-omemo session (session.rs to_bytes) as libsignal's SessionRecord,
# from the side of the device whose identity is $localPub: the current
# state, with an older receiving chain before the newest and a skipped
# message key in it (what libsignal keeps and the import cannot use), and a
# previous state as libsignal archives one.
proc ::ceb::sessionRecord {bytes localPub localReg remoteReg} {
    set f [fields $bytes]
    set state [string cat [pbu 1 3] [pbb 2 $localPub] [pbb 3 \x05[f1 $f 1]] [pbb 4 [f1 $f 2]] \
        [pbu 5 [f1 $f 6 0]]]
    set ratchetSec [f1 $f 3]
    append state [pbb 6 [string cat [pbb 1 [pub $ratchetSec]] [pbb 2 $ratchetSec] \
        [pbb 3 [string cat [pbu 1 [f1 $f 5 0]] [pbb 2 [f1 $f 4]]]]]]
    # An old chain first (libsignal appends: the newest is the last).
    set oldKey [tacky::crypto::random 32]
    append state [pbb 7 [string cat [pbb 1 [pub [tacky::crypto::random 32]]] \
        [pbb 3 [string cat [pbu 1 7] [pbb 2 $oldKey]]] \
        [pbb 4 [string cat [pbu 1 3] [pbb 2 [tacky::crypto::random 32]] \
            [pbb 3 [tacky::crypto::random 32]] [pbb 4 [tacky::crypto::random 16]]]]]]
    if {[f1 $f 7] ne ""} {
        append state [pbb 7 [string cat [pbb 1 \x05[f1 $f 7]] \
            [pbb 3 [string cat [pbu 1 [f1 $f 9 0]] [pbb 2 [f1 $f 8]]]]]]
    }
    if {[f1 $f 11] ne ""} {
        set p [fields [f1 $f 11]]
        set pp [string cat [pbb 2 \x05[f1 $p 1]] [pbu 3 [f1 $p 3]]]
        if {[f1 $p 2] ne ""} { append pp [pbu 1 [f1 $p 2]] }
        append state [pbb 9 $pp]
    }
    append state [pbu 10 $remoteReg] [pbu 11 $localReg]
    if {[f1 $f 12] ne ""} { append state [pbb 13 \x05[f1 $f 12]] }
    # An archived state of an older session with another peer key: left out.
    set old [string cat [pbu 1 3] [pbb 3 [pub [tacky::crypto::random 32]]] [pbb 4 [tacky::crypto::random 32]]]
    string cat [pbb 1 $state] [pbb 2 $old]
}

# ---- the account Conversations had -------------------------------------------

# The device of the backup (an omemo_test_peer standing in for
# Conversations'), romeo with a session acknowledged both ways, and carol
# who fetched its bundle and has sent nothing yet.
proc ::ceb::devices {} {
    variable ME; variable ROMEO; variable CAROL; variable DEVICE; variable RDEV; variable CDEV
    set ::D [omemo_peer $ME $DEVICE]
    set ::R [omemo_peer $ROMEO $RDEV]
    set ::C [omemo_peer $CAROL $CDEV]
    $::R set_device_list $ME legacy [list $DEVICE]
    $::R set_bundle $ME $DEVICE [$::D bundle legacy]
    $::D set_device_list $ROMEO legacy [list $RDEV]
    # Romeo starts it; Conversations' device reads it and answers; romeo
    # reads the answer: both sides past the key exchange.
    set enc [dict get [$::R encrypt legacy [list $ME] [encoding convertto utf-8 hello]] enc]
    set d [$::D decrypt $ROMEO $enc]
    if {[dict get $d status] ne "ok"} { error "the stand-in device did not read romeo: $d" }
    set enc [dict get [$::D encrypt legacy [list $ROMEO] [encoding convertto utf-8 hi]] enc]
    set d [$::R decrypt $ME $enc]
    if {[dict get $d status] ne "ok"} { error "romeo did not read the stand-in device: $d" }
    $::C set_device_list $ME legacy [list $DEVICE]
    $::C set_bundle $ME $DEVICE [$::D bundle legacy]
}

# Conversations' rows for the account (cursor order: accounts,
# conversations, messages, prekeys, signed_prekeys, sessions, identities),
# OMEMO's out of ::D when it is there. $extra rows are appended.
proc ::ceb::rows {{omemo 1} {extra {}}} {
    variable NULL; variable ME; variable ROMEO; variable CAROL; variable ROOM
    variable PASSWORD; variable DEVICE; variable RDEV
    set acc acc-1
    set keys [expr {$omemo ? "{\"axolotl_cur_prekey_id\":101,\"axolotl_reg_id\":$DEVICE}" : "{}"}]
    set rows [list accounts [list uuid $acc username alice server example.com password $PASSWORD \
        rosterversion $NULL options 2 avatar $NULL keys $keys hostname "" port 5222 \
        status online status_message $NULL resource Conversations.AbCd]]
    lappend rows conversations [list uuid c-romeo name Romeo contactUuid $NULL accountUuid $acc \
        contactJid $ROMEO created 1700000000000 status 0 mode 0 attributes "{}"]
    lappend rows conversations [list uuid c-room name Room contactUuid $NULL accountUuid $acc \
        contactJid $ROOM/alice created 1700000000000 status 0 mode 1 attributes "{}"]
    set m [list apply {{uuid conv counterpart body time status type enc args} {
        list messages [dict merge [dict create uuid $uuid conversationUuid $conv counterpart $counterpart \
            trueCounterpart $::ceb::NULL body $body bodyLanguage $::ceb::NULL timeSent $time \
            encryption $enc status $status type $type carbon 0 oob 0 edited $::ceb::NULL \
            remoteMsgId $::ceb::NULL serverMsgId $::ceb::NULL relativeFilePath $::ceb::NULL \
            sharedStorage 0 axolotl_fingerprint $::ceb::NULL read 1 errorMsg $::ceb::NULL \
            readByMarkers $::ceb::NULL markable 0 deleted 0 occupantId $::ceb::NULL \
            reactions $::ceb::NULL] $args]
    }}]
    set pin [expr {[info exists ::R] && $::R ne "" ? "05[$::R fingerprint]" : ""}]
    lappend rows {*}[{*}$m m1 c-romeo $ROMEO/garden "first, it's here" 1700000001000 0 0 5 \
        remoteMsgId rid-1 serverMsgId sid-1 axolotl_fingerprint $pin]
    lappend rows {*}[{*}$m m2 c-romeo $ROMEO "a reply" 1700000002000 8 0 5 serverMsgId sid-2]
    lappend rows {*}[{*}$m m3 c-romeo $ROMEO/garden "two\nlines, 'quoted'" 1700000003000 0 0 0 \
        remoteMsgId rid-3 serverMsgId sid-3 read 0]
    lappend rows {*}[{*}$m m4 c-romeo $ROMEO/garden "https://up.example.com/x/cat.jpg|12345|800|600" \
        1700000004000 0 1 0 serverMsgId sid-4 read 0]
    lappend rows {*}[{*}$m m5 c-romeo $ROMEO/garden "12345|800|600" 1700000005000 0 2 0]
    lappend rows {*}[{*}$m m6 c-romeo $ROMEO "status line" 1700000006000 0 3 0]
    lappend rows {*}[{*}$m m7 c-romeo $ROMEO "{\"duration\":3}" 1700000007000 0 6 0]
    lappend rows {*}[{*}$m m8 c-romeo $ROMEO/garden "gone" 1700000008000 0 0 0 deleted 1]
    lappend rows {*}[{*}$m m9 c-romeo $ROMEO/garden "" 1700000009000 0 0 6]
    lappend rows {*}[{*}$m m10 c-room $ROOM/romeo "in the room" 1700000010000 0 0 0 \
        remoteMsgId rid-10 serverMsgId room-sid-10 occupantId occ-romeo]
    lappend rows {*}[{*}$m m11 c-room $ROOM/alice "me in the room" 1700000011000 2 0 0 \
        serverMsgId room-sid-11]
    lappend rows {*}[{*}$m m12 c-elsewhere $ROMEO "not this account's" 1700000012000 0 0 0]
    if {$omemo} {
        set k [deviceKeys $::D]
        foreach p [dict get $k prekeys] {
            lassign $p id pub sec
            lappend rows prekeys [list account $acc id $id \
                key [b64 [string cat [pbu 1 $id] [pbb 2 $pub] [pbb 3 $sec]]]]
        }
        set stamp $::ceb::SpkStamp
        foreach s [dict get $k signed] {
            lassign $s id pub sec sig
            lappend rows signed_prekeys [list account $acc id $id \
                key [b64 [string cat [pbu 1 $id] [pbb 2 $pub] [pbb 3 $sec] [pbb 4 $sig] [pbf64 5 $stamp]]]]
            incr stamp -1000
        }
        lassign [dict get $k identity] idPub idSec
        lappend rows sessions [list account $acc name $ROMEO device_id $RDEV \
            key [b64 [sessionRecord [$::D session_bytes $ROMEO $RDEV] $idPub $DEVICE $RDEV]]]
        lappend rows identities [list account $acc name $ME ownkey 1 \
            fingerprint [binary encode hex $idPub] certificate $NULL trust VERIFIED active 1 \
            last_activation $NULL key [b64 [string cat [pbb 1 $idPub] [pbb 2 $idSec]]] trusted 0]
        set rk \x05[binary decode hex [$::R fingerprint]]
        lappend rows identities [list account $acc name $ROMEO ownkey 0 \
            fingerprint [binary encode hex $rk] certificate $NULL trust VERIFIED active 1 \
            last_activation 1764000000000 key [b64 $rk] trusted 0]
        set ck \x05[binary decode hex [$::C fingerprint]]
        lappend rows identities [list account $acc name $CAROL ownkey 0 \
            fingerprint [binary encode hex $ck] certificate $NULL trust TRUSTED active 1 \
            last_activation 1764000000000 key [b64 $ck] trusted 0]
    }
    concat $rows $extra
}

# A tacky_type of its own (the account module's import), stubbing `tacky
# emit`: events land in ::ceb::events.
proc ::ceb::install {} {
    catch {rename ::tacky {}}
    set ::ceb::events {}
    proc ::tacky {verb args} {
        if {$verb eq "emit"} { lappend ::ceb::events $args }
    }
    set cfg [file tempdir tacky-ceb-test]
    file mkdir [file join $cfg data] [file join $cfg cache]
    tacky_type create ::t -media-backend remote -transient 0 -config-dir $cfg \
        -data-dir [file join $cfg data] -cache-dir [file join $cfg cache]
    return $cfg
}
proc ::ceb::uninstall {cfg} {
    catch {t destroy}
    catch {rename ::tacky {}}
    file delete -force $cfg
    foreach v {::D ::R ::C} {
        if {[info exists $v] && [set $v] ne ""} { catch {[set $v] destroy} }
        unset -nocomplain $v
    }
}

# The rows the account's store holds: {chat from body own server enc} each.
proc ::ceb::stored {} {
    set db [[[t client $::ceb::ME] store] db]
    $db eval {SELECT chat_jid, from_jid, body, own_id != '', server_id, encryption
        FROM chat_message WHERE kind='message' ORDER BY timestamp}
}

# The bodies of a plan's rows of one chat.
proc ::ceb::bodies {plan chat} {
    lmap r [dict get $plan chats $chat] { dict get [::tacky_ceb::Unpack $chat $r] body }
}

proc ::ceb::errorcode {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return "no error: $msg" }
    lrange [dict get $opts -errorcode] 0 2
}

# ---- reading the file -----------------------------------------------------------

test cebimport-inspect-reads-the-header-without-the-password \
    {inspect answers the app, account, stamp and version of a file without its password, and says whether the account is here} \
    -setup { set cfg [::ceb::install] } -cleanup { ::ceb::uninstall $cfg } -body {
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows 0]] "" Monocles Alice@Example.com]]
        set a [t account inspect_conversations_backup -path $path]
        t account add -acc alice@example.com
        set b [t account inspect_conversations_backup -path $path]
        list [dict get $a app] [dict get $a jid] [dict get $a created] [dict get $a version] \
            [dict get $a exists] [dict get $b exists]
    } -result {Monocles alice@example.com 1764000000 2 0 1}

test cebimport-a-version-it-does-not-read-is-refused-by-name \
    {a file of version 3, or 0, is refused as VERSION naming the app, before any password} \
    -body {
        set p3 [::ceb::write [::ceb::seal 3 {[]}]]
        set p0 [::ceb::write [::ceb::seal 0 {[]}]]
        list [::ceb::errorcode { ::tacky_ceb inspect $p3 }] \
            [catch {::tacky_ceb read $p3 x} msg] $msg [::ceb::errorcode { ::tacky_ceb read $p0 x }]
    } -result {{TACKY CEB VERSION} 1 {a backup of version 3 (Conversations), which this does not read (it reads versions 1 and 2)} {TACKY CEB VERSION}}

test cebimport-a-wrong-password-is-said-not-crashed \
    {the GCM tag that does not verify under a wrong password is PASSWORD, with words for the user} \
    -body {
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows 0]]]]
        list [::ceb::errorcode { ::tacky_ceb read $path "wrong" }] \
            [catch {::tacky_ceb read $path "wrong"} msg] $msg
    } -result {{TACKY CEB PASSWORD} 1 {the password does not open this backup (or the file is damaged)}}

test cebimport-a-cut-file-is-truncated-or-fails-its-tag \
    {a file cut inside its header is TRUNCATED; one cut inside its ciphertext fails the GCM tag (PASSWORD, "or the file is damaged"); an empty one is TRUNCATED} \
    -body {
        set full [::ceb::seal 2 [::ceb::json [::ceb::rows 0]]]
        set out {}
        foreach n {3 10 40 61} {
            lappend out [::ceb::errorcode { ::tacky_ceb read [::ceb::write [string range $full 0 $n]] x }]
        }
        lappend out [::ceb::errorcode {
            ::tacky_ceb read [::ceb::write [string range $full 0 end-30]] $::ceb::PASSWORD
        }]
        lappend out [::ceb::errorcode { ::tacky_ceb read [::ceb::write ""] x }]
    } -result {{TACKY CEB TRUNCATED} {TACKY CEB TRUNCATED} {TACKY CEB TRUNCATED} {TACKY CEB TRUNCATED} {TACKY CEB PASSWORD} {TACKY CEB TRUNCATED}}

test cebimport-what-is-not-a-header-is-refused \
    {a first word no version is, a header naming no account, and a header string that is no text are FORMAT} \
    -body {
        set iv [string repeat a 12]; set salt [string repeat b 16]
        list \
            [::ceb::errorcode { ::tacky_ceb inspect [::ceb::write [string cat PK\x03\x04 [string repeat x 64]]] }] \
            [::ceb::errorcode { ::tacky_ceb inspect [::ceb::write [::ceb::header 2 C example.com 0 $iv $salt]] }] \
            [::ceb::errorcode { ::tacky_ceb inspect [::ceb::write [string cat [binary format I 2] \
                [binary format Su 2] \xc0\x80 [::ceb::utf a@b.c] [binary format W 0] $iv $salt]] }]
    } -result {{TACKY CEB FORMAT} {TACKY CEB FORMAT} {TACKY CEB FORMAT}}

# A backup whose content is written as it is made, never held whole:
# `produce` is called with a command prefix that takes the next piece of
# the JSON (or SQL) text, the pieces gzipped as they come and sealed.
proc ::ceb::sealStreamed {version produce} {
    variable PASSWORD
    variable ME
    set iv [tacky::crypto::random 12]
    set salt [tacky::crypto::random 16]
    set key [tacky::crypto::pbkdf2 sha-1 [encoding convertto utf-8 $PASSWORD] $salt 1024 16]
    set ::ceb::gz [zlib stream gzip]
    set ::ceb::zipped ""
    set ::ceb::plain 0
    {*}$produce [list apply {{piece} {
        set b [encoding convertto utf-8 $piece]
        incr ::ceb::plain [string length $b]
        $::ceb::gz put $b
        append ::ceb::zipped [$::ceb::gz get]
    }}]
    $::ceb::gz finalize
    append ::ceb::zipped [$::ceb::gz get]
    $::ceb::gz close
    set zipped $::ceb::zipped
    unset ::ceb::zipped ::ceb::gz
    string cat [header $version Conversations $ME 1764000000000 $iv $salt] \
        [tacky::crypto::aead_seal $key $iv "" $zipped]
}

# The process's peak resident memory (KiB), "" where /proc does not say.
proc ::ceb::peakKiB {} {
    if {[catch {open /proc/self/status} fh]} { return "" }
    set text [read $fh]
    close $fh
    if {[regexp -line {^VmHWM:\s+([0-9]+)} $text -> kib]} { return $kib }
    return ""
}

test cebimport-the-bounds-hold \
    {a file past MaxFile is refused before it is read, content inflating past MaxPlain is refused as it inflates with the bound in its words, a JSON row past MaxRow is refused} \
    -setup {
        set saved [lmap v {MaxFile MaxPlain MaxRow} { set ::tacky_ceb::$v }]
    } -cleanup {
        foreach v {MaxFile MaxPlain MaxRow} x $saved { set ::tacky_ceb::$v $x }
    } -body {
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows 0]]]]
        set ::tacky_ceb::MaxFile 100
        catch { ::tacky_ceb read $path $::ceb::PASSWORD } a opts
        set a [list [lrange [dict get $opts -errorcode] 0 2] $a]
        set ::tacky_ceb::MaxFile [lindex $saved 0]
        set bomb [::ceb::write [::ceb::seal 2 "\[[string repeat { } 3000000]\]"]]
        set ::tacky_ceb::MaxPlain [expr {2 * 1024 * 1024}]
        catch { ::tacky_ceb read $bomb $::ceb::PASSWORD } b opts
        set b [list [lrange [dict get $opts -errorcode] 0 2] $b]
        set ::tacky_ceb::MaxPlain [lindex $saved 1]
        set ::tacky_ceb::MaxRow 200
        set c [::ceb::errorcode { ::tacky_ceb read $path $::ceb::PASSWORD }]
        list $a $b $c
    } -result {{{TACKY CEB TOO_LARGE} {the backup file is larger than 100 bytes, the most this reads}} {{TACKY CEB TOO_LARGE} {the backup is larger than 2 MiB unpacked, the most this reads}} {TACKY CEB TOO_LARGE}}

test cebimport-a-zip-bomb-is-refused-by-its-ratio \
    {content that inflates past MaxRatio times its compressed bytes (beyond the floor) is refused as it inflates, whatever MaxPlain allows: 200 MiB of blanks packed into a fraction of a MiB} \
    -body {
        set bomb [::ceb::write [::ceb::sealStreamed 2 {apply {{put} {
            {*}$put "\["
            set blanks [string repeat " " [expr {1024 * 1024}]]
            for {set i 0} {$i < 200} {incr i} { {*}$put $blanks }
            {*}$put "\]"
        }}}]]
        set small [expr {[file size $bomb] < 1024 * 1024}]
        catch { ::tacky_ceb read $bomb $::ceb::PASSWORD } msg opts
        list $small [lrange [dict get $opts -errorcode] 0 2] $msg
    } -result {1 {TACKY CEB TOO_LARGE} {the backup unpacks to more than 100 times its size, which no backup does}}

test cebimport-rows-cut-anywhere-read-the-same \
    {the text is read a slice at a time: with slices of a few characters and a few compressed bytes, both versions' rows (strings, escapes, multi-byte characters and quotes cut at every place) read as they do whole} \
    -setup {
        set saved [list $::tacky_ceb::Slice $::tacky_ceb::Put]
    } -cleanup {
        lassign $saved ::tacky_ceb::Slice ::tacky_ceb::Put
    } -body {
        set body "пäß \U0001F600 \"q\" \\ 'it''s' ;) (,) \[x\]"
        set out {}
        foreach version {2 1} {
            set rows [concat {*}[lmap {t v} [::ceb::rows 0] {
                if {$t eq "messages" && [dict get $v uuid] eq "m3"} {
                    dict set v body $body
                    dict set v edited "x中y"
                }
                list $t $v
            }]]
            set text [expr {$version == 2 ? [::ceb::json $rows] : [::ceb::sql $rows]}]
            set path [::ceb::write [::ceb::seal $version $text]]
            lassign $saved ::tacky_ceb::Slice ::tacky_ceb::Put
            set whole [::tacky_ceb read $path $::ceb::PASSWORD]
            set same 1
            foreach slice {1 2 3 7} put {1 5 13 64} {
                set ::tacky_ceb::Slice $slice
                set ::tacky_ceb::Put $put
                if {[::tacky_ceb read $path $::ceb::PASSWORD] ne $whole} { set same 0 }
            }
            lappend out $same [expr {$body in [::ceb::bodies $whole $::ceb::ROMEO]}]
        }
        set out
    } -result {1 1 1 1}

test cebimport-a-backup-past-the-old-512-mib-reads \
    {a backup inflating to 600 MiB (10 000 messages, each with 60 KiB in a column the import does not read, part of it random so it packs as real history does) reads whole under the default bounds, its content never held whole: the process's peak grows by far less than the content} \
    -body {
        set path [::ceb::write [::ceb::sealStreamed 2 {apply {{put} {
            set head [::ceb::json [::ceb::rows 0]]
            {*}$put "[string range $head 0 end-1],"
            set fill [string repeat "lorem ipsum dolor sit amet " 2300]
            for {set i 0} {$i < 10000} {incr i} {
                set pad [string cat [binary encode base64 [tacky::crypto::random 768]] $fill]
                {*}$put [string cat "{\"table\":\"messages\",\"values\":{\"uuid\":\"f$i\",\"conversationUuid\":\"c-romeo\",\"counterpart\":\"romeo@montague.lit/garden\",\"body\":\"message $i \u00e4\",\"timeSent\":\"" [expr {1710000000000 + $i * 1000}] "\",\"encryption\":\"0\",\"status\":\"0\",\"type\":\"0\",\"read\":\"1\",\"deleted\":\"0\",\"errorMsg\":\"$pad\"}}" [expr {$i < 9999 ? "," : ""}]]
            }
            {*}$put "\]"
        }}}]]
        set plain $::ceb::plain
        set before [::ceb::peakKiB]
        set plan [::tacky_ceb read $path $::ceb::PASSWORD]
        set after [::ceb::peakKiB]
        if {$before ne ""} {
            puts "cebimport: [expr {$plain >> 20}] MiB inflated from [expr {[file size $path] >> 20}] MiB, the peak grew [expr {($after - $before) >> 10}] MiB"
        }
        set bodies [::ceb::bodies $plan $::ceb::ROMEO]
        list [expr {$plain > 600 * 1024 * 1024}] [expr {[file size $path] < $::tacky_ceb::MaxFile}] \
            [llength $bodies] [lindex $bodies end] \
            [expr {$before eq "" || $after - $before < 256 * 1024}]
    } -result [list 1 1 10004 "message 9999 \u00e4" 1]

test cebimport-json-that-is-not-rows-is-refused \
    {version 2: a table Conversations does not export, a column that is no identifier, a value that is an object, rows cut short, something after the array, and a row without its table are each refused} \
    -body {
        set acc [::ceb::json [::ceb::rows 0]]
        set out {}
        foreach content [list \
                {[{"table":"sqlite_master","values":{"a":"b"}}]} \
                {[{"table":"messages","values":{"a b":"c"}}]} \
                {[{"table":"messages","values":{"body":{"x":"y"}}}]} \
                {[{"table":"messages","values":{"body":["x"]}}]} \
                [string range $acc 0 end-20] \
                "$acc \[\]" \
                {[{"values":{"a":"b"}}]} \
                {{"table":"accounts"}}] {
            lappend out [lindex [::ceb::errorcode {
                ::tacky_ceb read [::ceb::write [::ceb::seal 2 $content]] $::ceb::PASSWORD
            }] 2]
        }
        set out
    } -result {FORMAT FORMAT FORMAT FORMAT TRUNCATED FORMAT FORMAT FORMAT}

test cebimport-sql-is-read-as-data-never-run \
    {version 1: a statement that is not an INSERT, an INSERT into a table not exported, a value that is an expression or a subquery, a row whose values do not match its columns, a Tcl substitution in a string -- each refused or kept as text, nothing evaluated; a message that is all digits, written bare however long (sixty of them), is its text} \
    -body {
        set acc [::ceb::sql [::ceb::rows 0]]
        set out {}
        foreach content [list \
                "${acc}DROP TABLE messages;\n" \
                "${acc}INSERT INTO sqlite_master(a) VALUES('x');\n" \
                "${acc}INSERT INTO messages(body) VALUES(1+1);\n" \
                "${acc}INSERT INTO messages(body) VALUES((SELECT 1));\n" \
                "${acc}INSERT INTO messages(body,uuid) VALUES('x');\n" \
                "${acc}INSERT INTO messages(body) VALUES('x'); DELETE FROM accounts;\n" \
                "${acc}INSERT INTO messages(body) VALUES('it''s" ] {
            lappend out [lindex [::ceb::errorcode {
                ::tacky_ceb read [::ceb::write [::ceb::seal 1 $content]] $::ceb::PASSWORD
            }] 2]
        }
        # A string with a Tcl substitution in it is text, and so is a
        # number Conversations wrote bare.
        set ::ceb::ran 0
        set content "${acc}INSERT INTO conversations(uuid,accountUuid,contactJid,mode) VALUES('c','acc-1','x@y.z',0);\n"
        append content "INSERT INTO messages(uuid,conversationUuid,counterpart,body,timeSent,encryption,status,type,read,deleted)\
            VALUES('m','c','x@y.z/r','\[set ::ceb::ran 1\] \$::ceb::ran',1700000000000,0,0,0,1,0),\
            ('n','c','x@y.z/r',0123,1700000001000,0,0,0,1,0),\
            ('o','c','x@y.z/r',[string repeat 1234567890 6],1700000002000,0,0,0,1,0);\n"
        set plan [::tacky_ceb read [::ceb::write [::ceb::seal 1 $content]] $::ceb::PASSWORD]
        lappend out $::ceb::ran [::ceb::bodies $plan x@y.z]
    } -result [list FORMAT FORMAT FORMAT FORMAT FORMAT FORMAT TRUNCATED 0 \
        [list {[set ::ceb::ran 1] $::ceb::ran} 0123 [string repeat 1234567890 6]]]

test cebimport-the-account-row-must-be-the-header-s \
    {an account row of another JID than the header's, one whose password is not the one that opened the file, and a file with no account row are ACCOUNT} \
    -body {
        set rows [::ceb::rows 0]
        set other [lreplace $rows 1 1 [dict replace [lindex $rows 1] username mallory]]
        set pw [lreplace $rows 1 1 [dict replace [lindex $rows 1] password other]]
        set none [lrange $rows 2 end]
        lmap r [list $other $pw $none] {
            ::ceb::errorcode { ::tacky_ceb read [::ceb::write [::ceb::seal 2 [::ceb::json $r]]] $::ceb::PASSWORD }
        }
    } -result {{TACKY CEB ACCOUNT} {TACKY CEB ACCOUNT} {TACKY CEB ACCOUNT}}

# ---- importing -----------------------------------------------------------------

foreach version {2 1} {
    test cebimport-v$version-makes-the-account-with-its-history \
        "version $version: a new account is made with the backup's password, its 1:1 and room messages stored as the client stores them (ours and theirs, ids, a file by its url, OMEMO marked), the rest counted as skipped, the read point set, <ConversationsImported> emitted" \
        -setup { set cfg [::ceb::install] } -cleanup { ::ceb::uninstall $cfg } -body {
            set ::R ""
            set rows [::ceb::rows 0]
            set content [expr {$version == 2 ? [::ceb::json $rows] : [::ceb::sql $rows]}]
            set path [::ceb::write [::ceb::seal $version $content]]
            set r [t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0]
            set acc [t account get -acc alice@example.com]
            set ms [list [t client alice@example.com] message messagestore]
            list [dict get $r created] [dict get $r messages] [dict get $r chats] [dict get $r skipped] \
                [dict get $r omemo] [dict get $acc password] [dict get $acc enabled] \
                [::ceb::stored] \
                [dict get [{*}$ms ownRead romeo@montague.lit] read_ts] \
                [lsearch -inline -index 1 $::ceb::events <ConversationsImported>]
        } -result [list 1 6 2 6 none $::ceb::PASSWORD 0 \
            [list romeo@montague.lit romeo@montague.lit "first, it's here" 0 sid-1 omemo \
                  romeo@montague.lit alice@example.com "a reply" 1 sid-2 omemo \
                  romeo@montague.lit romeo@montague.lit "two\nlines, 'quoted'" 0 sid-3 {} \
                  romeo@montague.lit romeo@montague.lit https://up.example.com/x/cat.jpg 0 sid-4 {} \
                  room@conference.example.com?join room@conference.example.com/romeo "in the room" 0 room-sid-10 {} \
                  room@conference.example.com?join room@conference.example.com/alice "me in the room" 1 room-sid-11 {}] \
            1700000001000999 \
            {account <ConversationsImported> -acc alice@example.com -messages 6 -chats 2 -omemo none -device 0}]
}

test cebimport-a-host-set-by-hand-comes-with-its-port-and-its-tls \
    {an account Conversations dialled at a host named by hand is made with that host: on 5223 or 443 with TLS from the first byte, as Conversations dials those ports (Resolver.useDirectTls), on another port with it and STARTTLS, on 5222 with the host alone; a port without a host is the lookup's, as there} \
    -setup { set cfg [::ceb::install] } -cleanup { ::ceb::uninstall $cfg } -body {
        set ::R ""
        set out {}
        foreach {host port} {xmpp.example.org 5223 xmpp.example.org 443 xmpp.example.org 5280 xmpp.example.org 5222 "" 5223} {
            set rows [::ceb::rows 0]
            set rows [lreplace $rows 1 1 [dict replace [lindex $rows 1] hostname $host port $port]]
            set path [::ceb::write [::ceb::seal 2 [::ceb::json $rows]]]
            t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0
            set acc [t account get -acc alice@example.com]
            lappend out [list [dict get $acc host] [dict get $acc port] [dict get $acc tls]]
            t account remove -acc alice@example.com
        }
        set out
    } -result {{xmpp.example.org 5223 direct} {xmpp.example.org 443 direct} {xmpp.example.org 5280 {}} {xmpp.example.org {} {}} {{} {} {}}}

test cebimport-a-file-is-its-url-and-its-size \
    {a file message keeps its url as an attachment the client can fetch, with the size and dimensions Conversations had, and no file} \
    -setup { set cfg [::ceb::install] } -cleanup { ::ceb::uninstall $cfg } -body {
        set ::R ""
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows 0]]]]
        t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0
        set db [[[t client alice@example.com] store] db]
        set atts [$db onecolumn {SELECT attachments FROM chat_message WHERE server_id='sid-4'}]
        set a [lindex $atts 0]
        list [llength $atts] [dict get $a url] [dict get $a size] [dict get $a width] [dict get $a height] \
            [dict get $a path] [$db onecolumn {SELECT media FROM chat_message WHERE server_id='sid-4'}]
    } -result {1 https://up.example.com/x/cat.jpg 12345 800 600 {} image}

test cebimport-a-second-import-adds-nothing-twice \
    {importing the same backup again into the account adds no message twice (each found by its ids) and keeps the OMEMO identity the account has from the first} \
    -setup { set cfg [::ceb::install]; ::ceb::devices } -cleanup { ::ceb::uninstall $cfg } -body {
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows]]]]
        set a [t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0]
        set b [t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0]
        list [dict get $a messages] [dict get $a omemo] [dict get $b messages] [dict get $b duplicates] \
            [dict get $b omemo] [dict get $b created] [llength [::ceb::stored]]
    } -result {6 imported 0 6 kept 0 36}

test cebimport-a-mux-channel-s-mode-is-not-moved \
    {since 1.5.0-beta1: a backup read into an account here leaves a MUX channel's kept mode: one known as encrypted takes no claim that it is clear, its history in the clear or not; a fresh account learns it anew} \
    -setup { set cfg [::ceb::install]; ::ceb::devices } -cleanup { ::ceb::uninstall $cfg } -body {
        t account add -acc alice@example.com -password $::ceb::PASSWORD
        set lobby hall@[jid domain $::ceb::ROOM]
        set cl [t client alice@example.com]
        $cl mux KeepChannel $::ceb::ROOM [dict create room $lobby kind text]
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows]]]]
        t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0 -replace_omemo 1
        set cl [t client alice@example.com]
        set r [list [expr {"in the room" in [::ceb::stored]}] \
            [[$cl store] module_get_text [$cl account_id] mux_mode [list $::ceb::ROOM]]]
        # As at the next start: read from the store.
        set m [tacky_mux create %AUTO% -client $cl]
        $m KeepChannel $::ceb::ROOM [dict create room $lobby kind text requires https://ns.another.im/mux/clear/0]
        lappend r [$m MustEncrypt $::ceb::ROOM] [$m IsClearChannel $::ceb::ROOM]
        $m destroy
        set r
    } -result {1 encrypted 1 0}

test cebimport-an-other-identity-here-is-not-replaced-unasked \
    {an account here with an OMEMO identity of another device: the import is refused OMEMO_CONFLICT and changes nothing; with -replace_omemo 1 the backup's device replaces it} \
    -setup { set cfg [::ceb::install]; ::ceb::devices } -cleanup { ::ceb::uninstall $cfg } -body {
        t account add -acc alice@example.com -password other
        set cl [t client alice@example.com]
        set keys [tacky::omemo::ratchet store new]
        [$cl store] commit [list \
            [::tacky::core::storage::op_module_put [$cl account_id] omemo ratchet \
                [tacky::omemo::ratchet store to_bytes $keys]] \
            [::tacky::core::storage::op_module_put_text [$cl account_id] omemo own {device 77 rotated 0}]]
        tacky::omemo::ratchet store free $keys
        $cl omemo reloadIdentity
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows]]]]
        set refused [::ceb::errorcode {
            t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0
        }]
        set before [list [llength [::ceb::stored]] [$cl omemo device_id]]
        set r [t account import_conversations_backup -path $path -password $::ceb::PASSWORD \
            -enable 0 -replace_omemo 1]
        list $refused $before [dict get $r omemo] [dict get $r device] [$cl omemo device_id] \
            [expr {[$cl omemo own_fingerprint] eq [$::D fingerprint]}] \
            [dict get [t account get -acc alice@example.com] password]
    } -result {{TACKY CEB OMEMO_CONFLICT} {0 77} replaced 1111 1111 1 other}

# An account here with an OMEMO identity of its own (device 77), a peer
# device pinned to another key than the backup's and refused, a session with
# it, and a refusal waiting for a device's key: what -omemo keep must leave
# byte for byte.
proc ::ceb::identityHere {} {
    t account add -acc alice@example.com -password other
    set cl [t client alice@example.com]
    set acc [$cl account_id]
    set keys [tacky::omemo::ratchet store new]
    [$cl store] commit [list \
        [::tacky::core::storage::op_module_put $acc omemo ratchet \
            [tacky::omemo::ratchet store to_bytes $keys]] \
        [::tacky::core::storage::op_module_put_text $acc omemo own {device 77 rotated 0}] \
        [::tacky::core::storage::op_module_put_text $acc omemo device/romeo@montague.lit/4242 \
            [dict create key 05[string repeat ab 32] trust untrusted new_key "" proven {legacy} \
                first_seen 1 last_active 1]] \
        [::tacky::core::storage::op_module_put $acc omemo session/legacy/romeo@montague.lit/4242 \
            [string repeat \x01 40]] \
        [::tacky::core::storage::op_module_put_text $acc omemo pending/carol@example.net/5555 untrusted]]
    tacky::omemo::ratchet store free $keys
    $cl omemo reloadIdentity
    return $cl
}

# Every OMEMO row of the account, sorted, as stored.
proc ::ceb::omemoRows {cl} {
    set out {}
    foreach {k v} [[$cl store] module_prefix [$cl account_id] omemo] { lappend out [list $k $v] }
    lsort -index 0 $out
}

foreach version {2 1} {
    test cebimport-v$version-keep-imports-the-messages-and-leaves-every-omemo-row-here \
        "version $version: with -omemo keep over another identity here the messages and chats come in (those that came under OMEMO readable, as Conversations kept them, and marked OMEMO) and every OMEMO row here -- the identity, the device id, the pre-keys, a peer's pinned key and refusal, a session, a pending refusal -- is byte for byte as it was: nothing of the backup's device, sessions or trust; the reply and <ConversationsImported> say kept, device 0" \
        -setup { set cfg [::ceb::install]; ::ceb::devices } -cleanup { ::ceb::uninstall $cfg } -body {
            set cl [::ceb::identityHere]
            set fp [$cl omemo own_fingerprint]
            set before [::ceb::omemoRows $cl]
            set rows [::ceb::rows]
            set content [expr {$version == 2 ? [::ceb::json $rows] : [::ceb::sql $rows]}]
            set path [::ceb::write [::ceb::seal $version $content]]
            set r [t account import_conversations_backup -path $path -password $::ceb::PASSWORD \
                -enable 0 -omemo keep]
            list [expr {[::ceb::omemoRows $cl] eq $before}] [llength $before] \
                [$cl omemo device_id] [expr {[$cl omemo own_fingerprint] eq $fp}] \
                [$cl omemo trustOf romeo@montague.lit 4242] \
                [dict get $r omemo] [dict get $r device] [dict get $r sessions] [dict get $r devices] \
                [dict get $r messages] [dict get $r chats] \
                [lmap {chat from body own sid enc} [::ceb::stored] { if {$enc ne "omemo"} continue; list $body $enc }] \
                [lsearch -inline -index 1 $::ceb::events <ConversationsImported>]
        } -result [list 1 5 77 1 untrusted kept 0 0 0 6 2 \
            {{{first, it's here} omemo} {{a reply} omemo}} \
            {account <ConversationsImported> -acc alice@example.com -messages 6 -chats 2 -omemo kept -device 0}]
}

test cebimport-keep-where-no-identity-is-here-takes-none-of-the-backup-s \
    {-omemo keep into an account made by the import, or one here with no OMEMO identity, writes no OMEMO row at all and says left_out; a backup with no OMEMO says none} \
    -setup { set cfg [::ceb::install]; ::ceb::devices } -cleanup { ::ceb::uninstall $cfg } -body {
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows]]]]
        set a [t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0 -omemo keep]
        set cl [t client alice@example.com]
        set rowsA [llength [::ceb::omemoRows $cl]]
        t account remove -acc alice@example.com
        t account add -acc alice@example.com -password other
        set b [t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0 -omemo keep]
        set rowsB [llength [::ceb::omemoRows [t client alice@example.com]]]
        t account remove -acc alice@example.com
        set plain [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows 0]]]]
        set c [t account import_conversations_backup -path $plain -password $::ceb::PASSWORD -enable 0 -omemo keep]
        list [dict get $a omemo] [dict get $a device] [dict get $a messages] $rowsA \
            [dict get $b omemo] $rowsB [dict get $c omemo]
    } -result {left_out 0 6 0 left_out 0 none}

test cebimport-omemo-replace-is-replace-omemo-by-its-new-name \
    {-omemo replace over another identity here replaces it as -replace_omemo 1 does and says replaced; with nothing said the import is still refused OMEMO_CONFLICT, and so it is with -replace_omemo 0} \
    -setup { set cfg [::ceb::install]; ::ceb::devices } -cleanup { ::ceb::uninstall $cfg } -body {
        set cl [::ceb::identityHere]
        set before [::ceb::omemoRows $cl]
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows]]]]
        set refused [list \
            [::ceb::errorcode { t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0 }] \
            [::ceb::errorcode { t account import_conversations_backup -path $path -password $::ceb::PASSWORD \
                -enable 0 -replace_omemo 0 }]]
        set unchanged [expr {[::ceb::omemoRows $cl] eq $before && [llength [::ceb::stored]] == 0}]
        set r [t account import_conversations_backup -path $path -password $::ceb::PASSWORD \
            -enable 0 -omemo replace -replace_omemo 1]
        list $refused $unchanged [dict get $r omemo] [dict get $r device] [$cl omemo device_id] \
            [expr {[$cl omemo own_fingerprint] eq [$::D fingerprint]}] \
            [lsearch -inline -index 1 $::ceb::events <ConversationsImported>]
    } -result {{{TACKY CEB OMEMO_CONFLICT} {TACKY CEB OMEMO_CONFLICT}} 1 replaced 1111 1111 1 {account <ConversationsImported> -acc alice@example.com -messages 6 -chats 2 -omemo replaced -device 1111}}

test cebimport-contradicting-omemo-choices-are-refused-before-anything \
    {-omemo keep with -replace_omemo 1, -omemo replace with -replace_omemo 0, an -omemo neither keep nor replace, and a -replace_omemo that is no boolean are each refused before the file is read or anything here changes} \
    -setup { set cfg [::ceb::install]; ::ceb::devices } -cleanup { ::ceb::uninstall $cfg } -body {
        set cl [::ceb::identityHere]
        set before [::ceb::omemoRows $cl]
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows]]]]
        set out {}
        foreach extra {{-omemo keep -replace_omemo 1} {-omemo replace -replace_omemo 0} {-omemo merge} {-replace_omemo maybe}} {
            lappend out [list [catch {
                t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0 {*}$extra
            } msg] $msg]
        }
        lappend out [expr {[::ceb::omemoRows $cl] eq $before}] [llength [::ceb::stored]] \
            [llength [lsearch -all -index 1 $::ceb::events <ConversationsImportProgress>]]
    } -result {{1 {-omemo keep and -replace_omemo 1 contradict each other}} {1 {-omemo replace and -replace_omemo 0 contradict each other}} {1 {-omemo must be keep or replace, not "merge"}} {1 {-replace_omemo must be 0 or 1, not "maybe"}} 1 0 0}

test cebimport-inspect-names-the-omemo-device-here \
    {inspect_conversations_backup says omemo_device: 0 for an account not here, 0 for one here with no OMEMO identity, its device id for one that has one} \
    -setup { set cfg [::ceb::install]; ::ceb::devices } -cleanup { ::ceb::uninstall $cfg } -body {
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows]]]]
        set a [t account inspect_conversations_backup -path $path]
        t account add -acc alice@example.com -password other
        set b [t account inspect_conversations_backup -path $path]
        t account remove -acc alice@example.com
        ::ceb::identityHere
        set c [t account inspect_conversations_backup -path $path]
        lmap i [list $a $b $c] { list [dict get $i exists] [dict get $i omemo_device] }
    } -result {{0 0} {1 0} {1 77}}

test cebimport-omemo-rows-are-the-device-s \
    {the import writes the device's identity and pre-keys as one ratchet record (a pre-key whose id a signed pre-key has left out), our device id and the signed pre-key's age, romeo's session, and his device row with its key and the trust the user gave it; carol's identity, with no session to bind it to a device, is counted} \
    -setup { set cfg [::ceb::install]; ::ceb::devices } -cleanup { ::ceb::uninstall $cfg } -body {
        # A one-time pre-key numbered as the signed one: tacky-omemo counts
        # both with one counter, so it cannot come.
        set sec [tacky::crypto::random 32]
        set extra [list prekeys [list account acc-1 id 1 \
            key [::ceb::b64 [string cat [::ceb::pbu 1 1] [::ceb::pbb 2 [::ceb::pub $sec]] [::ceb::pbb 3 $sec]]]]]
        set plan [::tacky_ceb read [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows 1 $extra]]]] $::ceb::PASSWORD]
        set o [dict get $plan omemo]
        set r [t account import_conversations_backup -path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows]]]] \
            -password $::ceb::PASSWORD -enable 0]
        set cl [t client alice@example.com]
        set st [$cl store]
        set acc [$cl account_id]
        set row [encoding convertfrom utf-8 [$st module_get $acc omemo device/romeo@montague.lit/4242]]
        list [dict get $o dropped_prekeys] [dict get $o unbound] [dict get $o rotated] \
            [dict get $r sessions] [dict get $r devices] \
            [dict get [$st module_get_text $acc omemo own] device] \
            [expr {[$st module_get $acc omemo session/legacy/romeo@montague.lit/4242] ne ""}] \
            [dict get $row trust] [expr {[dict get $row key] eq [$::R fingerprint]}] [dict get $row proven] \
            [$cl omemo trustOf romeo@montague.lit 4242]
    } -result {1 1 1764000000 1 1 1111 1 trusted 1 legacy trusted}

test cebimport-an-own-device-trusted-in-the-backup-comes-in-undecided \
    {another device of the account that the backup marks TRUSTED (which Conversations' blind trust writes as well as the user) comes in undecided, since a trusted own device counts as verified here; one it marks VERIFIED comes in trusted} \
    -setup { set cfg [::ceb::install]; ::ceb::devices } -cleanup {
        foreach v {::O1 ::O2} { if {[info exists $v]} { catch {[set $v] destroy}; unset $v } }
        ::ceb::uninstall $cfg
    } -body {
        set extra {}
        foreach {v dev trust} {::O1 2222 TRUSTED ::O2 3333 VERIFIED} {
            set $v [omemo_peer $::ceb::ME $dev]
            [set $v] set_device_list $::ceb::ME legacy [list $::ceb::DEVICE]
            [set $v] set_bundle $::ceb::ME $::ceb::DEVICE [$::D bundle legacy]
            set enc [dict get [[set $v] encrypt legacy [list $::ceb::ME] [encoding convertto utf-8 hello]] enc]
            if {[dict get [$::D decrypt $::ceb::ME $enc] status] ne "ok"} { error "no session with $dev" }
            set idPub [lindex [dict get [::ceb::deviceKeys $::D] identity] 0]
            lappend extra sessions [list account acc-1 name $::ceb::ME device_id $dev \
                key [::ceb::b64 [::ceb::sessionRecord [$::D session_bytes $::ceb::ME $dev] $idPub $::ceb::DEVICE $dev]]]
            set k \x05[binary decode hex [[set $v] fingerprint]]
            lappend extra identities [list account acc-1 name $::ceb::ME ownkey 0 \
                fingerprint [binary encode hex $k] certificate $::ceb::NULL trust $trust active 1 \
                last_activation 1764000000000 key [::ceb::b64 $k] trusted 0]
        }
        set plan [::tacky_ceb read [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows 1 $extra]]]] $::ceb::PASSWORD]
        lmap d [lsort -index 1 [dict get [dict get $plan omemo] devices]] {
            lassign $d jid dev row
            list $jid $dev [dict get $row trust] [dict getdef $row blind 0]
        }
    } -result {{alice@example.com 2222 undecided 0} {alice@example.com 3333 trusted 0} {romeo@montague.lit 4242 trusted 0}}

test cebimport-a-device-refused-here-is-not-trusted-by-the-backup \
    {a peer device the user refused here keeps that word though the backup has it VERIFIED: a compromised row under an identity the import replaces, an untrusted row of an account with no identity yet (a restored one, where no -replace_omemo is asked), and a refusal still waiting for the device's key (pending/), which becomes the row's; the session and the key come all the same} \
    -setup { set cfg [::ceb::install]; ::ceb::devices } -cleanup { ::ceb::uninstall $cfg } -body {
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows]]]]
        set key device/romeo@montague.lit/4242
        set out {}
        foreach {case replace} {compromised 1 untrusted 0 pending 0} {
            t account add -acc alice@example.com -password other
            set cl [t client alice@example.com]
            set st [$cl store]
            set acc [$cl account_id]
            set ops {}
            if {$case eq "pending"} {
                lappend ops [::tacky::core::storage::op_module_put_text $acc omemo \
                    pending/romeo@montague.lit/4242 untrusted]
            } else {
                lappend ops [::tacky::core::storage::op_module_put_text $acc omemo $key \
                    [dict create key [$::R fingerprint] trust $case new_key "" proven {legacy} \
                        first_seen 1 last_active 1]]
            }
            if {$replace} {
                set keys [tacky::omemo::ratchet store new]
                lappend ops [::tacky::core::storage::op_module_put $acc omemo ratchet \
                        [tacky::omemo::ratchet store to_bytes $keys]] \
                    [::tacky::core::storage::op_module_put_text $acc omemo own {device 77 rotated 0}]
                tacky::omemo::ratchet store free $keys
            }
            $st commit $ops
            $cl omemo reloadIdentity
            set r [t account import_conversations_backup -path $path -password $::ceb::PASSWORD \
                -enable 0 -replace_omemo $replace]
            set row [$st module_get_text $acc omemo $key]
            lappend out [list [dict get $r omemo] [dict get $row trust] [dict exists $row blind] \
                [expr {[dict get $row key] eq [$::R fingerprint]}] \
                [expr {[$st module_get $acc omemo session/legacy/romeo@montague.lit/4242] ne ""}] \
                [$st module_get_text $acc omemo pending/romeo@montague.lit/4242]]
            t account remove -acc alice@example.com
        }
        set out
    } -result {{replaced compromised 0 1 1 {}} {imported untrusted 0 1 1 {}} {imported untrusted 0 1 1 {}}}

test cebimport-a-key-pinned-here-is-not-replaced-by-the-backup \
    {a peer device pinned here to another identity key than the backup's keeps its pin and the user's trust though the backup has it VERIFIED: the backup's key is recorded as new_key (an undecided row becomes compromised, as a key change does) and the backup's session with it is left out; a row with the same key keeps its OMEMO 2 key, the protocols that proved it and its earlier first sighting} \
    -setup { set cfg [::ceb::install]; ::ceb::devices } -cleanup { ::ceb::uninstall $cfg } -body {
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows]]]]
        set key device/romeo@montague.lit/4242
        set other 05[binary encode hex [tacky::crypto::random 32]]
        set out {}
        foreach {case pin trust} [list other $other trusted undecided $other undecided same [$::R fingerprint] trusted] {
            t account add -acc alice@example.com -password other
            set cl [t client alice@example.com]
            set st [$cl store]
            set acc [$cl account_id]
            $st commit [list [::tacky::core::storage::op_module_put_text $acc omemo $key \
                [dict create key $pin trust $trust new_key "" proven {legacy 2} key_v2 abcd \
                    first_seen 5 last_active 5]]]
            $cl omemo reloadIdentity
            set r [t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0]
            set row [$st module_get_text $acc omemo $key]
            lappend out [list $case [dict get $r omemo] [dict get $row trust] \
                [expr {[dict get $row key] eq $pin}] \
                [expr {[dict get $row new_key] eq ($case eq "same" ? "" : [$::R fingerprint])}] \
                [dict getdef $row key_v2 ""] [lsort [dict get $row proven]] [dict get $row first_seen] \
                [expr {[$st module_get $acc omemo session/legacy/romeo@montague.lit/4242] ne ""}]]
            t account remove -acc alice@example.com
        }
        set out
    } -result {{other imported trusted 1 1 abcd {2 legacy} 5 0} {undecided imported compromised 1 1 abcd {2 legacy} 5 0} {same imported trusted 1 1 abcd {2 legacy} 5 1}}

test cebimport-omemo-key-material-that-does-not-hold-is-refused \
    {an identity whose private key is not its public key's, a signed pre-key whose signature is not the identity's, and an identity that is no base64 refuse the import as OMEMO, before anything is written} \
    -setup { set cfg [::ceb::install]; ::ceb::devices } -cleanup { ::ceb::uninstall $cfg } -body {
        set rows [::ceb::rows]
        set out {}
        set i [lsearch -exact $rows identities]
        set own [lindex $rows $i+1]
        set f [::ceb::fields [::tacky_ceb::UnB64 [dict get $own key] x]]
        set bad [string cat [::ceb::pbb 1 [::ceb::pub [tacky::crypto::random 32]]] [::ceb::pbb 2 [::ceb::f1 $f 2]]]
        lappend out [::ceb::errorcode {
            ::tacky_ceb read [::ceb::write [::ceb::seal 2 [::ceb::json \
                [lreplace $rows $i+1 $i+1 [dict replace $own key [::ceb::b64 $bad]]]]]] $::ceb::PASSWORD
        }]
        set j [lsearch -exact $rows signed_prekeys]
        set spk [lindex $rows $j+1]
        set g [::ceb::fields [::tacky_ceb::UnB64 [dict get $spk key] x]]
        set forged [string cat [::ceb::pbu 1 [::ceb::f1 $g 1]] [::ceb::pbb 2 [::ceb::f1 $g 2]] \
            [::ceb::pbb 3 [::ceb::f1 $g 3]] [::ceb::pbb 4 [tacky::crypto::random 64]]]
        lappend out [::ceb::errorcode {
            ::tacky_ceb read [::ceb::write [::ceb::seal 2 [::ceb::json \
                [lreplace $rows $j+1 $j+1 [dict replace $spk key [::ceb::b64 $forged]]]]]] $::ceb::PASSWORD
        }]
        lappend out [::ceb::errorcode {
            ::tacky_ceb read [::ceb::write [::ceb::seal 2 [::ceb::json \
                [lreplace $rows $i+1 $i+1 [dict replace $own key "not*base64"]]]]] $::ceb::PASSWORD
        }]
        lappend out [t account exists -acc alice@example.com]
    } -result {{TACKY CEB OMEMO} {TACKY CEB OMEMO} {TACKY CEB OMEMO} 0}

# ---- the device goes on: OMEMO end to end -------------------------------------------

# The account's OMEMO module over the harness (omemo_harness.tcl), the
# backup's device written into its store as the import writes it.
proc ::ceb::importedClient {} {
    variable ME
    omemo_fake_server create ::srv
    omemo_test_client create ::c -jid $ME/tacky
    set plan [::tacky_ceb read [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows]]]] $::ceb::PASSWORD]
    ::tacky_ceb::WriteOmemo ::c [dict get $plan omemo]
}
proc ::ceb::settle {} {
    for {set i 0} {$i < 12} {incr i} {
        update
        if {[srv answer c $::ceb::ME] == 0} {
            update
            if {[srv answer c $::ceb::ME] == 0} return
        }
    }
}
proc ::ceb::offers {peer} {
    srv put [$peer account_jid] [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy [list [$peer device_id]]]
    srv put [$peer account_jid] [::xmpp::client::omemo::bundlesNode legacy [$peer device_id]] current \
        [::xmpp::client::omemo::bundleToNode [$peer bundle legacy]]
}
proc ::ceb::sends {peer text} {
    set r [$peer encrypt legacy [list $::ceb::ME] [encoding convertto utf-8 $text]]
    j message -from [$peer account_jid]/res -to $::ceb::ME/tacky -type chat -id m[incr ::ceb::seq] {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
    }
}
proc ::ceb::bodies {} { lmap s [c delivered] { xsearch $s body -get body } }
proc ::ceb::cleanupOmemo {} {
    catch {c destroy}
    catch {srv destroy}
    foreach v {::D ::R ::C} {
        if {[info exists $v] && [set $v] ne ""} { catch {[set $v] destroy} }
        unset -nocomplain $v
    }
}

test cebimport-omemo-a-session-under-way-goes-on-both-ways \
    {romeo, whose session with the Conversations device was acknowledged both ways, writes after the move and the device here reads it on that session (no key exchange); the device here writes to romeo and he reads it on the same session} \
    -setup { ::ceb::devices; ::ceb::importedClient } -cleanup { ::ceb::cleanupOmemo } -body {
        c ready
        ::ceb::settle
        c feed [::ceb::sends $::R "after the move"]
        set read [::ceb::bodies]
        ::ceb::offers $::R
        set node ""
        for {set i 0} {$i < 4} {incr i} {
            if {![catch {c omemo encrypt $::ceb::ROMEO "from the new home"} node]} break
            ::ceb::settle
        }
        set enc [::xmpp::client::omemo::encFromNode $node]
        set kex [lmap k [dict get $enc keys] { dict get $k kex }]
        set d [$::R decrypt $::ceb::ME $enc]
        list $read $kex [dict get $d status] [encoding convertfrom utf-8 [dict get $d plaintext]]
    } -result {{{after the move}} 0 ok {from the new home}}

test cebimport-omemo-a-bundle-fetched-before-the-move-opens-here \
    {carol, who fetched the Conversations device's bundle before the move, starts a session from it after: the device here opens her key exchange with the identity, signed pre-key and one-time pre-key the backup brought, though the first connect rotated that signed pre-key (it was a year old) and kept it as the previous one} \
    -setup { ::ceb::devices; ::ceb::importedClient } -cleanup { ::ceb::cleanupOmemo } -body {
        c ready
        ::ceb::settle
        c feed [::ceb::sends $::C "hello from before"]
        ::ceb::bodies
    } -result {{hello from before}}

test cebimport-omemo-the-device-is-published-under-its-id \
    {at the first connect the device here publishes itself under the backup's device id: its 0.3 bundle with the backup's identity key and signed pre-key (one made recently, not rotated yet), and the id on its device list} \
    -setup {
        set ::ceb::SpkStamp [tacky::clock milliseconds]
        ::ceb::devices; ::ceb::importedClient
    } -cleanup { ::ceb::cleanupOmemo; set ::ceb::SpkStamp 1764000000000 } -body {
        c ready
        ::ceb::settle
        set b [::xmpp::client::omemo::bundleFromNode \
            [srv item $::ceb::ME [::xmpp::client::omemo::bundlesNode legacy 1111] current] legacy]
        set list [srv item $::ceb::ME [::xmpp::client::omemo::devicesNode legacy] current]
        list [c omemo device_id] \
            [expr {[::xmpp::client::omemo::raw [dict get $b identity_key]] eq [binary decode hex [$::D fingerprint]]}] \
            [dict get $b signed_pre_key_id] \
            [expr {1111 in [::xmpp::client::omemo::deviceListFromNode $list]}]
    } -result {1111 1 1 1}

test cebimport-nothing-secret-is-logged \
    {an import logs what it did in counts: never the password, a body, or a key of the device (its identity, as hex or base64), at any level, a wrong password's attempt included} \
    -setup { set cfg [::ceb::install]; ::ceb::devices } -cleanup { ::ceb::uninstall $cfg } -body {
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows]]]]
        set lines {}
        set old [list [jlog cget -logproc] [jlog cget -defaultlevel]]
        jlog configure -defaultlevel debug -logproc [list apply {{r} {
            lappend ::ceb::lines [dict get $r -text]
        }}]
        set ::ceb::lines {}
        try {
            catch {t account import_conversations_backup -path $path -password wrong -enable 0}
            t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0
        } finally {
            jlog configure -logproc [lindex $old 0] -defaultlevel [lindex $old 1]
        }
        set k [::ceb::deviceKeys $::D]
        lassign [dict get $k identity] idPub idSec
        set secrets [list $::ceb::PASSWORD "first, it's here" "a reply" "in the room" \
            [binary encode hex $idSec] [binary encode base64 $idSec] [string range [binary encode base64 $idSec] 0 20]]
        list [expr {[llength $::ceb::lines] > 0}] \
            [lmap s $secrets { expr {[string first $s [join $::ceb::lines \n]] >= 0} }]
    } -result {1 {0 0 0 0 0 0 0}}

# ---- progress, and the event loop kept turning ----------------------------------

# The progress events emitted: {phase done total} each.
proc ::ceb::progress {} {
    lmap e $::ceb::events {
        if {[lindex $e 1] ne "<ConversationsImportProgress>"} continue
        set a [lrange $e 2 end]
        list [dict get $a -phase] [dict get $a -done] [dict get $a -total]
    }
}

# Whether $events go through the phases in order, each's done never down
# nor past its total.
proc ::ceb::sane {events} {
    set order {decrypt read omemo accounts messages finishing}
    set at -1
    set last ""
    foreach e $events {
        lassign $e phase done total
        set i [lsearch -exact $order $phase]
        if {$i < $at} { return "phase $phase after [lindex $order $at]" }
        if {$i > $at} { set at $i; set last -1 }
        if {$done < $last} { return "$phase went back from $last to $done" }
        if {$total > 0 && $done > $total} { return "$phase: $done past $total" }
        set last $done
    }
    return ok
}

test cebimport-progress-goes-through-the-phases-in-order \
    {an import tells <ConversationsImportProgress> for each phase in order (decrypt, read, omemo, accounts, messages, finishing), naming the account and the file, done never going back or past total, the messages ending at all the backup had to store} \
    -setup {
        set cfg [::ceb::install]; ::ceb::devices
        set ::tacky_ceb::ProgressMs 0
    } -cleanup {
        set ::tacky_ceb::ProgressMs 250
        ::ceb::uninstall $cfg
    } -body {
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows]]]]
        t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0
        set p [::ceb::progress]
        set first [lsearch -inline -index 1 $::ceb::events <ConversationsImportProgress>]
        set phases [lsort -unique -command {apply {{a b} {
            expr {[lsearch {decrypt read omemo accounts messages finishing} $a] -
                  [lsearch {decrypt read omemo accounts messages finishing} $b]}}}} [lmap e $p { lindex $e 0 }]]
        set msgs [lmap e $p { if {[lindex $e 0] ne "messages"} continue; set e }]
        set reads [lmap e $p { if {[lindex $e 0] ne "read"} continue; set e }]
        list $phases [::ceb::sane $p] [dict get [lrange $first 2 end] -acc] \
            [expr {[dict get [lrange $first 2 end] -path] eq $path}] \
            [lindex $msgs end] [expr {[llength $reads] > 2}] \
            [expr {[lindex $reads end 1] == [lindex $reads end 2]}]
    } -result {{decrypt read omemo accounts messages finishing} ok alice@example.com 1 {messages 6 6} 1 1}

test cebimport-progress-is-throttled \
    {within a phase progress is told at most every ProgressMs: at its default a small backup tells little more than each phase once} \
    -setup { set cfg [::ceb::install]; ::ceb::devices } -cleanup { ::ceb::uninstall $cfg } -body {
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows]]]]
        t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0
        expr {[llength [::ceb::progress]] <= 12}
    } -result 1

test cebimport-the-loop-turns-while-an-import-runs \
    {with -command the import is a job: the call returns at once, a timer set after it fires before the import answers, a second import meanwhile is refused BUSY, and -command gets the summary at the end with <ConversationsImported>} \
    -setup {
        set cfg [::ceb::install]; ::ceb::devices
        set ::tacky_ceb::SliceMs 0
        set ::ceb::order {}
    } -cleanup {
        set ::tacky_ceb::SliceMs 15
        ::ceb::uninstall $cfg
    } -body {
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows]]]]
        t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0 \
            -command {apply {{r} { lappend ::ceb::order [list done [dict get $r messages]]; set ::ceb::over 1 }}} \
            -onerror {apply {{e} { lappend ::ceb::order [list failed $e]; set ::ceb::over 1 }}}
        lappend ::ceb::order returned
        set busy [::ceb::errorcode {
            t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0 \
                -command {apply {{r} { lappend ::ceb::order second }}}
        }]
        tacky::clock after 0 { lappend ::ceb::order [list other [t account exists -acc nobody@example.com]] }
        vwait ::ceb::over
        list $::ceb::order $busy \
            [llength [lsearch -all -index 1 $::ceb::events <ConversationsImported>]] \
            [::ceb::sane [::ceb::progress]]
    } -result {{returned {other 0} {done 6}} {TACKY CEB BUSY} 1 ok}

test cebimport-a-failure-mid-way-leaves-the-store-whole \
    {an import that fails among its messages answers the error, leaves the OMEMO rows whole and the messages stored so far, takes the busy flag down, and the same file imported again adds the rest and nothing twice} \
    -setup {
        set cfg [::ceb::install]; ::ceb::devices
        set ::tacky_ceb::Batch 2
        rename ::tacky_ceb::Tick ::tacky_ceb::Tick.real
        set ::ceb::broke 0
        proc ::tacky_ceb::Tick {done {total ""}} {
            if {!$::ceb::broke && [dict get $::tacky_ceb::Job phase] eq "messages" && $done ne "" && $done >= 2} {
                set ::ceb::broke 1
                error "the disk is full"
            }
            ::tacky_ceb::Tick.real $done $total
        }
    } -cleanup {
        rename ::tacky_ceb::Tick {}
        rename ::tacky_ceb::Tick.real ::tacky_ceb::Tick
        set ::tacky_ceb::Batch 200
        ::ceb::uninstall $cfg
    } -body {
        set path [::ceb::write [::ceb::seal 2 [::ceb::json [::ceb::rows]]]]
        set first [catch {t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0} msg]
        set cl [t client alice@example.com]
        set partial [llength [::ceb::stored]]
        set omemo [list [$cl omemo device_id] \
            [expr {[[$cl store] module_get [$cl account_id] omemo session/legacy/romeo@montague.lit/4242] ne ""}]]
        set r [t account import_conversations_backup -path $path -password $::ceb::PASSWORD -enable 0]
        list $first $msg $partial $omemo [dict get $r messages] [dict get $r duplicates] \
            [expr {[llength [::ceb::stored]] / 6}]
    } -result {1 {the disk is full} 12 {1111 1} 4 2 6}
