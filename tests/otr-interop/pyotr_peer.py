#!/usr/bin/env python3
"""AG Projects' python3-otr 2.1 (pure Python, OTR v2 and v3 with SMP) as one
side of tests/otr-interop/interop.py, over the driver's line protocol (see
libotr_peer.c's header). It speaks version 3 to a v3 peer and has no
outgoing fragmentation (it reassembles what comes in), so `max` is a no-op
the driver knows about."""
import sys

from application.notification import IObserver, NotificationCenter
from zope.interface import implementer

from otr import OTRSession, OTRTransport, OTRState, SMPStatus
from otr.cryptography import DSAPrivateKey
from otr.exceptions import IgnoreMessage, OTRError, UnencryptedMessage
from otr.protocol import MessageFragmentHandler

# python3-otr 2.1.0 matches its fragment pattern, a str, against the bytes
# handle_input passes (a TypeError under Python 3, so it reassembles nothing):
# the seam converts both ways, leaving its reassembly logic as it is.
_process = MessageFragmentHandler.process


def _process_bytes(self, data, protocol=None):
    out = _process(self, data.decode('ascii', 'replace') if isinstance(data, bytes) else data, protocol)
    return out.encode('ascii') if isinstance(out, str) else out


MessageFragmentHandler.process = _process_bytes


def say(*words):
    sys.stdout.write(' '.join(words) + '\n')
    sys.stdout.flush()


def hexs(b):
    return b.hex() if b else '-'


def unhex(h):
    return b'' if h == '-' else bytes.fromhex(h)


@implementer(IObserver)
class Peer(OTRTransport):
    def __init__(self):
        self.key = DSAPrivateKey.generate()
        self.session = OTRSession(self.key, transport=self, supported_versions={3})
        NotificationCenter().add_observer(self, sender=self.session)

    def inject_otr_message(self, message):
        say('out', hexs(message))

    def handle_notification(self, n):
        if n.name == 'OTRSessionStateChanged':
            if n.data.new_state is OTRState.Finished:
                say('ended')
        elif n.name == 'OTRSessionSMPVerificationDidStart':
            if n.data.originator == 'remote':
                q = n.data.question or b''
                if isinstance(q, str):
                    q = q.encode()
                say('smp', 'asked', hexs(q))
        elif n.name == 'OTRSessionSMPVerificationDidEnd':
            if n.data.status is SMPStatus.Success:
                say('smp', 'succeeded' if n.data.same_secrets else 'failed', '-')
            else:
                say('smp', 'aborted', '-')


def main():
    peer = Peer()
    s = peer.session
    say('fp', peer.key.public_key.fingerprint.hex().upper())
    say('ok')
    for line in sys.stdin:
        w = line.split()
        if not w:
            continue
        cmd = w[0]
        try:
            if cmd == 'query':
                s.start()
            elif cmd == 'max':
                pass
            elif cmd == 'recv':
                body = unhex(w[1])
                try:
                    out = s.handle_input(body, 'text/plain')
                except IgnoreMessage:
                    out = None
                except UnencryptedMessage:
                    say('plain', hexs(body))
                    out = None
                except OTRError as e:
                    say('error', hexs(str(e).encode()))
                    out = None
                if out is not None:
                    say('msg' if body.startswith(b'?OTR') and s.state is not OTRState.Plaintext else 'plain', hexs(out))
            elif cmd == 'send':
                say('out', hexs(s.handle_output(unhex(w[1]), 'text/plain')))
            elif cmd == 'smp':
                q = unhex(w[2]) or None
                s.smp_verify(unhex(w[1]), q)
            elif cmd == 'smpr':
                s.smp_answer(unhex(w[1]))
            elif cmd == 'smpabort':
                s.smp_abort()
            elif cmd == 'end':
                s.stop()
            elif cmd == 'info':
                st = {OTRState.Plaintext: 'plaintext', OTRState.Encrypted: 'encrypted', OTRState.Finished: 'finished'}[s.state]
                fp = s.remote_public_key.fingerprint.hex().upper() if s.encrypted and s.remote_public_key else '-'
                ssid = s.id.hex() if s.encrypted and s.id else '-'
                say('info', st, fp, ssid, '-')
            elif cmd == 'quit':
                say('ok')
                return
            else:
                say('fail', hexs(b'unknown'))
        except Exception as e:  # noqa: BLE001 - every failure is the driver's to see
            say('fail', hexs(repr(e).encode()))
        say('ok')


main()
