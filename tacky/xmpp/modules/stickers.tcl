if 0 {
    tacky_stickers - XEP-0449 Stickers, with XEP-0514 Emoji Markup for custom
    emoji. Reserved in the wire API at 0.9.9-alpha6 (reserved.tcl); nothing is implemented.

    What it will do: a sticker pack is a XEP-0449 pubsub item (urn:xmpp:stickers:0)
    whose stickers are XEP-0447 Stateless File Sharing sources, each named
    by its XEP-0300 hash, and fetched with XEP-0448 when encrypted. Packs
    the user imports are kept in the account's store and published to the
    account's own PEP node so the user's other devices see them; a sticker
    is sent as a message whose file-sharing element names the pack and the
    sticker, so a receiver that has the pack shows it without a download.
    XEP-0514 custom emoji ride on the same packs (a reserved note in the
    schema, `custom_emoji`): an emoji shortcode in a body is marked up with
    the sticker's hash.

    Tacky API (every method answers the error
    "not implemented: stickers <method> (XEP-0449; reserved in the API at 0.9.9-alpha6)"
    through -onerror, or <MethodError> without one):
        tacky stickers packs -acc $acc             -> list of StickerPack
        tacky stickers import_pack -acc $acc -uri $uri
        tacky stickers remove_pack -acc $acc -id $packId
        tacky stickers send -acc $acc -jid $chat -pack_id $packId -sticker_id $id

    Events (reserved; never emitted yet):
        tacky listen stickers <PacksChanged>   ;# -acc $acc

    A stub sends nothing and advertises no disco feature.
}

snit::type tacky_stickers {
    option -client -readonly yes

    constructor args {
        $self configurelist $args
    }

    tackymethod packs {args} {
        tacky_not_implemented "stickers packs" XEP-0449
    }

    tackymethod import_pack {args} {
        tacky_not_implemented "stickers import_pack" XEP-0449
    }

    tackymethod remove_pack {args} {
        tacky_not_implemented "stickers remove_pack" XEP-0449
    }

    tackymethod send {args} {
        tacky_not_implemented "stickers send" XEP-0449
    }
}
