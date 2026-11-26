# tacky_captcha - XEP-0158 CAPTCHA challenges that arrive in a message.
#
# A room (on a join, or on a first message) or a server holding our stanza
# asks us to prove we are a person: a <message/> carrying
# <captcha xmlns='urn:xmpp:captcha'> with a data form (FORM_TYPE
# urn:xmpp:captcha; hidden from, challenge and sid; one or more answer
# fields, each usually with XEP-0221 media: an image inline as XEP-0231
# <data/>, and/or by http URL). The host is told, draws the form, and
# answers; the answer goes back as an IQ set to the challenger (4.2).
#
#   tacky listen captcha <Challenge> -acc $acc
#       -id ID          the challenge id (the message's id, which the
#                       challenge field must repeat, 3.3); what `answer` takes
#       -from JID       who asks (the room, the server), the answer's addressee
#       -about JID      the form's `from` field: the entity our held stanza
#                       was addressed to (the room we joined), "" when absent
#       -known 0|1      1 when the asker is our server or a room we are in,
#                       joining or have bookmarked; 0 for anyone else, which
#                       a host should say
#       -text T         the message body ("" when none)
#       -form F         the form (form.tcl), hidden fields included; a
#                       field's media has cid and/or uri (form.tcl)
#       -media M        {var {type T data <base64>} ...}: the inline images
#                       the fields point at by cid, each one whose bytes
#                       hash to its cid, at most 1 MiB (form_media_max) and
#                       of a raster type (png, jpeg, gif, webp)
#   tacky captcha answer -acc $acc -id ID -values {var value ...} -command $cb ?-onerror $ecb?
#       Submits the form with the values (the hidden fields ride along);
#       -command hears "" when the challenger accepts, -onerror its refusal
#       (not-acceptable: a wrong answer). The challenge is spent either way.
#   tacky captcha cancel -acc $acc -id ID
#       Forget the challenge (nothing is sent: an unanswered challenge
#       expires at the challenger).
#
# A proof of work (the form's `SHA-256` field, ejabberd's captcha_pow: the
# label is the hex suffix sha256(<from field><counter>) must end with) from
# our server, or a room while our join to it is in flight, is solved here, in slices of
# the event loop (hashcash.tcl, shared with register.tcl), and answered with
# the form's hidden fields and the solution alone (4.2): no <Challenge>, a
# room's join held meanwhile and completing when the room lets us in. The
# host hears the <Challenge> as before only when there is no proof of work
# to solve (an image-only CAPTCHA), the asker is not known or is a room we
# are not joining (in already, or bookmarked only), a room's form names
# another entity than the room in its `from` field (the prefix is pinned to
# the room, PowPinned), the label or prefix is
# refused (::tacky::hashcash::problem; a room's past ROOM_POW_MAX_DIGITS),
# the solve outlasts POW_DEADLINE_MS (a room's ROOM_POW_DEADLINE_MS),
# or the challenger refuses the answer; it then answers the other fields
# (a CAPTCHA beside the proof) or cancels.
#
# A payment instead of an answer (since 1.3.0, XEP-0518 §7): a form with the
# field urn:xmpp:payment:0 and an <invoice/> beside its <x/> (inside
# <captcha/> or beside it in the message) is told as <Challenge> as ever and
# its invoice handed to payment.tcl (OfferPayment), which holds it as kind
# captcha under the challenge's id. `payment pay` answers the form with the
# session in that field, the hidden fields and the <payment/> beside the
# form (AnswerPaid), the answer fields left out; the host's own `answer`,
# `cancel` or the challenge's expiry drops the invoice (Gone). A proof of
# work solved here offers no invoice.
#
# A room's challenge to our MUC/Sub subscribe (mucsub.tcl), no join of ours
# to it in flight, is neither solved nor the host's (since 1.2.15): ejabberd
# 26.09 lets a subscriber through its CAPTCHA by taking the subscribe's reply
# for the room's state, and the room dies at its next stanza. The challenge
# is dropped and mucsub fails the subscribe (ChallengedSubscribe).
#
# Who may ask (ROBOTS.md §6). A challenge is taken from our own server, from
# a room we know (one we are in, joining, subscribing to or have bookmarked) by its bare
# JID or our own occupant JID in it -- from any other room/nick it is an
# occupant's, never taken as a challenge, and goes on to muc as the
# occupant's message -- and from a
# sender the stranger rule admits (message.tcl StrangerBlocked: a roster
# contact, a component, or anyone with messages_from_strangers open), the
# last marked -known 0 so the host can say so. A stranger's is dropped
# whole, and goes to message.tcl so the rule tells it as <Blocked>, like
# every other stanza of theirs: it carried a body, a form and inline images
# to the host, which is a chat message from a stranger by another name.
#
# Pending challenges are kept in memory only, at most MAX_PENDING in all and
# MAX_PER_SENDER per asker, and each for EXPIRE_MS: a challenger's own
# timeout is minutes. A full table makes room by evicting the oldest
# challenge of an asker that is not known before any known one's, and never
# a known asker's for an unknown asker's: a flood from outside cannot push
# out a room's challenge that holds our join. An id already pending under
# another asker is never taken over, however full the table.

tacky::type tacky_captcha {
    variable client
    # id -> {from J known 0|1 form F at MS seq N ?solve T tell ARGS?}: `at`
    # for expiry, `seq` (the order of arrival) for which is the oldest;
    # `solve` the proof of work's token while it is solved and `tell` the
    # <Challenge> held meanwhile, for the host should it fail.
    variable Pending -array {}
    variable Seq 0
    # bare room JID -> 1: a room whose join challenge went to the host (an
    # image to read, no proof of work we could solve): bookmarks retries no
    # join of it that then failed (HostAsked; the r14 review's L3), as a
    # retry would put a fresh challenge before the user every few minutes.
    # Until the room takes us, our own leave, or the stream's end.
    variable AskedHost [dict create]

    typevariable NS urn:xmpp:captcha
    typevariable NS_DATA jabber:x:data
    typevariable NS_BOB urn:xmpp:bob
    # XEP-0518 §7's field, and the namespace of the invoice beside the form.
    typevariable PAYMENT_FIELD urn:xmpp:payment:0
    typevariable MAX_PENDING 16
    typevariable MAX_PER_SENDER 4
    typevariable EXPIRE_MS 900000
    # A proof of work not found by then is the host's (register.tcl's
    # PowDeadlineMs; well inside a challenger's minutes): our own server's.
    typevariable POW_DEADLINE_MS 90000
    # A room's is solved on a join the user waits for, and the room is not
    # ours to trust with a core (from asxpi's PR #11): at most this many
    # hex digits of label (16^n digests expected; ejabberd's captcha_pow
    # is 4 to 6), given up for the host after this long. Our server's, and
    # a registration's, keep hashcash.tcl's cap (MaxDifficulty).
    typevariable ROOM_POW_MAX_DIGITS 6
    typevariable ROOM_POW_DEADLINE_MS 60000

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        # 5: a client that can be challenged says so.
        $client caps addFeature $NS
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        # A room's proof of work is solved for its join alone: the join's
        # end, whichever way, stops it.
        foreach ev {<Joined> <Left> <Destroyed> <Error> <Leaving>} {
            $client bus subscribe $self muc:$ev [mymethod OnJoinEnded $ev]
        }
    }

    # Whether the join challenge of room $bare went to the host this stream
    # and the room has not taken us since (AskedHost).
    method HostAsked {bare} {
        if {[catch {jid norm [jid bare $bare]} bare]} { return 0 }
        dict exists $AskedHost $bare
    }

    # <Challenge> to the host, for $from's challenge ($tell): a known room's
    # is marked (AskedHost).
    method TellHost {from known tell} {
        if {$known && [jid bare $from] ne [jid domain $from]} {
            dict set AskedHost [jid norm [jid bare $from]] 1
        }
        $client emit captcha <Challenge> {*}$tell
    }

    method OnJoinEnded {ev args} {
        set bare [jid norm [jid bare [dict getdef $args -jid ""]]]
        if {$bare eq ""} return
        # In the room, out of it by our own leave or gone: its mark goes. A
        # failed join (<Error>, <Left> -failed or put out) keeps it for
        # bookmarks to read.
        if {$ev in {<Joined> <Destroyed> <Leaving>}
                || ($ev eq "<Left>" && ![dict getdef $args -involuntary 0])} {
            dict unset AskedHost $bare
        }
        foreach id [$self Held $bare] {
            if {![dict exists $Pending($id) solve]} continue
            jlog debug "captcha from [dict get $Pending($id) from]: the join ended; its proof of work is no longer solved"
            $self Forget $id
        }
    }

    # Whose proof of work is solved without asking: our own server's (or
    # our own account's), and a room's only while our join to it is in
    # flight. A room we are in already, or have only bookmarked, could have
    # a core kept busy for as long as it likes (audit 2026-10-30 A1 M1):
    # its challenge is the host's. One on our MUC/Sub subscribe is neither
    # (SubscribeChallenged).
    method SolvesFor {from} {
        set bare [jid norm [jid bare $from]]
        set mine [jid norm [$client cget -jid]]
        if {$bare eq [jid norm [jid domain $mine]] || $bare eq [jid bare $mine]} { return 1 }
        if {![catch {$client muc IsJoining $bare} joining] && $joining} { return 1 }
        return 0
    }

    # Whether $from is a room challenging our MUC/Sub subscribe to it rather
    # than a join (none in flight): mucsub is told, and fails it.
    method SubscribeChallenged {from} {
        set bare [jid norm [jid bare $from]]
        if {![$self Subscribing $bare]} { return 0 }
        if {![catch {$client muc IsJoining $bare} joining] && $joining} { return 0 }
        jlog inform "captcha from $from: a challenge to our MUC/Sub subscribe; not answered, the subscribe fails"
        catch {$client mucsub ChallengedSubscribe $bare}
        return 1
    }

    # Whether a MUC/Sub subscribe of ours to $bare is unanswered.
    method Subscribing {bare} {
        if {[catch {$client mucsub IsSubscribing $bare} subscribing]} { return 0 }
        return $subscribing
    }

    destructor {
        catch {$client bus unsubscribe $self}
    }

    # A challenge belongs to the stream it came on.
    method OnDisconnect {args} {
        foreach id [array names Pending] { $self Forget $id }
        set AskedHost [dict create]
    }

    # A challenge goes from the table, its proof of work no longer solved.
    method Forget {id} {
        if {[dict exists $Pending($id) solve]} {
            ::tacky::hashcash::cancel [dict get $Pending($id) solve]
        }
        unset Pending($id)
        $self Gone $id
    }

    # The challenge $id is spent or dropped: an invoice offered in its form
    # (payment.tcl OfferChallenge) goes with it.
    method Gone {id} {
        if {[$client has payment]} { catch {$client payment ChallengeGone $id} }
    }

    # 1 when the message was a challenge (it is claimed, valid or not: a
    # <captcha/> is no chat message), 0 otherwise.
    method OnMessage {stanza} {
        set captcha [xsearch $stanza captcha -ns $NS -get node]
        if {$captcha eq ""} { return 0 }
        lassign [xsearch $stanza -get {@from @id @type}] from id type_
        if {$type_ eq "error"} { return 1 }
        # A carbon is another session's challenge, not ours to answer.
        if {[$client IsCarbon] ne ""} { return 1 }
        if {$from eq "" || ![jid valid $from]} { return 1 }
        # A room asks from its own bare JID (or from the occupant JID it is
        # holding for us, our own nick, which no one else in it can use).
        # From any other room/nick it is one of its occupants, who may not
        # ask in the room's name (raise a "known" challenge, receive the
        # answer, hold our join): no challenge, the occupant's message as
        # any other (muc, after this module).
        if {[jid resource $from] ne "" && [$self IsRoom [jid norm [jid bare $from]]]
                && ![$self OurOccupant $from]} {
            jlog debug "captcha from $from: an occupant's, not the room's; not taken as a challenge"
            return 0
        }
        # Who asks, before the form is so much as parsed (the header): our
        # server or a room we know, or else a sender the stranger rule
        # admits, which the host is told is not known. A stranger's goes to
        # message.tcl as it is, whose rule drops it and tells it as <Blocked>.
        set known [$self Known $from]
        if {!$known && [$self StrangerBlocked $from $stanza]} {
            jlog debug "captcha from $from dropped: no subscription and messages_from_strangers is off"
            $client message OnMessage $stanza
            return 1
        }
        set x [xsearch $captcha x -ns $NS_DATA -get node]
        if {$x eq ""} {
            jlog warn "captcha from $from: no form; ignored"
            return 1
        }
        set form [::tacky::forms::parse $x]
        set values {}
        foreach f [dict get $form fields] {
            dict set values [dict get $f var] [lindex [dict get $f value] 0]
        }
        # 3.3: the challenge field repeats the message's id, and the form is
        # the CAPTCHA one; anything else is not a challenge we can answer.
        if {[dict getdef $values FORM_TYPE ""] ne $NS} {
            jlog warn "captcha from $from: FORM_TYPE is not $NS; ignored"
            return 1
        }
        if {$id eq "" || [dict getdef $values challenge ""] ne $id} {
            jlog warn "captcha from $from: the challenge field does not repeat the message id; ignored"
            return 1
        }
        # Expired challenges go first, so an id its asker gave up on is free
        # again. Then the id is the host's handle: one another sender
        # already holds is not taken over (a stranger reusing it would
        # receive the answer), and that is settled before any room is made,
        # so a full table never frees the id for the newcomer.
        $self Prune
        if {[info exists Pending($id)]} {
            if {[dict get $Pending($id) from] ne $from} {
                jlog warn "captcha from $from: id $id is already another challenger's; ignored"
                return 1
            }
            $self Forget $id
        } elseif {![$self MakeRoom $from $known]} {
            jlog warn "captcha from $from: no room for another challenge; ignored"
            return 1
        }
        set Pending($id) [dict create from $from known $known form [$self HostForm $form] \
            at [tacky::clock milliseconds] seq [incr Seq]]
        # A room asking on our join holds the join while the user answers.
        if {$known} { catch {$client muc HoldJoin [jid norm [jid bare $from]] $EXPIRE_MS} }

        # Inline renderings the fields point at, from the message's <data/>
        # (beside <captcha/>, 4.1) or inside it: only bytes that hash to
        # their cid, strictly base64 and capped (XEP-0231 2), and raster
        # pictures only, as adhoc.tcl and search.tcl take a form's images:
        # an image/svg+xml (script) or any other type a host might hand a
        # webview is dropped (AUDIT 2026-10-25 #21).
        set mediaFields [::tacky::forms::mediaMap $form]
        set media {}
        foreach d [concat [xsearch $stanza data -ns $NS_BOB] [xsearch $captcha data -ns $NS_BOB]] {
            set cid [xsearch $d -get @cid]
            if {![dict exists $mediaFields $cid]} continue
            if {[catch {::tacky::bob::check $cid [dict get $d body] [form_media_max]} bytes]} {
                jlog warn "captcha from $from: <data cid='$cid'> dropped: $bytes"
                continue
            }
            set type [string tolower [string trim [xsearch $d -get @type]]]
            if {$type ni {image/png image/jpeg image/gif image/webp}} {
                jlog warn "captcha from $from: <data cid='$cid'> of type '$type' dropped"
                continue
            }
            dict set media [dict get $mediaFields $cid] \
                [dict create type $type data [binary encode base64 $bytes]]
        }

        set text [string trim [xsearch $stanza body -get body]]
        set about [dict getdef $values from ""]
        # A room's challenge to our MUC/Sub subscribe (no join of ours in
        # flight, since 1.2.15): not answered and not the host's -- the
        # subscribe fails (mucsub ChallengedSubscribe says why).
        if {[$self SubscribeChallenged $from]} {
            $self Forget $id
            return 1
        }
        set tell [list -id $id -from $from -about $about -known $known \
            -text $text -form [dict get $Pending($id) form] -media $media]
        if {$known && [$self SolvesFor $from] && [$self StartPow $id $form $from $about $tell]} { return 1 }
        $self TellHost $from $known $tell
        $self OfferPayment $id $from $stanza $captcha $values
        return 1
    }

    # XEP-0518 §7: a form with the payment field (var urn:xmpp:payment:0)
    # and an <invoice/> beside its <x/> (in <captcha/>, or beside it in the
    # message as the XEP's example has it) offers to take a payment for an
    # answer. The invoice is payment.tcl's, held under this challenge's id
    # (<InvoiceRequired> -kind captcha -challenge); `payment pay` answers
    # the form with the session in that field (AnswerPaid). The other
    # fields stay the host's, answered by `answer` as ever.
    method OfferPayment {id from stanza captcha values} {
        if {![dict exists $values $PAYMENT_FIELD] || ![$client has payment]} return
        set inv [lindex [concat [xsearch $captcha invoice -ns $PAYMENT_FIELD] \
            [xsearch $stanza invoice -ns $PAYMENT_FIELD]] 0]
        if {$inv eq ""} {
            jlog debug "captcha from $from: a payment field and no invoice"
            return
        }
        $client payment OfferChallenge $from $id $inv
    }

    # The challenge $id answered by a payment (payment.tcl pay): the form
    # with $session in its payment field $field and the hidden fields, the
    # answer fields left out (as a proof of work's, PowSolved), $paymentNode (the <payment/>, its proof)
    # beside the form; the answer to $command. 0 when the challenge is gone
    # (answered, cancelled, expired) or its proof of work is being solved.
    method AnswerPaid {id field session paymentNode command} {
        $self Prune
        if {![info exists Pending($id)] || [dict exists $Pending($id) solve]} { return 0 }
        set challenge $Pending($id)
        unset Pending($id)
        set filled [::tacky::forms::apply [dict get $challenge form] [list $field $session]]
        dict set filled fields [lmap f [dict get $filled fields] {
            if {[dict get $f type] ne "hidden" && [dict get $f var] ne $field} continue
            set f
        }]
        set x [::tacky::forms::serialize $filled]
        $self ResumeJoin [dict get $challenge from]
        $client iq request -type set -to [dict get $challenge from] \
            -payload [j captcha -ns $NS { j #as-is $x; j #as-is $paymentNode }] \
            -command $command
        return 1
    }

    # A proof of work in the form, ours to solve: 1 once its solve has
    # started (the <Challenge> $tell held for a failure), 0 when the host
    # is to hear the challenge now (no SHA-256 field, an empty label, a
    # label or prefix refused). The prefix is the form's `from` field, which
    # the challenger hashes (ejabberd_captcha verify_pow), else the asker;
    # a JID, so one longer than any JID is refused (hashcash.tcl).
    method StartPow {id form from about tell} {
        set label ""
        foreach f [dict get $form fields] {
            if {[dict get $f var] eq "SHA-256"} { set label [dict get $f label] }
        }
        if {$label eq ""} { return 0 }
        set prefix [expr {$about ne "" ? $about : $from}]
        if {![$self PowPinned $from $about]} {
            jlog warn "captcha from $from: the proof of work is for \"[string range $about 0 127]\", not the room asking; the host is asked"
            return 0
        }
        set why [::tacky::hashcash::problem $label $prefix]
        set room [expr {![$self OwnServer $from]}]
        if {$why eq "" && $room && [string length $label] > $ROOM_POW_MAX_DIGITS} {
            set why "too hard: [string length $label] hex digits, at most $ROOM_POW_MAX_DIGITS are accepted from a room"
        }
        if {$why ne ""} {
            jlog warn "captcha from $from: the proof of work is $why; the host is asked"
            return 0
        }
        set deadline [expr {$room ? $ROOM_POW_DEADLINE_MS : $POW_DEADLINE_MS}]
        # One solve per asker: a room that asks again supersedes its
        # earlier challenge (the newest is the live one, as in MakeRoom),
        # so a room cannot keep several solves turning at once.
        set bare [jid norm [jid bare $from]]
        foreach other [$self Held $bare] {
            if {$other ne $id && [dict exists $Pending($other) solve]} { $self Forget $other }
        }
        jlog debug "captcha from $from: solving its proof of work ([string length $label] hex digits)"
        dict set Pending($id) tell $tell
        dict set Pending($id) powform $form
        dict set Pending($id) solve [::tacky::hashcash::solve $prefix $label \
            $deadline [mymethod PowSolved $id] [mymethod PowFailed $id]]
        return 1
    }

    # Whether a proof of work from $from, prefixed by the form's `from`
    # field $about, is pinned to the asker (from asxpi's PR #11). Our own
    # server's is taken as it comes. A room's only when the field names
    # that room (its bare JID, any resource: the occupant JID we joined
    # with) and the room asks from its bare JID or our own occupant JID in
    # it: the prefix is what the digest proves, so a hostile room could
    # otherwise hand us someone else's proof of work to solve, a
    # registration's whose prefix is a victim server's JID, and relay the
    # answer.
    method PowPinned {from about} {
        if {[$self OwnServer $from]} { return 1 }
        set bare [jid norm [jid bare $from]]
        if {$about eq "" || ![jid valid $about]} { return 0 }
        if {[jid norm [jid bare $about]] ne $bare} { return 0 }
        if {[jid resource $from] ne "" && ![$self OurOccupant $from]} { return 0 }
        return 1
    }

    # Our own server, or our own account, which only it speaks for.
    method OwnServer {from} {
        set bare [jid norm [jid bare $from]]
        set mine [jid norm [$client cget -jid]]
        expr {$bare eq [jid norm [jid domain $mine]] || $bare eq [jid bare $mine]}
    }

    # The solution: the form goes back with its hidden fields (FORM_TYPE,
    # from, challenge, sid) and SHA-256 filled in, the human answer fields
    # left out (ejabberd's process_pow_reply reads challenge and SHA-256).
    # The join waits the usual time for the room again.
    method PowSolved {id solution} {
        if {![info exists Pending($id)] || ![dict exists $Pending($id) solve]} return
        set challenge $Pending($id)
        dict unset challenge solve
        unset Pending($id)
        set form [::tacky::forms::apply [dict get $challenge powform] [list SHA-256 $solution]]
        dict set form fields [lmap f [dict get $form fields] {
            if {[dict get $f type] ne "hidden" && [dict get $f var] ne "SHA-256"} continue
            set f
        }]
        set x [::tacky::forms::serialize $form]
        set from [dict get $challenge from]
        jlog debug "captcha from $from: proof of work solved; answering"
        $self ResumeJoin $from
        $client iq request -type set -to $from \
            -payload [j captcha -ns $NS { j #as-is $x }] \
            -command [mymethod OnPowAnswered $id $challenge]
    }

    method PowFailed {id why} {
        if {![info exists Pending($id)] || ![dict exists $Pending($id) solve]} return
        dict unset Pending($id) solve
        lassign $why kind detail
        jlog warn "captcha from [dict get $Pending($id) from]: the proof of work failed ($kind $detail); the host is asked"
        $self TellHost [dict get $Pending($id) from] [dict get $Pending($id) known] [dict get $Pending($id) tell]
    }

    # The form the host answers: with a field for a person beside the proof
    # of work (ejabberd with captcha_cmd and captcha_pow: ocr beside
    # SHA-256, both required) the SHA-256 field is left out, as register.tcl
    # does for `-challenge captcha`, so the typed answer alone is complete
    # (the server takes the CAPTCHA when SHA-256 has no value); a form with
    # the proof of work alone is the host's as it came.
    method HostForm {form} {
        set vars [lmap f [dict get $form fields] {
            if {[dict get $f type] in {hidden fixed}} continue
            dict get $f var
        }]
        if {"SHA-256" ni $vars} { return $form }
        set people [lmap v $vars {
            if {$v in {SHA-256 captcha-fallback-url}} continue
            set v
        }]
        if {![llength $people]} { return $form }
        dict set form fields [lmap f [dict get $form fields] {
            if {[dict get $f var] eq "SHA-256"} continue
            set f
        }]
        return $form
    }

    # A refused proof of work is the host's after all: the challenge is
    # pending again (the same id) and <Challenge> is told as it would have
    # been, unless the table has since filled with others.
    method OnPowAnswered {id challenge stanza} {
        if {[xsearch $stanza -get @type] eq "result"} return
        set from [dict get $challenge from]
        set err [stanza_error $stanza]
        jlog warn "captcha from $from: the proof of work was refused ([dict get $err condition]); the host is asked"
        $self Prune
        if {[info exists Pending($id)]} return
        if {![$self MakeRoom $from [dict get $challenge known]]} return
        set Pending($id) [dict merge $challenge [dict create at [tacky::clock milliseconds] seq [incr Seq]]]
        # PowSolved let the join wait the usual time again; the user now
        # answers the fallback, so it is held as on the challenge's arrival
        # (audit 2026-10-30 A1 L4).
        if {[dict get $challenge known]} {
            catch {$client muc HoldJoin [jid norm [jid bare $from]] $EXPIRE_MS}
        }
        $self TellHost $from [dict get $challenge known] [dict get $challenge tell]
    }

    # Our own server (or our own account, which only it speaks for), or a
    # room we are in, joining or have bookmarked, asks as a matter of
    # course; anyone else may be fishing for an answer.
    # A room only by its bare JID or our own occupant JID in it (OnMessage
    # turns any other room/nick away first).
    method Known {from} {
        set bare [jid norm [jid bare $from]]
        set mine [jid norm [$client cget -jid]]
        if {$bare eq [jid norm [jid domain $mine]] || $bare eq [jid bare $mine]} { return 1 }
        if {[jid resource $from] ne "" && ![$self OurOccupant $from]} { return 0 }
        return [$self IsRoom $bare]
    }

    # Whether $from is room/nick with the nick we hold or are joining with.
    method OurOccupant {from} {
        set nick [jid resource $from]
        if {$nick eq ""} { return 0 }
        if {[catch {$client muc my_nick -jid [jid norm [jid bare $from]]} mine]} { return 0 }
        expr {$mine ne "" && $mine eq $nick}
    }

    # A room we are in, joining, subscribing to or have bookmarked.
    method IsRoom {bare} {
        if {![catch {$client message IsKnownRoom $bare} known] && $known} { return 1 }
        if {![catch {$client muc IsKnown $bare} known] && $known} { return 1 }
        return [$self Subscribing $bare]
    }

    # Whether message.tcl's stranger rule drops a stanza from $from (its
    # StrangerBlocked: the installation setting messages_from_strangers,
    # "0" unless set, and what mod_block_strangers admits). A client without
    # the message module has no rule.
    method StrangerBlocked {from stanza} {
        set bare [jid norm [jid bare $from]]
        if {[catch {$client message StrangerBlocked $bare $stanza} blocked]} { return 0 }
        return [expr {$blocked eq "1"}]
    }

    # Expired challenges go.
    method Prune {} {
        set now [tacky::clock milliseconds]
        foreach id [array names Pending] {
            if {$now - [dict get $Pending($id) at] > $EXPIRE_MS} { $self Forget $id }
        }
    }

    # Room for one more challenge from $from, which is $known or not (the
    # header's policy): 1 once what had to go has gone, 0 when the only way
    # to make room would be to evict a known asker's for an unknown one's.
    method MakeRoom {from known} {
        set bare [jid norm [jid bare $from]]
        # An asker holding MAX_PER_SENDER loses its own oldest: the newest
        # is the live one (a room that asks again).
        while {[llength [$self Held $bare]] >= $MAX_PER_SENDER} {
            $self Evict [$self Oldest [$self Held $bare]]
        }
        while {[array size Pending] >= $MAX_PENDING} {
            set unknown [$self Oldest [lmap id [array names Pending] {
                if {[dict get $Pending($id) known]} continue
                set id
            }]]
            if {$unknown ne ""} {
                $self Evict $unknown
            } elseif {$known} {
                $self Evict [$self Oldest [array names Pending]]
            } else {
                return 0
            }
        }
        return 1
    }

    # The pending ids asked by $bare (any resource).
    method Held {bare} {
        lmap id [array names Pending] {
            if {[jid norm [jid bare [dict get $Pending($id) from]]] ne $bare} continue
            set id
        }
    }

    # The oldest of $ids, "" for none.
    method Oldest {ids} {
        set oldest ""
        foreach id $ids {
            if {$oldest eq "" || [dict get $Pending($id) seq] < [dict get $Pending($oldest) seq]} {
                set oldest $id
            }
        }
        return $oldest
    }

    # A challenge pushed out of the table: the join it held, if any, is
    # timed again, as for one cancelled.
    method Evict {id} {
        $self ResumeJoin [dict get $Pending($id) from]
        $self Forget $id
    }

    method answer {args} {
        array set opts {-command "" -onerror "" -values {}}
        array set opts $args
        # A refusal, here or the challenger's, with a -command and no
        # -onerror is an error <MethodError> (tacky_onerror).
        set opts(-onerror) [tacky_onerror $client captcha answer $opts(-command) $opts(-onerror)]
        set id [dict get $args -id]
        $self Prune
        if {![info exists Pending($id)]} {
            if {$opts(-onerror) ne ""} { {*}$opts(-onerror) "No such challenge (it expired or was answered)" }
            return
        }
        if {[dict exists $Pending($id) solve]} {
            if {$opts(-onerror) ne ""} { {*}$opts(-onerror) "No such challenge (it expired or was answered)" }
            return
        }
        set challenge $Pending($id)
        unset Pending($id)
        set filled [::tacky::forms::apply [dict get $challenge form] $opts(-values)]
        set why [::tacky::forms::validate $filled]
        if {$why ne ""} {
            # Not spent: the host may ask again with the missing answer.
            set Pending($id) $challenge
            if {$opts(-onerror) ne ""} { {*}$opts(-onerror) $why }
            return
        }
        set x [::tacky::forms::serialize $filled]
        $self ResumeJoin [dict get $challenge from]
        $self Gone $id
        $client iq request -type set -to [dict get $challenge from] \
            -payload [j captcha -ns $NS { j #as-is $x }] \
            -command [mymethod OnAnswered $opts(-command) $opts(-onerror)]
    }

    method OnAnswered {command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set err [stanza_error $stanza]
            set text [dict get $err text]
            if {$text eq ""} {
                set text [expr {[dict get $err condition] eq "not-acceptable"
                    ? "The answer was not accepted" : "The challenge failed ([dict get $err condition])"}]
            }
            if {$onerror ne ""} { {*}$onerror $text }
            return
        }
        if {$command ne ""} { {*}$command "" }
    }

    method cancel {args} {
        set id [dict get $args -id]
        if {[info exists Pending($id)]} {
            $self ResumeJoin [dict get $Pending($id) from]
            $self Forget $id
        }
        return ""
    }

    # A room's challenge is answered or dropped: its join (if one waits on
    # it) is timed again.
    method ResumeJoin {from} {
        catch {$client muc ResumeJoin [jid norm [jid bare $from]]}
    }
}
