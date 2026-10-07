# tacky::driver's one-call boot, tacky_init (tests/driver/driver.tcl).
# The other suites build tacky_driver directly (helpers.tcl), so this is where
# the boot examples/tacky-tk uses is shown to leave a working ::tacky and
# backend's background-error reporter.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

# The boot installs ::bgerror; it must not follow the test into the next one.
proc init_cleanup {} {
    catch {tacky destroy}
    catch {interp alias {} ::bgerror {}}
    catch {rename ::bgerror {}}
}

set boot_args [list -transient 1 {*}[tacky_backend_args [tacky_test_backend]] -transfer builtin]

test tackydriver-init-builds-the-in-process-front-end {tacky_init leaves ::tacky as the in-process front end over a live backend} \
    -body {
        tacky_init {*}$boot_args
        list [info object class ::tacky] [tacky account list] \
            [tacky account exists -acc nobody@example.com]
    } -cleanup init_cleanup -result {::tacky_driver {} 0}

test tackydriver-init-installs-tacos-bgerror {after tacky_init a background error goes to backend's reporter} \
    -body {
        tacky_init {*}$boot_args
        string match {*::tacky_bg::report*} [info body ::bgerror]
    } -cleanup init_cleanup -result 1
