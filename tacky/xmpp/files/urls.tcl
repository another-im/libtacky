# What a file's url is: its form (https, and aesgcm:// of XEP-0454, aescbc://
# of XEP-0448, mxc:// and megolm+https:// of Matrix, p2p: of a direct
# transfer), what is in it, its host, and the name on disk and in the store
# that goes by it. Plain procs, no state; the store uses them with no client.

# What kind of file a url names, by its scheme, "" for one no file is taken
# from (a bare path, a UNC share, file:, data:):
#   https    http:// too: fetched as it is
#   aesgcm   XEP-0454's, and XEP-0448's AES-GCM (esfs_url)
#   aescbc   XEP-0448's AES-CBC, a form of ours alone
#   mxc      Matrix's, and megolm+https:// (megolm/0 with no gateway)
#   mtproto  a Telegram document
#   p2p      a direct transfer's: on this disk or nowhere
proc file_url_kind {url} {
    switch -glob -nocase -- $url {
        https://* - http://* { return https }
        aesgcm://* { return aesgcm }
        aescbc://* { return aescbc }
        mxc://* - megolm+https://* { return mxc }
        mtproto:* { return mtproto }
        p2p:* { return p2p }
    }
    return ""
}

# Names the on-disk file for a download url (AttachPath), and the
# attachment_key row for an OMEMO one - both tacky_file and the storage
# migration engine need to land on the same hash for the same url.
proc attachment_url_hash {url} {
    return [::tacky::xmpp::sha1hex [encoding convertto utf-8 $url]]
}

# A URL as a log line may show it: its scheme and host (and port), with
# `/…` for whatever followed. An upload's GET URL, a gateway's media link
# (a signed token valid for a year), a storage URL: their path is the
# capability, and testers attach their logs to public issues. Anything
# that is no URL is `<url>`.
proc log_url {url} {
    if {![regexp {^([A-Za-z][A-Za-z0-9+.-]*)://([^/?#]*)(.*)$} $url -> scheme auth rest]} {
        return <url>
    }
    # user:password@ is no host
    set host [lindex [split $auth @] end]
    return "[string tolower $scheme]://$host[expr {$rest ne "" ? "/…" : ""}]"
}

# XEP-0454 aesgcm:// URL helpers. The fragment is hex(iv) || hex(key): the
# key is always the last 32 bytes (64 hex chars); the iv is whatever precedes
# it (12 bytes is what we and modern clients emit, but 16 is accepted on the
# way in).
proc is_aesgcm_url {url} {
    expr {[file_url_kind $url] eq "aesgcm"}
}

# A XEP-0448 aes-256-cbc-pkcs7 source (Kaidan's, QXmpp's) as a url of our
# own: `aescbc://` and the https source's host and path, the
# fragment hex(iv) || hex(key), a 16-byte iv and a 32-byte key, 96 digits in
# all. It is fetched as https://, opened whole (CBC with PKCS #7 padding)
# and kept only when a hash its share advertised matches the plaintext, CBC
# having no integrity of its own; at rest it is kept as a Matrix or MTProto
# file is (KeepOpened). The scheme is ours alone: no client sends it, and
# it goes on no wire but inside an OMEMO envelope, where it becomes the
# share's <encrypted/> source again (message.tcl shares esfs).
proc is_aescbc_url {url} {
    expr {[file_url_kind $url] eq "aescbc"}
}

proc aescbc_url {httpsUrl iv key} {
    regsub {^[a-zA-Z][a-zA-Z0-9+.-]*://} $httpsUrl {aescbc://} out
    return "$out#[binary encode hex $iv][binary encode hex $key]"
}

# {httpsUrl iv key} (raw bytes) of an aescbc:// url, "" for anything else
# or a fragment that is not 96 hex digits.
proc aescbc_parse {url} {
    if {![is_aescbc_url $url]} { return "" }
    set hash [string first "#" $url]
    if {$hash < 0} { return "" }
    set frag [string range $url [expr {$hash + 1}] end]
    if {[string length $frag] != 96 || ![regexp {^[0-9a-fA-F]+$} $frag]} { return "" }
    regsub -nocase {^aescbc://} [string range $url 0 [expr {$hash - 1}]] {https://} httpsUrl
    return [list $httpsUrl [binary decode hex [string range $frag 0 31]] \
        [binary decode hex [string range $frag 32 end]]]
}

# Whether a url's fragment is a file's key: an aesgcm:// (XEP-0454) or an
# aescbc:// one. Such a url never goes out where the wire is not encrypted.
proc is_media_key_url {url} {
    expr {[file_url_kind $url] in {aesgcm aescbc}}
}

# Whether only the owner of the url's scheme can say where its file is and open
# it: Matrix's and a Telegram secret chat's. (`fileSource`, client/ask.tcl.)
proc is_carried_url {url} {
    expr {[file_url_kind $url] in {mxc mtproto}}
}

# Whether the file is encrypted and its url gives no key it could lie under:
# it is opened as it lands and sealed under a key of its own (atrest.tcl
# KeepOpened).
proc is_resealed_url {url} {
    expr {[file_url_kind $url] in {mtproto aescbc} || [is_mxc_keyed_url $url]}
}

# Whether an attachment url off the wire is one we will fetch. A bare path, a
# UNC share, file:// and data: are not.
proc is_remote_attachment_url {url} {
    expr {[file_url_kind $url] in {https aesgcm aescbc mxc}}
}

# A Matrix file's url (`mxc://server/id`, with the key, iv and hash of an
# encrypted one in its fragment: tacky::xmpp::matrix media_url), fetched
# through the Matrix module, which asks the gateway where its copy is.
proc is_mxc_url {url} {
    expr {[file_url_kind $url] eq "mxc"}
}

# megolm/0's encrypted file with no gateway (megolm-0 §6): the ciphertext
# at an https url of the sender's upload service, its key, iv and hash in
# the fragment as an mxc's (tacky::xmpp::matrix media_url).
proc is_megolm_https_url {url} {
    return [string match -nocase "megolm+https://*" $url]
}

# An encrypted Matrix file's url: an mxc with the key, iv and hash in its
# fragment (160 hex digits). Such a file is kept at rest as the mode says,
# as an OMEMO or MTProto one is; a plain mxc as any plain share.
proc is_mxc_keyed_url {url} {
    return [regexp -nocase {^(mxc|megolm\+https)://[^#]+#[0-9a-f]{160}$} $url]
}

# Whether DATA is the plaintext of the encrypted Matrix file URL names:
# AES-256-CTR under the url's key and iv gives the ciphertext whose SHA-256
# the url carries (CTR is its own inverse, so this is the upload's own
# encryption done again).
proc mxc_plain {url data} {
    set b [binary decode hex [lindex [split $url #] end]]
    set iv [string range $b 0 15]
    set key [string range $b 16 47]
    set sha [string range $b 48 79]
    ::tacky::crypto::equal [::tacky::crypto::digest sha-256 \
        [::tacky::crypto::aes_ctr $key $iv $data]] $sha
}

# A url that names a cached copy by hash: a remote one, or a direct
# transfer's `p2p:` one (jinglefile.tcl), which is only ever on disk.
proc is_cached_attachment_url {url} {
    expr {[file_url_kind $url] ne ""}
}

# Build an aesgcm:// URL from the https:// GET URL plus raw iv/key bytes.
proc aesgcm_url {httpsUrl iv key} {
    regsub {^[a-zA-Z][a-zA-Z0-9+.-]*://} $httpsUrl {aesgcm://} out
    return "$out#[binary encode hex $iv][binary encode hex $key]"
}

# Parse an aesgcm:// URL into {httpsUrl iv key} (raw bytes), or "" if it isn't
# one or the fragment is malformed: the fragment is hex, the key its last 64
# digits (32 bytes), the iv the 24 (12 bytes, XEP-0454) or 32 (16 bytes,
# older senders) before them; or, 56 digits in all, a 12-byte iv and a
# 16-byte key, the form a XEP-0448 aes-128-gcm source takes here
# (esfs_url). Anything else -- another length, a digit that is not hex --
# is not an aesgcm url. The url is a peer's: the check is here so no caller
# decodes it first.
proc aesgcm_parse {url} {
    if {![is_aesgcm_url $url]} { return "" }
    set hash [string first "#" $url]
    if {$hash < 0} { return "" }
    set base [string range $url 0 [expr {$hash - 1}]]
    set frag [string range $url [expr {$hash + 1}] end]
    if {[string length $frag] ni {56 88 96} || ![regexp {^[0-9a-fA-F]+$} $frag]} {
        return ""
    }
    regsub -nocase {^aesgcm://} $base {https://} httpsUrl
    set split [expr {[string length $frag] == 56 ? 24 : [string length $frag] - 64}]
    set ivHex  [string range $frag 0 [expr {$split - 1}]]
    set keyHex [string range $frag $split end]
    return [list $httpsUrl [binary decode hex $ivHex] [binary decode hex $keyHex]]
}

# XEP-0448: the <encrypted xmlns='urn:xmpp:esfs:0'/> source of a XEP-0447
# share, as the aesgcm:// URL the rest of this module already fetches and
# decrypts. It is the same cipher -- AES-256-GCM, the tag after the
# ciphertext, a 12-byte iv (16 accepted) -- under a different envelope: the
# key and iv are base64 children here and a hex fragment there, so the one
# conversion is all that separates them. AES-128-GCM (a 16-byte key and a
# 12-byte iv) is the same with a shorter key, which the
# aesgcm:// form carries as its 56-digit fragment (aesgcm_parse).
# AES-256-CBC with PKCS #7 (aes-256-cbc-pkcs7) is the aescbc://
# url of ours (aescbc_parse): a 32-byte key and a 16-byte iv, or the 32-byte
# one Kaidan 0.16 (QXmpp 1.17) sends where XEP-0448 §4 says 128 bits, of
# which the first 16 bytes are the iv its files decrypt under. "" when the
# cipher is another, the key or iv has the wrong size, or no https source is
# named.
proc esfs_url {encNode} {
    set cipher [xsearch $encNode -get @cipher]
    set form aesgcm
    if {$cipher eq "urn:xmpp:ciphers:aes-256-gcm-nopadding:0"} {
        set keyLen 32
        set ivLens {12 16}
    } elseif {$cipher eq "urn:xmpp:ciphers:aes-128-gcm-nopadding:0"} {
        set keyLen 16
        set ivLens {12}
    } elseif {$cipher eq "urn:xmpp:ciphers:aes-256-cbc-pkcs7:0"} {
        set keyLen 32
        set ivLens {16 32}
        set form aescbc
    } else {
        return ""
    }
    if {[catch {
        set key [binary decode base64 -strict [string trim [xsearch $encNode key -get body]]]
        set iv  [binary decode base64 -strict [string trim [xsearch $encNode iv -get body]]]
    }]} {
        return ""
    }
    if {[string length $key] != $keyLen || [string length $iv] ni $ivLens} { return "" }
    if {$form eq "aescbc" && [string length $iv] == 32} {
        set iv [string range $iv 0 15]
    }
    # https only: the aesgcm:// form is fetched as https://, so an http
    # source would become a TLS fetch against a plain port that never works.
    foreach target [xsearch $encNode sources url-data -gather @target] {
        if {[string match -nocase "https://*" $target]} {
            return [${form}_url $target $iv $key]
        }
    }
    return ""
}

# Whether a XEP-0448 <encrypted/> source names a cipher esfs_url opens.
proc esfs_cipher_known {encNode} {
    return [expr {[xsearch $encNode -get @cipher] in {
        urn:xmpp:ciphers:aes-256-gcm-nopadding:0
        urn:xmpp:ciphers:aes-128-gcm-nopadding:0
        urn:xmpp:ciphers:aes-256-cbc-pkcs7:0}}]
}

# The host of an http(s)/aesgcm URL, lower-cased, without userinfo or port;
# "" for anything else.
proc attachment_url_host {url} {
    if {![regexp -nocase {^(?:https?|aesgcm|aescbc)://([^/?#]*)} $url -> auth]} { return "" }
    set host [lindex [split $auth @] end]
    if {[string match {\[*} $host]} {
        # A bracketed IPv6 literal, its port after the bracket.
        set host [string range $host 0 [string first "\]" $host]]
    } else {
        set host [lindex [split $host :] 0]
    }
    return [string tolower $host]
}

# Whether $host is $domain or a subdomain of it, on a label boundary.
proc host_within {host domain} {
    set host [string tolower [string trimright $host .]]
    set domain [string tolower [string trimright $domain .]]
    if {$host eq "" || $domain eq ""} { return 0 }
    if {$host eq $domain} { return 1 }
    set suffix .$domain
    set n [string length $suffix]
    return [expr {[string length $host] > $n
        && [string range $host end-[expr {$n - 1}] end] eq $suffix}]
}

# Whether $host (attachment_url_host's form) is an IP literal: a bracketed
# IPv6 one, or digits and dots alone (an IPv4 one, or anything a resolver
# may take for one).
proc host_is_ip_literal {host} {
    set host [string trimright $host .]
    expr {[string match {\[*} $host] || [string first : $host] >= 0
        || [regexp {^[0-9.]+$} $host]}
}

# The registrable domain $domain is under, approximated without a public
# suffix list (the TG5B review of 1.2.14, L2): its last two labels, or its
# last three when those two are a common second-level suffix, a
# two-letter country's ac, co, com, edu, gov, net, org and their kin
# (co.uk, com.au, or.jp); "" when $domain has no label beyond that suffix.
# A private suffix of a hosting service (github.io, ...) is not known
# here: it reads as a registrable domain of its own.
proc registrable_domain {domain} {
    set labels [split [string tolower [string trimright $domain .]] .]
    set n [llength $labels]
    if {$n < 2 || "" in $labels} { return "" }
    set tld [lindex $labels end]
    set sld [lindex $labels end-1]
    set keep 2
    if {[string length $tld] == 2 && $sld in {ac co com edu gob gov go
            ltd me mil ne net nic or org plc sch}} {
        set keep 3
    }
    if {$n < $keep} { return "" }
    return [join [lrange $labels end-[expr {$keep - 1}] end] .]
}

# The url a directly transferred file is filed under: the sha-256 of its
# bytes as stored, base64 from XEP-0300 made url-safe, and the name with its
# extension, which kind detection reads.
proc p2p_url {hashB64 name} {
    set hex [binary encode hex [binary decode base64 $hashB64]]
    return "p2p:$hex/[attachment_display_name $name]"
}

proc is_p2p_url {url} {
    expr {[file_url_kind $url] eq "p2p"}
}
