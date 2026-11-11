# Unit tests for FormatTimestampISO (inverse of ParseTimestamp)
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client

test format-timestamp-roundtrip {round-trip with fractional seconds} -body {
    set stamp "2024-06-15T12:30:00.123456Z"
    FormatTimestampISO [ParseTimestamp $stamp]
} -result {2024-06-15T12:30:00.123456Z}

test format-timestamp-no-fraction {zero fractional seconds omits decimal} -body {
    set stamp "2024-06-15T12:30:00Z"
    FormatTimestampISO [ParseTimestamp $stamp]
} -result {2024-06-15T12:30:00Z}

test format-timestamp-roundtrip-midnight {round-trip at midnight} -body {
    set stamp "2024-01-01T00:00:00Z"
    FormatTimestampISO [ParseTimestamp $stamp]
} -result {2024-01-01T00:00:00Z}

test parse-timestamp-positive-offset {a +hh:mm zone is taken off to reach UTC (XEP-0082)} -body {
    FormatTimestampISO [ParseTimestamp "2024-06-15T14:30:00+02:00"]
} -result {2024-06-15T12:30:00Z}

test parse-timestamp-negative-offset-with-fraction {a -hh:mm zone beside fractional seconds} -body {
    FormatTimestampISO [ParseTimestamp "2024-06-15T07:00:00.5-05:30"]
} -result {2024-06-15T12:30:00.500000Z}

test parse-timestamp-no-zone-is-utc {a stamp with no zone still reads as UTC} -body {
    FormatTimestampISO [ParseTimestamp "2024-06-15T12:30:00"]
} -result {2024-06-15T12:30:00Z}

test parse-timestamp-rejects-garbage {what is no XEP-0082 DateTime parses to ""} -body {
    lmap s {2024-06-15T12:30:00+2:00 2024-06-15 9999999999999-13-45T99:99:99Z "" 2024-06-15T12:30:00+25:00} {
        ParseTimestamp $s
    }
} -result {{} {} {} {} {}}

test parse-timestamp-proleptic-gregorian {a date before 1582 is read in the proleptic Gregorian calendar of XML Schema's dateTime, not the Julian one, through to 9999 (interop #29 B7-13)} -body {
    lmap s {0001-01-01T00:00:00Z 1000-03-01T10:00:00Z 1582-10-10T00:00:00Z 1969-12-31T23:59:59Z
            2000-02-29T12:00:00Z 9999-12-31T23:59:59Z} {
        expr {[ParseTimestamp $s] / 1000000}
    }
} -result {-62135596800 -30605090400 -12219724800 -1 951825600 253402300799}

test parse-timestamp-refuses-what-the-calendar-lacks {year 0000 (XML Schema 1.0 has none), a day the month lacks, 24:00, a minute or second past 59, year 10000 and lower-case t or z parse to "" (interop #29 B7-13)} -body {
    lmap s {0000-03-01T10:00:00Z 2024-02-30T00:00:00Z 2023-02-29T00:00:00Z 1900-02-29T00:00:00Z
            2024-04-31T00:00:00Z 2024-01-01T24:00:00Z 2024-01-01T00:60:00Z 2024-12-31T23:59:60Z
            10000-01-01T00:00:00Z 2024-01-01t00:00:00Z 2024-01-01T00:00:00z 2024-00-10T00:00:00Z} {
        ParseTimestamp $s
    }
} -result {{} {} {} {} {} {} {} {} {} {} {} {}}

test parse-timestamp-agrees-with-clock-after-1970 {for every stamp since 1970 the count agrees with clock scan's} -body {
    set bad {}
    for {set t 0} {$t < 4102444800} {incr t 7654321} {
        set s [clock format $t -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        if {[ParseTimestamp $s] != $t * 1000000} { lappend bad $s }
    }
    set bad
} -result {}

test trusted-stamp-before-1970-is-none {our own account's <delay/> naming year 0000 or a time before 1970 is no stamp (the row would be filed at the epoch), one in 2020 still is (interop #29 B7-13)} -body {
    lmap stamp {0000-03-01T10:00:00Z 1900-01-01T00:00:00Z 2020-01-01T00:00:00Z} {
        ::tacky_message::trusted_stamp [::tacky::core::xml::parse \
            "<message xmlns='jabber:client' from='user@test.example.com/other' to='user@test.example.com/res' type='chat'><body>x</body><delay xmlns='urn:xmpp:delay' from='user@test.example.com' stamp='$stamp'/></message>"] \
            user@test.example.com
    }
} -result {{} {} 1577836800000000}
