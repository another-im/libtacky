#!/usr/bin/env tclsh9.0
#
# tclimage.tcl - stage the zipfs image tcl.mk embeds in libtacky.a and zip it.
#
#   tclimage.tcl --prefix DIR --tclver 9.0 --root DIR --out FILE
#                --libs {dir ...} --sources {path ...} --excludes {name ...}
#
#   --prefix    the installed interpreter: lib/tcl<ver> and lib/tcl9/<ver>
#               are copied as tcl_library and the Tcl Modules directory
#   --root      what --sources are relative to
#   --out       the zip written; the archive parks it in .rodata and mounts
#               it with TclZipfs_MountBuffer (embed/tacky.c at
#               //zipfs:/libtacky, //zipfs:/app until 2026-10-07)
#   --libs      library directories copied under lib/ (the tcllib modules)
#   --sources   the script tree (tacky): a directory's contents, or a file,
#               copied into the image's lib/ beside the tcllib modules
#   --excludes  names skipped anywhere under --sources (tests, dist, ...)
#
# The C extensions are not in the image: embed/tacky.c calls each one's
# *_Init, which provides the package, so no index has to name them.
#
# The checkout's tree is tacky/ (lib/ until 2026-10-07); inside the image it
# stays lib/ beside tcl_library/, the one directory init.tcl below puts on
# auto_path (found from [info library], so wherever the image is mounted),
# so the archive's layout did not change with the checkout's.
#
# SOURCE_DATE_EPOCH in the environment stamps every entry with that time.

# Copy a tree, leaving out the excluded names at any depth.
proc copyTree {src dst excludes} {
    if {[file tail $src] in $excludes} return
    if {![file isdirectory $src]} {
        file mkdir [file dirname $dst]
        file copy -force $src $dst
        return
    }
    file mkdir $dst
    foreach entry [glob -nocomplain -directory $src -- * .*] {
        set tail [file tail $entry]
        if {$tail eq "." || $tail eq ".."} continue
        copyTree $entry [file join $dst $tail] $excludes
    }
}

# Stamp every file and directory under $dir with one mtime, depth first.
proc normalizeMtimes {dir epoch} {
    foreach entry [glob -nocomplain -directory $dir -- * .*] {
        set tail [file tail $entry]
        if {$tail eq "." || $tail eq ".."} continue
        if {[file type $entry] eq "link"} continue
        if {[file isdirectory $entry]} {
            normalizeMtimes $entry $epoch
        } else {
            file mtime $entry $epoch
        }
    }
    file mtime $dir $epoch
}

# ---- arguments ----
array set opt {--libs "" --sources "" --excludes ""}
foreach {a v} $argv {
    if {$a ni {--prefix --tclver --root --out --libs --sources --excludes}
            || [llength $argv] % 2} {
        puts stderr "tclimage.tcl: bad argument: $a"; exit 2
    }
    set opt($a) $v
}
foreach need {--prefix --tclver --root --out} {
    if {![info exists opt($need)]} { puts stderr "tclimage.tcl: $need is required"; exit 2 }
}
set tclVer  $opt(--tclver)
set outFile $opt(--out)

# ---- 1. a fresh staging tree ----
# Staged under this process's own name, and written to a file of its own
# that is moved into place at the end: two makes building the same image at
# once (the test phase's recursive makes do) otherwise delete each other's
# stage mid-copy or leave a half-written zip behind (an image with no
# tcl_library, "Tcl_Init failed" in the host); now the last one to finish
# wins whole.
set tmpDir [file join [file dirname $outFile] [file tail $outFile].stage.[pid]]
set partFile $outFile.part.[pid]
file delete -force $tmpDir $partFile
file mkdir $tmpDir

# ---- 2. Tcl's script library and modules ----
file copy [file join $opt(--prefix) lib tcl$tclVer] [file join $tmpDir tcl_library]
# The Tcl Modules (http, tcltest, ...) live under lib/tcl9/<ver>; tcl::tm
# derives its search path from [file dirname [info library]], so they land at
# <root>/tcl9/<ver>.
set tmMajor [lindex [split $tclVer .] 0]
set tmSrc [file join $opt(--prefix) lib tcl$tmMajor $tclVer]
if {[file isdirectory $tmSrc]} {
    file mkdir [file join $tmpDir tcl$tmMajor]
    file copy $tmSrc [file join $tmpDir tcl$tmMajor $tclVer]
}
# Only the image is searched for packages: the machine's Tcl, if any, is not,
# so a host never picks up a stray tcllib or a second sqlite3.
set fd [open [file join $tmpDir tcl_library init.tcl] a]
puts $fd {
	# Added by tclimage.tcl: restrict auto_path to the zipfs image
	set auto_path [lsearch -all -inline $auto_path //zipfs:*]
	lappend auto_path [file join [file dirname [info library]] lib]
}
close $fd

# ---- 3. tcllib and the sources ----
file mkdir [file join $tmpDir lib]
foreach dir $opt(--libs) {
    if {![file isdirectory $dir]} { puts stderr "tclimage.tcl: no such library directory: $dir"; exit 1 }
    file copy -force $dir [file join $tmpDir lib [file tail $dir]]
}
foreach src $opt(--sources) {
    set path [file join $opt(--root) $src]
    if {![file exists $path]} { puts stderr "tclimage.tcl: no such source: $path"; exit 1 }
    if {![file isdirectory $path]} {
        copyTree $path [file join $tmpDir lib [file tail $path]] $opt(--excludes)
        continue
    }
    foreach entry [glob -nocomplain -directory $path -- * .*] {
        set tail [file tail $entry]
        if {$tail eq "." || $tail eq ".."} continue
        copyTree $entry [file join $tmpDir lib $tail] $opt(--excludes)
    }
}

# ---- 4. reproducible mtimes ----
# A zip entry stores an MS-DOS date and cannot represent anything before
# 1980, so the epoch is clamped there.
if {[info exists ::env(SOURCE_DATE_EPOCH)]} {
    set sde [string trim $::env(SOURCE_DATE_EPOCH)]
    if {![string is entier -strict $sde]} {
        puts stderr "tclimage.tcl: SOURCE_DATE_EPOCH must be an integer, got: $sde"; exit 1
    }
    normalizeMtimes $tmpDir [expr {$sde < 315532800 ? 315532800 : $sde}]
}

# ---- 5. the zip ----
zipfs mkzip $partFile $tmpDir $tmpDir ""
file rename -force $partFile $outFile
file delete -force $tmpDir
puts "tclimage.tcl: $outFile ([file size $outFile] bytes)"
