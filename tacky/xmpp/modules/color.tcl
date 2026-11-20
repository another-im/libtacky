# tacky_color - XEP-0392 Consistent Color Generation.
#
# One colour per identifier, the same in every client of every account, so a
# contact's initial and a room-mate's nick look alike wherever they are drawn.
# The identifier is the text the XEP names: a contact's bare JID, an
# occupant's nick (§5). Angle first: the SHA-1 of the UTF-8 text, its first
# two bytes as a little-endian integer over 65536, times 360 (§5.1, v1.0.1).
# Then HSLuv (§5.4): the angle is the hue, and the saturation and lightness
# are the caller's, defaulting to the XEP's own test vectors' 100 and 50 --
# perceptually uniform, so every hue at L=50 reads against white the same.
# The colour-vision-deficiency corrections of the XEP's earlier versions are
# not here; §9.6 of 1.0.1 removed them and leaves them to the platform.
#
# Everything is pure: no account, no store, no network. The type sits on
# backend itself (`tacky color ...`), not on a client, and the procs beneath it
# are for Tacky's own modules.
#
# Tacky API:
#     tacky color of -text $text ?-saturation S? ?-lightness L?
#     tacky color of -jid $jid ...          the JID prepared (§6.2): bare,
#                                            localpart and domain lowercased,
#                                            a bookmark's ?join dropped
#     tacky color of -nick $nick ...        the nick as it is
#         Returns a dict: text (what was hashed), angle (degrees, double),
#         hex (#rrggbb), rgb (three ints 0-255).
#     tacky color batch -texts {t ...} ?-jids {j ...}? ?-nicks {n ...}? ?-saturation S? ?-lightness L?
#         Returns a dict text -> #rrggbb, one entry per input, keyed by the
#         text given (a JID by the JID as given, not its prepared form), so
#         a client can ask for a whole list in one round trip and file the
#         answers under what it asked with.
#
# Procs:
#     color::angle $text      -> degrees, double
#     color::hex $text ?S? ?L? -> #rrggbb
#     color::rgb $text ?S? ?L? -> {r g b}, 0-255
#     color::prepare_jid $jid -> the text a JID is hashed as
#     color::hsluv_to_rgb H S L -> {r g b}, doubles 0-1

package require sha1

namespace eval color {
    variable DEFAULT_SATURATION 100.0
    variable DEFAULT_LIGHTNESS  50.0

    # HSLuv's constants (hsluv.org, reference implementation): sRGB's
    # XYZ->RGB matrix, D65 white, CIE's kappa and epsilon.
    variable M {
        { 3.240969941904521 -1.537383177570093 -0.498610760293   }
        {-0.96924363628087   1.87596750150772   0.041555057407175}
        { 0.055630079696993 -0.20397695888897   1.056971514242878}
    }
    variable REF_U 0.19783000664283
    variable REF_V 0.46831999493879
    variable KAPPA 903.2962962
    variable EPSILON 0.0088564516
}

# §5.1: the first two bytes of the SHA-1 of the UTF-8 text, little-endian,
# scaled to a full turn.
proc color::angle {text} {
    set digest [::sha1::sha1 -bin -- [encoding convertto utf-8 $text]]
    binary scan $digest cucu b0 b1
    return [expr {($b1 * 256 + $b0) / 65536.0 * 360.0}]
}

# §6.2: a JID is hashed as it would be compared, case-sensitively, after
# preparation: the bare JID with its localpart and domain lowercased. A
# bookmark's `?join` is a client's own suffix, not part of the JID.
proc color::prepare_jid {j} {
    if {[catch {jid norm [jid bare $j]} prepared]} {
        return $j
    }
    return $prepared
}

proc color::rgb {text {saturation ""} {lightness ""}} {
    variable DEFAULT_SATURATION
    variable DEFAULT_LIGHTNESS
    if {$saturation eq ""} { set saturation $DEFAULT_SATURATION }
    if {$lightness eq ""}  { set lightness $DEFAULT_LIGHTNESS }
    lassign [hsluv_to_rgb [angle $text] $saturation $lightness] r g b
    return [list [Byte $r] [Byte $g] [Byte $b]]
}

proc color::hex {text {saturation ""} {lightness ""}} {
    lassign [rgb $text $saturation $lightness] r g b
    return [format "#%02x%02x%02x" $r $g $b]
}

proc color::Byte {v} {
    set n [expr {int(round($v * 255.0))}]
    if {$n < 0} { return 0 }
    if {$n > 255} { return 255 }
    return $n
}

# -- HSLuv -> sRGB, after hsluv.org's reference implementation ----------------
#
# HSLuv is CIE LCH(uv) with the chroma scaled to what sRGB can show at that
# lightness and hue, so S=100 is always the most saturated colour the gamut
# has and every hue at one L is equally light. HSLuv -> LCH -> LUV -> XYZ ->
# linear RGB -> sRGB.

proc color::hsluv_to_rgb {h s l} {
    set h [expr {double($h)}]
    set s [expr {double($s)}]
    set l [expr {double($l)}]
    if {$l > 99.9999999} { return [XyzToRgb {*}[LuvToXyz 100.0 0.0 0.0]] }
    if {$l < 0.00000001} { return {0.0 0.0 0.0} }
    set c [expr {[MaxChromaForLH $l $h] / 100.0 * $s}]
    set hrad [expr {$h / 360.0 * 2.0 * 3.141592653589793}]
    set u [expr {cos($hrad) * $c}]
    set v [expr {sin($hrad) * $c}]
    return [XyzToRgb {*}[LuvToXyz $l $u $v]]
}

# The six lines bounding the sRGB gamut in the chroma plane at lightness L,
# each as {slope intercept}.
proc color::GetBounds {l} {
    variable M
    variable KAPPA
    variable EPSILON
    set sub1 [expr {pow($l + 16.0, 3) / 1560896.0}]
    set sub2 [expr {$sub1 > $EPSILON ? $sub1 : $l / $KAPPA}]
    set bounds {}
    foreach row $M {
        lassign $row m1 m2 m3
        foreach t {0 1} {
            set top1 [expr {(284517.0 * $m1 - 94839.0 * $m3) * $sub2}]
            set top2 [expr {(838422.0 * $m3 + 769860.0 * $m2 + 731718.0 * $m1) * $l * $sub2
                            - 769860.0 * $t * $l}]
            set bottom [expr {(632260.0 * $m3 - 126452.0 * $m2) * $sub2 + 126452.0 * $t}]
            lappend bounds [list [expr {$top1 / $bottom}] [expr {$top2 / $bottom}]]
        }
    }
    return $bounds
}

# How far along the hue's ray from the grey axis the gamut reaches.
proc color::MaxChromaForLH {l h} {
    set hrad [expr {$h / 360.0 * 2.0 * 3.141592653589793}]
    set best 1.7976931348623157e308
    foreach bound [GetBounds $l] {
        lassign $bound slope intercept
        set denom [expr {sin($hrad) - $slope * cos($hrad)}]
        if {$denom == 0.0} { continue }
        set length [expr {$intercept / $denom}]
        if {$length >= 0.0 && $length < $best} {
            set best $length
        }
    }
    return $best
}

proc color::LuvToXyz {l u v} {
    variable REF_U
    variable REF_V
    variable KAPPA
    if {$l == 0.0} { return {0.0 0.0 0.0} }
    set varU [expr {$u / (13.0 * $l) + $REF_U}]
    set varV [expr {$v / (13.0 * $l) + $REF_V}]
    set y [expr {$l <= 8.0 ? $l / $KAPPA : pow(($l + 16.0) / 116.0, 3)}]
    set x [expr {0.0 - (9.0 * $y * $varU) / (($varU - 4.0) * $varV - $varU * $varV)}]
    set z [expr {(9.0 * $y - (15.0 * $varV * $y) - ($varV * $x)) / (3.0 * $varV)}]
    return [list $x $y $z]
}

# Clamped to 0..1: HSLuv keeps the colour inside the gamut, so what is left
# outside is floating-point dust (a -0.0000001 on an axis, say).
proc color::XyzToRgb {x y z} {
    variable M
    set out {}
    foreach row $M {
        lassign $row m1 m2 m3
        set c [FromLinear [expr {$m1 * $x + $m2 * $y + $m3 * $z}]]
        lappend out [expr {$c < 0.0 ? 0.0 : ($c > 1.0 ? 1.0 : $c)}]
    }
    return $out
}

# Linear light to the sRGB transfer curve.
proc color::FromLinear {c} {
    if {$c <= 0.0031308} {
        return [expr {12.92 * $c}]
    }
    return [expr {1.055 * pow($c, 1.0 / 2.4) - 0.055}]
}

# -- the module on backend -------------------------------------------------------

tacky::type tacky_color {

    # The text one request names: exactly one of -text, -jid, -nick.
    proc TextOf {args} {
        set given {}
        foreach opt {-text -jid -nick} {
            if {[dict exists $args $opt]} { lappend given $opt }
        }
        if {[llength $given] != 1} {
            error "color: exactly one of -text, -jid or -nick is required"
        }
        set opt [lindex $given 0]
        set value [dict get $args $opt]
        if {$opt eq "-jid"} {
            return [color::prepare_jid $value]
        }
        return $value
    }

    proc Tone {args} {
        set s [dict getdef $args -saturation ""]
        set l [dict getdef $args -lightness ""]
        foreach {name v} [list -saturation $s -lightness $l] {
            if {$v ne "" && (![string is double -strict $v] || $v < 0 || $v > 100)} {
                error "color: $name must be a number from 0 to 100, not \"$v\""
            }
        }
        return [list $s $l]
    }

    tackymethod of {args} {
        set text [TextOf {*}$args]
        lassign [Tone {*}$args] s l
        set rgb [color::rgb $text $s $l]
        return [dict create \
            text $text \
            angle [color::angle $text] \
            hex [format "#%02x%02x%02x" {*}$rgb] \
            rgb $rgb]
    }

    # One dict keyed by the text as given, for all three kinds: a string
    # named under two of -texts, -jids and -nicks is one key, and the later
    # kind's answer (a JID's is the prepared one) is the one kept. A caller
    # that wants them apart asks one kind per call, as the clients do.
    tackymethod batch {args} {
        lassign [Tone {*}$args] s l
        set out [dict create]
        foreach t [dict getdef $args -texts {}] {
            dict set out $t [color::hex $t $s $l]
        }
        foreach j [dict getdef $args -jids {}] {
            dict set out $j [color::hex [color::prepare_jid $j] $s $l]
        }
        foreach n [dict getdef $args -nicks {}] {
            dict set out $n [color::hex $n $s $l]
        }
        return $out
    }
}
