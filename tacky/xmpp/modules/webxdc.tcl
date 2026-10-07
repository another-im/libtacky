if 0 {
    tacky_webxdc - XEP-0491 WebXDC. RESERVED: not implemented.

    The API is reserved at 0.9.9-alpha6 (reserved.tcl); every method answers
    "not implemented: webxdc <method> (XEP-0491; reserved in the API at
    0.9.9-alpha6)" and does nothing else. No disco feature is advertised.

    The storage is already there (tacky/storage/storage.tcl, schema v10):
    webxdc_update keeps an app instance's state updates, numbered per
    instance in arrival order (`serial`), with sender, payload, info,
    document and summary; webxdc_instance keeps what a launcher shows
    (document, summary, max_serial). `instance` there is the app_id here.
    `message clear_history` (messagestore clearChat) already deletes both
    with the chat's rows.

    What it will do: send a .xdc app as a file share whose message is the
    instance (its id the app_id), carry state updates as XEP-0491 messages
    that name it, store them in webxdc_update and hand them to the host's
    sandbox in serial order.

    Tacky API:
        tacky webxdc send_app    -acc $acc -jid $chat -path $xdcFile
            -> the app message's id (the app_id)
        tacky webxdc send_update -acc $acc -jid $chat -app_id $id -payload $json
        tacky webxdc updates     -acc $acc -jid $chat -app_id $id ?-since $serial?
            -> the updates after serial `since` (all of them without it)

    Events (reserved; nothing emits them yet):
        webxdc <Update>  -jid $chat -app_id $id -serial $n
}

snit::type tacky_webxdc {
    option -client -readonly yes

    constructor args {
        $self configurelist $args
    }

    tackymethod send_app {args} {
        tacky_not_implemented "webxdc send_app" XEP-0491
    }

    tackymethod send_update {args} {
        tacky_not_implemented "webxdc send_update" XEP-0491
    }

    tackymethod updates {args} {
        tacky_not_implemented "webxdc updates" XEP-0491
    }
}
