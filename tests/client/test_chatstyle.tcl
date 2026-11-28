# Tests for a chat's style (chatsync.tcl set_style / clear_style / style /
# styles, since 1.3.0; docs/protocol/chatstyle-0.md): the wallpaper, the
# accent, dim and blur set, merged, cleared and listed, the account's
# default under no -jid, Chat.style on the row; the refusals in words
# (values, a picture's type and size, the 500 chats, the item that must
# fit a stanza); the list published to https://ns.another.im/chatstyle/0 sealed and
# signed, a newer list from another own device applied and told
# (<ChatStyles>), an older one not; the picture encrypted to the personal
# storage, its key only in the sealed item, fetched back, checked against
# its hash and decrypted; a url on another host ignored; no personal
# storage said in words with the rest of the style kept; and nothing read
# or written without an OMEMO identity.
#
# The HTTP side runs on the host transfer backend: each PUT and GET is a
# file <Transfer> event this suite answers from a store of its own.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_STYLE https://ns.another.im/chatstyle/0
set ::png8 [binary decode base64 iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR42mM4ISf3Hx9mGBkKAFNGgMEu7XQKAAAAAElFTkSuQmCC]

proc cs_log {record} { lappend ::cs_log [dict get $record -text] }
proc cs_logged {pattern} { llength [lsearch -all -glob $::cs_log $pattern] }

set cs_env [tacky_env -mock conn -account $acc -capture-emit 1 \
    -backend-args {-transfer host} -extra-setup {
    set ::cs_log {}
    set ::cs_savedLogproc [jlog cget -logproc]
    set ::cs_savedLevel [jlog cget -defaultlevel]
    jlog configure -logproc cs_log -defaultlevel debug
    set ::cs_http {}
    set ::cs_seen {}
    set ::cs_answers {}
    set ::cs_dir [file join [temporaryDirectory] chatstyle-[pid]]
    file mkdir $::cs_dir
} -extra-cleanup {
    jlog configure -logproc $::cs_savedLogproc -defaultlevel $::cs_savedLevel
    ::drafts_h::cleanup
    file delete -force $::cs_dir
    unset -nocomplain ::cs_log ::cs_savedLogproc ::cs_savedLevel ::cs_http ::cs_seen \
        ::cs_answers ::cs_dir ::cs_reply ::cs_err
}]

proc cs_roster {args} {
    foreach jid $args {
        $::_client roster StoreItem [j item -jid $jid -name $jid -subscription both]
    }
}

proc cs_row {jid} {
    foreach e [$::_client chatlist get] {
        if {[dict get $e jid] eq $jid} { return $e }
    }
    return ""
}

proc cs_row_style {jid} { dict getdef [cs_row $jid] style NONE }

proc cs_ts {} { $::_client setting get -key chatsync_styles_ts }

proc cs_stored {} { ::drafts_srv item $::acc $::NS_STYLE current }

# The stored list as device $o opens it, parsed.
proc cs_opened {o} {
    ::tacky::core::xml::parse [::drafts_h::open $::NS_STYLE [cs_stored] $o]
}

# {jid attrs...} per <chat/> of a parsed list; the image as its own list.
proc cs_chats {node} {
    lmap c [dict get $node children] {
        set out [list [xsearch $c -get @jid]]
        foreach k {wallpaper accent dim blur color label publish look} {
            set v [xsearch $c -get @$k]
            if {$v ne ""} { lappend out $k=$v }
        }
        set img [lindex [xsearch $c image] 0]
        if {$img ne ""} { lappend out image=[xsearch $img -get @type] }
        set out
    }
}

set NS_PUBLISH https://ns.another.im/style-publish/0

# The publish flag's item as device $o opens it: its `on`, NONE for no item.
proc cs_flag_sent {o} {
    set item [::drafts_srv item $::acc $::NS_PUBLISH current]
    if {$item eq ""} { return NONE }
    xsearch [::tacky::core::xml::parse [::drafts_h::open $::NS_PUBLISH $item $o]] -get @on
}

proc cs_flag_ts {} { $::_client setting get -key chatsync_style_publish_ts }

# The flag another own device $o sealed at $ts, as its PEP event.
proc cs_flag_event {o ts on} {
    set xml [::tacky::core::xml::write [j publish -ns $::NS_PUBLISH -on $on]]
    ::drafts_h::event $::_client $::acc $::NS_PUBLISH current \
        [::drafts_h::pteFromOther $::_client $o $::NS_PUBLISH current $ts $xml]
}

proc cs_flag_publishes {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] eq $::NS_PUBLISH} { incr n }
    }
    return $n
}

proc cs_from_other {o ts xml} {
    ::drafts_h::pteFromOther $::_client $o $::NS_STYLE current $ts $xml
}

proc cs_event {payload} {
    ::drafts_h::event $::_client $::acc $::NS_STYLE current $payload
}

proc cs_publishes {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] eq $::NS_STYLE} { incr n }
    }
    return $n
}

proc cs_on_wire {text} {
    foreach st [$::_client conn get_written] {
        if {[string first $text [::tacky::core::xml::write $st]] >= 0} { return 1 }
    }
    return 0
}

# The emitted chats <ChatStyles> events, each as its -styles.
proc cs_told {} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq "chats" && [lindex $e 1] eq "<ChatStyles>"} {
            lappend out [dict get [lrange $e 2 end] -styles]
        }
    }
    return $out
}

# The other own device 777, verified here (the list is read under the
# `verified` signer rule), and this client up with its identity.
proc cs_up {{other 1}} {
    set o ""
    if {$other} {
        set o [::drafts_h::other $::acc 777]
        ::drafts_h::publishKey $::acc $o
    }
    ::drafts_h::up $::_client $::acc laptop
    if {$other} {
        ::drafts_h::verify $::_client $::acc $o
        ::drafts_h::settle $::acc
    }
    return $o
}

# The account domain's services as discovery found them: an upload service
# and, unless $storage is 0, a personal storage beside it.
proc cs_services {{storage 1}} {
    $::_client file DiscoverService [list apply {{s} {}}]
    $::_client file OnDiscoItems [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#items {
            j item -jid upload.example.com
            if {$storage} { j item -jid storage.example.com }
        }
    }]
    $::_client file OnDiscoInfo upload.example.com \
        [expr {$storage ? {storage.example.com} : {}}] [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#info {
            j feature -var urn:xmpp:http:upload:0
        }
    }]
    if {$storage} {
        $::_client file OnDiscoInfo storage.example.com {} [j iq -type result {
            j query -ns http://jabber.org/protocol/disco#info {
                j feature -var urn:xmpp:http:upload:0
                j feature -var https://ns.another.im/storage/0
            }
        }]
    }
}

# Answer what is outstanding until nothing moves: every slot request
# (the GET and PUT url on the service it was asked of, or an error when
# $refuse names that service), every keep, and every file <Transfer> (a
# PUT kept in ::cs_http, a GET served from it). The PEP side through the
# drafts harness's fake server.
proc cs_pump {{refuse ""}} {
    for {set round 0} {$round < 40} {incr round} {
        set moved 0
        foreach st [$::_client conn get_written] {
            set id [xsearch $st -get @id]
            if {$id eq "" || [dict exists $::cs_answers $id]} continue
            set to [xsearch $st -get @to]
            set name [xsearch $st request -ns urn:xmpp:http:upload:0 -get @filename]
            if {$name ne ""} {
                dict set ::cs_answers $id 1
                set moved 1
                if {$to eq $refuse} {
                    $::_client conn feed [j iq -type error -id $id -from $to {
                        j error -type wait { j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                    }]
                    continue
                }
                set url https://$to/f/$id/$name
                $::_client conn feed [j iq -type result -id $id -from $to {
                    j slot -ns urn:xmpp:http:upload:0 {
                        j put -url $url
                        j get -url $url
                    }
                }]
                continue
            }
            if {[xsearch $st command -ns http://jabber.org/protocol/commands -get @node] eq "keep"} {
                dict set ::cs_answers $id 1
                set moved 1
                set src [xsearch $st command x field value -get body]
                set dst https://storage.example.com/kept/[file tail $src]
                if {[dict exists $::cs_http $src]} { dict set ::cs_http $dst [dict get $::cs_http $src] }
                $::_client conn feed [j iq -type result -id $id -from storage.example.com {
                    j command -ns http://jabber.org/protocol/commands -node keep -status completed {
                        j x -ns jabber:x:data -type result {
                            j field -var url { j value -body $dst }
                        }
                    }
                }]
            }
        }
        foreach e $::_emitted {
            if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Transfer>"} continue
            set ev [lrange $e 2 end]
            set tok [dict get $ev -id]
            if {[dict exists $::cs_seen $tok]} continue
            dict set ::cs_seen $tok 1
            set moved 1
            set url [dict get $ev -url]
            if {[dict get $ev -method] eq "PUT"} {
                set f [open [dict get $ev -path] rb]
                dict set ::cs_http $url [read $f]
                close $f
                tacky file transfer_done -id $tok -status 201 -error ""
            } elseif {[dict exists $::cs_http $url]} {
                set f [open [dict get $ev -path] wb]
                puts -nonewline $f [dict get $::cs_http $url]
                close $f
                tacky file transfer_done -id $tok -status 200 -error ""
            } else {
                tacky file transfer_done -id $tok -status 404 -error ""
            }
        }
        if {[info commands ::drafts_srv] ne ""} {
            if {[::drafts_srv answer ::drafts_probe_c $::acc]} { set moved 1 }
        }
        update
        if {!$moved} {
            update
            after 5 {set ::cs_tick 1}
            vwait ::cs_tick
            if {$round > 3} break
        }
    }
}

# A picture file under the suite's dir: the 8x8 PNG, or $bytes.
proc cs_picture {name {bytes ""}} {
    if {$bytes eq ""} { set bytes $::png8 }
    set path [file join $::cs_dir $name]
    set f [open $path wb]
    puts -nonewline $f $bytes
    close $f
    return $path
}

proc cs_set {args} {
    set ::cs_reply NONE
    set ::cs_err NONE
    $::_client chats set_style {*}$args \
        -command [list apply {{r} {set ::cs_reply $r}}] \
        -onerror [list apply {{e} {set ::cs_err $e}}]
}

proc cs_sha {bytes} {
    return sha-256:[binary encode base64 [hash_digest sha-256 $bytes]]
}

# -- set, clear, list ---------------------------------------------------------

test chatstyle-set-and-list {set_style keeps a chat's wallpaper and accent (the accent lower-cased), the account's default under no -jid; style and styles answer them, the default first; the chat's row carries its own as style, a chat with none no style} \
    {*}$cs_env -body {
        cs_roster alice@example.com bob@example.com
        set one [$::_client chats set_style -jid alice@example.com -wallpaper plain -accent #7FB3D5]
        $::_client chats set_style -wallpaper pattern
        $::_client chats set_style -jid room@rooms.example.com?join -accent auto -dim 0.2
        list $one [$::_client chats style -jid alice@example.com] [$::_client chats style] \
            [$::_client chats styles] [cs_row_style alice@example.com] [cs_row_style bob@example.com] \
            [$::_client chats style -jid bob@example.com]
    } -result {{wallpaper plain accent #7fb3d5} {wallpaper plain accent #7fb3d5} {wallpaper pattern} {{jid {} wallpaper pattern} {jid alice@example.com wallpaper plain accent #7fb3d5} {jid room@rooms.example.com?join accent auto dim 0.2}} {wallpaper plain accent #7fb3d5} NONE {}}

test chatstyle-merge-and-clear {the options given change and the others stay; an empty accent, dim or blur drops it; clear_style takes the chat's style away and re-emits its row; clearing what has none changes nothing} \
    {*}$cs_env -body {
        cs_roster alice@example.com
        $::_client chats set_style -jid alice@example.com -accent #abc -dim 0.5
        $::_client chats set_style -jid alice@example.com -blur 1 -wallpaper none
        set merged [$::_client chats style -jid alice@example.com]
        $::_client chats set_style -jid alice@example.com -accent "" -dim ""
        set dropped [$::_client chats style -jid alice@example.com]
        set ::_emitted {}
        $::_client chats clear_style -jid alice@example.com
        set rows [llength [lsearch -all -index 1 $::_emitted <Item>]]
        set ts [cs_ts]
        $::_client chats clear_style -jid alice@example.com
        $::_client chats clear_style
        list $merged $dropped [$::_client chats style -jid alice@example.com] \
            [cs_row_style alice@example.com] $rows [expr {[cs_ts] == $ts}] [$::_client chats styles]
    } -result {{wallpaper none accent #abc dim 0.5 blur 1} {wallpaper none blur 1} {} NONE 1 1 {}}

test chatstyle-refusals {a wallpaper, accent, dim or blur out of its values, a picture with another wallpaper, the wallpaper image with no picture, and a jid that is no chat are refused in words, nothing kept} \
    {*}$cs_env -body {
        set out {}
        foreach call {
            {-jid alice@example.com -wallpaper tiles}
            {-jid alice@example.com -accent red}
            {-jid alice@example.com -accent #12345}
            {-jid alice@example.com -dim 2}
            {-jid alice@example.com -blur -0.1}
            {-jid alice@example.com -wallpaper image}
            {-jid https://ns.another.im/chatstyle/0 -accent #fff}
        } {
            catch {$::_client chats set_style {*}$call} e
            lappend out $e
        }
        set pic [cs_picture p.png]
        catch {$::_client chats set_style -jid alice@example.com -wallpaper plain -image $pic} e
        lappend out $e [$::_client chats styles]
    } -result {{the wallpaper is pattern, plain, image or none, not "tiles"} {the accent is a colour as #rrggbb, or auto, not "red"} {the accent is a colour as #rrggbb, or auto, not "#12345"} {dim is a number from 0 to 1, not "2"} {blur is a number from 0 to 1, not "-0.1"} {the wallpaper image needs a picture: give -image PATH} {not a chat: https://ns.another.im/chatstyle/0} {a picture (-image) goes with the wallpaper image, not plain} {}}

test chatstyle-picture-refusals {a picture that is no JPEG, PNG or WebP by its own bytes, one over 4 MiB, an empty one and a missing one are refused in words before anything goes up} \
    {*}$cs_env -body {
        set out {}
        set gif [cs_picture a.png "GIF89a\x08\x00\x08\x00rest"]
        set big [cs_picture big.png [string range $::png8 0 23][string repeat x 4194304]]
        set empty [cs_picture empty.png "\x00"]
        close [open $empty w]
        foreach p [list $gif $big $empty [file join $::cs_dir gone.png]] {
            catch {$::_client chats set_style -jid alice@example.com -image $p} e
            lappend out $e
        }
        lappend out [$::_client chats styles] [llength [lsearch -all -index 1 $::_emitted <Transfer>]]
    } -result {{the picture is not a JPEG, PNG or WebP image: a.png} {the picture is 4194328 bytes, at most 4194304 (4 MiB): scale it down first} {the picture is empty: empty.png} {the picture is not a readable file: gone.png} {} 0}

test chatstyle-bounds {500 chats may have a style of their own and the 501st is refused in words, a change of one of the 500 still taken; a list whose item would not fit a stanza is refused in words} \
    {*}$cs_env -body {
        for {set i 0} {$i < 500} {incr i} {
            $::_client chats set_style -jid c$i@example.com -wallpaper plain
        }
        set r [catch {$::_client chats set_style -jid c500@example.com -wallpaper plain} e]
        $::_client chats set_style -jid c7@example.com -wallpaper none
        $::_client chats set_style -wallpaper pattern
        set n [llength [$::_client chats styles]]
        set c7 [dict get [$::_client chats style -jid c7@example.com] wallpaper]
        for {set i 0} {$i < 500} {incr i} { $::_client chats clear_style -jid c$i@example.com }
        set long [string repeat x 1000]
        set r2 ""
        for {set i 0} {$i < 200} {incr i} {
            if {[catch {$::_client chats set_style -jid $long$i@example.com -accent #fff -wallpaper plain} e2]} {
                set r2 $e2
                break
            }
        }
        list $r $e $c7 $n \
            [regexp {^the chat styles would not fit one item \(\d+ bytes, at most 131072\)$} $r2] \
            [expr {$i > 100 && $i < 200}]
    } -result {1 {at most 500 chats have a style of their own: clear one first} none 501 1 1}

# -- the sync -----------------------------------------------------------------

test chatstyle-published-sealed {a style goes to the node as one private item sealed to this device and a trusted own device and signed, stamped as the list here, the chats by JID and the default last; a call that changes nothing publishes nothing} \
    {*}$cs_env -body {
        set other [cs_up]
        $::_client conn clear
        $::_client chats set_style -jid bob@example.com -wallpaper plain -accent #fff
        $::_client chats set_style -wallpaper pattern
        $::_client chats set_style -jid alice@example.com -dim 0.3
        ::drafts_h::settle $acc
        set item [cs_stored]
        set node [cs_opened $other]
        set facts [list [dict get [::drafts_h::inner $item] ns] [dict get $node tag] [dict get $node ns] \
            [cs_chats $node] [expr {[::drafts_h::stamp $item] == [cs_ts]}] [cs_on_wire #fff]]
        $::_client conn clear
        $::_client chats set_style -jid bob@example.com -accent #FFF
        ::drafts_h::settle $acc
        lappend facts [cs_publishes]
    } -result {https://ns.another.im/sealed/1 styles https://ns.another.im/chatstyle/0 {{alice@example.com dim=0.3} {bob@example.com wallpaper=plain accent=#fff} {{} wallpaper=pattern}} 1 0 0}

test chatstyle-newer-list-applied {a newer list another own device sealed and signed replaces the styles here, takes its stamp, re-emits the rows whose style moved, says the list as <ChatStyles>, and is not published back; an entry that is no chat, a repeated one and an attribute out of bounds are left out} \
    {*}$cs_env -body {
        set other [cs_up]
        cs_roster alice@example.com bob@example.com cy@example.com
        $::_client chats set_style -jid alice@example.com -wallpaper plain
        $::_client chats set_style -jid cy@example.com -accent #000
        ::drafts_h::settle $acc
        $::_client conn clear
        set ::_emitted {}
        set ts [expr {[cs_ts] + 5000000}]
        set xml [::tacky::core::xml::write [j styles -ns $NS_STYLE {
            j chat -jid bob@example.com -wallpaper pattern -accent #ABCDEF -dim 0.4
            j chat -jid bob@example.com -wallpaper none
            j chat -jid cy@example.com -accent #000
            j chat -jid urn:x:y -wallpaper plain
            j chat -jid "not a jid" -wallpaper plain
            j chat -jid dee@example.com -wallpaper tiles -accent red -dim 9 -blur 0.5 {
                j image -url https://storage.example.com/f/1/w.png -type image/png -size 10 -hash x
            }
            j chat -wallpaper plain
        }]]
        cs_event [cs_from_other $other $ts $xml]
        ::drafts_h::settle $acc
        set rows [lsort [lmap e [lsearch -all -inline -index 1 $::_emitted <Item>] {dict get [lrange $e 2 end] -jid}]]
        list [$::_client chats styles] [expr {[cs_ts] == $ts}] $rows [llength [cs_told]] \
            [expr {[lindex [cs_told] 0] eq [$::_client chats styles]}] [cs_publishes]
    } -result {{{jid {} wallpaper plain} {jid bob@example.com wallpaper pattern accent #abcdef dim 0.4} {jid cy@example.com accent #000} {jid dee@example.com blur 0.5}} 1 {alice@example.com bob@example.com} 1 1 0}

test chatstyle-account-colour {the account's default keeps the account's colour (how the user tells their accounts apart): set lower-cased, merged, dropped by empty, refused on a chat or when no colour} \
    {*}$cs_env -body {
        cs_roster alice@example.com
        $::_client chats set_style -color #C9A0DC -accent #abc
        set one [$::_client chats style]
        $::_client chats set_style -wallpaper plain
        set two [$::_client chats style]
        $::_client chats set_style -color ""
        set three [$::_client chats style]
        set errs {}
        foreach call {{-jid alice@example.com -color #fff} {-color red}} {
            lappend errs [catch {$::_client chats set_style {*}$call}]
        }
        list $one $two $three $errs [$::_client chats style -jid alice@example.com]
    } -result {{accent #abc color #c9a0dc} {wallpaper plain accent #abc color #c9a0dc} {wallpaper plain accent #abc} {1 1} {}}

test chatstyle-account-colour-synced {the colour goes to the node on the default entry and comes back from another device's list; on a chat's entry it is left out} \
    {*}$cs_env -body {
        set other [cs_up]
        cs_roster bob@example.com
        $::_client chats set_style -color #123
        ::drafts_h::settle $acc
        set sent [cs_chats [cs_opened $other]]
        $::_client conn clear
        set ts [expr {[cs_ts] + 5000000}]
        set xml [::tacky::core::xml::write [j styles -ns $NS_STYLE {
            j chat -jid bob@example.com -wallpaper plain -color #fff
            j chat -color #ABCDEF -accent #000
        }]]
        cs_event [cs_from_other $other $ts $xml]
        ::drafts_h::settle $acc
        list $sent [$::_client chats styles]
    } -result {{{{} color=#123}} {{jid {} accent #000 color #abcdef} {jid bob@example.com wallpaper plain}}}

test chatstyle-account-label {the account's default keeps the account's name among the user's accounts: one line, trimmed, merged, dropped by empty, refused on a chat or past 64 characters} \
    {*}$cs_env -body {
        cs_roster alice@example.com
        $::_client chats set_style -label "  Work\t \nphone " -color #123
        set one [$::_client chats style]
        $::_client chats set_style -label Работа
        set two [$::_client chats style]
        $::_client chats set_style -label ""
        set three [$::_client chats style]
        set errs {}
        foreach call [list {-jid alice@example.com -label Me} [list -label [string repeat x 65]]] {
            lappend errs [catch {$::_client chats set_style {*}$call}]
        }
        $::_client chats set_style -label [string repeat ж 64]
        list $one $two $three $errs [$::_client chats style -jid alice@example.com] [string length [dict get [$::_client chats style] label]]
    } -result {{color #123 label {Work phone}} {color #123 label Работа} {color #123} {1 1} {} 64}

test chatstyle-account-label-synced {the label goes to the node on the default entry and comes back from another device's list; on a chat's entry or past 64 characters it is left out} \
    {*}$cs_env -body {
        set other [cs_up]
        cs_roster bob@example.com
        $::_client chats set_style -label Home
        ::drafts_h::settle $acc
        set sent [cs_chats [cs_opened $other]]
        $::_client conn clear
        set ts [expr {[cs_ts] + 5000000}]
        set xml [::tacky::core::xml::write [j styles -ns $NS_STYLE {
            j chat -jid bob@example.com -wallpaper plain -label Bob
            j chat -label " Office " -accent #000
        }]]
        cs_event [cs_from_other $other $ts $xml]
        ::drafts_h::settle $acc
        set got [$::_client chats styles]
        set ts [expr {$ts + 5000000}]
        set xml [::tacky::core::xml::write [j styles -ns $NS_STYLE [list j chat -label [string repeat y 65]]]]
        cs_event [cs_from_other $other $ts $xml]
        ::drafts_h::settle $acc
        list $sent $got [$::_client chats styles]
    } -result {{{{} label=Home}} {{jid {} accent #000 label Office} {jid bob@example.com wallpaper plain}} {}}

test chatstyle-account-publish {the account's default shows the publish flag beside its accent and background: 1 sets it, 0 or empty drops it, refused on a chat and when no boolean; the flag goes to its own node, not into the chat styles list, a flip alone sends no list, and no profile style is published} \
    {*}$cs_env -body {
        set other [cs_up]
        cs_roster alice@example.com
        $::_client chats set_style -color #f5a9d0 -wallpaper plain -publish 1
        ::drafts_h::settle $acc
        set one [$::_client chats style]
        set sent [cs_chats [cs_opened $other]]
        set flag [cs_flag_sent $other]
        set profile [cs_on_wire https://ns.another.im/profile-style/0]
        $::_client conn clear
        $::_client chats set_style -publish 0
        ::drafts_h::settle $acc
        lappend flag [cs_flag_sent $other] [cs_publishes] [cs_flag_publishes]
        set two [$::_client chats style]
        $::_client chats set_style -publish 1
        $::_client chats set_style -publish ""
        set three [$::_client chats style]
        set errs {}
        foreach call {{-jid alice@example.com -publish 1} {-publish maybe}} {
            catch {$::_client chats set_style {*}$call} e
            lappend errs $e
        }
        list $one $sent $flag $profile $two $three $errs [$::_client chats style -jid alice@example.com]
    } -result {{wallpaper plain color #f5a9d0 publish 1} {{{} wallpaper=plain color=#f5a9d0}} {1 0 0 1} 0 {wallpaper plain color #f5a9d0} {wallpaper plain color #f5a9d0} {{publish is the account's, not a chat's: give no -jid} {publish is 0 or 1, not "maybe"}} {}}

test chatstyle-publish-own-default {the flag on with no default style: the default shows publish alone, first in styles; clearing the default leaves the flag} \
    {*}$cs_env -body {
        cs_roster bob@example.com
        $::_client chats set_style -jid bob@example.com -wallpaper plain
        $::_client chats set_style -publish 1
        set one [list [$::_client chats style] [$::_client chats styles]]
        $::_client chats set_style -color #123
        $::_client chats clear_style
        list $one [$::_client chats style]
    } -result {{{publish 1} {{jid {} publish 1} {jid bob@example.com wallpaper plain}}} {publish 1}}

test chatstyle-publish-race-a {R15-4 scenario A: the flag turned on here stays on when an offline device's newer chat styles list (an unrelated edit, no flag) comes in, and its stale flag item (older, off) is ignored} \
    {*}$cs_env -body {
        set other [cs_up]
        cs_roster bob@example.com
        $::_client chats set_style -publish 1
        ::drafts_h::settle $acc
        set t1 [cs_flag_ts]
        $::_client conn clear
        set ::_emitted {}
        set xml [::tacky::core::xml::write [j styles -ns $NS_STYLE {
            j chat -jid bob@example.com -wallpaper none
        }]]
        cs_event [cs_from_other $other [expr {$t1 + 5000000}] $xml]
        cs_flag_event $other [expr {$t1 - 5000000}] 0
        ::drafts_h::settle $acc
        list [$::_client chats style] [$::_client chats style -jid bob@example.com] \
            [expr {[cs_flag_ts] == $t1}] [cs_flag_publishes] [cs_publishes]
    } -result {{publish 1} {wallpaper none} 1 0 0}

test chatstyle-publish-race-b {R15-4 scenario B: the flag turned off here stays off when a stale device's newer list still carrying publish='1' comes in, and its stale flag item (older, on) is ignored} \
    {*}$cs_env -body {
        set other [cs_up]
        cs_roster bob@example.com
        $::_client chats set_style -publish 1
        $::_client chats set_style -publish 0
        ::drafts_h::settle $acc
        set t1 [cs_flag_ts]
        set xml [::tacky::core::xml::write [j styles -ns $NS_STYLE {
            j chat -jid bob@example.com -accent #000
            j chat -color #123 -publish 1
        }]]
        cs_event [cs_from_other $other [expr {$t1 + 5000000}] $xml]
        cs_flag_event $other [expr {$t1 - 1}] 1
        ::drafts_h::settle $acc
        list [$::_client chats style] [expr {[cs_flag_ts] == $t1}] [cs_flag_sent $other]
    } -result {{color #123} 1 0}

test chatstyle-publish-newer-flag {a newer flag from another own device is taken with its stamp and says the styles again (<ChatStyles>); the same flag again says nothing; nothing goes back up} \
    {*}$cs_env -body {
        set other [cs_up]
        $::_client chats set_style -color #123
        ::drafts_h::settle $acc
        $::_client conn clear
        set ::_emitted {}
        set ts [expr {[tacky::clock microseconds] + 5000000}]
        cs_flag_event $other $ts 1
        ::drafts_h::settle $acc
        set one [list [$::_client chats style] [expr {[cs_flag_ts] == $ts}] [cs_told]]
        cs_flag_event $other [expr {$ts + 1}] 1
        cs_flag_event $other [expr {$ts + 2}] 0
        ::drafts_h::settle $acc
        list $one [$::_client chats style] [llength [cs_told]] [cs_flag_publishes] [cs_publishes]
    } -result {{{color #123 publish 1} 1 {{{jid {} color #123 publish 1}}}} {color #123} 2 0 0}

test chatstyle-publish-migrated-from-list {a dev build's list with publish='1' on the default, while no flag of its own is here: taken once as the flag, with a stamp older than any explicit flip, which goes up to its own node; an explicit flag then wins, and a later list's publish='1' moves nothing} \
    {*}$cs_env -body {
        set other [cs_up]
        $::_client conn clear
        set ts [expr {[tacky::clock microseconds] + 5000000}]
        set xml [::tacky::core::xml::write [j styles -ns $NS_STYLE { j chat -color #123 -publish 1 }]]
        cs_event [cs_from_other $other $ts $xml]
        ::drafts_h::settle $acc
        set one [list [$::_client chats style] [cs_flag_ts] [cs_flag_sent $other]]
        cs_flag_event $other 2 0
        ::drafts_h::settle $acc
        set xml [::tacky::core::xml::write [j styles -ns $NS_STYLE { j chat -color #456 -publish 1 }]]
        cs_event [cs_from_other $other [expr {$ts + 1}] $xml]
        ::drafts_h::settle $acc
        list $one [$::_client chats style] [cs_flag_ts]
    } -result {{{color #123 publish 1} 1 1} {color #456} 2}

test chatstyle-publish-migrated-from-store {a store whose default entry still holds publish (a dev build's): read once as the flag with the old stamp, the entry no longer carrying it and its list's stamp kept; a flag already kept is not overwritten} \
    {*}$cs_env -body {
        $::_client setting set -key chatsync_styles -value [dict create "" {color #123 publish 1} bob@example.com {wallpaper plain}]
        $::_client setting set -key chatsync_styles_ts -value 42
        $::_client chatsync Load
        set one [list [$::_client chats style] [$::_client setting get -key chatsync_styles] [cs_flag_ts] [cs_ts]]
        $::_client chats set_style -publish 0
        $::_client setting set -key chatsync_styles -value [dict create "" {publish 1}]
        $::_client chatsync Load
        list $one [$::_client chats style] [$::_client setting get -key chatsync_styles]
    } -result {{{color #123 publish 1} {{} {color #123} bob@example.com {wallpaper plain}} 1 42} {} {}}

test chatstyle-account-background-picture {the account's default takes a picture as a chat does: its background, up encrypted to the personal storage, the url in the default entry} \
    {*}$cs_env -body {
        set other [cs_up]
        cs_services
        cs_set -image [cs_picture bg.png]
        cs_pump
        ::drafts_h::settle $acc
        set st [$::_client chats style]
        list $::cs_err [dict get $st wallpaper] [dict get $st image type] [cs_chats [cs_opened $other]]
    } -result {NONE image image/png {{{} wallpaper=image image=image/png}}}

test chatstyle-chat-look {a chat keeps its look (theirs, default or own): set, changed, dropped by empty; refused on the account's default, out of its set, and theirs on a room or a room's private chat (default and own taken there)} \
    {*}$cs_env -body {
        cs_roster alice@example.com
        $::_client chats set_style -jid alice@example.com -look own -accent #80CBC4
        set one [$::_client chats style -jid alice@example.com]
        $::_client chats set_style -jid alice@example.com -look default
        set two [$::_client chats style -jid alice@example.com]
        $::_client chats set_style -jid alice@example.com -look ""
        set three [$::_client chats style -jid alice@example.com]
        $::_client chats set_style -jid room@conf.example.com?join -look own
        $::_client chats set_style -jid room@conf.example.com/nick -look default
        set errs {}
        foreach call {{-look own} {-jid alice@example.com -look mine} {-jid room@conf.example.com?join -look theirs} {-jid room@conf.example.com/nick -look theirs}} {
            catch {$::_client chats set_style {*}$call} e
            lappend errs $e
        }
        list $one $two $three [$::_client chats style] [$::_client chats style -jid room@conf.example.com?join] \
            [$::_client chats style -jid room@conf.example.com/nick] $errs
    } -result {{accent #80cbc4 look own} {accent #80cbc4 look default} {accent #80cbc4} {} {look own} {look default} {{look is a chat's, not the account's: give -jid} {the look is theirs, default or own, not "mine"} {a room has no look of its own to take: theirs is for a one-to-one chat} {a room has no look of its own to take: theirs is for a one-to-one chat}}}

test chatstyle-look-only-entry {an entry holding only a look is an entry: kept, on the row, counted in the 500, sealed to the node and read back from another device's list; a look on the default, theirs on a room and a look out of its set are left out on read} \
    {*}$cs_env -body {
        set other [cs_up]
        cs_roster bob@example.com
        $::_client chats set_style -jid bob@example.com -look theirs
        ::drafts_h::settle $acc
        set sent [cs_chats [cs_opened $other]]
        set row [cs_row_style bob@example.com]
        set listed [$::_client chats styles]
        $::_client conn clear
        set ts [expr {[cs_ts] + 5000000}]
        set xml [::tacky::core::xml::write [j styles -ns $NS_STYLE {
            j chat -jid bob@example.com -look default
            j chat -jid cy@example.com -look own -publish 1
            j chat -jid dee@example.com -look sideways
            j chat -jid room@conf.example.com?join -look theirs
            j chat -jid room2@conf.example.com?join -look own
            j chat -look own -color #123 -publish 1
        }]]
        cs_event [cs_from_other $other $ts $xml]
        ::drafts_h::settle $acc
        list $sent $row $listed [$::_client chats styles] [cs_publishes] [llength [cs_told]]
    } -result {{{bob@example.com look=theirs}} {look theirs} {{jid bob@example.com look theirs}} {{jid {} color #123 publish 1} {jid bob@example.com look default} {jid cy@example.com look own} {jid room2@conf.example.com?join look own}} 0 1}

test chatstyle-look-only-counted {an entry holding only a look counts among the 500 chats with a style of their own} \
    {*}$cs_env -body {
        for {set i 0} {$i < 500} {incr i} {
            $::_client chats set_style -jid c$i@example.com -look default
        }
        list [catch {$::_client chats set_style -jid c500@example.com -look own} e] $e \
            [llength [$::_client chats styles]]
    } -result {1 {at most 500 chats have a style of their own: clear one first} 500}

test chatstyle-older-list-ignored {a list stamped no newer than the one here changes nothing and is not told} \
    {*}$cs_env -body {
        set other [cs_up]
        $::_client chats set_style -jid alice@example.com -wallpaper plain
        ::drafts_h::settle $acc
        set ::_emitted {}
        set xml [::tacky::core::xml::write [j styles -ns $NS_STYLE { j chat -jid bob@example.com -wallpaper none }]]
        cs_event [cs_from_other $other [cs_ts] $xml]
        cs_event [cs_from_other $other [expr {[cs_ts] - 1}] $xml]
        list [$::_client chats styles] [cs_told]
    } -result {{{jid alice@example.com wallpaper plain}} {}}

test chatstyle-unverified-device-not-read {a list signed by an own device the user has not verified is not read} \
    {*}$cs_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        set xml [::tacky::core::xml::write [j styles -ns $NS_STYLE { j chat -jid bob@example.com -wallpaper none }]]
        cs_event [cs_from_other $other [expr {[clock microseconds] + 1000000}] $xml]
        ::drafts_h::settle $acc
        list [$::_client chats styles] [cs_told]
    } -result {{} {}}

test chatstyle-read-on-ready {connecting reads the node, and a newer list there is the one here} \
    {*}$cs_env -body {
        set other [cs_up]
        set ts [expr {[clock microseconds] + 60000000}]
        set xml [::tacky::core::xml::write [j styles -ns $NS_STYLE { j chat -wallpaper plain -accent #123 }]]
        ::drafts_srv put $acc $NS_STYLE current [cs_from_other $other $ts $xml]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        list [$::_client chats style] [expr {[cs_ts] == $ts}]
    } -result {{wallpaper plain accent #123} 1}

test chatstyle-no-identity-reads-and-writes-nothing {without an OMEMO identity a style is kept here, nothing is published (said once), and a list another device sealed is not read} \
    {*}$cs_env -body {
        set other [::drafts_h::other $acc 777]
        $::_client conn configure -bound-jid $acc/laptop
        $::_client conn fire_ready 0
        update
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq $NS_STYLE} {
                $::_client conn feed [j iq -type error -id [xsearch $st -get @id] {
                    j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            }
        }
        update
        $::_client conn clear
        $::_client chats set_style -jid alice@example.com -wallpaper plain
        update
        set xml [::tacky::core::xml::write [j styles -ns $NS_STYLE { j chat -jid bob@example.com -wallpaper none }]]
        # Sealed to a device key this client does not have: nothing opens it.
        set me [dict create dev 4242 pub [lindex [tacky::crypto::generate_keypair] 1]]
        set payload [::xmpp::client::pte::wrap $acc https://ns.another.im/sealed/1 \
            [::xmpp::client::pte_seal::seal [list $NS_STYLE current] [expr {[clock microseconds] + 1000000}] $xml \
                [list [list 4242 [dict get $me pub]] [list 777 [dict get $other pub]]] [dict get $other h] https://ns.another.im/sealed/1]]
        cs_event $payload
        update
        list [cs_publishes] [$::_client chats styles] \
            [cs_logged "pte_seal: chat styles stay on this device: no OMEMO identity*"] [cs_told]
    } -result {0 {{jid alice@example.com wallpaper plain}} 1 {}}

# -- the picture --------------------------------------------------------------

test chatstyle-picture-round-trip {a picture goes up encrypted to the personal storage, the url with its key only inside the sealed item; the call answers once it is up; the other device reads type, size, dimensions and the plaintext's hash; and a device given that item fetches the picture back, checks it and decrypts it} \
    {*}$cs_env -body {
        set other [cs_up]
        cs_roster alice@example.com
        cs_services
        $::_client conn clear
        set pic [cs_picture wall.png]
        cs_set -jid alice@example.com -image $pic -accent #102030
        set before $::cs_reply
        cs_pump
        set item [cs_stored]
        set node [cs_opened $other]
        set img [lindex [xsearch [lindex [dict get $node children] 0] image] 0]
        set url [xsearch $img -get @url]
        lassign [aesgcm_parse $url] https iv key
        set put [dict get $::cs_http $https]
        set facts [list $before $::cs_err [string match aesgcm://storage.example.com/* $url] \
            [cs_on_wire [binary encode hex $key]] [cs_on_wire storage.example.com/f/] \
            [xsearch $img -get @type] [xsearch $img -get @size] [xsearch $img -get @width] \
            [xsearch $img -get @height] [expr {[xsearch $img -get @hash] eq [cs_sha $::png8]}] \
            [expr {$put ne $::png8 && [string length $put] == [string length $::png8] + 16}] \
            [dict get $::cs_reply wallpaper] [dict get $::cs_reply accent]]
        # This device fetched its own picture back into the file store.
        set mine [dict get [$::_client chats style -jid alice@example.com] image]
        lappend facts [dict get $mine encrypted] [expr {[$::_client file read -url $url] eq $::png8}]
        # The same item, newer, from the other device after the file store
        # lost the picture: fetched again, checked, decrypted.
        $::_client file uncache -url $url
        set ::_emitted {}
        set ts [expr {[cs_ts] + 1000000}]
        cs_event [cs_from_other $other $ts [::tacky::core::xml::write $node]]
        cs_pump
        set got [dict get [$::_client chats style -jid alice@example.com] image]
        lappend facts [dict exists $got path] [expr {[$::_client file read -url $url] eq $::png8}] \
            [llength [cs_told]] [dict exists [dict get [lindex [lindex [cs_told] end] 0] image] path] \
            [dict exists [cs_row_style alice@example.com] image]
    } -result {NONE NONE 1 0 0 image/png 75 8 8 1 1 image #102030 1 1 1 1 2 1 1}

test chatstyle-picture-hash-checked {a fetched picture whose plaintext does not hash to the style's hash is refused, never kept} \
    {*}$cs_env -body {
        set other [cs_up]
        cs_services
        set enc [::tacky::omemo::media_encrypt $::png8]
        set https https://storage.example.com/f/x/w.png
        dict set ::cs_http $https [dict get $enc ct]
        set url [aesgcm_url $https [dict get $enc iv] [dict get $enc key]]
        set xml [::tacky::core::xml::write [j styles -ns $NS_STYLE {
            j chat -jid alice@example.com -wallpaper image {
                j image -url $url -type image/png -size 75 -width 8 -height 8 -hash [cs_sha "other bytes"]
            }
        }]]
        cs_event [cs_from_other $other [expr {[clock microseconds] + 1000000}] $xml]
        cs_pump
        set img [dict get [$::_client chats style -jid alice@example.com] image]
        list [dict exists $img path] [dict get [$::_client file describe -url $url] downloaded] \
            [cs_logged "chatsync: a chat style's picture was not fetched: hash mismatch*"]
    } -result {0 0 1}

test chatstyle-picture-host-rule {a picture on a host outside the storage service's, the upload service's and the account's domains is never fetched, left out of the style, and logged once; one on the account's domain is fetched} \
    {*}$cs_env -body {
        set other [cs_up]
        cs_services
        set frag [string repeat 0a 12][string repeat ab 32]
        set xml [::tacky::core::xml::write [j styles -ns $NS_STYLE {
            j chat -jid alice@example.com -wallpaper image {
                j image -url aesgcm://evil.example.net/w.png#$frag -type image/png -size 67 -hash [cs_sha x]
            }
            j chat -jid bob@example.com -wallpaper image {
                j image -url aesgcm://example.com.evil.net/w.png#$frag -type image/png -size 67 -hash [cs_sha x]
            }
            j chat -jid cy@example.com -wallpaper image {
                j image -url aesgcm://files.example.com/w.png#$frag -type image/png -size 67 -hash [cs_sha x]
            }
        }]]
        cs_event [cs_from_other $other [expr {[clock microseconds] + 1000000}] $xml]
        cs_pump
        $::_client conn fire_ready 0
        cs_pump
        set gets [lmap e [lsearch -all -inline -index 1 $::_emitted <Transfer>] {dict get [lrange $e 2 end] -url}]
        list [$::_client chats style -jid alice@example.com] [$::_client chats style -jid bob@example.com] \
            [dict exists [$::_client chats style -jid cy@example.com] image] [lsort -unique $gets] \
            [cs_logged "chatsync: a chat style's picture on a host not the account's was ignored*"]
    } -result {{wallpaper image} {wallpaper image} 1 https://files.example.com/w.png 2}

test chatstyle-no-personal-storage {without a personal storage service the picture stays here: the call fails "no personal storage", nothing goes up, and the rest of the style is kept and published} \
    {*}$cs_env -body {
        set other [cs_up]
        cs_services 0
        $::_client conn clear
        cs_set -jid alice@example.com -image [cs_picture w.png] -accent #abcdef
        cs_pump
        list $::cs_reply $::cs_err [$::_client chats style -jid alice@example.com] \
            [cs_chats [cs_opened $other]] [dict size $::cs_http]
    } -result {NONE {no personal storage} {accent #abcdef} {{alice@example.com accent=#abcdef}} 0}

test chatstyle-storage-refuses-then-keep {a storage service that gives no slot: the picture goes up through the upload service and is kept into the storage (file keep), the kept url in the item} \
    {*}$cs_env -body {
        set other [cs_up]
        cs_services
        cs_set -jid alice@example.com -image [cs_picture w.png]
        cs_pump storage.example.com
        set img [lindex [xsearch [lindex [dict get [cs_opened $other] children] 0] image] 0]
        list $::cs_err [dict get $::cs_reply wallpaper] \
            [string match aesgcm://storage.example.com/kept/* [xsearch $img -get @url]]
    } -result {NONE image 1}

test chatstyle-later-change-replaces-upload {a wallpaper set while the picture is still going up takes over: the upload's end puts nothing on the style and the call fails in words} \
    {*}$cs_env -body {
        cs_up 0
        cs_services
        cs_set -jid alice@example.com -image [cs_picture w.png]
        $::_client chats set_style -jid alice@example.com -wallpaper plain
        cs_pump
        list $::cs_reply $::cs_err [$::_client chats style -jid alice@example.com]
    } -result {NONE {replaced by a later change} {wallpaper plain}}

test chatstyle-wallpaper-none-drops-the-reference {a wallpaper other than image drops the picture's reference, and nothing is deleted on the storage} \
    {*}$cs_env -body {
        cs_up 0
        cs_services
        cs_set -jid alice@example.com -image [cs_picture w.png]
        cs_pump
        set had [dict exists [$::_client chats style -jid alice@example.com] image]
        $::_client conn clear
        $::_client chats set_style -jid alice@example.com -wallpaper none
        cs_pump
        set deletes 0
        foreach e $::_emitted {
            if {[lindex $e 1] eq "<Transfer>" && [dict get [lrange $e 2 end] -method] eq "DELETE"} { incr deletes }
        }
        list $had [$::_client chats style -jid alice@example.com] $deletes
    } -result {1 {wallpaper none} 0}

cleanupTests
