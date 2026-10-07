# ::xmpp::client::keypair -- an account's X25519 keypair for one purpose, made once
# and kept in the account's module store.
#
#   ::xmpp::client::keypair::ensure CLIENT MODULE PRIVKEY PUBKEY -> {priv pub}
#
# The pair is read from the module_state rows MODULE/PRIVKEY and MODULE/PUBKEY
# (raw 32-byte values) and, when either is missing, generated with tackycrypto
# and committed there in one transaction. One pair per purpose: push.tcl keeps
# the push envelope key under push/encryption_*, chatsync.tcl the drafts key
# under chatsync/drafts_*, and neither ever reads the other's.
package require tacky::crypto

namespace eval ::xmpp::client::keypair {}

proc ::xmpp::client::keypair::ensure {client module privKey pubKey} {
    set store [$client store]
    set acc [$client account_id]
    set priv [$store module_get $acc $module $privKey]
    set pub [$store module_get $acc $module $pubKey]
    if {$priv ne "" && $pub ne ""} { return [list $priv $pub] }
    lassign [tacky::crypto::generate_keypair] priv pub
    $store commit [list \
        [::tacky::core::storage::op_module_put $acc $module $privKey $priv] \
        [::tacky::core::storage::op_module_put $acc $module $pubKey $pub]]
    return [list $priv $pub]
}
