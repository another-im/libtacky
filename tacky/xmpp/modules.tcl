# The modules of the client (tacky/xmpp/client/installation.tcl), by the folder
# each lies in: what the client loads, in this order, and where the
# component's entity (services/component/entity.tcl) finds one by its name.
# FILE, or FILE=MODULE where the file has another name than its module. A new
# module has its line here; tests/client/test_layout.tcl finds one with none.
#
#   ::tacky::xmpp::modules::files       -> the paths, in load order
#   ::tacky::xmpp::modules::path NAME   -> the path of the module NAME, "" for none
#
# The order means nothing but in one place: calls/livekit.tcl defines the word
# `livekit_engine`, which mux/muxvoice.tcl and networks/matrix/matrixrtc.tcl
# use as they are read, so `calls` stands before both. (Loaded forwards,
# backwards and shuffled, the rest defines the same.)

namespace eval ::tacky::xmpp::modules {
    variable Dir [file dirname [file normalize [info script]]]
    variable Folders {
        base {
            bob rsm reserved bus hashcash log=jlog
        }
        session {
            proxy
        }
        store {
            storage setting backup conversations-import=cebimport cleanup keypair appdirs
        }
        client {
            client ask connection iq serverclock privacy certificates=certtrust library
            debugtap http httptransfer=transfer
        }
        account {
            account register serverinfo
        }
        discovery {
            disco caps adhoc search identify extdisco pubsub
        }
        encryption {
            sas
        }
        encryption/omemo {
            omemo
        }
        encryption/olm {
            matrix matrix-answers
        }
        encryption/openpgp {
            openpgp=ox
        }
        encryption/otr {
            otr
        }
        encryption/mtproto {
            mtproto
        }
        devices {
            sync pte seal=pte_seal verify link=omemolink devicehistory=history
            clientaccess=clients
        }
        messages {
            message messagestore mam mds chats chatlist reply styling author ephemeral
            polls linkpreview=linkmeta content webxdc contactarchive=gwhistory
        }
        notify {
            notify push mute=chatsync lockedinbox=callinbox
        }
        rooms {
            muc mucsub mentionnotice=mucmention affiliationversions=mucaffver
            roominvite=muctoken hats bookmarks spaces captcha
        }
        people {
            roster presence=presencemod status nick vcard avatar color blocking mood
            activity tune geoloc pepstatus pepexpiry microblog shareditems=shared
        }
        files {
            file jinglefile ibb s5b stickers
        }
        calls {
            calls groupcall jinglesdp jinglecategory coin media audio video meetings
            livekit
        }
        mux {
            mux muxvoice
        }
        networks/telegram {
            webapps=mtprotoapps
        }
        networks/matrix {
            matrixgateway matrixbackup matrixcall matrixrtc
        }
        networks/deltachat {
            deltachat=chatmail deltachatcall=chatmailcall
        }
    }
}

proc ::tacky::xmpp::modules::files {} {
    variable Dir
    variable Folders
    set out {}
    foreach {folder words} $Folders {
        foreach word $words { lappend out [file join $Dir $folder [lindex [split $word =] 0].tcl] }
    }
    return $out
}

proc ::tacky::xmpp::modules::path {name} {
    variable Dir
    variable Folders
    foreach {folder words} $Folders {
        foreach word $words {
            if {[lindex [split $word =] end] eq $name} {
                return [file join $Dir $folder [lindex [split $word =] 0].tcl]
            }
        }
    }
}
