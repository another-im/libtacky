# Whether a file is fetched by itself: who sent it, where it lies, where a
# redirect leads, and how large it may be.

tacky::type tacky_file_autofetch {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes

    variable client
    variable facade

    typevariable AUTOFETCH_DEFAULT contacts
    typevariable AUTOFETCH_MAX_DEFAULT 5242880

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
    }

    # The autofetch settings are global: backend-level store, not the client's.
    method AutofetchMax {} {
        return [tacky_setting_get $client attachment_autofetch_max \
            $AUTOFETCH_MAX_DEFAULT]
    }

    # The policy `attachment_autofetch` as the gate reads it
    # (tacky_autofetch_policy): contacts (unset, the default), never, or
    # anyone; the older `everyone` and any unknown value are contacts.
    method AutofetchPolicy {} {
        return [tacky_autofetch_policy \
            [tacky_setting_get $client attachment_autofetch $AUTOFETCH_DEFAULT]]
    }

    # Defaults to "contacts": a fetch is an outbound request to a host the
    # sender chose, so under "anyone" a stranger's message reports our IP on
    # arrival. Callers exempt the user's own sends by omitting -auto. This is
    # the sender half of the gate (AutofetchRefusal), wherever the url is.
    # $occId is the message's occupant id in a room (the row's), "" elsewhere.
    method AutofetchAllowed {from {occId ""}} {
        switch -- [$self AutofetchPolicy] {
            never { return 0 }
            anyone { return 1 }
            default { return [$self AdmitsSender $from $occId] }
        }
    }

    # Whether the `contacts` policy admits $from (attachment_autofetch's and
    # attachment_autofetch_stickers', here and in http.tcl): a mutual
    # contact, ourselves or our own server's service (SenderIsContact), or
    # a sender the user trusts for auto-download (SenderTrusted): "treat
    # as a contact for auto-download", so it follows
    # the same policy -- `never` refuses them too.
    method AdmitsSender {from {occId ""}} {
        expr {[$self SenderIsContact $from 1 $occId] || [$facade SenderTrusted $from $occId]}
    }

    # A sender with a subscription either way, or our own account (a file
    # another device of ours sent, a carbon); with $mutual a subscription
    # both ways only, as `attachment_autofetch` and
    # `attachment_autofetch_stickers` judge (AutofetchAllowed, http.tcl
    # AutofetchRefusal and StickerRefusal). In a room we know -- joined,
    # joining, subscribed or
    # bookmarked -- the sender is room/nick, and is judged by the real JID
    # behind it where the room shows one (muc SenderRealJid: by $occId, the
    # message's occupant id, learnt or here now, else the occupant here
    # under the nick), never by the nick: an occupant who is a contact
    # counts as that contact. A room's private message is the same
    # room/nick. An
    # occupant of an anonymous room, or one whose JID the room hid from us,
    # is no contact.
    # A service of our own server counts as a contact: a JID with no
    # localpart and no resource whose
    # domain is the account's or a subdomain of it (pubsub.example.org, the
    # sticker catalogue's service, and a pack sheet served from there);
    # another server's service is not, nor a user of ours who is no contact.
    method SenderIsContact {from {mutual 0} {occId ""}} {
        if {$from eq "" || ![jid valid $from]} { return 0 }
        if {[$self OwnService $from]} { return 1 }
        set subscribed [expr {$mutual ? {both} : {to from both}}]
        set bare [jid norm [jid bare $from]]
        set me [$client bare]
        if {$bare eq $me} { return 1 }
        if {[$self IsRoom $bare]} {
            set bare [$self RoomSenderJid $from $occId]
            if {$bare eq ""} { return 0 }
            if {$bare eq $me} { return 1 }
        }
        return [expr {[$client roster subscription -jid $bare] in $subscribed}]
    }

    # Whether $bare is a room we know: joined, joining, subscribed or
    # bookmarked (muc IsKnown, message IsKnownRoom).
    method IsRoom {bare} {
        set room 0
        catch {set room [$client muc IsKnown $bare]}
        if {!$room} { catch {set room [$client message IsKnownRoom $bare]} }
        return $room
    }

    # The real bare JID behind room/nick $from (muc SenderRealJid), "" when
    # the room shows none.
    method RoomSenderJid {from occId} {
        set real ""
        catch {
            set real [$client muc SenderRealJid [jid bare $from] [jid resource $from] $occId]
        }
        if {$real eq "" || ![jid valid $real]} { return "" }
        return [jid norm [jid bare $real]]
    }

    # A service of our own server (SenderIsContact): no localpart, no
    # resource, the domain the account's or a subdomain of it.
    method OwnService {from} {
        if {[catch {
            list [jid username $from] [jid resource $from] [jid domain $from]
        } parts]} { return 0 }
        lassign $parts user resource domain
        if {$user ne "" || $resource ne ""} { return 0 }
        return [host_within $domain [jid domain [$client cget -jid]]]
    }

    # Why an automatic fetch of $url sent by $from is not made, "" when it
    # is. "never" refuses all. Otherwise the sender must be one the policy
    # admits -- under `contacts` a mutual contact, ourselves, a room's
    # occupant the room shows to be one of those, or a trusted sender
    # (AdmitsSender); under `anyone` any sender -- wherever the url is,
    # and the url's host our own server's (the account's domain or a
    # subdomain: the upload service, a gateway such as tg.example.org)
    # unless `attachment_autofetch_foreign` allows any.
    method AutofetchRefusal {url from {occId ""}} {
        if {[$self AutofetchPolicy] eq "never"} {
            return autofetch-blocked
        }
        if {![$self AutofetchAllowed $from $occId]} { return autofetch-blocked }
        if {![$self AutofetchHostAllowed $url]} { return autofetch-foreign }
        return ""
    }

    # The setting `attachment_autofetch_foreign` (default 0): an automatic
    # fetch goes only to our own server -- the URL's host is the account's
    # domain or a subdomain of it (upload.example.org for example.org;
    # notexample.org is not) -- so a message cannot make the client dial an
    # address of the sender's choosing without a tap. An aesgcm:// URL is
    # judged by its https form. The user's own download is never gated.
    method AutofetchHostAllowed {url} {
        set v [tacky_setting_get $client attachment_autofetch_foreign 0]
        if {[string is boolean -strict $v] && $v} { return 1 }
        return [$self OwnHost $url]
    }

    # The redirect rule of an automatic fetch (StartFetch): a hop within
    # our own server is followed as the fetch began; one beyond it only
    # under `attachment_autofetch_foreign`, and then public-only from there
    # on (tacky/http's `public` answer), so our own server's redirect
    # cannot carry an automatic fetch to this machine or the LAN.
    method AutofetchHop {url} {
        if {[$self OwnHost $url]} { return 1 }
        if {[$self AutofetchHostAllowed $url]} { return public }
        return 0
    }

    # Whether $url's host is the account's domain or a subdomain of it.
    method OwnHost {url} {
        return [host_within [attachment_url_host $url] [jid domain [$client cget -jid]]]
    }
}
namespace eval ::tacky_file_autofetch { namespace path [list ::tacky_file {*}[namespace path]] }
