# XEP-0392 Consistent Color Generation (modules/color.tcl): the XEP's own
# test vectors (v1.0.1, appendix) for the angle and for the HSLuv colour at
# S=100 L=50, the JID preparation of §6.2, and the module on backend.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

# The appendix: text, angle in degrees, and sRGB at S=100 L=50 to three
# decimals.
set color_vectors {
    {Romeo               327.255249 {0.865 0.000 0.686}}
    {juliet@capulet.lit  209.410400 {0.000 0.515 0.573}}
    {😺                  331.199341 {0.872 0.000 0.659}}
    {council             359.994507 {0.918 0.000 0.394}}
    {Board               171.430664 {0.000 0.527 0.457}}
}

proc color_round {xs n} {
    lmap x $xs {format "%.${n}f" $x}
}

# =============================================================================
# §5.1: the angle
# =============================================================================

foreach vector $color_vectors {
    lassign $vector text angle rgb
    test color-angle-$text "angle of \"$text\" is the appendix's" -body {
        format %.6f [color::angle $text]
    } -result $angle
}

test color-angle-is-little-endian {the second byte of the digest is the high one} -body {
    # SHA-1("Romeo") begins b7 e8 ...; (0xe8*256 + 0xb5) / 65536 * 360
    set digest [::sha1::sha1 -bin -- [encoding convertto utf-8 Romeo]]
    binary scan $digest cucu b0 b1
    list [format %02x%02x $b0 $b1] [format %.6f [expr {(0xe8 * 256 + 0xb7) / 65536.0 * 360.0}]]
} -result {b7e8 327.255249}

test color-angle-hashes-utf8 {the text is hashed as UTF-8, so the cat is not four question marks} -body {
    expr {[color::angle 😺] != [color::angle ????]}
} -result 1

# =============================================================================
# §5.4: HSLuv at S=100 L=50
# =============================================================================

foreach vector $color_vectors {
    lassign $vector text angle rgb
    test color-rgb-$text "sRGB of \"$text\" is the appendix's" -body {
        color_round [color::hsluv_to_rgb [color::angle $text] 100 50] 3
    } -result $rgb
}

test color-hsluv-extremes {black at L=0, white at L=100, grey when unsaturated} -body {
    list [color_round [color::hsluv_to_rgb 200 100 0] 3] \
         [color_round [color::hsluv_to_rgb 200 100 100] 3] \
         [color_round [color::hsluv_to_rgb 200 0 50] 3]
} -result {{0.000 0.000 0.000} {1.000 1.000 1.000} {0.466 0.466 0.466}}

test color-hsluv-lighter-is-lighter {a lighter tone has more light in it, and every channel stays in range} -body {
    lassign [color::hsluv_to_rgb 209.4104 100 50] r1 g1 b1
    lassign [color::hsluv_to_rgb 209.4104 100 70] r2 g2 b2
    list [expr {$r2 + $g2 + $b2 > $r1 + $g1 + $b1}] \
         [expr {min($r1,$g1,$b1,$r2,$g2,$b2) >= 0.0 && max($r1,$g1,$b1,$r2,$g2,$b2) <= 1.0}]
} -result {1 1}

test color-hex-and-bytes {hex and rgb are the same colour, rounded to bytes} -body {
    list [color::hex Romeo] [color::rgb Romeo]
} -result {{#dd00af} {221 0 175}}

test color-hex-takes-a-tone {saturation and lightness are the caller's} -body {
    list [color::hex Romeo 100 50] [color::hex Romeo 60 70]
} -result {{#dd00af} #e093c6}

# =============================================================================
# §6.2: JIDs are hashed prepared
# =============================================================================

test color-prepare-jid-lowercases {localpart and domain are lowercased, as a comparison would} -body {
    color::prepare_jid Juliet@Capulet.LIT
} -result juliet@capulet.lit

test color-prepare-jid-bare {the resource goes: a contact's colour does not change with their device} -body {
    color::prepare_jid juliet@capulet.lit/balcony
} -result juliet@capulet.lit

test color-prepare-jid-drops-join {a bookmark's ?join is not part of the JID} -body {
    color::prepare_jid room@conference.capulet.lit?join
} -result room@conference.capulet.lit

test color-prepare-jid-not-a-jid {text that is no JID is hashed as it is} -body {
    color::prepare_jid "not a jid"
} -result {not a jid}

# =============================================================================
# The module on backend
# =============================================================================

set color_env [tacky_env -mock none]

test color-of-text {`color of -text` returns the text, the angle, hex and bytes} {*}$color_env -body {
    set d [tacky color of -text Romeo]
    list [dict get $d text] [format %.6f [dict get $d angle]] [dict get $d hex] [dict get $d rgb]
} -result {Romeo 327.255249 #dd00af {221 0 175}}

test color-of-jid {`-jid` hashes the prepared JID and reports it} {*}$color_env -body {
    set d [tacky color of -jid Juliet@Capulet.LIT/balcony]
    list [dict get $d text] [dict get $d hex] \
        [expr {[dict get $d hex] eq [color::hex juliet@capulet.lit]}]
} -result {juliet@capulet.lit #008392 1}

test color-of-nick {`-nick` hashes the nick as it is, case kept} {*}$color_env -body {
    list [dict get [tacky color of -nick Romeo] hex] \
         [dict get [tacky color of -nick romeo] hex]
} -result {{#dd00af} #ab34ff}

test color-of-tone {`-saturation` and `-lightness` shape the colour} {*}$color_env -body {
    dict get [tacky color of -text Romeo -saturation 60 -lightness 70] hex
} -result #e093c6

test color-of-needs-one-text {none or two of -text/-jid/-nick is an error} {*}$color_env -body {
    list [catch {tacky color of} e1] $e1 \
         [catch {tacky color of -text a -jid b@c} e2] $e2
} -result {1 {color: exactly one of -text, -jid or -nick is required} 1 {color: exactly one of -text, -jid or -nick is required}}

test color-of-bad-tone {a tone outside 0-100 is refused} {*}$color_env -body {
    catch {tacky color of -text a -lightness 120} e
    set e
} -result {color: -lightness must be a number from 0 to 100, not "120"}

test color-of-command {the result reaches -command} {*}$color_env -body {
    set ::color_got ""
    tacky color of -text Romeo -command {apply {{d} {set ::color_got [dict get $d hex]}}}
    set ::color_got
} -result #dd00af

test color-batch {`color batch` answers one hex per input, keyed by the input as given} {*}$color_env -body {
    tacky color batch -texts {Romeo Board} -jids {Juliet@Capulet.LIT/balcony} -nicks {council}
} -result {Romeo #dd00af Board #008675 Juliet@Capulet.LIT/balcony #008392 council #ea0064}

test color-batch-empty {an empty batch is an empty dict} {*}$color_env -body {
    tacky color batch
} -result {}

# =============================================================================
# The JSON wire (tacky::core::wire): the angle is a number, the bytes a list of ints
# =============================================================================

test color-json-of {color/of serialises angle as a number and rgb as ints} -setup {
    package require tacky::core::wire
} -body {
    ::tacky::core::wire::jsonify convert color/of {text Romeo angle 327.255249 hex #dd00af rgb {221 0 175}}
} -result {{"text":"Romeo","angle":327.255249,"hex":"#dd00af","rgb":[221,0,175]}}

test color-json-batch {color/batch is an object of strings} -setup {
    package require tacky::core::wire
} -body {
    ::tacky::core::wire::jsonify convert color/batch {Romeo #dd00af Board #008675}
} -result {{"Romeo":"#dd00af","Board":"#008675"}}

