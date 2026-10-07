# Where a profile lives (tacky/xmpp/modules/appdirs.tcl): tacky's three roots
# per platform, and the product's leaf under them once backend is given an
# -app-name (ONE-CLIENT.md): ~/.config/libtacky/<name> and its siblings, so two
# products on one machine share nothing. The platform and the environment
# are faked per test; nothing here touches the real home.

package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client

# Run $body with tcl_platform(os)/(platform) and a HOME/XDG/APPDATA
# environment of the test's choosing, restoring everything afterwards.
proc with_platform {os platform env body} {
    set savedOs $::tcl_platform(os)
    set savedPlatform $::tcl_platform(platform)
    array set savedEnv {}
    foreach v {HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME APPDATA LOCALAPPDATA} {
        if {[info exists ::env($v)]} { set savedEnv($v) $::env($v) }
        catch {unset ::env($v)}
    }
    foreach {k v} $env { set ::env($k) $v }
    set ::tcl_platform(os) $os
    set ::tcl_platform(platform) $platform
    try {
        uplevel 1 $body
    } finally {
        set ::tcl_platform(os) $savedOs
        set ::tcl_platform(platform) $savedPlatform
        foreach v {HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME APPDATA LOCALAPPDATA} {
            catch {unset ::env($v)}
            if {[info exists savedEnv($v)]} { set ::env($v) $savedEnv($v) }
        }
    }
}

proc roots {os platform env {app ""}} {
    with_platform $os $platform $env {
        list [appdirs config $app] [appdirs data $app] [appdirs cache $app]
    }
}

# --- the roots per platform --------------------------------------------------

test appdirs-linux-plain {Linux without an app name: tacky under the XDG defaults} -body {
    roots Linux unix {HOME /home/u}
} -result {/home/u/.config/libtacky /home/u/.local/share/libtacky /home/u/.cache/libtacky}

test appdirs-linux-xdg {Linux honours the XDG variables} -body {
    roots Linux unix {HOME /home/u XDG_CONFIG_HOME /c XDG_DATA_HOME /d XDG_CACHE_HOME /k}
} -result {/c/libtacky /d/libtacky /k/libtacky}

test appdirs-linux-app {Linux with an app name: the leaf under each of tacky's roots} -body {
    roots Linux unix {HOME /home/u} example.app
} -result {/home/u/.config/libtacky/example.app /home/u/.local/share/libtacky/example.app /home/u/.cache/libtacky/example.app}

test appdirs-linux-xdg-app {the leaf follows the XDG variables too} -body {
    roots Linux unix {HOME /home/u XDG_CONFIG_HOME /c XDG_DATA_HOME /d XDG_CACHE_HOME /k} example.app
} -result {/c/libtacky/example.app /d/libtacky/example.app /k/libtacky/example.app}

test appdirs-darwin-plain {macOS: config and data share Application Support, cache under Caches} -body {
    roots Darwin unix {HOME /Users/u}
} -result {{/Users/u/Library/Application Support/libtacky} {/Users/u/Library/Application Support/libtacky} /Users/u/Library/Caches/libtacky}

test appdirs-darwin-app {macOS with an app name} -body {
    roots Darwin unix {HOME /Users/u} example.app
} -result {{/Users/u/Library/Application Support/libtacky/example.app} {/Users/u/Library/Application Support/libtacky/example.app} /Users/u/Library/Caches/libtacky/example.app}

test appdirs-windows-plain {Windows: config roams, data and cache do not} -body {
    roots {Windows NT} windows {APPDATA C:/Users/u/AppData/Roaming LOCALAPPDATA C:/Users/u/AppData/Local}
} -result {C:/Users/u/AppData/Roaming/libtacky C:/Users/u/AppData/Local/libtacky/data C:/Users/u/AppData/Local/libtacky/cache}

test appdirs-windows-app {Windows with an app name: the leaf before data and cache} -body {
    roots {Windows NT} windows {APPDATA C:/Users/u/AppData/Roaming LOCALAPPDATA C:/Users/u/AppData/Local} example.app
} -result {C:/Users/u/AppData/Roaming/libtacky/example.app C:/Users/u/AppData/Local/libtacky/example.app/data C:/Users/u/AppData/Local/libtacky/example.app/cache}

# --- what a name may be -------------------------------------------------------

test appdirs-valid-names {a name is one plain path component} -body {
    lmap n [list {} example.app {example.app eesti} my_app Ab-1 .hidden a/b "a\\b" {x y z} "\t"] {appdirs_valid_app $n}
} -result {1 1 1 1 1 0 0 0 1 0}

test appdirs-valid-length {sixty-four characters is the most} -body {
    list [appdirs_valid_app [string repeat a 64]] [appdirs_valid_app [string repeat a 65]]
} -result {1 0}

# --- backend -----------------------------------------------------------------------

test appdirs-backend-app-name {backend -app-name puts the profile under the leaf, created private} \
    -setup {
        set home [file tempdir tacky-appdirs-test]
    } -cleanup {
        catch {tacky destroy}
        file delete -force $home
    } -body {
        with_platform Linux unix [list HOME $home] {
            tacky_driver create ::tacky -media-backend remote -transient 0 -app-name example.app
        }
        set cfg [tacky cget -config-dir]
        set perms [expr {$::tcl_platform(platform) eq "unix"
            ? [string range [file attributes $cfg -permissions] end-2 end] : "n/a"}]
        list [string map [list $home HOME] $cfg] \
            [string map [list $home HOME] [tacky cget -data-dir]] \
            [string map [list $home HOME] [tacky cget -cache-dir]] \
            [file isdirectory $cfg] $perms \
            [file exists [file join $cfg accounts.db]]
    } -result {HOME/.config/libtacky/example.app HOME/.local/share/libtacky/example.app HOME/.cache/libtacky/example.app 1 700 1}

test appdirs-backend-explicit-dirs-win {an explicit directory wins over the leaf} \
    -setup {
        set home [file tempdir tacky-appdirs-test]
        set own [file join $home own-config]
    } -cleanup {
        catch {tacky destroy}
        file delete -force $home
    } -body {
        with_platform Linux unix [list HOME $home] {
            tacky_driver create ::tacky -media-backend remote -transient 0 -app-name example.app \
                -config-dir $own
        }
        list [string map [list $home HOME] [tacky cget -config-dir]] \
            [string map [list $home HOME] [tacky cget -data-dir]]
    } -result {HOME/own-config HOME/.local/share/libtacky/example.app}

test appdirs-backend-transient-ignores-name {-transient 1 touches no root, name or not} \
    -setup {
        set home [file tempdir tacky-appdirs-test]
    } -cleanup {
        catch {tacky destroy}
        file delete -force $home
    } -body {
        with_platform Linux unix [list HOME $home] {
            tacky_driver create ::tacky -media-backend remote -transient 1 -app-name example.app
        }
        list [tacky cget -config-dir] [file exists [file join $home .config]]
    } -result {{} 0}

test appdirs-backend-bad-name {a name that is not a path component is refused before anything is made} \
    -setup {
        set home [file tempdir tacky-appdirs-test]
    } -cleanup {
        catch {tacky destroy}
        file delete -force $home
    } -body {
        with_platform Linux unix [list HOME $home] {
            catch {tacky_driver create ::tacky -media-backend remote -transient 0 -app-name ../evil} why
        }
        list [string match {*-app-name must be one plain path component*} $why] \
            [file exists [file join $home .config]]
    } -result {1 0}
