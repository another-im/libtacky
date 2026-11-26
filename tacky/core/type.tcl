# type.tcl - the package `tacky::core::type`: snit's type language, the part
# of it libtacky uses, over TclOO (Tcl 9).
#
#   tacky::type NAME BODY        define (or redefine) the class NAME
#   tacky::type::macro NAME ARGLIST BODY
#                                a keyword of its own for type bodies (snit::macro)
#   tacky::type::method TYPE NAME ARGLIST BODY
#                                add or replace one method later (snit::method)
#
# A BODY is what a snit::type body was, and runs as one: Tcl in a proc
# frame, the keywords below recording what the class is, the class built
# from that record once BODY returns.
#
#   method NAME ARGLIST BODY     every method public, as in snit, so `$obj Foo`
#                                works; NAME may be two words ({iq request}),
#                                and `$obj iq request ...` reaches it
#   option -NAME ?DEFAULT? ?-default V? ?-readonly B? ?-validatemethod M?
#          ?-configuremethod M?  kept in the instance's `options` array,
#                                read and set by cget, configure, configurelist
#   variable NAME ?-array? ?VALUE?      an instance variable
#   typevariable NAME ?-array? ?VALUE?  one in the type's namespace (NAME::),
#                                linked into every instance
#   proc NAME ARGLIST BODY       a proc in the type's namespace, called
#                                unqualified from methods; it sees the
#                                typevariables its body names
#   component NAME ?-public METHOD?     an instance variable ("" at first);
#                                -public: `$obj METHOD args` is `$NAME args`
#   delegate method NAME to COMP ?as TARGET?
#   delegate method * using PATTERN     %s self, %m the method, %t the type
#   delegate option -NAME to COMP ?as -TARGET?
#   constructor ARGLIST BODY     without one, `configurelist $args`
#   destructor BODY
#   typemethod NAME ARGLIST BODY a method of the type itself
#   typeconstructor BODY         run once the type is built
#
# Inside methods, as in snit: $self, $type, $selfns, $win and $options;
# the instance and typevariables by name; mymethod (TclOO's own), myproc,
# myvar, mytypevar and install. On an instance: cget, configure,
# configurelist, destroy and `info vars|type|options`; on a type: create
# (or `TYPE NAME args`, %AUTO% in NAME replaced by a fresh name) and
# `info instances`.
#
# What it is not: snit's widgets, validation types, hulls, pragmas,
# `delegate ... except`, -cgetmethod, inheritance between types, or its
# introspection beyond the above. The types are plain TclOO classes once
# built: no first-call lookups, no per-method prologs, a method a TclOO
# method. The type's namespace is the type's name, as snit's was, so
# ::TYPE::proc and ::TYPE::typevariable keep working from outside.
#
# One rule a change here must keep: an instance's `namespace path` is set
# by the first statement of its constructor, before anything else runs in
# its namespace. Set later (from a method of a base class, as a first
# sketch did), Tcl compiled the methods again for every instance, about
# half a millisecond each.

package require Tcl 9.0
package provide tacky::core::type 0.1

# snit loads on first use, not at start: code written on a branch that
# predates tacky::type (2026-11-20) still says `snit::type` without
# requiring snit, as every module did when client.tcl and the component
# required it for them; snit stays bundled for it. Tcl's `unknown` runs
# the entry the first time one of these is called, and nothing loads while
# none is. Delete, and stop bundling snit, once those branches are in.
apply {{} {
    foreach cmd {type typeadaptor widget widgetadaptor macro method typemethod} {
        set ::auto_index(::snit::$cmd) {package require snit}
    }
}}

namespace eval ::tacky::type {
    # The record of the type being defined: a dict (Begin).
    variable Spec {}
    variable Auto 0
    # Each type's option names (configure's listing, `info options`).
    variable Options
    array set Options {}
    # Command prefixes called after each type is built (Build's end); set
    # by whoever is loaded first, so not reset here.
    variable OnBuild
    if {![info exists OnBuild]} { set OnBuild {} }
}

# ---------------------------------------------------------------------------
# The metaclass: create with snit's naming, `TYPE NAME args` for create, and
# `info instances`.

oo::class create ::tacky::type::Class {
    superclass oo::class
    method create {name args} {
        set name [::tacky::type::Qualify [self] $name [uplevel 1 ::tacky::type::CallerNs]]
        if {[info commands $name] ne ""} {
            return -code error "command \"$name\" already exists"
        }
        next $name {*}$args
    }
    method unknown {name args} {
        set name [::tacky::type::Qualify [self] $name [uplevel 1 ::tacky::type::CallerNs]]
        tailcall my create $name {*}$args
    }
    method info {what args} {
        switch -exact -- $what {
            instances { return [info class instances [self] {*}$args] }
            default {
                return -code error "unknown subcommand \"$what\": must be instances"
            }
        }
    }
}

# The namespace a relative name is made in, run in the caller's frame: its
# namespace, but from a method of a type the type's, as under snit, whose
# methods ran there (made inside an instance's namespace, an instance would
# go when that one did).
proc ::tacky::type::CallerNs {} {
    # `self` only resolves where ::oo::Helpers is on the path (a method's
    # namespace): elsewhere `self class` would fail, and a caught error
    # costs some 30 us, most of a create's time.
    if {[uplevel 1 {namespace which self}] ne "" && ![catch {uplevel 1 {self class}} c]
            && [info object isa object $c] && [info object class $c] eq "::tacky::type::Class"} {
        return $c
    }
    return [uplevel 1 {namespace current}]
}

# NAME as snit names an instance: %AUTO% replaced by the type's tail and a
# number no command has, and a relative name made absolute in NS, the
# caller's namespace.
proc ::tacky::type::Qualify {cls name ns} {
    variable Auto
    set auto [string match *%AUTO%* $name]
    while 1 {
        set n $name
        if {$auto} { set n [string map [list %AUTO% [namespace tail $cls][incr Auto]] $name] }
        if {![string match ::* $n]} { set n [expr {$ns eq "::" ? "::$n" : "${ns}::$n"}] }
        if {!$auto || [info commands $n] eq ""} { return $n }
    }
}

# ---------------------------------------------------------------------------
# Defining a type.

proc ::tacky::type {name body} {
    set ns [uplevel 1 {namespace current}]
    if {![string match ::* $name]} { set name [expr {$ns eq "::" ? "::$name" : "${ns}::$name"}] }
    ::tacky::type::Begin $name
    try {
        apply [list {} $body ::tacky::type::kw]
        ::tacky::type::Build
    } finally {
        set ::tacky::type::Spec {}
    }
    return $name
}

proc ::tacky::type::Begin {name} {
    variable Spec
    if {[dict size $Spec]} {
        return -code error "tacky::type $name: inside the definition of [dict get $Spec name]"
    }
    set Spec [dict create name $name methods {} vars {} typevars {} options {} \
        components {} delegates {} star {} ctor {} dtor {} procs {} \
        typemethods {} typector {}]
}

# Add one to the record's list KEY.
proc ::tacky::type::Note {key args} {
    variable Spec
    if {![dict size $Spec]} {
        return -code error "[lindex [info level -1] 0]: not inside a tacky::type body"
    }
    dict lappend Spec $key $args
}

proc ::tacky::type::macro {name arglist body} {
    proc ::tacky::type::kw::$name $arglist $body
}

# The keywords of a body, recording into Spec. A macro is a proc here too,
# so the keywords it calls are these.
namespace eval ::tacky::type::kw {
    ::proc method {name arglist body} {
        ::tacky::type::Note methods $name $arglist $body
    }
    ::proc typemethod {name arglist body} {
        ::tacky::type::Note typemethods $name $arglist $body
    }
    ::proc constructor {arglist body} {
        ::set ::tacky::type::Spec [dict replace $::tacky::type::Spec ctor [list $arglist $body]]
    }
    ::proc destructor {body} {
        ::set ::tacky::type::Spec [dict replace $::tacky::type::Spec dtor $body]
    }
    ::proc typeconstructor {body} {
        ::set ::tacky::type::Spec [dict replace $::tacky::type::Spec typector $body]
    }
    ::proc proc {name arglist body} {
        ::tacky::type::Note procs $name $arglist $body
    }
    ::proc variable {name args} {
        ::tacky::type::Note vars $name {*}[::tacky::type::VarSpec variable $name $args]
    }
    ::proc typevariable {name args} {
        ::tacky::type::Note typevars $name {*}[::tacky::type::VarSpec typevariable $name $args]
    }
    ::proc option {name args} {
        if {[llength $name] != 1 || ![string match -* $name]} {
            return -code error "option $name: a name like -name"
        }
        # `option -x VALUE` as `option -x -default VALUE`.
        if {[llength $args] % 2} { set args [list -default {*}$args] }
        set o [dict create -default "" -readonly 0 -validatemethod "" -configuremethod ""]
        dict for {k v} $args {
            if {![dict exists $o $k]} {
                return -code error "option $name: unknown flag $k"
            }
            dict set o $k $v
        }
        dict set o -readonly [string is true -strict [dict get $o -readonly]]
        ::tacky::type::Note options $name $o
    }
    ::proc component {name args} {
        set public [dict getdef $args -public ""]
        ::tacky::type::Note components $name $public
    }
    ::proc delegate {what name args} {
        switch -exact -- $what/[lindex $args 0] {
            method/to - option/to {
                lassign $args - comp as target
                if {[llength $args] == 2} {
                    set target $name
                } elseif {[llength $args] != 4 || $as ne "as"} {
                    return -code error "delegate $what $name $args: delegate $what NAME to COMP ?as TARGET?"
                }
                if {$name eq "*"} {
                    ::tacky::type::Note star to $comp
                } else {
                    ::tacky::type::Note delegates $what $name $comp $target
                }
            }
            method/using {
                if {$name ne "*" || [llength $args] != 2} {
                    return -code error "delegate method $name $args: only `delegate method * using PATTERN`"
                }
                ::tacky::type::Note star using [lindex $args 1]
            }
            default { return -code error "delegate $what $name $args: unsupported" }
        }
    }
}

# {array? hasDefault default} from a variable declaration's ARGS.
proc ::tacky::type::VarSpec {kw name a} {
    set arr 0
    if {[lindex $a 0] eq "-array"} { set arr 1; set a [lrange $a 1 end] }
    switch [llength $a] {
        0 { return [list $arr [expr {$arr}] {}] }
        1 { return [list $arr 1 [lindex $a 0]] }
        default { return -code error "$kw $name: $kw NAME ?-array? ?VALUE?" }
    }
}

# Whether BODY names the variable NAME (as a word): the typevariables a proc
# links. Errs towards linking, as snit's prolog trim did.
proc ::tacky::type::Names {body name} {
    expr {[string first $name $body] >= 0
          && [regexp "(^|\[^A-Za-z0-9_:\])[regsub -all {\W} $name {\\&}](\[^A-Za-z0-9_\]|$)" $body]}
}

# Build the class from Spec.
proc ::tacky::type::Build {} {
    variable Spec
    dict with Spec {}
    set cls $name

    # Snit redefined a type in place; here the old class goes, and its
    # instances with it.
    if {[info object isa class $cls]} { $cls destroy }

    set typevarNames [lmap t $typevars { lindex $t 0 }]
    set varNames [lmap v $vars { lindex $v 0 }]
    set compNames [lmap c $components { lindex $c 0 }]
    set optNames [lmap o $options { lindex $o 0 }]
    set dups [Dups [list self type selfns win options {*}$varNames {*}$typevarNames {*}$compNames]]
    if {[llength $dups]} { return -code error "tacky::type $cls: declared twice: $dups" }
    set readonly 0
    foreach o $options { if {[dict get [lindex $o 1] -readonly]} { set readonly 1 } }
    variable Options
    set Options($cls) $optNames
    foreach d $delegates {
        if {[lindex $d 0] eq "option"} { lappend Options($cls) [lindex $d 1] }
    }

    set def {}
    # $self, $type, $selfns and $win are not among them: under snit they
    # were each method's arguments, and a method may set one as a local of
    # its own (file.tcl's SenderIsContact sets `self` to the account's JID);
    # as instance variables that wrote over them for every later call
    # (Locals).
    set declared [list options {*}$varNames {*}$typevarNames {*}$compNames]
    if {$readonly} { lappend declared Snit_built }
    append def [list variable {*}$declared] \n

    # The instance's start: defaults, typevariables linked in.
    set init ""
    set defaults {}
    foreach o $options { lappend defaults [lindex $o 0] [dict get [lindex $o 1] -default] }
    append init [list array set options $defaults] \n
    foreach c $compNames { append init [list set $c ""] \n }
    foreach v $vars {
        lassign $v n arr has value
        if {!$has} continue
        append init [expr {$arr ? [list array set $n $value] : [list set $n $value]}] \n
    }
    if {[llength $typevarNames]} {
        set pairs {}
        foreach n $typevarNames { lappend pairs $n $n }
        # In the instance's namespace, where the methods find them: in this
        # method's frame `namespace upvar` would link locals.
        append init "namespace eval \[self namespace\] [list [list namespace upvar $cls {*}$pairs]]\n"
    }
    if {$readonly} { append init "set Snit_built 0\n" }
    append def [list method <tacky-init> {} $init] \n

    # The type's namespace's own path too, as read now: under snit the
    # methods ran in that namespace, so a path given it after the type
    # (omemo.tcl's) reached them.
    set prelude "namespace path \[list [list $cls] {*}\[namespace eval [list $cls] {namespace path}\] ::oo::Helpers\]; my <tacky-init>"
    if {[llength $ctor]} {
        lassign $ctor arglist cbody
    } else {
        set arglist args
        set cbody {my configurelist $args}
    }
    # The body is a method of its own, <tacky-ctor>, which the constructor
    # calls once the prelude has set the path: `namespace path` makes the
    # body it runs in be compiled again on its next run, so a body after it
    # in the constructor was compiled anew for every instance (3.5 ms for a
    # body of 300 lines, against 15 us as a method; some 20 ms of each test
    # client's 28). The constructor keeps the arglist, so a wrong call is
    # refused in the same words, and hands each argument on as it came.
    set fwd {}
    foreach a $arglist {
        set n [lindex $a 0]
        lappend fwd [expr {$n eq "args" ? "{*}\$args" : "\$[list $n]"}]
    }
    append def [list method <tacky-ctor> $arglist "[Locals $cls $arglist $cbody]$cbody"] \n
    set call "my <tacky-ctor> [join $fwd]"
    if {$readonly} {
        set call "try [list $call] finally {set Snit_built 1}"
    }
    append def [list constructor $arglist "$prelude;$call"] \n
    if {$dtor ne ""} { append def [list destructor "[Locals $cls {} $dtor]$dtor"] \n }

    # Options: configurelist, configure and cget, one switch each; `info`.
    # Before the type's methods, so one of its own of these names wins.
    append def [OptionMethods $options $delegates $readonly] \n
    append def [list method info {what args} "tailcall ::tacky::type::Info \[self\] [list $cls] \$what {*}\$args"] \n

    # Methods; a two-word NAME is reached through a dispatcher on its first
    # word (with a -public component or a delegate of that name, below).
    # Each case of a dispatcher is the command prefix the rest goes to.
    set sub {}
    foreach m $methods {
        lassign $m mname arglist mbody
        append def [list method $mname -export $arglist "[Locals $cls $arglist $mbody]$mbody"] \n
        if {[llength $mname] == 2} {
            dict lappend sub [lindex $mname 0] [lindex $mname 1] [list my $mname]
        } elseif {[llength $mname] != 1} {
            return -code error "tacky::type $cls: method \"$mname\": one or two words"
        }
    }
    foreach d $delegates {
        lassign $d what dname comp target
        if {$what ne "method"} continue
        set prefix "\$$comp [list {*}$target]"
        if {[llength $dname] == 2} {
            dict lappend sub [lindex $dname 0] [lindex $dname 1] $prefix
        } else {
            append def [list method $dname -export args "tailcall $prefix {*}\$args"] \n
        }
    }
    foreach c $components {
        lassign $c cname public
        if {$public eq "" || [dict exists $sub $public]} continue
        append def [list method $public -export args "tailcall \$$cname {*}\$args"] \n
    }
    dict for {word cases} $sub {
        set public ""
        foreach c $components { if {[lindex $c 1] eq $word} { set public [lindex $c 0] } }
        set sw {}
        foreach {w prefix} $cases {
            lappend sw $w "tailcall $prefix {*}\[lrange \$args 1 end\]"
        }
        if {$public ne ""} {
            lappend sw default "tailcall \$$public {*}\$args"
        } else {
            lappend sw default "tailcall ::tacky::type::NoSub [list $word] [list [dict keys $cases]] {*}\$args"
        }
        append def [list method $word -export args "switch -exact -- \[lindex \$args 0\] [list $sw]"] \n
    }
    if {[llength $star]} {
        lassign [lindex $star end] how what
        if {$how eq "to"} {
            append def [list method unknown {m args} "tailcall \$$what \$m {*}\$args"] \n
        } else {
            append def [list method unknown {m args} \
                "tailcall {*}\[::tacky::type::Using [list $what] \[self\] [list $cls] \$m\] {*}\$args"] \n
        }
        append def "unexport unknown\n"
    }

    # A namespace of the type's name made before it (procs put there ahead
    # of the type, as snit allowed) is taken apart and set up again in the
    # class's: TclOO makes the namespace itself.
    set before [Evacuate $cls]
    [info object namespace ::tacky::type::Class]::my createWithNamespace $cls $cls $def
    Restore $cls $before

    # The type's own: procs, typevariables, typemethods, typeconstructor.
    foreach t $typevars {
        lassign $t n arr has value
        if {$arr} {
            namespace eval $cls [list ::variable $n]
            array set ${cls}::$n $value
        } elseif {$has} {
            namespace eval $cls [list ::variable $n $value]
        } else {
            namespace eval $cls [list ::variable $n]
        }
    }
    # The type's procs and typemethods reach the helpers (myproc,
    # mytypevar) as its methods do.
    namespace eval $cls [list namespace path [list ::tacky::type::helpers {*}[namespace eval $cls {namespace path}]]]
    foreach p $procs {
        lassign $p pname arglist pbody
        proc ${cls}::$pname $arglist "[TypevarLinks $typevarNames $pbody]$pbody"
    }
    foreach t $typemethods {
        lassign $t tname arglist tbody
        oo::objdefine $cls method $tname -export $arglist \
            "set type [list $cls];[TypevarLinks $typevarNames $tbody]$tbody"
    }
    if {$typector ne ""} {
        apply [list {} "set type [list $cls];[TypevarLinks $typevarNames $typector]$typector" $cls]
    }

    # Whoever asked to hear of each type built (tests/cov.tcl, for method
    # coverage): the type, its own methods' names, whether it has a
    # destructor of its own, and its typemethods' names.
    variable OnBuild
    foreach cmd $OnBuild {
        {*}$cmd $cls [lmap m $methods { lindex $m 0 }] [expr {$dtor ne ""}] \
            [lmap t $typemethods { lindex $t 0 }]
    }
}

# NS's procs and variables, and NS deleted; {} when there is no NS. A
# namespace holding anything else (child namespaces, other commands) is
# refused rather than half kept.
proc ::tacky::type::Evacuate {ns} {
    if {![namespace exists $ns]} { return {} }
    if {[llength [namespace children $ns]]} {
        return -code error "tacky::type $ns: the namespace exists, with namespaces in it"
    }
    set procs {}
    set names {}
    foreach p [info procs ${ns}::*] {
        set argl {}
        foreach a [info args $p] {
            lappend argl [expr {[info default $p $a d] ? [list $a $d] : $a}]
        }
        lappend procs [namespace tail $p] $argl [info body $p]
        lappend names [namespace tail $p]
    }
    set others [lmap c [info commands ${ns}::*] {
        if {[namespace tail $c] in $names} continue
        set c
    }]
    if {[llength $others]} {
        return -code error "tacky::type $ns: the namespace exists, with commands in it: $others"
    }
    set vars {}
    foreach v [info vars ${ns}::*] {
        if {[array exists $v]} {
            lappend vars [namespace tail $v] 1 [array get $v]
        } elseif {[info exists $v]} {
            lappend vars [namespace tail $v] 0 [set $v]
        }
    }
    namespace delete $ns
    return [list $procs $vars]
}

proc ::tacky::type::Restore {ns before} {
    lassign $before procs vars
    foreach {name argl body} $procs { proc ${ns}::$name $argl $body }
    foreach {name arr value} $vars {
        if {$arr} { array set ${ns}::$name $value } else { set ${ns}::$name $value }
    }
}

proc ::tacky::type::Dups {names} {
    set seen {}
    set dups {}
    foreach n $names {
        if {[dict exists $seen $n]} { lappend dups $n }
        dict set seen $n 1
    }
    return $dups
}

# What a method of CLS with ARGLIST and BODY starts with: `set self [self];`
# and the like for each of self, type, selfns and win its body names (and
# its arguments do not), on its first line so the body's line numbers stay
# as written. Locals, as snit's were: the method's own to set.
proc ::tacky::type::Locals {cls arglist body} {
    set params [lmap a $arglist { lindex $a 0 }]
    set out ""
    foreach {n v} [list self {[self]} type [list $cls] selfns {[self namespace]} win {[self]}] {
        if {$n ni $params && [Names $body $n]} { append out "set $n $v;" }
    }
    return $out
}

# `::variable a;::variable b;` for the typevariables BODY names, put on its
# first line so the body's line numbers stay as written.
proc ::tacky::type::TypevarLinks {names body} {
    set out ""
    foreach n $names {
        if {[Names $body $n]} { append out "::variable [list $n];" }
    }
    return $out
}

proc ::tacky::type::OptionMethods {options delegates readonly} {
    set cases {}
    set getters {}
    set plain {}
    set desc {}
    foreach o $options {
        lassign $o name spec
        set body ""
        if {[dict get $spec -readonly]} {
            append body "if {\$Snit_built} { return -code error [list "option $name can only be set at instance creation"] }\n"
        }
        if {[dict get $spec -validatemethod] ne ""} {
            append body "my [dict get $spec -validatemethod] [list $name] \$v\n"
        }
        if {[dict get $spec -configuremethod] ne ""} {
            append body "my [dict get $spec -configuremethod] [list $name] \$v"
        } else {
            append body "set options([list $name]) \$v"
        }
        lappend cases $name $body
        lappend plain $name
    }
    foreach d $delegates {
        lassign $d what name comp target
        if {$what ne "option"} continue
        lappend cases $name "\$$comp configure [list $target] \$v"
        lappend getters $name "return \[\$$comp cget [list $target]\]"
    }
    set unknown {return -code error "unknown option \"$o\""}
    lappend cases default $unknown
    set g {}
    if {[llength $plain]} {
        foreach n [lrange $plain 0 end-1] { lappend g $n - }
        lappend g [lindex $plain end] {return $options($o)}
    }
    lappend g {*}$getters default $unknown
    set out ""
    append out [list method configurelist {l} [string map [list %CASES% [list $cases]] {
        if {[llength $l] % 2} {
            return -code error "value for \"[lindex $l end]\" missing"
        }
        foreach {o v} $l {
            switch -exact -- $o %CASES%
        }
    }]] \n
    append out [list method cget {o} "switch -exact -- \$o [list $g]"] \n
    append out [list method configure {args} {
        switch [llength $args] {
            0 {
                return [lmap o [::tacky::type::OptionList [self class]] {
                    list $o [string range $o 1 end] [string totitle [string range $o 1 end]] "" [my cget $o]
                }]
            }
            1 {
                set o [lindex $args 0]
                set v [my cget $o]
                return [list $o [string range $o 1 end] [string totitle [string range $o 1 end]] "" $v]
            }
            default { my configurelist $args }
        }
    }]
    return $out
}

# The options a type has, its own then the delegated, as declared.
proc ::tacky::type::OptionList {cls} {
    variable Options
    return $Options($cls)
}

proc ::tacky::type::Using {pattern self type m} {
    lmap w $pattern { string map [list %s $self %m $m %t $type %% %] $w }
}

# A two-word method's first word with a second it does not know.
proc ::tacky::type::NoSub {word known args} {
    if {![llength $args]} {
        return -code error "wrong # args: should be \"$word subcommand ?arg ...?\""
    }
    return -code error "unknown subcommand \"$word [lindex $args 0]\": must be [join [lsort $known] {, }]"
}

# An instance's `info`: vars ?PATTERN?, type, options.
proc ::tacky::type::Info {self type what args} {
    switch -exact -- $what {
        type { return $type }
        vars {
            set ns [info object namespace $self]
            return [lmap v [info vars ${ns}::[lindex [list {*}$args *] 0]] {
                if {[string match *::<* $v]} continue
                set v
            }]
        }
        options { return [OptionList $type] }
        methods {
            # What `$obj NAME` reaches, snit's own (destroy, info, ...)
            # included; a two-word method as its two words.
            set out {}
            foreach m [info object methods $self -all] {
                if {[string match <* $m] || [string match {* <*} $m] || $m eq "unknown"} continue
                if {[string match [lindex [list {*}$args *] 0] $m]} { lappend out $m }
            }
            return [lsort $out]
        }
        default {
            return -code error "unknown subcommand \"$what\": must be methods, options, type or vars"
        }
    }
}

# A method added to TYPE after it was built (snit::method), public, as the
# type's own.
proc ::tacky::type::method {cls name arglist body} {
    set cls [uplevel 1 [list namespace which $cls]]
    oo::define $cls method $name -export $arglist "[Locals $cls $arglist $body]$body"
}

# ---------------------------------------------------------------------------
# What a method calls besides its type's own: on every instance's
# namespace path, after the type's namespace.

namespace eval ::tacky::type::helpers {
    # install COMP using CMD ?args?: the component set to what CMD returns.
    proc install {comp using args} {
        if {$using ne "using"} { return -code error "install $comp using CMD ?args?" }
        upvar 1 $comp c
        set c [uplevel 1 $args]
    }
    # From a method, its type; from one of the type's procs (or a
    # typemethod), the type's namespace, where those run.
    proc Type {} {
        if {![catch {uplevel 2 {self class}} c]} { return $c }
        return [uplevel 2 {namespace current}]
    }
    proc myproc {name args} {
        list [Type]::$name {*}$args
    }
    proc myvar {name} {
        return [uplevel 1 {self namespace}]::$name
    }
    proc mytypevar {name} {
        return [Type]::$name
    }
}
