# mock_method.tcl - the package tacky::testhelpers::mock: a suite's ways
# into a tacky::type's methods, which under snit were the procs
# ::TYPE::Snit_methodNAME that suites renamed, replaced and traced.
#
#   mock_rename TYPE METHOD NEW     rename a method (NEW {} deletes it); the
#                                   real one kept as METHOD.real is called
#                                   `$self METHOD.real args`
#   mock_proc TYPE METHOD ARGLIST BODY
#                                   define or replace a method; ARGLIST may
#                                   open with snit's `type selfns win self`,
#                                   which are dropped ($type, $selfns, $win
#                                   and $self are the instance's anyway)
#   mock_trace add|remove TYPE METHOD enter|leave CMD
#                                   an execution trace on the method: CMD
#                                   called as one on Snit_methodNAME was,
#                                   with [list ::TYPE::Snit_methodNAME
#                                   $type $selfns $win $self args...] and
#                                   enter, or that, the code, the result and
#                                   leave, so a callback's lindex of an
#                                   argument stays where it was
#   mock_methods TYPE               the type's own methods (not cget,
#                                   configure, configurelist, info), for a
#                                   profiler that wraps them all
#   mock_wrap TYPE METHOD BODY      METHOD replaced by BODY, a method body
#                                   over `args` in which @O@ is the command
#                                   prefix of the real method and @L@ the
#                                   label TYPE::METHOD (no leading ::); a
#                                   method declares the type's variables, so
#                                   BODY's own locals want names no type has
#
# Each acts on the type, so on every instance, as renaming the proc did.
# A traced method runs one frame deeper: `upvar 1` in it reaches the trace's
# wrapper, not its caller.

package require tacky::core::type
package provide tacky::testhelpers::mock 0.1

namespace eval ::tacky::testhelpers::mock {
    # {TYPE METHOD} -> {op cmd op cmd ...}
    variable traces {}
}

proc mock_rename {type method new} {
    set type [uplevel 1 [list namespace which $type]]
    if {$new eq ""} {
        oo::define $type deletemethod $method
        return
    }
    oo::define $type renamemethod $method $new
    oo::define $type export $new
}

proc mock_proc {type method arglist body} {
    set type [uplevel 1 [list namespace which $type]]
    if {[lmap a [lrange $arglist 0 3] { lindex $a 0 }] eq {type selfns win self}} {
        set arglist [lrange $arglist 4 end]
    }
    oo::define $type method $method -export $arglist "[::tacky::type::Locals $type $arglist $body]$body"
}

proc mock_methods {type} {
    set type [uplevel 1 [list namespace which $type]]
    lmap m [info class methods $type -private] {
        if {$m in {cget configure configurelist info unknown} || [string match <* $m]
            || [string match {* <*>} $m]} continue
        set m
    }
}

proc mock_wrap {type method body} {
    set type [uplevel 1 [list namespace which $type]]
    # A method wrapped again wraps the wrapper: each real one its own name.
    set have [info class methods $type -private]
    set n 1
    while {"$method <wrapped$n>" in $have} { incr n }
    set real "$method <wrapped$n>"
    oo::define $type renamemethod $method $real
    set body [string map [list @O@ [list my $real] @L@ [list [string trimleft $type :]::$method]] $body]
    oo::define $type method $method -export args "[::tacky::type::Locals $type args $body]$body"
}

proc mock_trace {verb type method op cmd} {
    variable ::tacky::testhelpers::mock::traces
    set type [uplevel 1 [list namespace which $type]]
    set key [list $type $method]
    set real "$method <traced>"
    switch -exact -- $verb {
        add {
            if {![dict exists $traces $key]} {
                oo::define $type renamemethod $method $real
                oo::define $type method $method -export args [string map [list \
                    %KEY% [list $key] %REAL% [list $real] %NAME% [list ${type}::Snit_method$method]] {
                    set call [list %NAME% [self class] [self namespace] [self] [self] {*}$args]
                    foreach {op cmd} [dict getdef $::tacky::testhelpers::mock::traces %KEY% {}] {
                        if {$op eq "enter"} { {*}$cmd $call enter }
                    }
                    set code [catch {my %REAL% {*}$args} result opts]
                    foreach {op cmd} [dict getdef $::tacky::testhelpers::mock::traces %KEY% {}] {
                        if {$op eq "leave"} { {*}$cmd $call $code $result leave }
                    }
                    dict incr opts -level
                    return -options $opts $result
                }]
            }
            dict lappend traces $key $op $cmd
        }
        remove {
            set kept {}
            set gone 0
            foreach {o c} [dict getdef $traces $key {}] {
                if {!$gone && $o eq $op && $c eq $cmd} { set gone 1; continue }
                lappend kept $o $c
            }
            if {[llength $kept]} {
                dict set traces $key $kept
            } elseif {[dict exists $traces $key]} {
                dict unset traces $key
                oo::define $type deletemethod $method
                oo::define $type renamemethod $real $method
                oo::define $type export $method
            }
        }
        default { return -code error "mock_trace add|remove TYPE METHOD enter|leave CMD" }
    }
}
