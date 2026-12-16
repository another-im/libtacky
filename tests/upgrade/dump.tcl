# dump.tcl -- print a manifest readably: tclsh9.0 dump.tcl DIR ?NAME?
lassign $argv dir name
if {$name eq ""} { set name manifest.tcl }
fconfigure stdout -encoding utf-8
set fh [open [file join $dir $name] r]; fconfigure $fh -encoding utf-8
eval [read $fh]; close $fh
dict for {k v} $manifest {
    if {![string match acc.* $k]} { puts "$k: $v"; continue }
    puts "######## $k"
    dict for {kk vv} $v {
        if {$kk eq "messages"} {
            dict for {chat r} $vv {
                puts "== msgs $chat [lindex $r 0] [llength [lindex $r 1]]"
                foreach m [lindex $r 1] { puts "   $m" }
            }
        } elseif {$kk in {omemo settings shared_pins tables}} {
            puts "== $kk"; dict for {a b} $vv { puts "   $a: $b" }
        } else { puts "== $kk: $vv" }
    }
}
