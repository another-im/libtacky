# taco_captcha - XEP-0158 CAPTCHA challenges that arrive in a message.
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
#       -known 0|1      1 when the asker is our server or a room we are in or
#                       joining; 0 for anyone else, which a host should say
#       -text T         the message body ("" when none)
#       -form F         the form (form.tcl), hidden fields included; a
#                       field's media has cid and/or uri (form.tcl)
#       -media M        {var {type T data <base64>} ...}: the inline images
#                       the fields point at by cid, base64 checked
#   tacky captcha answer -acc $acc -id ID -values {var value ...} -command $cb ?-onerror $ecb?
#       Submits the form with the values (the hidden fields ride along);
#       -command hears "" when the challenger accepts, -onerror its refusal
#       (not-acceptable: a wrong answer). The challenge is spent either way.
#   tacky captcha cancel -acc $acc -id ID
#       Forget the challenge (nothing is sent: an unanswered challenge
#       expires at the challenger).
#
# Pending challenges are kept in memory only, at most MAX_PENDING, and each
# for EXPIRE_MS: a challenger's own timeout is minutes.

snit::type taco_captcha {
    variable client
    # id -> {from J form F at MS}
    variable Pending -array {}

    typevariable NS urn:xmpp:captcha
    typevariable NS_DATA jabber:x:data
    typevariable NS_BOB urn:xmpp:bob
    typevariable MAX_PENDING 16
    typevariable EXPIRE_MS 900000

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        # 5: a client that can be challenged says so.
        $client caps addFeature $NS
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
    }

    destructor {
        catch {$client bus unsubscribe $self}
    }

    # A challenge belongs to the stream it came on.
    method OnDisconnect {args} {
        array unset Pending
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
        $self Prune 1
        # The id is the host's handle: one another sender already holds is
        # not taken over (a stranger reusing it would receive the answer).
        if {[info exists Pending($id)] && [dict get $Pending($id) from] ne $from} {
            jlog warn "captcha from $from: id $id is already another challenger's; ignored"
            return 1
        }
        set Pending($id) [dict create from $from form $form at [clock milliseconds]]
        # A room asking on our join holds the join while the user answers.
        catch {$client muc HoldJoin [jid norm [jid bare $from]] $EXPIRE_MS}

        # Inline renderings the fields point at, from the message's <data/>
        # (beside <captcha/>, 4.1) or inside it; only base64 that decodes.
        set mediaFields [::tacky::forms::mediaMap $form]
        set media {}
        foreach d [concat [xsearch $stanza data -ns $NS_BOB] [xsearch $captcha data -ns $NS_BOB]] {
            set cid [xsearch $d -get @cid]
            if {![dict exists $mediaFields $cid]} continue
            set b64 [string map {\n "" \r "" " " "" \t ""} [dict get $d body]]
            if {[catch {binary decode base64 -strict $b64}]} {
                jlog warn "captcha from $from: <data cid='$cid'> is not base64; dropped"
                continue
            }
            dict set media [dict get $mediaFields $cid] \
                [dict create type [xsearch $d -get @type] data $b64]
        }

        set text [string trim [xsearch $stanza body -get body]]
        set about [dict getdef $values from ""]
        $client emit captcha <Challenge> -id $id -from $from \
            -about $about -known [$self Known $from] \
            -text $text -form $form -media $media
        return 1
    }

    # Our own server, or a room we are in or joining, asks as a matter of
    # course; anyone else may be fishing for an answer.
    method Known {from} {
        set bare [jid norm [jid bare $from]]
        if {$bare eq [jid norm [jid domain [$client cget -jid]]]} { return 1 }
        if {![catch {$client muc IsKnown $bare} known] && $known} { return 1 }
        return 0
    }

    # Expired challenges go; with room 1, the oldest too until one more fits.
    method Prune {{room 0}} {
        set now [clock milliseconds]
        foreach id [array names Pending] {
            if {$now - [dict get $Pending($id) at] > $EXPIRE_MS} { unset Pending($id) }
        }
        if {!$room} return
        while {[array size Pending] >= $MAX_PENDING} {
            set oldest ""
            foreach id [array names Pending] {
                if {$oldest eq "" || [dict get $Pending($id) at] < [dict get $Pending($oldest) at]} {
                    set oldest $id
                }
            }
            unset Pending($oldest)
        }
    }

    method answer {args} {
        array set opts {-command "" -onerror "" -values {}}
        array set opts $args
        set id [dict get $args -id]
        $self Prune
        if {![info exists Pending($id)]} {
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
            unset Pending($id)
        }
        return ""
    }

    # A room's challenge is answered or dropped: its join (if one waits on
    # it) is timed again.
    method ResumeJoin {from} {
        catch {$client muc ResumeJoin [jid norm [jid bare $from]]}
    }
}
