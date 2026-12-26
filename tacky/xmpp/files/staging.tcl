# The temporary files of uploads: bytes a host handed over in memory, a file
# encrypted to be sent; and what a process that died left of them, and of
# writes among the kept files.

tacky::type tacky_file_staging {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes

    variable client
    variable facade

    typevariable STAGE_SWEEP_MAX 256

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
    }

    # The host's bytes of upload $id written to a fresh file under the
    # cache dir: its path, or an error with nothing left behind (a failed
    # mkdir, open or write deletes what it made).
    method StageData {id data} {
        set path [file join [$facade Root -cache-dir] attachments upload \
            "[tacky::clock microseconds]-[string map {: _ / _} $id].data"]
        if {[catch {
            file mkdir [file dirname $path]
            set fd [open $path wb]
            try { puts -nonewline $fd $data } finally { close $fd }
        } err]} {
            catch {file delete -- $path}
            error $err
        }
        return $path
    }

    # What a dead process left, deleted when older than STAGE_STALE_S, at
    # most STAGE_SWEEP_MAX of a kind looked at, never an error (no directory
    # yet is nothing to sweep): staged copies (StageData), and beside the
    # kept files the scratch files of a write (PartFor) and the opened copy
    # of a download that was not put in place yet (OnDownloaded; up to 1.4.6
    # it was HASH.EXT.plain). They hold a file in the clear. So do the copies
    # of what was forwarded to an encrypted Matrix chat, which versions up to
    # 1.5-rc3 left for good: all go, their rows name the file's url.
    method SweepStaged {} {
        catch {file delete -force -- [file join [$facade Root -cache-dir] attachments matrix-out]}
        set before [expr {[tacky::clock seconds] - $::tacky_file::STAGE_STALE_S}]
        foreach {root sub names} {
            -cache-dir upload *.data
            -data-dir  ""     {*.*.plain *.plain.part *.[0-9]*-[0-9]*.part}
        } {
            catch {
                set dir [file join [$facade Root $root] attachments {*}$sub]
                foreach f [lrange [glob -nocomplain -types f -directory $dir {*}$names] 0 $STAGE_SWEEP_MAX-1] {
                    if {![catch {file mtime $f} m] && $m < $before} {
                        catch {file delete -- $f}
                    }
                }
            }
        }
    }

    # Encrypt $path to a temp ciphertext file under the cache dir. Returns
    # {ciphertextPath key iv}; Terminal cleans up the temp.
    # A piece at a time (media_encrypt_file), never the file whole; a fresh
    # key and iv for each file.
    method EncryptToTemp {path} {
        set key [::tacky::omemo::random 32]
        set iv [::tacky::omemo::random 12]
        set tmp [file join [$facade Root -cache-dir] attachments upload \
            "[tacky::clock microseconds].enc"]
        ::tacky::omemo::media_encrypt_file $key $iv $path $tmp
        return [list $tmp $key $iv]
    }
}
namespace eval ::tacky_file_staging { namespace path [list ::tacky_file {*}[namespace path]] }
