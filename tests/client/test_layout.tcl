# test_layout.tcl - tacky/xmpp keeps its order (tacky/xmpp/README.md): every
# file is in its folder's README and loaded by something, no name is there
# twice, and no file grows over what a person can read.

package require tcltest
namespace import ::tcltest::*

namespace eval ::layout {
    variable Root [file join [file dirname [file normalize [info script]]] .. .. tacky xmpp]
    variable Root [file normalize $Root]

    # The most lines of code a file may have, comments and blank lines not
    # counted.
    variable Limit 10000
    # The files over it, with what they have. The list only gets shorter and
    # its numbers only smaller: when a file shrinks, write the new number (the
    # test asks for it from 100 lines on), when it is under the limit, take the
    # line out.
    variable Over {
    }

    # The core: what knows no other network and no optional encryption by its
    # module's name (tacky/xmpp/client/ask.tcl), and the lines of code that
    # call one all the same. This list too only gets shorter. (A module's
    # element of https://ns.another.im/ is handed to its owner: `ask element`.)
    variable Core {messages notify rooms people files calls discovery store client session base encryption/omemo}
    variable Module {\$(client|options\(-client\)) (has )?(mux|muxvoice|matrix|matrixrtc|mtproto|otr|chatmail|ox)\M}
    variable Named {
        messages/store/dress.tcl      1
        discovery/pubsub.tcl          1
    }
    # The one place that has the secret chats' two words side by side: the
    # store's rows carry them, whatever module is there (message.tcl).
    variable Words {messages/message/writers.tcl {typevariable SECRET_ROWS {otr mtproto}}}

    source [file join $Root modules.tcl]
}

proc ::layout::Read {path} {
    set ch [open $path r]
    fconfigure $ch -encoding utf-8
    try { return [read $ch] } finally { close $ch }
}

# Every script under DIR ("" for tacky/xmpp itself), as paths from there.
proc ::layout::Scripts {{dir ""}} {
    variable Root
    set out {}
    foreach f [lsort [glob -nocomplain -tails -directory $Root [file join $dir *]]] {
        if {[file isdirectory [file join $Root $f]]} {
            lappend out {*}[Scripts $f]
        } elseif {[file extension $f] eq ".tcl"} {
            lappend out $f
        }
    }
    return $out
}

# The lines of a text that are code.
proc ::layout::Code {text} {
    lmap line [split $text \n] {
        set line [string trim $line]
        if {$line eq "" || [string index $line 0] eq "#"} continue
        set line
    }
}

# Whether TEXT names the file NAME (and not another that ends like it).
proc ::layout::Names {text name} {
    regexp "(^|\[^A-Za-z0-9_-\])[string map {. \\.} $name]" $text
}

test layout-readme "every file is in its folder's README" -body {
    lmap f [::layout::Scripts] {
        set readme [file join $::layout::Root [file dirname $f] README.md]
        if {[file exists $readme] && [::layout::Names [::layout::Read $readme] [file tail $f]]} continue
        set f
    }
} -result {}

test layout-readme-files "a folder's README lists no file that is not there" -body {
    set out {}
    foreach dir [lsort -unique [lmap f [::layout::Scripts] {file dirname $f}]] {
        set readme [::layout::Read [file join $::layout::Root $dir README.md]]
        foreach {- name} [regexp -all -inline -line {^\| `?([\w-]+\.tcl)`?[ |]} $readme] {
            if {![file exists [file join $::layout::Root $dir $name]]} { lappend out $dir/$name }
        }
    }
    set out
} -result {}

test layout-loaded "every file is in modules.tcl, or another file loads it" -body {
    set mods [::tacky::xmpp::modules::files]
    set code {}
    foreach f [::layout::Scripts] {
        dict set code $f [join [::layout::Code [::layout::Read [file join $::layout::Root $f]]] \n]
    }
    lmap f [::layout::Scripts] {
        set full [file join $::layout::Root $f]
        # A list in the same folder has the names without .tcl.
        if {$full in $mods || $f in {xmpp.tcl pkgIndex.tcl}} continue
        set name [file tail $f]
        set found 0
        dict for {other text} $code {
            if {$other eq $f} continue
            if {[::layout::Names $text $name]
                    || ([file dirname $other] eq [file dirname $f] && [regexp {\msource\M} $text]
                        && [regexp "(^|\\s|\{)[file rootname $name](\\s|\}|$)" $text])} { set found 1; break }
        }
        if {$found} continue
        set f
    }
} -result {}

test layout-modules "every file modules.tcl names is there" -body {
    lmap f [::tacky::xmpp::modules::files] { if {[file exists $f]} continue; set f }
} -result {}

test layout-names "no two files have one name" -body {
    set seen {}
    foreach f [::layout::Scripts] { dict lappend seen [file tail $f] $f }
    lmap fs [dict values $seen] { if {[llength $fs] < 2} continue; set fs }
} -result {}

test layout-size "no file has over 10,000 lines of code but the named ones, and they only shrink" -body {
    set out {}
    foreach f [::layout::Scripts] {
        set n [llength [::layout::Code [::layout::Read [file join $::layout::Root $f]]]]
        if {![dict exists $::layout::Over $f]} {
            if {$n > $::layout::Limit} { lappend out "$f has $n lines of code" }
            continue
        }
        set was [dict get $::layout::Over $f]
        if {$n > $was} {
            lappend out "$f grew from $was to $n"
        } elseif {$n <= $::layout::Limit} {
            lappend out "$f has $n: take it off the list"
        } elseif {$was - $n >= 100} {
            lappend out "$f shrank to $n: write it into the list"
        }
    }
    foreach f [dict keys $::layout::Over] {
        if {![file exists [file join $::layout::Root $f]]} { lappend out "$f is not there" }
    }
    set out
} -result {}

test layout-olm-rows-commit "in encryption/olm nothing writes the store but rows.tcl: a commit beside it could go before a ratchet that waits there" -body {
    set out {}
    foreach f [::layout::Scripts] {
        if {![string match */encryption/olm/* $f]} continue
        set n [llength [lsearch -all -regexp [::layout::Code [::layout::Read [file join $::layout::Root $f]]] \
            {\mstore\M\s+commit\M}]]
        if {($n > 0) != ([file tail $f] eq "rows.tcl")} { lappend out "$f: $n" }
    }
    set out
} -result {}

test layout-core-names-no-module "the core calls no other network's or optional encryption's module by its name, but where it still does, and that only gets less; the secret chats' two words stand together in one place" -body {
    set out {}
    set words {}
    foreach f [::layout::Scripts] {
        if {![llength [lmap dir $::layout::Core { if {![string match $dir/* $f]} continue; set dir }]]} continue
        set code [::layout::Code [::layout::Read [file join $::layout::Root $f]]]
        set n [llength [lsearch -all -regexp $code $::layout::Module]]
        set was [dict getdef $::layout::Named $f 0]
        if {$n > $was} { lappend out "$f names modules on $n lines, not $was: ask (client/ask.tcl)" }
        if {!$n && $was} { lappend out "$f names none: take it off the list" }
        foreach line [lsearch -all -inline -regexp $code {\{(otr mtproto|mtproto otr)\}}] { lappend words $f $line }
    }
    if {$words ne $::layout::Words} { lappend out "the secret chats' words: $words" }
    set out
} -result {}

test layout-olm-names-no-network "the Matrix encryption calls nothing of a gateway, its backup or its calls by name: it asks through bridge.tcl, which names the gateway's module in the word for a build that has none" -body {
    set out {}
    foreach f [::layout::Scripts] {
        if {![string match tacky/xmpp/encryption/olm/* $f]} continue
        set code [::layout::Code [::layout::Read [file join $::layout::Root $f]]]
        foreach line [lsearch -all -inline -regexp $code {matrixgateway|matrixbackup|matrixcall|matrixrtc|muxvoice}] {
            if {[string match */bridge.tcl $f] && [string match "*NOT_BUILT matrixgateway*" $line]} continue
            lappend out "$f: [string trim $line]"
        }
    }
    set out
} -result {}

# The files README.md, ROBOTS.md and docs/ (but for docs/protocol/ and
# docs/proposals/, which tell of what is gone and of other programs too) name
# by a path from the top.
test layout-docs-paths "a path README, ROBOTS or docs/ names is there" -body {
    set top [file join $::layout::Root .. ..]
    # Named as gone (a history, a removed protocol) or as another program's.
    set gone {
        tacky/core/net/http.tcl tacky/wire/wire.tcl tests/driver/tackydriver.tcl ext/common/atcl_json.h
        tests/e2e/test_native.tcl
        docs/protocol/history-transfer-0.md docs/protocol/history-relay-0.md docs/protocol/mux-voice-0.md
    }
    set out {}
    set docs [concat {README.md ROBOTS.md} \
        [glob -tails -directory $top docs/*.md docs/guides/*.md docs/modules/*.md]]
    foreach doc [lsort $docs] {
        foreach {- path} [regexp -all -inline \
                {(?:^|[^\w/.$<>*\}-])((?:tacky|tests|ext|docs|tools|docker|platforms|embed|schema|examples)/[\w./-]+\.(?:tcl|md|c|h|py|sh|mk|json|c|Dockerfile))\M} \
                [::layout::Read [file join $top $doc]]] {
            if {$path in $gone || [string match */NN-title.md $path] || [file exists [file join $top $path]]} continue
            lappend out "$doc: $path"
        }
    }
    lsort -unique $out
} -result {}

test layout-readme-counts "README has the handbook's counts of modules, methods, events and types" -body {
    set top [file join $::layout::Root .. ..]
    set counts {(\d+) modules,\s+(\d+)\s+methods,\s+(\d+)\s+events,\s+(\d+)\s+types}
    set readme [regexp -inline $counts [::layout::Read [file join $top README.md]]]
    set handbook [regexp -inline $counts [::layout::Read [file join $top HANDBOOK.md]]]
    expr {[llength $readme] == 5 && [lrange $readme 1 end] eq [lrange $handbook 1 end]
        ? "same" : "$readme, not $handbook"}
} -result same

namespace delete ::layout
::tcltest::cleanupTests
