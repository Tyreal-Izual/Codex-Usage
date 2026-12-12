from __future__ import annotations

import io
import json
import sqlite3
from contextlib import closing, redirect_stdout
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

import codex_terminal as terminal
import codex_usage as codex
from usage_common import CollectionError


class SessionCacheTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        self.file = self.home / 'sessions/2026/10/05/test.jsonl'
        self.file.parent.mkdir(parents=True)
        codex._SESSION_CACHE.clear()

    def row(self, total):
        return json.dumps({'payload': {'model': 'example-model', 'cwd': '/example',
                          'info': {'total_token_usage': {'total_tokens': total}}}}) + '\n'

    def test_unchanged_files_are_read_once_and_final_cumulative_total_is_used(self):
        self.file.write_text(self.row(10) + self.row(25))
        with patch.object(codex, 'scan_session_file', wraps=codex.scan_session_file) as scan:
            first = codex.scan_sessions_metadata(self.home)
            second = codex.scan_sessions_metadata(self.home)
        self.assertEqual(scan.call_count, 1)
        self.assertEqual(first, second)
        self.assertEqual(first['final_token_totals_sum']['total_tokens'], 25)

    def test_append_truncate_replace_and_delete_invalidate_cache(self):
        for content, expected in [(self.row(10), 10), (self.row(10)+self.row(30), 30), (self.row(5), 5)]:
            self.file.write_text(content)
            self.assertEqual(codex.scan_sessions_metadata(self.home)['final_token_totals_sum']['total_tokens'], expected)
        replacement = self.file.with_suffix('.tmp')
        replacement.write_text(self.row(9))
        replacement.replace(self.file)
        self.assertEqual(codex.scan_sessions_metadata(self.home)['final_token_totals_sum']['total_tokens'], 9)
        self.file.unlink()
        result = codex.scan_sessions_metadata(self.home)
        self.assertEqual(result['session_files'], 0)
        self.assertFalse(codex._SESSION_CACHE)

    def test_bad_rows_and_nonfinite_tokens_do_not_discard_valid_history(self):
        self.file.write_text('not-json\n[]\n'+self.row(10)+'\n'+self.row(float('nan')))
        result = codex.scan_sessions_metadata(self.home)
        self.assertGreater(result['parse_or_read_errors'], 0)
        self.assertEqual(result['final_token_totals_sum']['total_tokens'], 10)
        # Non-finite values are never emitted as token totals.
        json.dumps(result, allow_nan=False)

    def test_in_place_rewrite_with_preserved_size_and_mtime_is_rescanned(self):
        self.file.write_text(self.row(25))
        before = self.file.stat()
        # Synthetic change times make this filesystem contract deterministic on all CI hosts.
        metadata = SimpleNamespace(st_mtime_ns=before.st_mtime_ns, st_size=before.st_size,
                                   st_ino=before.st_ino, st_ctime_ns=1)
        with patch.object(Path, 'stat', return_value=metadata):
            self.assertEqual(codex.cached_session_file(self.file)['final_usage']['total_tokens'], 25)
            self.file.write_text(self.row(26))
            metadata.st_ctime_ns = 2
            self.assertEqual(codex.cached_session_file(self.file)['final_usage']['total_tokens'], 26)

    def test_only_ranked_sessions_are_formatted_and_ties_keep_file_order(self):
        for name, total in [('a', 4), ('b', 9), ('c', 9), ('d', 9)]:
            self.file.with_name(name + '.jsonl').write_text(self.row(total))
        with patch.object(codex, 'short_path', wraps=codex.short_path) as format_path:
            result = codex.scan_sessions_metadata(self.home, top_n=2)
        self.assertEqual(format_path.call_count, 2)
        self.assertEqual(result['final_token_totals_sum']['total_tokens'], 31)
        self.assertEqual([Path(row['session_file']).name for row in result['top_sessions_by_total_tokens']],
                         ['b.jsonl', 'c.jsonl'])

    def test_session_date_is_relative_to_the_actual_session_root(self):
        home = self.home / 'sessions' / 'archive'
        log = home / 'sessions/2026/10/05/test.jsonl'
        log.parent.mkdir(parents=True)
        log.write_text(self.row(42))
        result = codex.scan_sessions_metadata(home)
        for key in ('daily_usage', 'top_sessions_by_total_tokens'):
            self.assertEqual(result[key][0]['date'], '2026-10-05')

    def test_sqlite_totals_include_hidden_models_and_support_legacy_columns(self):
        (self.home / 'sqlite').mkdir()
        with closing(sqlite3.connect(self.home / 'state_5.sqlite')) as db, db:
            db.execute('CREATE TABLE threads(model, tokens_used, created_at, updated_at)')
            db.executemany('INSERT INTO threads VALUES (?,?,?,?)',
                           [('b', 9, 3, 4), ('a', 9, 1, 10), ('a', None, 2, 3)])
        with closing(sqlite3.connect(self.home / 'sqlite/state_5.sqlite')) as db, db:
            db.execute('CREATE TABLE threads(id)')
            db.execute('INSERT INTO threads VALUES (1)')
        result = codex.sqlite_threads_summary(self.home, 1)
        selected = result['selected']
        self.assertEqual(selected['rows'], 3)
        self.assertEqual(selected['tokens_used_sum'], 18)
        self.assertEqual(selected['tokens_used_max'], 9)
        self.assertEqual(selected['created_at_min'], 1)
        self.assertEqual(selected['updated_at_unix_ms'], 10000)
        self.assertEqual(selected['by_model'], [{'model': 'a', 'threads': 2, 'tokens_used': 9}])
        self.assertEqual(result['all'][1]['rows'], 1)
        self.assertEqual(result['all'][1]['tokens_used_sum'], 0)

    def test_empty_home_has_empty_statistics(self):
        result = codex.collect_local_usage(self.home, 10)
        self.assertEqual(result['sessions']['session_files'], 0)
        self.assertEqual(result['sessions']['final_token_totals_sum'], {})

    def test_sqlite_query_failure_always_closes_the_connection(self):
        (self.home / 'state_5.sqlite').write_bytes(b'fixture')
        connection = Mock()
        connection.cursor.return_value.execute.side_effect = codex.sqlite3.DatabaseError('read failed')
        with patch.object(codex, 'connect_sqlite_readonly', return_value=connection):
            result = codex.sqlite_threads_summary(self.home, 10)
        connection.close.assert_called_once()
        self.assertIn('read failed', result['selected']['error'])

    def test_missing_home_raises_message_without_replacing_stderr(self):
        original = sys.stderr
        with self.assertRaisesRegex(CollectionError, 'Codex home not found'):
            codex.collect_local_usage(self.home / 'missing', 10)
        self.assertIs(sys.stderr, original)

    def test_export_output_directory_is_honoured(self):
        target = self.home / 'exports'
        with patch.object(codex, 'export_json', return_value={'ok': True}):
            result = codex.export_report('all', 'json', 10, 30, 7, output_dir=target)
        self.assertEqual(result.parent, target)
        self.assertEqual(json.loads(result.read_text()), {'ok': True})

    def test_cli_export_passes_output_option(self):
        args = codex.build_parser().parse_args(['export', '--output-dir', str(self.home)])
        with patch.object(codex, 'export_report', return_value=self.home / 'report.json') as export, patch('builtins.print'):
            args.func(args)
        self.assertEqual(export.call_args.kwargs['output_dir'], self.home)

    def test_cli_failure_retains_clean_exit_message(self):
        import os
        env = {**os.environ, 'CODEX_HOME': str(self.home / 'missing')}
        result = subprocess.run([sys.executable, '-B', str(Path(codex.__file__)), 'local-usage'],
                                env=env, text=True, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 1)
        self.assertIn('Codex home not found', result.stderr)
        self.assertNotIn('Traceback', result.stderr)


class TerminalTest(unittest.TestCase):
    def test_quick_summary_fetches_only_displayed_fields(self):
        with (patch.object(codex, 'load_auth', return_value=('fixture', 'account')),
              patch.object(codex, 'fetch_json', return_value={'ok': True, 'data': {}}) as fetch):
            result = codex.collect_quick_summary()
            self.assertEqual([call.args[0] for call in fetch.call_args_list],
                             ['/wham/rate-limit-reset-credits', '/wham/usage', '/wham/profiles/me'])
            self.assertEqual(result['online_usage']['network_calls_made'], 2)
            self.assertEqual(codex.collect_online_usage()['network_calls_made'], 4)

    def test_all_report_renderers_match_plain_text_exports(self):
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            local = codex.collect_local_usage(home, 10)
            online = {'endpoints': {key: {'ok': True, 'data': {}} for key in codex.ONLINE_ENDPOINTS}}
            resets = {'ok': True, 'retrieved_at_local': 'fixture', 'credits': [{'status': 'available'}]}
            reports = {'resets': resets, 'local-usage': local, 'online-usage': online,
                       'api-usage': {'usage': {'ok': True, 'rows': []}, 'costs': {'skipped': True}},
                       'all': {'reset_credits': resets, 'local_usage': local, 'online_usage': online}}
            for report, data in reports.items():
                with self.subTest(report=report), patch.object(codex, 'export_json', return_value=data) as collect:
                    with redirect_stdout(io.StringIO()) as output:
                        codex.main([report, '--no-colour'])
                    self.assertTrue(output.getvalue().strip())
                    self.assertNotIn('\x1b', output.getvalue())
                    path = codex.export_report(report, 'txt', 10, 30, 7, output_dir=home)
                    self.assertEqual(path.read_text(encoding='utf-8'), output.getvalue())
                    self.assertEqual(collect.call_count, 2)

    def test_menu_keeps_colour_selection_and_recovers_from_collection_errors(self):
        with (patch.object(codex, 'collect_quick_summary', return_value={}),
              patch.object(codex, 'export_json', side_effect=[CollectionError('offline'), {}]),
              patch.object(terminal, 'menu_read_choice', side_effect=['2', '3', 'q']),
              patch.object(terminal, 'after_report', return_value='menu'),
              patch.object(terminal, 'print_report') as render,
              patch.object(sys, 'stderr', new_callable=io.StringIO) as errors,
              redirect_stdout(io.StringIO())):
            codex.main(['menu', '--no-colour', '--days', '2'])
            self.assertIn('offline', errors.getvalue())
            self.assertEqual(render.call_args.args[0], 'local-usage')
            self.assertFalse(terminal.COLOR_ENABLED)

    def test_zero_expiry_window_and_nested_technical_field_limit(self):
        data = {'credits': [{'status': 'available', 'days_remaining': 0}]}
        self.assertEqual(terminal.reset_warnings(data, 0), [])
        self.assertEqual(len(terminal.reset_warnings(data, 1)), 1)
        fields = terminal.flatten_interesting({'nested': {'tokens': 1}, 'model': 'test'}, limit=1)
        self.assertEqual(fields, [('nested.tokens', '1')])

    def test_admin_paging_and_nested_redaction(self):
        pages = [
            {'ok': True, 'data': {'data': [1], 'next_page': 'cursor'}},
            {'ok': True, 'data': {'data': [2]}},
        ]
        with patch.object(codex, 'fetch_admin_json', side_effect=pages) as fetch:
            result = codex.fetch_admin_pages('/fixture', {}, 'fixture')
        self.assertEqual(fetch.call_args.args[1]['page'], 'cursor')
        self.assertEqual(result['pages_returned'], 2)
        self.assertEqual(result['data'], [1, 2])
        self.assertFalse(result['has_more'])
        value = {'rows': [{'user_id': 'abcdef1234567890uvwxyz', 'access_token': 'secret'}]}
        redacted = codex.redact_admin(value)['rows'][0]
        self.assertEqual(redacted['user_id'], 'abcdef…uvwxyz')
        self.assertEqual(redacted['access_token'], '[REDACTED]')
        self.assertEqual(codex.redact(value)['rows'][0]['access_token'], '[REDACTED]')

    def test_parser_preserves_command_specific_defaults_and_admin_filters(self):
        parser = codex.build_parser()
        self.assertEqual(parser.parse_args(['online-usage']).top, 30)
        self.assertEqual(parser.parse_args(['local-usage']).top, 10)
        with patch.object(codex, 'collect_api_usage', return_value={}) as collect, redirect_stdout(io.StringIO()):
            codex.main(['api-usage', '--json', '--days', '5', '--group-by', 'model',
                        '--group-by', 'batch', '--bucket-width', '1h', '--no-costs'])
        args = collect.call_args.args[0]
        self.assertEqual((args.days, args.bucket_width, args.no_costs, args.group_by), (5, '1h', True, ['model', 'batch']))
