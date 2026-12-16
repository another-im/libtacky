# fill.tcl -- run by an OLD tree's library (in that tree's container, the
# tree at /src, this directory at /upgrade): make a real installation in
# DIR and fill it through the library's own API, as a host and the network
# would, then write DIR/manifest.tcl (the snapshot check.tcl compares) and
# the in-process server's and peers' state.
#
#   tclsh9.0 /upgrade/fill.tcl DIR MODE
#     MODE  open     the five privacy keys all 1 (open, on)
#           private  all 0
#           default  untouched
source [file join [file dirname [info script]] common.tcl]
source [file join [file dirname [info script]] peers.tcl]
source [file join [file dirname [info script]] snapshot.tcl]

lassign $::UPG_ARGV DIR MODE FROM
if {$DIR eq "" || ($MODE ni {open private default} && ![string match custom:* $MODE])} {
    upg_die "usage: fill.tcl DIR open|private|default|custom:KEY=V,KEY=V"
}
foreach f [glob -nocomplain -directory $DIR *] { file delete -force $f }
# FROM: a directory with the server's and the peers' state to start from
# (another installation of the same account made them).
set ::SHARED 0
if {$FROM ne ""} {
    srv_load $FROM
    set ::SHARED 1
}
file mkdir $DIR

set ::VERSION [expr {[info exists env(LIBTACKY_DESCRIBE)] ? $env(LIBTACKY_DESCRIBE) : "?"}]
upg_log "filling $DIR mode $MODE"

boot_backend $DIR

# ---- the vault: encrypted, split into two tiers, as the apps keep it ------
set K1 [string repeat 1 32]
set K2 [string repeat 2 32]
tacky storage encrypt -passphrase $::PASS
tacky storage set_device_key -key $K1
tacky storage split -passphrase $::PASS -mainKey $K2
upg_log "storage [tacky storage status]"

# ---- installation settings ------------------------------------------------
set ::INST {}
switch -- $MODE {
    open    { foreach k $::PRIVACY_KEYS { tacky setting set -key $k -value 1; dict set ::INST $k 1 } }
    private { foreach k $::PRIVACY_KEYS { tacky setting set -key $k -value 0; dict set ::INST $k 0 } }
    default { }
}
# custom:KEY=V,...: those keys set, the others untouched.
if {[string match custom:* $MODE]} {
    foreach kv [split [string range $MODE 7 end] ,] {
        lassign [split $kv =] k v
        tacky setting set -key $k -value $v
        dict set ::INST $k $v
    }
}
# A few other installation settings, to see they stay.
tacky setting set -key link_previews -value never
tacky setting set -key attachment_autofetch -value never

# ---- accounts -------------------------------------------------------------
set ::Roster($::JUL) [list [list $::ROM both Romeo] [list $::MER both Mercutio] \
    [list benvolio@montague.lit both Benvolio] [list $::NUR both Nurse]]
set ::Roster($::NUR) [list [list $::JUL both Juliet] [list $::MER both Mercutio]]
foreach acc $::ACCS {
    tacky account add -acc $acc -password secret-[lindex [split $acc @] 0]
}
foreach acc $::ACCS { up $acc }
# An account of the installation that is never enabled (its privacy values
# must still be the installation's after the update).
if {![info exists env(UPG_ACCS)] || $env(UPG_ACCS) eq ""} {
    catch {tacky account add -acc $::FRIAR -password secret-friar}
}
upg_log "accounts up: [tacky account list]"

# ---- OMEMO peers ----------------------------------------------------------
# romeo: one device on both profiles, one on :2 alone (declined later).
if {$::SHARED} {
    peer_load $FROM
} else {
    peer_new romeo  $::ROM $::RDEV
    peer_new romeo2 $::ROM $::RDEV2
    # benvolio: a 0.3-only device.
    peer_new benvolio benvolio@montague.lit 4444
    # juliet's other own devices.
    peer_new jverified  $::JUL $::JDEV_VERIFIED
    peer_new jundecided $::JUL $::JDEV_UNDECIDED
    peer_new jdeclined  $::JUL $::JDEV_DECLINED
    peer_publish romeo {legacy v2}
    peer_publish romeo2 {v2}
    peer_publish benvolio {legacy}
    foreach n {jverified jundecided jdeclined} { peer_publish $n {legacy v2} }
}
# Let juliet hear her own list moved (a PEP event of her device list).
proc pep_event {acc owner node} {
    set payload [::srv item $owner $node current]
    feed $acc [j message -from $owner -to $acc/$::RES($acc) -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $node { j item -id current { j #as-is $payload } }
        }
    }]
}
foreach p {legacy v2} {
    pep_event $::JUL $::JUL [::xmpp::client::omemo::devicesNode $p]
    pep_event $::JUL $::ROM [::xmpp::client::omemo::devicesNode $p]
}
pep_event $::JUL benvolio@montague.lit [::xmpp::client::omemo::devicesNode legacy]
settle

source [file join [file dirname [info script]] fill_content.tcl]

# ---- snapshot -------------------------------------------------------------
settle
set m [snapshot]
dict set m meta [dict create version $::VERSION mode $MODE inst $::INST steps $::STEPS]
dict set m held $::HELD
write_manifest $DIR $m
srv_save $DIR
peer_save $DIR
upg_log "manifest written"
tacky destroy
exit 0
