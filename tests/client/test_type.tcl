# tacky::core::type (tacky/core/type.tcl): snit's type language over TclOO,
# each keyword the backend uses doing what it did under snit -- the names,
# the defaults, the options and their methods, components and delegation,
# the typevariables and procs, the helpers -- and the error a misuse gets.
package require tcltest
namespace import ::tcltest::*
package require tacky::core::type

tacky::type tt_conn {
    option -host -default h
    option -port 5222
    method send {x} { return "sent $x via $options(-host)" }
    method echo {args} { return $args }
}

tacky::type tt_thing {
    typevariable count 0
    typevariable seen -array {a 1}
    typevariable unset
    variable n 10
    variable log -array {a 1}
    variable later
    variable trail {}
    option -port -default 5222
    option -id -readonly 1
    option -flag -readonly yes -default 0
    option -tier -default 1 -validatemethod ValidateTier
    option -enabled -default 0 -configuremethod SetEnabled
    option -both -default "" -validatemethod ValidateBoth -configuremethod SetBoth
    option -x ""
    component conn -public conn
    component spare
    delegate option -host to conn
    delegate option -remote-port to conn as -port
    delegate method send to conn
    delegate method shout to conn as send
    delegate method {sub echo} to conn as echo
    delegate method {sub say} to conn as {echo said}
    constructor args {
        install conn using tt_conn %AUTO%
        incr count
        $self configurelist $args
    }
    destructor {
        lappend ::tt_destroyed $self
        catch {$conn destroy}
    }
    method ValidateTier {o v} { if {$v ni {1 2}} { error "bad tier $v" } }
    method SetEnabled {o v} { set options($o) [expr {!!$v}] }
    method ValidateBoth {o v} { lappend trail validate:$v; if {$v eq "bad"} { error "bad both" } }
    method SetBoth {o v} { lappend trail configure:$v; set options($o) <$v> }
    method log {} { return $trail }
    method names {} { list $self $type $selfns $win }
    method vars {} { list $n $log(a) $count $seen(a) [info exists later] [info exists unset] $spare }
    method bump {} { incr count; set seen(b) 2; incr n }
    method helper {x} { Helper $x }
    method Priv {} { return priv }
    method cb {} { mymethod Priv }
    method mp {} { myproc Helper 2 }
    method mv {} { myvar n }
    method mtv {} { mytypevar count }
    method {iq request} {a} { return "request $a" }
    method {iq handler} {} { return handler }
    proc Helper {x} { expr {$x * $count} }
    proc Plain {} { return plain }
    proc FromProc {} { myproc Plain }
    typemethod total {} { return $count }
}

proc tt_cleanup {} {
    foreach o [tt_thing info instances] { catch {$o destroy} }
    set ::tt_destroyed {}
    set ::tt_thing::count 0
    unset -nocomplain ::tt_thing::seen(b)
}

test type-names-are-snit-s {an instance named, %AUTO%, from a namespace, and its $self, $type, $selfns and $win} -body {
    set a [tt_thing t1]
    set b [tt_thing %AUTO%]
    set c [namespace eval ::ttns { tt_thing in }]
    set d [namespace eval ::ttns { tt_thing %AUTO% }]
    set e [tt_thing create t2]
    lassign [$a names] self type selfns win
    list $a [string match ::tt_thing* $b] $c [string match ::ttns::tt_thing* $d] $e \
        $self $type [expr {$selfns eq [info object namespace $a]}] $win
} -cleanup tt_cleanup -result {::t1 1 ::ttns::in 1 ::t2 ::t1 ::tt_thing 1 ::t1}

test type-a-name-taken-is-refused {creating over an existing command fails, as snit's did} -body {
    tt_thing t1
    list [catch {tt_thing t1} e] $e
} -cleanup tt_cleanup -result {1 {command "::t1" already exists}}

test type-variables-start-as-declared {defaults, arrays, a variable left unset, typevariables shared and a component ""} -body {
    set a [tt_thing %AUTO%]
    set b [tt_thing %AUTO%]
    $a bump
    list [$a vars] [$b vars] [set ::tt_thing::count] [set ::tt_thing::seen(b)]
} -cleanup tt_cleanup -result {{11 1 3 1 0 0 {}} {10 1 3 1 0 0 {}} 3 2}

test type-procs-see-the-typevariables-they-name {a proc is called unqualified from a method, and as TYPE::proc from outside} -body {
    set a [tt_thing %AUTO%]
    list [$a helper 3] [::tt_thing::Helper 2] [::tt_thing::Plain]
} -cleanup tt_cleanup -result {3 2 plain}

test type-options-defaults-cget-configure {defaults, a positional default, cget, configure as a list} -body {
    set a [tt_thing %AUTO% -port 1 -id 7]
    $a configure -tier 2 -x y
    list [$a cget -port] [$a cget -id] [$a cget -tier] [$a cget -x] [$a cget -flag] \
        [$a configure -x] [lsort [lmap e [$a configure] { lindex $e 0 }]]
} -cleanup tt_cleanup -result {1 7 2 y 0 {-x x X {} y} {-both -enabled -flag -host -id -port -remote-port -tier -x}}

test type-readonly-options-are-set-only-at-creation {-readonly 1 and yes: set by create, refused after} -body {
    set a [tt_thing %AUTO% -id 7 -flag 1]
    list [catch {$a configure -id 8} e] $e [catch {$a configure -flag 0} e] $e [$a cget -id] [$a cget -flag]
} -cleanup tt_cleanup -result {1 {option -id can only be set at instance creation} 1 {option -flag can only be set at instance creation} 7 1}

test type-validate-then-configure {-validatemethod runs first and can refuse; -configuremethod stores} -body {
    set a [tt_thing %AUTO% -enabled yes]
    $a configure -both ok
    set r [list [$a cget -enabled] [$a cget -both] [$a log]]
    lappend r [catch {$a configure -both bad} e] $e [$a cget -both]
    lappend r [catch {$a configure -tier 9} e] $e [$a cget -tier]
} -cleanup tt_cleanup -result {1 <ok> {validate:ok configure:ok} 1 {bad both} <ok> 1 {bad tier 9} 1}

test type-unknown-options-are-refused {cget, configure and configurelist name the option; an odd list names the last} -body {
    set a [tt_thing %AUTO%]
    list [catch {$a cget -nope} e] $e [catch {$a configure -nope 1} e] $e \
         [catch {$a configurelist {-port}} e] $e [catch {tt_thing %AUTO% -nope 1} e] $e
} -cleanup tt_cleanup -result {1 {unknown option "-nope"} 1 {unknown option "-nope"} 1 {value for "-port" missing} 1 {unknown option "-nope"}}

test type-delegated-options-are-the-component-s {delegate option, with and without as} -body {
    set a [tt_thing %AUTO% -host example.org]
    $a configure -remote-port 5223
    list [$a cget -host] [$a conn cget -host] [$a cget -remote-port] [$a conn cget -port]
} -cleanup tt_cleanup -result {example.org example.org 5223 5223}

test type-components-and-delegated-methods {-public, delegate method with and without as} -body {
    set a [tt_thing %AUTO% -host x]
    list [$a conn send hi] [$a send hi] [$a shout yo]
} -cleanup tt_cleanup -result {{sent hi via x} {sent hi via x} {sent yo via x}}

test type-two-word-methods {method {iq request} and delegate method {sub echo}: called as two words, an unknown second refused} -body {
    set a [tt_thing %AUTO%]
    list [$a iq request 1] [$a iq handler] [$a sub echo a b] [$a sub say x] \
        [catch {$a iq nope} e] $e [catch {$a sub} e] $e
} -cleanup tt_cleanup -result {{request 1} handler {a b} {said x} 1 {unknown subcommand "iq nope": must be handler, request} 1 {wrong # args: should be "sub subcommand ?arg ...?"}}

test type-a-public-component-and-two-word-delegates-share-the-word {`$client storage info` the delegate, `$client storage x` the component} -setup {
    tacky::type tt_store { method lock_info {} { return locked }; method other {a} { return other:$a } }
    tacky::type tt_owner {
        component storage -public storage
        delegate method {storage info} to storage as lock_info
        constructor {} { install storage using tt_store %AUTO% }
    }
} -body {
    set o [tt_owner %AUTO%]
    list [$o storage info] [$o storage other 1]
} -cleanup {
    tt_owner destroy
    tt_store destroy
} -result {locked other:1}

test type-mymethod-myproc-myvar-mytypevar {the helpers as snit had them} -body {
    set a [tt_thing %AUTO%]
    set cb [$a cb]
    list [{*}$cb] [$a mp] [{*}[$a mp]] [set [$a mv]] [set [$a mtv]] [::tt_thing::FromProc]
} -cleanup tt_cleanup -result [list priv {::tt_thing::Helper 2} 2 10 1 ::tt_thing::Plain]

test type-capitalised-methods-are-public {as in snit, `$obj Priv` works from outside} -body {
    set a [tt_thing %AUTO%]
    $a Priv
} -cleanup tt_cleanup -result priv

test type-typemethods {a typemethod sees the typevariables and $type} -body {
    tt_thing %AUTO%
    tt_thing %AUTO%
    tt_thing total
} -cleanup tt_cleanup -result 2

test type-info {info instances on the type; info type, vars and options on an instance} -body {
    set a [tt_thing t1]
    list [tt_thing info instances] [$a info type] \
        [expr {[$a info vars options] eq "[info object namespace $a]::options"}] \
        [expr {[llength [$a info vars]] > 5}] [lsort [$a info options]]
} -cleanup tt_cleanup -result {::t1 ::tt_thing 1 1 {-both -enabled -flag -host -id -port -remote-port -tier -x}}

test type-a-constructor-that-fails-destroys-the-instance {the destructor runs, the command is gone, the error is the constructor's} -body {
    list [catch {tt_thing t1 -tier 9} e] $e [info commands ::t1] $::tt_destroyed
} -cleanup tt_cleanup -result {1 {bad tier 9} {} ::t1}

test type-without-a-constructor-configures-from-its-arguments {snit's implicit constructor} -body {
    set c [tt_conn %AUTO% -host a -port 1]
    list [$c cget -host] [$c cget -port]
} -cleanup { foreach o [tt_conn info instances] { $o destroy } } -result {a 1}

test type-delegate-star-using {delegate method * using: %s and %m} -setup {
    tacky::type tt_router {
        delegate method * using {%s Route %m}
        method Route {m args} { list routed $m $args }
    }
} -body {
    set r [tt_router %AUTO%]
    list [$r anything a b] [$r other]
} -cleanup { tt_router destroy } -result {{routed anything {a b}} {routed other {}}}

test type-delegate-star-to-component {delegate method * to COMP} -setup {
    tacky::type tt_fwd {
        component inner
        delegate method * to inner
        constructor {} { install inner using tt_conn %AUTO% -host fwd }
    }
} -body {
    [tt_fwd %AUTO%] send x
} -cleanup { tt_fwd destroy; foreach o [tt_conn info instances] { $o destroy } } -result {sent x via fwd}

test type-macro {a macro is a keyword that calls the others} -setup {
    tacky::type::macro tt_twice {name body} {
        method $name {} $body
        method ${name}2 {} "string repeat \[my $name\] 2"
    }
    tacky::type tt_mac { tt_twice hi {return hi} }
} -body {
    set m [tt_mac %AUTO%]
    list [$m hi] [$m hi2]
} -cleanup { tt_mac destroy; rename ::tacky::type::kw::tt_twice {} } -result {hi hihi}

test type-method-later {tacky::type::method adds or replaces a method on every instance} -body {
    set a [tt_thing %AUTO%]
    tacky::type::method tt_thing extra {} { return "extra $n" }
    $a extra
} -cleanup { tt_cleanup; oo::define tt_thing deletemethod extra } -result {extra 10}

test type-redefined-replaces-the-old {a type defined again is the new one; the old instances go} -setup {
    tacky::type tt_re { option -a 1 }
    set old [tt_re %AUTO%]
} -body {
    tacky::type tt_re { option -b 2 }
    set new [tt_re %AUTO%]
    list [info commands $old] [$new cget -b] [catch {$new cget -a}]
} -cleanup { tt_re destroy } -result {{} 2 1}

test type-errors-name-the-misuse {an unknown option flag, a two-declared name, a bad delegate, a keyword outside a body} -body {
    list [catch {tacky::type tt_bad { option -a -dflt 1 }} e] $e \
         [catch {tacky::type tt_bad { variable a; typevariable a }} e] $e \
         [catch {tacky::type tt_bad { delegate method x to }} e] $e \
         [catch {::tacky::type::kw::method a {} {}} e] $e \
         [info commands ::tt_bad]
} -result {1 {option -a: unknown flag -dflt} 1 {tacky::type ::tt_bad: declared twice: a} 1 {delegate method x to: delegate method NAME to COMP ?as TARGET?} 1 {::tacky::type::kw::method: not inside a tacky::type body} {}}

test type-body-locals-stay-local {Tcl in a body runs in a proc frame: a loop declares components} -setup {
    tacky::type tt_loop {
        set mods {a b}
        foreach m $mods { component $m -public $m }
        constructor {} { install a using tt_conn %AUTO% -host A; install b using tt_conn %AUTO% -host B }
    }
} -body {
    set o [tt_loop %AUTO%]
    list [$o a send 1] [$o b send 2] [info exists ::tacky::type::kw::mods]
} -cleanup { tt_loop destroy; foreach o [tt_conn info instances] { $o destroy } } -result {{sent 1 via A} {sent 2 via B} 0}

test type-a-namespace-that-exists-before-the-type {procs put in TYPE:: before tacky::type stay callable} -setup {
    namespace eval ::tt_pre { variable v 1; variable a; array set a {k 2}; proc early {{x e}} { return early$x } }
} -body {
    tacky::type tt_pre { method m {} { early } }
    list [::tt_pre::early] [[tt_pre %AUTO%] m] [set ::tt_pre::v] [set ::tt_pre::a(k)]
} -cleanup { tt_pre destroy } -result {earlye earlye 1 2}

test type-the-type-namespace-s-path-reaches-the-methods {a path given TYPE:: after the type: its commands called bare from methods, the helpers kept} -setup {
    namespace eval ::tt_far { proc far {} { return far } }
    tacky::type tt_path { method m {} { list [far] [mytypevar x] } }
    namespace eval ::tt_path { namespace path [list ::tt_far {*}[namespace path]] }
} -body {
    [tt_path %AUTO%] m
} -cleanup { tt_path destroy; namespace delete ::tt_far } -result {far ::tt_path::x}

test type-self-is-each-call-s-own {a method that sets $self as a local leaves the next call's alone, as snit's argument was} -setup {
    tacky::type tt_local {
        method clobber {} { set self someone@example.com; set type x; return $self }
        method who {} { list [namespace tail $self] [namespace tail $type] }
    }
} -body {
    set o [tt_local t_local]
    list [$o clobber] [$o who]
} -cleanup { tt_local destroy } -result {someone@example.com {t_local tt_local}}

test type-capitalised-typemethods-are-the-type-s {`TYPE TakeFaults` calls the typemethod, not create} -setup {
    tacky::type tt_tm { typevariable n 3; typemethod TakeFaults {} { return $n } }
} -body {
    list [tt_tm TakeFaults] [tt_tm info instances]
} -cleanup { tt_tm destroy } -result {3 {}}

test type-a-relative-name-from-a-method-is-made-in-the-type-s-namespace {as snit's methods ran there: not inside the instance's, which would take it along} -setup {
    tacky::type tt_maker { method make {name} { tt_conn $name } }
} -body {
    set m [tt_maker %AUTO%]
    set made [$m make child]
    $m destroy
    list $made [info commands $made]
} -cleanup { tt_maker destroy; catch {::tt_maker::child destroy} } -result {::tt_maker::child ::tt_maker::child}

test type-info-methods {the instance's public methods, snit's own among them} -body {
    set a [tt_conn %AUTO%]
    $a info methods
} -cleanup { foreach o [tt_conn info instances] { $o destroy } } -result {cget configure configurelist destroy echo info send}

test type-snit-loads-on-first-use {a module that says snit::type without requiring snit, as on a branch from before tacky::type, still works; snit is not loaded until then} -setup {
    set i [interp create]
    $i eval [list set auto_path $::auto_path]
} -body {
    $i eval {
        package require tacky::core::type
        set before [expr {![catch {package present snit}]}]
        namespace eval ::old { snit::type thing { method m {} { return ok } } }
        list $before [expr {![catch {package present snit}]}] [::old::thing t] [t m]
    }
} -cleanup { interp delete $i } -result {0 1 ::t ok}

cleanupTests
