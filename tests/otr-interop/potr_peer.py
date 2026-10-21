#!/usr/bin/env python3
"""python-potr 1.0.2 (pure Python, Debian's python3-potr) as one side of
tests/otr-interop/interop.py. It speaks OTR version 2 only, and our engine
version 3 only: the driver checks that neither starts a session with the
other and that nothing either sends is shown as a message. Same line
protocol as libotr_peer.c."""
import sys

import potr
from potr.compatcrypto import DSAKey


def say(*words):
    sys.stdout.write(' '.join(words) + '\n')
    sys.stdout.flush()


def hexs(b):
    return b.hex() if b else '-'


def unhex(h):
    return b'' if h == '-' else bytes.fromhex(h)


POLICY = {'ALLOW_V1': False, 'ALLOW_V2': True, 'REQUIRE_ENCRYPTION': False,
          'SEND_TAG': False, 'WHITESPACE_START_AKE': True, 'ERROR_START_AKE': False}


class Ctx(potr.context.Context):
    def getPolicy(self, key):
        return POLICY.get(key, False)

    def inject(self, msg, appdata=None):
        say('out', hexs(msg if isinstance(msg, bytes) else msg.encode()))


class Acct(potr.context.Account):
    contextclass = Ctx

    def __init__(self):
        super().__init__('potr@example.org', 'xmpp', 0)
        # potr's own DSAKey.generate reaches into an attribute pycryptodome
        # no longer has; the key is made by pycryptodome and handed in.
        from Cryptodome.PublicKey import DSA
        k = DSA.generate(1024)
        self.key = DSAKey((k.y, k.g, k.p, k.q, k.x), private=True)

    def loadPrivkey(self):
        return self.key

    def savePrivkey(self):
        pass


def main():
    acct = Acct()
    ctx = acct.getContext('tacky@example.org')
    say('fp', acct.getPrivkey().cfingerprint().upper())
    say('ok')
    for line in sys.stdin:
        w = line.split()
        if not w:
            continue
        cmd = w[0]
        try:
            if cmd == 'query':
                say('out', hexs(acct.getDefaultQueryMessage(ctx.getPolicy).encode()
                                if isinstance(acct.getDefaultQueryMessage(ctx.getPolicy), str)
                                else acct.getDefaultQueryMessage(ctx.getPolicy)))
            elif cmd == 'recv':
                try:
                    msg, tlvs = ctx.receiveMessage(unhex(w[1]))
                    if msg:
                        say('plain', hexs(msg))
                except potr.context.UnencryptedMessage:
                    pass
                except potr.context.ErrorReceived as e:
                    say('error', hexs(str(e).encode()))
                except potr.context.NotOTRMessage:
                    pass
            elif cmd == 'info':
                st = {potr.context.STATE_PLAINTEXT: 'plaintext', potr.context.STATE_ENCRYPTED: 'encrypted',
                      potr.context.STATE_FINISHED: 'finished'}[ctx.state]
                say('info', st, '-', '-', '-')
            elif cmd == 'quit':
                say('ok')
                return
            elif cmd in ('max', 'send', 'smp', 'smpr', 'smpabort', 'end'):
                pass
            else:
                say('fail', hexs(b'unknown'))
        except Exception as e:  # noqa: BLE001
            say('fail', hexs(repr(e).encode()))
        say('ok')


main()
