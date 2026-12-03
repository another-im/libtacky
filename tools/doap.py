#!/usr/bin/env python3
"""libtacky's DOAP file (XEP-0453), generated from the feature table in docs/features.md
(the README's first paragraph is the project description).

    python3 tools/doap.py [--check] [ROOT]
        rewrite schema/tacky.doap; --check writes nothing and fails when
        the file is not what the table makes now, or when a XEP row of the
        table has no version (neither its own nor tools/xep-versions.tsv's)
    python3 tools/doap.py --refresh XEPLIST [ROOT]
        rewrite tools/xep-versions.tsv from xmpp.org's xeplist.xml (saved
        as XEPLIST: https://xmpp.org/extensions/xeplist.xml), one line per
        XEP of the table: its number, the version current there and the
        date of that revision

The project block is the XSF template's (xmpp.org's data/doap_template.xml):
name, descriptions, homepage, bug database, licence, languages, systems and
the repository. One xmpp:SupportedXep per XEP row of the table, its status
mapped (DONE and MOSTLY: complete, WIP: partial, TODO: planned, NOT
SUPPORTED: wontfix; a NONE row, a XEP removed and parked for a later
release, is left out), the version
the row names (its own number followed by one, as in "XEP-0384 0.9.1",
then "version 1.2", "v1.2", or the title followed by a number, as in
"**Hats.** Hats 0.3.1"), else the one tools/xep-versions.tsv pins (the
version on xmpp.org when the table was last checked against it, since
1.2.0), and the row's bold title as the note. The project's release is the
README's "Version X." line.
RFC rows, namespaced rows (urn:...) and libtacky's own rows are not XEPs and
are left out. Standard library only, like tools/stats.py; `make doap` runs
it.

ROOT is the libtacky checkout (default: this file's parent directory).
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DOAP_PATH = os.path.join('schema', 'tacky.doap')
VERSIONS_PATH = os.path.join('tools', 'xep-versions.tsv')

PROJECT = {
    'name': 'libtacky',
    'shortdesc': 'An XMPP client library',
    'homepage': 'https://dev.another.im/another-im/libtacky',
    'bug-database': 'https://dev.another.im/another-im/libtacky/issues',
    # GPL-3.0-or-later, and AGPL-3.0-only for a build with PQ-OMEMO2 (on by
    # default, protocols.mk's WITH_OMEMO_PQ): it links Signal's spqr, which is
    # AGPL-3.0-only. Both are listed; LICENSE_NOTE says which is which.
    'license': ('https://spdx.org/licenses/GPL-3.0-or-later.html',
                'https://spdx.org/licenses/AGPL-3.0-only.html'),
    'languages': ('Tcl', 'Rust', 'C', 'C++'),
    'os': ('Linux', 'Windows', 'macOS', 'iOS', 'Android', 'Web'),
    'category': 'https://linkmauve.fr/ns/xmpp-doap#category-library',
    'browse': 'https://dev.another.im/another-im/libtacky',
    'location': 'ssh://git@dev.another.im:3022/another-im/libtacky.git',
}

LICENSE_NOTE = ('GPL-3.0-or-later; a build with PQ-OMEMO2 (WITH_OMEMO_PQ=1, the default) '
                'links spqr (AGPL-3.0-only) and is distributed under the AGPL')

STATUS = {
    'DONE': 'complete',
    'MOSTLY': 'complete',
    'WIP': 'partial',
    'TODO': 'planned',
    'NOT SUPPORTED': 'wontfix',
    # Removed (parked for a later release): no SupportedXep at all.
    'NONE': None,
}

_XEP = re.compile(r'^XEP-(\d{4})$')
_TITLE = re.compile(r'^\*\*(.+?)\*\*')
_VERSION_WORD = re.compile(r'\b(?:[Vv]ersion |v)(\d+\.\d+(?:\.\d+)?)\b')


def xml_escape(s):
    return (s.replace('&', '&amp;').replace('<', '&lt;')
            .replace('>', '&gt;').replace('"', '&quot;'))


def plain(md):
    """Markdown inline text as plain text: code spans and emphasis dropped."""
    s = re.sub(r'`([^`]*)`', r'\1', md)
    s = re.sub(r'\*\*([^*]*)\*\*', r'\1', s)
    s = re.sub(r'(?<![*\w])\*([^*\s][^*]*)\*(?![*\w])', r'\1', s)
    s = re.sub(r'\[([^\]]*)\]\([^)]*\)', r'\1', s)
    return ' '.join(s.split())


def first_paragraph(readme):
    """The README's first paragraph after its title, as plain text."""
    para = []
    for line in readme.split('\n')[1:]:
        if line.strip() == '':
            if para:
                break
            continue
        para.append(line.strip())
    return plain(' '.join(para))


def split_row(line):
    cells = [c.strip() for c in line.strip().strip('|').split('|')]
    return cells


def row_version(desc, title, num=None):
    """The XEP version the row's description names, or ""."""
    if num is not None:
        m = re.search(r'\bXEP-' + num + r' (\d+\.\d+(?:\.\d+)?)\b', desc)
        if m:
            return m.group(1)
    m = _VERSION_WORD.search(desc)
    if m:
        return m.group(1)
    base = title.rstrip('.')
    m = re.match(r'^\*\*' + re.escape(title) + r'\*\*\s+' + re.escape(base)
                 + r' (\d+\.\d+(?:\.\d+)?)\b', desc)
    return m.group(1) if m else ''


def row_status(cell):
    for word, status in STATUS.items():
        if re.search(r'\b' + word + r'\b', cell):
            return status
    raise ValueError('unknown status: %r' % cell)


def xep_rows(features):
    """[(number, status, version, note)] for each XEP row of the feature
    table, in its order."""
    rows = []
    in_table = False
    for line in features.split('\n'):
        if line.startswith('| Spec | Description | Status |'):
            in_table = True
            continue
        if not in_table:
            continue
        if not line.startswith('|'):
            if rows or line.strip():
                break
            continue
        cells = split_row(line)
        if len(cells) < 3 or set(cells[0]) <= set('-:'):
            continue
        m = _XEP.match(cells[0])
        if not m:
            continue
        if re.search(r'\bNONE\b', cells[-1]):
            continue  # removed or parked: not implemented, no DOAP entry
        desc = cells[1]
        t = _TITLE.match(desc)
        if not t:
            raise ValueError('%s: no bold title' % cells[0])
        title = t.group(1)
        note = plain(title).rstrip('.')
        status = row_status(cells[-1])
        if status is None:
            continue
        rows.append((m.group(1), status,
                     row_version(desc, title, m.group(1)), note))
    if not rows:
        raise ValueError('no XEP rows in the feature table')
    return rows


def read_versions(text):
    """{number: version} from xep-versions.tsv's lines (number, version,
    date; '#' starts a comment)."""
    out = {}
    for line in text.split('\n'):
        line = line.split('#', 1)[0].strip()
        if not line:
            continue
        cells = line.split('\t')
        if len(cells) < 2 or not re.match(r'^\d{4}$', cells[0]):
            raise ValueError('xep-versions.tsv: bad line %r' % line)
        out[cells[0]] = cells[1]
    return out


def refresh_versions(features, xeplist_path):
    """xep-versions.tsv's text for the table's XEPs from a saved
    xeplist.xml."""
    import xml.etree.ElementTree as ET
    info = {}
    for e in ET.parse(xeplist_path).getroot():
        n = (e.findtext('number') or '').strip()
        if not n.isdigit():
            continue
        info['%04d' % int(n)] = ((e.findtext('last-revision/version') or '').strip(),
                                 (e.findtext('last-revision/date') or '').strip())
    out = ['# The version of each XEP of docs/features.md\'s table that xmpp.org',
           '# listed when the table was checked against it (tools/doap.py',
           '# --refresh XEPLIST): number, version, date of that revision. A row',
           '# that names its own version wins over this. Tab-separated.']
    missing = []
    for num, _status, _version, _note in xep_rows(features):
        if num not in info or not info[num][0]:
            missing.append(num)
            continue
        out.append('%s\t%s\t%s' % (num, info[num][0], info[num][1]))
    if missing:
        raise ValueError('not in %s: XEP-%s' % (xeplist_path, ', XEP-'.join(missing)))
    return '\n'.join(out) + '\n'


def readme_version(readme):
    """The README's "Version X." line's X, or ""."""
    m = re.search(r'^Version (\S+?)\.(?:\s|$)', readme, re.M)
    return m.group(1) if m else ''


def unversioned(features, versions):
    return ['XEP-' + num for num, _s, version, _n in xep_rows(features)
            if not version and num not in versions]


def render(features, readme, versions=None):
    versions = versions or {}
    p = PROJECT
    out = [
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<!-- Generated by tools/doap.py from docs/features.md\'s feature table; do not edit. -->',
        '<rdf:RDF xmlns="http://usefulinc.com/ns/doap#"',
        '         xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"',
        '         xmlns:foaf="http://xmlns.com/foaf/0.1/"',
        '         xmlns:xmpp="https://linkmauve.fr/ns/xmpp-doap#"',
        '         xmlns:schema="https://schema.org/">',
        '  <Project>',
        '    <name>%s</name>' % xml_escape(p['name']),
        '    <shortdesc>%s</shortdesc>' % xml_escape(p['shortdesc']),
        '    <description>%s</description>' % xml_escape(first_paragraph(readme)),
        '    <homepage rdf:resource="%s"/>' % xml_escape(p['homepage']),
        '    <bug-database rdf:resource="%s"/>' % xml_escape(p['bug-database']),
        '    <!-- %s -->' % LICENSE_NOTE,
    ]
    out += ['    <license rdf:resource="%s"/>' % xml_escape(x) for x in p['license']]
    out += ['    <programming-language>%s</programming-language>' % xml_escape(x)
            for x in p['languages']]
    out += ['    <os>%s</os>' % xml_escape(x) for x in p['os']]
    out += [
        '    <category rdf:resource="%s"/>' % xml_escape(p['category']),
        '    <repository>',
        '      <GitRepository>',
        '        <browse rdf:resource="%s"/>' % xml_escape(p['browse']),
        '        <location rdf:resource="%s"/>' % xml_escape(p['location']),
        '      </GitRepository>',
        '    </repository>',
    ]
    release = readme_version(readme)
    if release:
        out += [
            '    <release>',
            '      <Version>',
            '        <revision>%s</revision>' % xml_escape(release),
            '      </Version>',
            '    </release>',
        ]
    for num, status, version, note in xep_rows(features):
        version = version or versions.get(num, '')
        out += [
            '    <implements>',
            '      <xmpp:SupportedXep>',
            '        <xmpp:xep rdf:resource="https://xmpp.org/extensions/xep-%s.html"/>' % num,
            '        <xmpp:status>%s</xmpp:status>' % status,
        ]
        if version:
            out.append('        <xmpp:version>%s</xmpp:version>' % xml_escape(version))
        out += [
            '        <xmpp:note>%s</xmpp:note>' % xml_escape(note),
            '      </xmpp:SupportedXep>',
            '    </implements>',
        ]
    out += ['  </Project>', '</rdf:RDF>', '']
    return '\n'.join(out)


def main(argv):
    check = False
    refresh = None
    root = os.path.dirname(HERE)
    args = list(argv)
    while args:
        a = args.pop(0)
        if a == '--check':
            check = True
        elif a == '--refresh' and args:
            refresh = args.pop(0)
        elif a.startswith('-'):
            print(__doc__, file=sys.stderr)
            return 2
        else:
            root = a
    with open(os.path.join(root, 'README.md'), encoding='utf-8') as f:
        readme = f.read()
    with open(os.path.join(root, 'docs', 'features.md'), encoding='utf-8') as f:
        features = f.read()
    vpath = os.path.join(root, VERSIONS_PATH)
    if refresh is not None:
        with open(vpath, 'w', encoding='utf-8') as f:
            f.write(refresh_versions(features, refresh))
    try:
        with open(vpath, encoding='utf-8') as f:
            versions = read_versions(f.read())
    except OSError:
        versions = {}
    if check:
        missing = unversioned(features, versions)
        if missing:
            print('doap.py: no version for %s; run tools/doap.py --refresh XEPLIST'
                  % ', '.join(missing), file=sys.stderr)
            return 1
    doap = render(features, readme, versions)
    path = os.path.join(root, DOAP_PATH)
    try:
        with open(path, encoding='utf-8') as f:
            current = f.read()
    except OSError:
        current = None
    if current == doap:
        return 0
    if check:
        print('doap.py: %s is stale; run `make doap`' % DOAP_PATH, file=sys.stderr)
        return 1
    with open(path, 'w', encoding='utf-8') as f:
        f.write(doap)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
