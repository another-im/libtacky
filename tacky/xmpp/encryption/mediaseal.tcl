# mediaseal.tcl - random bytes, digests and the sealing of files.
#
# No encryption of messages is in here: it is what they and the files, calls
# and links share, under the names it has always had.

package require tacky::crypto

# The crypto the rest of tacky/ calls beside OMEMO: random bytes, SHA-256
# (XEP-0300) and XEP-0454's AES-GCM, the tag after the ciphertext; a key of 32
# bytes is AES-256, of 16 (JET's aes-128-gcm-nopadding) AES-128, an IV 12
# bytes or the 16 older senders used. A key and IV used twice give GCM's
# authentication away, so media_encrypt_with's caller draws a fresh pair per
# file.
namespace eval ::tacky::omemo {
    proc random {n} { tacky::crypto::random $n }
    proc sha256 {bytes} { tacky::crypto::digest sha-256 $bytes }
    proc media_encrypt {plaintext} {
        set key [tacky::crypto::random 32]
        set iv [tacky::crypto::random 12]
        dict create key $key iv $iv ct [tacky::crypto::aead_seal $key $iv "" $plaintext]
    }
    proc media_encrypt_with {key iv plaintext} { tacky::crypto::aead_seal $key $iv "" $plaintext }
    proc media_decrypt {key iv ciphertext} { tacky::crypto::aead_open $key $iv "" $ciphertext }
    # The same over files, a piece at a time where the extension can
    # (aead_seal_file, aead_open_file), so an attachment of hundreds of
    # megabytes is never held whole; a build without them reads the file
    # whole. Written to
    # a scratch .part (PartFor) and renamed, so a reader never sees half a file and an
    # open whose tag fails leaves nothing. media_decrypt_file with no $out
    # checks the tag only.
    proc media_encrypt_file {key iv in out} {
        if {[llength [info commands ::tacky::crypto::aead_seal_file]]} {
            StreamTo $out [list tacky::crypto::aead_seal_file $key $iv $in]
            return
        }
        StreamTo $out [list WholeTo [list media_encrypt_with $key $iv]] $in
    }
    proc media_decrypt_file {key iv in {out ""}} {
        if {[llength [info commands ::tacky::crypto::aead_open_file]]} {
            if {$out eq ""} { tacky::crypto::aead_open_file $key $iv $in; return }
            StreamTo $out [list tacky::crypto::aead_open_file $key $iv $in]
            return
        }
        if {$out eq ""} {
            set fh [open $in rb]
            try { media_decrypt $key $iv [read $fh] } finally { close $fh }
            return
        }
        StreamTo $out [list WholeTo [list media_decrypt $key $iv]] $in
    }
    # media_decrypt_file with the plaintext's digest under each of $algos
    # (io.tcl hash_algos), {ALGO digestBytes ...}, taken in the same pass;
    # $out "" writes the plaintext nowhere.
    proc media_digest_file {key iv in out algos} {
        if {$out eq ""} { return [tacky::crypto::aead_open_file $key $iv $in "" $algos] }
        file mkdir [file dirname $out]
        set part [PartFor $out]
        if {[catch {tacky::crypto::aead_open_file $key $iv $in $part $algos} digests opts]} {
            catch {file delete -force -- $part}
            return -options $opts $digests
        }
        file rename -force -- $part $out
        return $digests
    }
    # A scratch file beside $out for its bytes until they are whole:
    # created here, empty and new (O_EXCL), readable by this user alone
    # (0600: an opened file's plaintext sits in it before its tag is
    # checked), under a name of its own, "$out.PID-N.part", so a user's own
    # "<name>.part" in a Save-as folder is never written over.
    variable PartSeq 0
    proc PartFor {out} {
        variable PartSeq
        for {set i 0} {1} {incr i} {
            set part $out.[pid]-[incr PartSeq].part
            if {![catch {open $part {WRONLY CREAT EXCL} 0600} fh opts]} {
                close $fh
                return $part
            }
            if {$i >= 99 || [lindex [dict getdef $opts -errorcode {}] 1] ne "EEXIST"} {
                return -options $opts $fh
            }
        }
    }
    # {*}$cmd PART (then any $args): written to a PartFor scratch file,
    # renamed onto $out.
    proc StreamTo {out cmd args} {
        file mkdir [file dirname $out]
        set part [PartFor $out]
        if {[catch {{*}$cmd {*}$args $part} err opts]} {
            catch {file delete -force -- $part}
            return -options $opts $err
        }
        file rename -force -- $part $out
    }
    # The whole-file fallback: {*}$fn over IN's bytes, into PART.
    proc WholeTo {fn in part} {
        set fh [open $in rb]
        try { set bytes [{*}$fn [read $fh]] } finally { close $fh }
        set fh [open $part wb]
        try { puts -nonewline $fh $bytes } finally { close $fh }
    }
}
