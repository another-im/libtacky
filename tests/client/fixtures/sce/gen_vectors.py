#!/usr/bin/env python3
"""SCE (XEP-0420, OMEMO 2's profile) vectors from a second implementation.

python-twomemo and slixmpp-omemo 2.2 have no SCE of their own (slixmpp-omemo
raises NotImplementedError where it would unpack one), so the second
implementation here is Python's: envelopes built as xml.etree elements and
written by slixmpp's serializer (slixmpp.xmlstream.tostring, what a slixmpp
bot puts on the wire) or by ElementTree's own (ns0: prefixes, an XML
declaration), and Tacky's envelopes read back with ElementTree (expat) and
checked by the XEP-0420 / XEP-0384 rules re-implemented below. Two vectors
are QXmpp's (Kaidan's library) own test strings, tests/DataMisc.cpp
tst_QXmppSceEnvelope, copied verbatim.

Made with, from the repository root (a throwaway container, nothing on the
host):

    tclsh: docker/run.sh tclsh9.0 tests/client/fixtures/sce/gen_tacky.tcl
    podman run --rm -v $PWD/tests/client/fixtures/sce:/w:Z \
        docker.io/library/python:3.12-slim \
        sh -c 'pip install -q slixmpp==1.17.0 && python3 /w/gen_vectors.py /w'

It writes py_<name>.xml (the vectors), vectors.txt (one line per vector:
name|from|to|groupchat|expected|content, expected being ok or the
TACKY_SCE reason, content the kept children as {ns}tag and the time as
epoch seconds, ';'-separated) and tacky_verified.txt (each tacky_*.xml:
name sha256 verdict content). Every random value is fixed, so a rerun
writes the same bytes.
"""
import calendar
import datetime
import glob
import hashlib
import os
import re
import sys
import xml.etree.ElementTree as ET

from slixmpp.xmlstream import tostring as slix_tostring

NS = 'urn:xmpp:sce:1'
OUT = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.abspath(__file__))


def q(ns, tag):
    return '{%s}%s' % (ns, tag) if ns else tag


def el(ns, tag, attrs=None, text=None, children=()):
    e = ET.Element(q(ns, tag), attrs or {})
    if text is not None:
        e.text = text
    for c in children:
        e.append(c)
    return e


def envelope(content, rpad='r4nd0mPad', time='2026-10-10T08:00:00Z',
             to='juliet@capulet.lit', frm='romeo@montague.lit', order=None, extra=()):
    parts = {
        'content': el(NS, 'content', children=content),
        'rpad': el(NS, 'rpad', text=rpad) if rpad is not None else None,
        'time': el(NS, 'time', {'stamp': time}) if time is not None else None,
        'to': el(NS, 'to', {'jid': to}) if to is not None else None,
        'from': el(NS, 'from', {'jid': frm}) if frm is not None else None,
    }
    env = ET.Element(q(NS, 'envelope'))
    for k in order or ['content', 'rpad', 'time', 'to', 'from']:
        if parts[k] is not None:
            env.append(parts[k])
    for e in extra:
        env.append(e)
    return env


def body(text):
    return el('jabber:client', 'body', text=text)


def slix(e):
    return slix_tostring(e).encode('utf-8')


def etree(e, decl=False):
    if decl:
        return ET.tostring(e, encoding='utf-8', xml_declaration=True)
    return ET.tostring(e, encoding='unicode').encode('utf-8')


# -- the verifier: XEP-0420 and XEP-0384's SCE profile, as Tacky reads them --

FORBIDDEN = {'urn:xmpp:hints': None, 'urn:xmpp:sid:0': 'stanza-id',
             'http://jabber.org/protocol/address': None, 'urn:xmpp:eme:0': None}


def split(tag):
    m = re.match(r'^\{([^}]*)\}(.*)$', tag)
    return (m.group(1), m.group(2)) if m else ('', tag)


def bare(j):
    return j.split('/', 1)[0].lower() if j else ''


def stamp(s):
    m = re.match(r'^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.\d+)?(Z|([+-])(\d\d):(\d\d))$', s or '')
    if not m:
        return None
    t = calendar.timegm(datetime.datetime(*map(int, m.groups()[:6])).timetuple())
    if m.group(7) != 'Z':
        off = int(m.group(9)) * 3600 + int(m.group(10)) * 60
        t = t - off if m.group(8) == '+' else t + off
    return t


def verify(data, frm, to, groupchat=False):
    """'ok;{ns}tag;..;time=T' or the reason."""
    try:
        root = ET.fromstring(data.decode('utf-8'))
    except Exception:
        return 'MALFORMED'
    if root.tag != q(NS, 'envelope'):
        return 'NOT_ENVELOPE'
    seen = {}
    for c in root:
        ns, tag = split(c.tag)
        if ns != NS or tag not in ('content', 'rpad', 'time', 'to', 'from'):
            continue
        if tag in seen:
            return 'DUPLICATE'
        seen[tag] = c
    if 'content' not in seen:
        return 'NO_CONTENT'
    if 'rpad' not in seen:
        return 'NO_RPAD'
    if 'from' not in seen:
        if groupchat:
            return 'NO_FROM'
    elif bare(seen['from'].get('jid')) != bare(frm):
        return 'FROM_MISMATCH'
    if 'to' in seen:
        if bare(seen['to'].get('jid')) != bare(to):
            return 'TO_MISMATCH'
    elif groupchat:
        return 'NO_TO'
    t = ''
    if 'time' in seen:
        t = stamp(seen['time'].get('stamp'))
        if t is None:
            return 'BAD_TIME'
    kept = []
    for c in seen['content']:
        ns, tag = split(c.tag)
        if ns in ('', NS) or (ns in FORBIDDEN and FORBIDDEN[ns] in (None, tag)):
            continue
        kept.append('{%s}%s' % (ns, tag))
    return ';'.join(['ok'] + kept + ['time=%s' % t])


# -- the vectors ----------------------------------------------------------------

R = 'romeo@montague.lit'
J = 'juliet@capulet.lit'
ROOM = 'verona@rooms.capulet.lit'
oob = el('jabber:x:oob', 'x', children=[el('jabber:x:oob', 'url', text='https://example.org/?a=1&b=2')])

vectors = [
    # name, bytes, from, to, groupchat
    ('basic', slix(envelope([body('Hello <Juliet> & all'), oob])), R, J, False),
    ('qxmpp_order', slix(envelope([body('order')], order=['time', 'to', 'from', 'rpad', 'content'])), R, J, False),
    ('etree_prefixes', etree(envelope([body('prefixed'), oob])), R, J, False),
    ('xml_declaration', etree(envelope([body('declared')]), decl=True), R, J, False),
    ('unicode', slix(envelope([body('Привет 👋 — naïve café "q" \'s\'')])), R, J, False),
    ('full_jids', slix(envelope([body('resources')], to=J + '/balcony', frm=R + '/garden')), R, J, False),
    ('case', slix(envelope([body('case')], to='Juliet@Capulet.LIT', frm='ROMEO@montague.lit')), R, J, False),
    ('groupchat', slix(envelope([body('room')], to=ROOM)), R, ROOM, True),
    ('long_rpad', slix(envelope([body('pad')], rpad='x' * 1000)), R, J, False),
    ('empty_rpad', slix(envelope([body('nopad')], rpad='')), R, J, False),
    ('empty_content', slix(envelope([])), R, J, False),
    ('no_time', slix(envelope([body('timeless')], time=None)), R, J, False),
    ('time_offset', slix(envelope([body('tz')], time='2004-01-25T06:05:00.123+01:00')), R, J, False),
    ('no_to_1to1', slix(envelope([body('no to')], to=None)), R, J, False),
    ('extra_affix', slix(envelope([body('extra')], extra=[el('urn:example:affix', 'nonce', text='42')])), R, J, False),
    ('server_elements', slix(envelope([
        body('kept'),
        el('urn:xmpp:hints', 'store'),
        el('urn:xmpp:hints', 'no-copy'),
        el('urn:xmpp:sid:0', 'stanza-id', {'id': 'evil', 'by': J}),
        el('urn:xmpp:sid:0', 'origin-id', {'id': 'o-1'}),
        el('http://jabber.org/protocol/address', 'addresses'),
        el('urn:xmpp:eme:0', 'encryption', {'namespace': 'urn:xmpp:omemo:2'}),
        el(NS, 'envelope', children=[el(NS, 'content')]),
        el('', 'naked'),
    ])), R, J, False),
    ('no_rpad', slix(envelope([body('x')], rpad=None)), R, J, False),
    ('no_from', slix(envelope([body('x')], frm=None)), R, J, False),
    ('no_from_groupchat', slix(envelope([body('x')], to=ROOM, frm=None)), R, ROOM, True),
    ('spoofed_from', slix(envelope([body('x')], frm='mallory@evil.lit')), R, J, False),
    ('wrong_to', slix(envelope([body('x')], to='nurse@capulet.lit')), R, J, False),
    ('pm_turned_groupchat', slix(envelope([body('x')], to=None)), R, ROOM, True),
    ('groupchat_turned_pm', slix(envelope([body('x')], to=ROOM)), R, J, False),
    ('duplicate_from', slix(envelope([body('x')], extra=[el(NS, 'from', {'jid': 'mallory@evil.lit'})])), R, J, False),
    ('duplicate_content', slix(envelope([body('x')], extra=[el(NS, 'content', children=[body('y')])])), R, J, False),
    ('bad_time', slix(envelope([body('x')], time='yesterday')), R, J, False),
    ('no_content', slix(envelope([body('x')], order=['rpad', 'time', 'to', 'from'])), R, J, False),
    ('not_envelope', slix(el('urn:xmpp:sce:0', 'envelope', children=[el('urn:xmpp:sce:0', 'content')])), R, J, False),
    ('truncated', slix(envelope([body('x')]))[:-5], R, J, False),
    # QXmpp tests/DataMisc.cpp, tst_QXmppSceEnvelope::testReader and ::testWriter.
    ('qxmpp_reader', (
        '<envelope xmlns="urn:xmpp:sce:1">'
        '<content><body xmlns="jabber:client">Hello</body><x xmlns="jabber:x:oob"><url>https://en.wikipedia.org/wiki/Fight_Club#Plot</url></x></content>'
        '<time stamp="2004-01-25T06:05:00+01:00"/>'
        '<to jid="missioncontrol@houston.nasa.gov"/>'
        '<from jid="opportunity@mars.planet"/>'
        '<rpad>C1DHN9HK-9A25tSmwK4hU!Jji9%GKYK^syIlHJT9TnI4</rpad>'
        '</envelope>').encode(), 'opportunity@mars.planet', 'missioncontrol@houston.nasa.gov', False),
    ('qxmpp_writer', (
        '<envelope xmlns="urn:xmpp:sce:1">'
        '<content><body xmlns="jabber:client">Hello</body><x xmlns="jabber:x:oob"><url>https://en.wikipedia.org/wiki/Fight_Club#Plot</url></x></content>'
        '<time stamp="2004-01-25T05:05:00Z"/>'
        '<to jid="missioncontrol@houston.nasa.gov"/>'
        '<from jid="opportunity@mars.planet"/>'
        '<rpad>C1DHN9HK-9A25tSmwK4hU!Jji9%GKYK^syIlHJT9TnI4</rpad>'
        '</envelope>').encode(), 'opportunity@mars.planet', 'missioncontrol@houston.nasa.gov', False),
]

with open(os.path.join(OUT, 'vectors.txt'), 'w', encoding='utf-8') as man:
    for name, data, frm, to, gc in vectors:
        with open(os.path.join(OUT, 'py_%s.xml' % name), 'wb') as f:
            f.write(data)
        v = verify(data, frm, to, gc)
        expected, _, content = v.partition(';')
        man.write('|'.join([name, frm, to, '1' if gc else '0', expected, content]) + '\n')

# Tacky's samples (gen_tacky.tcl): read with ElementTree, by the same rules.
TACKY = {'chat': (R, J, False), 'unicode': (R, J, False),
         'groupchat': (R, ROOM, True), 'empty': (R, J, False)}
with open(os.path.join(OUT, 'tacky_verified.txt'), 'w', encoding='utf-8') as out:
    for path in sorted(glob.glob(os.path.join(OUT, 'tacky_*.xml'))):
        name = os.path.basename(path)[len('tacky_'):-len('.xml')]
        data = open(path, 'rb').read()
        frm, to, gc = TACKY[name]
        v = verify(data, frm, to, gc)
        # The body text too, so a mangled character shows.
        bodies = [b.text or '' for b in ET.fromstring(data.decode()).iter(q('jabber:client', 'body'))]
        out.write('%s %s %s %s\n' % (name, hashlib.sha256(data).hexdigest(), v,
                                     '|'.join(bodies).encode('unicode_escape').decode('ascii')))
