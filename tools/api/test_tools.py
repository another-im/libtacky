#!/usr/bin/env python3
"""Tests of the API tools themselves (docs/ROBOTS.md).

    python3 tools/api/test_tools.py [-v]

Standard library only, like the tools; they need no client checkout (a
stand-in directory plays the frozen desktop client).
"""
import os
import re
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import schema as S  # noqa: E402
import generate  # noqa: E402
import gen_docs  # noqa: E402
import gen_doc  # noqa: E402
import tcl_api  # noqa: E402
import gen_ts  # noqa: E402


class _Configured(unittest.TestCase):
    """Each test sets schema.py's client table itself and gets the old one back."""

    def setUp(self):
        self._saved = (S.WORKSPACE, dict(S.CLIENTS))
        self.schema = S.load()

    def tearDown(self):
        S.WORKSPACE = self._saved[0]
        S.CLIENTS.clear()
        S.CLIENTS.update(self._saved[1])


class FrozenHosts(_Configured):

    def setUp(self):
        super().setUp()
        self._tmp = tempfile.TemporaryDirectory()
        # A desktop checkout is there, so only the freeze can skip its files.
        S.configure(None)
        S.CLIENTS.clear()
        S.CLIENTS['anotherim-desktop'] = self._tmp.name
        self.desktop = [S.resolve(g.OUT) for g in generate.GENERATORS
                        if g.host in S.FROZEN_HOSTS]

    def tearDown(self):
        self._tmp.cleanup()
        super().tearDown()

    def test_the_desktop_is_a_frozen_host(self):
        self.assertIn('desktop', S.FROZEN_HOSTS)
        self.assertIn('desktop-android', S.FROZEN_HOSTS)

    def test_every_generator_names_the_host_it_serves(self):
        for gen in generate.GENERATORS:
            self.assertTrue(gen.host is None or gen.host in S.HOSTS, gen.OUT)

    def test_the_desktop_generators_are_the_cpp_the_java_and_the_qt_surface(self):
        outs = sorted(g.OUT for g in generate.GENERATORS if g.host in S.FROZEN_HOSTS)
        self.assertEqual(outs, sorted([
            'anotherim-desktop/backend/generated/TackyApi.cpp',
            'anotherim-desktop/backend/generated/TackyApi.h',
            'anotherim-desktop/android/src/org/qtproject/example/anotherimqt/'
            'generated/TackyFrames.java',
            'another-tacky/tests/taco/qt_surface.tcl',
        ]))

    def test_outputs_skip_a_frozen_hosts_generated_files(self):
        outs = generate.outputs(self.schema, None)
        for path in self.desktop:
            self.assertNotIn(path, outs)
        self.assertIn(S.resolve(gen_docs.OUT), outs)

    def test_outputs_take_a_frozen_hosts_files_with_all_hosts(self):
        outs = generate.outputs(self.schema, None, all_hosts=True)
        for path in self.desktop:
            self.assertIn(path, outs)

    def test_check_of_a_named_frozen_file_still_checks_it(self):
        path = S.resolve(generate.gen_surface.QT.OUT)
        # A stand-in desktop has no sources, so the schema's kinds stand in:
        # the answer may be either, but the file must be recognised.
        with open(os.devnull, 'w') as null:
            old = sys.stderr
            sys.stderr = null
            try:
                rc = generate.check_one(self.schema, None, path)
            finally:
                sys.stderr = old
        outs = generate.outputs(self.schema, None, all_hosts=True)
        with open(path, encoding='utf-8') as f:
            self.assertEqual(rc, 0 if f.read() == outs[path] else 1)
        self.assertIn(path, outs)


class Names(unittest.TestCase):
    """Every method is snake_case, so a camelCase one cannot come back."""

    def setUp(self):
        self.schema = S.load()

    def with_method(self, name):
        import copy
        schema = copy.deepcopy(self.schema)
        mod = schema['modules']['message']['methods']
        mod[name] = copy.deepcopy(mod['send'])
        return [e for e in S.validate(schema) if e.startswith('message.%s:' % name)]

    def test_every_method_in_the_schema_is_snake_case(self):
        self.assertEqual([e for e in S.validate(self.schema) if 'snake_case' in e], [])

    def test_a_camel_case_method_is_refused(self):
        self.assertEqual(self.with_method('markDisplayedAgain'),
                         ['message.markDisplayedAgain: a method name is snake_case'])

    def test_a_snake_case_method_is_taken(self):
        self.assertEqual(self.with_method('mark_displayed_again'), [])
        self.assertEqual(self.with_method('p2p_land2'), [])

    def test_a_doubled_leading_or_trailing_underscore_is_refused(self):
        for name in ('mark__displayed', '_mark', 'mark_', 'Mark'):
            self.assertEqual(self.with_method(name),
                             ['message.%s: a method name is snake_case' % name], name)


class Docs(_Configured):

    def setUp(self):
        super().setUp()
        self.text = gen_docs.generate(self.schema)
        self.headings = set(re.findall(r'^#+ (.*)$', self.text, re.M))

    def test_gen_docs_names_every_module_method_event_and_type(self):
        for mname, mod in self.schema['modules'].items():
            self.assertIn(gen_docs.module_heading(mname), self.headings)
            for meth in mod.get('methods', {}):
                self.assertIn(gen_docs.method_heading(mname, meth), self.headings)
            for ev in mod.get('events', {}):
                self.assertIn(gen_docs.event_heading(mname, ev), self.headings)
        for tname in self.schema['types']:
            self.assertIn(gen_docs.type_heading(tname), self.headings)

    def test_gen_docs_lists_every_argument_and_field(self):
        for mname, mod in self.schema['modules'].items():
            for kind in ('methods', 'events'):
                for name, m in mod.get(kind, {}).items():
                    heading = (gen_docs.method_heading(mname, name) if kind == 'methods'
                               else gen_docs.event_heading(mname, name))
                    section = self._section(heading)
                    for arg in m.get('args', {}):
                        self.assertIn('| `%s` |' % arg, section, heading)
        for tname, t in self.schema['types'].items():
            section = self._section(gen_docs.type_heading(tname))
            for field in t.get('fields', {}):
                self.assertIn('| `%s` |' % field, section, tname)
            for value in t.get('values', []):
                self.assertIn('`%s`' % value, section, tname)

    def test_every_link_in_api_md_reaches_a_heading(self):
        anchors = {gen_docs.slug(h) for h in self.headings}
        for target in re.findall(r'\]\(#([^)]*)\)', self.text):
            self.assertIn(target, anchors)

    def test_api_md_has_no_html(self):
        # Outside code spans nothing reads as a tag.
        prose = re.sub(r'`[^`]*`', '', self.text)
        self.assertIsNone(re.search(r'(?<!\\)<[A-Za-z/!]', prose))

    def test_api_md_is_what_the_schema_generates(self):
        with open(S.resolve(gen_docs.OUT), encoding='utf-8') as f:
            self.assertEqual(f.read(), self.text,
                             'docs/API.md is stale; run `make gen-api`')

    def test_api_md_is_generated_from_a_clone_of_another_tacky_alone(self):
        S.configure(None)
        S.CLIENTS.clear()
        outs = generate.outputs(self.schema, None)
        self.assertEqual(outs.get(S.resolve(gen_docs.OUT)), self.text)

    def _section(self, heading):
        start = self.text.index('#### ' + heading + '\n') if not heading.startswith(
            ('Type ', 'Module ')) else self.text.index('### ' + heading + '\n')
        nxt = re.compile(r'^#{2,4} ', re.M).search(self.text, start + 1)
        return self.text[start:nxt.start() if nxt else len(self.text)]


class TypeScript(unittest.TestCase):
    """api.ts's object types are aliases, so a type used inside a method's
    arguments is assignable to the JSON a frame carries."""

    def setUp(self):
        self.text = gen_ts.generate(S.load())

    def test_every_object_type_is_a_type_alias(self):
        for tname, t in S.load()['types'].items():
            if t.get('fields'):
                self.assertIn('export type %s = {' % tname, self.text, tname)
                self.assertNotIn('export interface %s ' % tname, self.text, tname)

    def test_an_argument_type_is_emitted_as_an_alias(self):
        self.assertIn('export type MucHistory = {', self.text)
        self.assertIn('export type Mention = {', self.text)


class Answers(unittest.TestCase):
    """tcl_api's reply kind: a plain method answers only when it reads its
    caller's -command or -onerror; an iq's own -command is not an answer
    (bookmarks remove, roster request and seven more waited forever behind
    a heuristic that took it for one)."""

    BODY = """
    tackymethod macro {args} {
        return 1
    }

    method iqOnly {args} {
        $client iq request -type get -payload $p -command [mymethod OnResult]
    }

    method getdef {args} {
        $client iq request -payload $p \\
            -command [mymethod OnResult [dict getdef $args -command ""]]
    }

    method merged {args} {
        set opts [dict merge [dict create -command ""] $args]
        $client iq request -command [mymethod OnR [dict get $opts -command]]
    }

    method arrayed {args} {
        array set opts $args
        {*}$opts(-command) ""
    }

    method onerrorOnly {args} {
        $client iq request -command [mymethod OnR [dict getdef $args -onerror ""]]
    }

    method viaHelper {args} {
        $self Helper {*}$args
    }

    method Helper {args} {
        {*}[dict get $args -command] ""
    }

    method viaIqHelper {args} {
        $self IqHelper {*}$args
    }

    method IqHelper {args} {
        $client iq request -command [mymethod OnR]
    }
"""

    def setUp(self):
        self.t = tcl_api.TclType('taco_x', 'x.tcl', self.BODY)

    def answers(self, name):
        return self.t.methods[name]['answers']

    def test_a_tackymethod_answers(self):
        self.assertTrue(self.answers('macro'))

    def test_an_iqs_own_command_is_not_an_answer(self):
        self.assertFalse(self.answers('iqOnly'))

    def test_a_read_of_the_callers_command_is_an_answer(self):
        for name in ('getdef', 'merged', 'arrayed', 'onerrorOnly'):
            self.assertTrue(self.answers(name), name)

    def test_a_helper_answers_only_when_it_reads_the_command(self):
        self.assertTrue(self.answers('viaHelper'))
        self.assertFalse(self.answers('viaIqHelper'))

    def test_every_request_in_the_schema_answers_in_the_tcl(self):
        schema = S.load()
        verbs = tcl_api.TclTree(S.where('another-tacky')).verbs()
        silent = sorted('%s.%s' % key for key, info in verbs.items()
                        if not info['answers']
                        and schema['modules'].get(key[0], {}).get('methods', {})
                        .get(key[1], {}).get('kind') == 'request')
        self.assertEqual(silent, [])


if __name__ == '__main__':
    unittest.main()


class GenDoc(unittest.TestCase):
    """docs/DOC.md: the handbook names every module, every public method as a
    signature line and every event, in the order docs/DOC/order gives."""

    @classmethod
    def setUpClass(cls):
        cls.schema = S.load()
        cls.text = gen_doc.generate(cls.schema)

    def test_every_module_method_and_event_has_its_line(self):
        for mname, mod in self.schema['modules'].items():
            self.assertIn('\n## %s\n' % mname, self.text)
            for meth, m in mod.get('methods', {}).items():
                if m.get('internal'):
                    continue
                self.assertIn('\n    %s %s {' % (mname, meth), self.text, (mname, meth))
            for ev in mod.get('events', {}):
                self.assertIn('\n    %s <%s> {' % (mname, ev), self.text, (mname, ev))

    def test_a_request_shows_its_reply_and_a_notify_none(self):
        self.assertRegex(self.text, r'\n    account list \{enabled\?: bool\} +-> \[string\]\n')
        self.assertRegex(self.text, r'\n    account enable \{acc: jid\}\n')

    def test_a_named_type_is_spelled_out_once_where_first_used(self):
        self.assertEqual(self.text.count('\n    RosterItem = {'), 1)

    def test_the_order_file_comes_first_then_the_rest_by_name(self):
        heads = re.findall(r'^## ([a-z_]+)$', self.text, re.M)
        self.assertEqual(heads[:3], ['storage', 'account', 'register'])
        listed = [l.strip() for l in open(os.path.join(gen_doc.FRAGMENTS, 'order')).read().splitlines()
                  if l.strip() and not l.startswith('#')]
        rest = heads[len(listed):]
        self.assertEqual(rest, sorted(rest))

    def test_the_handbook_is_a_gen_api_output(self):
        self.assertIn(S.resolve(gen_doc.OUT), generate.outputs(self.schema, S.WORKSPACE, all_hosts=True))
