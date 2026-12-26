# What a part of the message module keeps in the account's store for the
# next start: a table under a module name of its own (module_state), each
# row a key and a text. A part reads its table once, when it is made, and
# writes a row as the thing it stands for changes; the part's memory is
# the truth while the process lives, the store what the next one finds.
#
#   tacky::kept::rows CLIENT MODULE         {key text ...}, in key order
#   tacky::kept::get  CLIENT MODULE KEY     the text, "" for none
#   tacky::kept::put  CLIENT MODULE KEY TEXT
#   tacky::kept::drop CLIENT MODULE KEY
#
# A write that fails is logged and the part goes on: what it keeps in
# memory still holds for this run.

namespace eval ::tacky::kept {}

proc ::tacky::kept::rows {client module} {
    set out {}
    if {[catch {[$client store] module_prefix [$client account_id] $module ""} rows]} {
        jlog warn "$module: what was kept could not be read: $rows"
        return {}
    }
    foreach {key bytes} $rows { lappend out $key [encoding convertfrom utf-8 $bytes] }
    return $out
}

proc ::tacky::kept::get {client module key} {
    if {[catch {[$client store] module_get_text [$client account_id] $module $key} text]} { return "" }
    return $text
}

proc ::tacky::kept::put {client module key text} {
    if {[catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] $module $key $text]]} err]} {
        jlog warn "$module: not kept in the store: $err"
    }
}

proc ::tacky::kept::drop {client module key} {
    if {[catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
            [$client account_id] $module $key]]} err]} {
        jlog warn "$module: not dropped from the store: $err"
    }
}
