"""
Smoke test of the OMEMO bots, Python against Python: that each bot mode
works with itself and with each other mode before libtacky is put in front
of them.

Three clients, one per mode (smoke-legacy, smoke-v2, smoke-dual; the same
OmemoPlugin as the bots), each send "INFO:ping <client>-><bot>" to every bot
with_bot.sh started:

  - where the two share a version, the bot must answer
    "INFO:... rx=<p> got=<list>" with p the best version both speak (v2 over
    legacy), got the versions our stanza carried, and its answer must open
    on our side under that same version;
  - where they share none (legacy against v2), the send must be refused
    (python-omemo's NoEligibleDevices): nothing to encrypt to.

Then a room: smoke-dual creates a members-only, non-anonymous room, makes
the legacy bot and the v2 bot members, invites them, and sends one message,
which must carry both <encrypted/> elements (legacy, v2); each bot must
answer in the room ("[<bot> rx=<p> got=legacy,v2] ...", the legacy bot under
legacy and the v2 bot under v2) and both answers must open on our side.

Configuration (environment):

    SMOKE_CLIENTS            "user:password:mode ..." (default the three above,
                             password smokepass)
    OMEMO_BOTS               the bots, as with_bot.sh passes them
    BOT_DOMAIN / XMPP_HOST, XMPP_PORT, CA_PATH   as bot.py
    SMOKE_ROOM               0 skips the room case

Exits 0 when every case passes, 1 otherwise (each case has its own timeout).
"""

import asyncio
import logging
import os
import secrets
import sys
import traceback
from typing import Any, Dict, List, Optional, Tuple

from omemo.session_manager import NoEligibleDevices

from slixmpp.clientxmpp import ClientXMPP
from slixmpp.jid import JID
from slixmpp.stanza import Message
from slixmpp.xmlstream.handler import CoroutineCallback
from slixmpp.xmlstream.matcher import MatchXPath

import omemo_peer
from omemo_peer import MODES, NS_OLD, NS_TWO, PROFILE, OmemoPlugin, encrypt_to_reachable, encrypted_elements


CASE_TIMEOUT = 30.0
log = logging.getLogger("omemo_smoke")


def best_common(a: str, b: str) -> Optional[str]:
    common = set(MODES[a]) & set(MODES[b])
    if NS_TWO in common:
        return "v2"
    if NS_OLD in common:
        return "legacy"
    return None


class SmokeClient(ClientXMPP):
    def __init__(self, jid: str, password: str, mode: str) -> None:
        super().__init__(jid, password)
        self.omemo_mode = mode
        self.ready: "asyncio.Future[None]" = asyncio.get_event_loop().create_future()
        self.inbox: "asyncio.Queue[Tuple[str, omemo_peer.Decrypted]]" = asyncio.Queue()
        self.add_event_handler("session_start", self._on_session_start)
        self.register_handler(CoroutineCallback(
            "Messages", MatchXPath(f"{{{self.default_ns}}}message"), self._on_message))

    @property
    def omemo(self) -> OmemoPlugin:
        return self["xep_0384"]

    async def _on_session_start(self, _event: Any) -> None:
        self.send_presence()
        await self.get_roster()
        try:
            await self.omemo.own_device_id()
        except Exception as e:
            if not self.ready.done():
                self.ready.set_exception(e)
            return
        if not self.ready.done():
            self.ready.set_result(None)

    async def _on_message(self, stanza: Message) -> None:
        if not encrypted_elements(stanza):
            return
        mtype = stanza["type"]
        try:
            if mtype == "groupchat":
                room, nick = stanza["from"].bare, stanza["from"].resource
                if stanza.xml.find("{urn:xmpp:delay}delay") is not None:
                    return
                real = self["xep_0045"].get_jid_property(JID(room), nick, "jid")
                if not real or JID(real).bare == self.boundjid.bare:
                    return
                dec = await self.omemo.decrypt(stanza, JID(real).bare, room)
                sender = JID(real).bare
            else:
                dec = await self.omemo.decrypt(stanza, stanza["from"].bare, self.boundjid.bare)
                sender = stanza["from"].bare
        except Exception:
            log.error("%s: decrypt failed:\n%s", self.boundjid.bare, traceback.format_exc())
            return
        if dec.body is None:
            return  # empty: key transport, heartbeat
        await self.inbox.put((sender, dec))

    async def expect(self, sender: str, prefix: str) -> omemo_peer.Decrypted:
        return (await self.expect_all({sender: prefix}))[sender]

    async def expect_all(self, want: Dict[str, str]) -> Dict[str, omemo_peer.Decrypted]:
        """The first message from each sender of `want` whose body starts with its prefix, in any order."""
        got: Dict[str, omemo_peer.Decrypted] = {}
        while len(got) < len(want):
            frm, dec = await self.inbox.get()
            prefix = want.get(frm)
            if frm not in got and prefix is not None and dec.body is not None and dec.body.startswith(prefix):
                got[frm] = dec
            else:
                log.info("%s: ignoring %r from %s", self.boundjid.bare, dec.body, frm)
        return got


class Results:
    def __init__(self) -> None:
        self.failed = 0
        self.passed = 0

    def check(self, name: str, ok: bool, detail: str) -> None:
        if ok:
            self.passed += 1
            print(f"ok   {name}: {detail}")
        else:
            self.failed += 1
            print(f"FAIL {name}: {detail}")


def sce_cases(res: Results) -> None:
    """The XEP-0420 envelope the v2 peers write and the checks they read it with."""
    a, b, room = "a@example.local", "b@example.local", "r@conference.example.local"
    env = omemo_peer.sce_envelope("hi <&>", a, b)
    res.check("sce-roundtrip", omemo_peer.sce_open(env, a, b) == "hi <&>", env.decode()[:60] + "...")
    res.check("sce-content", omemo_peer.sce_content(env) == ("body",), repr(omemo_peer.sce_content(env)))

    def refused(name: str, data: bytes, sender: str, to: str, groupchat: bool = False) -> None:
        try:
            omemo_peer.sce_open(data, sender, to, groupchat)
        except omemo_peer.SCEError as e:
            res.check(name, True, f"refused: {e}")
            return
        res.check(name, False, "accepted")

    refused("sce-from-mismatch", env, "mallory@example.local", b)
    refused("sce-to-mismatch", env, a, "c@example.local")
    ns = f'xmlns="{omemo_peer.NS_SCE}"'
    body = '<content><body xmlns="jabber:client">x</body></content>'
    refused("sce-no-rpad", f'<envelope {ns}>{body}<from jid="{a}"/></envelope>'.encode(), a, b)
    refused("sce-no-from", f'<envelope {ns}>{body}<rpad>x</rpad></envelope>'.encode(), a, b)
    refused("sce-groupchat-no-to",
            f'<envelope {ns}>{body}<rpad>x</rpad><from jid="{a}"/></envelope>'.encode(), a, room, True)
    refused("sce-time-skew", f'<envelope {ns}>{body}<rpad>x</rpad><time stamp="2001-01-01T00:00:00Z"/>'
            f'<from jid="{a}"/></envelope>'.encode(), a, b)
    one_to_one = f'<envelope {ns}>{body}<rpad>x</rpad><from jid="{a}"/></envelope>'.encode()
    res.check("sce-1to1-without-to", omemo_peer.sce_open(one_to_one, a, b) == "x",
              "a 1:1 envelope may leave <to/> out (XEP-0384)")


async def pair_case(res: Results, client: SmokeClient, bot_jid: str, bot_mode: str) -> None:
    name = f"{client.omemo_mode}->{bot_mode}"
    want = best_common(client.omemo_mode, bot_mode)
    text = f"INFO:ping {client.boundjid.user}->{JID(bot_jid).user}"
    try:
        elements, _ = await client.omemo.encrypt(text, [bot_jid], bot_jid)
    except NoEligibleDevices:
        res.check(name, want is None, "refused: no device in a common version"
                  + ("" if want is None else f" (expected {want})"))
        return
    if want is None:
        res.check(name, False, "encrypted although the two share no version")
        return
    got = [PROFILE[e.tag[1:].split("}", 1)[0]] for e in elements]
    client.omemo.make_encrypted_message(JID(bot_jid), "chat", elements).send()
    try:
        dec = await asyncio.wait_for(client.expect(bot_jid, text), CASE_TIMEOUT)
    except asyncio.TimeoutError:
        res.check(name, False, f"no answer within {CASE_TIMEOUT:.0f}s (sent {','.join(got)})")
        return
    expected = f"{text} rx={want} got={','.join(got)}"
    res.check(name, dec.body == expected and dec.profile == want and got == [want],
              f"sent {','.join(got)}, bot answered {dec.body!r} under {dec.profile}")


async def room_case(res: Results, owner: SmokeClient, legacy_bot: str, v2_bot: str) -> None:
    muc = owner["xep_0045"]
    domain = owner.boundjid.domain
    room = JID(f"smoke-{secrets.token_hex(4)}@conference.{domain}")
    await muc.join_muc_wait(room, "smoke", maxstanzas=0, timeout=CASE_TIMEOUT)
    cfg = await muc.get_room_config(room)
    submit = owner["xep_0004"].make_form(ftype="submit")
    values = cfg.get_values()
    values["muc#roomconfig_membersonly"] = True
    values["muc#roomconfig_whois"] = "anyone"
    for var, field in cfg.get_fields().items():
        if not var or field["type"] == "fixed":
            continue
        submit.add_field(var=var, ftype=field["type"], value=values.get(var))
    await muc.set_room_config(room, submit)
    for bot in (legacy_bot, v2_bot):
        await muc.set_affiliation(room, "member", jid=JID(bot))
        muc.invite(room, JID(bot), reason="smoke")

    async def both_in() -> None:
        while True:
            present = set()
            for nick in muc.get_roster(room) or []:
                real = muc.get_jid_property(room, nick, "jid")
                if real:
                    present.add(JID(real).bare)
            if {legacy_bot, v2_bot} <= present:
                return
            await asyncio.sleep(0.2)

    try:
        await asyncio.wait_for(both_in(), CASE_TIMEOUT)
    except asyncio.TimeoutError:
        res.check("room-join", False, "the bots did not join on the invite")
        return
    res.check("room-join", True, f"{legacy_bot} and {v2_bot} in {room}")

    text = "ping room"
    elements, dropped = await encrypt_to_reachable(owner.omemo, text, [legacy_bot, v2_bot], room.bare)
    got = [PROFILE[e.tag[1:].split("}", 1)[0]] for e in elements]
    res.check("room-send-carries-both", got == ["legacy", "v2"] and not dropped,
              f"our stanza carries {','.join(got)}, left out {sorted(dropped) or 'none'}")
    owner.omemo.make_encrypted_message(room, "groupchat", elements).send()
    pairs = ((legacy_bot, "legacy"), (v2_bot, "v2"))
    answers: Dict[str, omemo_peer.Decrypted] = {}
    try:
        answers = await asyncio.wait_for(
            owner.expect_all({bot: f"[{JID(bot).user} " for bot, _ in pairs}), CASE_TIMEOUT)
    except asyncio.TimeoutError:
        pass
    for bot, want in pairs:
        dec = answers.get(bot)
        if dec is None:
            res.check(f"room-{want}-bot", False, f"no answer from {bot} within {CASE_TIMEOUT:.0f}s")
            continue
        expected = f"[{JID(bot).user} rx={want} got=legacy,v2] {text}"
        res.check(f"room-{want}-bot", dec.body == expected and dec.profile == want,
                  f"{bot} answered {dec.body!r} under {dec.profile}")


def _required_env(name: str) -> str:
    value = os.environ.get(name)
    if not value:
        print(f"FATAL: env var {name} is required", file=sys.stderr)
        sys.exit(2)
    return value


def _accounts(var: str, default: str, domain: str) -> List[Tuple[str, str, str]]:
    out = []
    for entry in os.environ.get(var, default).split():
        user, password, mode = entry.split(":", 2)
        out.append((f"{user}@{domain}", password, mode))
    return out


async def run() -> int:
    host = _required_env("XMPP_HOST")
    port = int(os.environ.get("XMPP_PORT", "5222"))
    ca_path = _required_env("CA_PATH")
    domain = os.environ.get("BOT_DOMAIN", host)
    clients_spec = _accounts(
        "SMOKE_CLIENTS",
        "smoke-legacy:smokepass:legacy smoke-v2:smokepass:v2 smoke-dual:smokepass:dual",
        domain)
    bots = [(jid, mode) for jid, _, mode in _accounts("OMEMO_BOTS", "bot:botpass:legacy", domain)]

    clients: List[SmokeClient] = []
    for jid, password, mode in clients_spec:
        c = SmokeClient(jid, password, mode)
        c.register_plugin("xep_0045")
        c.register_plugin("xep_0380")
        c.register_plugin("xep_0384")
        c.ca_certs = ca_path
        c.use_aiodns = False
        # slixmpp 1.8 dials its default_port whatever the address names.
        c.default_port = port
        c.connect((host, port), force_starttls=True)
        clients.append(c)

    res = Results()
    try:
        sce_cases(res)
        await asyncio.wait_for(asyncio.gather(*(c.ready for c in clients)), CASE_TIMEOUT)
        for c in clients:
            for bot_jid, bot_mode in bots:
                await pair_case(res, c, bot_jid, bot_mode)
        modes = {mode: jid for jid, mode in bots}
        dual = next((c for c in clients if c.omemo_mode == "dual"), None)
        if os.environ.get("SMOKE_ROOM", "1") != "0" and dual and "legacy" in modes and "v2" in modes:
            await room_case(res, dual, modes["legacy"], modes["v2"])
    except Exception:
        res.check("smoke", False, traceback.format_exc())
    finally:
        for c in clients:
            c.disconnect()

    print(f"{res.passed} passed, {res.failed} failed")
    return 0 if res.failed == 0 and res.passed > 0 else 1


def main() -> None:
    logging.basicConfig(
        level=logging.INFO,
        stream=sys.stderr,
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    sys.exit(asyncio.get_event_loop().run_until_complete(run()))


if __name__ == "__main__":
    main()
