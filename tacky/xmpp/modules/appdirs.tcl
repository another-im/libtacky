# config: accounts.db. data: per-account databases and downloaded attachments.
# cache: regenerable files only. On Darwin config and data are one directory.
#
# `app` names the product that owns the profile (backend's -app-name): with one,
# every root gains it as a leaf under libtacky's -- ~/.config/libtacky/<app>,
# ~/.local/share/libtacky/<app>, ~/.cache/libtacky/<app>; on Darwin
# ~/Library/Application Support/libtacky/<app> and ~/Library/Caches/libtacky/<app>;
# on Windows %APPDATA%\libtacky\<app>, %LOCALAPPDATA%\libtacky\<app>\data and
# ...\cache -- so two products on one machine keep their accounts, their
# stores and their XMPP resources apart (ONE-CLIENT.md; before it every host
# shared ~/.config/libtacky and so one resource). Empty, the roots are libtacky's
# own (`libtacky`). Nothing is read or moved from the other layout.
proc appdirs {which {app ""}} {
    switch -- $::tcl_platform(os) {
        Linux {
            switch -- $which {
                config {
                    set base [if {[info exists ::env(XDG_CONFIG_HOME)]} {
                        string cat $::env(XDG_CONFIG_HOME)
                    } else {
                        file join $::env(HOME) .config
                    }]
                }
                data {
                    set base [if {[info exists ::env(XDG_DATA_HOME)]} {
                        string cat $::env(XDG_DATA_HOME)
                    } else {
                        file join $::env(HOME) .local share
                    }]
                }
                default {
                    set base [if {[info exists ::env(XDG_CACHE_HOME)]} {
                        string cat $::env(XDG_CACHE_HOME)
                    } else {
                        file join $::env(HOME) .cache
                    }]
                }
            }
        }
        Darwin {
            if {$which in {config data}} {
                set base [file join $::env(HOME) Library {Application Support}]
            } else {
                set base [file join $::env(HOME) Library Caches]
            }
        }
        default {
            # Data is not roaming: the OMEMO identity key is per-device.
            set leaf [if {$app ne ""} {list $app}]
            switch -- $which {
                config  { return [file join $::env(APPDATA) libtacky {*}$leaf] }
                data    { return [file join $::env(LOCALAPPDATA) libtacky {*}$leaf data] }
                default { return [file join $::env(LOCALAPPDATA) libtacky {*}$leaf cache] }
            }
        }
    }
    if {$app eq ""} { return [file join $base libtacky] }
    return [file join $base libtacky $app]
}

# What -app-name accepts: one path component, printable, no separators, no
# leading dot (a hidden profile would be a surprise), at most 64 characters.
proc appdirs_valid_app {app} {
    if {$app eq ""} { return 1 }
    if {[string length $app] > 64} { return 0 }
    return [regexp {^[A-Za-z0-9][A-Za-z0-9._ -]*$} $app]
}

# Only the leaf is restricted; parents like ~/.local/share are shared.
proc appdirs_mkprivate {dir} {
    file mkdir $dir
    if {$::tcl_platform(platform) eq "unix"
            && [catch {file attributes $dir -permissions 0700} err]} {
        jlog inform "could not restrict $dir: $err"
    }
}
