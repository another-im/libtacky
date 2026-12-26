# A Conversations backup (.ceb) read into an account here: the account, its
# chats' history, and its OMEMO 0.3 device -- identity, signed pre-keys,
# one-time pre-keys, sessions and the peers' identities with the trust the
# user gave them -- so the device Conversations was goes on here under the
# same device id and the sessions its peers hold keep working.
#
# Conversations (eu.siacs.conversations) and its forks that keep its format
# (Monocles, Cheogram, blabber.im) write one file per account. Read from
# Conversations' own source (codeberg.org/iNPUTmice/Conversations, at
# e3bdc440 of 2026-11-30, and the tag 2.12.0 for version 1):
#
#   utils/BackupFileHeader.java   the header, a java.io.DataOutputStream:
#       int     version             big-endian; 2 now, 1 before
#       UTF     app name            writeUTF: a 2-byte length, modified UTF-8
#       UTF     account bare JID
#       long    timestamp           milliseconds
#       byte[12] IV
#       byte[16] salt
#   worker/ExportBackupWorker.java (services/ExportBackupService.java in 2.12)
#       the key:  PBKDF2WithHmacSHA1(the ACCOUNT's password, salt, 1024
#                 iterations, 128 bits) -- AES-128, not 256
#       the rest: AES/GCM/NoPadding under that key and the IV, the 16-byte
#                 tag at the end (ImportBackupWorker opens it with a
#                 128-bit tag); inside, a gzip member; inside that
#       version 2 a JSON array of {"table": T, "values": {column: value}}
#                 objects, every value a string or null (cursor.getString)
#                 but the account's `options`, a number (JsonWriter)
#       version 1 SQL: `INSERT INTO T(cols) VALUES(..)` for the account and
#                 `INSERT INTO T(cols) VALUES(..),(..),..;` (20 rows a
#                 statement) for the rest, a value NULL, a bare number when
#                 it is all digits ([0-9]+), else a '..' string with ''
#                 for a quote (DatabaseUtils.appendEscapedSQLString), lines
#                 ending in \n though a string may hold \n itself; the
#                 identities' `trusted` column left out. Conversations
#                 itself has refused version 1 since it wrote version 2
#                 (OutdatedBackupFileVersion); this reads both.
#   The tables, in that order: accounts (one row), conversations, messages,
#   prekeys, signed_prekeys, sessions, identities (persistance/
#   DatabaseBackend.java, crypto/axolotl/SQLiteAxolotlStore.java). No
#   contacts: the roster is the server's and comes at the first connect.
#
# The OMEMO rows are libsignal-protocol-java 2.6.2's records, base64
# (android.util.Base64.DEFAULT: lines of 76 and a newline), protobuf of
# LocalStorageProtocol.proto: PreKeyRecordStructure {1 id, 2 public, 3
# private}, SignedPreKeyRecordStructure {.. 4 signature, 5 timestamp
# fixed64 ms}, IdentityKeyPairStructure {1 public, 2 private} (our own
# identities row, ownkey 1), a peer's identities row a 33-byte IdentityKey,
# and RecordStructure {1 current SessionStructure, 2 previous, repeated}. A
# public key is 0x05 and 32 bytes, a private one 32 bytes. The device id is
# `axolotl_reg_id` in the account's `keys` JSON. Each record becomes what
# tacky-omemo keeps (store.rs, session.rs `to_bytes`), built here and read
# back through tacky::omemo before anything is written, so a record the
# ratchet would refuse refuses the import instead of breaking the device
# later. What does not carry over: a session's skipped message keys
# (libsignal keeps the derived cipher and MAC keys, tacky-omemo the seed they
# come from) and its receiving chains but the newest (libsignal keeps five,
# tacky-omemo one), so a message of an older chain still on its way when the
# backup was made does not open; a one-time pre-key whose id is a signed
# pre-key's (tacky-omemo counts both with one counter, libsignal two); an
# identity row no session names (OMEMO 0.3 binds a device to its key only
# in the session: such a trust waits for nothing here).
#
# Untrusted input: the file is read whole and bounded (MaxFile); its
# content is inflated and parsed a slice at a time, never held whole, and
# bounded by MaxPlain in all, by MaxRatio times the compressed bytes (a
# zip bomb), by MaxRow per row or value and MaxStatement per statement; a
# message row keeps only the columns read. The JSON is walked one
# row at a time and a row nested deeper than its `values` is refused; the
# SQL is tokenised as data -- INSERT [OR IGNORE] INTO <a known table>(names)
# VALUES(literals) and nothing else -- and never run; base64, protobuf and
# keys are checked for length before use. Nothing of the file reaches eval,
# subst or a command prefix. Nothing logged names a key, the password or a
# body: counts only.
#
#   tacky_ceb inspect PATH            {version app jid created} (no password)
#   tacky_ceb read PATH PASSWORD      the parsed, checked backup: a plan for
#                                     apply (below), its secrets in it
#   tacky_ceb apply CLIENT PLAN ?-omemo replace|keep|skip?
#                                     writes the plan into the account's
#                                     store; the summary of what it did
#   tacky_ceb omemo_here CLIENT       {device D public P} of the identity
#                                     the account has here, "" for none
#
# Progress. Inside a job (Begin .. End: account.tcl runs one at a time, in
# a coroutine, and answers its request when it is over) every loop here
# calls Tick, which gives the event loop a turn every SliceMs (the
# connection, the timers and the host's other requests go on meanwhile)
# and reports where it is: the job's -emit prefix gets {phase done total}
# at each new phase and at most every ProgressMs within one. The phases,
# in order: decrypt (the AES-GCM open: 0 of 1, then 1 of 1), read (the
# compressed bytes inflated and their rows parsed, of all of them), omemo
# (the sessions checked of all of them),
# accounts (the account made or taken off the network, the OMEMO rows
# written: 0 of 1, then 1 of 1), messages (the messages stored of all
# the backup has to store) and finishing. Outside a job (the suites, a
# caller in Tcl) nothing yields and nothing is told. An error mid-way
# leaves the OMEMO rows as they were (one commit, the last thing before
# the messages) and the messages stored so far in place: a second import
# adds the rest and nothing twice.
#
# Errors: -errorcode {TACKY CEB <NAME>}, NAME one of IO, FORMAT, TRUNCATED,
# VERSION (a version this does not read), PASSWORD (the GCM tag does not
# verify: the password is wrong, or the file was altered), TOO_LARGE,
# ACCOUNT (the account row does not match the header or the password), OMEMO
# (key material that does not hold together), OMEMO_CONFLICT (account.tcl:
# another identity is here).

package require tacky::core
package require tacky::crypto

namespace eval ::tacky_ceb {
    # The subcommands' procs are capitalised: `read` and `apply` named in
    # this namespace would be Tcl's own.
    namespace ensemble create -map {
        inspect ::tacky_ceb::Inspect read ::tacky_ceb::Read
        apply ::tacky_ceb::Apply omemo_here ::tacky_ceb::OmemoHere
    }

    # The versions BackupFileHeader has written.
    variable Versions {1 2}
    # PBKDF2's iterations and the key's bytes (getKey: 1024, 128 bits).
    variable Rounds 1024
    variable KeyLen 16
    variable IvLen 12
    variable SaltLen 16
    variable TagLen 16
    # The most a file may be; its content inflated, in all and as a
    # multiple of the compressed bytes (past a floor: a small backup of
    # many alike rows packs tight); one JSON row or SQL value, one SQL
    # statement. The content is read a slice at a time and never held
    # whole, so MaxPlain bounds the time an import takes, not its memory.
    # Variables so a suite proves each bound.
    variable MaxFile [expr {256 * 1024 * 1024}]
    variable MaxPlain [expr {8 * 1024 * 1024 * 1024}]
    variable MaxRatio 100
    variable RatioFloor [expr {64 * 1024 * 1024}]
    variable MaxRow [expr {16 * 1024 * 1024}]
    variable MaxStatement [expr {64 * 1024 * 1024}]
    # The inflated characters the parser asks for at a time, and the
    # compressed bytes handed to zlib at a time (progress moves by them).
    variable Slice [expr {1024 * 1024}]
    variable Put 8192
    # A message row's columns the import reads (MessageRow): the others are
    # dropped as the row is read, so a backup of years keeps only these.
    variable MessageColumns {
        conversationUuid deleted type encryption timeSent status counterpart
        body serverMsgId remoteMsgId occupantId axolotl_fingerprint uuid read
    }
    # A header string (the app name, the JID): readUTF's own bound is
    # 65535; nothing real is past a JID's 3071 bytes.
    variable MaxHeaderString 4096
    variable Tables {accounts conversations messages prekeys signed_prekeys sessions identities}
    # Rows a statement of version 1 holds (ExportBackupService's PAGE_SIZE
    # is 20).
    variable MaxTuples 1000
    # Message rows stored per messagestore call.
    variable Batch 200
    # Conversations' FingerprintStatus.Trust to a device row's trust, and
    # whether that trust is blind (TRUSTED: set by hand or by Conversations'
    # blind trust before verification; VERIFIED: a scanned fingerprint).
    # A TRUSTED device of the account's own comes in undecided (Omemo).
    variable Trust {
        TRUSTED       {trusted 1}
        VERIFIED      {trusted 0}
        VERIFIED_X509 {trusted 0}
        UNTRUSTED     {untrusted 0}
        COMPROMISED   {compromised 0}
        UNDECIDED     {undecided 0}
    }
    variable Basepoint [binary format c1x31 9]
    # A job's yield and report pacing (ms); variables so a suite can make
    # every Tick yield and report.
    variable SliceMs 15
    variable ProgressMs 250
    # A plan's message row, a list in this order (Pack, Unpack).
    variable RowFields {
        timestamp body attachments server_id encryption eph_ttl own_id origin_id
        from_jid from_resource occupant_id server_status sender_fp
    }
    # The texts the message rows share while a backup is read (Intern).
    variable Interned {}
    # The job running: {emit PREFIX phase P done D total T told MS slice MS},
    # "" outside one.
    variable Job ""
}

# A job begins: Tick and Phase report through $emit ({*}$emit acc phase
# done total; acc the header's account once read) and yield inside a
# coroutine.
proc ::tacky_ceb::Begin {emit} {
    variable Job
    set now [tacky::clock milliseconds]
    set Job [dict create emit $emit phase "" done 0 total 0 told 0 tolddone -1 slice $now]
}
proc ::tacky_ceb::End {} {
    variable Job
    set Job ""
}
proc ::tacky_ceb::Running {} {
    variable Job
    expr {$Job ne ""}
}

# A new phase, told at once.
proc ::tacky_ceb::Phase {phase {total 0}} {
    variable Job
    if {$Job eq ""} return
    dict set Job phase $phase
    dict set Job done 0
    dict set Job total $total
    Tell
}

# Progress within the phase: told at most every ProgressMs (and when the
# phase's total is reached), and a turn of the event loop every SliceMs.
proc ::tacky_ceb::Tick {done {total ""}} {
    variable Job
    variable SliceMs
    variable ProgressMs
    if {$Job eq ""} return
    if {$done ne ""} { dict set Job done $done }
    if {$total ne ""} { dict set Job total $total }
    set now [tacky::clock milliseconds]
    set done [dict get $Job done]
    if {$done != [dict get $Job tolddone]
            && ($now - [dict get $Job told] >= $ProgressMs || ($done == [dict get $Job total] && $done > 0))} {
        Tell
    }
    if {[info coroutine] ne "" && $now - [dict get $Job slice] >= $SliceMs} {
        tacky::clock after 0 [list [info coroutine]]
        yield
        if {$Job ne ""} { dict set Job slice [tacky::clock milliseconds] }
    }
}

proc ::tacky_ceb::Tell {} {
    variable Job
    dict set Job told [tacky::clock milliseconds]
    set done [dict get $Job done]
    dict set Job tolddone $done
    set total [dict get $Job total]
    if {$total > 0 && $done > $total} { set done $total }
    {*}[dict get $Job emit] [dict getdef $Job acc ""] [dict get $Job phase] $done $total
}

proc ::tacky_ceb::Fail {name msg} {
    return -code error -errorcode [list TACKY CEB $name] $msg
}
proc ::tacky_ceb::Format {msg} { Fail FORMAT "not a Conversations backup this can read: $msg" }

# ---------------------------------------------------------------------------
# the file: header, key, cipher, gzip
# ---------------------------------------------------------------------------

proc ::tacky_ceb::ReadFile {path} {
    variable MaxFile
    if {[catch {file size $path} size]} { Fail IO "cannot read $path: $size" }
    if {$size > $MaxFile} {
        Fail TOO_LARGE "the backup file is larger than [Size $MaxFile], the most this reads"
    }
    if {[catch {open $path rb} fh]} { Fail IO "cannot open $path: $fh" }
    try {
        set bytes [read $fh [expr {$MaxFile + 1}]]
    } finally {
        close $fh
    }
    if {[string length $bytes] > $MaxFile} {
        Fail TOO_LARGE "the backup file is larger than [Size $MaxFile], the most this reads"
    }
    return $bytes
}

# One DataOutputStream.writeUTF string at $pos: {text nextPos}. Modified
# UTF-8 is CESU-8 with U+0000 as C0 80; neither a JID nor an app name has a
# NUL, so C0 80 is refused with any other byte that does not decode.
proc ::tacky_ceb::ReadUtf {bytes pos what} {
    variable MaxHeaderString
    if {[binary scan $bytes @${pos}Su len] != 1} {
        Fail TRUNCATED "the file ends inside its header"
    }
    incr pos 2
    if {$len > $MaxHeaderString} { Format "the header's $what is $len bytes long" }
    if {$pos + $len > [string length $bytes]} { Fail TRUNCATED "the file ends inside its header" }
    set raw [string range $bytes $pos [expr {$pos + $len - 1}]]
    if {[string first "\xc0\x80" $raw] >= 0
            || [catch {encoding convertfrom -profile strict cesu-8 $raw} text]} {
        Format "the header's $what is not text"
    }
    list $text [expr {$pos + $len}]
}

# The header: {version V app A jid J created_ms T iv I salt S offset O}.
# A version this does not read is refused once its strings are read (the
# caller says which app wrote it); one not even a header is FORMAT.
proc ::tacky_ceb::ReadHeader {bytes} {
    variable IvLen
    variable SaltLen
    if {[binary scan $bytes I version] != 1} { Fail TRUNCATED "the file ends inside its header" }
    if {$version < 0 || $version > 255} {
        Format "its first four bytes are no backup version"
    }
    lassign [ReadUtf $bytes 4 "app name"] app pos
    lassign [ReadUtf $bytes $pos "account"] jid pos
    if {[binary scan $bytes @${pos}W created] != 1} { Fail TRUNCATED "the file ends inside its header" }
    incr pos 8
    if {$pos + $IvLen + $SaltLen > [string length $bytes]} {
        Fail TRUNCATED "the file ends inside its header"
    }
    set iv [string range $bytes $pos [expr {$pos + $IvLen - 1}]]
    incr pos $IvLen
    set salt [string range $bytes $pos [expr {$pos + $SaltLen - 1}]]
    incr pos $SaltLen
    if {$jid eq "" || ![jid valid-account $jid]} {
        Format "the header names no account"
    }
    dict create version $version app $app jid $jid created_ms $created \
        iv $iv salt $salt offset $pos
}

proc ::tacky_ceb::CheckVersion {header} {
    variable Versions
    set v [dict get $header version]
    if {$v ni $Versions} {
        Fail VERSION "a backup of version $v ([dict get $header app]), which this does not read\
            (it reads versions [join $Versions { and }])"
    }
}

# What the header says, without the password.
proc ::tacky_ceb::Inspect {path} {
    set bytes [ReadFile $path]
    set h [ReadHeader $bytes]
    CheckVersion $h
    dict create version [dict get $h version] app [dict get $h app] \
        jid [jid norm [dict get $h jid]] created [expr {[dict get $h created_ms] / 1000}]
}

# The gzip member under the password: the GCM tag checked, the bytes as
# they are, inflated later a slice at a time (Source, Pull).
proc ::tacky_ceb::Open {bytes header password} {
    variable Rounds
    variable KeyLen
    variable TagLen
    set sealed [string range $bytes [dict get $header offset] end]
    if {[string length $sealed] < $TagLen} { Fail TRUNCATED "the file ends before its content" }
    set key [tacky::crypto::pbkdf2 sha-1 [encoding convertto utf-8 $password] \
        [dict get $header salt] $Rounds $KeyLen]
    if {[catch {tacky::crypto::aead_open $key [dict get $header iv] "" $sealed} zipped]} {
        Fail PASSWORD "the password does not open this backup (or the file is damaged)"
    }
    if {[string range $zipped 0 1] ne "\x1f\x8b"} { Format "its content is not gzip" }
    return $zipped
}

# A size in words: "512 MiB", "8 GiB".
proc ::tacky_ceb::Size {bytes} {
    if {$bytes >= (1 << 30) && $bytes % (1 << 30) == 0} { return "[expr {$bytes >> 30}] GiB" }
    if {$bytes >= (1 << 20)} { return "[expr {$bytes >> 20}] MiB" }
    return "$bytes bytes"
}

# ---------------------------------------------------------------------------
# the inflated text, a slice at a time
# ---------------------------------------------------------------------------
#
# The rows are never held whole: a source inflates the gzip member as the
# parser asks for more and decodes it as UTF-8 (a character cut by a slice
# waits for the next), and the parser keeps only what it has not read yet.
# The inflated bytes are bounded three ways: MaxPlain in all, MaxRatio
# times the compressed bytes past a floor of RatioFloor (a zip bomb is
# refused after a few seconds of inflating, not hours of parsing), and one
# row or statement by MaxRow (MaxStatement for a statement of version 1).
# Progress is the compressed bytes taken of all of them.

# A source over the gzip member `zipped`: a dict the parser keeps
# ({z stream bytes B n N pos P raw R plain C limit L ratio 0|1 end 0|1}).
proc ::tacky_ceb::Source {zipped} {
    variable MaxPlain
    variable MaxRatio
    variable RatioFloor
    set n [string length $zipped]
    set limit [expr {max($RatioFloor, $MaxRatio * $n)}]
    set ratio [expr {$limit < $MaxPlain}]
    if {!$ratio} { set limit $MaxPlain }
    if {[catch {zlib stream gunzip} s]} { Fail TRUNCATED "its content does not inflate ($s)" }
    dict create z $s bytes $zipped n $n pos 0 raw "" plain 0 limit $limit ratio $ratio \
        end 0 final 0
}

proc ::tacky_ceb::SourceClose {srcVar} {
    upvar 1 $srcVar src
    if {[dict get $src z] ne ""} {
        catch {[dict get $src z] close}
        dict set src z ""
    }
    dict set src bytes ""
}

# At least `want` more characters of the text (fewer at its end), "" once
# it is over. The gzip member must end: content that stops before it does
# is TRUNCATED, and bytes after it are not read.
proc ::tacky_ceb::Pull {srcVar want} {
    upvar 1 $srcVar src
    variable MaxRatio
    variable Put
    if {[dict get $src end]} { return "" }
    set s [dict get $src z]
    set got ""
    set eof 0
    if {[catch {
        while {[string length $got] < $want} {
            set piece [$s get [expr {$want - [string length $got]}]]
            if {$piece ne ""} {
                append got $piece
                continue
            }
            if {[$s eof]} { set eof 1; break }
            set pos [dict get $src pos]
            set n [dict get $src n]
            if {$pos < $n} {
                $s put [string range [dict get $src bytes] $pos [expr {$pos + $Put - 1}]]
                dict set src pos [set pos [expr {min($pos + $Put, $n)}]]
                Tick $pos $n
            } elseif {![dict get $src final]} {
                dict set src final 1
                $s finalize
            } else {
                break
            }
        }
    } err]} {
        SourceClose src
        Fail TRUNCATED "its content does not inflate ($err)"
    }
    dict incr src plain [string length $got]
    if {[dict get $src plain] > [dict get $src limit]} {
        SourceClose src
        if {[dict get $src ratio]} {
            Fail TOO_LARGE "the backup unpacks to more than $MaxRatio times its size, which no backup does"
        }
        Fail TOO_LARGE "the backup is larger than [Size [dict get $src limit]] unpacked, the most this reads"
    }
    set raw [dict get $src raw]
    dict set src raw ""
    append raw $got
    set short [expr {!$eof && [string length $got] < $want}]
    unset got
    # Short of `want` and not at the member's end: the input is over.
    if {$short} {
        SourceClose src
        Fail TRUNCATED "its content ends before the gzip member does"
    }
    if {$eof} {
        SourceClose src
        dict set src end 1
        return [encoding convertfrom -profile replace utf-8 $raw]
    }
    # A character cut at the slice's end waits for its other bytes.
    set len [string length $raw]
    set cut $len
    for {set k 1} {$k <= 3 && $k <= $len} {incr k} {
        binary scan [string index $raw end-[expr {$k - 1}]] cu b
        if {$b < 0x80} break
        if {$b >= 0xc0} {
            set need [expr {$b >= 0xf0 ? 4 : $b >= 0xe0 ? 3 : 2}]
            if {$need > $k} { set cut [expr {$len - $k}] }
            break
        }
    }
    dict set src raw [string range $raw $cut end]
    encoding convertfrom -profile replace utf-8 [string range $raw 0 [expr {$cut - 1}]]
}

# The parser's buffer grown: what it has not read yet ($pos on of $text)
# and at least as much again (a slice at least), $pos 0 after. 0 at the
# text's end.
proc ::tacky_ceb::More {srcVar textVar posVar} {
    upvar 1 $srcVar src $textVar text $posVar pos
    variable Slice
    set want [expr {max($Slice, [string length $text] - $pos)}]
    set more ""
    while {$more eq ""} {
        if {[dict get $src end]} { return 0 }
        set more [Pull src $want]
    }
    set text [string cat [string range $text $pos end] $more]
    set pos 0
    return 1
}

# The character at the first non-blank at or after $pos, $pos moved there;
# "" at the text's end.
proc ::tacky_ceb::NextChar {srcVar textVar posVar} {
    upvar 1 $srcVar src $textVar text $posVar pos
    while 1 {
        set pos [SkipWs $text $pos]
        if {$pos < [string length $text]} { return [string index $text $pos] }
        if {![More src text pos]} { return "" }
    }
}

# ---------------------------------------------------------------------------
# the rows: version 2's JSON, version 1's SQL
# ---------------------------------------------------------------------------

proc ::tacky_ceb::SkipWs {text pos} {
    if {[regexp -start $pos -indices {\A[ \t\r\n]*} $text m]} {
        return [expr {[lindex $m 1] + 1}]
    }
    return $pos
}

# Where the object opening at $pos closes: the index of its `}`. Strings are
# skipped by their quotes and escapes; a bracket deeper than the `values`
# object is refused, so a row's values are scalars. TRUNCATED when the
# text ends first (the caller reads more and asks again).
proc ::tacky_ceb::ObjectEnd {text pos} {
    variable MaxRow
    set depth 0
    set i $pos
    set limit [expr {$pos + $MaxRow}]
    while 1 {
        if {![regexp -start $i -indices {["\{\}\[\]]} $text m]} {
            if {[string length $text] > $limit} {
                Fail TOO_LARGE "a row is larger than [Size $MaxRow]"
            }
            Fail TRUNCATED "the rows end inside a row"
        }
        set i [lindex $m 0]
        if {$i > $limit} { Fail TOO_LARGE "a row is larger than [Size $MaxRow]" }
        switch -- [string index $text $i] {
            "\"" {
                incr i
                while 1 {
                    if {![regexp -start $i -indices {["\\]} $text q]} {
                        if {[string length $text] > $limit} {
                            Fail TOO_LARGE "a row is larger than [Size $MaxRow]"
                        }
                        Fail TRUNCATED "the rows end inside a string"
                    }
                    set i [lindex $q 0]
                    if {[string index $text $i] eq "\\"} { incr i 2; continue }
                    incr i
                    break
                }
            }
            "\{" - "\[" {
                if {[incr depth] > 2} { Format "a row nested deeper than its values" }
                incr i
            }
            "\}" - "\]" {
                if {[incr depth -1] == 0} {
                    if {[string index $text $i] ne "\}"} { Format "a row that is not an object" }
                    return $i
                }
                if {$depth < 0} { Format "a bracket out of place" }
                incr i
            }
        }
    }
}

# Version 2: each row of the JSON array handed to `Row`, read from the
# source a slice at a time.
proc ::tacky_ceb::ParseJson {srcVar varName} {
    upvar 1 $srcVar src $varName doc
    set text ""
    set pos 0
    if {[NextChar src text pos] ne "\["} { Format "its rows are not a JSON array" }
    incr pos
    set c [NextChar src text pos]
    if {$c eq "\]"} {
        incr pos
    } else {
        while 1 {
            if {$c eq ""} { Fail TRUNCATED "the rows end before the array does" }
            if {$c ne "\{"} { Format "a row that is not an object" }
            while {[catch {ObjectEnd $text $pos} end opts]} {
                if {[dict get $opts -errorcode] ne {TACKY CEB TRUNCATED} || ![More src text pos]} {
                    return -options $opts $end
                }
            }
            if {[catch {tacky::core::json::parse -null "" [string range $text $pos $end]} obj]
                    || [catch {dict size $obj}]} {
                Format "a row that is not JSON"
            }
            if {[lsort [dict keys $obj]] ne {table values} || [catch {dict size [dict get $obj values]}]} {
                Format "a row without exactly a table and its values"
            }
            Row doc [dict get $obj table] [dict get $obj values]
            Tick [dict get $src pos]
            set pos [expr {$end + 1}]
            set c [NextChar src text pos]
            if {$c eq ","} {
                incr pos
                set c [NextChar src text pos]
                continue
            }
            if {$c eq "\]"} { incr pos; break }
            if {$c eq ""} { Fail TRUNCATED "the rows end before the array does" }
            Format "something other than a row between rows"
        }
    }
    if {[NextChar src text pos] ne ""} { Format "something after the rows" }
}

# Version 1: INSERT statements read as data, one statement at a time from
# the source. The grammar, case-insensitive in its words:
#   INSERT [OR IGNORE] INTO name ( name [, name]* ) VALUES tuple [, tuple]* ;
#   tuple   ( literal [, literal]* )
#   literal NULL | -?digits[.digits] | '...' with '' for a quote
# A statement that does not parse in what has been read yet is read again
# with more of the text, up to MaxStatement: whatever it says then stands.
proc ::tacky_ceb::ParseSql {srcVar varName} {
    upvar 1 $srcVar src $varName doc
    variable MaxStatement
    set text ""
    set pos 0
    while {[NextChar src text pos] ne ""} {
        while {[catch {SqlStatement $text $pos} r opts]} {
            if {[lindex [dict get $opts -errorcode] 2] eq "TOO_LARGE"} { return -options $opts $r }
            if {[string length $text] - $pos > $MaxStatement} {
                if {[dict get $opts -errorcode] eq {TACKY CEB TRUNCATED}} {
                    Fail TOO_LARGE "a statement is larger than [Size $MaxStatement]"
                }
                return -options $opts $r
            }
            if {![More src text pos]} { return -options $opts $r }
        }
        lassign $r pos table rows
        foreach values $rows { Row doc $table $values }
        Tick [dict get $src pos]
    }
}

# One statement at $pos of $text: {nextPos table rows}, each row a dict of
# its values by column.
proc ::tacky_ceb::SqlStatement {text pos} {
    variable MaxRow
    variable MaxTuples
    set n [string length $text]
    if {![regexp -nocase -start $pos -indices \
            {\AINSERT\s+(?:OR\s+IGNORE\s+)?INTO\s+([A-Za-z_]+)\s*\(} $text m t]} {
        if {$pos >= $n} { Fail TRUNCATED "the statements end inside a statement" }
        Format "a statement that is not an INSERT"
    }
    set table [string range $text {*}$t]
    set pos [expr {[lindex $m 1] + 1}]
    set cols {}
    while 1 {
        if {![regexp -start $pos -indices {\A\s*([A-Za-z_]+)\s*([,)])} $text m c sep]} {
            Format "a column list that does not parse"
        }
        lappend cols [string range $text {*}$c]
        set pos [expr {[lindex $m 1] + 1}]
        if {[string range $text {*}$sep] eq ")"} break
        if {[llength $cols] > 256} { Format "a statement with too many columns" }
    }
    if {![regexp -nocase -start $pos -indices {\A\s*VALUES\s*} $text m]} {
        Format "a statement without VALUES"
    }
    set pos [expr {[lindex $m 1] + 1}]
    set tuples 0
    set rows {}
    while 1 {
        if {[incr tuples] > $MaxTuples} { Format "a statement with too many rows" }
        if {[string index $text $pos] ne "("} { Format "a row of values that does not parse" }
        incr pos
        set vals {}
        while 1 {
            set pos [SkipWs $text $pos]
            if {[string index $text $pos] eq "'"} {
                set start [expr {$pos + 1}]
                set i $start
                while 1 {
                    set q [string first ' $text $i]
                    if {$q < 0} {
                        if {$n - $start > $MaxRow} { Fail TOO_LARGE "a value is larger than [Size $MaxRow]" }
                        Fail TRUNCATED "the statements end inside a string"
                    }
                    if {[string index $text $q+1] eq "'"} { set i [expr {$q + 2}]; continue }
                    break
                }
                if {$q - $start > $MaxRow} { Fail TOO_LARGE "a value is larger than [Size $MaxRow]" }
                lappend vals [string map {'' '} [string range $text $start [expr {$q - 1}]]]
                set pos [expr {$q + 1}]
            } elseif {[regexp -nocase -start $pos -indices {\ANULL\M} $text m]} {
                lappend vals ""
                set pos [expr {[lindex $m 1] + 1}]
            } elseif {[regexp -start $pos -indices {\A-?[0-9]+(?:\.[0-9]+)?} $text m]} {
                # Any run of digits: Conversations writes a value bare
                # when it is all digits (value.matches("[0-9]+")),
                # however long -- a message that is one long number.
                if {[lindex $m 1] - [lindex $m 0] > $MaxRow} {
                    Fail TOO_LARGE "a value is larger than [Size $MaxRow]"
                }
                lappend vals [string range $text {*}$m]
                set pos [expr {[lindex $m 1] + 1}]
            } else {
                if {$pos >= $n} { Fail TRUNCATED "the statements end inside a row" }
                Format "a value that is not a literal"
            }
            if {![regexp -start $pos -indices {\A\s*([,)])} $text m sep]} {
                if {[SkipWs $text $pos] >= $n} { Fail TRUNCATED "the statements end inside a row" }
                Format "a row of values that does not parse"
            }
            set pos [expr {[lindex $m 1] + 1}]
            if {[string range $text {*}$sep] eq ")"} break
        }
        if {[llength $vals] != [llength $cols]} { Format "a row whose values do not match its columns" }
        set values {}
        foreach c $cols v $vals { dict set values $c $v }
        lappend rows $values
        if {![regexp -start $pos -indices {\A\s*([,;])} $text m sep]} {
            if {[SkipWs $text $pos] >= $n} { Fail TRUNCATED "the statements end inside a statement" }
            Format "a statement that does not end"
        }
        set pos [SkipWs $text [expr {[lindex $m 1] + 1}]]
        if {[string range $text {*}$sep] eq ";"} break
    }
    list $pos $table $rows
}

# One row, kept by its table. A table Conversations does not export, or a
# column name that is no identifier, is refused (ImportBackupWorker's
# TABLE_ALLOW_LIST and COLUMN_PATTERN).
proc ::tacky_ceb::Row {varName table values} {
    upvar 1 $varName doc
    variable Tables
    if {$table ni $Tables} { Format "a row of the table `[string range $table 0 63]`" }
    foreach c [dict keys $values] {
        if {![regexp {^[A-Za-z_]{1,64}$} $c]} { Format "a column named `[string range $c 0 63]`" }
    }
    switch -- $table {
        messages {
            # Read now when its chat is known (the account and the
            # conversations come before the messages in what Conversations
            # writes): only what the plan keeps of it is held. Else the
            # columns MessageRow reads, until Plan.
            if {[dict exists $doc -convs [dict getdef $values conversationUuid ""]]} {
                dict lappend doc -early [MessageRow $values [dict get $doc -convs] [dict get $doc -me]]
                return
            }
            variable MessageColumns
            set values [dict filter $values script {k v} { expr {$k in $MessageColumns} }]
        }
        accounts {
            if {![dict exists $doc accounts]} {
                dict set doc -account [dict getdef $values uuid ""]
                dict set doc -convs {}
            } else {
                # Two accounts: Plan refuses the file.
                dict unset doc -convs
            }
        }
        conversations {
            if {[dict exists $doc -convs] && [dict getdef $values accountUuid ""] eq [dict get $doc -account]} {
                set id [dict getdef $values uuid ""]
                if {[dict exists $doc -convs $id]} { Format "two conversations with one id" }
                dict set doc -convs $id $values
            }
        }
    }
    dict lappend doc $table $values
}

# ---------------------------------------------------------------------------
# small codecs: base64, protobuf, keys
# ---------------------------------------------------------------------------

proc ::tacky_ceb::UnB64 {text what} {
    set t [string map {"\n" "" "\r" "" " " ""} $text]
    if {![regexp {^[A-Za-z0-9+/]*={0,2}$} $t] || [catch {binary decode base64 -strict $t} b]} {
        Fail OMEMO "$what is not base64"
    }
    return $b
}

# The fields of a protobuf message: {number wiretype value ...}, a varint's
# value an integer, a length-delimited field's its bytes, a fixed one its
# bytes. Groups (3, 4) and anything cut short are refused.
proc ::tacky_ceb::PbFields {bytes what} {
    set out {}
    set n [string length $bytes]
    set pos 0
    while {$pos < $n} {
        set key [PbVarint $bytes pos $what]
        set num [expr {$key >> 3}]
        set type [expr {$key & 7}]
        if {$num == 0} { Fail OMEMO "$what does not parse" }
        switch -- $type {
            0 { set v [PbVarint $bytes pos $what] }
            1 - 5 {
                set len [expr {$type == 1 ? 8 : 4}]
                if {$pos + $len > $n} { Fail OMEMO "$what does not parse" }
                set v [string range $bytes $pos [expr {$pos + $len - 1}]]
                incr pos $len
            }
            2 {
                set len [PbVarint $bytes pos $what]
                if {$len > $n - $pos} { Fail OMEMO "$what does not parse" }
                set v [string range $bytes $pos [expr {$pos + $len - 1}]]
                incr pos $len
            }
            default { Fail OMEMO "$what does not parse" }
        }
        lappend out $num $type $v
    }
    return $out
}

proc ::tacky_ceb::PbVarint {bytes posVar what} {
    upvar 1 $posVar pos
    set v 0
    set shift 0
    while 1 {
        if {$shift > 63 || [binary scan $bytes @${pos}cu b] != 1} { Fail OMEMO "$what does not parse" }
        incr pos
        set v [expr {$v | (($b & 0x7f) << $shift)}]
        if {!($b & 0x80)} { return $v }
        incr shift 7
    }
}

# The first value of field $num of wire type $type, or $default.
proc ::tacky_ceb::PbGet {fields num type {default ""}} {
    foreach {n t v} $fields {
        if {$n == $num} {
            if {$t != $type} { Fail OMEMO "a record with a field of the wrong kind" }
            return $v
        }
    }
    return $default
}
proc ::tacky_ceb::PbAll {fields num type} {
    set out {}
    foreach {n t v} $fields {
        if {$n == $num} {
            if {$t != $type} { Fail OMEMO "a record with a field of the wrong kind" }
            lappend out $v
        }
    }
    return $out
}

proc ::tacky_ceb::PbVarintEnc {v} {
    set out ""
    while {$v >= 0x80} {
        append out [binary format c [expr {($v & 0x7f) | 0x80}]]
        set v [expr {$v >> 7}]
    }
    append out [binary format c $v]
}
proc ::tacky_ceb::PbUint {num v} {
    string cat [PbVarintEnc [expr {$num << 3}]] [PbVarintEnc $v]
}
proc ::tacky_ceb::PbBytes {num data} {
    string cat [PbVarintEnc [expr {($num << 3) | 2}]] [PbVarintEnc [string length $data]] $data
}

# A public key as libsignal serialises it (0x05 and 32 bytes) as its 32.
proc ::tacky_ceb::Pub {bytes what} {
    if {[string length $bytes] != 33 || [string index $bytes 0] ne "\x05"} {
        Fail OMEMO "$what is not a Curve25519 public key"
    }
    string range $bytes 1 end
}
proc ::tacky_ceb::Secret {bytes what} {
    if {[string length $bytes] != 32} { Fail OMEMO "$what is not a Curve25519 private key" }
    return $bytes
}
proc ::tacky_ceb::Key32 {bytes what} {
    if {[string length $bytes] != 32} { Fail OMEMO "$what is not 32 bytes" }
    return $bytes
}
# Whether $secret's public half is $public (32 bytes each).
proc ::tacky_ceb::Pair {secret public what} {
    variable Basepoint
    if {[catch {tacky::crypto::x25519 $secret $Basepoint} p] || ![tacky::crypto::equal $p $public]} {
        Fail OMEMO "$what: the private key is not the public key's"
    }
}

proc ::tacky_ceb::Uint32 {v what} {
    if {![string is entier -strict $v] || $v < 0 || $v > 0xffffffff} { Fail OMEMO "$what is no id" }
    expr {$v}
}

# ---------------------------------------------------------------------------
# reading: the backup into a plan
# ---------------------------------------------------------------------------

# The whole backup under $password, checked, as a plan for `apply`:
#   jid app version created password host port tls
#   omemo     "" (none in the backup) or {device D public P store BYTES
#             rotated SECS sessions {{jid dev bytes}..} devices {{jid dev
#             row}..} unbound N dropped_prekeys N sessions_skipped N}
#   chats     chat -> {row ..} in time order, each row a list of the
#             RowFields of what messagestore stores (Unpack makes it the
#             dict messagestore takes: a dict a row would hold three times
#             the memory, and a backup of years has a million of them)
#   read      chat -> the stamp (µs) up to which the user had read
#   seen      chat -> the stamp up to which a peer displayed ours
#   skipped   rows not imported (calls, status lines, private messages,
#             unreadable or deleted messages, files never uploaded)
proc ::tacky_ceb::Read {path password} {
    variable Job
    variable Interned
    if {$password eq ""} { Fail PASSWORD "the backup's password must not be empty" }
    set bytes [ReadFile $path]
    set header [ReadHeader $bytes]
    CheckVersion $header
    if {[Running] && ![catch {jid norm [dict get $header jid]} n]} { dict set Job acc $n }
    Phase decrypt 1
    set zipped [Open $bytes $header $password]
    unset bytes
    Tick 1
    set src [Source $zipped]
    unset zipped
    # The rows by table; and while they are read, the account's
    # conversations so far (-convs), and the messages read as they came
    # (-early, Row).
    set doc [dict create -me [jid norm [dict get $header jid]]]
    Phase read [dict get $src n]
    set Interned {}
    try {
        if {[dict get $header version] == 2} {
            ParseJson src doc
        } else {
            ParseSql src doc
        }
    } on error {msg opts} {
        set Interned {}
        return -options $opts $msg
    } finally {
        SourceClose src
    }
    unset src
    try {
        set plan [Plan doc $header $password]
    } finally {
        set Interned {}
    }
    jlog inform "Conversations backup ([dict get $header app], version [dict get $header version]):\
        [MessageCount $plan] message(s) in [dict size [dict get $plan chats]] chat(s),\
        [dict get $plan skipped] skipped, OMEMO [expr {[dict get $plan omemo] eq "" ? "none" :
            "[llength [dict get $plan omemo sessions]] session(s)"}]"
    return $plan
}

proc ::tacky_ceb::MessageCount {plan} {
    set n 0
    dict for {chat rows} [dict get $plan chats] { incr n [llength $rows] }
    return $n
}

proc ::tacky_ceb::Plan {docVar header password} {
    upvar 1 $docVar doc
    set accounts [dict getdef $doc accounts {}]
    if {[llength $accounts] != 1} { Fail ACCOUNT "the backup holds [llength $accounts] accounts, not one" }
    set acc [lindex $accounts 0]
    set uuid [dict getdef $acc uuid ""]
    set user [dict getdef $acc username ""]
    set server [dict getdef $acc server ""]
    if {$uuid eq "" || $user eq "" || $server eq "" || ![jid valid $user@$server]} {
        Fail ACCOUNT "the account row names no account"
    }
    set me [jid norm [dict get $header jid]]
    if {[jid norm $user@$server] ne $me} {
        Fail ACCOUNT "the account row is not the account the header names"
    }
    # ImportBackupWorker: "jid or password in table did not match backup".
    if {[dict getdef $acc password ""] ne $password} {
        Fail ACCOUNT "the account's password in the backup is not the password it was opened with"
    }
    set host [string trim [dict getdef $acc hostname ""]]
    set port [dict getdef $acc port ""]
    if {$host eq "" || ![regexp {^[0-9]{1,5}$} $port] || $port < 1 || $port > 65535} {
        set port ""
    }
    # A host named by hand is dialled with TLS from the first byte on 443
    # and 5223, as Conversations dials it (Resolver.fromHardCoded:
    # useDirectTls(port)), and with STARTTLS on any other port.
    set tls [expr {$host ne "" && $port in {443 5223} ? "direct" : ""}]
    if {$port eq "5222" && $host ne ""} { set port "" }

    set plan [dict create jid $me app [dict get $header app] version [dict get $header version] \
        created [expr {[dict get $header created_ms] / 1000}] password $password \
        host $host port $port tls $tls skipped 0 omemo ""]
    set convs [dict create]
    foreach c [dict getdef $doc conversations {}] {
        if {[dict getdef $c accountUuid ""] ne $uuid} continue
        dict set convs [dict getdef $c uuid ""] $c
    }
    # The message rows leave the doc as they become the plan's: those read
    # as they came (Row), then the rest.
    set early [dict getdef $doc -early {}]
    set rows [dict getdef $doc messages {}]
    dict unset doc -early
    dict unset doc messages
    Messages plan $convs early rows $me
    set mine [lambda {rows uuid} {
        lmap r $rows { if {[dict getdef $r account ""] ne $uuid} continue; set r }
    }]
    set omemo [Omemo $acc $me \
        [{*}$mine [dict getdef $doc prekeys {}] $uuid] \
        [{*}$mine [dict getdef $doc signed_prekeys {}] $uuid] \
        [{*}$mine [dict getdef $doc sessions {}] $uuid] \
        [{*}$mine [dict getdef $doc identities {}] $uuid]]
    dict set plan omemo $omemo
    return $plan
}

proc ::tacky_ceb::lambda {params body} { list ::apply [list $params $body ::tacky_ceb] }

# ---- messages --------------------------------------------------------------

# Conversations' Message columns into messagestore rows, by chat.
proc ::tacky_ceb::Messages {planVar convs earlyVar rowsVar me} {
    upvar 1 $planVar plan $earlyVar early $rowsVar rows
    variable RowFields
    set tsAt [lsearch -exact $RowFields timestamp]
    set ownAt [lsearch -exact $RowFields own_id]
    set chats [dict create]
    set read [dict create]
    set unreadFrom [dict create]
    set seen [dict create]
    set skipped 0
    set i 0
    set nEarly [llength $early]
    set count [expr {$nEarly + [llength $rows]}]
    for {set k 0} {$k < $count} {incr k} {
        if {[incr i] % 200 == 0} { Tick "" }
        if {$k < $nEarly} {
            set row [lindex $early $k]
            lset early $k {}
        } else {
            set m [lindex $rows $k-$nEarly]
            lset rows $k-$nEarly {}
            set row [MessageRow $m $convs $me]
            unset m
        }
        if {$row eq ""} { incr skipped; continue }
        lassign $row chat r isRead displayed
        dict lappend chats $chat $r
        set ts [lindex $r $tsAt]
        if {[lindex $r $ownAt] eq ""} {
            # The read point: the newest read message below the oldest
            # unread one (Conversations marks a chat read up to a point).
            if {$isRead} {
                if {$ts > [dict getdef $read $chat 0]} { dict set read $chat $ts }
            } elseif {![dict exists $unreadFrom $chat] || $ts < [dict get $unreadFrom $chat]} {
                dict set unreadFrom $chat $ts
            }
        } elseif {$displayed && $ts > [dict getdef $seen $chat 0]} {
            dict set seen $chat $ts
        }
    }
    # In time order, rows of one stamp as they came (lsort is stable).
    dict for {chat rs} $chats {
        dict set chats $chat {}
        dict set chats $chat [lsort -integer -index $tsAt $rs]
        unset rs
    }
    dict for {chat from} $unreadFrom {
        if {[dict getdef $read $chat 0] >= $from} {
            # Read below the first unread: the point stops just before it.
            set below 0
            foreach r [dict get $chats $chat] {
                set t [lindex $r $tsAt]
                if {$t >= $from} break
                if {[lindex $r $ownAt] eq ""} { set below $t }
            }
            if {$below} { dict set read $chat $below } else { dict unset read $chat }
        }
    }
    dict set plan chats $chats
    dict set plan read $read
    dict set plan seen $seen
    dict incr plan skipped $skipped
}

# A message row of the plan as a list of RowFields (timestamp first), and
# back to messagestore's dict under its chat.
proc ::tacky_ceb::Pack {row} {
    variable RowFields
    lmap k $RowFields { dict get $row $k }
}
proc ::tacky_ceb::Unpack {chat packed} {
    variable RowFields
    set row [dict create chat_jid $chat]
    foreach k $RowFields v $packed { dict set row $k $v }
    return $row
}

# One copy of a text the rows repeat (a chat, a sender, a resource): a
# backup of years holds a few thousand of them a million times.
proc ::tacky_ceb::Intern {text} {
    variable Interned
    if {[dict exists $Interned $text]} { return [dict get $Interned $text] }
    if {[dict size $Interned] < 100000} { dict set Interned $text $text }
    return $text
}

# One message: {chat row read displayed}, "" for one not imported.
proc ::tacky_ceb::MessageRow {m convs me} {
    set g [lambda {m k} { dict getdef $m $k "" }]
    set conv [dict getdef $convs [{*}$g $m conversationUuid] ""]
    if {$conv eq ""} { return "" }
    # A message deleted (retracted) in Conversations, a status line, a
    # call, a room's private message: not imported.
    if {[{*}$g $m deleted] ni {"" 0}} { return "" }
    set type [{*}$g $m type]
    if {$type eq ""} { set type 0 }
    if {$type ni {0 1 2}} { return "" }
    set enc [{*}$g $m encryption]
    if {$enc eq ""} { set enc 0 }
    switch -- $enc {
        0 - 3 { set encryption "" }
        5 { set encryption omemo }
        default { return "" }
    }
    set time [{*}$g $m timeSent]
    if {![regexp {^[0-9]{1,15}$} $time] || $time == 0} { return "" }
    set ts [expr {$time * 1000}]
    set status [{*}$g $m status]
    if {![string is entier -strict $status]} { return "" }
    set incoming [expr {$status == 0}]

    set contact [{*}$g $m counterpart]
    set convJid [dict getdef $conv contactJid ""]
    if {$convJid eq "" || ![jid valid $convJid]} { return "" }
    set room [expr {[dict getdef $conv mode 0] eq "1"}]
    set bare [jid norm [jid bare $convJid]]
    set chat [if {$room} {string cat "$bare?join"} else {string cat $bare}]
    if {$contact ne "" && ![jid valid $contact]} { set contact "" }

    set body [{*}$g $m body]
    set attachments ""
    if {$type in {1 2}} {
        # FileParams: url|size|width|height|runtime, or the size alone and
        # no url for a file that never left the device that had it.
        set parts [split $body |]
        set url [string trim [lindex $parts 0]]
        if {![is_remote_attachment_url $url]} { return "" }
        set att [attachment_dict $url]
        set size [lindex $parts 1]
        if {[regexp {^[0-9]{1,18}$} $size]} { dict set att size [expr {$size}] }
        if {[llength $parts] >= 4} {
            foreach k {width height} v [lrange $parts 2 3] {
                if {[regexp {^[0-9]{1,6}$} $v]} { dict set att $k [expr {$v}] }
            }
        }
        set attachments [list $att]
        set body $url
    } elseif {[string trim $body] eq ""} {
        return ""
    }

    set serverId [{*}$g $m serverMsgId]
    set remoteId [{*}$g $m remoteMsgId]
    set chat [Intern $chat]
    set row [dict create chat_jid $chat timestamp $ts body $body attachments $attachments \
        server_id $serverId encryption $encryption eph_ttl 0 own_id "" origin_id "" \
        from_jid "" from_resource "" occupant_id [Intern [{*}$g $m occupantId]] server_status "" \
        sender_fp ""]
    if {$incoming} {
        if {$room} {
            if {$contact eq "" || [jid resource $contact] eq ""} { return "" }
            dict set row from_jid [string cat [jid norm [jid bare $contact]] / [jid resource $contact]]
        } else {
            set who [if {$contact eq ""} {string cat $bare} else {jid norm [jid bare $contact]}]
            dict set row from_jid $who
            if {$contact ne ""} { dict set row from_resource [jid resource $contact] }
        }
        dict set row origin_id $remoteId
        if {$encryption eq "omemo"} {
            set fp [string tolower [{*}$g $m axolotl_fingerprint]]
            if {[regexp {^(05)?([0-9a-f]{64})$} $fp -> - pin]} { dict set row sender_fp $pin }
        }
    } else {
        # MessageGenerator: our stanza's id and origin-id are the uuid,
        # remoteMsgId a copy's id from another device.
        set id [if {$remoteId ne ""} {string cat $remoteId} else {{*}$g $m uuid}]
        dict set row own_id $id
        dict set row origin_id $id
        if {$room} {
            set nick [if {$contact ne ""} {jid resource $contact}]
            dict set row from_jid [if {$nick eq ""} {jid norm [jid bare $convJid]} else {string cat "[jid norm [jid bare $convJid]]/$nick"}]
        } else {
            dict set row from_jid $me
        }
        if {$status in {1 3 5 6}} { dict set row server_status failed }
    }
    dict set row from_jid [Intern [dict get $row from_jid]]
    dict set row from_resource [Intern [dict get $row from_resource]]
    set isRead [expr {[{*}$g $m read] ni {"" 0}}]
    list $chat [Pack $row] $isRead [expr {$status == 8}]
}

# ---- OMEMO -----------------------------------------------------------------

# The device of the backup, as tacky-omemo keeps it, or "" for none.
proc ::tacky_ceb::Omemo {acc me prekeys signed sessions identities} {
    variable Trust
    set keys [dict getdef $acc keys ""]
    set device ""
    if {$keys ne "" && ![catch {tacky::core::json::parse -null "" $keys} k] && ![catch {dict size $k}]} {
        set device [dict getdef $k axolotl_reg_id ""]
    }
    if {$device eq ""} { return "" }
    if {![regexp {^[0-9]{1,10}$} $device] || $device < 1 || $device > 0x7fffffff} {
        Fail OMEMO "the account's OMEMO device id is not one"
    }
    set device [expr {$device}]
    # Our identity: the identities row with ownkey 1 under our JID.
    set own ""
    foreach r $identities {
        if {[dict getdef $r ownkey 0] ni {"" 0} && ![catch {jid norm [dict getdef $r name ""]} n] && $n eq $me} {
            set own $r
        }
    }
    if {$own eq ""} {
        # Conversations made no identity yet (OMEMO never initialised): a
        # new device is made at the first connect, as for a new account.
        return ""
    }
    set f [PbFields [UnB64 [dict getdef $own key ""] "our identity"] "our identity"]
    set idPub [Pub [PbGet $f 1 2] "our identity"]
    set idSec [Secret [PbGet $f 2 2] "our identity"]
    Pair $idSec $idPub "our identity"

    # The signed pre-keys, newest first by their stamp, then id: the
    # newest is the current one, the one before it the previous.
    set spks {}
    foreach r $signed {
        set f [PbFields [UnB64 [dict getdef $r key ""] "a signed pre-key"] "a signed pre-key"]
        set id [Uint32 [PbGet $f 1 0 0] "a signed pre-key's id"]
        set pub [Pub [PbGet $f 2 2] "a signed pre-key"]
        set sec [Secret [PbGet $f 3 2] "a signed pre-key"]
        set sig [PbGet $f 4 2]
        if {[string length $sig] != 64} { Fail OMEMO "a signed pre-key's signature is not 64 bytes" }
        Pair $sec $pub "signed pre-key $id"
        set stamp 0
        set raw [PbGet $f 5 1]
        if {$raw ne ""} { binary scan $raw wu stamp }
        if {$id == 0} continue
        lappend spks [list $stamp $id $sec $sig]
    }
    if {![llength $spks]} { Fail OMEMO "the backup has an OMEMO identity but no signed pre-key" }
    set spks [lsort -decreasing -integer -index 0 [lsort -decreasing -integer -index 1 $spks]]
    set spks [lrange $spks 0 1]
    set spkIds [lmap s $spks { lindex $s 1 }]
    set pks {}
    set dropped 0
    set seenIds {}
    foreach r $prekeys {
        set f [PbFields [UnB64 [dict getdef $r key ""] "a pre-key"] "a pre-key"]
        set id [Uint32 [PbGet $f 1 0 0] "a pre-key's id"]
        set pub [Pub [PbGet $f 2 2] "a pre-key"]
        set sec [Secret [PbGet $f 3 2] "a pre-key"]
        Pair $sec $pub "pre-key $id"
        # tacky-omemo numbers both kinds from one counter: a pre-key whose
        # id a signed pre-key has, or one seen twice, is left out.
        if {$id == 0 || $id in $spkIds || [dict exists $seenIds $id]} { incr dropped; continue }
        dict set seenIds $id 1
        lappend pks [list $id $sec]
    }
    set maxId [tcl::mathfunc::max 0 {*}$spkIds {*}[dict keys $seenIds]]
    # store.rs to_bytes: 1 identity secret, 2 the signed pre-key {1 id, 2
    # secret, 3 signature} (no 4: from_bytes signs it for OMEMO 2), 3 the
    # previous one, 4 each pre-key {1 id, 2 secret}, 5 the next id.
    set store [PbBytes 1 $idSec]
    lassign [lindex $spks 0] stamp id sec sig
    set rotated [expr {$stamp / 1000}]
    append store [PbBytes 2 [string cat [PbUint 1 $id] [PbBytes 2 $sec] [PbBytes 3 $sig]]]
    if {[llength $spks] > 1} {
        lassign [lindex $spks 1] - id sec sig
        append store [PbBytes 3 [string cat [PbUint 1 $id] [PbBytes 2 $sec] [PbBytes 3 $sig]]]
    }
    foreach p $pks {
        lassign $p id sec
        append store [PbBytes 4 [string cat [PbUint 1 $id] [PbBytes 2 $sec]]]
    }
    append store [PbUint 5 [expr {$maxId + 1}]]
    if {[OmemoPresent]} {
        if {[catch {tacky::omemo::ratchet store from_bytes $store} h]} {
            Fail OMEMO "the backup's OMEMO keys do not hold together: $h"
        }
        tacky::omemo::ratchet store free $h
    }

    # The trust of each peer key, by {jid pin}.
    set trustOf [dict create]
    foreach r $identities {
        if {[dict getdef $r ownkey 0] ni {"" 0}} continue
        if {[catch {jid norm [dict getdef $r name ""]} jid]} continue
        set key [dict getdef $r key ""]
        set pin ""
        if {$key ne "" && ![catch {Pub [UnB64 $key "an identity"] "an identity"} raw]} {
            set pin [binary encode hex $raw]
        } elseif {[regexp {^(?:05)?([0-9a-fA-F]{64})$} [dict getdef $r fingerprint ""] -> hex]} {
            set pin [string tolower $hex]
        }
        if {$pin eq ""} continue
        set t [dict getdef $Trust [string toupper [dict getdef $r trust ""]] {undecided 0}]
        set at [dict getdef $r last_activation ""]
        set at [expr {[regexp {^[0-9]{1,15}$} $at] ? $at / 1000 : 0}]
        dict set trustOf [list $jid $pin] [list {*}$t $at]
    }

    set out {}
    set devs {}
    set bound [dict create]
    set skippedSessions 0
    Phase omemo [llength $sessions]
    set checked 0
    foreach r $sessions {
        Tick [incr checked]
        set dev [dict getdef $r device_id ""]
        if {[catch {jid norm [dict getdef $r name ""]} jid] || [jid resource $jid] ne ""
                || ![regexp {^[0-9]{1,10}$} $dev] || $dev < 1 || $dev > 0x7fffffff} {
            incr skippedSessions
            continue
        }
        set dev [expr {$dev}]
        if {$jid eq $me && $dev == $device} continue
        if {[catch {SessionBytes [UnB64 [dict getdef $r key ""] "a session"]} conv]} {
            incr skippedSessions
            continue
        }
        lassign $conv bytes remote
        if {[OmemoPresent]} {
            if {[catch {tacky::omemo::ratchet session from_bytes $bytes} h]} {
                incr skippedSessions
                continue
            }
            tacky::omemo::ratchet session free $h
        }
        lappend out [list $jid $dev $bytes]
        set pin [binary encode hex $remote]
        lassign [dict getdef $trustOf [list $jid $pin] {undecided 0 0}] trust blind at
        # Conversations' TRUSTED of our own device may be its blind trust's
        # as well as the user's, and an own device is trusted here only
        # through a comparison (pte_seal OwnDeviceVerified, since 1.4.0):
        # it comes in undecided, for the verify window on this device.
        if {$jid eq $me && $trust eq "trusted" && $blind} {
            set trust undecided
            set blind 0
        }
        dict set bound [list $jid $pin] 1
        set row [dict create key $pin trust $trust new_key "" proven {legacy} \
            first_seen $at last_active $at]
        if {$blind} { dict set row blind 1 }
        lappend devs [list $jid $dev $row]
    }
    set unbound 0
    foreach k [dict keys $trustOf] {
        if {![dict exists $bound $k]} { incr unbound }
    }
    dict create device $device public $idPub store $store rotated $rotated \
        sessions $out devices $devs unbound $unbound dropped_prekeys $dropped \
        sessions_skipped $skippedSessions
}

proc ::tacky_ceb::OmemoPresent {} {
    expr {[package provide tacky::omemo] ni {"" 0.0}}
}

# A libsignal SessionRecord as tacky-omemo's session record (session.rs
# to_bytes, format 2, OMEMO 0.3): {bytes remoteIdentity}.
proc ::tacky_ceb::SessionBytes {record} {
    set f [PbFields $record "a session"]
    set current [PbGet $f 1 2]
    if {$current eq ""} { Fail OMEMO "a session with no state" }
    lassign [StateBytes $current] state remote accepted
    set out $state
    append out [PbUint 14 2] [PbUint 15 1]
    set bases {}
    if {$accepted ne ""} { lappend bases $accepted }
    foreach prev [PbAll $f 2 2] {
        if {[catch {StateBytes $prev} p]} continue
        lassign $p pstate premote paccepted
        if {$premote ne $remote} continue
        append out [PbBytes 16 $pstate]
        if {$paccepted ne "" && $paccepted ni $bases} { lappend bases $paccepted }
        break
    }
    foreach b $bases { append out [PbBytes 17 $b] }
    list $out $remote
}

# One SessionStructure as fields 1 to 13 of a tacky-omemo session:
# {bytes remoteIdentity acceptedBase}.
proc ::tacky_ceb::StateBytes {ss} {
    set f [PbFields $ss "a session"]
    set version [PbGet $f 1 0 0]
    if {$version != 3} { Fail OMEMO "a session of version $version" }
    set remote [Pub [PbGet $f 3 2] "a session's peer identity"]
    set root [Key32 [PbGet $f 4 2] "a session's root key"]
    set previousCounter [Uint32 [PbGet $f 5 0 0] "a session's counter"]
    set sender [PbGet $f 6 2]
    if {$sender eq ""} { Fail OMEMO "a session with no sending chain" }
    set sf [PbFields $sender "a session"]
    set ratchetPub [Pub [PbGet $sf 1 2] "a session's ratchet key"]
    set ratchetSec [Secret [PbGet $sf 2 2] "a session's ratchet key"]
    Pair $ratchetSec $ratchetPub "a session's ratchet key"
    lassign [ChainKey [PbGet $sf 3 2]] sendIndex sendKey
    set theirs ""
    set recvKey [string repeat \0 32]
    set recvIndex 0
    set chains [PbAll $f 7 2]
    if {[llength $chains]} {
        # The newest receiving chain is the last (SessionState
        # addReceiverChain appends, and drops the first past five).
        set rf [PbFields [lindex $chains end] "a session"]
        set theirs [Pub [PbGet $rf 1 2] "a session's peer ratchet key"]
        lassign [ChainKey [PbGet $rf 3 2]] recvIndex recvKey
    }
    set pending ""
    set pp [PbGet $f 9 2]
    if {$pp ne ""} {
        set pf [PbFields $pp "a session"]
        set base [Pub [PbGet $pf 2 2] "a session's base key"]
        set spk [Uint32 [PbGet $pf 3 0 ""] "a session's signed pre-key id"]
        set pending [string cat [PbBytes 1 $base] [PbUint 3 $spk]]
        set pk [PbGet $pf 1 0 ""]
        if {$pk ne ""} { append pending [PbUint 2 [Uint32 $pk "a session's pre-key id"]] }
    }
    set accepted ""
    set alice [PbGet $f 13 2]
    if {$alice ne "" && $pending eq ""} { set accepted [Pub $alice "a session's base key"] }
    set out [string cat [PbBytes 1 $remote] [PbBytes 2 $root] [PbBytes 3 $ratchetSec] \
        [PbBytes 4 $sendKey] [PbUint 5 $sendIndex] [PbUint 6 $previousCounter]]
    if {$theirs ne ""} { append out [PbBytes 7 $theirs] }
    append out [PbBytes 8 $recvKey] [PbUint 9 $recvIndex]
    if {$pending ne ""} { append out [PbBytes 11 $pending] }
    if {$accepted ne ""} { append out [PbBytes 12 $accepted] }
    append out [PbUint 13 0]
    list $out $remote $accepted
}

proc ::tacky_ceb::ChainKey {bytes} {
    if {$bytes eq ""} { Fail OMEMO "a session chain with no key" }
    set f [PbFields $bytes "a session"]
    list [Uint32 [PbGet $f 1 0 0] "a chain's index"] [Key32 [PbGet $f 2 2] "a chain key"]
}

# ---------------------------------------------------------------------------
# applying: the plan into an account's store
# ---------------------------------------------------------------------------

# The OMEMO identity the account has here: {device D public P}, "" for none.
proc ::tacky_ceb::OmemoHere {client} {
    set store [$client store]
    set acc [$client account_id]
    set bytes [$store module_get $acc omemo ratchet]
    if {$bytes eq ""} { return "" }
    set own [$store module_get_text $acc omemo own]
    set pub ""
    if {[OmemoPresent] && ![catch {tacky::omemo::ratchet store from_bytes $bytes} h]} {
        catch {set pub [tacky::omemo::ratchet store identity $h]}
        tacky::omemo::ratchet store free $h
    }
    dict create device [dict getdef $own device 0] public $pub
}

# Write $plan into $client's store. -omemo: replace (the backup's identity
# goes in, any here before it goes: every row of the omemo module but the
# device/ and pending/ rows the backup has none for; a device the user
# refused here, untrusted or compromised, stays refused whatever the
# backup says of it), keep (the identity here stays and the backup's is
# left out), skip (no OMEMO in the plan).
# The summary: {messages N duplicates N chats N omemo imported|kept|none
# device D sessions N devices N}.
proc ::tacky_ceb::Apply {client plan args} {
    variable Batch
    set mode [dict getdef $args -omemo replace]
    set omemo [dict get $plan omemo]
    set summary [dict create messages 0 duplicates 0 chats 0 omemo none device 0 \
        sessions 0 devices 0 skipped [dict get $plan skipped]]
    if {$omemo ne "" && $mode eq "replace"} {
        WriteOmemo $client $omemo
        dict set summary omemo imported
        dict set summary device [dict get $omemo device]
        dict set summary sessions [llength [dict get $omemo sessions]]
        dict set summary devices [llength [dict get $omemo devices]]
    } elseif {$omemo ne "" && $mode eq "keep"} {
        dict set summary omemo kept
    }
    set ms [list $client message messagestore]
    set total [MessageCount $plan]
    set done 0
    Phase messages $total
    dict for {chat rows} [dict get $plan chats] {
        set stored 0
        for {set i 0} {$i < [llength $rows]} {incr i $Batch} {
            set batch [lmap p [lrange $rows $i [expr {$i + $Batch - 1}]] { Unpack $chat $p }]
            set r [{*}$ms store $batch]
            incr stored [llength [dict get $r inserted]]
            dict incr summary duplicates [expr {[llength $batch] - [llength [dict get $r inserted]]}]
            Tick [incr done [llength $batch]]
        }
        dict incr summary messages $stored
        if {$stored} { dict incr summary chats }
        # The read point, a millisecond's room above the stamp (a row a
        # store bumped stays under it).
        set readTs [dict getdef [dict get $plan read] $chat 0]
        if {$readTs} { {*}$ms markOwnRead $chat [expr {$readTs + 999}] }
        set seenTs [dict getdef [dict get $plan seen] $chat 0]
        if {$seenTs} { {*}$ms markReadUpTo $chat [expr {$seenTs + 999}] }
    }
    jlog inform "Conversations backup imported: [dict get $summary messages] message(s) in\
        [dict get $summary chats] chat(s), [dict get $summary duplicates] already here,\
        OMEMO [dict get $summary omemo]"
    return $summary
}

proc ::tacky_ceb::WriteOmemo {client omemo} {
    set store [$client store]
    set acc [$client account_id]
    set m omemo
    set ops {}
    set incoming [dict create]
    foreach d [dict get $omemo devices] {
        lassign $d jid dev row
        dict set incoming device/$jid/$dev 1
    }
    # What the user refused here stays refused: a device row here that is
    # untrusted or compromised, or a refusal made before the device's key
    # came (pending/), keeps its word over the backup's TRUSTED or VERIFIED
    # for that device. The import lowers a trust; it never raises one the
    # user took away here.
    set refused [dict create]
    set here [dict create]
    foreach {key value} [$store module_prefix $acc $m] {
        # A device row stays unless the backup's takes its place; a choice
        # made before a device's key came is the row's once the backup
        # brings it.
        if {[string match device/* $key]} {
            if {[dict exists $incoming $key]
                    && ![catch {encoding convertfrom utf-8 $value} hr]
                    && ![catch {dict size $hr}]} {
                dict set here $key $hr
                if {[dict getdef $hr trust ""] in {untrusted compromised}} {
                    dict set refused $key [dict get $hr trust]
                }
            }
            continue
        }
        if {[regexp {^pending/(.+)/([0-9]+)$} $key -> pj pd]} {
            if {![dict exists $incoming device/$pj/$pd]} continue
            set t [encoding convertfrom utf-8 $value]
            if {$t in {untrusted compromised} && ![dict exists $refused device/$pj/$pd]} {
                dict set refused device/$pj/$pd $t
            }
        }
        lappend ops [::tacky::core::storage::op_module_delete $acc $m $key]
    }
    lappend ops [::tacky::core::storage::op_module_put $acc $m ratchet [dict get $omemo store]]
    lappend ops [::tacky::core::storage::op_module_put_text $acc $m own \
        [dict create device [dict get $omemo device] rotated [dict get $omemo rotated]]]
    # A device pinned here to another key than the backup's keeps its pin
    # and the user's trust (omemo.tcl invariant 1: only the user, or blind
    # trust, replaces a pinned key): the backup's key is recorded beside it
    # as new_key, where none is yet, an undecided row becomes compromised,
    # as KeyChanged does, and the backup's session with that device, bound
    # to the other key, is left out. A row with the same key keeps what the
    # backup does not know: its OMEMO 2 key, the protocols that proved it,
    # its earlier first sighting and a key change it recorded.
    set changed [dict create]
    set rows {}
    foreach d [dict get $omemo devices] {
        lassign $d jid dev row
        set k device/$jid/$dev
        set old [dict getdef $here $k ""]
        set pin [if {$old eq ""} {string cat ""} else {dict getdef $old key ""}]
        if {$pin ne "" && $pin ne [dict get $row key]} {
            dict set changed $k 1
            set theirs [dict get $row key]
            set row $old
            if {[dict getdef $row new_key ""] eq ""} { dict set row new_key $theirs }
            if {[dict getdef $row trust undecided] eq "undecided"} { dict set row trust compromised }
            jlog warn "Conversations backup: OMEMO $jid/$dev has another identity key here;\
                the pin and its trust kept, the backup's key recorded as new_key, its session left out"
            lappend rows [list $k $row]
            continue
        }
        if {[dict exists $refused $k] && [dict get $row trust] ne "compromised"} {
            set row [dict remove [dict replace $row trust [dict get $refused $k]] blind]
        }
        if {$pin ne ""} {
            foreach f {key_v2 new_key} {
                if {[dict getdef $old $f ""] ne ""} { dict set row $f [dict get $old $f] }
            }
            dict set row proven [lsort -unique [concat [dict getdef $row proven {}] \
                [dict getdef $old proven {}]]]
            set a [dict getdef $old first_seen 0]
            if {[string is entier -strict $a] && $a > 0
                    && ($a < [dict getdef $row first_seen 0] || [dict getdef $row first_seen 0] == 0)} {
                dict set row first_seen $a
            }
            set a [dict getdef $old last_active 0]
            if {[string is entier -strict $a] && $a > [dict getdef $row last_active 0]} {
                dict set row last_active $a
            }
        }
        lappend rows [list $k $row]
    }
    foreach s [dict get $omemo sessions] {
        lassign $s jid dev bytes
        if {[dict exists $changed device/$jid/$dev]} continue
        lappend ops [::tacky::core::storage::op_module_put $acc $m session/legacy/$jid/$dev $bytes]
    }
    foreach r $rows {
        lassign $r k row
        lappend ops [::tacky::core::storage::op_module_put_text $acc $m $k $row]
    }
    $store commit $ops
    # The module reads the identity from its rows again (a new account's has
    # none loaded yet; one replaced lets go of the old).
    $client omemo reloadIdentity
}
