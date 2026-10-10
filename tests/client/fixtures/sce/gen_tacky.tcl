# Writes tacky_<name>.xml for each of tacky_samples.tcl's envelopes, in the
# container:  docker/run.sh tclsh9.0 tests/client/fixtures/sce/gen_tacky.tcl
set here [file dirname [file normalize [info script]]]
set root [file dirname [file dirname [file dirname [file dirname $here]]]]
lappend auto_path {*}[glob -type d [file join $root _build ext *]] [file join $root tacky]
package require tacky::xmpp::sce
source [file join $here tacky_samples.tcl]
dict for {name node} [sce_samples] {
    set f [open [file join $here tacky_$name.xml] wb]
    puts -nonewline $f [::tacky::xmpp::sce::serialize $node]
    close $f
}
