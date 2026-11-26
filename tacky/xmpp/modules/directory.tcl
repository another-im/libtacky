# tacky_directory -- the directory role: this backend as an XEP-0114 component
# that answers XEP-0055 Jabber Search with one field, the personal code.
#
# The account directory (ejabberd's vjud) lists what people published about
# themselves. This component answers a different question: "which account is
# the person with this personal code?", the way isikukood@eesti.ee names a
# mailbox. It does not know: the JID key that turns a code into a localpart
# lives in the broker, the server deployment's own service that holds it,
# so this asks the broker's internal lookup over HTTP with a bearer token
# and relays the answer. Nothing is stored here.
#
# What it exposes on the wire, all standard: disco#info (identity
# directory/user, features jabber:iq:search, jabber:x:data), disco#items
# (empty), jabber:iq:search get (a form with `isikukood`) and set (an x:data
# result with one row, or none). A submit without the field, with a code
# that is not eleven digits, or over the per-asker rate is `not-acceptable`
# / `resource-constraint`; a broker that does not answer is
# `remote-server-timeout`.
#
# Options (backend's -directory dict): domain, host, port, secret, name,
# broker (the base URL), token, rate (lookups per asker per minute,
# default 10), domain-rate (per asker's domain, default 30) and global-rate
# (for everyone together, default 100).
package require tacky::core

tacky::type tacky_directory {
    option -owner -default ""
    option -domain -default ""
    option -host -default 127.0.0.1
    option -port -default 5347
    option -secret -default ""
    option -name -default "People by personal code"
    option -broker -default ""
    option -token -default ""
    option -rate -default 10
    option -domain-rate -default 30
    option -global-rate -default 100
    # A command prefix that stands in for the broker: called as
    # {*}$lookup $url $outfile $command, and expected to write the answer to
    # $outfile and run {*}$command TOKEN {status ok code N}. Empty: the
    # backend's transfer object (modules/transfer.tcl, whichever backend it
    # runs: builtin or host).
    option -lookup -default ""
    # Where the broker's answers land, one small file per lookup: a transfer
    # writes bodies to files, never to memory.
    option -spool -default ""

    component conn

    # jid:<asker bare JID>, domain:<its domain> and * -> the lookup times
    # (ms) in the last minute; a key with none left is removed.
    variable Asked -array {}
    variable LastPrune 0
    variable Counter 0

    typevariable NS_DISCO_INFO http://jabber.org/protocol/disco#info
    typevariable NS_DISCO_ITEMS http://jabber.org/protocol/disco#items
    typevariable NS_SEARCH jabber:iq:search
    typevariable NS_DATA jabber:x:data
    typevariable FIELD isikukood

    constructor {args} {
        $self configurelist $args
        if {$options(-spool) eq ""} {
            set options(-spool) [file tempdir tacky-directory]
        }
        file mkdir $options(-spool)
        install conn using conn $self.conn -mode component \
            -host $options(-domain) -connect-host $options(-host) -port $options(-port) \
            -password $options(-secret) -autoreconnect 1 \
            -onready [mymethod OnReady] -onstanza [mymethod OnStanza] \
            -ondisconnect [mymethod OnDisconnect]
    }
    destructor { catch {$conn close} }

    method start {} { $conn connect }
    method connected {} { $conn isReady }

    method OnReady {resumed} { jlog inform "directory $options(-domain): component ready" }
    method OnDisconnect {msg} { jlog warn "directory $options(-domain): $msg" }

    method Write {stanza} { $conn write $stanza }

    method OnStanza {stanza} {
        if {[dict get $stanza tag] ne "iq"} return
        lassign [xsearch $stanza -get {@type @from}] itype from
        if {$itype ni {get set}} return
        set payload [xsearch $stanza 0 -get node]
        if {$payload eq ""} { $self Error $stanza modify bad-request; return }
        switch -- [dict get $payload ns]/[dict get $payload tag]/$itype {
            http://jabber.org/protocol/disco#info/query/get { $self DiscoInfo $stanza $payload }
            http://jabber.org/protocol/disco#items/query/get {
                $self Result $stanza [j query -ns $NS_DISCO_ITEMS]
            }
            jabber:iq:search/query/get { $self Form $stanza }
            jabber:iq:search/query/set { $self Search $stanza $payload }
            urn:xmpp:ping/ping/get { $self Result $stanza "" }
            default { $self Error $stanza cancel service-unavailable }
        }
    }

    method Result {stanza payload} {
        lassign [xsearch $stanza -get {@from @to @id}] from to id
        $self Write [j iq -type result -id $id -from $to -to $from {
            if {$payload ne ""} { j #as-is $payload }
        }]
    }

    method Error {stanza etype condition {text ""}} {
        lassign [xsearch $stanza -get {@from @to @id}] from to id
        $self Write [j iq -type error -id $id -from $to -to $from {
            j error -type $etype {
                j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
                if {$text ne ""} { j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text }
            }
        }]
    }

    method DiscoInfo {stanza payload} {
        if {[xsearch $payload -get @node] ne ""} { $self Error $stanza cancel item-not-found; return }
        set name $options(-name)
        $self Result $stanza [j query -ns $NS_DISCO_INFO {
            j identity -category directory -type user -name $name
            foreach f [list $NS_DISCO_INFO $NS_DISCO_ITEMS $NS_SEARCH $NS_DATA urn:xmpp:ping] {
                j feature -var $f
            }
        }]
    }

    # The form: one field, and the instructions say what it is.
    method Form {stanza} {
        $self Result $stanza [j query -ns $NS_SEARCH {
            j instructions -body "Enter a person's Estonian personal code (isikukood) to find their account."
            j x -ns $NS_DATA -type form {
                j title -body "Find by personal code"
                j field -var FORM_TYPE -type hidden { j value -body $NS_SEARCH }
                j field -var $FIELD -type text-single -label "Personal code" { j required }
            }
        }]
    }

    # One asker gets -rate lookups a minute, its domain -domain-rate and
    # everyone together -global-rate: the answer is an oracle over a small,
    # structured space, so nobody may run through it - not from many
    # accounts, nor from a federated domain minting them.  A refused lookup
    # counts against nothing.
    method Allowed {from {now ""}} {
        if {![jid valid $from]} { return 0 }
        set asker [jid norm [jid bare $from]]
        if {$now eq ""} { set now [tacky::clock milliseconds] }
        $self Prune $now
        set limits [list jid:$asker $options(-rate) \
            domain:[jid domain $asker] $options(-domain-rate) \
            * $options(-global-rate)]
        foreach {key limit} $limits {
            if {[llength [$self Recent $key $now]] >= $limit} { return 0 }
        }
        foreach {key limit} $limits { lappend Asked($key) $now }
        return 1
    }

    # The times under $key still inside the minute; the key goes when none is.
    method Recent {key now} {
        if {![info exists Asked($key)]} { return {} }
        set recent {}
        foreach t $Asked($key) { if {$now - $t < 60000} { lappend recent $t } }
        if {[llength $recent]} { set Asked($key) $recent } else { unset Asked($key) }
        return $recent
    }

    # Once a minute, every key: an asker who never comes back is dropped too.
    method Prune {now} {
        if {$now - $LastPrune < 60000} return
        set LastPrune $now
        foreach key [array names Asked] { $self Recent $key $now }
    }

    method Search {stanza payload} {
        set from [xsearch $stanza -get @from]
        set code ""
        set x [xsearch $payload x -ns $NS_DATA -get node]
        if {$x ne ""} {
            xsearch $x field -script f {
                if {[xsearch $f -get @var] eq $FIELD} { set code [xsearch $f value -get body] }
            }
        } else {
            # A client without data forms may put the field as a child.
            set code [xsearch $payload $FIELD -get body]
        }
        set code [string map {" " ""} [string trim $code]]
        regsub -nocase {^EE} $code {} code
        if {![regexp {^\d{11}$} $code]} {
            $self Error $stanza modify not-acceptable "A personal code is eleven digits"
            return
        }
        if {![$self Allowed $from]} {
            $self Error $stanza wait resource-constraint "Too many lookups; wait a minute"
            return
        }
        if {$options(-broker) eq ""} {
            $self Error $stanza cancel service-unavailable "No lookup service configured"
            return
        }
        set out [file join $options(-spool) [incr Counter].json]
        set url "[string trimright $options(-broker) /]/internal/v1/lookup?personal_code=$code"
        if {[catch {
            $self Ask $url $out [mymethod OnAnswer $stanza $out]
        } err]} {
            jlog warn "directory: lookup failed to start: $err"
            $self Error $stanza wait remote-server-timeout
        }
    }

    # The HTTP call, on its own so a test can stand in for the broker.
    method Ask {url out command} {
        if {$options(-lookup) ne ""} {
            {*}$options(-lookup) $url $out $command
            return
        }
        $options(-owner) transfer request -method GET -url $url -file $out \
            -timeout 10000 -headers [list Authorization "Bearer $options(-token)"] \
            -command $command
    }

    method OnAnswer {stanza out token result} {
        set body ""
        catch {
            set fh [open $out rb]
            set body [read $fh]
            close $fh
        }
        catch {file delete -- $out}
        set st [dict get $result status]
        set code [expr {[dict exists $result code] ? [dict get $result code] : 0}]
        # A completed exchange is status ok with the code beside it, and
        # only code 0 means nothing completed; the broker's 404 is an answer
        # (nobody with that code), not a fault.
        if {$st ne "ok" && $code == 0} {
            jlog warn "directory: broker unreachable: [expr {[dict exists $result error] ? [dict get $result error] : $st}]"
            $self Error $stanza wait remote-server-timeout
            return
        }
        set jid ""
        if {$code == 200} {
            catch { set jid [dict get [::tacky::core::json::parse $body] jid] }
        } elseif {$code != 404} {
            jlog warn "directory: broker answered $code"
            $self Error $stanza cancel internal-server-error
            return
        }
        $self Result $stanza [j query -ns $NS_SEARCH {
            j x -ns $NS_DATA -type result {
                j field -var FORM_TYPE -type hidden { j value -body $NS_SEARCH }
                j reported {
                    j field -var jid -type jid-single -label "Jabber ID"
                }
                if {$jid ne ""} {
                    j item {
                        j field -var jid { j value -body $jid }
                    }
                }
            }
        }]
    }
}
