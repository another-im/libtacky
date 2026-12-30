# wire.tcl - the package `tacky::core::wire`: the JSON wire protocol every host
# of the backend speaks: the schema conversion (jsonify), the emit sink
# behind `tacky`, the request dispatcher, the argv and secret handling, and
# a bgerror that reaches jlog. One proc,
# ::tacky::core::wire::boot, brings the backend up behind a host's sink; the hosts
# are libtacky.a (embed/tacky.c, and the daemon dist/tackyd-json built on it)
# and the browser worker (the entry platforms/wasm.mk stages), and only the
# sink differs between them.
#
# Named tackyd / tackyd-json (two packages, after the daemon) until
# 2026-09-29, then `tackywire`, then `tacky::wire` (tacky/wire/) until
# 2026-10-07, when it joined core's Tcl in tacky/core/ beside the generated
# method table methods.tcl.
#
#   ::tacky::core::wire::boot SINK ?ARG ..?     bring the backend up behind SINK, a
#                                               command prefix taking one JSON message;
#                                               ARGs the host's argv (tacky_type's
#                                               options, -debug-*, the secret files)
#   ::tacky::core::wire::dispatch JSON          one request frame
#                                               ["module","method",{args},token]; the
#                                               answer goes to SINK
#   ::tacky::core::wire::install_emit SINK      the `tacky` command (an ensemble over
#                                               ::tacky::core::wire::out) that client events
#                                               and replies leave by
#   tacky emit MODULE EVENT ?-key value ..?   one event or callback result to SINK
#
# The pieces of the frame handling, public for the suites and the hosts'
# entries:
#
#   ::tacky::core::wire::split_argv ARGV        -> {debugFlags backendArgs}, -x and --x alike
#   ::tacky::core::wire::refusal MODULE METHOD ARGS   -> why the frame is refused, or ""
#   ::tacky::core::wire::callback_key KEY       -> 1 when KEY names a command prefix
#   ::tacky::core::wire::token_json TOKEN       -> TOKEN as JSON (a number stays one)
#   ::tacky::core::wire::strip_dashes DICT      -> DICT with its keys' leading dashes off
#   ::tacky::core::wire::add_dashes DICT        -> DICT with -keys, an `event` as <Name>
#   ::tacky::core::wire::wire_event NAME        -> NAME without <>
#   ::tacky::core::wire::tcl_event NAME         -> <NAME>
#   ::tacky::core::wire::unnull FRAME           -> FRAME with null arguments dropped, other
#                                               nulls (the parser's null_mark) the word null
#   ::tacky::core::wire::scrub_surrogates TEXT  -> TEXT with lone surrogates as U+FFFD
#   ::tacky::core::wire::finite VALUE           -> VALUE as a finite double, or ""
#   ::tacky::core::wire::jsonify to_json|convert|decode_args ..   the converter (below)

package provide tacky::core::wire 0.1
package require tacky::core
package require tacky::core::type
package require tacky::xmpp::client

namespace eval ::tacky::core::wire {}

# -- jsonify: Tcl-to-JSON converter with schema-based type hints --------
#
# Type expressions:
#   string         -> JSON string (default for unlisted fields)
#   int            -> JSON number
#   double         -> JSON number (floating point)
#   bool           -> JSON true/false
#   list           -> JSON array of strings
#   {list T}       -> JSON array of T
#   {dict S}       -> JSON object, S is {field type ...}, unlisted fields -> string
#   {map T}        -> JSON object with arbitrary keys, every value coerced to T
#   base64         -> binary data encoded as base64 JSON string
#   {tuples S}     -> flat list grouped by fields of S into JSON array of objects
#   <name>         -> named type lookup (always a dict schema)
#
# Arguments pass through untouched unless -argschemas declares them, where
# base64 is the only type.
#
# Usage:
#   ::tacky::core::wire::jsonify to_json $value $type
#   ::tacky::core::wire::jsonify convert $schema_key $value
#   ::tacky::core::wire::jsonify decode_args $schema_key $args
#
# ::tacky::core::wire::jsonify is the shared instance the wire serialises with;
# ::tacky::core::wire::jsonify_type makes private converters with tables of their own.

# $value as a finite double, or "" when it is not a number or is Inf/NaN.
proc ::tacky::core::wire::finite {value} {
    if {![string is double -strict $value]
            || [catch {expr {double($value)}} d]
            || $d != $d || abs($d) == Inf} {
        return ""
    }
    return $d
}

# The converter's work, a proc over the named types TYPES rather than a
# method calling itself: every field of an event went through snit's method
# dispatch once, and a message <New>'s 27 fields spent about as long being
# dispatched as being written. A field typed string (the default) is
# written in place.
proc ::tacky::core::wire::ToJson {types value hint} {
    set base [lindex $hint 0]
    switch $base {
        string {
            return [::tacky::core::json::string $value]
        }
        int {
            # A value that is not a finite number is null, never a throw
            # (the whole reply or event would be lost) nor a bare
            # Inf/NaN (not JSON): a stored `1e999` volume, an unchecked
            # peer attribute.
            if {[string is entier -strict $value]} {
                return [expr {entier($value)}]
            }
            set d [::tacky::core::wire::finite $value]
            if {$d eq ""} { return "null" }
            return [expr {entier($d)}]
        }
        double {
            set d [::tacky::core::wire::finite $value]
            if {$d eq ""} { return "null" }
            return $d
        }
        bool {
            if {![string is boolean -strict $value]} { return "false" }
            return [expr {$value ? "true" : "false"}]
        }
        base64 {
            return [::tacky::core::json::string [binary encode base64 $value]]
        }
        tuples {
            set schema [lindex $hint 1]
            set keys [dict keys $schema]
            set items {}
            foreach $keys $value {
                set d {}
                foreach k $keys {
                    dict set d $k [set $k]
                }
                lappend items [::tacky::core::wire::ToJson $types $d [list dict $schema]]
            }
            return [::tacky::core::json::array {*}$items]
        }
        list {
            set subhint [lindex $hint 1]
            if {$subhint eq ""} { set subhint string }
            return [::tacky::core::json::array {*}[lmap v $value {
                ::tacky::core::wire::ToJson $types $v $subhint
            }]]
        }
        dict {
            set schema [lindex $hint 1]
            # A Message whose stamp is not what a host is to be shown
            # (messagestore RowToDict: a row not decided yet): the word
            # for the host goes out as its `encryption`.
            if {[dict exists $value encryption_shown]} {
                dict set value encryption [dict get $value encryption_shown]
                dict unset value encryption_shown
            }
            set pairs {}
            dict for {k v} $value {
                set vhint string
                if {[dict exists $schema $k]} {
                    set vhint [dict get $schema $k]
                }
                if {$vhint eq "string"} {
                    lappend pairs $k [::tacky::core::json::string $v]
                } else {
                    lappend pairs $k [::tacky::core::wire::ToJson $types $v $vhint]
                }
            }
            return [::tacky::core::json::object {*}$pairs]
        }
        map {
            set vhint [lindex $hint 1]
            if {$vhint eq ""} { set vhint string }
            set pairs {}
            dict for {k v} $value {
                lappend pairs $k [::tacky::core::wire::ToJson $types $v $vhint]
            }
            return [::tacky::core::json::object {*}$pairs]
        }
        default {
            # Named type lookup
            if {[dict exists $types $base]} {
                return [::tacky::core::wire::ToJson $types $value [list dict [dict get $types $base]]]
            }
            # Unknown type -> string fallback
            return [::tacky::core::json::string $value]
        }
    }
}

tacky::type ::tacky::core::wire::jsonify_type {
    variable types {}
    variable schemas {}
    variable argschemas {}

    constructor {args} {
        array set opts {-types {} -schemas {} -argschemas {}}
        array set opts $args
        set types $opts(-types)
        set schemas $opts(-schemas)
        set argschemas $opts(-argschemas)
    }

    method to_json {value hint} {
        ::tacky::core::wire::ToJson $types $value $hint
    }

    method has_schema {schema_key} {
        dict exists $schemas $schema_key
    }

    # One field of a dict result, as a request's `field` asks for it: typed
    # as that field is in the whole dict, a string when the schema does not
    # say (a scalar must never meet the dict branch, which would read it as
    # key-value pairs).
    method convert_field {schema_key field value} {
        set hint string
        if {[dict exists $schemas $schema_key]} {
            set whole [dict get $schemas $schema_key]
            if {[lindex $whole 0] eq "dict" && [dict exists [lindex $whole 1] $field]} {
                set hint [dict get [lindex $whole 1] $field]
            }
        }
        return [::tacky::core::wire::ToJson $types $value $hint]
    }

    # `default` is the hint used when schema_key is unregistered. Events pass a
    # dict (the built-in default); the result path passes `string`, so a scalar
    # return serializes as a JSON string instead of being parsed as a dict.
    method convert {schema_key value {default {dict {}}}} {
        if {[dict exists $schemas $schema_key]} {
            set hint [dict get $schemas $schema_key]
        } else {
            set hint $default
        }
        return [::tacky::core::wire::ToJson $types $value $hint]
    }

    # Keyed like the result schemas but a separate table, since a method can
    # declare both. Keys are dashless, so this runs before add_dashes.
    method decode_args {schema_key d} {
        if {![dict exists $argschemas $schema_key]} {
            return $d
        }
        dict for {arg hint} [dict get $argschemas $schema_key] {
            if {$hint ne "base64" || ![dict exists $d $arg]} {
                continue
            }
            if {[catch {
                binary decode base64 -strict [dict get $d $arg]
            } decoded]} {
                error "argument $arg is not valid base64: $decoded"
            }
            dict set d $arg $decoded
        }
        return $d
    }
}

::tacky::core::wire::jsonify_type ::tacky::core::wire::jsonify \
    -types {
        message     {timestamp int newtimestamp int is_outgoing bool me bool edited bool edited_ts int retracted bool has_history bool reply_to_ts int thread_root_ts int forward_date int reactions {map {dict {reactors list mine bool unsealed list}}} styled {list styled_block} content {dict {type string body string caption string state string direction string duration_ms int video bool sid string reason string room string inviter string id string active bool live bool voice bool matches {tuples {offset int length int}} attachments {list {dict {url string path string type string name string size int mime string thumb string thumb_width int thumb_height int kind string duration int hash string downloaded bool localpath string encrypted bool p2p bool name_unauthenticated bool outside bool p2p_sid string p2p_state string date int desc string width int height int sfs_id string verified bool unreadable string}}} lat double lon double accuracy double live_until int live_stopped bool heading int tel {list string} attrs {dict {}} poll poll device int profile string count int not_for_us int crypto int unknown_sender int first_ts int last_ts int own bool leaf int}} links {list string} omemo_profiles {list string} omemo_left_out {list string} untrusted_sender bool media string mentions_me bool sticker bool silent bool reply_fallback bool spoiler bool meeting meeting_invitation mentions {list {dict {begin int end int noping bool active bool}}} expires_at int ttl int link_metadata {list {dict {}}} actions {list {dict {app bool}}} responses {list {dict {app bool}}} forward_timestamp int caption_ts int spans {list {dict {begin int end int}}} transferred_from int}
        styled_run  {styles list marker bool}
        poll        {options {list poll_option} allow_multiple bool hide_results bool closed bool deadline int votes {map {list int}} total int results bool my_choices {list int} verified bool}
        poll_option {count int voters list}
        webxdc_update {serial int timestamp int is_own bool}
        styled_block {runs {list styled_run} blocks {list styled_block} depth int fence bool}
        occupant    {caps {dict {kick bool ban bool make_moderator bool revoke_moderator bool grant_voice bool revoke_voice bool grant_membership bool revoke_membership bool make_member bool make_admin bool make_owner bool unsubscribe bool}} hats {list hat}}
        hat         {hue double}
        muc_invite_link {expires_in int uses_left int}
        room_info   {fetched bool features list members_only bool non_anonymous bool moderated bool password_protected bool persistent bool public bool occupant_id bool moderation bool archived bool hats bool occupants int contacts list form form}
        roster_item {approved bool groups list last_seen int}
        bookmark    {autojoin bool pinned bool listed list groups list}
        sticker_pack {restricted bool held bool stickers {list sticker}}
        sticker     {size int width int height int suggest list}
        chat_style  {dim double blur double publish bool image chat_style_image}
        chat_style_image {size int width int height int encrypted bool}
        shared_pin  {own bool at int timestamp int}
        tag_filter  {accounts list chats list exclude list groups list muted bool unread bool bot bool channel bool chat_accounts {map list} exclude_accounts {map list} skip_accounts list types list skip_types list domains list skip_domains list pins {list {dict {}}} room_categories {list {dict {categories list}}}}
        tag_match   {}
        space       {rooms list subnodes list}
        socks5_proxy {port int}
        receipt     {settled int}
        mam_prefs   {always list never list}
        microblog_post {published int updated int links list categories list enclosures list verified bool lat double lon double}
        microblog_attachment {noticed bool noticed_at int reactions list verified bool}
        microblog_feed {owners list social bool updated int}
        microblog_page {posts {list microblog_post}}
        conference_info {focus bool version int user_count int users {list conference_user}}
        conference_user {endpoints {list conference_endpoint}}
        conference_endpoint {media {list {dict {}}}}
        meeting     {}
        meeting_invitation {}
        meeting_provider {types list}
        chat_entry  {groupchat bool autojoin bool callable bool encrypted_possible bool last_activity int last_message message unread int unread_mentions int unread_again int unread_more bool pinned int closed bool marked_unread bool invited bool pm bool approved bool groups list idle_since int mtproto_capable bool mtproto_ttl int otr_fingerprint_changed bool mtproto_verified bool matrix {dict {encrypted bool gateway bool}} otr_capable bool otr_tagged bool bot bool channel bool threaded bool space_verified bool requires list quiet bool}
        matrix_device {signed_by_ssk bool first_seen int last_used int omemo_device int bound bool gone bool compared bool}
        matrix_member {verified bool devices {list matrix_device}}
        matrix_sas  {emoji {list {dict {}}} decimal {list int}}
        avatar_meta {bytes int width int height int}
        sync_entry  {exists bool deleted bool ts int dev int written bool}
        sync_page   {entries {list sync_entry} more bool}
        sync_status {entries int bytes int max_entries int max_bytes int pending int}
        shared_blob {bytes int cached bool}
        shared_item {exists bool ts int blobs {list shared_blob}}
        shared_audience {groups list members list}
        presence    {priority int idle_since int client {dict {features list}}}
        mood        {received int expires int}
        activity    {received int expires int}
        status      {expires int}
        tune        {active bool length int rating int received int}
        location    {active bool lat double lon double accuracy double timestamp int received int}
        omemo_trust {device int active bool profiles list downgrade bool first_seen int last_active int resource_seen int verified bool compared bool online bool}
        verify_session {device int own_device int emoji list names list confirmed bool peer_confirmed bool mutual bool}
        omemo_room_status {eligible bool enabled bool offered bool channel bool reasons list members {list omemo_member_keys} attention int unreachable {list {dict {}}} unreachable_sent bool}
        omemo_member_keys {keys int trusted int undecided int untrusted int compromised int attention bool guest bool}
        muc_person  {present bool self bool caps {dict {kick bool ban bool make_moderator bool revoke_moderator bool grant_voice bool revoke_voice bool grant_membership bool revoke_membership bool make_member bool make_admin bool make_owner bool unsubscribe bool}} keys omemo_member_keys hats {list hat} also list subscribed bool sender bool left int}
        omemo_own_device {device int this bool lists list bundles list last_active int resource_seen int}
        omemo_chat_state {enabled bool explicit bool profiles {list string} legacy_jids {list string} unknown_lists {list string}}
        omemo_wipe  {ok bool renewed bool device int results {list {dict {device int this bool}}}}
        audio_device {default bool}
        camera      {facing int}
        call_row    {since int peer_ringing bool video_local bool video_remote bool sas_committed bool sas {list int} sas_emoji list sas_names list held bool audio_muted bool video_muted bool peer_held bool peer_audio_muted bool peer_video_muted bool screen bool screen_with_camera bool}
        ice_server  {}
        goto_result {messages {list message} anchor int bounded_before bool bounded_after bool}
        form        {legacy bool fields {list form_field} reported {list {dict {}}} items {list {list {dict {value list}}}}}
        form_field  {required bool value list options {list {dict {label string value string}}} media {dict {cid string type string uri string uri_type string uris {list {dict {}}} width int height int}}}
        service     {features list identities {list {dict {}}}}
        search_row  {fields {map string} values {map list}}
        adhoc_stage {actions list form form notes {list {dict {}}} media {map {dict {type string data string}}}}
        disco_info  {identities {list {dict {}}} features list forms {list form}}
        disco_item  {}
        gateway_target {ok bool}
        gateway_registration {registered bool form form media {map {dict {type string data string}}}}
        invite      {reusable bool expires int}
        server_info {connection server_connection server_software {dict {}} identities {list {dict {}}} features list forms {list server_form} xeps {list xep_support} http_upload {dict {max_file_size int}} push {dict {supported bool targets int}} our_caps {dict {identities {list {dict {}}} features list hashes {map string}}}}
        server_connection {port int direct_tls bool sasl2 bool fast bool bind2 bool csi bool connected_since int}
        server_form {fields {map list}}
        xmpp_link   {ibr bool params {map string}}
        xep_support {supported bool}
        node        {attrs {map string} children {list node}}
        mux_service {may_create bool policy mux_policy}
        mux_policy {create list local_domains list max_rooms_per_user int slug_max_length int invite_max_lifetime int invite_max_uses int encrypted_lobby bool create_by_presence bool}
        mux_room_item {}
        mux_channel_info {position int requires list}
        mux_room   {is_room bool members int online int channels int public bool token_invite bool guests bool features list channel mux_channel_info member bool hats {list hat}}
        mux_channel {position int autojoin bool requires list rotation_period_ms int rotation_period_msgs int}
        mux_created {channels {list mux_channel} invite mux_invite}
        mux_permissions {allow list until int hats {list hat}}
        mux_subscription {}
        mux_default_rule {}
        mux_default_subscriptions {rules {list mux_default_rule}}
        mux_archive {start int end int}
        mux_joined {permissions mux_permissions subscriptions {list mux_subscription} archives {list mux_archive}}
        mux_participant {online bool hats {list hat}}
        mux_participants {participants {list mux_participant} count int}
        mux_channel_summary {unread int mentions int}
        mux_permission {kinds list}
        mux_overwrite {allow list deny list until int}
        mux_overwrites {overwrites {list mux_overwrite}}
        mux_hat    {hue double position int permissions list}
        mux_invite {expire int delay int counter int uses int uses_left int revoked bool hats list}
        mux_preview {members int online int expire int guests bool hats list}
        groupcall_voice {since int self_mute bool self_deaf bool server_mute bool server_mute_camera bool server_mute_screen bool server_deaf bool camera bool screen bool hand bool hand_since int speaker bool}
        muxvoice_info {participants int max int video bool screen bool stage bool chat bool}
    } \
    -schemas {
        message/history         {list message}
        http/request            {dict {status int body string url string}}
        http/upload             {dict {status int body string url string}}
        http/download           {dict {status int size int url string path string data base64 resumed int}}
        message/goto            goto_result
        message/goto_reply      goto_result
        message/threads         {list {dict {count int first_ts int last_ts int root_ts int root message last message unread int recent int}}}
        message/thread_id       {dict {thread string parent string}}
        message/media           {list message}
        message/media_counts     {map int}
        file/describe           {dict {hash string downloaded bool localpath string encrypted bool verified bool}}
        file/read               base64
        file/request_direct     int
        file/export             string
        file/slot               {dict {headers list max_file_size int}}
        file/plain_copy         string
        file/get_thumbnail      {dict {data base64 mime string width int height int}}
        file/trusted_senders    {list {dict {}}}
        file/trust_sender       {list {dict {}}}
        file/untrust_sender     {list {dict {}}}
        file/sender_admitted    bool
        message/search          {dict {messages {list message} complete bool last int last_chat_jid string last_id string}}
        muc/join                {dict {}}
        muc/get_list            {list {dict {}}}
        muc/discover_rooms      {list {dict {}}}
        muc/reserved_nick       string
        muc/get_subject         string
        muc/my_nick             string
        muc/my_role             string
        muc/my_affiliation      string
        muc/has_voice          bool
        muc/is_joined           bool
        muc/people              {dict {groups {map int} me {dict {request_voice bool destroy bool}} people {list muc_person}}}
        muc/person              muc_person
        muc/occupant            occupant
        muc/occupants           {list occupant}
        muc/rooms               list
        muc/get_config          form
        muc/get_registration        form
        muc/room_info           room_info
        muc/members             {list {dict {}}}
        muc/search              {list {dict {}}}
        muc/invite_links        {list muc_invite_link}
        muc/hats                {list hat}
        muc/assigned_hats       {list hat}
        roster/get              {list roster_item}
        roster/subscription     string
        roster/preapprove       string
        captcha/answer          string
        bookmarks/get           {list bookmark}
        bookmarks/autojoin      bool
        bookmarks/default_nick  string
        bookmarks/get_notification string
        stickers/packs          {list sticker_pack}
        stickers/catalogue      {list sticker_pack}
        stickers/fetch_pack     sticker_pack
        stickers/add_files      {dict {ids list}}
        stickers/remove         {dict {}}
        stickers/send           int
        calls/conference_info   conference_info
        meetings/services       {list string}
        meetings/create         meeting
        meetings/providers      {list meeting_provider}
        otr/state               {dict {fingerprint_changed bool}}
        otr/resources           list
        chatmail/judged         {dict {pending int}}
        chatmail/status         {dict {gateways list}}
        chatmail/contact        {dict {verified bool addrs {list string}}}
        chatmail/invite         {dict {expires int}}
        chatmail/prefs          {dict {strangers bool mdn bool}}
        ox/status               {dict {backup bool}}
        ox/backup               {dict {}}
        ox/chat_state           {dict {enabled bool sendable bool keys int}}
        ox/is_enabled           bool
        ox/set_enabled          bool
        ox/trust_list           {list {dict {active bool usable bool revoked bool encrypts bool first_seen int}}}
        mtproto/state           {dict {emoji list key_hash base64 layer int peer_layer int ttl int created int rekeyed_at int verified bool}}
        mtproto/fingerprint     {dict {emoji list key_hash base64 identicon base64}}
        mtproto/chats           {list {dict {mine bool}}}
        mtproto/set_ttl         int
        mtproto/verify          bool
        matrix/state            {dict {encrypted bool direct bool own_verified bool attention int gateway bool can_encrypt bool megolm_offer bool members {list matrix_member}}}
        matrix/members          {list matrix_member}
        matrix/devices          {list matrix_device}
        matrix/verify_user      matrix_sas
        matrix/own_keys         {dict {cross_signing_ready bool}}
        matrix/backup_status    {dict {enabled bool backed_up int total int key_held bool}}
        chats/pin_shared        {list shared_pin}
        chats/unpin_shared      {list shared_pin}
        chats/shared_pins       {list shared_pin}
        spaces/list             {list space}
        spaces/browse           {list space}
        mux/services           {list mux_service}
        mux/service            mux_service
        mux/rooms              {list mux_room_item}
        mux/room               mux_room
        mux/channels           {list mux_channel}
        mux/create             mux_created
        mux/create_channel     mux_created
        mux/join               mux_joined
        mux/set_subscription   {list mux_subscription}
        mux/subscriptions      {list mux_subscription}
        mux/default_subscriptions mux_default_subscriptions
        mux/set_default_subscriptions mux_default_subscriptions
        mux/participants       mux_participants
        mux/summary            {list mux_channel_summary}
        mux/permissions        mux_permissions
        mux/catalogue          {list mux_permission}
        mux/overwrites         mux_overwrites
        mux/set_overwrites     mux_overwrites
        mux/hats               {list mux_hat}
        mux/invite             mux_invite
        mux/invites            {list mux_invite}
        mux/preview            mux_preview
        muxvoice/watch         {list groupcall_voice}
        muxvoice/channel       muxvoice_info
        mux/<RoomChanged>      {dict {gone bool}}
        mux/<PermissionsChanged> {dict {allow list until int}}
        mux/<ChannelsChanged>  {dict {changed list removed list}}
        mux/<SubscriptionsChanged> {dict {subscriptions {list mux_subscription}}}
        jinglefile/proxies      {list socks5_proxy}
        jinglefile/transports   list
        pubsub/subscribe        {dict {}}
        pubsub/subscriptions    {list {dict {}}}
        pubsub/items            {dict {items {list {dict {}}}}}
        pubsub/configuration    form
        pubsub/affiliations     {list {dict {}}}
        microblog/posts         {list microblog_post}
        microblog/comments      {list microblog_post}
        microblog/attachments   {list microblog_attachment}
        microblog/feed          microblog_feed
        microblog/feeds         {list microblog_feed}
        microblog/posts_page    microblog_page
        roster/last_activity    {dict {seconds int}}
        roster/identify         {dict {exists bool}}
        blocking/supported      bool
        blocking/list           list
        clients/list            {list {dict {connected bool auth list sessions {list {dict {}}} push list self int}}}
        clients/supported       bool
        ephemeral/get_timer     int
        webxdc/updates          {list webxdc_update}
        mtproto/webapp_open     {dict {keep int data bool same_origin bool}}
        mtproto/webapp_list     {list {dict {}}}
        mtproto/webapp_keep     bool
        mtproto/webapp_send_data bool
        webxdc/describe         {dict {icon base64 size int max_serial int files {list {dict {size int}}}}}
        webxdc/inspect          {dict {icon base64 size int files {list {dict {size int}}}}}
        webxdc/file             base64
        mucsub/subscriptions    {list {dict {events list}}}
        mucsub/subscribers      {list {dict {events list}}}
        mucsub/subscribed       bool
        mucsub/rooms            list
        mucsub/supported        bool
        account/list            list
        account/exists          bool
        account/get             {dict {enabled bool port int fast_token_count int tor bool i2p bool sasl2 bool anonymous bool guest bool disconnected bool sasl2_used bool}}
        account/disconnected    bool
        account/link_device     {dict {omemo_device int}}
        account/check_password  {dict {valid bool}}
        account/add_from_uri    string
        account/parse_uri       xmpp_link
        account/oauth_begin     {dict {}}
        account/oauth_finish    string
        account/user_agent_id   string
        account/invalidate_fast_token bool
        account/certificates    {list {dict {trusted_at int ignore_until int ignored_at int expired bool}}}
        account/trust_certificate {dict {}}
        account/ignore_certificate_errors int
        account/untrust_certificate string
        account/server_info     server_info
        account/xml_console     {dict {enabled bool backlog {list {dict {bytes int ts int}}}}}
        debugtap/write          bool
        account/outage_status   {dict {addresses list fetched_at int active bool planned bool beginning int expected_end int messages {map string}}}
        account/inspect_conversations_backup {dict {version int created int exists bool omemo_device int}}
        account/import_conversations_backup {dict {created bool messages int duplicates int chats int skipped int device int sessions int devices int}}
        setting/certificates    {list {dict {trusted_at int ignore_until int ignored_at int expired bool}}}
        setting/trust_certificate {dict {}}
        setting/ignore_certificate_errors int
        setting/untrust_certificate string
        chats/latest            list
        chats/looking           bool
        presence/get            presence
        presence/is_online      bool
        presence/idle           int
        presence/resources      {map presence}
        presence/own            {dict {priority int idle_since int follow_mood bool}}
        caps/software_version   {dict {}}
        caps/time               {dict {offset_ms int}}
        audio/get_volume        double
        audio/get_preferred_device string
        audio/enumerate_devices {dict {capture {list audio_device} playback {list audio_device}}}
        audio/engine            string
        video/enumerate_cameras {list camera}
        video/get_preferred_camera string
        media/backend           string
        media/list              list
        media/capabilities      {map bool}
        media/backends          {map string}
        media/status            {dict {backend string requested string fallback bool reason string}}
        calls/start             string
        calls/list              {list call_row}
        calls/status            {dict {media {dict {backend string requested string fallback bool reason string}} backends {map string} screen bool screen_with_camera bool}}
        calls/history           {list message}
        calls/stats             {dict {audio_level_received double audio_level_sent double bytes_received int bytes_sent int jitter_ms double packets_lost int packets_received int packets_sent int remote_packets_lost int rtt_ms double video_fps double video_frames_received int video_frames_sent int video_height int video_width int}}
        groupcall/status        {dict {active bool joined bool count int}}
        groupcall/participants  {list {dict {audio bool video bool preparing bool}}}
        groupcall/list          {list {dict {hosted bool count int video bool preview {dict {}} focus {dict {}}}}}
        groupcall/in_call       bool
        groupcall/get           {list {dict {hosted bool since int video bool camera bool muted bool deafened bool preview {dict {}} screen_preview {dict {}} focus {dict {}} declined list listen_off list screen bool unencrypted bool count int voice groupcall_voice keys {dict {index int missing list sas {list int} sas_emoji list sas_names list unknown list omemo {list {dict {device int verified bool}}} megolm {list {dict {}}} authenticated bool}} participants {list {dict {joined bool video bool device int sas {list int} sas_emoji list sas_names list encrypted bool audio_muted bool video_muted bool watching bool voice groupcall_voice}}}}}}
        caps/server_features    list
        caps/server_identities  {list {dict {}}}
        author/get              {dict {}}
        register/media          base64
        register/form           form
        avatar/metadata         avatar_meta
        avatar/data             base64
        sync/set                sync_entry
        sync/get                sync_entry
        sync/delete             sync_entry
        sync/list               sync_page
        sync/status             sync_status
        shared/put_blob         shared_blob
        shared/publish          shared_item
        shared/get              shared_item
        shared/list             {list shared_item}
        shared/refresh          {list shared_item}
        shared/blob             base64
        shared/fetch            {dict {fetched list missing list}}
        shared/audience         shared_audience
        shared/set_audience     shared_audience
        message/fetch           bool
        avatar/inject           string
        nick/get                string
        mood/get                mood
        mood/list               {list mood}
        activity/get            activity
        activity/list           {list activity}
        status/get              status
        tune/get                tune
        tune/list               {list tune}
        geoloc/get              location
        geoloc/list             {list location}
        geoloc/fetch            location
        geoloc/allowed          list
        color/of                {dict {angle double rgb {list int}}}
        color/batch             {map string}
        library/version         {dict {known list protocols list features list}}
        setting/get_many        {map string}
        vcard/nick              string
        vcard/get               {dict {fetched bool updated int email list tel list urls list impp list}}
        vcard/set               {dict {fetched bool updated int email list tel list urls list impp list}}
        vcard/set_name          {dict {}}
        vcard/fetch             {dict {email list tel list}}
        vcard/set_fields        {dict {email list tel list}}
        search/services         {list service}
        search/form             form
        search/submit           {dict {reported {list list} rows {list search_row}}}
        adhoc/list              {list {dict {}}}
        adhoc/execute           adhoc_stage
        disco/info              disco_info
        disco/items             {list disco_item}
        gateway/resolve         gateway_target
        gateway/prompt          {dict {}}
        gateway/translate       string
        gateway/registration    gateway_registration
        gateway/register        gateway_registration
        gateway/unregister      string
        roster/invite           string
        roster/invites          {list invite}
        roster/accept_invite    string
        setting/list            list
        log/get_level            string
        log/get_file             string
        log/read                {dict {text string truncated bool path string}}
        debugtap/on             int
        message/raw_xml          string
        message/revisions        {list {dict {timestamp int kind string body string encryption string attachments {list {dict {}}}}}}
        message/readers          {list {dict {timestamp int read_at int}}}
        message/send            int
        message/send_file       int
        message/send_album      int
        message/forward         int
        message/delete_files    int
        message/send_contact    int
        polls/send              int
        message/send_location   int
        message/own_read        {dict {timestamp int unread int unread_again_ts int}}
        message/pending_uploads {list {dict {chat string timestamp int path string server_status string}}}
        message/upload_slot     {dict {put_url string get_url string headers list max_file_size int encrypt bool}}
        message/upload_file     {dict {url string hash string encrypt bool}}
        message/upload_encrypt  bool
        mam/query               {dict {messages list complete bool}}
        mam/metadata            {dict {start_timestamp int end_timestamp int}}
        mam/form_fields          list
        mam/fulltext_supported  bool
        mam/prefs               mam_prefs
        mam/set_prefs           mam_prefs
        linkmeta/preview        {dict {}}
        omemo/trust_list        {list omemo_trust}
        omemo/find_key          {list omemo_trust}
        omemo/room_status       omemo_room_status
        omemo/chat_state        omemo_chat_state
        omemo/own_devices       {list omemo_own_device}
        history/ask int
        history/devices {list {dict {device int label string fingerprint string jid string pull string kept int}}}
        setting/privacy_status {dict {joined bool local bool devices {list {dict {dev int local bool}}} values {dict {messages_from_strangers bool calls_from_strangers bool contacts_first bool send_chat_markers bool room_markers_public bool send_chat_states bool send_idle bool}} sources {dict {messages_from_strangers string calls_from_strangers string contacts_first string send_chat_markers string room_markers_public string send_chat_states string send_idle string}}}}
        history/status {dict {mode string unreadable int verified int online int pulling bool outdated {list {dict {device int}}}}}
        verify/start            verify_session
        verify/confirm          verify_session
        verify/cancel           verify_session
        verify/scan             verify_session
        verify/sessions         {list verify_session}
        verify/undecided        {list omemo_trust}
        omemo/wipe_own_device   omemo_wipe
        omemo/forget_inactive   int
        omemo/wipe_own_devices  omemo_wipe
        omemo/retire            omemo_wipe
        omemo/device_list        {list int}
        omemo/own_fingerprint   string
        omemo/device_id         int
        omemo/reset_sessions    int
        omemo/account_jid       string
        omemo/blind_trust       bool
        omemo/auto_trust        bool
        omemo/apply_trust_uri   {list int}
        omemo/is_enabled        bool
        omemo/set_blind_trust   bool
        omemo/set_enabled       bool
        chatlist/get            {list chat_entry}
        notify/told             int
        notify/get              {dict {muted bool mentions bool quiet bool bookmark_newer bool}}
        chats/mute              {dict {muted bool mentions bool quiet bool bookmark_newer bool}}
        chats/unmute            {dict {muted bool mentions bool quiet bool bookmark_newer bool}}
        notify/forget           {dict {muted bool mentions bool quiet bool bookmark_newer bool}}
        push/support            {dict {apush bool tacky {list {dict {features list}}}}}
        push/target_states      {list {dict {public bool sealedMentions bool definitive bool}}}
        push/decrypt_envelope   {dict {v int kind string account string chat string name string nick string count int id string archive_id string media {list string} mention bool silent bool quiet bool fetch bool any bool t int}}
        storage/info            {dict {autolock int autolockVerified bool slots list hardware list split bool mainSlots list mainHardware list foundPlaintext bool}}
        storage/export          {dict {bytes int accounts list entries {list {dict {size int}}}}}
        storage/import          {dict {bytes int accounts list enabled list entries {list {dict {size int}}}}}
        storage/inspect_backup  {dict {version int created int entries int encrypted bool}}
        storage/close_main      {dict {closed bool pending string}}


        conn/<Bound>            {dict {session_since int}}
        conn/<State>            {dict {retry_in int attempt int}}
        account/<CertificateUntrusted> {dict {not_before int not_after int changed bool exception_ended bool registration bool}}
        account/<XmlConsole>    {dict {bytes int ts int}}
        account/<ConversationsImported> {dict {messages int chats int device int}}
        account/<ConversationsImportProgress> {dict {done int total int}}
        account/<ServiceOutage> {dict {active bool planned bool beginning int expected_end int}}
        account/<Ready>         {dict {guest bool}}
        setting/<CertificateUntrusted> {dict {not_before int not_after int changed bool exception_ended bool}}
        presence/<Own>          {dict {priority int idle_since int follow_mood bool}}
        mood/<Changed>          mood
        activity/<Changed>      activity
        status/<Changed>        status
        tune/<Changed>          tune
        geoloc/<Changed>        location
        presence/<Changed>      {dict {idle_since int}}
        message/<New>           {dict {message message}}
        author/<Changed>        {dict {authors {dict {}}}}
        calls/<Active>          {dict {since int}}
        calls/<Outgoing>        {dict {video bool}}
        conn/<AuthError>        {dict {relink bool replaced bool}}
        conn/<PowProgress>      {dict {difficulty int tries int elapsed_ms int}}
        muc/<Invite>            {dict {request bool}}
        notify/<MissedCall>     {dict {timestamp int video bool}}
        ox/<Enabled>            {dict {value bool}}
        ox/<TrustList>          {dict {trustList {list {dict {active bool usable bool revoked bool encrypts bool first_seen int}}}}}
        otr/<State>             {dict {fingerprint_changed bool}}
        stickers/<CreateProgress> {dict {done int total int}}
        storage/<MigrateProgress> {dict {done int total int}}
        storage/<Upgrading>     {dict {done int total int}}
        message/<Status>        {dict {timestamp int server_status string remote_status string fail_reason string direct_limit int encryption string omemo_profiles {list string} omemo_left_out {list string}}}
        message/<Confirmed>     {dict {timestamp int newtimestamp int server_status string}}
        message/<Reactions>     {dict {timestamp int reactions {map {dict {reactors list mine bool unsealed list}}}}}
        message/<Edited>        {dict {message message}}
        message/<Retracted>     {dict {timestamp int}}
        message/<EditRefused>   {dict {timestamp int}}
        message/<Removed>       {dict {timestamp int}}
        message/<Deleted>       {dict {ids list}}
        message/<Expired>       {dict {timestamp int}}
        message/<OwnRead>       {dict {timestamp int}}
        message/<Mentioned>     {dict {timestamp int}}
        message/<Readers>       {dict {timestamp int read_at int}}
        message/<CatchupDone>   {dict {count int}}
        message/<Tail>          {dict {timestamp int}}
        message/<Blocked>       {dict {from string reason string}}
        file/<Sweep>            {dict {done int total int}}
        file/<TrustedSenders>   {dict {senders {list {dict {}}}}}
        file/<Update>           {dict {id int direction string state string loaded int total int url string localpath string encrypted bool error string transport string peer string message int verified bool}}
        message/<UploadNeeded>  {dict {timestamp int path string}}
        file/<Transfer>         {dict {headers {map string} timeout_ms int max_bytes int}}
        file/<TransferCancel>   {dict {}}
        http/<Progress>         {dict {loaded int total int}}
        muc/<Presence>          {dict {occupant occupant}}
        muc/<Unavailable>       {dict {codes {list int} occupant occupant}}
        muc/<Left>              {dict {involuntary bool failed bool codes {list int}}}
        muc/<NickChanged>       {dict {self bool}}
        muc/<ConfigChanged>     {dict {codes {list int}}}
        muc/<VoiceRequest>      {dict {form form}}
        muc/<RoomInfo>          {dict {info room_info}}
        chatlist/<Item>         {dict {item chat_entry}}
        notify/<Notify>         {dict {timestamp int nick string unread int mention bool silent bool quiet bool spoiler bool edited bool file_duration int}}
        notify/<Settings>       {dict {muted bool mentions bool quiet bool}}
        notify/<Sealed>         {dict {chat string nick string name string kind string encrypted bool timestamp int silent bool mention bool quiet bool file_duration int again bool more int}}
        notify/<SealedRead>     {dict {chat string timestamp int}}
        push/<Refused>          {dict {public bool definitive bool retry int}}
        push/<Accepted>         {dict {public bool}}
        chatmail/<KeyChanged>   {dict {verified bool}}
        mtproto/<State>         {dict {emoji list key_hash base64 layer int ttl int verified bool}}
        mtproto/<Request>       {dict {date int}}
        mtproto/<Screenshot>    {dict {ids list}}
        matrix/<State>          {dict {encrypted bool attention int}}
        matrix/<KeyWithheld>    {dict {devices list}}
        matrix/<Sas>            {dict {emoji {list {dict {}}} decimal {list int}}}
        matrix/<BackupChanged>  {dict {enabled bool backed_up int total int key_held bool restored int}}
        blocking/<Changed>      {dict {list list}}
        blocking/<GatewayError> {dict {jids list}}
        ephemeral/<TimerChanged> {dict {seconds int}}
        polls/<Updated>         {dict {poll poll timestamp int}}
        polls/results           poll
        webxdc/<Update>         {dict {serial int}}
        mucsub/<Subscribed>     {dict {events list}}
        mucsub/<SubscriberChanged> {dict {subscribed bool}}
        disco/<Truncated>       {dict {received int}}
        captcha/<Challenge>     {dict {known bool form form media {map {dict {type string data string}}}}}
        roster/<Subscribe>      {dict {preauth bool}}
        search/<Services>       {dict {services {list service}}}
        storage/<Exported>      {dict {bytes int entries int accounts list}}
        storage/<Imported>      {dict {accounts list}}
        storage/<FoundPlaintext> {dict {keyrings list}}

        omemo/<TrustList>          {dict {trustList {list omemo_trust}}}
        omemo/<RoomStatus>         {dict {status omemo_room_status}}
        omemo/<MembersUnreachable> {dict {members {list {dict {}}} sent bool}}
        omemo/<BlindTrust>         {dict {value bool}}
        omemo/<Enabled>            {dict {value bool}}
        omemo/<ChatState>          {dict {state omemo_chat_state}}
        omemo/<TrustChanged>       {dict {device int}}
        omemo/<LinkVerified>       {dict {device int}}
        omemo/<LinkVerifyFailed>   {dict {device int}}
        history/<Received>          {dict {count int chats {list string} device int}}
        history/<Progress>          {dict {device int done int total int kept int}}
        history/<Pulled>            {dict {device int kept int}}
        history/<DeviceOutdated>    {dict {device int}}
        verify/<Session>            verify_session
        verify/<Undecided>          {dict {devices {list omemo_trust}}}
        omemo/<FingerprintChanged> {dict {device int}}
        omemo/<DecryptFailed>      {dict {device int}}
        omemo/<IdentityReady>      {dict {device int}}
        omemo/<Listed>             {dict {device int profiles list}}
        omemo/<NewDevice>          {dict {device int profiles list own bool}}
        omemo/<TrustSynced>        {dict {device_ids {list int}}}

        audio/<Volume>          {dict {volume double}}
        calls/<Incoming>        {dict {video bool}}
        calls/<Ended>           {dict {duration_ms int timestamp int video bool}}
        calls/<Failed>          {dict {duration_ms int timestamp int video bool}}
        calls/<Encryption>      {dict {device int}}
        calls/<Security>        {dict {device int sas_committed bool sas {list int} sas_emoji list sas_names list}}
        calls/<MediaOpen>       {dict {video bool data bool relay_only bool e2ee bool candidate_channel bool ice_servers {list ice_server}}}
        calls/<MediaAddScreen>  {dict {audio bool}}
        calls/<MediaKeyRingOpen> {dict {ratchet_window int failure_tolerance int key_ring_size int}}
        calls/<MediaFrameKey>   {dict {index int}}
        calls/<MediaFrameKeyIndex> {dict {index int}}
        calls/<MediaFrameRatchet> {dict {index int}}
        calls/<MediaFrameCryptor> {dict {enabled bool}}
        calls/<MediaData>       {dict {b64 string}}
        calls/<PeerState>       {dict {held bool audio_muted bool video_muted bool}}
        calls/<ScreenShare>     {dict {enabled bool}}
        calls/<ScreenWithCamera> {dict {enabled bool}}
        calls/<Renegotiated>    {dict {video_local bool video_remote bool rejected bool}}
        calls/<ConferenceInfo>  {dict {info conference_info}}
        meetings/<Invited>      {dict {meeting meeting}}
        webxdc/<Realtime>       {dict {data base64}}
        pubsub/<Notification>   {dict {items {list {dict {}}} retracted list}}
        microblog/<Post>        {dict {post microblog_post}}
        microblog/<Comment>     {dict {comment microblog_post}}
        microblog/<Attachments> {dict {attachment microblog_attachment}}
        chats/<SharedPins>      {dict {pins {list shared_pin}}}
        groupcall/<Changed>     {dict {active bool count int joined bool}}
        groupcall/<PeerJoined>  {dict {video bool}}
        groupcall/<Invited>     {dict {timestamp int video bool}}
        groupcall/<State>       {dict {hosted bool since int video bool camera bool muted bool deafened bool preview {dict {}} screen_preview {dict {}} focus {dict {}} declined list listen_off list screen bool unencrypted bool count int voice groupcall_voice keys {dict {index int missing list sas {list int} sas_emoji list sas_names list unknown list omemo {list {dict {device int verified bool}}} megolm {list {dict {}}} authenticated bool}} participants {list {dict {joined bool video bool device int sas {list int} sas_emoji list sas_names list encrypted bool audio_muted bool video_muted bool watching bool voice groupcall_voice}}}}}
        groupcall/<Started>     {dict {focus {dict {}}}}
        groupcall/<Joined>      {dict {focus {dict {}}}}
        groupcall/<AudioLevels> {dict {self double levels {list {dict {level double}}}}}
        groupcall/<ScreenShare> {dict {enabled bool self bool}}
        groupcall/<Warning>     {dict {status int}}
        groupcall/<StreamWatch> {dict {watching bool}}
        media/<HostCommand>     {dict {iceServers list on bool relayOnly bool e2ee bool volume double inputVolume double outputVolume double index int enabled bool ratchetWindowSize int failureTolerance int keyRingSize int sharedKey bool}}
        debugtap/<Stanza>       {dict {tap int stanza node}}
        sync/<Changed>          {dict {deleted bool ts int remote bool}}
        setting/<Changed>       {dict {synced bool dev int}}
        shared/<Update>         {dict {deleted bool item shared_item}}
    } \
    -argschemas {
        avatar/publish          {data base64 png base64}
        avatar/inject           {data base64}
        shared/put_blob         {data base64}
        storage/unlock          {key base64 deviceKey base64 mainKey base64 mainDeviceKey base64}
        storage/verify          {key base64 deviceKey base64}
        storage/set_pin         {deviceKey base64 mainDeviceKey base64}
        storage/set_device_key  {key base64 mainKey base64}
        storage/split           {deviceKey base64 mainKey base64 mainDeviceKey base64}
        http/upload             {data base64}
        push/decrypt_envelope   {envelope base64}
        muc/set_avatar          {data base64}
        file/set_thumbnail      {data base64}
        storage/encrypt         {key base64 deviceKey base64}
        webxdc/send_realtime    {data base64}
        file/upload             {data base64}
        webxdc/describe         {data base64}
        webxdc/file             {data base64}
        webxdc/inspect          {data base64}
    }

# -- helpers shared with entry-point dispatch ---------------------------

namespace eval ::tacky::core::wire {

# jlog configureDebug's options; anything else on the command line is a
# tacky_type option.
variable debug_flags {
    -debug-level -debug-file
    -libdatachannel-debug-level -rtcma-debug-level
    -rtcmv-debug-level -webrtc-debug-level
}

# Split an argv into {debugFlags backendArgs}. Both -foo and --foo spellings are
# accepted, for every option and not just the debug ones: tacky_type takes a
# single dash, so passing the rest through verbatim made --debug-file work and
# --config-dir an error. The rest still reach tacky_type, which rejects unknown
# options.
proc split_argv {argv} {
    set debug {}
    set rest {}
    foreach {k v} $argv {
        set norm -[string trimleft $k -]
        if {$norm in $::tacky::core::wire::debug_flags} {
            lappend debug $norm $v
        } else {
            lappend rest $norm $v
        }
    }
    return [list $debug $rest]
}

# A token goes back the way it came: a JSON number stays a number, anything
# else (a string token, "t1") is quoted -- spliced raw it made the reply
# frame invalid JSON, and the host's promise never resolved.
proc token_json {token} {
    if {[regexp {^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][-+]?[0-9]+)?$} $token]} {
        return $token
    }
    return [::tacky::core::json::string $token]
}

proc strip_dashes {d} {
    set out {}
    dict for {k v} $d { lappend out [string trimleft $k -] $v }
    return $out
}

proc wire_event {event} {
    string trim $event <>
}

proc tcl_event {event} {
    return <[string trim $event <>]>
}

# Keys pick up a dash; an event name picks up the <> the Tcl side switches on.
proc add_dashes {d} {
    set out {}
    dict for {k v} $d {
        if {$k eq "event"} { set v [tcl_event $v] }
        lappend out -$k $v
    }
    return $out
}

# The methods a frame may name (methods.tcl, generated from the schema).
source [file join [file dirname [info script]] methods.tcl]
variable admitted [dict create]
dict for {_mod _names} $methods {
    foreach _name $_names { dict set admitted $_mod/$_name 1 }
}
unset -nocomplain _mod _names _name

# An argument whose value Tcl runs as a command prefix: -command and -onerror
# are the transport's (dispatch sets them for a token and nothing else may),
# and a progress or callback key names a script the same way. No schema
# argument is spelt like one, so a frame carrying one is refused rather than
# have its value run.
proc callback_key {k} {
    expr {$k in {command onerror progress callback}
          || [string match *-callback $k] || [string match *_callback $k]
          || [string match *command $k] || [string match *Command $k]
          || [string match *Callback $k]}
}

# Why a frame's (module, method, args) may not be dispatched, or "".
proc refusal {module method d} {
    variable admitted
    if {![dict exists $admitted $module/$method]} {
        return "unknown method: $module $method"
    }
    if {[catch {dict size $d}]} {
        return "$module $method: the arguments are not an object"
    }
    foreach k [dict keys $d] {
        if {[callback_key $k]} {
            return "$module $method: argument \"$k\" is not accepted over the wire"
        }
    }
    # The schema's required arguments and the types it can check
    # (methods.tcl), so a method never meets an argument it cannot read.
    # A JSON null never gets here: dispatch drops a null member (unnull),
    # so a required one is missing and an optional one not given. "" is a
    # value (a draft's text, a setting's, a room subject cleared, [] and {}
    # as Tcl reads them).
    variable required
    variable argtypes
    foreach a [dict getdef $required $module/$method {}] {
        if {![dict exists $d $a]} {
            return "$module $method: missing argument \"$a\""
        }
    }
    dict for {a type} [dict getdef $argtypes $module/$method {}] {
        if {![dict exists $d $a]} continue
        set v [dict get $d $a]
        # "" is the empty list or object, a value of its type; for a scalar
        # it is no number or boolean, so a required one is missing and an
        # optional one skips the check, as hosts send it for "not given".
        if {$v eq "" && $type in {int double bool}} {
            if {$a in [dict getdef $required $module/$method {}]} {
                return "$module $method: missing argument \"$a\""
            }
            continue
        }
        switch -- $type {
            int       { set ok [string is entier -strict $v] }
            double    { set ok [string is double -strict $v] }
            bool      { set ok [string is boolean -strict $v] }
            list      { set ok [string is list $v] }
            list_int  { set ok [expr {[string is list $v] && [::tcl::mathop::& 1 {*}[lmap e $v { string is entier -strict $e }]]}] }
            list_dict { set ok [expr {[string is list $v] && [::tcl::mathop::& 1 {*}[lmap e $v { expr {![catch {dict size $e}]} }]]}] }
            dict      { set ok [expr {![catch {dict size $v}]}] }
        }
        if {!$ok} {
            return "$module $method: argument \"$a\" is not a valid [string map {_ " of "} $type]"
        }
    }
    return ""
}

# The emit side and the boot every host calls.

# Maps callback token -> schema key (e.g. "roster/get") so the emit path can
# serialise the result with the right schema.
variable token_schemas [dict create]

# $sink is a command prefix taking one complete JSON message. Install before
# creating tacky_type: the constructor emits for already-known accounts.
#
# The `tacky` command is an ensemble over the namespace ::tacky::core::wire::out;
# deleting that namespace removes the command with it.
proc install_emit {sink} {
    namespace eval ::tacky::core::wire::out [list variable sink $sink]
    namespace eval ::tacky::core::wire::out {
        namespace export emit
        namespace ensemble create -command ::tacky
        proc emit {module event args} {
            variable sink
            # Callback results/errors -> ["result", token, data] / ["error", token, msg ?, {condition, type, code}?]
            if {$module eq "callback" && [dict exists $args -token]} {
                set token [dict get $args -token]
                if {[dict exists $::tacky::core::wire::token_schemas $token]} {
                    set schema [dict get $::tacky::core::wire::token_schemas $token]
                    dict unset ::tacky::core::wire::token_schemas $token
                } else {
                    set schema $module/$event
                }
                set result [dict get $args -result]
                set token [::tacky::core::wire::token_json $token]
                if {$event eq "<Error>"} {
                    # What refused it (::tacky::xmpp::refusal, fail.tcl): a
                    # stanza error's condition and type, the library's own
                    # code. The fourth element, when there is any and the
                    # host asked for it (error_detail).
                    set refusal [::tacky::xmpp::refusal::current]
                    {*}$sink [::tacky::core::json::array \
                        [::tacky::core::json::string error] \
                        $token \
                        [::tacky::core::json::string $result] \
                        {*}[if {$::tacky::core::wire::error_detail && [dict size $refusal]} {
                            set pairs {}
                            dict for {k v} $refusal { lappend pairs $k [::tacky::core::json::string $v] }
                            list [::tacky::core::json::object {*}$pairs]
                        }]]
                } elseif {[llength $schema] == 2} {
                    # {schema field}: one value of the record, typed as it.
                    {*}$sink [::tacky::core::json::array \
                        [::tacky::core::json::string result] \
                        $token \
                        [::tacky::core::wire::jsonify convert_field {*}$schema $result]]
                } else {
                    {*}$sink [::tacky::core::json::array \
                        [::tacky::core::json::string result] \
                        $token \
                        [::tacky::core::wire::jsonify convert $schema $result string]]
                }
                return
            }
            # Broadcast events -> ["event", module, "Event", {args}]
            # $event stays bracketed as the schema key.
            set args [::tacky::core::wire::strip_dashes $args]
            set json_args [::tacky::core::wire::jsonify convert $module/$event $args]
            {*}$sink [::tacky::core::json::array \
                [::tacky::core::json::string event] \
                [::tacky::core::json::string $module] \
                [::tacky::core::json::string [::tacky::core::wire::wire_event $event]] \
                $json_args]
        }
    }
}

# Whether an error reply may have a fourth element: only for a host that says
# at its start that it reads one (boot's -error-detail 1, since 1.5.0). One
# written before takes three and may refuse a longer frame, as anotherim-js's
# checkInbound does, and its request would never be answered.
variable error_detail 0

# Bring the backend up behind $sink, a command prefix taking one complete JSON
# message; requests then go to dispatch. $args is the host's argv as it came:
# tacky_type's options and jlog's -debug-* flags, each spelt -x or --x
# (split_argv). Without a --debug-file the host's stdout is the only log
# sink, which on a service process is nowhere.
proc boot {sink args} {
    # Before backend: its constructor emits for the accounts it already knows.
    install_emit $sink
    lassign [split_argv $args] debug backendArgs
    variable error_detail
    set error_detail [string is true -strict [dict getdef $backendArgs -error-detail 0]]
    set backendArgs [dict remove $backendArgs -error-detail]
    # Before backend too: its constructor logs.
    jlog configureDebug {*}$debug
    # ::tacky::backend, not backend: inside this namespace the bare name would make
    # ::tacky::core::wire::tacky::backend, and dispatch and the hosts call ::tacky::backend.
    tacky_type create ::tacky::backend {*}$backendArgs
}

# Surrogates the JSON parser left as characters: a high one followed by a
# low one is the pair's character (the parser does not always join them), and
# any other is U+FFFD, as a UTF-8 decoder would read it. Only called when
# there is one, which a frame from a host almost never has.
proc scrub_surrogates {s} {
    while {[regexp -indices {[\uD800-\uDBFF][\uDC00-\uDFFF]} $s m]} {
        lassign $m a b
        scan [string index $s $a] %c hi
        scan [string index $s $b] %c lo
        set s [string replace $s $a $b \
            [format %c [expr {0x10000 + (($hi - 0xD800) << 10) + ($lo - 0xDC00)}]]]
    }
    regsub -all {[\uD800-\uDFFF]} $s \uFFFD
}

# What dispatch has the parser read a JSON null as: a lone surrogate, which
# no JSON string gives (json.c), so null is told from the string "null".
variable null_mark \uDFFF

# A parsed frame with its nulls placed: a member of the arguments object
# whose value is null is not given, so it is dropped (and a required one is
# then refused as missing); a null anywhere else is the word `null`, as the
# backend has always read it. Before scrub_surrogates, which would make the
# mark U+FFFD.
proc unnull {parts} {
    variable null_mark
    if {[string first $null_mark $parts] < 0} { return $parts }
    set d [lindex $parts 2]
    if {[llength $parts] > 2 && ![catch {dict size $d}]} {
        dict for {k v} $d {
            if {$v eq $null_mark} { dict unset d $k }
        }
        lset parts 2 $d
    }
    string map [list $null_mark null] $parts
}

# Dispatch one JSON request array.
#   ["chatlist","search",{"acc":"a@b"},5] -> backend chatlist search -acc a@b (token 5)
proc dispatch {msg} {
    variable null_mark
    set parts [::tacky::core::json::parse -null $null_mark $msg]
    # Both looks below read the parsed frame as one string, which makes a
    # copy of all of it: taken only when the text itself could have given a
    # null or a surrogate (the word null, a \u escape of one, or one as a
    # character), which a host's frame almost never does.
    if {[string first null $msg] >= 0
            || [regexp -nocase {\\u[d][89a-f]|[\uD800-\uDFFF]} $msg]} {
        set parts [unnull $parts]
        # A lone UTF-16 surrogate (JSON.stringify writes one for a string cut
        # with .slice, and tcllib's parser decodes `\ud83d` to it) is no
        # character: stored, it made every reply and event that later carried
        # the text unencodable.
        if {[regexp {[\uD800-\uDFFF]} $parts]} {
            set parts [scrub_surrogates $parts]
        }
    }
    set module [lindex $parts 0]
    set method [lindex $parts 1]
    # Optional token (4th element) -> wire up -command/-onerror internally.
    set token [lindex $parts 3]
    # Only what the schema names for hosts, and never a command prefix: every
    # key becomes an option, and backend runs -command, -onerror and their kin
    # as Tcl, so an unchecked frame is a Tcl eval for whoever can write one
    # (a webview's script, in the Tauri shell).
    set why [refusal $module $method [lindex $parts 2]]
    if {$why ne ""} {
        if {$token eq ""} {
            return -code error $why
        }
        tacky emit callback <Error> -token $token -result $why
        return
    }
    # backend never sees a decode failure (or a refusal, above), so tacky_call
    # cannot route it; answer the token here. Nothing times out a request, so
    # an escaping throw would hang the caller.
    if {[catch {
        add_dashes [jsonify decode_args $module/$method [lindex $parts 2]]
    } args]} {
        if {$token eq ""} {
            return -code error $args
        }
        tacky emit callback <Error> -token $token -result $args
        return
    }
    if {$token ne ""} {
        # Only a known schema is worth recording: an unknown key serialises
        # the same either way, and a method that never replies (a notify
        # such as retry_upload) would pin its entry forever.
        if {[jsonify has_schema $module/$method]} {
            variable token_schemas
            # A `field` request answers one value of the dict the schema
            # describes: recorded with the field, to type just that.
            if {[dict exists $args -field]} {
                dict set token_schemas $token [list $module/$method [dict get $args -field]]
            } else {
                dict set token_schemas $token $module/$method
            }
        }
        dict set args -command \
            [list tacky emit callback <Result> -token $token -result]
        dict set args -onerror \
            [list tacky emit callback <Error> -token $token -result]
    }
    # tacky_call, not backend: it routes a synchronous error to -onerror, and lets a
    # tokenless one reach bgerror instead of dropping it -- all but a refusal
    # for a module the account's client was built without (errorcode TACKY
    # TIER: the call tier's client, while the main tier is closed), which a
    # notify the page sends as the tier switches under it meets: what it
    # asked of the module is the full client's, which starts afresh. And
    # a notify to a protocol this build leaves out (errorcode TACKY
    # NOT_BUILT, since 1.3.0): logged and dropped, as it would do nothing.
    if {$token ne ""} {
        return [tacky_call ::tacky::backend $module $method {*}$args]
    }
    set code [catch {tacky_call ::tacky::backend $module $method {*}$args} result opts]
    if {$code == 1 && [lrange [dict getdef $opts -errorcode {}] 0 1] in {{TACKY TIER} {TACKY NOT_BUILT}}} {
        ::jlog debug "tacky::core::wire: $module $method dropped: $result"
        return
    }
    if {$code == 0} { return $result }
    return -options $opts $result
}
}

# At load, not from boot: a test that only dispatches still wants background
# errors in jlog, and a host embedding us has no console to lose them to.
tacky_install_bgerror
