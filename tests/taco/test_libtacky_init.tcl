# The public boot procedures a host calls (libtacky/tacky.tcl): tacky_init,
# tacky_init_threaded and the tacky_init_class they share.
# The other suites build the front-end classes directly (helpers.tcl), so this
# is where the one-call boot a host such as examples/tacky-tk uses is shown to leave
# a working ::tacky, the background-error reporter and, where the host has a
# Tk image cache, the avatar cache behind it.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

# The boot installs ::bgerror; it must not follow the test into the next one.
proc init_cleanup {} {
    catch {avatarcache destroy}
    catch {tacky destroy}
    catch {interp alias {} ::bgerror {}}
    catch {rename ::bgerror {}}
}

set boot_args [list -transient 1 {*}[tacky_backend_args [tacky_test_backend]] -transfer builtin]

test libtacky-init-builds-the-in-process-front-end {tacky_init leaves ::tacky as the in-process front end over a live taco} \
    -body {
        tacky_init {*}$boot_args
        list [info object class ::tacky] [tacky account list] \
            [tacky account exists -acc nobody@example.com]
    } -cleanup init_cleanup -result {::tacky_type {} 0}

test libtacky-init-installs-tacos-bgerror {after tacky_init a background error goes to taco's reporter} \
    -body {
        tacky_init {*}$boot_args
        string match {*::taco_bg::report*} [info body ::bgerror]
    } -cleanup init_cleanup -result 1

test libtacky-init-passes-the-debug-flags-to-jlog {the --debug-* flags reach jlog and the rest reach taco} \
    -setup {
        set before [jlog cget -defaultlevel]
        set sink [jlog cget -logproc]
        jlog configure -logproc {apply {{opts} {}}}
    } -body {
        tacky_init -debug-level info {*}$boot_args
        list [jlog cget -defaultlevel] [tacky account list]
    } -cleanup {
        init_cleanup
        jlog configure -defaultlevel $before -logproc $sink
    } -result {info {}}

# A host with Tk has gui/avatarcache.tcl's tk_avatarcache; the boot builds the
# one avatar cache on it. Here a stand-in with the same three primitives.
test libtacky-init-class-builds-the-hosts-avatar-cache {with tk_avatarcache defined the boot creates `avatarcache`, listening on the new ::tacky} \
    -setup {
        oo::class create ::tk_avatarcache {
            superclass avatarcache_base
            method CreateDefault {} { return default-image }
            method CreateImage {data size} { return image-$size }
            method DeleteImage {img} {}
        }
    } -body {
        tacky_init_class tacky_type {*}$boot_args
        list [info object class ::avatarcache] [avatarcache default] \
            [tacky listening ::avatarcache]
    } -cleanup {
        init_cleanup
        ::tk_avatarcache destroy
    } -result {::tk_avatarcache default-image 1}

test libtacky-init-class-without-tk-has-no-avatar-cache {without tk_avatarcache there is no avatarcache command} \
    -body {
        tacky_init_class tacky_type {*}$boot_args
        info commands ::avatarcache
    } -cleanup init_cleanup -result {}

# The image's Tcl has no Thread package, so the threaded front end cannot be
# built here; what can be shown is that the boot says so and leaves nothing
# half-made behind.
test libtacky-init-threaded-needs-thread {without the Thread package tacky_init_threaded refuses and builds no ::tacky} \
    -constraints {!hasThread} -body {
        set rc [catch {tacky_init_threaded {*}$boot_args} err]
        list $rc [string match {*Thread*} $err] [info commands ::tacky]
    } -cleanup init_cleanup -result {1 1 {}}

test libtacky-init-threaded-builds-the-thread-front-end {with Thread, tacky_init_threaded leaves the threaded front end} \
    -constraints hasThread -body {
        tacky_init_threaded {*}$boot_args
        list [info object class ::tacky] [wait_call tacky account list]
    } -cleanup init_cleanup -result {::tacky_threaded_type {}}
