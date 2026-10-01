# ::tacky::wire::jsonify_type (tackywire.tcl) beyond the shared
# ::tacky::wire::jsonify instance: a private converter built from its own
# tables serialises by them, and going
# away takes only itself -- the daemon's shared converter keeps working.
package require tcltest
namespace import ::tcltest::*
package require json
package require tackywire

set private {
    -setup {
        ::tacky::wire::jsonify_type create ::jx \
            -types {pt {x int y int visible bool}} \
            -schemas {geo/point pt geo/points {list pt}} \
            -argschemas {geo/put {blob base64}}
    }
    -cleanup {
        catch {::jx destroy}
    }
}

test jsonify-private-converter-uses-its-own-tables {a private converter types fields by its own named types and schemas} \
    {*}$private -body {
        list [::jx convert geo/point {x 3 y 4 visible 1}] \
            [::jx convert geo/points {{x 1 y 2 visible 0}}] \
            [::jx has_schema geo/point] [::tacky::wire::jsonify has_schema geo/point]
    } -result [list {{"x":3,"y":4,"visible":true}} {[{"x":1,"y":2,"visible":false}]} 1 0]

test jsonify-private-converter-decodes-its-own-args {decode_args follows the private argument schemas} \
    {*}$private -body {
        list [::jx decode_args geo/put [list blob [binary encode base64 abc] n 1]] \
            [catch {::jx decode_args geo/put {blob !!}} err] [string match {argument blob is not valid base64*} $err]
    } -result {{blob abc n 1} 1 1}

test jsonify-destroy-removes-only-that-converter {destroying a private converter removes its command and leaves the shared jsonify serving} \
    {*}$private -body {
        ::jx destroy
        list [info commands ::jx] [catch {::jx convert geo/point {}}] \
            [::tacky::wire::jsonify convert color/batch {Romeo #dd00af}]
    } -result {{} 1 {{"Romeo":"#dd00af"}}}

test jsonify-destroyed-name-can-be-reused {a converter's name is free again once it is destroyed} \
    {*}$private -body {
        ::jx destroy
        ::tacky::wire::jsonify_type create ::jx -schemas {n/one {dict {n int}}}
        ::jx convert n/one {n 7}
    } -result {{"n":7}}

# A scalar the schema types int, double or bool is null (false for bool) when
# it is not a finite number of that kind, never a throw that loses the whole
# frame nor a bare Inf/NaN that is not JSON.
test jsonify-scalars-that-are-not-finite-numbers-become-null \
    {int and double write null for Inf, NaN and text, and bool writes false for text} \
    -body {
        set j ::tacky::wire::jsonify
        list [lmap v {1e999 -1e999 NaN abc 7 1.9 ""} { $j to_json $v int }] \
             [lmap v {1e999 NaN abc 0.25 3 ""} { $j to_json $v double }] \
             [lmap v {maybe 1 no ""} { $j to_json $v bool }]
    } -result {{null null null null 7 1 null} {null null null 0.25 3.0 null} {false true false false}}
