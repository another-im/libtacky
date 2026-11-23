"""
OMEMO for the test peers (bot.py, smoke.py): slixmpp-omemo's plugin over
python-omemo, restricted to the OMEMO versions one peer speaks, with the
XEP-0420 envelope OMEMO 2 needs.

slixmpp-omemo 2.2.0 loads both backends (oldmemo, twomemo) into one
SessionManager, publishes both, and decrypts both; but it never encrypts
under urn:xmpp:omemo:2 (its encrypt_message has no SCE: "IF I HAD ONE") and
its decrypt_message raises NotImplementedError on a :2 payload. So the
peers here keep its plugin for the PEP side (device lists, bundles, the
session manager's pubsub glue) and do the rest themselves:

  - the backends a peer loads are its mode's (MODES): `legacy` is oldmemo
    alone, as Gajim; `v2` twomemo alone, as Kaidan; `dual` both, as
    Conversations with OMEMO 2 or python-omemo itself. A peer also stops
    asking for the +notify of a version it does not speak, so a legacy peer
    looks like one to the server and to us.
  - encrypt() builds each loaded version's plaintext (the body for oldmemo,
    a XEP-0420 <envelope/> for twomemo) and lets python-omemo pick a
    version per recipient device, best first (twomemo, then oldmemo); one
    stanza then carries one <encrypted/> per version used, legacy first.
  - decrypt() reads the <encrypted/> elements a stanza carries, tries
    twomemo first and oldmemo next (when loaded), and checks a :2
    envelope's affixes: `from` must be the sender's bare JID (the real JID
    in a room), `to` our bare JID or the room's.

Every result names the version as the profile strings libtacky uses:
`legacy` (eu.siacs.conversations.axolotl) and `v2` (urn:xmpp:omemo:2).
"""

import asyncio
import datetime
import logging
import secrets
import string
from typing import Any, Dict, FrozenSet, Iterable, List, NamedTuple, Optional, Set, Tuple
from xml.etree import ElementTree as ET
from xml.sax.saxutils import escape, quoteattr

import omemo
import oldmemo
import oldmemo.etree
import twomemo
import twomemo.etree
from omemo.session_manager import MessageNotForUs, NoEligibleDevices, SessionManager, UnknownNamespace
from omemo.storage import Just, Maybe, Nothing, Storage
from omemo.types import DeviceInformation, JSONType

from slixmpp.jid import JID
from slixmpp.stanza import Message

import slixmpp_omemo.xep_0384 as _sxo
from slixmpp_omemo import TrustLevel, XEP_0384


NS_OLD = oldmemo.oldmemo.NAMESPACE   # eu.siacs.conversations.axolotl
NS_TWO = twomemo.twomemo.NAMESPACE   # urn:xmpp:omemo:2
NS_SCE = "urn:xmpp:sce:1"
NS_EME = "urn:xmpp:eme:0"
NS_CLIENT = "jabber:client"

PROFILE = {NS_OLD: "legacy", NS_TWO: "v2"}
EME_NAME = {NS_OLD: "OMEMO", NS_TWO: "OMEMO 2"}
DEVICE_LIST_NODE = {NS_TWO: _sxo.TWOMEMO_DEVICE_LIST_NODE, NS_OLD: _sxo.OLDMEMO_DEVICE_LIST_NODE}

# The versions each mode speaks, best first.
MODES: Dict[str, Tuple[str, ...]] = {
    "legacy": (NS_OLD,),
    "v2": (NS_TWO,),
    "dual": (NS_TWO, NS_OLD),
}

log = logging.getLogger("omemo_peer")


class SCEError(Exception):
    """A :2 payload whose XEP-0420 envelope is malformed or names the wrong parties."""


class Decrypted(NamedTuple):
    body: Optional[str]          # None for an empty (key transport / heartbeat) message
    profile: str                 # the version that opened it: legacy or v2
    got: List[str]               # the versions of every <encrypted/> in the stanza, in order
    device: DeviceInformation
    content: Tuple[str, ...] = ()  # a :2 envelope's <content/> children, by local name, in order


class StorageImpl(Storage):
    def __init__(self) -> None:
        super().__init__()
        self.__data: Dict[str, JSONType] = {}

    async def _load(self, key: str) -> Maybe[JSONType]:
        if key in self.__data:
            return Just(self.__data[key])
        return Nothing()

    async def _store(self, key: str, value: JSONType) -> None:
        self.__data[key] = value

    async def _delete(self, key: str) -> None:
        self.__data.pop(key, None)


def sce_envelope(body: str, sender: str, recipient: str) -> bytes:
    """The XEP-0420 envelope OMEMO 2 encrypts: the body as content, rpad, time, to and from."""
    rpad = "".join(secrets.choice(string.ascii_letters + string.digits)
                   for _ in range(1 + secrets.randbelow(200)))
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    return (
        f'<envelope xmlns="{NS_SCE}">'
        f'<content><body xmlns="{NS_CLIENT}">{escape(body)}</body></content>'
        f'<rpad>{rpad}</rpad>'
        f'<time stamp="{stamp}"/>'
        f'<to jid={quoteattr(recipient)}/>'
        f'<from jid={quoteattr(sender)}/>'
        f'</envelope>'
    ).encode("utf-8")


def sce_open(plaintext: bytes, sender: str, recipient: str, groupchat: bool = False,
             skew: int = 3600) -> Optional[str]:
    """
    The body of a :2 envelope, checked as libtacky checks one (XEP-0420 with
    XEP-0384's affixes): <rpad/> and <from/> required, `from` the sender's
    bare JID; <to/> required in a groupchat (the room) and, when present,
    always our bare JID or the room's; <time/>, when present, within `skew`
    seconds of now. SCEError otherwise.
    """
    try:
        env = ET.fromstring(plaintext)
    except ET.ParseError as e:
        raise SCEError(f"envelope does not parse: {e}") from e
    if env.tag != f"{{{NS_SCE}}}envelope":
        raise SCEError(f"not an SCE envelope: {env.tag}")
    content = env.find(f"{{{NS_SCE}}}content")
    if content is None:
        raise SCEError("envelope without <content/>")
    if env.find(f"{{{NS_SCE}}}rpad") is None:
        raise SCEError("envelope without <rpad/>")
    frm = env.find(f"{{{NS_SCE}}}from")
    if frm is None or JID(frm.get("jid", "")).bare != JID(sender).bare:
        raise SCEError(f"from affix {None if frm is None else frm.get('jid')!r} is not {sender!r}")
    to = env.find(f"{{{NS_SCE}}}to")
    if to is None and groupchat:
        raise SCEError("groupchat envelope without <to/>")
    if to is not None and JID(to.get("jid", "")).bare != JID(recipient).bare:
        raise SCEError(f"to affix {to.get('jid')!r} is not {recipient!r}")
    tm = env.find(f"{{{NS_SCE}}}time")
    if tm is not None:
        try:
            stamp = datetime.datetime.fromisoformat(tm.get("stamp", "").replace("Z", "+00:00"))
        except ValueError as e:
            raise SCEError(f"time affix {tm.get('stamp')!r} does not parse") from e
        if stamp.tzinfo is None:
            raise SCEError(f"time affix {tm.get('stamp')!r} has no zone")
        off = abs((datetime.datetime.now(datetime.timezone.utc) - stamp).total_seconds())
        if off > skew:
            raise SCEError(f"time affix {tm.get('stamp')!r} is {off:.0f} s off")
    for child in content:
        if child.tag.rsplit("}", 1)[-1] == "body":
            return child.text or ""
    return None


def sce_content(plaintext: bytes) -> Tuple[str, ...]:
    """The local names of a :2 envelope's <content/> children, in order (sce_open checked it)."""
    content = ET.fromstring(plaintext).find(f"{{{NS_SCE}}}content")
    return tuple(child.tag.rsplit("}", 1)[-1] for child in content)


def encrypted_elements(stanza: Message) -> List[Tuple[str, ET.Element]]:
    """Every OMEMO <encrypted/> of a stanza, as (namespace, element), in document order."""
    out = []
    for child in stanza.xml:
        for ns in (NS_OLD, NS_TWO):
            if child.tag == f"{{{ns}}}encrypted":
                out.append((ns, child))
    return out


class OmemoPlugin(XEP_0384):
    """slixmpp-omemo's plugin, speaking the versions of `xmpp.omemo_mode` only."""

    def __init__(self, *args: Any, **kwargs: Any) -> None:
        super().__init__(*args, **kwargs)
        self._storage: Storage = StorageImpl()
        self._sm: Optional[SessionManager] = None
        self._sm_task: Optional["asyncio.Future[SessionManager]"] = None

    @property
    def mode(self) -> str:
        return getattr(self.xmpp, "omemo_mode", "legacy")

    @property
    def namespaces(self) -> Tuple[str, ...]:
        return MODES[self.mode]

    def plugin_init(self) -> None:
        super().plugin_init()
        for ns, node in DEVICE_LIST_NODE.items():
            if ns not in self.namespaces:
                self.xmpp["xep_0163"].remove_interest(node)

    @property
    def storage(self) -> Storage:
        return self._storage

    @property
    def _btbv_enabled(self) -> bool:
        return True

    async def _devices_blindly_trusted(
        self, blindly_trusted: FrozenSet[DeviceInformation], identifier: Optional[str]
    ) -> None:
        log.info("[%s] devices blindly trusted: %s", identifier, blindly_trusted)

    async def _prompt_manual_trust(
        self, manually_trusted: FrozenSet[DeviceInformation], identifier: Optional[str]
    ) -> None:
        sm = await self.get_session_manager()
        for device in manually_trusted:
            await sm.set_trust(device.bare_jid, device.identity_key, TrustLevel.TRUSTED.value)

    # -- the session manager, over this mode's backends -------------------

    async def _build(self) -> SessionManager:
        backends: List[omemo.Backend] = []
        for ns in self.namespaces:
            cls = twomemo.Twomemo if ns == NS_TWO else oldmemo.Oldmemo
            backends.append(cls(self._storage, 1000, None))
        sm = await _sxo._make_session_manager(self.xmpp, self).create(
            backends,
            self._storage,
            self.xmpp.boundjid.bare,
            initial_own_label=None,
            undecided_trust_level_name=TrustLevel.UNDECIDED.value,
            signed_pre_key_rotation_period=7 * 24 * 60 * 60,
            pre_key_refill_threshold=99,
        )
        await sm.ensure_data_consistency()
        await sm.after_history_sync()
        return sm

    async def get_session_manager(self) -> SessionManager:
        if self._sm is not None:
            return self._sm
        first = self._sm_task is None
        if first:
            self._sm_task = asyncio.ensure_future(self._build())
        assert self._sm_task is not None
        try:
            sm = await self._sm_task
        except Exception:
            self._sm_task = None
            raise
        if self._sm is None:
            self._sm = sm
            self.xmpp.event("omemo_initialized")
        return sm

    async def own_device_id(self) -> int:
        sm = await self.get_session_manager()
        own, _ = await sm.get_own_device_information()
        return own.device_id

    # -- device lists: only the loaded versions' --------------------------

    async def _on_device_list_update(self, msg: Message) -> None:
        try:
            await super()._on_device_list_update(msg)
        except UnknownNamespace:
            pass  # a version this peer does not speak

    async def refresh_device_lists(self, jids: Set[JID], force_download: bool = False) -> None:
        sm = await self.get_session_manager()
        roster = self.xmpp.client_roster
        for jid in jids:
            jid = JID(JID(jid).bare)
            if jid.bare == self.xmpp.boundjid.bare:
                continue
            refresh: Set[str] = set(self.namespaces) if force_download else set()
            pep_enabled = roster.has_jid(jid) and roster[jid]["subscription"] == "both"
            if not pep_enabled:
                for ns in self.namespaces:
                    subscribed = (await self._storage.load_primitive(
                        f"/slixmpp/subscribed/{jid.bare}/{ns}", bool)).maybe(None)
                    if not subscribed:
                        await self._subscribe(ns, jid)
                        refresh.add(ns)
            for ns in refresh:
                try:
                    await sm.refresh_device_list(ns, jid.bare)
                except omemo.DeviceListDownloadFailed as e:
                    log.debug("no %s device list for %s: %s", ns, jid.bare, e)

    # -- encrypt / decrypt -------------------------------------------------

    async def encrypt(
        self, body: str, recipients: Iterable[str], sce_to: str
    ) -> Tuple[List[ET.Element], FrozenSet[Any]]:
        """
        The <encrypted/> elements (legacy first) for `body` to every device
        of `recipients` (bare JIDs) and of our own account, each device under
        the best version both sides speak. `sce_to` is the envelope's `to`:
        the peer's bare JID, or the room's for a groupchat. Raises
        NoEligibleDevices when a recipient has no device we can reach.
        """
        bare = frozenset(JID(r).bare for r in recipients)
        await self.refresh_device_lists({JID(r) for r in bare})
        plaintexts: Dict[str, bytes] = {}
        if NS_TWO in self.namespaces:
            plaintexts[NS_TWO] = sce_envelope(body, self.xmpp.boundjid.bare, JID(sce_to).bare)
        if NS_OLD in self.namespaces:
            plaintexts[NS_OLD] = body.encode("utf-8")
        sm = await self.get_session_manager()
        messages, errors = await sm.encrypt(bare, plaintexts, backend_priority_order=list(self.namespaces))
        by_ns = {}
        for message in messages:
            if message.namespace == NS_TWO:
                by_ns[NS_TWO] = twomemo.etree.serialize_message(message)
            elif message.namespace == NS_OLD:
                by_ns[NS_OLD] = oldmemo.etree.serialize_message(message)
        return [by_ns[ns] for ns in (NS_OLD, NS_TWO) if ns in by_ns], errors

    def make_encrypted_message(self, mto: JID, mtype: str, elements: List[ET.Element]) -> Message:
        msg = self.xmpp.make_message(mto=mto, mtype=mtype)
        msg["body"] = self.fallback_message
        msg.enable("store")
        best = None
        for elt in elements:
            msg.append(elt)
            best = elt.tag[1:].split("}", 1)[0]
        if best is not None:
            eme = ET.Element(f"{{{NS_EME}}}encryption", namespace=best, name=EME_NAME[best])
            msg.append(eme)
        return msg

    async def decrypt(self, stanza: Message, sender_bare: str, expect_to: str) -> Decrypted:
        """
        Open a stanza's OMEMO: twomemo first, oldmemo next, each only when
        loaded and present. MessageNotForUs when no element has our key,
        SCEError when a :2 envelope does not check.
        """
        elements = encrypted_elements(stanza)
        got = [PROFILE[ns] for ns, _ in elements]
        sm = await self.get_session_manager()
        last: Optional[Exception] = None
        for ns in (NS_TWO, NS_OLD):
            if ns not in self.namespaces:
                continue
            elt = next((e for n, e in elements if n == ns), None)
            if elt is None:
                continue
            if ns == NS_TWO:
                message = twomemo.etree.parse_message(elt, sender_bare)
            else:
                message = await oldmemo.etree.parse_message(elt, sender_bare, self.xmpp.boundjid.bare, sm)
            try:
                plaintext, device, _ = await sm.decrypt(message)
            except MessageNotForUs as e:
                last = e
                continue
            content: Tuple[str, ...] = ()
            if plaintext is None:
                body = None
            elif ns == NS_TWO:
                body = sce_open(plaintext, sender_bare, expect_to, stanza["type"] == "groupchat")
                content = sce_content(plaintext)
            else:
                body = plaintext.decode("utf-8")
            return Decrypted(body, PROFILE[ns], got, device, content)
        if last is not None:
            raise last
        raise ValueError(f"no <encrypted/> this peer reads (mode {self.mode}, stanza carries {got})")


async def encrypt_to_reachable(
    plugin: OmemoPlugin, body: str, recipients: Iterable[str], sce_to: str
) -> Tuple[List[ET.Element], Set[str]]:
    """encrypt(), leaving out the recipients we cannot reach (a room's member who speaks another version)."""
    left = {JID(r).bare for r in recipients}
    dropped: Set[str] = set()
    while True:
        try:
            elements, _ = await plugin.encrypt(body, left, sce_to)
            return elements, dropped
        except NoEligibleDevices as e:
            unreachable = set(e.bare_jids) & left
            if not unreachable:
                raise
            dropped |= unreachable
            left -= unreachable



# Every ClientXMPP of the process that loads `xep_0384` gets this plugin.
from slixmpp.plugins import register_plugin  # type: ignore[attr-defined]  # noqa: E402
register_plugin(OmemoPlugin)
