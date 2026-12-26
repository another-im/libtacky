if 0 {
    XEP-0363 HTTP File Upload, for a host that puts files up apart from
    their messages: a browser, which holds the bytes and no path, or a
    composer that begins as the file is picked. tacky_message_hostupload,
    the message module's part `hostupload`. No row is made here; the link
    comes back to send_file -url (httpupload.tcl), where the chat is asked
    again before anything of it is told.

    Whether a file goes up encrypted is the chat's to say and only this
    module knows it, so it is answered together with the slot, never apart:
    a chat switched between two questions would put the file on a server in
    the clear. A room that has not said what it is is waited for; where
    nothing goes in the clear no slot is given for a file that would.

    The face, all for the host:
      upload_slot -chat CHAT -name N -size S ..   {url .. encrypt}
      upload_file -chat CHAT -path P -id ID ..    {url hash encrypt}
      upload_encrypt -chat CHAT                   how one would go up now

    Asked of the module, all of it to decide: sealing mustEncrypt, sealing upload,
    sealing uploadHide, sealing uploadPeer (how a file goes), lobby defersHost, lobby defer,
    lobby again, lobby away (what waits for a room), PrivateChat,
    writers refuse, writers routed, writers carried, writers carrier (whose chat it is).
}

tacky::type tacky_message_hostupload {
    option -client -readonly yes
    option -message -readonly yes

    variable client
    variable message

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
    }

    # A slot, and whether to encrypt into it.
    #
    # For a host that uploads its own bytes (see `file slot`). The two answers
    # come together because asking for them apart is how a client gets it
    # wrong: a chat switched to OMEMO between the two questions would put the
    # file on the server in the clear. Only this module knows the chat's mode,
    # so only this module may say.
    #
    # `-size` is the plaintext size. What goes up when encrypting is 16 bytes
    # longer -- XEP-0454 is AES-256-GCM and the tag rides with the ciphertext
    # -- and the slot is asked for that, since the server enforces the size it
    # was told against the body it receives.
    #
    # `-own 1` (since 1.2.14) asks the account's own service whatever the
    # gateway serves: a host's retry after its PUT to the gateway failed.
    method upload_slot {args} {
        array set opts {-chat "" -name "" -size 0 -mime "" -own 0 \
            -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client message upload_slot \
                $opts(-command) $opts(-onerror)]
        set chatJid $opts(-chat)
        # No slot for a chat a module carries its own way (message.tcl
        # "Carriers": a Delta Chat mail chat): its file goes inside the
        # chat's own encryption, made by `send_file -path`, and a host that
        # put the bytes up itself would have sent nothing to anybody. The
        # carrier's own code word says so (its RefuseWrite), or, with the
        # module off, that it is off.
        if {[catch {$message writers carrier $chatJid} carrier o] || $carrier ne ""} {
            set code [dict getdef $o -errorcode {}]
            if {$code eq "" && [catch {$client $carrier RefuseWrite "an upload slot"} - o2]} {
                set code [dict getdef $o2 -errorcode {}]
            }
            ::tacky::xmpp::refusal::coded $code $client file SlotFailed $opts(-onerror) \
                "no upload slot is given for this chat: its files go inside the chat's own encryption, send the file by its path (message send_file -path)"
            return
        }
        if {[$self Waits $chatJid upload_slot $args $opts(-onerror)]} return
        set encMode [$message httpupload modeNow $chatJid]
        # No slot for a file in the clear where nothing goes in the clear
        # (a build without OMEMO in an encrypted room).
        if {$encMode ne "omemo" && [$message sealing mustEncrypt $chatJid]} {
            $client file SlotFailed $opts(-onerror) "the room is encrypted: no file goes up for it without encryption"
            return
        }
        # Refused here, before the tag below makes an empty file 16 bytes
        # that `file slot` would ask a slot for.
        if {$opts(-size) == 0} {
            $client file SlotFailed $opts(-onerror) "file is empty"
            return
        }
        set mime $opts(-mime)
        if {$mime eq ""} { set mime [attachment_mime $opts(-name)] }
        # A chat at a gateway whose JID takes uploads itself: its slot, the
        # file in the clear (sealing uploadPeer); the account's own
        # service when the gateway has none or gives none.
        set peer [$message sealing uploadPeer $chatJid $encMode]
        # A host's own fallback after its PUT to the gateway failed: the
        # account's service, never the gateway.
        if {[string is true -strict $opts(-own)]} { set peer "" }
        if {[$client file AtGateway $peer]} {
            $client file GatewayService $peer [mymethod GatewayService \
                $chatJid $encMode $opts(-name) $opts(-size) $mime $opts(-command) $opts(-onerror)]
            return
        }
        $self OwnSlot $chatJid $encMode $opts(-name) $opts(-size) $mime \
            $opts(-command) $opts(-onerror)
    }

    method GatewayService {chatJid encMode name size mime cmd ecb service max} {
        if {$service eq ""} {
            $self OwnSlot $chatJid $encMode $name $size $mime $cmd $ecb
            return
        }
        $client file SlotAt $service $max $name $size $mime \
            [mymethod SlotGiven 0 $cmd] \
            [mymethod GatewayRefused $service $chatJid $encMode $name $size $mime $cmd $ecb] \
            gateway
    }

    # The gateway gave no slot: the account's own service, as if it had
    # none. Over its limit, or its own <file-too-large/>, is said as it is:
    # sent through our service, the file would bounce when the gateway
    # fetched it.
    method GatewayRefused {service chatJid encMode name size mime cmd ecb why} {
        if {[string match "file exceeds gateway limit*" $why]} {
            {*}$ecb $why
            return
        }
        set tooLarge [$client file GatewayTooLarge $why $size]
        if {$tooLarge ne ""} {
            {*}$ecb $tooLarge
            return
        }
        jlog inform "upload slot: $service at its gateway gave none ($why); the account's own service instead"
        $self OwnSlot $chatJid $encMode $name $size $mime $cmd $ecb
    }

    # A slot of the account's own service for upload_slot.
    method OwnSlot {chatJid encMode name size mime cmd ecb} {
        # Under OMEMO alone, as its message is: the host encrypts into
        # the slot (XEP-0454).
        set encrypt [$message sealing upload $encMode $chatJid]
        # A plain file's slot names its name and type, as `file upload`
        # asks for one. An encrypted file for a sealed message (OMEMO:
        # sealing uploadHide) names neither (as `file upload -hide`
        # asks for its own: upload_hidden_slot): a random name with no
        # extension and application/octet-stream, the Content-Type the
        # host's PUT states (the slot's `content_type`). The real name and
        # type go only inside the envelope, from send_file's -name and -mime.
        if {$encrypt} { incr size 16 }
        if {$encrypt} {
            set hide [$message sealing uploadHide $encMode $chatJid]
            if {$hide ne "0"} { lassign [upload_hidden_slot $hide $name $mime] name mime }
        }
        $client file slot -name $name -size $size -mime $mime \
            -onerror $ecb \
            -command [mymethod SlotGiven $encrypt $cmd]
    }

    method SlotGiven {encrypt cmd slot} {
        if {$cmd eq ""} return
        {*}$cmd [dict replace $slot encrypt $encrypt]
    }

    # upload_file -chat CHAT -path PATH ?-name NAME? -id ID (since
    # 1.3.0-beta5): a file put up ahead of its send, as a composer does
    # the moment a file is picked, with no row written and nothing sent.
    # The upload is the one send_file -path would make for the chat now
    # (start's): encrypted as sealing upload says, to the chat's
    # gateway's service where sealing uploadPeer names one, the account's upload
    # service otherwise; under the host's ID (a negative number, so
    # neither a row's stamp nor one NewTransfer counts out), so `file
    # <Update>` reports it by that and `file cancel -id` stops it. Answers {url
    # hash encrypt}: the url (aesgcm:// when encrypted) for a send_file
    # -url or a send_album file later, the plaintext's SHA-256 for its
    # -hash, and whether it went up encrypted -- which the host checks
    # against upload_encrypt when it sends, since the chat's encryption
    # may have been turned on or off meanwhile. Refused at once
    # ({MESSAGE UPLOAD_FILE ROUTE}) for a chat whose files go another
    # way: a direct transfer to the contact's device (directs targetFor), an
    # MTProto secret chat or a Matrix chat; and an OTR secret
    # chat as send_file refuses it. Nothing on the server is deleted when
    # the host drops the file instead (XEP-0363 has no delete): the url
    # is simply never sent. With -encrypt 1 (since 1.4.1) the host requires encryption: a chat whose file would go
    # up in the clear now is refused at once ({TACKY MESSAGE UPLOAD_CLEAR})
    # and nothing is asked of any server. The mode is read and the upload
    # committed with no event loop in between, so a room opened a moment
    # before is refused and one opened after keeps the upload encrypted
    # (its send re-reads the mode, as every send does).
    method upload_file {args} {
        array set opts {-chat "" -path "" -name "" -id "" -encrypt 0 -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client message upload_file \
                $opts(-command) $opts(-onerror)]
        set chatJid $opts(-chat)
        set path $opts(-path)
        if {![string is entier -strict $opts(-id)]} { error "upload_file: -id is required, a number" }
        foreach {routed why} [list \
                [expr {[$message writers private $chatJid] eq "mtproto"}] "an MTProto secret chat" \
                [$message writers routed $chatJid] "a Matrix chat" \
                [$message writers carried $chatJid] "a message of another format" \
                [expr {[$message directs targetFor $chatJid $path] ne ""}] "a direct transfer"] {
            if {$routed} {
                return -code error -errorcode {MESSAGE UPLOAD_FILE ROUTE} \
                    "upload_file: the file goes as $why, at send_file"
            }
        }
        $message writers refuse $chatJid "a file"
        # What this method would raise once the room has said goes to -onerror.
        if {[$self Waits $chatJid upload_file $args $opts(-onerror) $opts(-id)]} return
        set encMode [$message httpupload modeNow $chatJid]
        set encrypt [$message sealing upload $encMode $chatJid]
        # Nor for a room that takes nothing in the clear, asked or not.
        if {!$encrypt && [$message sealing mustEncrypt $chatJid]} { set opts(-encrypt) 1 }
        if {[string is true -strict $opts(-encrypt)] && !$encrypt} {
            return -code error -errorcode {TACKY MESSAGE UPLOAD_CLEAR} \
                "upload_file: UPLOAD_CLEAR, the chat's file would go up in the clear; nothing was uploaded"
        }
        if {![file isfile $path] || ![file readable $path]} {
            $client file SlotFailed $opts(-onerror) "file not readable"
            return
        }
        if {[file size $path] == 0} {
            $client file SlotFailed $opts(-onerror) "file is empty"
            return
        }
        # Read now: the host may drop its copy once the url is in hand.
        set hash ""
        catch {set hash [sha256_file_b64 $path]}
        $message httpupload put $opts(-id) $chatJid $encMode $path $opts(-name) \
            [mymethod FilePut $opts(-command) $opts(-onerror) $hash $encrypt] $opts(-onerror)
    }

    method FilePut {cmd ecb hash encrypt url} {
        if {$url eq ""} {
            $client file SlotFailed $ecb "the upload failed"
            return
        }
        if {$cmd eq ""} return
        {*}$cmd [dict create url $url hash $hash encrypt $encrypt]
    }

    # upload_encrypt -chat CHAT (since 1.3.0-beta5): whether a file for
    # the chat goes up encrypted now (sealing upload), so a host holding a
    # file upload_file put up earlier knows whether its url still fits:
    # one put up in the clear for a chat now encrypted, or the other way,
    # is uploaded again rather than sent.
    method upload_encrypt {args} {
        array set opts {-chat ""}
        array set opts $args
        return [$message sealing upload [$message httpupload modeNow $opts(-chat)] $opts(-chat)]
    }

    # 1 when a host's upload (METHOD with ARGV) waits for its room to say what
    # it is: asked again once the room has; -onerror has the words when it cannot be heard.
    method Waits {chatJid method argv ecb {id ""}} {
        set again [list $message lobby again $method $argv $ecb]
        set fail [list $client file SlotFailed $ecb]
        if {![$message lobby defersHost $chatJid]} {
            return [$message lobby away $chatJid $again $fail $id]
        }
        $message lobby defer $chatJid $again $fail $id
        return 1
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_hostupload { namespace path [list ::tacky_message {*}[namespace path]] }
