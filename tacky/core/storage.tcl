# storage.tcl - the package `tacky::core::storage`, Tacky's local store:
# `tacky_store` over the sqlite3 Tcl package.
#
# One SQLite (SQLCipher) file per store, opened, keyed and checked here; the
# modules hold a `tacky_store` and call typed methods, or run their own SQL
# through `$store db` (messagestore, backup). A write is a list of ops -- Tcl
# dicts built by the `::tacky::core::storage::op_*` procs -- applied in one
# transaction by `submit`; the sqlite3 package commits before returning, so
# durability is the connection's business (`$conn
# durable`), not this file's.
#
# Layering:
#
#   sqlite3               the Tcl package over the SQLCipher amalgamation
#                         (ext/sqlite3)
#   tacky::core::storage  this file: the schema, one method per read, one arm
#                         per op; no JSON, no base64
#   backend modules       business logic, no storage vocabulary
#
# The ops, each -> one op dict for `$store submit`:
#
#   ::tacky::core::storage::op_app_put MODULE KEY VALUE        app-wide state, VALUE bytes
#   ::tacky::core::storage::op_app_delete MODULE KEY
#   ::tacky::core::storage::op_module_put ACCOUNT MODULE KEY VALUE    an account's, bytes
#   ::tacky::core::storage::op_module_put_text ACCOUNT MODULE KEY TEXT  the same, as UTF-8
#   ::tacky::core::storage::op_module_delete ACCOUNT MODULE KEY
#   ::tacky::core::storage::op_otr_key_put ACCOUNT KEY CREATED   the account's OTR
#       key on this device (otr_key: the private format, a timestamp)
#   ::tacky::core::storage::op_otr_fingerprint_put ACCOUNT PEER FP TRUST FIRST LAST
#       one peer fingerprint's row (otr_fingerprint), replaced whole
#   ::tacky::core::storage::op_mtproto_chat_put ACCOUNT CHAT FIELDS
#       an MTProto secret chat's row (mtproto_chat), replaced whole; FIELDS a
#       dict of chat_id peer access_hash role owner state created state_blob
#   ::tacky::core::storage::op_mtproto_chat_delete ACCOUNT CHAT
#       the chat's row and its files' rows
#   ::tacky::core::storage::op_mtproto_file_put ACCOUNT FIELDS
#       one file reference of a secret chat (mtproto_file), replaced whole
#   ::tacky::core::storage::op_mtproto_files_delete ACCOUNT CHAT
#       every file reference of a secret chat (its keys and IVs)
#   ::tacky::core::storage::op_account_settings ACCOUNT ?-resource R? ?-password P?
#       ?-host H? ?-port N? ?-tls T? ?-enabled B? ?-fast_token T? ?-oauth_token T? ..
#                                                  only the fields given change
#   ::tacky::core::storage::op_account_remove ACCOUNT
#   ::tacky::core::storage::op_roster_put ACCOUNT BARE ?-name N? ?-subscription S?
#       ?-ask A? ?-groups LIST? ?-approved B?
#   ::tacky::core::storage::op_roster_remove ACCOUNT BARE
#   ::tacky::core::storage::op_roster_clear ACCOUNT
#   ::tacky::core::storage::op_roster_version ACCOUNT VERSION
#   ::tacky::core::storage::op_pep_put ACCOUNT PUBLISHER NODE ITEM PAYLOAD ?AT_MS?
#   ::tacky::core::storage::op_pep_remove ACCOUNT PUBLISHER NODE ITEM
#   ::tacky::core::storage::op_pep_clear ACCOUNT PUBLISHER NODE
#
# Bytes cross as Tcl byte arrays and are bound as BLOBs by name (`@value`), so
# a value that has grown a string representation on the way still lands as
# the bytes it is; the tables are STRICT and would refuse text in a BLOB
# column otherwise.
#
# Errors carry -errorcode {TACKY tacky::core::storage <code> <NAME>}, the
# shape the C extension this replaces used, so
# `[lindex $::errorCode 3] eq "WRONG_KEY"` in the callers keeps working.
#
#   ::tacky::core::storage::new_message_id DB   a fresh chat_message.id, made
#                                               with DB's randomness
#   ::tacky::core::storage::prepare_jids DB     every JID of DB's rows in its
#                                               prepared form (MigrateJids),
#                                               whether or not it was done
#   ::tacky::core::storage::move_chat DB ACCOUNT OLD NEW
#                                               an account's chat OLD moved
#                                               whole to the chat NEW (every
#                                               table keyed by a chat), in
#                                               the caller's transaction
#   ::tacky::core::storage::fail NAME MESSAGE   raise with that errorcode, NAME
#                                               one of ARG OPEN WRONG_KEY CORRUPT
#                                               SCHEMA BACKEND NOT_FOUND
#                                               DUPLICATE_ACCOUNT CLOSED NEWER
#
# A store a later release line wrote is refused with NEWER and the words
# "written by a newer libtacky" (NewerStore), the file left as it was.

package require sqlite3
package require tacky::core::type
package require tacky::core::clock

package provide tacky::core::storage 0.1

namespace eval ::tacky::core::storage {
    # PRAGMA user_version of a file this code writes. The schema was reset
    # with the move to the sqlite3 package at v1: a
    # fresh file gets the whole schema, a file
    # at a version since the reset is brought up step by step (MIGRATIONS
    # below), and a file at any other version -- a store from an earlier
    # alpha at 12 or below, or something newer -- is refused, to be deleted
    # by hand rather than migrated.
    variable SCHEMA_VERSION 5

    # The release line whose schema this code writes, kept in the store
    # (app_state LINE_MARK) by every open: 12 for the 1.2 line (since
    # 1.2.27), 13 for this one. A store marked by a later line is refused
    # (NEWER), as one at a later user_version is: a line may change the
    # schema in place at one user_version, as 1.3 did at 5, and an older
    # build reads such a store half (1.2's chat list
    # names an index 1.3 shaped otherwise, and every `chatlist get` failed).
    # A later line that adds columns names them in its own NEWER_COLUMNS for
    # the builds of its own before the mark; this line has none such.
    variable STORE_LINE 13
    variable LINE_MARK {storage store_line}
    variable NEWER_COLUMNS {}

    # The error names and their codes, as tackystorage.c numbered them;
    # NEWER after them.
    variable Codes {
        ARG 1 OPEN 2 WRONG_KEY 3 CORRUPT 4 SCHEMA 5
        BACKEND 7 NOT_FOUND 8 DUPLICATE_ACCOUNT 9 CLOSED 10 NEWER 11
    }
}

proc ::tacky::core::storage::fail {name msg} {
    variable Codes
    return -code error -errorcode [list TACKY tacky::core::storage [dict get $Codes $name] $name] $msg
}

# ---- the schema --------------------------------------------------------------
#
# Pure DDL, every statement idempotent, so the same text creates a fresh file
# and fills in whatever an older file lacks. The per-connection pragmas
# (foreign_keys, synchronous, busy_timeout) are set at open, not here: set in
# DDL they would apply once, at creation.

set ::tacky::core::storage::SCHEMA_SQL {
    -- accounts: the storage owns the bare JID -> id mapping; callers never
    -- invent an id. The connection settings are real columns because they
    -- are read to decide what to dial and `enabled` is queried on its own.
    CREATE TABLE IF NOT EXISTS accounts (
        id        INTEGER PRIMARY KEY,
        bare_jid  TEXT    NOT NULL UNIQUE,
        created_at INTEGER NOT NULL,
        -- The resource to bind, or NULL to let the server assign one.
        resource  TEXT,
        enabled   INTEGER NOT NULL DEFAULT 0 CHECK (enabled IN (0,1)),
        -- NULL means "no stored credential", not the same as an empty one.
        password  TEXT,
        -- An RFC 7395 WebSocket endpoint; NULL dials TCP.
        websocket_url TEXT,
        -- A TCP endpoint named by hand; all NULL means look the domain up.
        host TEXT,
        port INTEGER CHECK (port IS NULL OR (port BETWEEN 1 AND 65535)),
        tls  TEXT CHECK (tls IS NULL OR tls IN ('starttls', 'direct')),
        -- A SOCKS5 proxy every connection of the account goes through,
        -- socks5://[user:pass@]host:port; NULL dials directly. tor 1 goes
        -- through Tor, at proxy or at 127.0.0.1:9050 when proxy is NULL;
        -- i2p 1 through I2P, at proxy or at 127.0.0.1:4447. Not both.
        proxy TEXT,
        tor  INTEGER CHECK (tor IS NULL OR tor IN (0,1)),
        i2p  INTEGER CHECK (i2p IS NULL OR i2p IN (0,1)),
        -- The sign-in protocol (since 1.3.7): 0 RFC 6120 SASL only, 1
        -- XEP-0388 SASL2 only, NULL (every row stored before 1.3.8) SASL2
        -- when offered, held to sasl_pin.
        sasl2 INTEGER CHECK (sasl2 IS NULL OR sasl2 IN (0,1)),
        -- This device's XEP-0388 user-agent id and its XEP-0484 FAST token
        -- with the mechanism it was issued for, the server's expiry and the
        -- count of its last presentation (the next one sends one more).
        user_agent_id TEXT,
        fast_token TEXT,
        fast_token_mechanism TEXT,
        fast_token_expiry TEXT,
        fast_token_count INTEGER CHECK (fast_token_count IS NULL OR fast_token_count >= 0),
        -- An XEP-0493 OAuth access token the account signs in with when it
        -- has no FAST token, the refresh token that renews it, the token
        -- endpoint that does, and the client id (and secret) both were
        -- issued to.
        oauth_token TEXT,
        oauth_refresh_token TEXT,
        oauth_token_endpoint TEXT,
        oauth_client_id TEXT,
        -- The secret registration issued with the client id, for a server
        -- that takes no public client (client_secret_post).
        oauth_client_secret TEXT,
        -- What the account signed in with before (since 1.3.8), the
        -- session's -sasl-pin as text: {sasl2 0|1 mechanism plain|scram|plus
        -- cb ... ssdp 0|1}; NULL for nothing yet. Only grows, but by the
        -- host's word.
        sasl_pin TEXT
    ) STRICT;

    CREATE TABLE IF NOT EXISTS roster (
        account_id   INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        bare_jid     TEXT    NOT NULL,
        name         TEXT,
        subscription TEXT    NOT NULL,
        ask          TEXT,
        groups       TEXT    NOT NULL DEFAULT '',  -- newline-separated
        -- RFC 6121 pre-approval flag.
        approved     INTEGER NOT NULL DEFAULT 0 CHECK (approved IN (0,1)),
        PRIMARY KEY (account_id, bare_jid)
    ) STRICT;

    -- The roster version string: what turns a roster fetch on every connect
    -- into a no-op.
    CREATE TABLE IF NOT EXISTS roster_meta (
        account_id INTEGER PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
        version    TEXT
    ) STRICT;

    -- PEP/pubsub payloads. OMEMO device bundles live here.
    CREATE TABLE IF NOT EXISTS pep_items (
        account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        publisher  TEXT    NOT NULL,
        node       TEXT    NOT NULL,
        item_id    TEXT    NOT NULL,
        payload    BLOB    NOT NULL,
        at         INTEGER NOT NULL,
        PRIMARY KEY (account_id, publisher, node, item_id)
    ) STRICT;

    -- Opaque per-module, per-account state; OMEMO ratchet state above all.
    -- Storing a message and the ratchet write that decrypted it in one
    -- `submit` is what stops a crash between the two from making every
    -- later message from that device undecryptable.
    CREATE TABLE IF NOT EXISTS module_state (
        account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        module     TEXT    NOT NULL,
        key        TEXT    NOT NULL,
        value      BLOB    NOT NULL,
        PRIMARY KEY (account_id, module, key)
    ) STRICT;

    -- Opaque state of the installation rather than of an account. A table
    -- of its own rather than module_state with a NULL account_id: SQLite
    -- does not treat NULLs as equal in a primary key, so every write would
    -- add a row.
    CREATE TABLE IF NOT EXISTS app_state (
        module TEXT NOT NULL,
        key    TEXT NOT NULL,
        value  BLOB NOT NULL,
        PRIMARY KEY (module, key)
    ) STRICT;

    -- OTR's two tables, unused since OTR was removed (2026-10-01; the
    -- otr-v3-secret-chats branch keeps it): a store made before keeps its
    -- key and fingerprints here untouched, and Migrate below tells this
    -- schema from the first alpha's by otr_fingerprint, so both stay.
    -- The account's long-term DSA key.
    CREATE TABLE IF NOT EXISTS otr_key (
        account_id  INTEGER PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
        dsa_private BLOB    NOT NULL,
        created_ts  INTEGER NOT NULL
    ) STRICT;

    -- Every peer fingerprint seen, with the user's verification of it; keyed
    -- by the peer's bare JID, since the key behind a session is the person's.
    CREATE TABLE IF NOT EXISTS otr_fingerprint (
        account_id    INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        peer_bare     TEXT    NOT NULL,
        fingerprint   TEXT    NOT NULL,
        trust         TEXT    NOT NULL,
        first_seen_ts INTEGER NOT NULL,
        last_seen_ts  INTEGER NOT NULL,
        PRIMARY KEY (account_id, peer_bare, fingerprint)
    ) STRICT;
}

# Chat history as the client keeps it: a sparse,
# hole-marked cache of each conversation's archive, the tables
# messagestore.tcl runs its SQL against. Every text column is NOT NULL
# DEFAULT '': the client treats absent and empty alike.
set ::tacky::core::storage::HISTORY_SQL {
    CREATE TABLE IF NOT EXISTS chat_message (
        account_id    INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        -- The conversation, verbatim: a bare JID, or room@muc?join for a room.
        chat_jid      TEXT    NOT NULL,
        -- Chat-local microsecond stamp; unique within a chat, the display order.
        timestamp     INTEGER NOT NULL,
        from_jid      TEXT    NOT NULL DEFAULT '',
        from_resource TEXT    NOT NULL DEFAULT '',
        body          TEXT    NOT NULL DEFAULT '',
        -- XEP-0359 stanza-id; '' until the server hands one out.
        server_id     TEXT    NOT NULL DEFAULT '',
        -- Our own send's <message id>; '' for anything we did not send.
        own_id        TEXT    NOT NULL DEFAULT '',
        origin_id     TEXT    NOT NULL DEFAULT '',
        occupant_id   TEXT    NOT NULL DEFAULT '',
        -- XEP-0308: stamp of the applied edit, the last-writer-wins guard,
        -- with the clock it is on and its mark (v3, PATCH_CLOCK_SQL).
        edited_ts     INTEGER NOT NULL DEFAULT 0,
        edited_clock  TEXT    NOT NULL DEFAULT '',
        edited_after  INTEGER NOT NULL DEFAULT 0,
        -- XEP-0424: tombstone, sticky once set.
        retracted     INTEGER NOT NULL DEFAULT 0 CHECK (retracted IN (0,1)),
        reply_id      TEXT    NOT NULL DEFAULT '',
        reply_to      TEXT    NOT NULL DEFAULT '',
        raw_xml       TEXT    NOT NULL DEFAULT '',
        -- 'message', or 'hole': unfetched history may exist here.
        kind          TEXT    NOT NULL DEFAULT 'message' CHECK (kind IN ('message','hole')),
        -- '' = the server has it; 'pending' / 'uploading' / 'failed' = ours,
        -- server state unknown.
        server_status TEXT    NOT NULL DEFAULT '',
        -- Far-side progress from XEP-0184/0333: 'none' | 'delivered' | 'read'.
        remote_status TEXT    NOT NULL DEFAULT 'none',
        -- Intended encryption, stamped at send time: '' or 'omemo'.
        encryption    TEXT    NOT NULL DEFAULT '',
        -- Fingerprint of the OMEMO identity that decrypted this row, or ''.
        sender_fp     TEXT    NOT NULL DEFAULT '',
        -- The OMEMO versions of the row (OMEMO_COLUMNS): a Tcl list of
        -- `v2` and `legacy`, '' when unknown.
        omemo_profiles TEXT   NOT NULL DEFAULT '',
        -- The room members an OMEMO send of ours left out (OMEMO_COLUMNS):
        -- a Tcl list of bare JIDs, '' when it left out no one.
        omemo_left_out TEXT   NOT NULL DEFAULT '',
        fail_reason   TEXT    NOT NULL DEFAULT '',
        mentions_me   INTEGER NOT NULL DEFAULT 0 CHECK (mentions_me IN (0,1)),
        -- Tcl list of attachment dicts; '' for a plain text message.
        attachments   TEXT    NOT NULL DEFAULT '',
        -- A call that ended, logged like a message: a Tcl dict, or ''.
        call          TEXT    NOT NULL DEFAULT '',
        -- A forwarded message's header: a Tcl dict, or ''.
        forward       TEXT    NOT NULL DEFAULT '',
        -- XEP-0201: the thread this row belongs to ('' = the timeline)
        -- and the thread it branched from.
        thread        TEXT    NOT NULL DEFAULT '',
        thread_parent TEXT    NOT NULL DEFAULT '',
        -- The kinds of media the row carries (MEDIA.md §3): a
        -- space-separated set of image video audio file webxdc link.
        media         TEXT    NOT NULL DEFAULT '',
        -- Mentions (XEP-0372, XEP-0513): a Tcl list of Mention dicts
        -- (begin end uri, and kind jid occupant_id role noping active where
        -- set), the offsets indexing `body` (v2).
        mentions      TEXT    NOT NULL DEFAULT '',
        -- An invitation the row is (message.tcl, "Invites"): a Tcl dict of
        -- a group chat's (kind room) or a group call's (kind call), or ''; its
        -- room, its XEP-0482 id and what became of it ('' pending, declined,
        -- joined, missed, elsewhere, ended), as columns so a room's or an
        -- invite's rows are found when it moves (INVITE_COLUMNS).
        invite        TEXT    NOT NULL DEFAULT '',
        invite_room   TEXT    NOT NULL DEFAULT '',
        invite_id     TEXT    NOT NULL DEFAULT '',
        invite_state  TEXT    NOT NULL DEFAULT '',
        -- OMEMO messages this device cannot read (v4, UNREADABLE_SQL):
        -- 'not_for_us', 'crypto' or (since 1.0.0-alpha12) 'unknown_sender'
        -- on a placeholder row (one live message, shown as itself), 'run'
        -- on a chat's run row for one day, whose
        -- counts are the Tcl dict in unreadable_run; '' on every other row.
        unreadable     TEXT   NOT NULL DEFAULT '',
        unreadable_run TEXT   NOT NULL DEFAULT '',
        -- A notice the row is, written by tacky and not by anyone in the
        -- chat (NOTICE_COLUMNS): a Tcl dict with its `type` (since
        -- 1.0.0-beta4 `omemo_session`), or '' on every other row.
        notice         TEXT   NOT NULL DEFAULT '',
        -- A location the row shares (XEP-0080 in a message, or a geo: URI
        -- body; LOCATION_COLUMNS): a Tcl dict {lat lon accuracy text}, or
        -- '' on every other row (since 1.0.0-beta8).
        location       TEXT   NOT NULL DEFAULT '',
        -- A XEP-0449 sticker (STICKER_COLUMNS, since 1.0.6): 1 on a row
        -- whose <file-sharing/> came (or went) beside a <sticker/>, with
        -- the pack id its pack attribute named ('' for none), and
        -- (since 1.0.8) the pack's import URI ('' for none known).
        sticker        INTEGER NOT NULL DEFAULT 0 CHECK (sticker IN (0,1)),
        sticker_pack   TEXT   NOT NULL DEFAULT '',
        sticker_pack_uri TEXT NOT NULL DEFAULT '',
        -- Why a send failed, in the words of whatever refused it (FAIL_COLUMNS,
        -- since 1.1): the upload's, the server's error <text/>, the
        -- encryption's; '' when nothing said, and on every row not failed.
        fail_text      TEXT   NOT NULL DEFAULT '',
        -- 1 on a message sent or received silently (https://ns.another.im/hints/0,
        -- docs/protocol/hints-0.md; SILENT_COLUMNS, since 1.1.4): its
        -- alert is quiet.
        silent         INTEGER NOT NULL DEFAULT 0 CHECK (silent IN (0,1)),
        -- Attached captions and richer content (CONTENT_COLUMNS, since
        -- 1.1.5): a caption's <attach-to/> id (XEP-0367) and, once folded
        -- into the media row it names, that row's stamp (the caption row is
        -- then hidden from pages, unread counts and the chat list); our own
        -- media row's caption and album sources still to send (`attach`, a
        -- Tcl dict); a poll (urn:fluux:poll:0 since 1.2.0, https://ns.another.im/poll/0
        -- before), a contact card and spans (https://ns.another.im/contact/0, spans:0)
        -- as Tcl dicts. A store of 1.1.5-rc1 also has
        -- a `dice` column (https://ns.another.im/dice/0, gone since 1.1.5): nothing
        -- reads or writes it, and its rows show their body, "🎲 4".
        attach_to      TEXT   NOT NULL DEFAULT '',
        attached_ts    INTEGER NOT NULL DEFAULT 0,
        attach         TEXT   NOT NULL DEFAULT '',
        poll           TEXT   NOT NULL DEFAULT '',
        contact        TEXT   NOT NULL DEFAULT '',
        spans          TEXT   NOT NULL DEFAULT '',
        -- XEP-0511 link previews the sender attached (LINKMETA_COLUMNS,
        -- since 1.1.6): a Tcl list of LinkMetadata dicts, '' for none.
        link_metadata  TEXT   NOT NULL DEFAULT '',
        -- XEP-0439 quick responses the sender offered (QUICK_COLUMNS,
        -- since 1.1.7): a Tcl dict {actions {...} responses {...} ts T
        -- clock C}, ts and clock those of the correction that set it (0
        -- for the message's own), '' for none.
        quick          TEXT   NOT NULL DEFAULT '',
        -- XEP-0466 ephemeral messages (EPHEMERAL_COLUMNS, since 1.1.9): the
        -- timer in seconds the message came or went with (0 for none) and,
        -- once its countdown runs, when it ends (microseconds; 0 while it
        -- does not). At that stamp the row is deleted (messages/ephemeral.tcl).
        eph_ttl        INTEGER NOT NULL DEFAULT 0,
        eph_expires    INTEGER NOT NULL DEFAULT 0,
        -- The row's own id (MESSAGE_ID_COLUMNS, since 1.2.0): opaque,
        -- unique within the account's store, given when the row is written
        -- and never changed while it lives, though its stamp may move; ''
        -- on a hole. What the API names a message by.
        id             TEXT   NOT NULL DEFAULT '',
        -- The <message id> a one-to-one or private message came with when
        -- it is neither its origin-id nor our own id (WIRE_ID_COLUMNS,
        -- since 1.2.0): what XEP-0424 5.2, XEP-0308 and XEP-0444 name such
        -- a message by; '' on every other row.
        wire_id        TEXT   NOT NULL DEFAULT '',
        -- A room's moderation of the message (XEP-0425; MODERATION_COLUMNS,
        -- since 1.2.6): the moderator as the room named them (usually
        -- room@service/nick) and the reason given, kept on the tombstone so
        -- a reload or a moderation filed in the archive still tells them;
        -- '' on every other row, a sender's own retraction included.
        moderated_by   TEXT   NOT NULL DEFAULT '',
        retract_reason TEXT   NOT NULL DEFAULT '',
        -- The OMEMO device id of our own device that handed the row over
        -- (https://ns.another.im/history/0, history.tcl;
        -- TRANSFER_COLUMNS, since 1.3.0), 0 on every row this device
        -- received or wrote itself.
        transferred_from INTEGER NOT NULL DEFAULT 0,
        -- 1 on a reply whose body holds no compatibility quote
        -- (REPLY_FALLBACK_COLUMNS, since 1.3.0): the range the sender
        -- marked with XEP-0428 <fallback for='urn:xmpp:reply:0'/> was taken
        -- out, or the reply is a send of ours, whose quote the body never
        -- held; 0 on every other row.
        reply_fallback INTEGER NOT NULL DEFAULT 0 CHECK (reply_fallback IN (0,1)),
        -- 1 on a XEP-0382 spoiler (SPOILER_COLUMNS, since 1.3.10): the
        -- whole message is hidden until the reader asks for it, with the
        -- hint it came or went with ('' for none).
        spoiler        INTEGER NOT NULL DEFAULT 0 CHECK (spoiler IN (0,1)),
        spoiler_hint   TEXT   NOT NULL DEFAULT '',
        -- Why a row already read is unread again (UNREAD_AGAIN_COLUMNS,
        -- since 1.4.0; docs/corrections.md): 'late' or
        -- 'changed', set by a peer's XEP-0308 correction that came long
        -- after the message or changed much of it, until the row is read
        -- again here (messagestore clearUnreadAgain); '' on every other
        -- row. Local: no read point moves and nothing is sent.
        unread_again   TEXT   NOT NULL DEFAULT '',
        -- 1 on an OMEMO placeholder that counts as unread
        -- (UNREADABLE_LIVE_COLUMNS, since 1.5.0); 0 on every other row.
        unreadable_live INTEGER NOT NULL DEFAULT 0,
        -- 1 on a line of ours its room has shown with no stanza-id
        -- (ROOM_SHOWN_COLUMNS, since 1.5-rc7); 0 on every other row.
        room_shown     INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (account_id, chat_jid, timestamp)
    ) STRICT;
    @UNREAD_AGAIN_INDEX@
    @MESSAGE_ID_INDEX@
    @WIRE_ID_INDEX@

    CREATE INDEX IF NOT EXISTS chat_message_server_id
        ON chat_message (account_id, chat_jid, server_id) WHERE server_id != '';
    CREATE INDEX IF NOT EXISTS chat_message_own_id
        ON chat_message (account_id, chat_jid, own_id) WHERE own_id != '';
    CREATE INDEX IF NOT EXISTS chat_message_origin_id
        ON chat_message (account_id, chat_jid, origin_id) WHERE origin_id != '';
    CREATE INDEX IF NOT EXISTS chat_message_hole
        ON chat_message (account_id, chat_jid, timestamp) WHERE kind = 'hole';
    CREATE INDEX IF NOT EXISTS chat_message_pending
        ON chat_message (account_id, own_id) WHERE own_id != '';
    CREATE INDEX IF NOT EXISTS chat_message_thread
        ON chat_message (account_id, chat_jid, thread) WHERE thread != '';
    -- The media browser's paging order.
    CREATE INDEX IF NOT EXISTS chat_message_media
        ON chat_message (account_id, chat_jid, timestamp) WHERE media != '';
    @INVITE_INDEX@
    @PENDING_INDEX@
    @OWN_UNREAD_INDEX@
    @CONTENT_SQL@
    @EPHEMERAL_INDEX@
    @SWEEP_INDEX@

    -- Full-text index behind `search`; external content, so the triggers
    -- below are load-bearing.
    CREATE VIRTUAL TABLE IF NOT EXISTS chat_fts USING fts5(
        body,
        content = chat_message,
        content_rowid = rowid,
        tokenize = 'unicode61'
    );

    @FTS_TRIGGERS@

    -- XEP-0444 reactions: one row per (message, reactor), keyed by the wire
    -- target id so a reaction that arrives before its target is kept.
    CREATE TABLE IF NOT EXISTS message_reaction (
        account_id   INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        chat_jid     TEXT    NOT NULL,
        target_id    TEXT    NOT NULL,
        sender_id    TEXT    NOT NULL,
        sender_label TEXT    NOT NULL DEFAULT '',
        is_own       INTEGER NOT NULL DEFAULT 0 CHECK (is_own IN (0,1)),
        emojis       TEXT    NOT NULL DEFAULT '',
        ts           INTEGER NOT NULL,
        -- The clock ts is on and its mark (v3, PATCH_CLOCK_SQL).
        clock        TEXT    NOT NULL DEFAULT '',
        after_ts     INTEGER NOT NULL DEFAULT 0,
        -- Who sealed the set (since 1.5.0-rc2, messagestore applyReaction):
        -- the bare JID whose device did, `-` for one that came or went in
        -- the clear, '' not known (an older version's, a Matrix event's).
        seal         TEXT    NOT NULL DEFAULT '',
        PRIMARY KEY (account_id, chat_jid, target_id, sender_id)
    ) STRICT;

    -- The v2 tables (MESSAGE_PATCH_SQL), fresh files get them here too.
    @MESSAGE_PATCH_SQL@

    -- And v3's (PATCH_CLOCK_SQL).
    @PATCH_CLOCK_SQL@

    -- And v4's (UNREADABLE_SQL).
    @UNREADABLE_SQL@
    @UNREADABLE_LIVE_INDEX@
    @COUNTED_LIVE_INDEX@

    -- And v5's (REVISION_SQL), and the cleared rows (ARCHIVE_SQL).
    @REVISION_SQL@
    @ARCHIVE_SQL@
    @DELETED_SQL@
    @STICKER_SQL@
    @MTPROTO_SQL@
    @READER_SQL@

    -- How far we have read each chat ourselves.
    CREATE TABLE IF NOT EXISTS chat_own_read (
        account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        chat_jid   TEXT    NOT NULL,
        read_ts    INTEGER NOT NULL DEFAULT 0,
        read_id    TEXT    NOT NULL DEFAULT '',
        PRIMARY KEY (account_id, chat_jid)
    ) STRICT;

    -- Per-chat notification policy; a row exists only where the user
    -- overrode the default.
    CREATE TABLE IF NOT EXISTS chat_notify (
        account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        chat_jid   TEXT    NOT NULL,
        muted      INTEGER NOT NULL DEFAULT 0 CHECK (muted IN (0,1)),
        mentions   INTEGER NOT NULL DEFAULT 1 CHECK (mentions IN (0,1)),
        PRIMARY KEY (account_id, chat_jid)
    ) STRICT;

    -- XEP-0491 WebXDC: the state updates of an app instance, numbered
    -- per instance in arrival order (the local `serial`).
    CREATE TABLE IF NOT EXISTS webxdc_update (
        account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        chat_jid   TEXT    NOT NULL,
        instance   TEXT    NOT NULL,
        serial     INTEGER NOT NULL,
        timestamp  INTEGER NOT NULL DEFAULT 0,
        msg_id     TEXT    NOT NULL DEFAULT '',
        sender     TEXT    NOT NULL DEFAULT '',
        is_own     INTEGER NOT NULL DEFAULT 0 CHECK (is_own IN (0,1)),
        payload    TEXT    NOT NULL DEFAULT '',
        info       TEXT    NOT NULL DEFAULT '',
        document   TEXT    NOT NULL DEFAULT '',
        summary    TEXT    NOT NULL DEFAULT '',
        href       TEXT    NOT NULL DEFAULT '',
        notify     TEXT    NOT NULL DEFAULT '',
        notice     TEXT    NOT NULL DEFAULT '',
        PRIMARY KEY (account_id, chat_jid, instance, serial)
    ) STRICT;
    @WEBXDC_NOTIFY_INDEX@

    CREATE INDEX IF NOT EXISTS webxdc_update_msg_id
        ON webxdc_update (account_id, chat_jid, instance, msg_id) WHERE msg_id != '';

    -- What the launcher shows without reading every update.
    CREATE TABLE IF NOT EXISTS webxdc_instance (
        account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        chat_jid   TEXT    NOT NULL,
        instance   TEXT    NOT NULL,
        document   TEXT    NOT NULL DEFAULT '',
        summary    TEXT    NOT NULL DEFAULT '',
        max_serial INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (account_id, chat_jid, instance)
    ) STRICT;
}

# Schema v2's message tables, in HISTORY_SQL for a fresh file and in the
# v1 -> v2 step for an old one.
set ::tacky::core::storage::MESSAGE_PATCH_SQL {
    -- XEP-0308 corrections and XEP-0424 retractions whose target is not
    -- stored yet (a page of the archive walked backwards brings the patch
    -- before the message it patches): kept, keyed by the wire id they
    -- name, and applied when a row with that id arrives. `patch` is a Tcl
    -- dict of what applying and authorising it needs (message.tcl).
    CREATE TABLE IF NOT EXISTS message_patch (
        account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        chat_jid   TEXT    NOT NULL,
        target_id  TEXT    NOT NULL,
        kind       TEXT    NOT NULL CHECK (kind IN ('edit','retract','sources')),
        ts         INTEGER NOT NULL,
        patch      TEXT    NOT NULL DEFAULT '',
        seq        INTEGER PRIMARY KEY
    ) STRICT;
    CREATE INDEX IF NOT EXISTS message_patch_target
        ON message_patch (account_id, chat_jid, target_id);

    -- Another wire id of a stored message: a correction's own ids point at
    -- the message it corrected, so a later correction, retraction or
    -- reaction naming the correction resolves to the original (XEP-0308
    -- chains). target_id is the original's id, never another alias.
    CREATE TABLE IF NOT EXISTS message_alias (
        account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        chat_jid   TEXT    NOT NULL,
        alias_id   TEXT    NOT NULL,
        target_id  TEXT    NOT NULL,
        PRIMARY KEY (account_id, chat_jid, alias_id)
    ) STRICT;
    -- The ids standing for a message (messagestore TargetIds, for each
    -- shown row's reactions; aliasesOf): by its target (since 1.3.0-rc4),
    -- where the key walked every alias of the chat. Made on any open of a
    -- file without it (Migrate).
    CREATE INDEX IF NOT EXISTS message_alias_target
        ON message_alias (account_id, chat_jid, target_id);
}
# Schema v3's table, in HISTORY_SQL for a fresh file and in the v2 -> v3
# step for an old one, where the step also adds the columns beside it.
# A correction's or reaction's time is on one of two clocks, which can be
# minutes apart: 'server' (the archive's stamp, or a <delay/> the message
# module trusts) or 'local' (ours: our own action, or a live stanza with no
# stamp), or its author's, 'signed' (an OpenPGP message's); '' is a row from before v3, read as local. A local one's mark
# (edited_after, after_ts) is the newest server stamp its chat had shown
# when it was taken, kept here per chat: it happened after that
# (reactionrows.tcl PatchWins).
set ::tacky::core::storage::PATCH_CLOCK_SQL {
    CREATE TABLE IF NOT EXISTS chat_archive_mark (
        account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        chat_jid   TEXT    NOT NULL,
        ts         INTEGER NOT NULL,
        PRIMARY KEY (account_id, chat_jid)
    ) STRICT;
}
# chat_message's invite columns (HISTORY_SQL), added after the first v2
# files: a fresh file gets them in HISTORY_SQL, an older v2 one in place at
# open (Migrate), each NOT NULL with a default, so nothing needs filling in
# and the version does not move.
set ::tacky::core::storage::INVITE_COLUMNS {
    invite       {TEXT NOT NULL DEFAULT ''}
    invite_room  {TEXT NOT NULL DEFAULT ''}
    invite_id    {TEXT NOT NULL DEFAULT ''}
    invite_state {TEXT NOT NULL DEFAULT ''}
}
# chat_message's omemo_profiles (HISTORY_SQL), added in place the same way:
# the OMEMO versions a row was decrypted under (`v2` or `legacy`) or went
# out in (one, or both for a chat whose devices are mixed); '' on a row
# from before it, or of no OMEMO, is unknown. It is not part of the v3 -> v4
# step: test builds wrote it in place into v3 files and v4 files exist
# without it, so it is added after the steps, whatever version a file came
# up from, when the file does not have it yet.
# omemo_left_out: the room members none of whose devices a
# room send of ours could be encrypted to, left out of it while the others
# got it (omemo.tcl PlanRoom), as bare JIDs; '' for no one.
set ::tacky::core::storage::OMEMO_COLUMNS {
    omemo_profiles {TEXT NOT NULL DEFAULT ''}
    omemo_left_out {TEXT NOT NULL DEFAULT ''}
}
# chat_message's notice (HISTORY_SQL), added in place the same way, after
# the steps, whatever version a file came up from (1.0.0-beta4): a row
# tacky writes into a chat's history about the chat itself -- an OMEMO 0.3
# session started with a device of it (message/callrows.tcl) -- never
# unread, notified, a preview or backed up.
set ::tacky::core::storage::NOTICE_COLUMNS {
    notice {TEXT NOT NULL DEFAULT ''}
}
# chat_message's location (HISTORY_SQL), added in place the same way
# (1.0.0-beta8): the place a `location` row shares (location.tcl
# ParseLocation, message.tcl send_location).
set ::tacky::core::storage::LOCATION_COLUMNS {
    location {TEXT NOT NULL DEFAULT ''}
}
# chat_message's sticker and sticker_pack (HISTORY_SQL), added in place the
# same way (1.0.6): a received or sent XEP-0449 sticker (message.tcl,
# stickers.tcl); sticker_pack_uri (1.0.8) the same way: the import URI of
# the sticker's pack (stickershare.tcl StickerPackUri).
set ::tacky::core::storage::STICKER_COLUMNS {
    sticker      {INTEGER NOT NULL DEFAULT 0 CHECK (sticker IN (0,1))}
    sticker_pack {TEXT NOT NULL DEFAULT ''}
    sticker_pack_uri {TEXT NOT NULL DEFAULT ''}
}
# chat_message's fail_text (HISTORY_SQL), added in place the same way
# (1.1): the words a failed send was refused with (messagestore markFailed,
# markUploadFailed), served as the row's `error`.
set ::tacky::core::storage::FAIL_COLUMNS {
    fail_text {TEXT NOT NULL DEFAULT ''}
}
# chat_message's silent (HISTORY_SQL), added in place the same way
# (1.1.4): a message that came or went with https://ns.another.im/hints/0's marker
# (silent.tcl IsSilent, the sends' -silent).
set ::tacky::core::storage::SILENT_COLUMNS {
    silent {INTEGER NOT NULL DEFAULT 0 CHECK (silent IN (0,1))}
}
# chat_message's caption and content columns (HISTORY_SQL), added in place
# the same way (1.1.5): XEP-0367 captions folded into the row they name
# (message.tcl FoldCaption), our own media row's caption and album sources
# still to send (SendAttachTail), and our own (ns.another.im) content kinds.
set ::tacky::core::storage::CONTENT_COLUMNS {
    attach_to   {TEXT NOT NULL DEFAULT ''}
    attached_ts {INTEGER NOT NULL DEFAULT 0}
    attach      {TEXT NOT NULL DEFAULT ''}
    poll        {TEXT NOT NULL DEFAULT ''}
    contact     {TEXT NOT NULL DEFAULT ''}
    spans       {TEXT NOT NULL DEFAULT ''}
}
# chat_message's link_metadata (HISTORY_SQL), added in place the same way
# (1.1.6): the XEP-0511 previews a row carries (messages/linkpreview.tcl).
set ::tacky::core::storage::LINKMETA_COLUMNS {
    link_metadata {TEXT NOT NULL DEFAULT ''}
}
# chat_message's quick (HISTORY_SQL), added in place the same way (1.1.7):
# the XEP-0439 actions and responses a row offers (quickresponses.tcl ParseQuick),
# replaced by the sender's corrections.
set ::tacky::core::storage::QUICK_COLUMNS {
    quick {TEXT NOT NULL DEFAULT ''}
}
# chat_message's XEP-0466 columns (HISTORY_SQL), added in place the same
# way (1.1.9): the timer a message came or went with and when it ends
# (messages/ephemeral.tcl), with the index the expiry sweep reads.
set ::tacky::core::storage::EPHEMERAL_COLUMNS {
    eph_ttl     {INTEGER NOT NULL DEFAULT 0}
    eph_expires {INTEGER NOT NULL DEFAULT 0}
}
# chat_message's id (HISTORY_SQL), added in place the same way (1.2.0)
# rather than as a version step, so a build from before it still opens the
# store: the rows such a build writes have none, and the next open fills
# them (FillMessageIds). Its indexes: the id's lookup, and the rows still to
# fill, which keep that fill an index probe on every open.
set ::tacky::core::storage::MESSAGE_ID_COLUMNS {
    id {TEXT NOT NULL DEFAULT ''}
}
# chat_message's wire_id (HISTORY_SQL), added in place the same way:
# the id attribute of a received one-to-one or private message
# that differs from its origin-id (message.tcl ParseMessage), which the
# store's lookups by a wire id try after the stanza-id, our own id and the
# origin-id (messagestore DirectTargetTs). A sender may give a message an
# id attribute and an <origin-id/> that differ (slixmpp does); XEP-0424
# 5.2 has a one-to-one retraction name the id attribute, and a correction
# or a reaction may too; with only the origin-id kept, such a patch
# would name nothing stored.
set ::tacky::core::storage::WIRE_ID_COLUMNS {
    wire_id {TEXT NOT NULL DEFAULT ''}
}
# chat_message's moderated_by and retract_reason (HISTORY_SQL), added in
# place the same way: who moderated a room message (XEP-0425) and
# why, written with its tombstone (messagestore applyRetractAt).
set ::tacky::core::storage::MODERATION_COLUMNS {
    moderated_by   {TEXT NOT NULL DEFAULT ''}
    retract_reason {TEXT NOT NULL DEFAULT ''}
}
# chat_message's transferred_from (HISTORY_SQL), added in place the same
# way (1.3.0): the own device a row came from in a history transfer, so a
# host tells it from a row this device decrypted (messagestore
# adoptTransferred clears its sender_fp).
set ::tacky::core::storage::TRANSFER_COLUMNS {
    transferred_from {INTEGER NOT NULL DEFAULT 0}
}
# chat_message's reply_fallback (HISTORY_SQL), added in place the same way
# (1.3.0): whether a reply's quote was the sender's marked fallback and is
# gone from the body (message.tcl ParseMessage), so a host strips nothing
# of what is left.
set ::tacky::core::storage::REPLY_FALLBACK_COLUMNS {
    reply_fallback {INTEGER NOT NULL DEFAULT 0 CHECK (reply_fallback IN (0,1))}
}
# chat_message's spoiler and spoiler_hint (HISTORY_SQL), added in place the
# same way (1.3.10): a XEP-0382 spoiler message and its hint (spoilers.tcl
# ParseSpoiler, the sends' -spoiler), replaced by the sender's corrections.
set ::tacky::core::storage::SPOILER_COLUMNS {
    spoiler      {INTEGER NOT NULL DEFAULT 0 CHECK (spoiler IN (0,1))}
    spoiler_hint {TEXT NOT NULL DEFAULT ''}
}
# chat_message's unread_again (HISTORY_SQL), added in place the same way
# (1.4.0): the rows a correction made unread again, counted beside the
# read point (messagestore unreadTally, unreadTallies) off their own
# index, which is nearly always empty.
set ::tacky::core::storage::UNREAD_AGAIN_COLUMNS {
    unread_again {TEXT NOT NULL DEFAULT ''}
}
set ::tacky::core::storage::UNREAD_AGAIN_INDEX {
    CREATE INDEX IF NOT EXISTS chat_message_unread_again
        ON chat_message (account_id, chat_jid, timestamp) WHERE unread_again != '';
}
# chat_message's unreadable_live (HISTORY_SQL) and chat_unreadable_msg's
# live, added in place (1.5.0): 1 on an OMEMO message this device cannot
# read that came live in a 1:1 chat, which counts as unread, alerts and
# previews its chat (messagestore, "live unreadable ones"). On the message,
# not on the run that counts it, since a run counts an archive's too. An
# index each, of the few that are set, which every `chatlist get` and unread
# tally reads; the second made once its column is there.
set ::tacky::core::storage::UNREADABLE_LIVE_COLUMNS {
    unreadable_live {INTEGER NOT NULL DEFAULT 0}
}
# chat_message's room_shown (HISTORY_SQL), added in place (1.5-rc7): 1 on a
# line of ours the room reflected without a stanza-id, as one does whose
# archive did not take it. The room has shown it to everyone, so its absence
# from the archive is no reason to send it again (messagestore ackedUnseen).
# An older version opens the store as it is and writes the default.
set ::tacky::core::storage::ROOM_SHOWN_COLUMNS {
    room_shown {INTEGER NOT NULL DEFAULT 0}
}
set ::tacky::core::storage::UNREADABLE_LIVE_INDEX {
    CREATE INDEX IF NOT EXISTS chat_message_unreadable_live
        ON chat_message (account_id, chat_jid, timestamp) WHERE unreadable_live = 1;
}
set ::tacky::core::storage::COUNTED_LIVE_INDEX {
    CREATE INDEX IF NOT EXISTS chat_unreadable_msg_live
        ON chat_unreadable_msg (account_id, chat_jid, timestamp) WHERE live = 1;
}
# The app updates that say something to us and were not told yet, few and
# seldom any (webxdc.tcl NotesPending).
set ::tacky::core::storage::WEBXDC_NOTIFY_INDEX {
    CREATE INDEX IF NOT EXISTS webxdc_update_notify
        ON webxdc_update (account_id, chat_jid, timestamp) WHERE notify != '';
}
set ::tacky::core::storage::WIRE_ID_INDEX {
    CREATE INDEX IF NOT EXISTS chat_message_wire_id
        ON chat_message (account_id, chat_jid, wire_id) WHERE wire_id != '';
}
set ::tacky::core::storage::MESSAGE_ID_INDEX {
    CREATE UNIQUE INDEX IF NOT EXISTS chat_message_id
        ON chat_message (account_id, id) WHERE id != '';
    CREATE INDEX IF NOT EXISTS chat_message_id_missing
        ON chat_message (account_id) WHERE id = '' AND kind = 'message';
}
# The indexes that keep the per-account sweeps and counts off the table's
# pages: what each names is a few rows, or a few bytes a row, where
# without them every statement below would read every row of the
# account -- on an encrypted store each page decrypted and
# authenticated again, with a 2 MiB page cache in front of a store of
# hundreds of MB. Their readers:
#   chat_message_attach     messagestore attachWaiting, attachSourcesPending
#                           (every catch-up's settle, FlushAttachTails):
#                           keyed by chat too, as each room's
#                           settle asks for its own rows; a file whose index
#                           is keyed by stamp alone has it made again
#                           (Migrate)
#   chat_message_uploading  failStaleUploads (each client's start)
#   chat_message_no_ids     failStaleP2pOffers (each client's start)
#   chat_message_unreadable lastUnreadable, lastUnreadables (every
#                           `chatlist get`), off the index alone
#   chat_message_upload_state  pendingUploads (each client's start)
#   chat_message_unread     unreadTally, unreadTallies (every chat list
#                           entry): the count read off the index alone,
#                           which holds its condition's columns too (the
#                           planner reads a partial index's condition off
#                           the rows otherwise); each nearly always ''/0.
#                           A file whose index predates transferred_from
#                           (1.3.0) has it made again (Migrate)
#   chat_message_call       callRows (the call log's pages, newest first,
#                           stopping at the page's end), callLogged
#   chat_message_self_challenge  selfChallengeChats (once a client run,
#                           TidyRoomChats): the rows of a room's XEP-0158
#                           challenge filed as a contact's, a handful;
#                           without it every incoming row's stanza was read
set ::tacky::core::storage::SWEEP_INDEX {
    CREATE INDEX IF NOT EXISTS chat_message_attach
        ON chat_message (account_id, chat_jid, timestamp) WHERE attach != '';
    CREATE INDEX IF NOT EXISTS chat_message_uploading
        ON chat_message (account_id) WHERE server_status = 'uploading';
    CREATE INDEX IF NOT EXISTS chat_message_no_ids
        ON chat_message (account_id) WHERE own_id = '' AND server_id = '' AND origin_id = '';
    CREATE INDEX IF NOT EXISTS chat_message_unreadable
        ON chat_message (account_id, chat_jid, timestamp, kind) WHERE unreadable != '';
    CREATE INDEX IF NOT EXISTS chat_message_upload_state
        ON chat_message (account_id, timestamp) WHERE server_status IN ('uploading', 'failed');
    CREATE INDEX IF NOT EXISTS chat_message_unread
        ON chat_message (account_id, chat_jid, timestamp, mentions_me, kind, attached_ts,
                         call, own_id, retracted, unreadable, notice, transferred_from)
        WHERE kind = 'message' AND attached_ts = 0 AND call = '' AND own_id = ''
          AND retracted = 0 AND unreadable = '' AND notice = '' AND transferred_from = 0;
    CREATE INDEX IF NOT EXISTS chat_message_call
        ON chat_message (account_id, timestamp) WHERE call != '';
    CREATE INDEX IF NOT EXISTS chat_message_self_challenge
        ON chat_message (account_id, chat_jid)
        WHERE kind = 'message' AND own_id = '' AND from_jid = chat_jid
          AND instr(raw_xml, 'urn:xmpp:captcha') > 0;
}
# chat_message_eph_live: the countdowns still to end with
# `preserve_history` on, where an ended row is retracted and keeps its
# eph_expires (messagestore expireRow): ephemeralNext and ephemeralDue read
# it there, rather than walk every message that ever expired at every
# arm and sweep.
set ::tacky::core::storage::EPHEMERAL_INDEX {
    CREATE INDEX IF NOT EXISTS chat_message_eph_expires
        ON chat_message (account_id, eph_expires) WHERE eph_expires != 0;
    CREATE INDEX IF NOT EXISTS chat_message_eph_live
        ON chat_message (account_id, eph_expires) WHERE eph_expires != 0 AND retracted = 0;
    CREATE INDEX IF NOT EXISTS chat_message_eph_unstarted
        ON chat_message (account_id, chat_jid, timestamp) WHERE eph_ttl != 0 AND eph_expires = 0;
}
# Their indexes (chat_message_poll: a chat's polls, which a close that
# came before its poll is looked for among). An older store's poll_vote
# table (the votes of https://ns.another.im/poll/0) goes here: a poll is
# urn:fluux:poll:0, whose votes are reactions (message_reaction).
set ::tacky::core::storage::CONTENT_SQL {
    CREATE INDEX IF NOT EXISTS chat_message_attached
        ON chat_message (account_id, chat_jid, attached_ts) WHERE attached_ts != 0;
    CREATE INDEX IF NOT EXISTS chat_message_attach_to
        ON chat_message (account_id, chat_jid, attach_to) WHERE attach_to != '';
    DROP TABLE IF EXISTS poll_vote;
    CREATE INDEX IF NOT EXISTS chat_message_poll
        ON chat_message (account_id, chat_jid, timestamp) WHERE poll != '';
}
set ::tacky::core::storage::INVITE_INDEX {
    CREATE INDEX IF NOT EXISTS chat_message_invite_room
        ON chat_message (account_id, invite_room) WHERE invite_room != '';
}
# The sends still waiting for the server (messagestore pendingSends), asked
# for whenever an OMEMO session or device list comes ready, which a
# catch-up's every decrypted message can be: without it each ask would
# walk the account's every row. Made in place in an older store, as the
# invite index is (Migrate); an older build reads a store carrying it.
set ::tacky::core::storage::PENDING_INDEX {
    CREATE INDEX IF NOT EXISTS chat_message_server_pending
        ON chat_message (account_id, timestamp) WHERE server_status = 'pending';
}
# Our sends a peer has not read yet, by chat and stamp (messagestore
# markRemoteStatus): a read marker covers every send of ours up to the one
# it names, and without it each marker walked the chat's whole history row
# by row, the rows read long ago included -- milliseconds a marker in a chat
# of tens of thousands of rows, and a catch-up brings a peer's every one.
# Made in place in an older store, as the pending index is.
set ::tacky::core::storage::OWN_UNREAD_INDEX {
    CREATE INDEX IF NOT EXISTS chat_message_own_unread
        ON chat_message (account_id, chat_jid, timestamp)
        WHERE own_id != '' AND remote_status != 'read';
}
# Schema v4's table, in HISTORY_SQL for a fresh file and in the v3 -> v4
# step for an old one, where the step also adds chat_message's unreadable
# columns. The OMEMO messages a chat's run row counts (runs.tcl
# absorbUnreadable) are stored nowhere else: their ids are kept here, so
# the same archive page walked again counts nothing twice, and their stamps
# with them, so the archive's cursor moves past them as past a stored row.
set ::tacky::core::storage::UNREADABLE_SQL {
    CREATE TABLE IF NOT EXISTS chat_unreadable_msg (
        account_id  INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        chat_jid    TEXT    NOT NULL,
        timestamp   INTEGER NOT NULL,
        server_id   TEXT    NOT NULL DEFAULT '',
        origin_id   TEXT    NOT NULL DEFAULT '',
        from_jid    TEXT    NOT NULL DEFAULT '',
        reason      TEXT    NOT NULL DEFAULT '',
        from_resource TEXT  NOT NULL DEFAULT '',
        occupant_id TEXT    NOT NULL DEFAULT '',
        live        INTEGER NOT NULL DEFAULT 0
    ) STRICT;
    CREATE INDEX IF NOT EXISTS chat_unreadable_msg_server_id
        ON chat_unreadable_msg (account_id, chat_jid, server_id) WHERE server_id != '';
    CREATE INDEX IF NOT EXISTS chat_unreadable_msg_origin_id
        ON chat_unreadable_msg (account_id, chat_jid, origin_id) WHERE origin_id != '';
    CREATE INDEX IF NOT EXISTS chat_unreadable_msg_ts
        ON chat_unreadable_msg (account_id, chat_jid, timestamp);
}
# Schema v5: the earlier forms of a message (messagestore.tcl,
# "Revisions"), kept always since 1.1.3 and before it only while the
# installation setting `preserve_history` was 1. One row per form, keyed by
# the message's row stamp: the form it had before the first patch kept
# (`original`, or `edit` when an edit made before anything was kept had
# already replaced it), each correction (`edit`) and the retraction
# (`retract`, no body). `ts` is the patch's own stamp, the form's order.
set ::tacky::core::storage::REVISION_SQL {
    CREATE TABLE IF NOT EXISTS message_revision (
        account_id  INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        chat_jid    TEXT    NOT NULL,
        target_ts   INTEGER NOT NULL,
        ts          INTEGER NOT NULL,
        kind        TEXT    NOT NULL CHECK (kind IN ('original','edit','retract')),
        body        TEXT    NOT NULL DEFAULT '',
        attachments TEXT    NOT NULL DEFAULT '',
        encryption  TEXT    NOT NULL DEFAULT '',
        PRIMARY KEY (account_id, chat_jid, target_ts, ts, kind)
    ) STRICT;
}
# The rows a chat's history cleared (removal.tcl clearChat, since
# 1.1.3): a message is never deleted, so clearing a chat moves its rows here
# out of every view, each the column dict it was (`row`), stamped with
# when it was cleared. Keyed by the row's own stamp: a row the archive
# brought back and cleared again replaces its older copy. In HISTORY_SQL
# for a fresh file and made in place in an older one (Migrate), a table an
# older build never reads, so the version does not move.
set ::tacky::core::storage::ARCHIVE_SQL {
    CREATE TABLE IF NOT EXISTS message_archive (
        account_id  INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        chat_jid    TEXT    NOT NULL,
        timestamp   INTEGER NOT NULL,
        archived_at INTEGER NOT NULL,
        row         TEXT    NOT NULL,
        PRIMARY KEY (account_id, chat_jid, timestamp)
    ) STRICT;
}
# The rows the user deleted from this device's history (removal.tcl
# deleteRows, `message delete`, since 1.2.0): the ids each went by, so the
# copy the archive, a carbon or a room's reflection brings again is known and
# not stored a second time. `kind` names the column the id was: `server` (a
# stanza-id), `own` (our own send's id) or `origin` (an origin-id, which only
# its author names, so with the author's from_jid and from_resource as the
# store's duplicate check compares them, and `body_hash`, the sha-256 of the
# body in hex, so that in a 1:1 chat the same message replayed from another
# resource of the sender -- a fresh session's, as the duplicate check takes
# it -- is known by its text, while another message that reuses the id is
# not; '' for the other two). Kept while
# the account is, through every setting of `preserve_history`. In
# HISTORY_SQL for a fresh file and made in place in an older one (Migrate),
# a table an older build never reads, so the version does not move.
set ::tacky::core::storage::DELETED_SQL {
    CREATE TABLE IF NOT EXISTS message_deleted (
        account_id    INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        chat_jid      TEXT    NOT NULL,
        wire_id       TEXT    NOT NULL,
        kind          TEXT    NOT NULL CHECK (kind IN ('server','own','origin')),
        from_jid      TEXT    NOT NULL DEFAULT '',
        from_resource TEXT    NOT NULL DEFAULT '',
        deleted_at    INTEGER NOT NULL,
        body_hash     TEXT    NOT NULL DEFAULT '',
        PRIMARY KEY (account_id, chat_jid, wire_id, kind, from_jid, from_resource)
    ) STRICT;
}
# The account's XEP-0449 sticker packs (stickers.tcl, 1.0.6), in HISTORY_SQL
# for a fresh file and made in place in an older one (Migrate), as the
# columns above are: tables an older build never reads, so the version does
# not move and a 1.0.5 build still opens the file. One row per pack, keyed
# by its pubsub item id (the first 24 base64 characters of its hash), with
# the <pack/> as it was verified (`xml`, what is published to the account's
# own node), and one row per sticker of it in the pack's order. A sticker's
# id is the base64 of its file's sha-256 (its first hash's when it has no
# sha-256); `hash` is that hash as `algo:base64`, `urls` and `suggest` Tcl
# lists. `published` and `replaces` (STICKER_PACK_COLUMNS, 1.1.0-beta1): whether
# the server has taken the pack on the account's own node, and the id of
# the pack it took the place of (stickers.tcl add) while it has not.
set ::tacky::core::storage::STICKER_SQL {
    CREATE TABLE IF NOT EXISTS sticker_pack (
        account_id  INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        id          TEXT    NOT NULL,
        hash        TEXT    NOT NULL,
        name        TEXT    NOT NULL DEFAULT '',
        summary     TEXT    NOT NULL DEFAULT '',
        restricted  INTEGER NOT NULL DEFAULT 0 CHECK (restricted IN (0,1)),
        position    INTEGER NOT NULL,
        xml         TEXT    NOT NULL,
        published   INTEGER NOT NULL DEFAULT 0 CHECK (published IN (0,1)),
        replaces    TEXT    NOT NULL DEFAULT '',
        PRIMARY KEY (account_id, id)
    ) STRICT;
    CREATE TABLE IF NOT EXISTS sticker (
        account_id  INTEGER NOT NULL,
        pack_id     TEXT    NOT NULL,
        position    INTEGER NOT NULL,
        id          TEXT    NOT NULL,
        hash        TEXT    NOT NULL,
        mime        TEXT    NOT NULL DEFAULT '',
        name        TEXT    NOT NULL DEFAULT '',
        size        INTEGER NOT NULL DEFAULT 0,
        width       INTEGER NOT NULL DEFAULT 0,
        height      INTEGER NOT NULL DEFAULT 0,
        urls        TEXT    NOT NULL DEFAULT '',
        suggest     TEXT    NOT NULL DEFAULT '',
        PRIMARY KEY (account_id, pack_id, position),
        FOREIGN KEY (account_id, pack_id) REFERENCES sticker_pack(account_id, id) ON DELETE CASCADE
    ) STRICT;
}
# The full-text index's triggers. A secret chat's row (encryption `otr`,
# encryption/otr/otr.tcl; `mtproto`, encryption/mtproto/mtproto.tcl) is never indexed:
# its text is off the record, kept for the chat on
# this device and nowhere else. A row's
# encryption is fixed when it is stored, so the delete and update triggers
# take the same condition as the insert and never drop an entry that was not
# made. A file made before has the triggers without it and gets these in
# place (Migrate): it holds no secret chat's row yet.
# MTProto secret chats (encryption/mtproto/mtproto.tcl), made in place
# like the sticker tables, with no version step: a store an older build
# opens keeps them unread. One row per chat of this device (its JID
# <peer>+e2e-<chat_id>@D), the engine's state and the module's bookkeeping
# as one blob (a Tcl dict string's UTF-8), replaced whole on every change;
# one row per file a message brought or we sent, by its chat and the network's
# file id (by the id alone, one chat's reference could replace
# another's key; Migrate rebuilds an older
# table), with the key and iv the sealed message carried (the ciphertext lives on
# the gateway's network and is fetched when opened). The key material is here only:
# never in accounts.db, a backup or the gateway.
set ::tacky::core::storage::MTPROTO_SQL {
    CREATE TABLE IF NOT EXISTS mtproto_chat (
        account_id  INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        chat_jid    TEXT    NOT NULL,
        chat_id     INTEGER NOT NULL,
        peer        TEXT    NOT NULL,
        access_hash INTEGER NOT NULL DEFAULT 0,
        role        TEXT    NOT NULL DEFAULT '',
        owner       TEXT    NOT NULL DEFAULT '',
        state       TEXT    NOT NULL DEFAULT '',
        created     INTEGER NOT NULL DEFAULT 0,
        state_blob  BLOB    NOT NULL,
        PRIMARY KEY (account_id, chat_jid)
    ) STRICT;
    CREATE TABLE IF NOT EXISTS mtproto_file (
        account_id      INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        tg_id           INTEGER NOT NULL,
        chat_jid        TEXT    NOT NULL,
        random_id       INTEGER NOT NULL DEFAULT 0,
        access_hash     INTEGER NOT NULL DEFAULT 0,
        dc_id           INTEGER NOT NULL DEFAULT 0,
        size            INTEGER NOT NULL DEFAULT 0,
        key_fingerprint INTEGER NOT NULL DEFAULT 0,
        kind            TEXT    NOT NULL DEFAULT 'encrypted',
        key             BLOB    NOT NULL,
        iv              BLOB    NOT NULL,
        plain_size      INTEGER NOT NULL DEFAULT 0,
        mime            TEXT    NOT NULL DEFAULT '',
        name            TEXT    NOT NULL DEFAULT '',
        url             TEXT    NOT NULL DEFAULT '',
        source          TEXT    NOT NULL DEFAULT '',
        PRIMARY KEY (account_id, chat_jid, tg_id)
    ) STRICT;
    CREATE INDEX IF NOT EXISTS mtproto_file_chat ON mtproto_file (account_id, chat_jid);
}
# How far each occupant of a room has read it: the newest
# XEP-0333 `displayed` marker each reader sent there, as the stamp of the
# message it names, which covers every message up to it. A reader is keyed
# by the room's XEP-0421 occupant id where the room vouches for it
# (`occ:<id>`), else by the real JID the room shows (`jid:<bare>`), else by
# the nick it held live (`nick:<nick>`); nick and real_jid are what the host
# shows. A 1:1 chat has none: its one reader is the row's remote_status.
# read_at is when the reader's read point last moved, in
# microseconds: the marker's own time (its XEP-0203 stamp from the archive,
# else when it came), 0 for an older row.
set ::tacky::core::storage::READER_SQL {
    CREATE TABLE IF NOT EXISTS chat_reader (
        account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        chat_jid   TEXT    NOT NULL,
        reader     TEXT    NOT NULL,
        nick       TEXT    NOT NULL DEFAULT '',
        real_jid   TEXT    NOT NULL DEFAULT '',
        read_ts    INTEGER NOT NULL DEFAULT 0,
        read_at    INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (account_id, chat_jid, reader)
    ) STRICT;
}
set ::tacky::core::storage::FTS_TRIGGERS {
    CREATE TRIGGER IF NOT EXISTS chat_fts_insert
    AFTER INSERT ON chat_message WHEN new.kind = 'message' AND new.encryption NOT IN ('otr', 'mtproto') BEGIN
        INSERT INTO chat_fts (rowid, body) VALUES (new.rowid, new.body);
    END;

    CREATE TRIGGER IF NOT EXISTS chat_fts_delete
    AFTER DELETE ON chat_message WHEN old.kind = 'message' AND old.encryption NOT IN ('otr', 'mtproto') BEGIN
        INSERT INTO chat_fts (chat_fts, rowid, body) VALUES ('delete', old.rowid, old.body);
    END;

    CREATE TRIGGER IF NOT EXISTS chat_fts_update
    AFTER UPDATE OF body ON chat_message WHEN old.kind = 'message' AND old.encryption NOT IN ('otr', 'mtproto') BEGIN
        INSERT INTO chat_fts (chat_fts, rowid, body) VALUES ('delete', old.rowid, old.body);
        INSERT INTO chat_fts (rowid, body) VALUES (new.rowid, new.body);
    END;
}
# sticker_pack's columns, added in place to a table an older
# build made (Migrate). A pack held before them counts as not published:
# the first read of the node marks every one it holds, and republishes the
# rest rather than forgetting them (stickers.tcl OnOwnItems).
set ::tacky::core::storage::STICKER_PACK_COLUMNS {
    published {INTEGER NOT NULL DEFAULT 0 CHECK (published IN (0,1))}
    replaces  {TEXT NOT NULL DEFAULT ''}
}
set ::tacky::core::storage::HISTORY_SQL [string map [list \
    @MESSAGE_PATCH_SQL@ $::tacky::core::storage::MESSAGE_PATCH_SQL \
    @UNREADABLE_SQL@ $::tacky::core::storage::UNREADABLE_SQL \
    @REVISION_SQL@ $::tacky::core::storage::REVISION_SQL \
    @ARCHIVE_SQL@ $::tacky::core::storage::ARCHIVE_SQL \
    @DELETED_SQL@ $::tacky::core::storage::DELETED_SQL \
    @STICKER_SQL@ $::tacky::core::storage::STICKER_SQL \
    @MTPROTO_SQL@ $::tacky::core::storage::MTPROTO_SQL \
    @READER_SQL@ $::tacky::core::storage::READER_SQL \
    @PATCH_CLOCK_SQL@ $::tacky::core::storage::PATCH_CLOCK_SQL \
    @INVITE_INDEX@ $::tacky::core::storage::INVITE_INDEX \
    @PENDING_INDEX@ $::tacky::core::storage::PENDING_INDEX \
    @OWN_UNREAD_INDEX@ $::tacky::core::storage::OWN_UNREAD_INDEX \
    @CONTENT_SQL@ $::tacky::core::storage::CONTENT_SQL \
    @EPHEMERAL_INDEX@ $::tacky::core::storage::EPHEMERAL_INDEX \
    @SWEEP_INDEX@ $::tacky::core::storage::SWEEP_INDEX \
    @MESSAGE_ID_INDEX@ $::tacky::core::storage::MESSAGE_ID_INDEX \
    @WIRE_ID_INDEX@ $::tacky::core::storage::WIRE_ID_INDEX \
    @UNREAD_AGAIN_INDEX@ $::tacky::core::storage::UNREAD_AGAIN_INDEX \
    @UNREADABLE_LIVE_INDEX@ $::tacky::core::storage::UNREADABLE_LIVE_INDEX \
    @COUNTED_LIVE_INDEX@ $::tacky::core::storage::COUNTED_LIVE_INDEX \
    @WEBXDC_NOTIFY_INDEX@ $::tacky::core::storage::WEBXDC_NOTIFY_INDEX \
    @FTS_TRIGGERS@ $::tacky::core::storage::FTS_TRIGGERS] $::tacky::core::storage::HISTORY_SQL]

# The steps from each version since the reset to the next, each run in the
# transaction that writes the version it reaches.
set ::tacky::core::storage::MIGRATIONS [dict create \
    1 [string cat {
        ALTER TABLE chat_message ADD COLUMN mentions TEXT NOT NULL DEFAULT '';
    } $::tacky::core::storage::MESSAGE_PATCH_SQL] \
    2 [string cat {
        ALTER TABLE chat_message ADD COLUMN edited_clock TEXT NOT NULL DEFAULT '';
        ALTER TABLE chat_message ADD COLUMN edited_after INTEGER NOT NULL DEFAULT 0;
        ALTER TABLE message_reaction ADD COLUMN clock TEXT NOT NULL DEFAULT '';
        ALTER TABLE message_reaction ADD COLUMN after_ts INTEGER NOT NULL DEFAULT 0;
    } $::tacky::core::storage::PATCH_CLOCK_SQL] \
    3 [string cat {
        ALTER TABLE chat_message ADD COLUMN unreadable TEXT NOT NULL DEFAULT '';
        ALTER TABLE chat_message ADD COLUMN unreadable_run TEXT NOT NULL DEFAULT '';
    } $::tacky::core::storage::UNREADABLE_SQL] \
    4 $::tacky::core::storage::REVISION_SQL]

# ---- JIDs in one spelling ----------------------------------------------------
#
# Bare JIDs are compared without case (RFC 7622 3.2, 3.3: the localpart
# under UsernameCaseMapped, the domain case-insensitive; the resource as
# given), and every key is now the form `jid norm` writes (the API's door,
# tacky_call, prepares every JID argument). A store written before kept the
# host's spelling wherever a host named an account or a chat: an account
# added as Ivan@x, a chat sent to as Bob@x beside the bob@x its replies were
# filed under. MigrateJids rewrites such a file once, in the transaction of
# its open, and marks it done (app_state JID_MARK), so a later open reads
# one row and nothing more. Idempotent all the same: a key already in its
# form is left as it is.
#
# Where two spellings meet, they are merged and nothing that is a message is
# lost:
#   accounts        rows of one JID: the oldest (lowest id) is kept and
#                   every row of the others is moved to it (a row the kept
#                   one already has, the same key, stays the kept one's)
#   messages        chat_message and message_archive: a row the other
#                   spelling holds too (the same origin-id, stanza id or
#                   own id) is kept once, the earlier; a different message
#                   at the same instant moves one microsecond on until free
#   singletons      per chat, one row (chat_own_read, chat_archive_mark):
#                   the newer read point or mark; with nothing to say which
#                   is newer (chat_notify, mtproto_chat, webxdc_instance),
#                   the row already under the prepared JID, where the
#                   chat's incoming traffic was
#   everything else rows of one key are one item (a reaction, an alias, a
#                   revision, a webxdc update, a reader, a roster item, a
#                   PEP item, a module's state): the row already under the
#                   prepared key is kept; a draft, the newer of the two
#   lists and dicts of chat JIDs in module state (pins, mutes, closed
#                   chats): merged, an entry already under the prepared JID
#                   winning

namespace eval ::tacky::core::storage {
    variable JID_MARK {storage jids_prepared}
    # JidKey's answers during one MigrateJids: a store names a few hundred
    # JIDs in a hundred thousand places, and stringprep is Tcl's work.
    variable JidMemo {}
}

# The key $s as JIDs are prepared, or $s when it is no JID (an occupant id,
# a nick, a Matrix id): `jid norm`, the localpart and the domain without
# case, the resource and a room's ?join as written.
proc ::tacky::core::storage::JidKey {s} {
    variable JidMemo
    if {[dict exists $JidMemo $s]} { return [dict get $JidMemo $s] }
    if {$s eq "" || ![jid valid $s] || [catch {jid norm $s} n]} { set n $s }
    dict set JidMemo $s $n
    return $n
}

proc ::tacky::core::storage::HasColumn {db table col} {
    $db exists {SELECT 1 FROM pragma_table_info($table) WHERE name = $col}
}

proc ::tacky::core::storage::MigrateJids {db} {
    variable JID_MARK
    lassign $JID_MARK mm mk
    if {[$db exists {SELECT 1 FROM app_state WHERE module = $mm AND key = $mk}]} return
    # The `jid` command (tacky::xmpp's jid.tcl): what prepares a JID is
    # the protocol's, not the store's.
    if {[info commands ::jid] eq ""} { package require tacky::xmpp }
    variable JidMemo {}
    try {
        MigrateJidsOnce $db
    } finally {
        set JidMemo {}
    }
    $db eval {INSERT OR REPLACE INTO app_state (module, key, value) VALUES ($mm, $mk, CAST('1' AS BLOB))}
}

# The tables keyed by a chat (chat_jid), each with the rule its rows are
# merged by when two chats become one (RekeyRow): the JID migration's
# (MigrateJidsOnce) and a chat moved whole (move_chat).
# scheduled_message is an earlier version's (scheduled messages, removed
# in 1.4.0), kept in a store only until messagestore adoptScheduled moves
# its rows into the history and drops it.
set ::tacky::core::storage::CHAT_KEYS {
    chat_message        message
    message_archive     message
    chat_own_read       {newer read_ts}
    chat_archive_mark   {newer ts}
    chat_notify         kept
    mtproto_chat        kept
    webxdc_instance     kept
    message_reaction    kept
    message_patch       kept
    message_alias       kept
    webxdc_update       kept
    scheduled_message   kept
    chat_unreadable_msg kept
    message_revision    kept
    message_deleted     kept
    mtproto_file        kept
    chat_reader         kept
}

# Account $a's chat $old moved whole to the chat $new, in the caller's
# transaction: every table keyed by a chat (CHAT_KEYS), by the rules the
# JID migration merges two spellings of one chat by -- a message both hold
# is kept once, a different one at the same instant moves a microsecond
# on, a read point or archive mark keeps the newer, any other row of $new
# stands. A room's private chat following its occupant to a new nick
# (message/pmchats.tcl). The rows keep their from_jid: a message is
# still from the nick that wrote it.
proc ::tacky::core::storage::move_chat {db a old new} {
    variable CHAT_KEYS
    if {$old eq $new} return
    foreach {t rule} $CHAT_KEYS {
        if {![HasColumn $db $t chat_jid]} continue
        MoveKey $db $t chat_jid $a $old $new $rule
    }
}

proc ::tacky::core::storage::MigrateJidsOnce {db} {
    MergeAccounts $db
    # Plain columns: no key, rewritten where they differ.
    foreach {t c} {
        chat_message from_jid  chat_message invite_room  chat_unreadable_msg from_jid
        message_archive from_jid  mtproto_chat peer  chat_reader real_jid
        message_deleted from_jid
    } {
        if {[HasColumn $db $t $c]} { RekeyColumn $db $t $c plain }
    }
    # Keys: chat keys first, the rows of a chat merged by the table's rule.
    variable CHAT_KEYS
    foreach {t rule} $CHAT_KEYS {
        if {[HasColumn $db $t chat_jid]} { RekeyColumn $db $t chat_jid $rule }
    }
    foreach {t c rule} {
        roster              bare_jid    kept
        pep_items           publisher   kept
        otr_fingerprint     peer_bare   kept
    } {
        if {[HasColumn $db $t $c]} { RekeyColumn $db $t $c $rule }
    }
    # A bookmark's item id is the room's JID (XEP-0402).
    set ids {}
    $db eval {SELECT rowid AS r, item_id FROM pep_items WHERE node = 'urn:xmpp:bookmarks:1'} {
        set n [JidKey $item_id]
        if {$n ne $item_id} { lappend ids $r $n }
    }
    foreach {r n} $ids { RekeyRow $db pep_items item_id $r $n kept }
    # A reader `jid:<bare>` of a chat (markers.tcl, chat_reader).
    if {[HasColumn $db chat_reader reader]} {
        set ids {}
        $db eval {SELECT rowid AS r, reader FROM chat_reader WHERE reader LIKE 'jid:%'} {
            set n jid:[JidKey [string range $reader 4 end]]
            if {$n ne $reader} { lappend ids $r $n }
        }
        foreach {r n} $ids { RekeyRow $db chat_reader reader $r $n kept }
    }
    MigrateModuleState $db
}

# MigrateJids again over a store this build wrote but filled with rows from
# elsewhere (a restored backup's, as an older build exported them): the
# mark a new file is born with is taken away first. In the caller's
# transaction.
proc ::tacky::core::storage::prepare_jids {db} {
    variable JID_MARK
    lassign $JID_MARK mm mk
    $db eval {DELETE FROM app_state WHERE module = $mm AND key = $mk}
    MigrateJids $db
}

# Accounts whose JIDs prepare to one: the oldest kept, the others' rows
# moved to it, then the kept one's JID prepared.
proc ::tacky::core::storage::MergeAccounts {db} {
    set groups {}
    $db eval {SELECT id, bare_jid FROM accounts ORDER BY id} {
        dict lappend groups [JidKey $bare_jid] $id
    }
    set tables {}
    foreach t [$db eval {SELECT name FROM sqlite_master WHERE type = 'table' AND sql NOT LIKE 'CREATE VIRTUAL%'}] {
        if {$t ne "accounts" && [HasColumn $db $t account_id]} { lappend tables $t }
    }
    dict for {n ids} $groups {
        set keep [lindex $ids 0]
        foreach drop [lrange $ids 1 end] {
            foreach t $tables {
                $db eval "UPDATE OR IGNORE \"$t\" SET account_id = \$keep WHERE account_id = \$drop"
                if {$t in {chat_message message_archive}} { MoveAccountMessages $db $t $drop $keep }
                $db eval "DELETE FROM \"$t\" WHERE account_id = \$drop"
            }
            $db eval {DELETE FROM accounts WHERE id = $drop}
        }
        $db eval {UPDATE accounts SET bare_jid = $n WHERE id = $keep AND bare_jid != $n}
    }
}

# The message rows of account $drop that met a row of $keep at their chat
# and instant (MergeAccounts' UPDATE OR IGNORE left them): one that is the
# same message as a row of $keep's chat (origin-id, stanza id or own id)
# is kept once, as $keep's; another moves a microsecond on until its
# instant is free, as MoveMessage moves a row between chats. Nothing that
# is a message is lost.
proc ::tacky::core::storage::MoveAccountMessages {db table drop keep} {
    set cols [$db eval {SELECT name FROM pragma_table_info($table)}]
    set left [$db eval "SELECT rowid, chat_jid, timestamp FROM \"$table\" WHERE account_id = \$drop ORDER BY rowid"]
    foreach {r c ts} $left {
        set same 0
        foreach id {origin_id server_id own_id} {
            if {$id ni $cols} continue
            set v [$db onecolumn "SELECT \"$id\" FROM \"$table\" WHERE rowid = \$r"]
            if {$v ne "" && [$db exists "SELECT 1 FROM \"$table\" WHERE account_id = \$keep
                    AND chat_jid = \$c AND \"$id\" = \$v"]} {
                set same 1
                break
            }
        }
        if {$same} continue
        while {[$db exists "SELECT 1 FROM \"$table\" WHERE account_id = \$keep AND chat_jid = \$c AND timestamp = \$ts"]} {
            incr ts
        }
        $db eval "UPDATE \"$table\" SET account_id = \$keep, timestamp = \$ts WHERE rowid = \$r"
    }
}

# Every row of $table whose $col is not in its prepared form, moved to it
# under $rule (see the section's header). By value, not by row: each
# distinct value is prepared once. A plain column is rewritten in one
# statement over a map of the values that change; a key, per account and
# value through the table's key, the rows that meet nothing under the
# prepared value in one statement and only those that do one by one.
proc ::tacky::core::storage::RekeyColumn {db table col rule} {
    if {$rule eq "plain"} {
        set moves {}
        foreach v [$db eval "SELECT DISTINCT \"$col\" FROM \"$table\""] {
            set n [JidKey $v]
            if {$n ne $v} { lappend moves $v $n }
        }
        if {![llength $moves]} return
        $db eval {CREATE TEMP TABLE IF NOT EXISTS tacky_jid_map (v TEXT PRIMARY KEY, n TEXT NOT NULL)}
        $db eval {DELETE FROM tacky_jid_map}
        foreach {v n} $moves { $db eval {INSERT INTO tacky_jid_map (v, n) VALUES ($v, $n)} }
        $db eval "UPDATE OR IGNORE \"$table\" SET \"$col\" = (SELECT n FROM tacky_jid_map WHERE v = \"$table\".\"$col\")
                  WHERE \"$col\" IN (SELECT v FROM tacky_jid_map)"
        $db eval {DROP TABLE tacky_jid_map}
        return
    }
    set moves {}
    foreach {a v} [$db eval "SELECT DISTINCT account_id, \"$col\" FROM \"$table\""] {
        set n [JidKey $v]
        if {$n ne $v} { lappend moves $a $v $n }
    }
    foreach {a v n} $moves { MoveKey $db $table $col $a $v $n $rule }
}

# Account $a's rows of $table under the key $v moved to $n under $rule:
# those that meet nothing there in one statement, the rest one by one.
proc ::tacky::core::storage::MoveKey {db table col a v n rule} {
    if {$rule eq "message"} {
        MoveMessages $db $table $a $v $n
    } else {
        $db eval "UPDATE OR IGNORE \"$table\" SET \"$col\" = \$n WHERE account_id = \$a AND \"$col\" = \$v"
    }
    set rest [$db eval "SELECT rowid FROM \"$table\" WHERE account_id = \$a AND \"$col\" = \$v ORDER BY rowid"]
    foreach r $rest { RekeyRow $db $table $col $r $n $rule }
}

# The message rows of account $a's chat $v that meet nothing in chat $n, moved to it in
# one statement: no row of $n at their instant, and none of $n or of $v
# with one of their ids (a message both hold, or $v holds twice, is
# MoveMessage's to keep once). Their stamps stay.
proc ::tacky::core::storage::MoveMessages {db table a v n} {
    set cols [$db eval {SELECT name FROM pragma_table_info($table)}]
    set where {NOT EXISTS (SELECT 1 FROM "@T@" o WHERE o.account_id = $a
                           AND o.chat_jid = $n AND o.timestamp = m.timestamp)}
    foreach id {origin_id server_id own_id} {
        if {$id ni $cols} continue
        append where [string map [list @C@ $id] {
            AND (m."@C@" = '' OR NOT EXISTS (SELECT 1 FROM "@T@" o WHERE o.account_id = $a
                 AND o.chat_jid IN ($n, $v) AND o."@C@" != '' AND o."@C@" = m."@C@" AND o.rowid != m.rowid))}]
    }
    $db eval [string map [list @T@ $table] \
        "UPDATE \"@T@\" AS m SET chat_jid = \$n WHERE m.account_id = \$a AND m.chat_jid = \$v AND $where"]
}

proc ::tacky::core::storage::RekeyRow {db table col r n rule} {
    if {$rule eq "message"} {
        MoveMessage $db $table $r $n
        return
    }
    $db eval "UPDATE OR IGNORE \"$table\" SET \"$col\" = \$n WHERE rowid = \$r"
    if {[$db changes] || $rule eq "plain"} return
    # The prepared key has a row already: the two are one item, and the
    # moving row goes unless the rule says it is the newer.
    if {[lindex $rule 0] eq "newer"} {
        set tc [lindex $rule 1]
        set where [ConflictWhere $db $table $col $r $n]
        set mine [$db onecolumn "SELECT \"$tc\" FROM \"$table\" WHERE rowid = \$r"]
        set theirs [$db onecolumn "SELECT \"$tc\" FROM \"$table\" WHERE $where"]
        if {$mine > $theirs} {
            $db eval "DELETE FROM \"$table\" WHERE $where"
            $db eval "UPDATE \"$table\" SET \"$col\" = \$n WHERE rowid = \$r"
            return
        }
    }
    $db eval "DELETE FROM \"$table\" WHERE rowid = \$r"
}

# The WHERE clause naming the row that row $r of $table would meet with $col
# set to $n: equal on every other column of the primary key.
proc ::tacky::core::storage::ConflictWhere {db table col r n} {
    set parts {}
    foreach k [$db eval {SELECT name FROM pragma_table_info($table) WHERE pk > 0 ORDER BY pk}] {
        if {$k eq $col} {
            lappend parts "\"$k\" = [Quote $n]"
        } else {
            set v [$db onecolumn "SELECT \"$k\" FROM \"$table\" WHERE rowid = \$r"]
            lappend parts "\"$k\" = [Quote $v]"
        }
    }
    join $parts " AND "
}

proc ::tacky::core::storage::Quote {v} {
    if {[string is entier -strict $v]} { return $v }
    return '[string map {' ''} $v]'
}

# A message row (chat_message, message_archive) moved to the chat $n: a row
# of $n that is the same message (origin-id, stanza id or own id) is kept
# once, the earlier of the two; a different message at the same instant
# moves the moving one a microsecond on until it is free in $n. The chat
# and the stamp change in one statement: the stamp is free in $n, and the
# row leaves its old chat as it takes it, so a neighbour of the old
# spelling at that stamp is no clash.
proc ::tacky::core::storage::MoveMessage {db table r n} {
    set cols [$db eval {SELECT name FROM pragma_table_info($table)}]
    $db eval "SELECT account_id AS a, chat_jid AS c, timestamp AS ts FROM \"$table\" WHERE rowid = \$r" {}
    set from $ts
    set merged ""
    foreach id {origin_id server_id own_id} {
        if {$id ni $cols} continue
        set v [$db onecolumn "SELECT \"$id\" FROM \"$table\" WHERE rowid = \$r"]
        if {$v eq ""} continue
        set other [$db eval "SELECT rowid, timestamp FROM \"$table\"
                             WHERE account_id = \$a AND chat_jid = \$n AND \"$id\" = \$v LIMIT 1"]
        if {$other eq ""} continue
        lassign $other orow ots
        if {$ots <= $ts} {
            $db eval "DELETE FROM \"$table\" WHERE rowid = \$r"
            FollowRevisions $db $table $a $c $from $n $ots
            return
        }
        $db eval "DELETE FROM \"$table\" WHERE rowid = \$orow"
        set merged $ots
        break
    }
    while {[$db exists "SELECT 1 FROM \"$table\" WHERE account_id = \$a AND chat_jid = \$n AND timestamp = \$ts"]} {
        incr ts
    }
    $db eval "UPDATE \"$table\" SET chat_jid = \$n, timestamp = \$ts WHERE rowid = \$r"
    if {$merged ne ""} { FollowRevisions $db $table $a $n $merged $n $ts }
    FollowRevisions $db $table $a $c $from $n $ts
}

# A chat_message row's earlier forms (message_revision, keyed by its stamp)
# go where the row went, or to the copy it was merged into; one the target
# has already is the target's.
proc ::tacky::core::storage::FollowRevisions {db table a c ts n nts} {
    if {$table ne "chat_message" || ($c eq $n && $ts == $nts)
            || ![HasColumn $db message_revision target_ts]} return
    $db eval {UPDATE OR IGNORE message_revision SET chat_jid = $n, target_ts = $nts
              WHERE account_id = $a AND chat_jid = $c AND target_ts = $ts}
    $db eval {DELETE FROM message_revision WHERE account_id = $a AND chat_jid = $c AND target_ts = $ts}
}

# module_state's keys and values that name a chat, an occupant's room or a
# peer: {module key-pattern}, the pattern's one group the JID. Values: {module
# key kind}, kind `list` (of JIDs) or `dict` (keyed by JID).
namespace eval ::tacky::core::storage {
    variable JID_KEYS {
        setting        {^draft:(.+)$}
        setting        {^draft_cleared:(.+)$}
        setting        {^omemo\.enabled\.(.+)$}
        setting        {^omemo\.mode\.(.+)$}
        ephemeral      {^chat:(.+)$}
        ephemeral      {^gone:(.+)$}
        gwhistory      {^(.+)$}
        omemo          {^session/[^/]*/(.+)/[^/]+$}
        omemo          {^device/(.+)/[^/]+$}
        omemo          {^pending/(.+)/[^/]+$}
        omemo          {^refused/[^/]*/(.+)/[^/]+$}
        omemo_verified {^(\S+) \S+$}
        omemo_decision {^(\S+) \S+$}
        omemo_muc      {^gateway/(.+)$}
        omemo_muc      {^eligible/(.+)$}
        omemo_muc      {^occ/(.+)/[^/]+$}
        avatar_meta    {^(.+)$}
        avatar_none    {^(.+)$}
        cover_meta     {^(.+)$}
        profilestyle_meta {^(.+)$}
        muc_features   {^(.+)$}
        mucsub         {^(.+)$}
        muc_occupant   {^(\S+) \S+$}
        muc_space      {^(\S+)$}
        muc_kind       {^(\S+)$}
        muc_name       {^(\S+)$}
        muc_mav        {^(\S+)$}
        thread_read    {^([^\n]+)\n}
        thread_title   {^([^\n]+)\n}
    }
    variable JID_VALUES {
        setting chatsync_mutes  dict
        setting chatsync_pins   dict
        setting chatsync_styles dict
        setting chatlist_pinned list
        setting chatlist_unread dict
        setting notify_quiet    dict
        setting chatlist_closed list
        setting notify_until    dict
        setting notify_back     dict
        setting notify_before   dict
        push    muted_at        dict
        roster  expect          dict
        otr     chats           list
        otr     tagged          list
        otr     fingerprints    dict
    }
}

proc ::tacky::core::storage::MigrateModuleState {db} {
    variable JID_KEYS
    variable JID_VALUES
    set moves {}
    $db eval {SELECT rowid AS r, module, key FROM module_state} {
        foreach {m re} $JID_KEYS {
            if {$m ne $module || ![regexp -indices $re $key -> g]} continue
            lassign $g a b
            set j [string range $key $a $b]
            set nj [JidKey $j]
            if {$nj ne $j} {
                lappend moves $r [string replace $key $a $b $nj]
            }
            break
        }
    }
    foreach {r n} $moves {
        $db eval {UPDATE OR IGNORE module_state SET key = $n WHERE rowid = $r}
        if {[$db changes]} continue
        # A draft is {ts text}: the newer of the two stays.
        $db eval {SELECT account_id AS a, module AS m, key AS k, value AS v FROM module_state WHERE rowid = $r} {}
        if {$m eq "setting" && [string match draft:* $k]} {
            set other [$db onecolumn {SELECT value FROM module_state
                                      WHERE account_id = $a AND module = $m AND key = $n}]
            if {![catch {
                expr {[lindex [encoding convertfrom utf-8 $v] 0] > [lindex [encoding convertfrom utf-8 $other] 0]}
            } newer] && $newer} {
                $db eval {UPDATE module_state SET value = @v WHERE account_id = $a AND module = $m AND key = $n}
            }
        }
        $db eval {DELETE FROM module_state WHERE rowid = $r}
    }
    foreach {m k kind} $JID_VALUES {
        set rows [$db eval {SELECT rowid, value FROM module_state WHERE module = $m AND key = $k}]
        foreach {r v} $rows {
            if {[catch {encoding convertfrom utf-8 $v} text]} continue
            if {[catch {MergeJids $kind $text} merged] || $merged eq $text} continue
            set bytes [encoding convertto utf-8 $merged]
            $db eval {UPDATE module_state SET value = @bytes WHERE rowid = $r}
        }
    }
}

# A list of JIDs or a dict keyed by them, prepared: an entry already under
# its prepared JID wins over one that only prepares to it; a list keeps its
# first place for each.
proc ::tacky::core::storage::MergeJids {kind text} {
    if {$kind eq "list"} {
        set out {}
        set seen {}
        foreach e $text {
            set n [JidKey $e]
            if {[dict exists $seen $n]} continue
            dict set seen $n 1
            lappend out $n
        }
        return $out
    }
    set out {}
    dict for {key value} $text {
        set n [JidKey $key]
        if {$n eq $key || ![dict exists $out $n]} {
            dict set out $n $value
        }
    }
    return $out
}

# ---- opening --------------------------------------------------------------

# Create the database file before SQLite does, so it is born 0600: SQLite
# creates a missing file 0644 less the umask, and the WAL and journal
# sidecars inherit the main file's mode. An empty file is a valid empty
# database. A file that exists keeps the mode it has; `file:` URIs are
# SQLite's to interpret.
proc ::tacky::core::storage::CreatePrivate {path} {
    if {[string match file:* $path] || [file exists $path]} return
    if {[catch {close [open $path {WRONLY CREAT EXCL} 0600]} err]} {
        if {[file exists $path]} return
        fail OPEN "cannot create $path: $err"
    }
}

# A fresh, private, empty temp file for a transient store. A file rather
# than `:memory:` on purpose: an in-memory database has table-level locks
# instead of WAL's, and a transient store should behave like the real thing.
proc ::tacky::core::storage::TempPath {} {
    set ch [file tempfile path tackystorage-.db]
    close $ch
    return $path
}

# A new transient store's first contents: the empty store Migrate makes,
# made once per process in memory (TransientTemplate) and copied into each
# new transient file page by page (sqlite's backup), rather than its schema
# run again for each. The store itself is still a file, as above; only its
# first pages come from memory. A transient file is this process's own,
# made a moment ago from this process's schema, so it needs nothing of what
# Migrate does to a file found on disk. Empty when no template could be
# made: each store then runs Migrate.
proc ::tacky::core::storage::TransientTemplate {} {
    variable Template
    if {[info exists Template]} { return $Template }
    set Template ""
    set t [namespace current]::TemplateDb
    if {[catch {
        sqlite3 $t :memory:
        $t eval {PRAGMA foreign_keys = ON}
        Migrate $t :memory:
    } err]} {
        catch {$t close}
        set msg "storage: no transient template, each transient store migrates: $err"
        if {[catch {jlog warn $msg}]} { puts stderr $msg }
        return ""
    }
    set Template $t
}

# Whether this sqlite3 package carries the codec. `PRAGMA key` against
# plain SQLite is an unknown pragma, ignored silently -- a key would appear
# accepted and the file be written in the clear -- so a key is refused up
# front when the codec is absent.
proc ::tacky::core::storage::HasCodec {db} {
    expr {[$db eval {PRAGMA cipher_version}] ne ""}
}

# Whether this process's sqlite3 package carries the codec, asked of a
# connection to nothing (HasCodec over :memory:). The web build's worker
# links sqlite3 without it, so a store there can be opened only unkeyed.
proc ::tacky::core::storage::CodecPresent {} {
    set db [namespace current]::codecprobe
    sqlite3 $db :memory:
    try {
        return [HasCodec $db]
    } finally {
        $db close
    }
}

# The `PRAGMA <prefix>key = ...` statement for a raw key or a passphrase.
# A raw key must be exactly 32 bytes: SQLCipher derives from any other
# length as if it were a passphrase. An empty passphrase is no key at all
# to SQLCipher, so it is refused rather than written in the clear.
proc ::tacky::core::storage::KeyPragma {pragma rawkey passphrase} {
    if {$rawkey ne ""} {
        set hex [binary encode hex $rawkey]
        if {[string length $hex] != 64} {
            fail OPEN "a raw key must be exactly 32 bytes, not [expr {[string length $hex] / 2}]"
        }
        return "PRAGMA $pragma = \"x'$hex'\""
    }
    if {$passphrase eq ""} {
        fail OPEN "an empty passphrase is refused: SQLCipher treats it as no key and would write the file in the clear"
    }
    set escaped [string map {' ''} $passphrase]
    return "PRAGMA $pragma = '$escaped'"
}

# Distinguish a wrong key from an empty database. `PRAGMA key` succeeds
# against any file; only the first read fails, with SQLITE_NOTADB (26),
# which is also what an encrypted file opened with no key answers. Anything
# else (busy, I/O, corrupt) passes through with its message.
proc ::tacky::core::storage::ProbeKey {db} {
    if {[catch {$db eval {SELECT count(*) FROM sqlite_master}} msg]} {
        if {[$db errorcode] == 26 || [string match "*file is not a database*" $msg]} {
            fail WRONG_KEY "storage key is incorrect"
        }
        fail BACKEND "cannot read the schema: $msg"
    }
}

# FTS5's own secure-delete for chat_fts, once per file (the option is kept
# in chat_fts_config, so its row is the flag). Without it FTS5 records a
# delete, and the delete half of an update, as a tombstone in a new segment
# and leaves the old segment with the row's terms, positions and rowid in
# chat_fts_data until an automerge happens to rewrite it: `secure_delete`
# zeroes freed pages only, so after a chat was cleared or a message
# purged its words, lower-cased but in order, would stay readable from
# the file with the key. With it a delete removes the entries
# from the segments themselves. A file written before it gets one
# `optimize`, which merges every segment into one and drops what the
# tombstones cover; the old pages are freed and zeroed (secure_delete is on
# before Migrate runs). That costs one read and rewrite of the whole index,
# about the size of the text of every indexed message, once; on a phone with
# a few hundred thousand messages a few seconds at the first open. Not
# `rebuild`: that would read every chat_message row back into the index,
# the OTR and MTProto rows the triggers keep out of it included. Needs
# SQLite 3.43 (the build image's SQLCipher 4.20 is 3.54.1); an older one
# refuses the option, which is left as it was rather than failing the open.
proc ::tacky::core::storage::FtsSecureDelete {db} {
    if {[$db exists {SELECT 1 FROM chat_fts_config WHERE k = 'secure-delete' AND v = 1}]} return
    if {[catch {$db eval {INSERT INTO chat_fts (chat_fts, rank) VALUES ('secure-delete', 1)}}]} return
    $db eval {INSERT INTO chat_fts (chat_fts) VALUES ('optimize')}
}

# A fresh message id (chat_message.id): 16 random bytes, base64url without
# padding, 22 characters. SQLite's randomness, so the store needs nothing
# but its own connection to make one.
proc ::tacky::core::storage::new_message_id {db} {
    string map {+ - / _ = ""} [binary encode base64 [$db onecolumn {SELECT randomblob(16)}]]
}

# Give every message row that has no id one: the rows of a file from before
# the column, and those a build from before it wrote since. Idempotent, and
# on a file with none to fill one probe of chat_message_id_missing.
# One statement: the id new_message_id makes, from SQLite's randomness
# through a function of the connection for the base64url SQLite lacks.
proc ::tacky::core::storage::FillMessageIds {db} {
    $db function tacky_message_id -argcount 1 ::tacky::core::storage::MessageIdOf
    $db eval {UPDATE chat_message INDEXED BY chat_message_id_missing
              SET id = tacky_message_id(randomblob(16)) WHERE id = '' AND kind = 'message'}
    return [$db changes]
}

proc ::tacky::core::storage::MessageIdOf {bytes} {
    string map {+ - / _ = ""} [binary encode base64 $bytes]
}

# Build, one by one, the indexes on chat_message (and on message_alias,
# whose table an existing file has) that BATCHES (the SQL texts Migrate
# runs as they are) create and the file lacks: an index a newer schema
# adds, or one Migrate dropped to make again with another key.
# Each is one full read of the table, on an encrypted store of 400k rows
# seconds (the CHANGELOG's figure), so PROGRESS (tacky_store -onupgrade) is
# told `indexes DONE TOTAL` before the first and after each; the host's
# callback runs at once (the event reaches the host synchronously, the
# event loop is not needed), so the start is shown before the long
# statement. Nothing is told for a store without messages, where each build
# is instant, nor when none is missing. The statements are the batches'
# own, so the batches' evals that follow find them made.
proc ::tacky::core::storage::BuildMissingIndexes {db progress batches} {
    set have [$db eval {SELECT name FROM sqlite_master WHERE type = 'index'}]
    set tables [$db eval {SELECT name FROM sqlite_master WHERE type = 'table'}]
    set todo {}
    foreach sql $batches {
        # A batch's comments may hold a ";": each statement is taken from
        # its own CREATE on.
        foreach stmt [split [regsub -all -line -- {--.*$} $sql ""] ";"] {
            if {[regexp {^\s*CREATE\s+(?:UNIQUE\s+)?INDEX\s+IF\s+NOT\s+EXISTS\s+(\w+)\s+ON\s+(chat_message|message_alias)\s*\(} \
                    $stmt -> name table] && $table in $tables
                    && $name ni $have && ![dict exists $todo $name]} {
                dict set todo $name $stmt
            }
        }
    }
    if {![dict size $todo] || ![$db exists {SELECT 1 FROM chat_message}]} {
        return 0
    }
    set total [dict size $todo]
    set done 0
    TellUpgrade $progress indexes $done $total
    dict for {name stmt} $todo {
        $db eval $stmt
        TellUpgrade $progress indexes [incr done] $total
    }
    return $total
}

proc ::tacky::core::storage::TellUpgrade {progress step done total} {
    if {$progress eq ""} return
    if {[catch {{*}$progress $step $done $total} msg]} {
        catch {jlog warn "storage: the upgrade's progress callback failed: $msg"}
    }
}

# Create the schema in a fresh file, or refuse a file that is not at this
# schema. The version is written inside the transaction so it lands with the
# schema it describes. A file at any other version is a store from before
# the schema reset (or from something newer); it is named in the error and
# left untouched, for the user to delete by hand. PROGRESS is tacky_store's
# -onupgrade (BuildMissingIndexes).
# The release line that last wrote the store (app_state LINE_MARK), "" for
# none: a store no build with the mark opened (1.2.26 and earlier, 1.3.0-rc1
# and earlier).
proc ::tacky::core::storage::StoreLine {db} {
    variable LINE_MARK
    lassign $LINE_MARK mm mk
    if {![$db exists {SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'app_state'}]} {
        return ""
    }
    set v [$db onecolumn {SELECT CAST(value AS TEXT) FROM app_state WHERE module = $mm AND key = $mk}]
    expr {[string is integer -strict $v] ? $v : ""}
}

# The store marked as written by this line, unless a later one marked it
# (NewerStore refused that one already): a 1.2 store (12) becomes 13, and
# 1.2.27 on refuses it. Inside the caller's transaction.
proc ::tacky::core::storage::MarkLine {db} {
    variable STORE_LINE; variable LINE_MARK
    lassign $LINE_MARK mm mk
    set have [StoreLine $db]
    if {$have ne "" && $have >= $STORE_LINE} return
    set v [string cat $STORE_LINE]
    $db eval {INSERT OR REPLACE INTO app_state (module, key, value) VALUES ($mm, $mk, CAST($v AS BLOB))}
}

# Refuse (NEWER) a store a later release line wrote: a later user_version
# on a store since the reset, a later line's mark, or a column only a later
# line adds (NEWER_COLUMNS). Nothing is written to it; the error says which
# line, so a host can tell the user to open it with that version again.
proc ::tacky::core::storage::NewerStore {db path version} {
    variable SCHEMA_VERSION; variable STORE_LINE; variable NEWER_COLUMNS
    variable JID_MARK
    set newer ""
    set line [StoreLine $db]
    # One before the reset (up to v12) is Migrate's SCHEMA refusal: it has
    # neither mark.
    lassign $JID_MARK jm jk
    if {[string is integer -strict $version] && $version > $SCHEMA_VERSION
            && ($line ne "" || ([$db exists {SELECT 1 FROM sqlite_master
                                             WHERE type = 'table' AND name = 'app_state'}]
                                && [$db exists {SELECT 1 FROM app_state
                                                WHERE module = $jm AND key = $jk}]))} {
        set newer "schema v$version"
    }
    if {$newer eq "" && $line ne "" && $line > $STORE_LINE} {
        set newer "[expr {$line / 10}].[expr {$line % 10}]"
    }
    if {$newer eq ""} {
        dict for {table cols} $NEWER_COLUMNS {
            set have [$db eval "SELECT name FROM pragma_table_info('$table')"]
            dict for {col from} $cols {
                if {$col in $have} { set newer $from; break }
            }
            if {$newer ne ""} break
        }
    }
    if {$newer eq ""} return
    fail NEWER "cannot open $path: the store was written by a newer libtacky ($newer);\
        this build ([expr {$STORE_LINE / 10}].[expr {$STORE_LINE % 10}] line) does not read it.\
        It is left as it was: open it with that version again"
}

# The rows of each account filed under the empty chat JID, which is no
# chat: its messages -- the readable ones, a placeholder, a run of
# unreadable ones -- moved to message_archive as messagestore clearChat
# moves a chat's (out of every page, count and list; nothing of what they
# said deleted), and its holes and unreadable bookkeeping deleted (they
# say nothing but where no chat's archive was read). Asked by the
# primary key, account by account, so a store with none reads one index
# entry an account.
proc ::tacky::core::storage::ArchiveEmptyChat {db} {
    set now [::tacky::clock microseconds]
    foreach acc [$db eval {SELECT id FROM accounts}] {
        if {![$db exists {SELECT 1 FROM chat_message WHERE account_id = $acc AND chat_jid = ''}]
                && ![$db exists {SELECT 1 FROM chat_unreadable_msg
                                 WHERE account_id = $acc AND chat_jid = ''}]} continue
        $db eval {SELECT * FROM chat_message WHERE account_id = $acc AND chat_jid = ''
                  AND kind = 'message'} r {
            set row {}
            foreach c $r(*) { if {$c ne "account_id"} { dict set row $c $r($c) } }
            set ts $r(timestamp)
            $db eval {INSERT OR REPLACE INTO message_archive
                      (account_id, chat_jid, timestamp, archived_at, row)
                      VALUES ($acc, '', $ts, $now, $row)}
        }
        $db eval {DELETE FROM chat_message WHERE account_id = $acc AND chat_jid = ''}
        $db eval {DELETE FROM chat_unreadable_msg WHERE account_id = $acc AND chat_jid = ''}
        $db eval {DELETE FROM chat_archive_mark WHERE account_id = $acc AND chat_jid = ''}
    }
}

proc ::tacky::core::storage::Migrate {db path {progress ""}} {
    variable SCHEMA_VERSION
    variable SCHEMA_SQL; variable HISTORY_SQL
    set version [$db onecolumn {PRAGMA user_version}]
    set tables [$db onecolumn {SELECT count(*) FROM sqlite_master WHERE type = 'table'}]
    # Each step's transaction takes the write lock at its start (immediate),
    # waited for under busy_timeout: a deferred one that read the schema and
    # then wrote failed at once with "database is locked" when another
    # connection committed in between (SQLITE_BUSY_SNAPSHOT, which no busy
    # handler waits out) -- the live account's, beside an export opening the
    # same file.
    if {$version == 0 && $tables == 0} {
        $db transaction immediate {
            $db eval $SCHEMA_SQL
            $db eval $HISTORY_SQL
            FtsSecureDelete $db
            # Nothing to prepare in a new file.
            variable JID_MARK
            lassign $JID_MARK mm mk
            $db eval {INSERT INTO app_state (module, key, value) VALUES ($mm, $mk, CAST('1' AS BLOB))}
            MarkLine $db
            $db eval "PRAGMA user_version = $SCHEMA_VERSION"
        }
        return
    }
    # Written by a later line: refused before anything is changed.
    NewerStore $db $path $version
    # The first alpha's files were v1 too, before the roster's `approved`
    # and everything after; they have no OTR tables, this schema does (and
    # keeps them for this test since OTR itself left).
    variable MIGRATIONS
    if {$version >= 1 && $version <= $SCHEMA_VERSION
            && [$db onecolumn {SELECT count(*) FROM sqlite_master
                               WHERE type = 'table' AND name = 'otr_fingerprint'}]} {
        while {$version < $SCHEMA_VERSION} {
            set next [expr {$version + 1}]
            $db transaction immediate {
                $db eval [dict get $MIGRATIONS $version]
                $db eval "PRAGMA user_version = $next"
            }
            set version $next
        }
        # Columns this schema added to a table an existing file already has,
        # each nullable with nothing to fill in: added in place, whatever
        # version the file came up from, rather than as a step of its own.
        if {![$db onecolumn {SELECT count(*) FROM pragma_table_info('accounts')
                             WHERE name = 'fast_token_count'}]} {
            $db eval {ALTER TABLE accounts ADD COLUMN fast_token_count INTEGER
                      CHECK (fast_token_count IS NULL OR fast_token_count >= 0)}
        }
        foreach col {oauth_token oauth_refresh_token oauth_token_endpoint oauth_client_id oauth_client_secret
                     proxy sasl_pin} {
            if {![$db onecolumn {SELECT count(*) FROM pragma_table_info('accounts')
                                 WHERE name = $col}]} {
                $db eval "ALTER TABLE accounts ADD COLUMN $col TEXT"
            }
        }
        foreach col {tor i2p sasl2} {
            if {![$db onecolumn {SELECT count(*) FROM pragma_table_info('accounts') WHERE name = $col}]} {
                $db eval "ALTER TABLE accounts ADD COLUMN $col INTEGER CHECK ($col IS NULL OR $col IN (0,1))"
            }
        }
        # The invite columns (INVITE_COLUMNS), omemo_profiles
        # (OMEMO_COLUMNS), notice (NOTICE_COLUMNS), location
        # (LOCATION_COLUMNS), the sticker's (STICKER_COLUMNS) and fail_text
        # (FAIL_COLUMNS) and silent (SILENT_COLUMNS), NOT NULL
        # with a default; and the sticker packs' tables (STICKER_SQL).
        set have [$db eval {SELECT name FROM pragma_table_info('chat_message')}]
        variable INVITE_COLUMNS; variable INVITE_INDEX; variable OMEMO_COLUMNS
        variable NOTICE_COLUMNS; variable LOCATION_COLUMNS; variable PENDING_INDEX
        variable OWN_UNREAD_INDEX
        variable STICKER_COLUMNS; variable STICKER_SQL; variable STICKER_PACK_COLUMNS
        variable FAIL_COLUMNS; variable MTPROTO_SQL; variable ARCHIVE_SQL; variable READER_SQL
        variable DELETED_SQL
        variable SILENT_COLUMNS
        variable CONTENT_COLUMNS; variable CONTENT_SQL; variable MESSAGE_PATCH_SQL
        variable LINKMETA_COLUMNS; variable QUICK_COLUMNS
        variable EPHEMERAL_COLUMNS; variable EPHEMERAL_INDEX; variable SWEEP_INDEX
        variable MESSAGE_ID_COLUMNS; variable MESSAGE_ID_INDEX
        variable WIRE_ID_COLUMNS; variable WIRE_ID_INDEX
        variable MODERATION_COLUMNS; variable TRANSFER_COLUMNS
        variable REPLY_FALLBACK_COLUMNS; variable SPOILER_COLUMNS
        variable UNREAD_AGAIN_COLUMNS; variable UNREAD_AGAIN_INDEX
        variable UNREADABLE_LIVE_COLUMNS; variable UNREADABLE_LIVE_INDEX
        variable ROOM_SHOWN_COLUMNS
        variable COUNTED_LIVE_INDEX; variable WEBXDC_NOTIFY_INDEX
        # chat_message is STRICT, so each column added makes SQLite read the
        # whole table (ADD COLUMN's quick_check): as long as an index build
        # on a big store. Told to PROGRESS as the step `columns`, a piece
        # each, before the indexes, as BuildMissingIndexes tells those; not
        # for a store without messages.
        set addCols {}
        foreach {col def} [concat $INVITE_COLUMNS $OMEMO_COLUMNS $NOTICE_COLUMNS $LOCATION_COLUMNS \
                               $STICKER_COLUMNS $FAIL_COLUMNS $SILENT_COLUMNS $CONTENT_COLUMNS \
                               $LINKMETA_COLUMNS $QUICK_COLUMNS $EPHEMERAL_COLUMNS \
                               $MESSAGE_ID_COLUMNS $WIRE_ID_COLUMNS $MODERATION_COLUMNS \
                               $TRANSFER_COLUMNS $REPLY_FALLBACK_COLUMNS $SPOILER_COLUMNS \
                               $UNREAD_AGAIN_COLUMNS $UNREADABLE_LIVE_COLUMNS $ROOM_SHOWN_COLUMNS] {
            if {$col ni $have} { lappend addCols $col $def }
        }
        set colTotal [expr {[llength $addCols] / 2}]
        set colProgress [expr {$colTotal && [$db exists {SELECT 1 FROM chat_message}] ? $progress : ""}]
        $db transaction immediate {
            set colDone 0
            foreach {col def} $addCols {
                TellUpgrade $colProgress columns $colDone $colTotal
                $db eval "ALTER TABLE chat_message ADD COLUMN $col $def"
                incr colDone
            }
            if {$colTotal} { TellUpgrade $colProgress columns $colDone $colTotal }
            # chat_message_unread before transferred_from (1.3.0): made again.
            set unreadSql [$db onecolumn {SELECT sql FROM sqlite_master
                                          WHERE type = 'index' AND name = 'chat_message_unread'}]
            if {$unreadSql ne "" && [string first transferred_from $unreadSql] < 0} {
                $db eval {DROP INDEX chat_message_unread}
            }
            # chat_message_attach keyed by stamp alone (an older file): made again.
            set attachSql [$db onecolumn {SELECT sql FROM sqlite_master
                                          WHERE type = 'index' AND name = 'chat_message_attach'}]
            if {$attachSql ne "" && [string first chat_jid $attachSql] < 0} {
                $db eval {DROP INDEX chat_message_attach}
            }
            BuildMissingIndexes $db $progress [list $INVITE_INDEX $PENDING_INDEX \
                $OWN_UNREAD_INDEX $EPHEMERAL_INDEX $SWEEP_INDEX $MESSAGE_ID_INDEX \
                $WIRE_ID_INDEX $UNREAD_AGAIN_INDEX $UNREADABLE_LIVE_INDEX $CONTENT_SQL $MESSAGE_PATCH_SQL]
            $db eval $INVITE_INDEX
            $db eval $PENDING_INDEX
            $db eval $OWN_UNREAD_INDEX
            $db eval $EPHEMERAL_INDEX
            $db eval $SWEEP_INDEX
            $db eval $MESSAGE_ID_INDEX
            $db eval $WIRE_ID_INDEX
            $db eval $UNREAD_AGAIN_INDEX
            $db eval $UNREADABLE_LIVE_INDEX
            FillMessageIds $db
            # The state of modules a 1.3 beta had and 1.3.0 does not, dropped
            # once (app_state storage/parked_state_dropped): each DELETE reads
            # the whole of module_state, whose key starts with the account,
            # so not at every open.
            if {![$db exists {SELECT 1 FROM app_state WHERE module = 'storage'
                              AND key = 'parked_state_dropped'}]} {
                # The mls module's state of a 1.3 beta (its device, groups,
                # key packages, replay marks): MLS is not in 1.3.0 (parked
                # for 1.4), and nothing reads it; dropped, so no key
                # material lingers.
                $db eval {DELETE FROM module_state WHERE module = 'mls'}
                # The 1.3 betas' Megolm channels (mux-megolm/0, gone in
                # 1.3.0): their Matrix rooms and archive marks, read by
                # nothing now.
                $db eval {DELETE FROM module_state WHERE module = 'mux_megolm'}
                # The payment module's held invoices (XEP-0518, parked for
                # 2.0 too): nothing reads them in 1.3.0.
                $db eval {DELETE FROM module_state WHERE module = 'payment'}
                # The stories module's kept stories and views (XEP-0501,
                # parked for 2.0 too): nothing reads them in 1.3.0.
                $db eval {DELETE FROM module_state WHERE module = 'stories'}
                $db eval {INSERT OR REPLACE INTO app_state (module, key, value)
                          VALUES ('storage', 'parked_state_dropped', CAST('1' AS BLOB))}
            }
            $db eval $STICKER_SQL
            $db eval $CONTENT_SQL
            # message_patch's older kinds (edit, retract): rebuilt to
            # take late XEP-0447 sources too, its rows kept.
            set patchSql [$db onecolumn {SELECT sql FROM sqlite_master
                                         WHERE type = 'table' AND name = 'message_patch'}]
            if {$patchSql ne "" && [string first 'sources' $patchSql] < 0} {
                $db eval {ALTER TABLE message_patch RENAME TO message_patch_old;
                          DROP INDEX IF EXISTS message_patch_target}
                $db eval $MESSAGE_PATCH_SQL
                $db eval {INSERT INTO message_patch SELECT * FROM message_patch_old;
                          DROP TABLE message_patch_old}
            }
            # message_alias_target, on a file made before it.
            $db eval $MESSAGE_PATCH_SQL
            # mtproto_file keyed by the file id alone (an older file): rebuilt
            # under (account, chat, id), its rows kept.
            if {[$db exists {SELECT 1 FROM sqlite_master
                             WHERE type = 'table' AND name = 'mtproto_file'}]
                    && ![$db exists {SELECT 1 FROM pragma_table_info('mtproto_file')
                                     WHERE name = 'chat_jid' AND pk > 0}]} {
                $db eval {ALTER TABLE mtproto_file RENAME TO mtproto_file_old;
                          DROP INDEX IF EXISTS mtproto_file_chat}
                $db eval $MTPROTO_SQL
                $db eval {INSERT OR REPLACE INTO mtproto_file
                          (account_id, tg_id, chat_jid, random_id, access_hash, dc_id, size,
                           key_fingerprint, kind, key, iv, plain_size, mime, name, url)
                          SELECT account_id, tg_id, chat_jid, random_id, access_hash, dc_id, size,
                           key_fingerprint, kind, key, iv, plain_size, mime, name, url
                          FROM mtproto_file_old;
                          DROP TABLE mtproto_file_old}
            }
            $db eval $MTPROTO_SQL
            # A direct chat's ciphertext url (the direct mode's files, 1.2.0 to
            # 1.3.0-rc7; the mode parked to 2.0, the column kept).
            if {![$db exists {SELECT 1 FROM pragma_table_info('mtproto_file')
                              WHERE name = 'source'}]} {
                $db eval {ALTER TABLE mtproto_file ADD COLUMN source TEXT NOT NULL DEFAULT ''}
            }
            $db eval $ARCHIVE_SQL
            $db eval $DELETED_SQL
            # A table an older build made without body_hash gains it in place.
            if {![HasColumn $db message_deleted body_hash]} {
                $db eval {ALTER TABLE message_deleted ADD COLUMN body_hash TEXT NOT NULL DEFAULT ''}
            }
            # A room message's sender as it came (its nick and occupant id),
            # which a history relay answer must name: gained in place.
            foreach col {from_resource occupant_id} {
                if {![HasColumn $db chat_unreadable_msg $col]} {
                    $db eval "ALTER TABLE chat_unreadable_msg ADD COLUMN $col TEXT NOT NULL DEFAULT ''"
                }
            }
            if {![HasColumn $db chat_unreadable_msg live]} {
                $db eval {ALTER TABLE chat_unreadable_msg ADD COLUMN live INTEGER NOT NULL DEFAULT 0}
            }
            $db eval $COUNTED_LIVE_INDEX
            $db eval $READER_SQL
            # A table made by a build before read_at (1.2.22) gains it in place.
            if {![HasColumn $db chat_reader read_at]} {
                $db eval {ALTER TABLE chat_reader ADD COLUMN read_at INTEGER NOT NULL DEFAULT 0}
            }
            if {![HasColumn $db message_reaction seal]} {
                $db eval {ALTER TABLE message_reaction ADD COLUMN seal TEXT NOT NULL DEFAULT ''}
            }
            if {![HasColumn $db webxdc_update href]} {
                $db eval {ALTER TABLE webxdc_update ADD COLUMN href TEXT NOT NULL DEFAULT ''}
            }
            if {![HasColumn $db webxdc_update notify]} {
                $db eval {ALTER TABLE webxdc_update ADD COLUMN notify TEXT NOT NULL DEFAULT ''}
            }
            if {![HasColumn $db webxdc_update notice]} {
                $db eval {ALTER TABLE webxdc_update ADD COLUMN notice TEXT NOT NULL DEFAULT ''}
            }
            $db eval $WEBXDC_NOTIFY_INDEX
            # The rows a build through 1.3.0-rc10 filed under the empty chat
            # JID (messagestore NeedChat says how), moved out once, with
            # every table it touches made by now: no chat shows them, and
            # every catch-up bracketed them with a hole again.
            if {![$db exists {SELECT 1 FROM app_state WHERE module = 'storage'
                              AND key = 'empty_chat_archived'}]} {
                ArchiveEmptyChat $db
                $db eval {INSERT OR REPLACE INTO app_state (module, key, value)
                          VALUES ('storage', 'empty_chat_archived', CAST('1' AS BLOB))}
            }
            set packHas [$db eval {SELECT name FROM pragma_table_info('sticker_pack')}]
            foreach {col def} $STICKER_PACK_COLUMNS {
                if {$col ni $packHas} {
                    $db eval "ALTER TABLE sticker_pack ADD COLUMN $col $def"
                }
            }
            # The full-text triggers that leave a secret chat's rows out
            # (OTR's and MTProto's).
            variable FTS_TRIGGERS
            set trig [$db onecolumn {SELECT sql FROM sqlite_master
                                     WHERE type = 'trigger' AND name = 'chat_fts_insert'}]
            if {[string first 'mtproto' $trig] < 0} {
                $db eval {DROP TRIGGER IF EXISTS chat_fts_insert;
                          DROP TRIGGER IF EXISTS chat_fts_delete;
                          DROP TRIGGER IF EXISTS chat_fts_update}
                $db eval $FTS_TRIGGERS
            }
            FtsSecureDelete $db
            MarkLine $db
            # Every JID in the one spelling it is compared in, once (below).
            # In a savepoint of its own: should it fail, its changes go,
            # its mark is not written and the store opens as it was, the
            # next open trying again, rather than every open failing.
            if {[catch {$db transaction { MigrateJids $db }} err]} {
                set msg "storage: the JIDs of $path were not prepared, the store opens unmigrated: $err"
                if {[catch {jlog error $msg}]} { puts stderr $msg }
            }
        }
        return
    }
    fail SCHEMA "cannot open $path: the store predates the schema reset\
        (schema v$version, this build writes v$SCHEMA_VERSION and migrates only the stores since the reset);\
        delete the profile and start again"
}

# ---- the store ---------------------------------------------------------------

tacky::type tacky_store {
    # The sqlite3 command. Empty once closed.
    variable db ""
    # The transient file's path, deleted on destroy; empty for a real store.
    variable Temp ""

    # Opened once per process by tacky_type (accounts.db), and once per account
    # by tacky_client (<jid>.aps). -path "" or -transient 1 gives a temp file
    # that vanishes on destroy, which is what the tests and a transient (no
    # config dir) session use.
    option -path -default "" -readonly yes
    option -transient -default 0 -readonly yes
    # A raw 32-byte key, used as-is: the DEK a keyring wraps, fetched by
    # storage.tcl as each client is built. Empty means no key.
    option -rawkey -default "" -readonly yes
    # A passphrase, run through SQLCipher's own KDF: how every encrypted file
    # was keyed before the keyring, and still how such a legacy file is
    # opened the first time (storage.tcl adopts it onto a DEK from there).
    option -passphrase -default "" -readonly yes
    # A command prefix told how the one-time work of opening an existing
    # store at a newer schema stands (Migrate's BuildMissingIndexes, since
    # 1.3.0-rc1), with STEP DONE TOTAL appended: DONE 0 before the first
    # piece, then after each, the last time with DONE equal to TOTAL. Not
    # called when there is nothing slow to do (a new or empty store, or one
    # that has every index already). Errors it raises are logged and ignored.
    option -onupgrade -default "" -readonly yes

    constructor args {
        $self configurelist $args
        if {$options(-passphrase) ne "" && $options(-rawkey) ne ""} {
            error "tacky_store: -passphrase and -rawkey are exclusive"
        }
        set keyed [expr {$options(-passphrase) ne "" || $options(-rawkey) ne ""}]
        set path $options(-path)
        if {$options(-transient) || $path eq ""} {
            if {$keyed} { error "tacky_store: a transient store takes no key" }
            set Temp [::tacky::core::storage::TempPath]
            set path $Temp
        } else {
            ::tacky::core::storage::CreatePrivate $path
        }
        set db ${selfns}::db
        # A transient store starts as a copy of the process's migrated
        # template (TransientTemplate) and skips Migrate.
        set fromTemplate 0
        if {$Temp ne "" && [set tmpl [::tacky::core::storage::TransientTemplate]] ne ""
                && ![catch {$tmpl backup $path}]} {
            set fromTemplate 1
        }
        try {
            sqlite3 $db $path
            if {$keyed} {
                if {![::tacky::core::storage::HasCodec $db]} {
                    ::tacky::core::storage::fail OPEN "this build has no SQLCipher; only an unkeyed store can be opened"
                }
                # The first statement on the connection, before anything
                # reads a page: a wrong key surfaces at the probe below,
                # not as corruption.
                $db eval [::tacky::core::storage::KeyPragma key $options(-rawkey) $options(-passphrase)]
            }
            # Before anything reads a page (the probe first): a file another
            # connection holds locked for a moment -- the live account's,
            # beside an export opening the same file, or a checkpoint -- is
            # waited for, not failed as "database is locked". It reads no page, so
            # it may
            # follow the key.
            $db eval {PRAGMA busy_timeout = 5000}
            ::tacky::core::storage::ProbeKey $db
            # Per-connection state, so set here on every open. FULL: in WAL
            # mode NORMAL does not fsync on commit, and a power cut could lose
            # a write the connection has already acked to the server.
            $db eval {PRAGMA foreign_keys = ON}
            $db eval {PRAGMA journal_mode = WAL}
            # A transient store is deleted on close, so no commit to it can
            # outlive the process: it skips the fsync (the tests' stores, one
            # pair a fixture, and a session with no config dir).
            $db eval [expr {$Temp ne "" ? {PRAGMA synchronous = OFF} : {PRAGMA synchronous = FULL}}]
            # What is deleted or overwritten is zeroed in place, not left in
            # the file's free space: a removed setting (the app's old PIN
            # hash), a retracted message or a forgotten key cannot be read
            # back from a copy of the file.
            $db eval {PRAGMA secure_delete = ON}
            # And the write-ahead log is cut back to 4 MiB whenever a
            # checkpoint resets it, so a large purge's frames, which hold
            # the pages as they were, do not stay in a grown -wal file;
            # a purge also checkpoints at once (`scrub`).
            $db eval {PRAGMA journal_size_limit = 4194304}
            # And the connection keeps 100 prepared statements (the sqlite3
            # package's most; its default is 10), so a statement is compiled
            # once rather than on every use: a catch-up page runs some forty
            # distinct statements on the connection (the duplicate and
            # target lookups, the insert, the marks, OMEMO's session row),
            # and with ten cached most would be compiled again on every row (on the
            # rig's account walk, SQL 552 -> 246 ms, 530 -> 460 us a result
            # in-process).
            $db cache size 100
            if {!$fromTemplate} {
                ::tacky::core::storage::Migrate $db $path $options(-onupgrade)
            }
            # And the write-ahead log starts empty: its frames can hold the
            # earlier contents of pages since rewritten. Another connection
            # still reading keeps it from truncating, which is no error.
            catch {$db eval {PRAGMA wal_checkpoint(TRUNCATE)}}
        } on error {msg opts} {
            $self Close
            return -options $opts $msg
        }
    }

    destructor { $self Close }

    method Close {} {
        catch {$self settle}
        if {$db ne ""} {
            catch {$db close}
            set db ""
        }
        if {$Temp ne ""} {
            foreach f [list $Temp $Temp-wal $Temp-shm $Temp-journal] {
                file delete -force $f
            }
            set Temp ""
        }
    }

    # The sqlite3 command, for the modules that run SQL themselves
    # (messagestore, backup). `$store db` is the handle; `[$store db] eval`
    # runs in the caller's frame like any sqlite3 command.
    method db {} {
        if {$db eq ""} { ::tacky::core::storage::fail CLOSED "store is closed" }
        return $db
    }

    # Whether this store's package carries the codec. What the vault asks
    # before promising an encrypted file.
    method has_codec {} { ::tacky::core::storage::HasCodec [$self db] }

    # Checkpoint the write-ahead log into the file and truncate it, after
    # something was purged: the frames before a delete hold the pages as
    # they were, and would stay in the -wal for as long as the store is
    # open, the truncate at open being the only one. Best effort, as at
    # open: inside a transaction or a burst
    # (hold) it cannot run and nothing is done, another connection still
    # reading keeps the log from truncating. 1 when the log was truncated.
    method scrub {} {
        if {$db eq "" || $Burst ne ""} { return 0 }
        if {[catch {$db eval {PRAGMA wal_checkpoint(TRUNCATE)}} r]} { return 0 }
        expr {[lindex $r 0] == 0}
    }

    # Stage a copy of this store at `path`: encrypted with a raw key
    # (-rawkey BYTES), with a passphrase (-passphrase TEXT), or plaintext when
    # neither is given. Never touches this file; refuses to overwrite `path`,
    # since silently overwriting the staged copy of a half-finished migration
    # is how the only good copy gets lost.
    #
    # `PRAGMA rekey` only re-keys an already-encrypted file, so the copy is
    # written through an ATTACHed connection keyed on its own by
    # sqlcipher_export, which works in both directions; without the codec
    # (the browser build) a plaintext copy is VACUUM INTO.
    method export_to {path args} {
        $self db
        $self settle
        if {[file exists $path]} { ::tacky::core::storage::fail OPEN "$path already exists" }
        set rawkey [dict getdef $args -rawkey ""]
        set passphrase [dict getdef $args -passphrase ""]
        set keyed [expr {$rawkey ne "" || $passphrase ne ""}]
        # Born private, like the store itself; ATTACH would create it 0644.
        ::tacky::core::storage::CreatePrivate $path
        set target [string map {' ''} $path]
        try {
            if {[::tacky::core::storage::HasCodec $db]} {
                # ATTACH with an empty key, then key the attached schema
                # separately: two steps keep the key out of a statement that
                # already has a path interpolated into it.
                $db eval "ATTACH DATABASE '$target' AS export_target KEY ''"
                try {
                    if {$keyed} {
                        $db eval [::tacky::core::storage::KeyPragma export_target.key $rawkey $passphrase]
                    }
                    $db eval {SELECT sqlcipher_export('export_target')}
                    # The export copies the schema and the rows, not the
                    # header: the copy must open as this schema, not as v0.
                    $db eval "PRAGMA export_target.user_version = $::tacky::core::storage::SCHEMA_VERSION"
                } finally {
                    catch {$db eval {DETACH DATABASE export_target}}
                }
            } else {
                if {$keyed} {
                    ::tacky::core::storage::fail OPEN "this build has no SQLCipher; only a plaintext copy can be staged"
                }
                $db eval "VACUUM INTO '$target'"
            }
        } on error {msg opts} {
            file delete -force $path
            return -options $opts $msg
        }
        return
    }

    # ---- bursts ------------------------------------------------------------

    # One commit for a run of writes: `hold` opens a transaction that stays
    # open until `settle` commits it, so every write in between -- each
    # `submit`, each `$db transaction` of a module, which nest in it as
    # savepoints -- costs a savepoint, not a commit. The store runs WAL with
    # synchronous=FULL, so a commit is an fsync: a server's replay of a
    # suspended session's backlog (a laptop's sleep) would store a thousand
    # stanzas one commit each, 1.7 s of a resume's 6 on the rig's disk and
    # far more on a filesystem whose fsync is slow. The client
    # holds for the stanzas of a burst and settles before it acks them
    # (client.tcl DurableSoon, Durable), so nothing is acked before it is
    # on disk.
    #
    # The transaction is a `$db transaction` left open in a coroutine at a
    # yield: sqlite3's Tcl command counts its own nesting, so a raw BEGIN
    # would be committed or rolled back by the first module transaction to
    # end, where one it counts makes theirs savepoints, a failed one rolled
    # back to its own savepoint alone. What cannot run inside a transaction
    # (export_to's ATTACH and VACUUM INTO) and closing settle first.
    variable Burst ""

    method hold {} {
        if {$Burst ne "" || $db eq ""} return
        set Burst ${selfns}::burst
        coroutine $Burst apply {{db} { $db transaction { yield } }} $db
    }

    # Commit what the hold gathered; nothing when none is open. A failed
    # commit raises (the writes are rolled back), so the caller acks nothing.
    method settle {} {
        if {$Burst eq ""} return
        set co $Burst
        set Burst ""
        $co
        return
    }

    method holding {} { expr {$Burst ne ""} }

    # One stanza's writes inside the burst, to be taken back alone: `mark`
    # before it is handled, then `unmark`, or `back` when the store failed
    # it, which undoes what was written since and leaves the burst's other
    # writes. `back` answers 1 when it did, 0 when there is no mark any
    # more: a settle in between committed it, or SQLite rolled the whole
    # burst back itself (a full disk), which the next settle hears. (After
    # that the next `mark` begins a transaction of its own, which `unmark`
    # commits; the settle fails all the same, and the ack is held.)
    method mark {} {
        if {$Burst ne ""} { $db eval {SAVEPOINT tacky_stanza} }
        return
    }
    method unmark {} {
        if {$Burst ne ""} { catch {$db eval {RELEASE tacky_stanza}} }
        return
    }
    method back {} {
        if {$Burst eq "" || [catch {$db eval {ROLLBACK TO tacky_stanza}}]} { return 0 }
        return 1
    }

    # ---- writes ------------------------------------------------------------

    # Apply a list of ops -- the dicts the `op_*` procs below build -- as one
    # transaction: either every op lands or none does. Returns nothing; the
    # sqlite3 package has committed before this returns.
    method submit {ops} {
        $self db
        if {![llength $ops]} return
        try {
            $db transaction {
                foreach op $ops { $self Apply $op }
            }
        } on error {msg opts} {
            if {[lindex [dict get $opts -errorcode] 0] eq "TACKY"} {
                return -options $opts $msg
            }
            ::tacky::core::storage::fail BACKEND "storage backend error: $msg"
        }
        return
    }

    # The same as `submit`: there is no queue to flush. Kept under its old
    # name for the call sites that never had an ack to gate.
    method commit {ops} { $self submit $ops }

    # One op. Its fields become local variables so the SQL binds them by
    # name; bytes are bound as BLOBs (`@value`) whatever their Tcl shape.
    method Apply {op} {
        set fields $op
        foreach {k v} $fields { set $k $v }
        switch -- $op {
            put_app_state {
                $db eval {
                    INSERT INTO app_state (module, key, value) VALUES ($module, $key, @value)
                    ON CONFLICT (module, key) DO UPDATE SET value = excluded.value
                }
            }
            delete_app_state {
                $db eval {DELETE FROM app_state WHERE module = $module AND key = $key}
            }
            put_module_state {
                $db eval {
                    INSERT INTO module_state (account_id, module, key, value)
                    VALUES ($account, $module, $key, @value)
                    ON CONFLICT (account_id, module, key) DO UPDATE SET value = excluded.value
                }
            }
            delete_module_state {
                $db eval {
                    DELETE FROM module_state
                    WHERE account_id = $account AND module = $module AND key = $key
                }
            }
            set_account_settings {
                # Only the fields present in the op change: a caller toggling
                # `enabled` at startup must not wipe a saved password. An
                # empty string clears a nullable column; `port` and
                # `fast_token_count` are the numeric ones, "" for NULL.
                set sets {}
                foreach f {resource password websocket_url host tls proxy sasl_pin
                           user_agent_id fast_token fast_token_mechanism fast_token_expiry
                           oauth_token oauth_refresh_token oauth_token_endpoint oauth_client_id
                           oauth_client_secret} {
                    if {![dict exists $fields $f]} continue
                    if {[dict get $fields $f] eq ""} {
                        lappend sets "$f = NULL"
                    } else {
                        lappend sets "$f = \$$f"
                    }
                }
                if {[dict exists $fields port]} {
                    if {$port eq ""} {
                        lappend sets "port = NULL"
                    } else {
                        set port [expr {int($port)}]
                        lappend sets {port = $port}
                    }
                }
                foreach f {tor i2p sasl2} {
                    if {![dict exists $fields $f]} continue
                    if {[dict get $fields $f] eq ""} {
                        lappend sets "$f = NULL"
                    } else {
                        set $f [expr {[dict get $fields $f] ? 1 : 0}]
                        lappend sets "$f = \$$f"
                    }
                }
                if {[dict exists $fields fast_token_count]} {
                    if {$fast_token_count eq ""} {
                        lappend sets "fast_token_count = NULL"
                    } else {
                        set fast_token_count [expr {int($fast_token_count)}]
                        lappend sets {fast_token_count = $fast_token_count}
                    }
                }
                if {[dict exists $fields enabled]} {
                    set enabled [expr {$enabled ? 1 : 0}]
                    lappend sets {enabled = $enabled}
                }
                if {![llength $sets]} { lappend sets "id = id" }
                $db eval "UPDATE accounts SET [join $sets {, }] WHERE id = \$account"
                if {[$db changes] == 0} {
                    ::tacky::core::storage::fail NOT_FOUND "no such row: account $account"
                }
            }
            put_otr_key {
                $db eval {INSERT OR REPLACE INTO otr_key (account_id, dsa_private, created_ts)
                          VALUES ($account, @key, $created)}
            }
            put_otr_fingerprint {
                $db eval {INSERT OR REPLACE INTO otr_fingerprint
                          (account_id, peer_bare, fingerprint, trust, first_seen_ts, last_seen_ts)
                          VALUES ($account, $peer, $fp, $trust, $first, $last)}
            }
            put_mtproto_chat {
                $db eval {INSERT OR REPLACE INTO mtproto_chat
                          (account_id, chat_jid, chat_id, peer, access_hash, role, owner, state,
                           created, state_blob)
                          VALUES ($account, $chat, $chat_id, $peer, $access_hash, $role, $owner,
                                  $state, $created, @state_blob)}
            }
            delete_mtproto_chat {
                $db eval {DELETE FROM mtproto_chat WHERE account_id = $account AND chat_jid = $chat}
                $db eval {DELETE FROM mtproto_file WHERE account_id = $account AND chat_jid = $chat}
            }
            delete_mtproto_files {
                $db eval {DELETE FROM mtproto_file WHERE account_id = $account AND chat_jid = $chat}
            }
            put_mtproto_file {
                $db eval {INSERT OR REPLACE INTO mtproto_file
                          (account_id, tg_id, chat_jid, random_id, access_hash, dc_id, size,
                           key_fingerprint, kind, key, iv, plain_size, mime, name, url, source)
                          VALUES ($account, $tg_id, $chat_jid, $random_id, $access_hash, $dc_id,
                                  $size, $key_fingerprint, $kind, @key, @iv, $plain_size, $mime,
                                  $name, $url, $source)}
            }
            remove_account {
                # The cascade takes every row of the account with it.
                $db eval {DELETE FROM accounts WHERE id = $account}
                if {[$db changes] == 0} {
                    ::tacky::core::storage::fail NOT_FOUND "no such row: account $account"
                }
            }
            upsert_roster_item {
                set groups [join $groups \n]
                set approved [expr {$approved ? 1 : 0}]
                if {$name eq ""} { unset name }
                if {$ask eq ""} { unset ask }
                $db eval {
                    INSERT INTO roster (account_id, bare_jid, name, subscription, ask, groups, approved)
                    VALUES ($account, $bare, $name, $subscription, $ask, $groups, $approved)
                    ON CONFLICT (account_id, bare_jid) DO UPDATE SET
                        name = excluded.name, subscription = excluded.subscription,
                        ask = excluded.ask, groups = excluded.groups,
                        approved = excluded.approved
                }
            }
            remove_roster_item {
                $db eval {DELETE FROM roster WHERE account_id = $account AND bare_jid = $bare}
            }
            clear_roster {
                # The version goes with the items it described (XEP-0237):
                # a version kept over an emptied store would have the next
                # fetch answered "nothing changed" and the roster stay empty.
                # A full result sets its own version after this in the group.
                $db eval {DELETE FROM roster WHERE account_id = $account}
                $db eval {DELETE FROM roster_meta WHERE account_id = $account}
            }
            set_roster_version {
                if {$version eq ""} { unset version }
                $db eval {
                    INSERT INTO roster_meta (account_id, version) VALUES ($account, $version)
                    ON CONFLICT (account_id) DO UPDATE SET version = excluded.version
                }
            }
            upsert_pep_item {
                $db eval {
                    INSERT INTO pep_items (account_id, publisher, node, item_id, payload, at)
                    VALUES ($account, $publisher, $node, $item_id, @payload, $at)
                    ON CONFLICT (account_id, publisher, node, item_id) DO UPDATE SET
                        payload = excluded.payload, at = excluded.at
                }
            }
            remove_pep_item {
                $db eval {
                    DELETE FROM pep_items
                    WHERE account_id = $account AND publisher = $publisher
                      AND node = $node AND item_id = $item_id
                }
            }
            clear_pep_node {
                $db eval {
                    DELETE FROM pep_items
                    WHERE account_id = $account AND publisher = $publisher AND node = $node
                }
            }
            default {
                ::tacky::core::storage::fail ARG "unknown store op \"$op\""
            }
        }
    }

    # ---- accounts ----------------------------------------------------------

    # The storage owns the JID-to-id mapping; callers never invent an id.
    # Returns the id, creating the account if it is new.
    method account_id {jid} {
        $self db
        set id [$db onecolumn {SELECT id FROM accounts WHERE bare_jid = $jid}]
        if {$id ne ""} { return $id }
        set at [tacky::clock milliseconds]
        $db eval {INSERT INTO accounts (bare_jid, created_at) VALUES ($jid, $at)}
        return [$db last_insert_rowid]
    }

    method account_find {jid} {
        $self db
        $db onecolumn {SELECT id FROM accounts WHERE bare_jid = $jid}
    }

    # Every account with its settings, in creation order, as a list of dicts:
    # {account N jid J resource R enabled 0|1 password P websocket_url U
    #  host H port P tls starttls|direct proxy X tor 0|1 i2p 0|1 sasl2 0|1|""
    #  sasl_pin PIN
    #  user_agent_id I fast_token T fast_token_mechanism M fast_token_expiry E
    #  fast_token_count N oauth_token T oauth_refresh_token R
    #  oauth_token_endpoint U oauth_client_id C oauth_client_secret S}
    # An unset resource, password, URL, endpoint column or device credential
    # is "" here, NULL in the file; `port` is a number when set.
    method account_list {} {
        $self db
        set out {}
        $db eval {
            SELECT id, bare_jid, resource, enabled, password, websocket_url,
                   host, port, tls, proxy, tor, i2p, sasl2, sasl_pin,
                   user_agent_id, fast_token, fast_token_mechanism, fast_token_expiry,
                   fast_token_count,
                   oauth_token, oauth_refresh_token, oauth_token_endpoint, oauth_client_id,
                   oauth_client_secret
            FROM accounts ORDER BY id
        } row {
            lappend out [$self NormalizeAccount [array get row]]
        }
        return $out
    }

    method account_get {id} {
        $self db
        $db eval {
            SELECT id, bare_jid, resource, enabled, password, websocket_url,
                   host, port, tls, proxy, tor, i2p, sasl2, sasl_pin,
                   user_agent_id, fast_token, fast_token_mechanism, fast_token_expiry,
                   fast_token_count,
                   oauth_token, oauth_refresh_token, oauth_token_endpoint, oauth_client_id,
                   oauth_client_secret
            FROM accounts WHERE id = $id
        } row {
            return [$self NormalizeAccount [array get row]]
        }
        return ""
    }

    method NormalizeAccount {row} {
        set out [dict create account [dict get $row id] jid [dict get $row bare_jid]]
        foreach k {resource enabled password websocket_url host port tls proxy tor i2p sasl2 sasl_pin
                   user_agent_id fast_token fast_token_mechanism fast_token_expiry
                   fast_token_count
                   oauth_token oauth_refresh_token oauth_token_endpoint oauth_client_id
                   oauth_client_secret} {
            dict set out $k [dict get $row $k]
        }
        dict set out enabled [expr {[dict get $row enabled] != 0}]
        foreach k {tor i2p} {
            dict set out $k [expr {[dict get $row $k] eq "" ? 0 : [dict get $row $k] != 0}]
        }
        # As stored: "" (NULL, every row from before the column too) SASL2
        # when offered and held to sasl_pin, 1 required, 0 off.
        if {[dict get $row sasl2] ne ""} {
            dict set out sasl2 [expr {[dict get $row sasl2] != 0}]
        }
        return $out
    }

    # ---- app state: arbitrary host preferences -----------------------------
    #
    # For keys the storage does not know. Anything with a shape gets a typed
    # method instead -- an account is columns, not a blob.

    # The value as bytes, "" when absent.
    method app_get {module key} {
        $self db
        $db onecolumn {SELECT value FROM app_state WHERE module = $module AND key = $key}
    }

    # The same; kept under the name the callers that meant bytes used.
    method app_get_bytes {module key} { $self app_get $module $key }

    method app_keys {module {prefix ""}} {
        $self db
        # A literal-prefix range rather than LIKE, whose % and _ are wildcards.
        $db eval {
            SELECT key FROM app_state
            WHERE module = $module AND substr(key, 1, length($prefix)) = $prefix
            ORDER BY key
        }
    }

    # ---- module state: opaque per-account state ----------------------------

    method module_get {account module key} {
        $self db
        $db onecolumn {
            SELECT value FROM module_state
            WHERE account_id = $account AND module = $module AND key = $key
        }
    }

    # Text stored as UTF-8 bytes in module state; "" when absent.
    method module_get_text {account module key} {
        set b [$self module_get $account $module $key]
        if {$b eq ""} { return "" }
        return [encoding convertfrom utf-8 $b]
    }

    # {key bytes key bytes ...} for every key under `prefix`, in key order.
    # This is how OMEMO restores a ratchet store: it has no other list of which
    # sessions exist.
    #
    # The keys from the prefix up to the prefix and a 0xFF byte, a range
    # down the primary key: no UTF-8 text holds that byte, so in the key's
    # (BINARY, byte by byte) order exactly the keys that start with the
    # prefix lie between the two, the empty prefix's every key. A
    # `substr(key, ...) = $prefix` read every key of the module.
    method module_prefix {account module {prefix ""}} {
        $self db
        $db eval {
            SELECT key, value FROM module_state
            WHERE account_id = $account AND module = $module
              AND key >= $prefix AND key < $prefix || CAST(X'FF' AS TEXT)
            ORDER BY key
        }
    }

    # ---- OTR (encryption/otr/otr.tcl) ------------------------------------------------

    # The account's long-term OTR key on this device, {dsa_private BYTES
    # created_ts N}, or "" when none was made yet.
    method otr_key {account} {
        $self db
        set row ""
        $db eval {SELECT dsa_private, created_ts FROM otr_key WHERE account_id = $account} r {
            set row [dict create dsa_private $r(dsa_private) created_ts $r(created_ts)]
        }
        return $row
    }

    # Every fingerprint seen of a peer's bare JID, {fingerprint F trust T
    # first_seen_ts N last_seen_ts N} each, newest first.
    method otr_fingerprints {account peer} {
        $self db
        set out {}
        $db eval {SELECT fingerprint, trust, first_seen_ts, last_seen_ts FROM otr_fingerprint
                  WHERE account_id = $account AND peer_bare = $peer ORDER BY last_seen_ts DESC} r {
            lappend out [dict create fingerprint $r(fingerprint) trust $r(trust) \
                first_seen_ts $r(first_seen_ts) last_seen_ts $r(last_seen_ts)]
        }
        return $out
    }

    # ---- MTProto secret chats (encryption/mtproto/mtproto.tcl) -------------------------

    # Every secret chat of the account on this device, {chat_jid chat_id peer
    # access_hash role owner state created state_blob} each.
    method mtproto_chats {account} {
        $self db
        set out {}
        $db eval {SELECT chat_jid, chat_id, peer, access_hash, role, owner, state, created,
                         state_blob FROM mtproto_chat WHERE account_id = $account
                  ORDER BY created, chat_jid} r {
            lappend out [dict create chat_jid $r(chat_jid) chat_id $r(chat_id) peer $r(peer) \
                access_hash $r(access_hash) role $r(role) owner $r(owner) state $r(state) \
                created $r(created) state_blob $r(state_blob)]
        }
        return $out
    }

    # One file reference by the mtproto: url its row's attachment carries
    # (which names the chat as well as the file id), as put, or "".
    method mtproto_file {account url} {
        $self db
        set row ""
        $db eval {SELECT * FROM mtproto_file WHERE account_id = $account AND url = $url} r {
            set row [dict create]
            foreach c $r(*) { if {$c ne "account_id"} { dict set row $c $r($c) } }
        }
        return $row
    }

    # Every file reference of one chat.
    method mtproto_files {account chat} {
        $self db
        set out {}
        $db eval {SELECT * FROM mtproto_file WHERE account_id = $account AND chat_jid = $chat
                  ORDER BY tg_id} r {
            set row [dict create]
            foreach c $r(*) { if {$c ne "account_id"} { dict set row $c $r($c) } }
            lappend out $row
        }
        return $out
    }

    # ---- roster ------------------------------------------------------------

    method roster_version {account} {
        $self db
        $db onecolumn {SELECT version FROM roster_meta WHERE account_id = $account}
    }

    # Every roster entry as a dict {jid name subscription ask groups approved},
    # in JID order.
    method roster_items {account} {
        $self db
        set out {}
        $db eval {
            SELECT bare_jid, name, subscription, ask, groups, approved FROM roster
            WHERE account_id = $account ORDER BY bare_jid
        } row {
            lappend out [$self NormalizeRoster [array get row]]
        }
        return $out
    }

    method roster_item {account bare} {
        $self db
        $db eval {
            SELECT bare_jid, name, subscription, ask, groups, approved FROM roster
            WHERE account_id = $account AND bare_jid = $bare
        } row {
            return [$self NormalizeRoster [array get row]]
        }
        return ""
    }

    method NormalizeRoster {row} {
        dict create jid [dict get $row bare_jid] \
            name [dict get $row name] \
            subscription [dict get $row subscription] \
            ask [dict get $row ask] \
            groups [lsearch -all -inline -not -exact [split [dict get $row groups] \n] ""] \
            approved [expr {[dict get $row approved] != 0}]
    }

    # ---- PEP items -----------------------------------------------------------

    # {item_id bytes item_id bytes ...} for every item of a node, in id order.
    method pep_items {account publisher node} {
        $self db
        $db eval {
            SELECT item_id, payload FROM pep_items
            WHERE account_id = $account AND publisher = $publisher AND node = $node
            ORDER BY item_id
        }
    }

    # The payload bytes of one item, or "" when absent.
    method pep_item {account publisher node itemId} {
        $self db
        $db onecolumn {
            SELECT payload FROM pep_items
            WHERE account_id = $account AND publisher = $publisher
              AND node = $node AND item_id = $itemId
        }
    }

    # {publisher payload at publisher payload at ...} for one item id of a
    # node across every publisher, in publisher order: a module's cache of
    # its contacts' PEP items (mood, geoloc).
    method pep_node_items {account node itemId} {
        $self db
        $db eval {
            SELECT publisher, payload, at FROM pep_items
            WHERE account_id = $account AND node = $node AND item_id = $itemId
            ORDER BY publisher
        }
    }

    # The publishers with the item itemId of a node who are not in the
    # roster and have no message in the history (a notice of a request is
    # none), newest `at` first (nick.tcl's carried nicks).
    method pep_loose {account node itemId} {
        $self db
        $db eval {
            SELECT publisher FROM pep_items AS p
            WHERE account_id = $account AND node = $node AND item_id = $itemId
              AND NOT EXISTS (SELECT 1 FROM roster
                  WHERE account_id = $account AND bare_jid = p.publisher)
              AND NOT EXISTS (SELECT 1 FROM chat_message
                  WHERE account_id = $account AND chat_jid = p.publisher
                    AND kind = 'message' AND notice = '')
            ORDER BY at DESC, publisher
        }
    }

    # The payload of one item as UTF-8 text, or "" when absent.
    method pep_item_text {account publisher node itemId} {
        set b [$self pep_item $account $publisher $node $itemId]
        if {$b eq ""} { return "" }
        return [encoding convertfrom utf-8 $b]
    }

    # {item_id payload at ...} for every item of a node, newest `at`
    # first (ties by id): a module's own bounded cache of a feed
    # (microblog's posts).
    method pep_items_newest {account publisher node} {
        $self db
        $db eval {
            SELECT item_id, payload, at FROM pep_items
            WHERE account_id = $account AND publisher = $publisher AND node = $node
            ORDER BY at DESC, item_id
        }
    }

    # {item_id at ...} of a node, newest `at` first (ties by id) as
    # pep_items_newest orders them, past the first $offset: the ids alone,
    # no payload read (microblog's bound and reconciliation).
    method pep_item_ids {account publisher node {offset 0}} {
        $self db
        if {![string is entier -strict $offset] || $offset < 0} { set offset 0 }
        $db eval {
            SELECT item_id, at FROM pep_items
            WHERE account_id = $account AND publisher = $publisher AND node = $node
            ORDER BY at DESC, item_id LIMIT -1 OFFSET $offset
        }
    }

    # {payload at} of one item, {} when absent.
    method pep_item_row {account publisher node itemId} {
        $self db
        $db eval {
            SELECT payload, at FROM pep_items
            WHERE account_id = $account AND publisher = $publisher
              AND node = $node AND item_id = $itemId
        }
    }

    # The `at` (milliseconds) of one item, or "" when absent.
    method pep_item_at {account publisher node itemId} {
        $self db
        $db onecolumn {
            SELECT at FROM pep_items
            WHERE account_id = $account AND publisher = $publisher
              AND node = $node AND item_id = $itemId
        }
    }
}

# ---- op builders -----------------------------------------------------------
#
# One proc per storage op, each producing a dict {op <name> field value ...}
# for `submit`. They are procs rather than methods because a group is built
# before it is submitted, and often by a different module than the one that
# submits it. Bytes are passed as they are; "" in a nullable text field means
# NULL.

proc ::tacky::core::storage::op_app_put {module key value} {
    dict create op put_app_state module $module key $key value $value
}

proc ::tacky::core::storage::op_app_delete {module key} {
    dict create op delete_app_state module $module key $key
}

proc ::tacky::core::storage::op_module_put {account module key value} {
    dict create op put_module_state account $account module $module key $key value $value
}

# Text as module state: stored as UTF-8 bytes, read back with module_get_text.
proc ::tacky::core::storage::op_module_put_text {account module key text} {
    op_module_put $account $module $key [encoding convertto utf-8 $text]
}

proc ::tacky::core::storage::op_module_delete {account module key} {
    dict create op delete_module_state account $account module $module key $key
}

# Only the named fields are changed. Omitting one leaves it alone; passing an
# empty string for resource/password clears it. That distinction is why the
# op carries only the fields given: toggling `enabled` at startup must not
# wipe a saved password. `-port` is a numeric column: a number goes
# through as one, "" as NULL; `-tor` and `-i2p` boolean ones, "" NULL (off);
# `-sasl2` a boolean one, "" NULL (SASL2 when offered, held to the pin);
# `-sasl_pin` text, "" NULL (no pin).
# The account's OTR key on this device (otr_key), replaced whole.
proc ::tacky::core::storage::op_otr_key_put {account key created} {
    dict create op put_otr_key account $account key $key created $created
}

# An MTProto secret chat's row (mtproto_chat), replaced whole.
proc ::tacky::core::storage::op_mtproto_chat_put {account chat fields} {
    set op [dict create op put_mtproto_chat account $account chat $chat]
    foreach k {chat_id peer access_hash role owner state created state_blob} {
        dict set op $k [dict get $fields $k]
    }
    return $op
}

# A secret chat's row and its files' rows deleted.
proc ::tacky::core::storage::op_mtproto_chat_delete {account chat} {
    dict create op delete_mtproto_chat account $account chat $chat
}

# Every file reference of a secret chat (mtproto_file) deleted, the chat's
# row kept.
proc ::tacky::core::storage::op_mtproto_files_delete {account chat} {
    dict create op delete_mtproto_files account $account chat $chat
}

# One file reference of a secret chat (mtproto_file), replaced whole.
proc ::tacky::core::storage::op_mtproto_file_put {account fields} {
    set op [dict create op put_mtproto_file account $account]
    foreach {k d} {tg_id 0 chat_jid "" random_id 0 access_hash 0 dc_id 0 size 0
            key_fingerprint 0 kind encrypted key "" iv "" plain_size 0 mime "" name "" url ""
            source ""} {
        set v [dict getdef $fields $k $d]
        if {$v eq "" && $k ni {chat_jid key iv mime name url source}} { set v $d }
        dict set op $k $v
    }
    return $op
}

# One peer fingerprint's row (otr_fingerprint), replaced whole.
proc ::tacky::core::storage::op_otr_fingerprint_put {account peer fp trust first last} {
    dict create op put_otr_fingerprint account $account peer $peer fp $fp trust $trust \
        first $first last $last
}

proc ::tacky::core::storage::op_account_settings {account args} {
    set op [dict create op set_account_settings account $account]
    foreach {opt name} {-resource resource -password password -websocket_url websocket_url
                        -host host -port port -tls tls -proxy proxy -tor tor -i2p i2p -sasl2 sasl2
                        -sasl_pin sasl_pin
                        -user_agent_id user_agent_id -fast_token fast_token
                        -fast_token_mechanism fast_token_mechanism
                        -fast_token_expiry fast_token_expiry
                        -fast_token_count fast_token_count
                        -oauth_token oauth_token -oauth_refresh_token oauth_refresh_token
                        -oauth_token_endpoint oauth_token_endpoint
                        -oauth_client_id oauth_client_id
                        -oauth_client_secret oauth_client_secret} {
        if {[dict exists $args $opt]} {
            dict set op $name [dict get $args $opt]
        }
    }
    if {[dict exists $args -enabled]} {
        dict set op enabled [expr {[dict get $args -enabled] ? 1 : 0}]
    }
    return $op
}

# A roster entry. `groups` is a Tcl list; `approved` a boolean.
proc ::tacky::core::storage::op_roster_put {account bare args} {
    array set o {-name "" -subscription none -ask "" -groups {} -approved 0}
    array set o $args
    dict create op upsert_roster_item account $account bare $bare \
        name $o(-name) subscription $o(-subscription) ask $o(-ask) \
        groups $o(-groups) approved [expr {$o(-approved) ? 1 : 0}]
}
proc ::tacky::core::storage::op_roster_remove {account bare} {
    dict create op remove_roster_item account $account bare $bare
}
proc ::tacky::core::storage::op_roster_clear {account} {
    dict create op clear_roster account $account
}
proc ::tacky::core::storage::op_roster_version {account version} {
    dict create op set_roster_version account $account version $version
}

# A PEP/pubsub item. `payload` is bytes; `at` milliseconds.
proc ::tacky::core::storage::op_pep_put {account publisher node itemId payload {at ""}} {
    if {$at eq ""} { set at [tacky::clock milliseconds] }
    dict create op upsert_pep_item account $account \
        publisher $publisher node $node item_id $itemId payload $payload at [expr {int($at)}]
}
proc ::tacky::core::storage::op_pep_remove {account publisher node itemId} {
    dict create op remove_pep_item account $account \
        publisher $publisher node $node item_id $itemId
}
proc ::tacky::core::storage::op_pep_clear {account publisher node} {
    dict create op clear_pep_node account $account publisher $publisher node $node
}

proc ::tacky::core::storage::op_account_remove {account} {
    dict create op remove_account account $account
}
