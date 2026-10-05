#!/usr/bin/env tclsh9.0
#
# tclimage.tcl - stage the zipfs image tcl.mk embeds and write it.
#
#   tclimage.tcl --prefix DIR --tclver 9.0 --root DIR --out FILE
#                [--base LAUNCHER] [--tk]
#                --static-pkgs {pkg:LoadName:version ...}
#                --libs {dir ...} --sources {dir ...} --entry PATH
#                --excludes {name ...}
#
#   --prefix        the installed interpreter: lib/tcl<ver>, lib/tk<ver> and
#                   lib/tcl9/<ver> are copied as tcl_library, tk_library and
#                   the Tcl Modules directory
#   --root          what --sources are relative to
#   --out           the file written: a bare zip when --base is absent (the
#                   archive parks it in .rodata and mounts it with
#                   TclZipfs_MountBuffer, which wants zip bytes and not an
#                   image), otherwise --base with the image appended
#   --tk            copy Tk's script library too (a wish launcher)
#   --static-pkgs   the packages linked in without a lib dir of their own:
#                   an index of `load {} <LoadName>` entries is written for them
#   --libs          library directories copied under lib/ (the tcllib
#                   modules); any .so/.a inside is dropped and a pkgIndex.tcl
#                   that loads one is rewritten to `load {}`
#   --sources       directories (or single files) copied at their own relative paths (lib,
#                   examples/tacky-tk, ...), so a script's `..` works as in a checkout
#   --entry         the script run at startup, relative to the image root;
#                   when it is not main.tcl a main.tcl that sources it is
#                   written, since the launcher runs //zipfs:/app/main.tcl
#   --excludes      names skipped anywhere under --sources (tests, dist, ...)
#
# SOURCE_DATE_EPOCH in the environment stamps every entry with that time.

proc readFile {path} {
    set fd [open $path r]
    try { return [read $fd] } finally { close $fd }
}
proc writeFile {path content} {
    set fd [open $path w]
    try { puts -nonewline $fd $content } finally { close $fd }
}

# Copy a tree, leaving out the excluded names at any depth. A source that is
# one file (SOURCES names embed/tacky-embed.tcl so) lands at its own relative
# path too, its directory made on the way.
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

# `load [file join $dir foo.so] Foo` -> `load {} Foo`, so the package resolves
# through the Tcl_StaticLibrary registration instead of a dlopen.
proc patchPkgIndexLoadPaths {pkgIndex} {
    set content [readFile $pkgIndex]
    set hits [regsub -all {\[file join \$dir [^\]]+\.(?:so|dll|dylib)\]} $content {{}} content]
    if {$hits > 0} { writeFile $pkgIndex $content }
}

# ---- arguments ----
array set opt {--base "" --tk 0 --static-pkgs "" --libs "" --sources "" --entry "" --excludes ""}
for {set i 0} {$i < [llength $argv]} {incr i} {
    set a [lindex $argv $i]
    if {$a eq "--tk"} { set opt(--tk) 1; continue }
    if {![string match --* $a] || $i + 1 >= [llength $argv]} {
        puts stderr "tclimage.tcl: bad argument: $a"; exit 2
    }
    set opt($a) [lindex $argv [incr i]]
}
foreach need {--prefix --tclver --root --out} {
    if {![info exists opt($need)]} { puts stderr "tclimage.tcl: $need is required"; exit 2 }
}
set prefix   $opt(--prefix)
set tclVer   $opt(--tclver)
set root     $opt(--root)
set outFile  $opt(--out)
set excludes $opt(--excludes)

# ---- 1. a fresh staging tree ----
# Staged under this process's own name, and written to a file of its own
# that is moved into place at the end: two makes building the same image at
# once (the test phase's recursive makes do) otherwise delete each other's
# stage mid-copy ("error copying .../sha1: no such file or directory") or
# leave a half-written zip behind (an image with no tcl_library, "Tcl_Init
# failed" in the embed host); now the last one to finish wins whole.
set tmpDir [file join [file dirname $outFile] [file tail $outFile].stage.[pid]]
set partFile $outFile.part.[pid]
file delete -force $tmpDir $partFile
file mkdir $tmpDir

# ---- 2. Tcl's (and Tk's) script library ----
file copy [file join $prefix lib tcl$tclVer] [file join $tmpDir tcl_library]
if {$opt(--tk)} {
    file copy [file join $prefix lib tk$tclVer] [file join $tmpDir tk_library]
}
# The Tcl Modules (http, tcltest, ...) live under lib/tcl9/<ver>; tcl::tm
# derives its search path from [file dirname [info library]], so they land at
# <root>/tcl9/<ver>.
set tmMajor [lindex [split $tclVer .] 0]
set tmSrc [file join $prefix lib tcl$tmMajor $tclVer]
if {[file isdirectory $tmSrc]} {
    set tmDst [file join $tmpDir tcl$tmMajor $tclVer]
    file mkdir [file dirname $tmDst]
    file copy $tmSrc $tmDst
}
# Only the image is searched for packages: the machine's Tcl, if any, is not.
set initFile [file join $tmpDir tcl_library init.tcl]
set fd [open $initFile a]
puts $fd {
	# Added by tclimage.tcl: restrict auto_path to the zipfs image
	set auto_path [lsearch -all -inline $auto_path //zipfs:*]
	lappend auto_path //zipfs:/app/lib
}
close $fd

# ---- 3. library directories ----
file mkdir [file join $tmpDir lib]
foreach dir $opt(--libs) {
    if {![file isdirectory $dir]} { puts stderr "tclimage.tcl: no such library directory: $dir"; exit 1 }
    set destDir [file join $tmpDir lib [file tail $dir]]
    file copy -force $dir $destDir
    foreach binFile [glob -nocomplain -directory $destDir *.so *.dll *.dylib *.a] {
        file delete $binFile
    }
    set pkgIndex [file join $destDir pkgIndex.tcl]
    if {[file exists $pkgIndex]} { patchPkgIndexLoadPaths $pkgIndex }
}

# ---- 4. the static packages' index ----
set entries [list]
foreach spec $opt(--static-pkgs) {
    lassign [split $spec :] pkg loadName version
    lappend entries [list package ifneeded $pkg $version [list load {} $loadName]]
}
if {[llength $entries] > 0} {
    set staticDir [file join $tmpDir lib static_pkgs]
    file mkdir $staticDir
    writeFile [file join $staticDir pkgIndex.tcl] [join $entries \n]\n
}

# ---- 5. the sources ----
foreach src $opt(--sources) {
    set path [file join $root $src]
    if {![file exists $path]} { puts stderr "tclimage.tcl: no such source: $path"; exit 1 }
    copyTree $path [file join $tmpDir $src] $excludes
}
set entry $opt(--entry)
if {$entry ne "" && $entry ne "main.tcl"} {
    if {![file exists [file join $tmpDir $entry]]} {
        puts stderr "tclimage.tcl: entry script not in the image: $entry"; exit 1
    }
    writeFile [file join $tmpDir main.tcl] "source \[file join //zipfs:/app $entry\]\n"
}

# ---- 6. reproducible mtimes ----
# A zip entry stores an MS-DOS date and cannot represent anything before
# 1980, so the epoch is clamped there.
if {[info exists ::env(SOURCE_DATE_EPOCH)]} {
    set sde [string trim $::env(SOURCE_DATE_EPOCH)]
    if {![string is entier -strict $sde]} {
        puts stderr "tclimage.tcl: SOURCE_DATE_EPOCH must be an integer, got: $sde"; exit 1
    }
    normalizeMtimes $tmpDir [expr {$sde < 315532800 ? 315532800 : $sde}]
}

# ---- 7. the zip, or the image on the launcher ----
if {$opt(--base) eq ""} {
    zipfs mkzip $partFile $tmpDir $tmpDir ""
} else {
    zipfs mkimg $partFile $tmpDir $tmpDir "" $opt(--base)
    file attributes $partFile -permissions 0o755
}
file rename -force $partFile $outFile
file delete -force $tmpDir
puts "tclimage.tcl: $outFile ([file size $outFile] bytes)"
