# A dict held to its newest entries: how the module's memories are bounded.

# Drop the oldest key (the first in its order) of the dict in the caller's
# variable $var, in place: the bounded memories evict so. `dict keys` built
# a list of every key to take the first, and the dict was copied whenever
# that list or a `dict remove` held it beside the variable.
proc DropOldestKey {var} {
    upvar 1 $var d
    dict for {k -} $d break
    if {[info exists k]} { dict unset d $k }
}
