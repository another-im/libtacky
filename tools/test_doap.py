#!/usr/bin/env python3
"""Tests of tools/doap.py, on scratch READMEs.

    python3 tools/test_doap.py [-v]

Standard library only, like the script. `make test-stats` runs it beside
tools/test_stats.py.
"""
import os
import subprocess
import sys
import tempfile
import unittest
import xml.dom.minidom

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import doap  # noqa: E402

README = """# libtacky

An XMPP client library. The *hosts* speak
`JSON`.

## Supported features

| Spec | Description | Status |
|---|---|---|
| RFC 6120 | **XMPP Core.** The stream. | 🔵 MOSTLY |
| XEP-0001 | **Done & dusted.** Verified. | 🟢 DONE |
| XEP-0002 | **Mostly.** Tests pass. | 🔵 MOSTLY |
| XEP-0003 | **Half.** Implements version 1.2.0 of it. | 🟡 WIP |
| XEP-0004 | **Later.** Not started. | 🔴 TODO |
| XEP-0384 | **OMEMO.** OMEMO 0.3 only. | 🟡 WIP |
| urn:libtacky:tags:0 | **Chat list tags, no XEP.** Ours. | 🔵 MOSTLY |
| urn:xmpp:mucsub:0 | **ejabberd MUC/Sub** (no XEP). Theirs. | 🔵 MOSTLY |

## Status and tests

| server | passed |
|---|---|
| XEP-0999 | 1 |
"""


class Rows(unittest.TestCase):

    def test_status_mapping(self):
        rows = {r[0]: r[1] for r in doap.xep_rows(README)}
        self.assertEqual(rows['0001'], 'complete')
        self.assertEqual(rows['0002'], 'complete')
        self.assertEqual(rows['0003'], 'partial')
        self.assertEqual(rows['0004'], 'planned')

    def test_version_named_by_the_row(self):
        rows = {r[0]: r[2] for r in doap.xep_rows(README)}
        self.assertEqual(rows['0003'], '1.2.0')
        self.assertEqual(rows['0384'], '0.3')
        self.assertEqual(rows['0001'], '')

    def test_note_is_the_bold_title(self):
        rows = {r[0]: r[3] for r in doap.xep_rows(README)}
        self.assertEqual(rows['0001'], 'Done & dusted')
        self.assertEqual(rows['0384'], 'OMEMO')

    def test_non_xep_rows_skipped(self):
        nums = [r[0] for r in doap.xep_rows(README)]
        self.assertEqual(nums, ['0001', '0002', '0003', '0004', '0384'])

    def test_render(self):
        out = doap.render(README)
        dom = xml.dom.minidom.parseString(out.encode('utf-8'))
        self.assertEqual(len(dom.getElementsByTagName('xmpp:SupportedXep')), 5)
        self.assertIn('<description>An XMPP client library. The hosts speak JSON.</description>', out)
        self.assertIn('<xmpp:note>Done &amp; dusted</xmpp:note>', out)
        self.assertIn('<xmpp:version>1.2.0</xmpp:version>', out)
        self.assertEqual(out.count('<xmpp:version>'), 2)
        self.assertNotIn('0999', out)
        self.assertNotIn('rfc', out.lower().replace('rdf', ''))


class Check(unittest.TestCase):

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = self._tmp.name
        with open(os.path.join(self.root, 'README.md'), 'w', encoding='utf-8') as f:
            f.write(README)

    def tearDown(self):
        self._tmp.cleanup()

    def run_doap(self, *args):
        return subprocess.run([sys.executable, os.path.join(HERE, 'doap.py'), *args, self.root],
                              capture_output=True, text=True, encoding='utf-8')

    def test_check(self):
        self.assertEqual(self.run_doap('--check').returncode, 1)  # no file yet
        out = self.run_doap()
        self.assertEqual(out.returncode, 0)
        os.makedirs(os.path.join(self.root, 'schema'))
        path = os.path.join(self.root, 'schema', 'tacky.doap')
        with open(path, 'w', encoding='utf-8') as f:
            f.write(out.stdout)
        self.assertEqual(self.run_doap('--check').returncode, 0)
        with open(os.path.join(self.root, 'README.md'), encoding='utf-8') as f:
            text = f.read()
        with open(os.path.join(self.root, 'README.md'), 'w', encoding='utf-8') as f:
            f.write(text.replace('| XEP-0004 | **Later.** Not started. | 🔴 TODO |',
                                 '| XEP-0004 | **Later.** Started. | 🟡 WIP |'))
        stale = self.run_doap('--check')
        self.assertEqual(stale.returncode, 1)
        self.assertIn('stale', stale.stderr)
        with open(path, encoding='utf-8') as f:
            self.assertEqual(f.read(), out.stdout)  # --check writes nothing


if __name__ == '__main__':
    unittest.main()
