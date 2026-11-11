#!/usr/bin/env python3
"""OTR v3 interop: our engine (tacky::xmpp::otr over tacky::otr and tacky-otr, run by
tacky_peer.tcl) against independent implementations, each a process
speaking one line protocol on stdin and stdout (libotr_peer.c's header):

    libotr   libotr 4.1.1, C, the reference (libotr_peer.c)
    pyotr    AG Projects' python3-otr 2.1, pure Python (pyotr_peer.py)
    potr     python-potr 1.0.2, pure Python, OTR v2 only (potr_peer.py):
             the check that a v2-only peer and our v3-only engine refuse
             each other, not an interop partner

    python3 interop.py --root TACKY_ROOT --peer libotr|pyotr|potr --cmd 'PEER COMMAND'

The driver relays every body one side emits to the other until both are
quiet, as a server would, and runs the gates (the user's, 2026-10-21): the
AKE started from either side, fingerprints and the session id agreed, data
both ways, a re-key across many messages, fragments both ways (libotr; our
fragments into python3-otr, which sends none), SMP succeeding from either
side, with a question, and failing on a wrong secret, an SMP abort, and the
session ended from either side. Prints `ok`/`FAIL` per check and a count;
exits non-zero on any failure.
"""
import argparse
import subprocess
import sys


class Peer:
    def __init__(self, name, argv):
        self.name = name
        self.proc = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     text=True, bufsize=1)
        self.fp = None
        for ev in self._read():
            if ev[0] == 'fp':
                self.fp = ev[1]

    def _read(self):
        events = []
        while True:
            line = self.proc.stdout.readline()
            if not line:
                raise RuntimeError(f'{self.name} exited')
            w = line.split()
            if w == ['ok']:
                return events
            events.append(w)

    def cmd(self, line):
        self.proc.stdin.write(line + '\n')
        self.proc.stdin.flush()
        return self._read()

    def close(self):
        try:
            self.cmd('quit')
        except Exception:  # noqa: BLE001
            pass
        self.proc.wait(timeout=10)


def hx(s):
    if isinstance(s, str):
        s = s.encode()
    return s.hex() if s else '-'


def text(h):
    return '' if h == '-' else bytes.fromhex(h).decode('utf-8', 'replace')


class World:
    def __init__(self, ours, theirs):
        self.side = {'ours': ours, 'theirs': theirs}

    def act(self, who, line):
        """Run `line` on one side, then relay every body until quiet. ->
        {'ours': [events], 'theirs': [events]}"""
        log = {'ours': [], 'theirs': []}
        queue = [(who, line)]
        steps = 0
        while queue:
            steps += 1
            if steps > 5000:
                raise RuntimeError('relay did not settle')
            side, ln = queue.pop(0)
            events = self.side[side].cmd(ln)
            other = 'theirs' if side == 'ours' else 'ours'
            for ev in events:
                log[side].append(ev)
                if ev[0] == 'out':
                    queue.append((other, 'recv ' + ev[1]))
        return log

    def info(self, who):
        ev = [e for e in self.side[who].cmd('info') if e[0] == 'info'][0]
        return {'state': ev[1], 'fp': ev[2], 'ssid': ev[3], 'bold': ev[4]}


def msgs(events):
    return [text(e[1]) for e in events if e[0] == 'msg']


def smps(events):
    return [e[1] for e in events if e[0] == 'smp']


class Run:
    def __init__(self):
        self.checks = 0
        self.failures = 0

    def check(self, cond, name, detail=''):
        self.checks += 1
        print(('ok   ' if cond else 'FAIL ') + name + ('' if cond or not detail else f'  ({detail})'))
        if not cond:
            self.failures += 1


def start_world(args, peer):
    ours = Peer('tacky', ['tclsh9.0', f'{args.root}/tests/otr-interop/tacky_peer.tcl', args.root])
    theirs = Peer(peer, args.cmd.split())
    return World(ours, theirs)


def direction(run, args, peer, starter):
    w = start_world(args, peer)
    other = 'theirs' if starter == 'ours' else 'ours'
    tag = f'{peer}, {"we start" if starter == "ours" else peer + " starts"}'
    w.act(starter, 'query')
    io, it = w.info('ours'), w.info('theirs')
    run.check(io['state'] == 'encrypted' and it['state'] == 'encrypted', f'{tag}: the AKE completes, both encrypted',
              f'{io["state"]}/{it["state"]}')
    run.check(io['fp'] == w.side['theirs'].fp, f'{tag}: our view of their fingerprint is theirs', f'{io["fp"]} vs {w.side["theirs"].fp}')
    run.check(it['fp'] == w.side['ours'].fp, f'{tag}: their view of our fingerprint is ours', f'{it["fp"]} vs {w.side["ours"].fp}')
    run.check(io['ssid'] != '-' and io['ssid'] == it['ssid'], f'{tag}: one secure session id', f'{io["ssid"]} vs {it["ssid"]}')
    if it['bold'] != '-':
        run.check({io['bold'], it['bold']} == {'first', 'second'}, f'{tag}: the bold halves are opposite',
                  f'{io["bold"]}/{it["bold"]}')

    # Ten each way, with UTF-8.
    got_t, got_o, sent_t, sent_o = [], [], [], []
    for i in range(10):
        m = f'from us #{i} ✓ héllo'
        sent_t.append(m)
        got_t += msgs(w.act('ours', 'send ' + hx(m))['theirs'])
        m = f'from {peer} #{i} ✓ ok'
        sent_o.append(m)
        got_o += msgs(w.act('theirs', 'send ' + hx(m))['ours'])
    run.check(got_t == sent_t, f'{tag}: ten messages from us arrive', f'{len(got_t)}')
    run.check(got_o == sent_o, f'{tag}: ten messages from {peer} arrive', f'{len(got_o)}')

    # Re-key: runs from either side move both key ids on many times.
    ok = True
    n = 0
    for who, count in (('ours', 7), ('theirs', 1), ('ours', 1), ('theirs', 9), ('ours', 4), ('theirs', 4),
                       ('ours', 12), ('theirs', 2), ('ours', 1), ('theirs', 11), ('ours', 3), ('theirs', 5)):
        dst = 'theirs' if who == 'ours' else 'ours'
        for i in range(count):
            m = f'rekey {who} {n}'
            n += 1
            if msgs(w.act(who, 'send ' + hx(m))[dst]) != [m]:
                ok = False
    run.check(ok, f'{tag}: {n} messages across many key rotations all arrive')

    # Fragments.
    long = ''.join(chr(ord('A') + i % 26) for i in range(1500))
    if peer == 'libotr':
        w.side['theirs'].cmd('max 300')
        log = w.act('theirs', 'send ' + hx(long))
        outs = [e for e in log['theirs'] if e[0] == 'out']
        run.check(len(outs) >= 5 and msgs(log['ours']) == [long], f'{tag}: {peer} fragments, we reassemble',
                  f'{len(outs)} pieces')
        w.side['theirs'].cmd('max 0')
    w.side['ours'].cmd('max 250')
    log = w.act('ours', 'send ' + hx(long))
    outs = [e for e in log['ours'] if e[0] == 'out']
    run.check(len(outs) >= 5 and msgs(log['theirs']) == [long], f'{tag}: we fragment, {peer} reassembles',
              f'{len(outs)} pieces')
    w.side['ours'].cmd('max 0')

    # SMP: we start, same secret.
    log = w.act('ours', 'smp ' + hx('the secret handshake') + ' -')
    run.check('asked' in smps(log['theirs']), f'{tag}: our SMP reaches {peer}')
    log = w.act('theirs', 'smpr ' + hx('the secret handshake'))
    run.check('succeeded' in smps(log['ours']) and 'succeeded' in smps(log['theirs']),
              f'{tag}: SMP we start with one secret succeeds on both', f'{smps(log["ours"])} / {smps(log["theirs"])}')

    # SMP: they start, with a question.
    q = 'Where did we meet? Ґ'
    log = w.act('theirs', 'smp ' + hx('Kyiv, 2019') + ' ' + hx(q))
    asked = [e for e in log['ours'] if e[0] == 'smp' and e[1] == 'asked']
    run.check(bool(asked) and text(asked[0][2]) == q, f'{tag}: {peer} asks us with its question',
              f'{[text(a[2]) for a in asked]}')
    log = w.act('ours', 'smpr ' + hx('Kyiv, 2019'))
    run.check('succeeded' in smps(log['ours']) and 'succeeded' in smps(log['theirs']),
              f'{tag}: SMP {peer} starts with a question succeeds on both', f'{smps(log["ours"])} / {smps(log["theirs"])}')

    # SMP: a wrong secret fails on both.
    w.act('ours', 'smp ' + hx('one thing') + ' ' + hx('What colour?'))
    log = w.act('theirs', 'smpr ' + hx('another'))
    run.check('failed' in smps(log['ours']) and 'failed' in smps(log['theirs']),
              f'{tag}: SMP with a wrong secret fails on both', f'{smps(log["ours"])} / {smps(log["theirs"])}')

    # SMP: they ask, we abort; they hear it, and the next run still works.
    w.act('theirs', 'smp ' + hx('s') + ' -')
    log = w.act('ours', 'smpabort')
    run.check('aborted' in smps(log['theirs']), f'{tag}: our SMP abort reaches {peer}', f'{smps(log["theirs"])}')
    w.act('ours', 'smp ' + hx('again') + ' -')
    log = w.act('theirs', 'smpr ' + hx('again'))
    run.check('succeeded' in smps(log['ours']), f'{tag}: SMP after an abort succeeds', f'{smps(log["ours"])}')

    # Ending: the starter's peer ends the first run, we end the second.
    if starter == 'ours':
        log = w.act('theirs', 'end')
        io = w.info('ours')
        run.check('ended' in [e[0] for e in log['ours']] and io['state'] == 'finished',
                  f'{tag}: {peer} ends, we are finished', f'{io["state"]}')
        w.act('ours', 'end')
        run.check(w.info('ours')['state'] == 'plaintext', f'{tag}: ending our finished side leaves us plaintext')
    else:
        w.act('ours', 'end')
        it = w.info('theirs')
        run.check(it['state'] in ('finished',), f'{tag}: we end, {peer} is finished', f'{it["state"]}')
        run.check(w.info('ours')['state'] == 'plaintext', f'{tag}: after ending we are plaintext')
    # A new AKE after the end.
    w.act('theirs', 'end')
    w.act(other, 'query')
    io, it = w.info('ours'), w.info('theirs')
    got = msgs(w.act('ours', 'send ' + hx('after the end'))['theirs'])
    run.check(io['state'] == 'encrypted' and it['state'] == 'encrypted' and got == ['after the end'],
              f'{tag}: a new AKE after the end works', f'{io["state"]}/{it["state"]} {got}')
    for p in w.side.values():
        p.close()


def potr(run, args):
    w = start_world(args, 'potr')
    log = w.act('ours', 'query')
    run.check(not [e for e in log['theirs'] if e[0] == 'out'], 'potr: our ?OTRv3? gets no answer from a v2-only client')
    log = w.act('theirs', 'query')
    run.check(not [e for e in log['ours'] if e[0] == 'out'], 'potr: its ?OTRv2? gets no answer from our v3-only engine')
    run.check(w.info('ours')['state'] == 'plaintext' and w.info('theirs')['state'] == 'plaintext',
              'potr: neither side encrypted')
    for p in w.side.values():
        p.close()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--root', required=True)
    ap.add_argument('--peer', required=True, choices=['libotr', 'pyotr', 'potr'])
    ap.add_argument('--cmd', required=True)
    args = ap.parse_args()
    run = Run()
    if args.peer == 'potr':
        potr(run, args)
    else:
        direction(run, args, args.peer, 'ours')
        direction(run, args, args.peer, 'theirs')
    print(f'{args.peer}: {run.checks} checks, {run.failures} failed')
    sys.exit(1 if run.failures else 0)


main()
