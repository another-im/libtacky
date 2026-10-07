# tacky_storage's raw state and Readable (modules/storage.tcl): unlike
# `status`, which reports a pending encrypt or decrypt, `state` is only ever
# plaintext, unlocked or locked -- what file.tcl's at-rest encryption gate
# reads -- and Readable is true whenever the store is open.
package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client

# These build tacky_type directly; its own `tacky emit` calls need a ::tacky.
proc st_stub_tacky {} {
    catch {rename ::tacky {}}
    proc ::tacky {args} {}
}

proc st_dirs {} {
    set cfg [file tempdir tacky-storage-state]
    file mkdir [file join $cfg data] [file join $cfg cache]
    return [list $cfg [file join $cfg data] [file join $cfg cache]]
}

set persistent {
    -setup {
        st_stub_tacky
        jlog configure -logproc {apply {{opts} {}}}
        lassign [st_dirs] cfg data cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
    }
    -cleanup {
        catch {t destroy}
        catch {rename ::tacky {}}
        jlog configure -logproc ""
        file delete -force $cfg
    }
}

test storage-state-plaintext-transient {a transient store is plaintext and readable} \
    -setup {
        st_stub_tacky
        tacky_type create ::t -media-backend remote
    } -cleanup {
        t destroy
        catch {rename ::tacky {}}
    } -body {
        list [t storage state] [t storage Readable]
    } -result {plaintext 1}

test storage-state-through-encrypt-lock-unlock {state moves plaintext, unlocked, locked, unlocked; Readable is false only while locked} \
    {*}$persistent -body {
        set out [list [t storage state] [t storage Readable]]
        t storage encrypt -passphrase pw
        lappend out [t storage state] [t storage Readable]
        t storage lock
        lappend out [t storage state] [t storage Readable]
        t storage unlock -passphrase pw
        lappend out [t storage state] [t storage Readable]
    } -result {plaintext 1 unlocked 1 locked 0 unlocked 1}

test storage-state-ignores-a-pending-request {a requested encrypt changes status but not state: the store is still plaintext until the relaunch} \
    {*}$persistent -body {
        t storage request_encrypt
        list [t storage status] [t storage state] [t storage Readable]
    } -result {pending-encrypt plaintext 1}
