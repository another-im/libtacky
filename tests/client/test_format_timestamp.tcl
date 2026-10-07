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
