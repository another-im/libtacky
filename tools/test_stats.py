#!/usr/bin/env python3
"""Tests of tools/stats.py, on scratch trees and a scratch coverage run.

    python3 tools/test_stats.py [-v]

Standard library only, like the script. `make test-stats` runs it, and
`make test` runs that.
"""
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import stats  # noqa: E402


def write(root, path, text):
    full = os.path.join(root, path)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    with open(full, 'w') as f:
        f.write(text)


class Tree(unittest.TestCase):
    """A scratch git checkout with one file of each kind the count tells apart."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = self._tmp.name
        write(self.root, 'lib/taco/modules/x.tcl', '# a comment\n\nproc x {} {\n    return 1\n}\n')
        write(self.root, 'native/tacky-keyring/src/lib.rs',
              '//! the crate\npub fn f() -> u8 {\n    1\n}\n\n#[cfg(test)]\nmod tests {\n'
              '    #[test]\n    fn f_is_one() {\n        assert_eq!(super::f(), 1);\n    }\n}\n')
        write(self.root, 'native/tacky-keyring/tests/t.rs', '#[test]\nfn a_test() {}\n')
        write(self.root, 'ext/x/x.c', '/* a\n * block */\nint x(void) { return 0; } /* tail */\n// line\n')
        write(self.root, 'tests/taco/test_x.tcl', 'test x-one {x is one} -body { x } -result 1\ntest x-two {two} -body {} -result {}\n')
        write(self.root, 'native/tacky-core/include/tacky_ffi.h', '/* generated */\nint f(void);\n')
        write(self.root, 'native/tacky-media/third_party/big.c', 'int vendored;\n')
        write(self.root, 'README.md', 'prose\n')
        subprocess.run(['git', 'init', '-q', self.root], check=True)
        subprocess.run(['git', '-C', self.root, 'add', '-A'], check=True)

    def tearDown(self):
        self._tmp.cleanup()

    def test_code_comments_and_blanks_are_told_apart_per_language(self):
        parts = stats.count_loc(self.root)
        self.assertEqual(parts['lib/taco (the modules)'], dict(code=3, comment=1, tests=0, generated=0, files=1))
        self.assertEqual(parts['ext/ (the Tcl bindings)']['code'], 1)
        self.assertEqual(parts['ext/ (the Tcl bindings)']['comment'], 3)

    def test_a_rust_cfg_test_module_counts_as_tests_and_the_rest_as_code(self):
        r = stats.count_loc(self.root)['tacky-keyring (Rust)']
        self.assertEqual(r['code'], 3)
        self.assertEqual(r['comment'], 1)
        # The module's seven lines, #[cfg(test)] to its closing brace, and tests/t.rs's two.
        self.assertEqual(r['tests'], 9)

    def test_vendored_prose_and_generated_files_are_not_code(self):
        parts = stats.count_loc(self.root)
        self.assertEqual(parts['tacky-media (C, C++)']['files'], 0)
        self.assertEqual(parts['tacky-core (Rust)']['code'], 0)
        self.assertEqual(parts['tacky-core (Rust)']['generated'], 2)
        self.assertNotIn('README', stats.loc_markdown(self.root))

    def test_only_what_git_tracks_is_counted(self):
        write(self.root, 'lib/taco/modules/untracked.tcl', 'proc y {} {}\n')
        self.assertEqual(stats.count_loc(self.root)['lib/taco (the modules)']['code'], 3)

    def test_the_test_cases_are_counted_per_family(self):
        rows = {name: (files, cases) for name, files, cases in stats.count_tests(self.root)}
        self.assertEqual(rows['Tacky unit suites (tests/taco, tests/tcl)'], (1, 2))
        self.assertEqual(rows['Rust: tacky-keyring'], (2, 2))

    def test_the_readme_sections_are_rewritten_between_their_markers_and_nothing_else(self):
        readme = os.path.join(self.root, 'README.md')
        with open(readme, 'w') as f:
            f.write('# t\n\nbefore\n<!-- stats:loc -->\nold\n<!-- /stats:loc -->\nbetween\n'
                    '<!-- stats:tests -->\n<!-- /stats:tests -->\n'
                    '<!-- stats:coverage -->\nkept\n<!-- /stats:coverage -->\nafter\n')
        self.assertEqual(stats.readme(self.root, None, check=True), 1)
        self.assertEqual(stats.readme(self.root, None, check=False), 0)
        with open(readme) as f:
            text = f.read()
        self.assertIn('before\n<!-- stats:loc -->\n| part |', text)
        self.assertIn('<!-- /stats:loc -->\nbetween\n', text)
        self.assertIn('<!-- stats:coverage -->\nkept\n<!-- /stats:coverage -->\nafter\n', text)
        self.assertEqual(stats.readme(self.root, None, check=True), 0)

    def test_a_readme_without_a_section_is_left_as_it_is(self):
        with open(os.path.join(self.root, 'README.md'), 'w') as f:
            f.write('no markers\n')
        self.assertEqual(stats.readme(self.root, None, check=True), 0)
        with open(os.path.join(self.root, 'README.md')) as f:
            self.assertEqual(f.read(), 'no markers\n')


class Coverage(unittest.TestCase):
    """A scratch coverage run: one Rust file, one C file, two Tcl modules."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.cov = os.path.join(self._tmp.name, 'cov')
        self.root = os.path.join(self._tmp.name, 'root')
        os.makedirs(self.root)
        write(self.cov, 'rust/summary.json', json.dumps({'data': [{'files': [
            {'filename': os.path.join(self.root, 'native/tacky-keyring/src/keys.rs'),
             'summary': {'lines': {'covered': 9, 'count': 10}}}]}]}))
        write(self.cov, 'c/tackycore.gcov.txt',
              "File '/src/ext/tackycore/tackyxml.c'\nLines executed:50.00% of 40\n"
              "File '/usr/include/tcl9.0/tclDecls.h'\nLines executed:10.00% of 10\n")
        write(self.cov, 'tcl/test_a.tsv', 'taco/modules/a.tcl\t::a::one\t1\ntaco/modules/b.tcl\t::b::two\t0\n')
        write(self.cov, 'tcl/test_b.tsv', 'taco/modules/b.tcl\t::b::two\t1\ntaco/modules/b.tcl\t::b::three\t0\n')

    def tearDown(self):
        self._tmp.cleanup()

    def test_the_report_has_one_summary_row_per_language(self):
        text = stats.report(self.cov, self.root)
        self.assertIn('| Rust | 10 | 9 | 90.0 |', text)
        self.assertIn('| C | 40 | 20 | 50.0 |', text)
        self.assertIn('| Tcl (procedures) | 3 | 2 | 66.7 |', text)

    def test_a_procedure_counts_once_any_suite_called_it(self):
        self.assertEqual(stats.tcl_rows(self.cov), [('taco/modules/a.tcl', 1, 1), ('taco/modules/b.tcl', 1, 2)])

    def test_the_readme_section_lists_only_the_tcl_modules_below_full(self):
        text = stats.coverage_markdown(self.cov, self.root)
        self.assertIn('| taco/modules/b.tcl | 2 | 1 | 50.0 |', text)
        self.assertNotIn('| taco/modules/a.tcl |', text)
        self.assertIn('| C: binding: tackycore | 40 | 20 | 50.0 |', text)
        self.assertIn('| Rust: tacky-keyring | 10 | 9 | 90.0 |', text)

    def test_a_source_named_as_the_container_saw_it_is_still_its_crates(self):
        with open(os.path.join(self.cov, 'rust/summary.json'), 'w') as f:
            json.dump({'data': [{'files': [{'filename': '/src/libtacky/native/tacky-keyring/src/keys.rs',
                                            'summary': {'lines': {'covered': 1, 'count': 2}}}]}]}, f)
        crates, _ = stats.rust_rows(self.cov, self.root)
        self.assertIn(('tacky-keyring', 1, 2), crates)

    def test_tacky_medias_rows_are_named_by_their_place_in_it_grouped_and_counted(self):
        write(self.cov, 'c/media-tacky_media.gcov.txt',
              "File '/src/tacky-media/src/tacky_media.c'\nLines executed:100.00% of 4\n"
              "File '/src/tacky-media/tests/test_tacky_media.c'\nLines executed:90.00% of 10\n")
        write(self.cov, 'c/media-rtcma.gcov.txt',
              "File '/src/tacky-media/rtc-ma/src/engine.c'\nLines executed:50.00% of 2\n")
        rows = stats.c_rows(self.cov)
        self.assertIn(('media-tacky_media: native/tacky-media/src/tacky_media.c', 4, 4), rows)
        self.assertIn(('media-rtcma: native/tacky-media/rtc-ma/src/engine.c', 1, 2), rows)
        self.assertFalse([r for r in rows if 'tests/' in r[0]])
        self.assertEqual(stats.c_group('media-tacky_media', 'src/tacky_media.c'),
                         'tacky-media: libtackymedia (the C API)')
        per = stats.component_coverage(self.cov, self.root)
        self.assertEqual(per['`native/tacky-media/rtc-ma`']['C'], [1, 2])
        self.assertEqual(per['**total**']['C'], [25, 46])

    def test_the_coverage_command_writes_report_md(self):
        out = subprocess.run([sys.executable, os.path.join(HERE, 'stats.py'), 'coverage', self.cov, self.root],
                             check=True, capture_output=True, text=True).stdout
        with open(os.path.join(self.cov, 'REPORT.md')) as f:
            self.assertEqual(out, f.read())


STORE = '`lib/tackystorage`, `ext/sqlite3`'
PKGS = '`lib/xmpp`, `lib/tackydriver`'


class Components(unittest.TestCase):
    """A scratch checkout with a file where each attribution rule applies, and
    a scratch coverage run over some of them."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = os.path.join(self._tmp.name, 'root')
        self.cov = os.path.join(self._tmp.name, 'cov')
        files = {
            'lib/taco/modules/a.tcl': 'proc a {} {\n}\n',                       # 2 code
            'lib/tackystorage/tackystorage.tcl': 'proc s {} {}\n',              # 1
            'ext/sqlite3/p.c': 'int p;\n',                                     # 1
            'ext/sqlite3/tests/test_p.tcl': 'test p {} {} 1\n',                # 1 test
            'ext/tackycore/x.c': 'int x;\n// c\n',                              # 1
            'lib/xmpp/jid.tcl': 'proc l {} {}\n',                                # 1
            'native/tacky-keyring/src/lib.rs': 'fn f() {}\n#[cfg(test)]\nmod t {\n}\n',   # 1, 3 tests
            'tests/taco/test_a.tcl': 'test a {} {} 1\ntest b {} {} 1\n',       # 2 tests: lib/taco
            'tests/taco/mock_conn.tcl': 'proc m {} {}\n',                      # 1 test: lib/taco
            'tests/taco/test_tackywire.tcl': 'test w {} {} 1\n',               # tackywire
            'tests/tcl/test_tackystorage.tcl': 'test s {} {} 1\n',             # the store
            'tests/taco/test_jid.tcl': 'test l {} {} 1\n',                     # the packages
            'tests/taco/test_media_host.tcl': 'test h {} {} 1\n',              # tacky-media
            'tests/run.tcl': 'set x 1\n',                                      # the rest
            'tools/t.py': 'x = 1\n',                                           # the rest, code
        }
        for path, text in files.items():
            write(self.root, path, text)
        subprocess.run(['git', 'init', '-q', self.root], check=True)
        subprocess.run(['git', '-C', self.root, 'add', '-A'], check=True)
        write(self.cov, 'rust/summary.json', json.dumps({'data': [{'files': [
            {'filename': os.path.join(self.root, 'native/tacky-keyring/src/lib.rs'),
             'summary': {'lines': {'covered': 3, 'count': 4}}}]}]}))
        write(self.cov, 'c/sqlite3.gcov.txt', "File '/src/ext/sqlite3/p.c'\nLines executed:25.00% of 8\n")
        write(self.cov, 'c/tackycore.gcov.txt', "File '/src/ext/tackycore/x.c'\nLines executed:100.00% of 2\n")
        write(self.cov, 'tcl/test_a.tsv', 'taco/modules/a.tcl\t::a\t1\ntackystorage/tackystorage.tcl\t::s\t1\n'
              'tackystorage/tackystorage.tcl\t::t\t0\n')
        write(self.cov, 'RUN', 'date 2026-10-01\ncommit abc1234\n')

    def tearDown(self):
        self._tmp.cleanup()

    def test_a_suite_of_the_shared_tree_goes_by_its_name_and_the_rest_to_the_client(self):
        self.assertEqual(stats.component_of('tests/taco/test_a.tcl'), '`lib/taco`')
        self.assertEqual(stats.component_of('tests/taco/mock_conn.tcl'), '`lib/taco`')
        self.assertEqual(stats.component_of('tests/taco/test_tackywire.tcl'), '`lib/tackywire`')
        self.assertEqual(stats.component_of('tests/tcl/test_tackystorage.tcl'), STORE)
        self.assertEqual(stats.component_of('tests/taco/test_jid.tcl'), PKGS)
        self.assertEqual(stats.component_of('tests/taco/test_media_host.tcl'), '`lib/tackymedia`')
        self.assertEqual(stats.component_of('tests/run.tcl'), 'everything else')

    def test_a_components_own_tests_and_cfg_test_modules_count_as_its_tests(self):
        rows = stats.count_components(self.root)
        self.assertEqual((rows[STORE]['code'], rows[STORE]['tests']), (2, 2))
        self.assertEqual((rows['`native/tacky-keyring`']['code'], rows['`native/tacky-keyring`']['tests']), (1, 3))
        self.assertEqual((rows['`lib/taco`']['code'], rows['`lib/taco`']['tests']), (2, 3))
        self.assertEqual(rows['`ext/tackycore`, `ext/tackykeyring`, `ext/tackyomemo`']['code'], 1)
        self.assertEqual((rows['everything else']['code'], rows['everything else']['tests']), (1, 1))

    def test_the_architecture_totals_are_the_loc_totals_without_everything_else(self):
        parts = stats.count_loc(self.root)
        rows = stats.count_components(self.root)
        _, code, tests = stats.architecture(self.root, {}, None)
        rest = rows['everything else']
        self.assertEqual(code, sum(r['code'] for r in parts.values()) - rest['code'])
        self.assertEqual(tests, sum(r['tests'] for r in parts.values()) - rest['tests'])
        self.assertEqual((code, tests), (7, 11))

    def test_coverage_is_aggregated_per_component_and_language(self):
        per = stats.component_coverage(self.cov, self.root)
        self.assertEqual(per[STORE], {'Tcl': [1, 2], 'C': [2, 8]})
        self.assertEqual(stats.coverage_cell(per[STORE]), 'Tcl 50.0 % procs · C 25.0 % lines')
        self.assertEqual(stats.coverage_cell(per['`native/tacky-keyring`']), 'Rust 75.0 % lines')
        self.assertEqual(stats.coverage_cell(per['`native/tacky-core`']), '--')
        self.assertEqual(per['**total**'], {'Rust': [3, 4], 'C': [4, 10], 'Tcl': [2, 3]})

    def test_the_run_is_dated_by_its_stamp_or_else_by_its_inputs(self):
        self.assertEqual(stats.run_stamp(self.cov), 'on 2026-10-01 at commit `abc1234`')
        os.remove(os.path.join(self.cov, 'RUN'))
        self.assertRegex(stats.run_stamp(self.cov), r'^on \d{4}-\d\d-\d\d, commit not recorded$')

    def readme(self, text=None):
        path = os.path.join(self.root, 'README.md')
        if text is not None:
            with open(path, 'w') as f:
                f.write(text)
        with open(path) as f:
            return f.read()

    def test_the_last_coverage_is_kept_by_a_run_without_cov(self):
        self.readme('# t\n<!-- stats:architecture -->\n<!-- /stats:architecture -->\n'
                    '<!-- stats:summary -->\n<!-- /stats:summary -->\n')
        self.assertEqual(stats.readme(self.root, self.cov, check=False), 0)
        measured = self.readme()
        self.assertIn('| %s | Tcl, C | the store: SQLCipher through the `sqlite3` package | 2 | 2 | '
                      'Tcl 50.0 %% procs · C 25.0 %% lines |' % STORE, measured)
        self.assertRegex(measured, r'\| \*\*total\*\* \(without \*everything else\*\) \| [^|]*[1-9][^|]* \| \| \*\*7\*\* '
                                   r'\| \*\*11\*\* \| Tcl 66\.7 % procs · Rust 75\.0 % lines · C 40\.0 % lines \|')
        self.assertIn(', from the `make coverage-all` run on 2026-10-01 at commit `abc1234`.', measured)
        self.assertIn('7 lines of code and 11 lines of tests', measured)
        # make docs: no --cov, nothing changed, so nothing to write.
        self.assertEqual(stats.readme(self.root, None, check=True), 0)
        # The code grows: its count moves, the coverage stays the last run's.
        write(self.root, 'ext/sqlite3/q.c', 'int q;\n')
        subprocess.run(['git', '-C', self.root, 'add', '-A'], check=True)
        self.assertEqual(stats.readme(self.root, None, check=True), 1)
        self.assertEqual(stats.readme(self.root, None, check=False), 0)
        after = self.readme()
        self.assertIn('| 3 | 2 | Tcl 50.0 % procs · C 25.0 % lines |', after)
        self.assertIn('run on 2026-10-01 at commit `abc1234`.', after)
        self.assertEqual(after, measured.replace('| 2 | 2 | Tcl 50.0', '| 3 | 2 | Tcl 50.0')
                         .replace('C/C++ 2 ·', 'C/C++ 3 ·')
                         .replace('**7**', '**8**').replace('7 lines of code', '8 lines of code'))

    def test_a_readme_never_measured_says_so(self):
        self.readme('<!-- stats:architecture -->\n<!-- /stats:architecture -->\n'
                    '<!-- stats:summary -->\n<!-- /stats:summary -->\n')
        stats.readme(self.root, None, check=False)
        text = self.readme()
        self.assertIn('(no `make coverage-all` run is recorded yet).', text)
        self.assertIn('| `lib/taco` | Tcl 9 |', text)
        self.assertNotIn('Coverage:', text)
        self.assertEqual(stats.readme(self.root, None, check=True), 0)


if __name__ == '__main__':
    unittest.main()
