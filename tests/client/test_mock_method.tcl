# tacky::testhelpers::mock (tests/client/mock_method.tcl): renaming,
# replacing and tracing a tacky::type's methods from a suite, as the suites
# did to snit's Snit_method procs -- on every instance, with the real method
# still reachable, and put back as it was.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::mock

tacky::type mm_thing {
    variable n 0
    method add {a {b 1}} { incr n [expr {$a + $b}] }
    method Twice {x} { list $x $x }
    method fail {} { error "it failed" }
}

test mock-proc-replaces-on-every-instance {mock_proc with snit's leading arguments, the instance's variables in reach} -body {
    set a [mm_thing %AUTO%]
    set b [mm_thing %AUTO%]
    mock_rename mm_thing add add.real
    mock_proc mm_thing add {type selfns win self a {b 1}} { list mocked [$self add.real $a $b] $type }
    set r [list [$a add 2] [$b add 5 5]]
    mock_rename mm_thing add {}
    mock_rename mm_thing add.real add
    lappend r [$a add 1]
} -cleanup { foreach o [mm_thing info instances] { $o destroy } } -result {{mocked 3 ::mm_thing} {mocked 10 ::mm_thing} 5}

test mock-proc-a-capitalised-method-stays-public {Twice replaced is still called from outside} -body {
    set a [mm_thing %AUTO%]
    mock_rename mm_thing Twice Twice.real
    mock_proc mm_thing Twice {type selfns win self x} { list once $x }
    set r [list [$a Twice 1] [$a Twice.real 2]]
    mock_rename mm_thing Twice {}
    mock_rename mm_thing Twice.real Twice
    lappend r [$a Twice 3]
} -cleanup { foreach o [mm_thing info instances] { $o destroy } } -result {{once 1} {2 2} {3 3}}

test mock-trace-enter-and-leave {the command a callback sees is snit's shape; an error passes through; removing the last trace restores the method} -body {
    set a [mm_thing %AUTO%]
    set ::seen {}
    proc ::mm_enter {cmd op} { lappend ::seen [list [lindex $cmd 0] [lrange $cmd 5 end] $op] }
    proc ::mm_leave {cmd code result op} { lappend ::seen [list $code $result $op] }
    mock_trace add mm_thing add enter ::mm_enter
    mock_trace add mm_thing add leave ::mm_leave
    mock_trace add mm_thing fail leave ::mm_leave
    $a add 2 3
    set err [list [catch {$a fail} e] $e]
    mock_trace remove mm_thing add enter ::mm_enter
    $a add 1
    mock_trace remove mm_thing add leave ::mm_leave
    mock_trace remove mm_thing fail leave ::mm_leave
    $a add 1
    list $::seen $err [lsort [info class methods mm_thing]]
} -cleanup { foreach o [mm_thing info instances] { $o destroy } } -result {{{::mm_thing::Snit_methodadd {2 3} enter} {0 5 leave} {1 {it failed} leave} {0 7 leave}} {1 {it failed}} {Twice add cget configure configurelist fail info}}

cleanupTests
