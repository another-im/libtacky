"""
OMEMO echo bots.

Adapted from https://github.com/Syndace/slixmpp-omemo/blob/main/examples/echo_client.py
via ~/.local/src/picomemo/test/bot-omemo.py. One process runs one or more
bots, each its own account and its own OMEMO mode (omemo_peer.py):

    legacy   OMEMO 0.3 alone (eu.siacs.conversations.axolotl), as Gajim
    v2       OMEMO 2 alone (urn:xmpp:omemo:2, XEP-0420 envelope), as Kaidan
    dual     both, each device of a peer under the best both speak, as
             Conversations with OMEMO 2

What a bot does with a message it can open (1:1, chat or normal):

    <text>          echoes <text>, encrypted the bot's way
    INFO:<text>     answers "INFO:<text> rx=<p> got=<list>": rx the version
                    that opened our message (legacy or v2), got the versions
                    of every <encrypted/> our stanza carried, in order
                    (e.g. "legacy,v2") -- so a test can assert the profile
    BURST:<n>       sends n unprompted messages "burst 0".."burst n-1"
    an OMEMO 2 envelope with an empty body, or one whose content attaches
    to another message (<attach-to/>: an album's announcement, its source
    messages, a caption), is not echoed: the bot answers
    "CONTENT:<name>=<n>,... rx=<p>", the envelope's <content/> children
    but the body counted by local name, sorted
    JOIN:<room>     joins the room (also accepted unencrypted, and on a
                    XEP-0045 mediated or XEP-0249 direct invite), answering
                    "JOINED:<room>" the way the request came (encrypted or not)

In a room it has joined (members-only, non-anonymous: the real JIDs are
what OMEMO encrypts to) the bot reads every live groupchat message that is
not its own and not another bot's echo, and answers in the room
"[<user> rx=<p> got=<list>] <text>", encrypted to every occupant it can
reach (an occupant with no device in a version the bot speaks is left out
and logged). Every RX line in the log names the version too.

Configuration (environment):

    OMEMO_BOTS               "user:password:mode ..." -- the bots to run
                             (domain: BOT_DOMAIN, else XMPP_HOST)
    BOT_JID, BOT_PASSWORD    one bot, when OMEMO_BOTS is unset; BOT_MODE
                             (default legacy) its mode
    XMPP_HOST, XMPP_PORT     server address (resolvable from the container)
    CA_PATH                  path to the CA cert that signs the server's cert
    BOT_LOG                  a file the log is written to as well as stdout
                             (default /tmp/omemo-bot.log)

The harness reads that file, not the container engine's log: under podman the
engine's log is journald, which drops lines once a user's containers have
logged 10000 in 30 s (RateLimitBurst), and after a whole-suite run's debug
Prosody the bot's "OMEMO bot online" was such a line. Each bot logs
"OMEMO bot online jid=<bare> mode=<mode> device=<id>" once it has published.
"""

import asyncio
import logging
import os
import re
import sys
import traceback
from collections import Counter
from typing import Any, Dict, List, Optional, Tuple

from slixmpp.clientxmpp import ClientXMPP
from slixmpp.jid import JID
from slixmpp.stanza import Message
from slixmpp.xmlstream.handler import CoroutineCallback
from slixmpp.xmlstream.matcher import MatchXPath

import omemo_peer
from omemo_peer import MODES, OmemoPlugin, encrypt_to_reachable, encrypted_elements


NS_DELAY = "urn:xmpp:delay"
NS_MUC_USER = "http://jabber.org/protocol/muc#user"
NS_CONFERENCE = "jabber:x:conference"


class OmemoEchoBot(ClientXMPP):
    def __init__(self, jid: str, password: str, mode: str, address: Tuple[str, int]) -> None:
        super().__init__(jid, password)
        if mode not in MODES:
            raise ValueError(f"unknown OMEMO mode {mode!r} (one of {', '.join(MODES)})")
        self.omemo_mode = mode
        self._address = address
        self.log = logging.getLogger(f"omemo_bot.{JID(jid).user}")
        # Rooms joined (bare JID -> our nick), and the joins still waiting
        # for our own presence: room -> (requester JID, answer encrypted?).
        self.rooms: Dict[str, str] = {}
        self._joining: Dict[str, Tuple[Optional[JID], bool]] = {}
        self.add_event_handler("session_start", self._on_session_start)
        # Say each step on the way online, so a bot that does not get there
        # says where it stopped (with_bot.sh names that step), and dial again
        # when the connection fails or drops.
        self.add_event_handler("connection_failed", self._on_connection_failed)
        self.add_event_handler("disconnected", self._on_disconnected)
        self.add_event_handler("failed_auth", lambda e: self.log.error("authentication failed: %s", e))
        self.add_event_handler("connecting", lambda e: self.log.info("connecting"))
        self.add_event_handler("connected", lambda e: self.log.info("connected, negotiating"))
        self.add_event_handler("tls_success", lambda e: self.log.info("TLS up, authenticating"))
        self.add_event_handler("auth_success", lambda e: self.log.info("authenticated, binding"))
        self.add_event_handler("groupchat_presence", self._on_groupchat_presence)
        self.register_handler(CoroutineCallback(
            "Messages",
            MatchXPath(f"{{{self.default_ns}}}message"),
            self._on_message,
        ))

    @property
    def omemo(self) -> OmemoPlugin:
        return self["xep_0384"]

    def dial(self) -> None:
        # The address every time: ClientXMPP.connect() with none dials the
        # JID's domain on 5222 by SRV, whatever XMPP_HOST and XMPP_PORT say.
        self.connect(self._address, force_starttls=True)

    # One dial pending at a time: a failed dial says both connection_failed
    # and disconnected, and a dial apiece doubled the dials on every round.
    def _redial(self) -> None:
        if getattr(self, "_redial_handle", None) is None:
            self._redial_handle = asyncio.get_event_loop().call_later(2, self._redial_now)

    def _redial_now(self) -> None:
        self._redial_handle = None
        self.dial()

    def _on_connection_failed(self, event: Any) -> None:
        self.log.error("connection failed: %s; retrying in 2 s", event)
        self._redial()

    def _on_disconnected(self, event: Any) -> None:
        self.log.warning("disconnected: %s; reconnecting in 2 s", event)
        self._redial()

    async def _on_session_start(self, _event: Any) -> None:
        self.send_presence()
        self.get_roster()
        # get_session_manager() resolves once the SessionManager has set up
        # and published our device list(s) and bundle(s) to PEP. That is
        # exactly the readiness signal the harness probes for.
        try:
            device = await self.omemo.own_device_id()
        except Exception:
            self.log.error("session manager init failed:\n%s", traceback.format_exc())
            return
        for room, nick in list(self.rooms.items()):
            self._join(room, None, False)
        self.log.info("OMEMO bot online jid=%s mode=%s device=%d",
                      self.boundjid.bare, self.omemo_mode, device)

    # -- rooms -------------------------------------------------------------

    def _join(self, room: str, requester: Optional[JID], encrypted: bool) -> None:
        room = JID(room).bare
        nick = self.boundjid.user
        self.rooms[room] = nick
        self._joining[room] = (requester, encrypted)
        self.log.info("joining %s as %s", room, nick)
        # No history: a room's earlier messages are earlier runs'.
        self["xep_0045"].join_muc(JID(room), nick, maxhistory="0")

    async def _on_groupchat_presence(self, pres: Any) -> None:
        room = pres["from"].bare
        if room not in self._joining or pres["from"].resource != self.rooms.get(room):
            return
        if pres["type"] == "error":
            self.log.error("join %s refused: %s", room, pres["error"]["condition"])
            self._joining.pop(room, None)
            return
        requester, encrypted = self._joining.pop(room)
        self.log.info("joined %s", room)
        if requester is not None:
            await self._reply(requester, "chat", f"JOINED:{room}", encrypted)

    def _occupant_jids(self, room: str) -> List[str]:
        muc = self["xep_0045"]
        out = []
        for nick in muc.get_roster(JID(room)) or []:
            real = muc.get_jid_property(JID(room), nick, "jid")
            if real and JID(real).bare != self.boundjid.bare:
                out.append(JID(real).bare)
        return sorted(set(out))

    # -- messages ----------------------------------------------------------

    def _invite_room(self, stanza: Message) -> Optional[str]:
        direct = stanza.xml.find(f"{{{NS_CONFERENCE}}}x")
        if direct is not None and direct.get("jid"):
            return direct.get("jid")
        user = stanza.xml.find(f"{{{NS_MUC_USER}}}x")
        if user is not None and user.find(f"{{{NS_MUC_USER}}}invite") is not None:
            return stanza["from"].bare
        return None

    async def _on_message(self, stanza: Message) -> None:
        sender = stanza["from"]
        mtype = stanza["type"]
        elements = encrypted_elements(stanza)
        self.log.info("RX message from=%s type=%s encrypted=%s", sender, mtype,
                      ",".join(omemo_peer.PROFILE[ns] for ns, _ in elements) or "-")
        if mtype == "groupchat":
            await self._on_groupchat(stanza, elements)
            return
        if mtype not in {"chat", "normal"}:
            self.log.info("  skip: type not in chat/normal")
            return

        invited = self._invite_room(stanza)
        if invited:
            self.log.info("  invited to %s", invited)
            # libtacky invites both ways at once (XEP-0045 mediated and
            # XEP-0249 direct). A second join of a room we are in is, to
            # MongooseIM, a presence update: no occupant list follows, and
            # slixmpp's join_muc has emptied the room's roster, so the
            # occupants' real JIDs were gone.
            if JID(invited).bare in self.rooms:
                self.log.info("  already in %s", invited)
                return
            self._join(invited, None, False)
            return

        if not elements:
            m = re.match(r"^\s*JOIN:(\S+)\s*$", stanza["body"] or "")
            if m:
                self._join(m.group(1), sender, False)
            return

        try:
            dec = await self.omemo.decrypt(stanza, sender.bare, self.boundjid.bare)
        except Exception:
            self.log.error("decrypt failed:\n%s", traceback.format_exc())
            return
        self.log.info("  decrypted rx=%s got=%s body=%r", dec.profile, ",".join(dec.got), dec.body)
        if dec.body is None:
            return  # an empty message: key transport, heartbeat
        text = dec.body
        inside = [t for t in dec.content if t != "body"]
        if inside and (text == "" or "attach-to" in inside):
            counts = Counter(inside)
            text = "CONTENT:" + ",".join(f"{t}={counts[t]}" for t in sorted(counts)) \
                + f" rx={dec.profile}"
            try:
                await self._reply(sender, mtype, text, True)
            except Exception:
                self.log.error("encrypted reply failed:\n%s", traceback.format_exc())
            return

        m = re.match(r"^\s*BURST:(\d+)\s*$", text)
        if m:
            count = int(m.group(1))
            self.log.info("BURST request: sending %d unprompted messages", count)
            for i in range(count):
                try:
                    await self._reply(sender, mtype, f"burst {i}", True)
                except Exception:
                    self.log.error("burst %d failed:\n%s", i, traceback.format_exc())
            return
        m = re.match(r"^\s*JOIN:(\S+)\s*$", text)
        if m:
            self._join(m.group(1), sender, True)
            return
        if text.startswith("INFO:"):
            text = f"{text} rx={dec.profile} got={','.join(dec.got)}"
        try:
            await self._reply(sender, mtype, text, True)
        except Exception:
            self.log.error("encrypted reply failed:\n%s", traceback.format_exc())

    async def _on_groupchat(self, stanza: Message, elements: List[Any]) -> None:
        room = stanza["from"].bare
        nick = stanza["from"].resource
        if room not in self.rooms or not nick:
            return
        if nick == self.rooms[room]:
            return  # our own, reflected
        if stanza.xml.find(f"{{{NS_DELAY}}}delay") is not None:
            return  # history or a replay, not a live message
        if not elements:
            return
        real = self["xep_0045"].get_jid_property(JID(room), nick, "jid")
        if not real:
            self.log.error("  %s/%s: the room does not say who it is", room, nick)
            return
        try:
            dec = await self.omemo.decrypt(stanza, JID(real).bare, room)
        except Exception:
            self.log.error("groupchat decrypt failed:\n%s", traceback.format_exc())
            return
        self.log.info("  decrypted rx=%s got=%s body=%r", dec.profile, ",".join(dec.got), dec.body)
        if dec.body is None or dec.body.startswith("["):
            return  # empty, or another bot's echo
        text = f"[{self.boundjid.user} rx={dec.profile} got={','.join(dec.got)}] {dec.body}"
        try:
            elements, dropped = await encrypt_to_reachable(
                self.omemo, text, self._occupant_jids(room), room)
            if dropped:
                self.log.info("  left out (no device in a version we speak): %s", sorted(dropped))
            msg = self.omemo.make_encrypted_message(JID(room), "groupchat", elements)
            self.log.info("echo to %s: %s", room, text)
            msg.send()
        except Exception:
            self.log.error("groupchat reply failed:\n%s", traceback.format_exc())

    async def _reply(self, to: JID, mtype: str, body: str, encrypted: bool) -> None:
        if not encrypted:
            self.make_message(mto=to, mtype=mtype, mbody=body).send()
            return
        self.log.info("echo: %s", body)
        elements, errors = await self.omemo.encrypt(body, [to.bare], to.bare)
        if errors:
            self.log.info("non-critical encryption errors: %s", errors)
        self.omemo.make_encrypted_message(to, mtype, elements).send()


def _required_env(name: str) -> str:
    value = os.environ.get(name)
    if not value:
        print(f"FATAL: env var {name} is required", file=sys.stderr)
        sys.exit(2)
    return value


def _bots(host: str) -> List[Tuple[str, str, str]]:
    """(jid, password, mode) for every bot the environment asks for."""
    spec = os.environ.get("OMEMO_BOTS", "").split()
    if not spec:
        return [(_required_env("BOT_JID"), _required_env("BOT_PASSWORD"),
                 os.environ.get("BOT_MODE", "legacy"))]
    domain = os.environ.get("BOT_DOMAIN", host)
    out = []
    for entry in spec:
        user, password, mode = entry.split(":", 2)
        out.append((f"{user}@{domain}", password, mode))
    return out


def main() -> None:
    logging.basicConfig(
        level=logging.INFO,
        handlers=[
            logging.StreamHandler(sys.stdout),
            logging.FileHandler(os.environ.get("BOT_LOG", "/tmp/omemo-bot.log")),
        ],
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    logging.getLogger("omemo_bot").info("starting")

    host = _required_env("XMPP_HOST")
    port = int(os.environ.get("XMPP_PORT", "5222"))
    ca_path = _required_env("CA_PATH")

    for jid, password, mode in _bots(host):
        xmpp = OmemoEchoBot(jid, password, mode, (host, port))
        xmpp.register_plugin("xep_0045")
        xmpp.register_plugin("xep_0380")
        xmpp.register_plugin("xep_0384")
        xmpp.ca_certs = ca_path
        # Resolve XMPP_HOST through getaddrinfo, so the container's /etc/hosts
        # entry (with_bot.sh's --add-host) is what answers. slixmpp's default
        # is aiodns, a pure DNS query that never reads /etc/hosts.
        xmpp.use_aiodns = False
        # slixmpp 1.8 dials its default_port whatever the address names (its
        # resolver keeps 5222), so a server on another port (XMPP_PORT) is
        # only reached with the default moved there too.
        xmpp.default_port = port
        xmpp.log.info("starting mode=%s", mode)
        xmpp.dial()
    asyncio.get_event_loop().run_forever()


if __name__ == "__main__":
    main()
