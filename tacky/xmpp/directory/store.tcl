# store.tcl - the people directory's own SQLite file (directory.tcl's
# header is the package's contract; README.md says what is kept and why).
#
# One table, one row per listed JID:
#
#   people(jid TEXT PRIMARY KEY, name, name_folded, phone_normalised, code,
#          provisioned, phone_provisioned, listed_at)
#
# name_folded is the name in lower case with every run of white space and
# hyphens one space, what a name search runs its prefixes against;
# phone_normalised is `phone`'s answer; code is unique among the rows that
# have one (a partial unique index). provisioned is 1 for a row an import
# wrote: its name and code are the registry's, and so is its phone when
# phone_provisioned is 1. listed_at is seconds since the epoch.
#
# The file is plain SQLite (the sqlite3 package with no key: SQLCipher
# without a key is SQLite), in WAL mode with a busy timeout, so an import
# from a second process runs beside a serving component.

namespace eval ::tacky::xmpp::directory {
    variable N 0
    # store -> {country_code CC}
    variable Stores
    array set Stores {}
    # At most this many rows answer one search.
    variable MAX_RESULTS 30
    variable MAX_NAME 200
    variable MAX_CODE 64
}

proc ::tacky::xmpp::directory::open {path args} {
    variable N
    variable Stores
    set cc ""
    foreach {k v} $args {
        switch -- $k {
            -country-code { set cc $v }
            default { error "open: unknown option $k (-country-code)" }
        }
    }
    set cc [string trimleft [string trim $cc] +]
    if {$cc ne "" && ![regexp {^[1-9][0-9]{0,2}$} $cc]} {
        error "open: -country-code is one to three digits, not \"$cc\""
    }
    set S ::tacky::xmpp::directory::store[incr N]
    sqlite3 $S $path
    $S timeout 5000
    $S eval {
        PRAGMA journal_mode = WAL;
        CREATE TABLE IF NOT EXISTS people (
            jid TEXT PRIMARY KEY,
            name TEXT NOT NULL DEFAULT '',
            name_folded TEXT NOT NULL DEFAULT '',
            phone_normalised TEXT,
            code TEXT,
            provisioned INTEGER NOT NULL DEFAULT 0,
            phone_provisioned INTEGER NOT NULL DEFAULT 0,
            listed_at INTEGER NOT NULL
        );
        CREATE UNIQUE INDEX IF NOT EXISTS people_code ON people(code) WHERE code IS NOT NULL;
        CREATE INDEX IF NOT EXISTS people_phone ON people(phone_normalised);
        PRAGMA user_version = 1;
    }
    set Stores($S) [dict create country_code $cc]
    return $S
}

proc ::tacky::xmpp::directory::close {S} {
    variable Stores
    Store $S
    unset Stores($S)
    $S close
}

# The store's handle checked; an unknown one is an error.
proc ::tacky::xmpp::directory::Store {S} {
    variable Stores
    if {![info exists Stores($S)]} { error "not a directory store: $S" }
    return $Stores($S)
}

# A phone number as the store keeps it: "+" and its digits. Spaces, dots,
# hyphens and brackets are dropped; anything else is not a number. A "+" or
# "00" in front is international; without, a number that starts with the
# country code and is long enough to hold one is international too, and any
# other is national: one leading 0 (a trunk prefix) dropped and the country
# code put in front. Without a country code every number is international.
# Between 7 and 15 digits (E.164); anything else is an error.
proc ::tacky::xmpp::directory::phone {text {cc ""}} {
    set t [string trim $text]
    if {![regexp {^\+?[0-9 .()/-]+$} $t]} { error "not a phone number" }
    set plus [string match +* $t]
    set digits [regsub -all {[^0-9]} $t ""]
    set cc [string trimleft $cc +]
    if {$plus} {
        set n $digits
    } elseif {[string match 00* $digits]} {
        set n [string range $digits 2 end]
    } elseif {$cc eq ""} {
        set n $digits
    } elseif {[string match $cc* $digits] && [string length $digits] >= [string length $cc] + 7} {
        set n $digits
    } else {
        if {[string match 0* $digits]} { set digits [string range $digits 1 end] }
        set n $cc$digits
    }
    if {[string length $n] < 7 || [string length $n] > 15 || [string match 0* $n]} {
        error "not a phone number"
    }
    return +$n
}

# A name as a search matches it: lower case, words split on white space and
# hyphens, one space between them.
proc ::tacky::xmpp::directory::Fold {name} {
    return [join [regexp -all -inline {[^\s\-‐‑–—]+} [string tolower $name]] " "]
}

# A personal code as given, trimmed; one with white space or control
# characters inside, or longer than MAX_CODE, is an error.
proc ::tacky::xmpp::directory::Code {text} {
    variable MAX_CODE
    set c [string trim $text]
    if {[string length $c] > $MAX_CODE || ![regexp {^[[:graph:]]*$} $c]} {
        error "not a personal code"
    }
    return $c
}

proc ::tacky::xmpp::directory::Name {text} {
    variable MAX_NAME
    set n [join [regexp -all -inline {\S+} $text] " "]
    if {[string length $n] > $MAX_NAME || [regexp {[[:cntrl:]]} $n]} {
        error "the name is too long"
    }
    return $n
}

proc ::tacky::xmpp::directory::LikeEscape {s} {
    return [string map {\\ \\\\ % \\% _ \\_} $s]
}

# search S {name N phone P code C} -> {{jid J name N} ..}, at most
# MAX_RESULTS, sorted by name. Every criterion given must hold; a name
# matches when each of the query's words starts one of the listed name's
# words, case aside; a phone matches its normalised form exactly, a code
# exactly. Nothing given (or only blanks) answers nothing; a phone that is
# no phone number matches nobody.
proc ::tacky::xmpp::directory::search {S criteria} {
    variable MAX_RESULTS
    set cc [dict get [Store $S] country_code]
    set where {}
    set n 0
    if {[dict exists $criteria name]} {
        foreach w [split [Fold [dict get $criteria name]] " "] {
            if {$w eq ""} continue
            set p[incr n] "% [LikeEscape $w]%"
            lappend where "(' ' || name_folded) LIKE \$p$n ESCAPE '\\'"
        }
    }
    if {[dict exists $criteria phone] && [string trim [dict get $criteria phone]] ne ""} {
        if {[catch {phone [dict get $criteria phone] $cc} ph]} { return {} }
        set p[incr n] $ph
        lappend where "phone_normalised = \$p$n"
    }
    if {[dict exists $criteria code] && [string trim [dict get $criteria code]] ne ""} {
        if {[catch {Code [dict get $criteria code]} c]} { return {} }
        set p[incr n] $c
        lappend where "code = \$p$n"
    }
    if {![llength $where]} { return {} }
    set out {}
    $S eval "SELECT jid, name FROM people WHERE [join $where { AND }]
             ORDER BY name_folded, jid LIMIT $MAX_RESULTS" {
        lappend out [dict create jid $jid name $name]
    }
    return $out
}

# entry S JID -> {jid name phone code provisioned phone_provisioned
# listed_at}, or "" when JID is not listed.
proc ::tacky::xmpp::directory::entry {S jid} {
    Store $S
    set out ""
    $S eval {SELECT * FROM people WHERE jid = $jid} r {
        set out [dict create jid $r(jid) name $r(name) phone $r(phone_normalised) \
            code $r(code) provisioned $r(provisioned) \
            phone_provisioned $r(phone_provisioned) listed_at $r(listed_at)]
    }
    return $out
}

# listing S JID {name N phone P code C} ?-self-phone 1? ?-self-code 1?:
# JID lists itself. A key left out or blank is not listed. A phone and a
# code are the person's claims, checked by nobody: one the registry gave
# another JID (a provisioned row's code, or its phone_provisioned phone)
# is refused, and with -self-phone 0 or -self-code 0 a person lists no
# phone or code of their own, only the one the registry gave them.
# Refusals raise ::tacky::xmpp::fail: bad-request (nothing to list, or a
# value that is not one), conflict (another JID holds the code, or the
# registry gave the phone to another JID), not-allowed (a provisioned
# field changed, or a phone or code the options keep to the registry).
proc ::tacky::xmpp::directory::listing {S jid fields args} {
    set selfPhone 1; set selfCode 1
    foreach {k v} $args {
        switch -- $k {
            -self-phone { set selfPhone [expr {$v ? 1 : 0}] }
            -self-code { set selfCode [expr {$v ? 1 : 0}] }
            default { error "listing: unknown option $k (-self-phone, -self-code)" }
        }
    }
    set cc [dict get [Store $S] country_code]
    set name ""; set ph ""; set code ""
    if {[dict exists $fields name]} {
        if {[catch {Name [dict get $fields name]} name]} {
            ::tacky::xmpp::fail bad-request -text "The name is too long"
        }
    }
    if {[dict exists $fields phone] && [string trim [dict get $fields phone]] ne ""} {
        if {[catch {phone [dict get $fields phone] $cc} ph]} {
            ::tacky::xmpp::fail bad-request -text "Not a phone number"
        }
    }
    if {[dict exists $fields code]} {
        if {[catch {Code [dict get $fields code]} code]} {
            ::tacky::xmpp::fail bad-request -text "Not a personal code"
        }
    }
    set old [entry $S $jid]
    set prov [expr {$old ne "" && [dict get $old provisioned]}]
    if {$ph ne "" && !$selfPhone && !($prov && [dict get $old phone_provisioned]
                                     && $ph eq [dict get $old phone])} {
        ::tacky::xmpp::fail not-allowed -text "Phone numbers are listed from the registry only"
    }
    if {$code ne "" && !$selfCode && !($prov && $code eq [dict get $old code])} {
        ::tacky::xmpp::fail not-allowed -text "Personal codes are listed from the registry only"
    }
    if {$ph ne "" && [$S exists {SELECT 1 FROM people WHERE phone_normalised = $ph
                                 AND phone_provisioned = 1 AND jid <> $jid}]} {
        ::tacky::xmpp::fail conflict -text "This phone number is the registry's for another account"
    }
    if {$prov} {
        # The registry's row: its name and code stay; its phone too when
        # the registry gave one, else the person's own to set or clear.
        foreach {k v} [list name $name code $code] {
            if {$v ne "" && $v ne [dict get $old $k]} {
                ::tacky::xmpp::fail not-allowed -text "The $k is the registry's and cannot be changed"
            }
        }
        if {[dict get $old phone_provisioned]} {
            if {$ph ne "" && $ph ne [dict get $old phone]} {
                ::tacky::xmpp::fail not-allowed -text "The phone is the registry's and cannot be changed"
            }
            return
        }
        set now [tacky::clock seconds]
        $S eval {UPDATE people SET phone_normalised = nullif($ph, ''), listed_at = $now
                 WHERE jid = $jid}
        return
    }
    if {$name eq "" && $ph eq "" && $code eq ""} {
        ::tacky::xmpp::fail bad-request -text "Nothing to list"
    }
    if {$code ne ""} {
        set holder [$S onecolumn {SELECT jid FROM people WHERE code = $code}]
        if {$holder ne "" && $holder ne $jid} {
            ::tacky::xmpp::fail conflict -text "This personal code is listed by another account"
        }
    }
    set now [tacky::clock seconds]
    set folded [Fold $name]
    $S eval {
        INSERT INTO people (jid, name, name_folded, phone_normalised, code, provisioned,
                            phone_provisioned, listed_at)
        VALUES ($jid, $name, $folded, nullif($ph, ''), nullif($code, ''), 0, 0, $now)
        ON CONFLICT (jid) DO UPDATE SET name = excluded.name,
            name_folded = excluded.name_folded,
            phone_normalised = excluded.phone_normalised, code = excluded.code,
            listed_at = excluded.listed_at
    }
    return
}

# unlist S JID: the entry goes; a provisioned one is not-allowed. Unlisting
# what is not listed is no error.
proc ::tacky::xmpp::directory::unlist {S jid} {
    set old [entry $S $jid]
    if {$old eq ""} return
    if {[dict get $old provisioned]} {
        ::tacky::xmpp::fail not-allowed -text "This entry is the registry's and cannot be removed"
    }
    $S eval {DELETE FROM people WHERE jid = $jid}
    return
}

# import S CHANNEL -> {imported N}: the registry's rows, jid,name,phone,code
# (RFC 4180 CSV; a first line whose first field is "jid" is the header),
# written as provisioned in one transaction. The row of a JID already
# listed is overwritten with the registry's name and code, and its phone
# when the line has one (else the person's own phone stays); a code a
# self-listed JID holds goes to the line's JID, and a phone the line gives
# is taken from every other row that listed it as its own. Any bad line -- not four
# fields, no bare JID with a local part, a name, phone or code that is not
# one, a code two lines or a line and another provisioned row give -- fails
# the whole import: an error listing every bad line ("line N: why"), and
# nothing written.
proc ::tacky::xmpp::directory::import {S chan} {
    set cc [dict get [Store $S] country_code]
    set rows [ParseCsv [read $chan]]
    set bad {}
    set good {}
    set codes {}
    set codeLines {}
    set lineNo 0
    foreach r $rows {
        lassign $r lineNo fields
        if {$lineNo == [lindex $rows 0 0] && [string tolower [string trim [lindex $fields 0]]] eq "jid"} continue
        if {[llength $fields] == 1 && [string trim [lindex $fields 0]] eq ""} continue
        if {[llength $fields] != 4} { lappend bad "line $lineNo: [llength $fields] fields, not four"; continue }
        lassign $fields j name ph code
        set j [string trim $j]
        if {$j eq "" || ![jid valid $j] || [jid username $j] eq "" || [jid resource $j] ne ""} {
            lappend bad "line $lineNo: not a bare JID"; continue
        }
        set j [jid compared $j]
        if {[catch {Name $name} name]} { lappend bad "line $lineNo: the name is too long"; continue }
        if {[string trim $ph] ne ""} {
            if {[catch {phone $ph $cc} ph]} { lappend bad "line $lineNo: not a phone number"; continue }
        } else { set ph "" }
        if {[catch {Code $code} code]} { lappend bad "line $lineNo: not a personal code"; continue }
        if {$code ne ""} {
            if {[dict exists $codes $code] && [dict get $codes $code] ne $j} {
                lappend bad "line $lineNo: the code is line [dict get $codeLines $code]'s too"; continue
            }
            dict set codes $code $j
            dict set codeLines $code $lineNo
            set holder ""
            $S eval {SELECT jid AS h, provisioned AS p FROM people WHERE code = $code} {
                if {$p && $h ne $j} { set holder $h }
            }
            if {$holder ne ""} { lappend bad "line $lineNo: the code is provisioned for $holder"; continue }
        }
        lappend good [list $j $name $ph $code]
    }
    if {[llength $bad]} {
        return -code error -errorcode {TACKY DIRECTORY IMPORT} [join $bad \n]
    }
    set now [tacky::clock seconds]
    $S transaction {
        foreach g $good {
            lassign $g j name ph code
            set folded [Fold $name]
            if {$code ne ""} {
                $S eval {UPDATE people SET code = NULL WHERE code = $code AND jid <> $j}
            }
            if {$ph ne ""} {
                $S eval {UPDATE people SET phone_normalised = NULL
                         WHERE phone_normalised = $ph AND jid <> $j AND phone_provisioned = 0}
            }
            set pp [expr {$ph ne ""}]
            $S eval {
                INSERT INTO people (jid, name, name_folded, phone_normalised, code, provisioned,
                                    phone_provisioned, listed_at)
                VALUES ($j, $name, $folded, nullif($ph, ''), nullif($code, ''), 1, $pp, $now)
                ON CONFLICT (jid) DO UPDATE SET name = excluded.name,
                    name_folded = excluded.name_folded,
                    phone_normalised = CASE WHEN excluded.phone_provisioned
                        THEN excluded.phone_normalised ELSE people.phone_normalised END,
                    code = excluded.code, provisioned = 1,
                    phone_provisioned = excluded.phone_provisioned,
                    listed_at = excluded.listed_at
            }
        }
    }
    return [dict create imported [llength $good]]
}

# RFC 4180: {{LINE {field ..}} ..}, LINE the record's first line. Quoted
# fields may hold commas, doubled quotes and line breaks; CR LF and LF both
# end a record.
proc ::tacky::xmpp::directory::ParseCsv {text} {
    set rows {}
    set fields {}
    set field ""
    set quoted 0
    set line 1
    set start 1
    set n [string length $text]
    for {set i 0} {$i < $n} {incr i} {
        set c [string index $text $i]
        if {$quoted} {
            if {$c eq "\""} {
                if {[string index $text $i+1] eq "\""} { append field \"; incr i } else { set quoted 0 }
            } else {
                if {$c eq "\n"} { incr line }
                append field $c
            }
            continue
        }
        switch -- $c {
            "\"" { set quoted 1 }
            , { lappend fields $field; set field "" }
            "\r" {}
            "\n" {
                lappend fields $field
                lappend rows [list $start $fields]
                set fields {}; set field ""
                incr line
                set start $line
            }
            default { append field $c }
        }
    }
    if {$field ne "" || [llength $fields]} {
        lappend fields $field
        lappend rows [list $start $fields]
    }
    return $rows
}
