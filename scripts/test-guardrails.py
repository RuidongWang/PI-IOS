#!/usr/bin/env python3
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

SCRIPTS = Path(__file__).resolve().parent
ONE = runpy.run_path(str(SCRIPTS / 'pi-one.py'))
SELECT_SIMULATOR = runpy.run_path(str(SCRIPTS / 'pi_simulator.py'))['select_simulator']
VIOLATIONS = runpy.run_path(str(SCRIPTS / 'check-ios-architecture.py'))['violations']


class Guardrails(unittest.TestCase):
    def test_simulator_requires_an_available_iphone_16_pro(self):
        inventory = b'''{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-2":[
            {"deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro-Max",
             "state":"Booted","isAvailable":true,"udid":"other"},
            {"deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro",
             "state":"Shutdown","isAvailable":true,"udid":"selected"}]}}'''
        with patch('subprocess.check_output', return_value=inventory):
            self.assertEqual(SELECT_SIMULATOR({}), 'selected')
            self.assertEqual(SELECT_SIMULATOR({'PI_SIM_UDID': 'selected'}), 'selected')
            with self.assertRaises(SystemExit):
                SELECT_SIMULATOR({'PI_SIM_UDID': 'other'})
        with patch('subprocess.check_output', return_value=b'{"devices":{}}'):
            with self.assertRaises(SystemExit):
                SELECT_SIMULATOR({})

    def test_client_only_release_checks_the_declared_client_and_host_minimum(self):
        gate = runpy.run_path(str(SCRIPTS / 'check-host-release-consistency.py'))
        settings = '''buildSettings = {
            PRODUCT_BUNDLE_IDENTIFIER = "dev.piios.PI-IOS";
            MARKETING_VERSION = 0.1.5;
            CURRENT_PROJECT_VERSION = 26;
        };'''
        for client, minimum, valid in [('0.1.5', '0.1.4', True), ('0.1.5', '0.1.5', True),
                                       ('0.1.5', '0.1.10', False), ('0.1.6', '0.1.4', False),
                                       ('0.1.5', '', False)]:
            with self.subTest(client=client, minimum=minimum):
                gate['problems'].clear()
                gate['validate_app_bundle_version'](settings, client, minimum)
                self.assertEqual(not gate['problems'], valid, gate['problems'])

    def test_layers(self):
        for text in ('@testable import NIOCore', 'import class FoundationNetworking.URLSession',
                     'import Network', 'let x = URLSession.shared'):
            self.assertTrue(VIOLATIONS(text, True), text)
            self.assertFalse(VIOLATIONS(text, False), text)
        for text in ('import SwiftUI', 'import AppKit', 'let x = Foundation.Process()', 'Darwin.system(cmd)'):
            self.assertTrue(VIOLATIONS(text, False), text)
        self.assertFalse(VIOLATIONS('/* import Network */ let s = #"Process()"# // URLSession', True))

    def test_one(self):
        with patch.dict(os.environ, {'PI_SSH_HOST': 'fake', 'TEST_RUNNER_PI_IOS_RUN_LIVE': '1'}):
            env = ONE['offline']()
            self.assertNotIn('PI_SSH_HOST', env)
            self.assertNotIn('TEST_RUNNER_PI_IOS_RUN_LIVE', env)
        for target in ('', 'PI-IOSUITests', 'Foo/test.*', 'Foo/testA|testB', 'PI-IOSTests/Foo'):
            with self.assertRaises(SystemExit):
                ONE['xctest'](target, None)
        self.assertEqual(ONE['outcome'](['skipped']), 77)
        for statuses in ([], ['passed', 'passed'], ['failed']):
            with self.assertRaises(SystemExit):
                ONE['outcome'](statuses)

    def test_host_report_must_identify_the_selected_case(self):
        path = SCRIPTS / 'one.test.ts'
        selected = {'fullName': 'Suite target', 'status': 'passed'}
        filtered = {'fullName': 'Suite other', 'status': 'skipped'}

        def report(*cases, file=path):
            suites = [{'name': str(file), 'assertionResults': cases}]
            return ONE['host_outcome'](suites, path, selected['fullName'])

        self.assertEqual(report(filtered, selected), 0)
        self.assertEqual(report(filtered, dict(selected, status='skipped')), 77)
        other = dict(filtered, status='passed')
        for cases in [(filtered,), (other,), (selected, other), (selected, selected)]:
            with self.assertRaises(SystemExit):
                report(*cases)
        with self.assertRaises(SystemExit):
            report(selected, file=SCRIPTS / 'other.test.ts')

    def test_scope_requires_opt_in(self):
        for script, args in [('pi-test.sh', []), ('pi-test.sh', ['PI-IOSTests']),
                             ('pi-test.sh', ['PI-IOSUITests/SomeTests']), ('pi-verify-all.sh', [])]:
            with tempfile.TemporaryDirectory() as tmp:
                result = subprocess.run(['/bin/bash', SCRIPTS / script, *args], capture_output=True,
                                        env={'PATH': '/usr/bin:/bin', 'PI_VERIFY_REPORT': tmp + '/report'})
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertFalse((Path(tmp) / 'report').exists())

    def test_summary(self):
        with tempfile.TemporaryDirectory() as tmp:
            log = Path(tmp) / 'test.log'
            log.write_text("Test Suite 'PIiOSCoreTests.xctest' passed at 1\n Executed 3 tests, with 0 failures\n"
                           "Test Case '-[PIiOSNetTests.RealServerSmokeTests testHandshakeExecAndTunnelAgainstRealServer]' skipped (0s).\n"
                           "Test Suite 'PIiOSNetTests.xctest' passed at 2\n Executed 2 tests, with 1 test skipped and 0 failures\n"
                           "Test Suite 'All tests' passed at 2\n Executed 2 tests, with 1 test skipped and 0 failures\n")
            def summary():
                return subprocess.run(['bash', '-c', 'source "$1"; report_swiftpm "$2"; [[ ${#FAILED_STAGES[@]} == 0 ]]',
                                       'summary', SCRIPTS / 'pi-verify-all.sh', log], text=True, capture_output=True,
                                      env={**os.environ, 'PI_VERIFY_REPORT': str(Path(tmp) / 'report')})
            result = summary()
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('Executed=5 skipped=1 failures=0', result.stdout)
            log.write_text(log.read_text().replace('RealServerSmokeTests', 'Unexpected'))
            self.assertNotEqual(summary().returncode, 0)
            log.write_text('')
            self.assertNotEqual(summary().returncode, 0)

    def test_index(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
            env['DEVELOPER_DIR'] = ONE['XCODE']
            def run(*args):
                return subprocess.run(args, cwd=root, env=env, capture_output=True, text=True)
            run('git', 'init', '-q').check_returncode()
            (root / 'scripts').mkdir()
            scan = 'scripts/check-secrets.sh'
            shutil.copy(SCRIPTS / 'check-secrets.sh', root / scan)
            (root / '.env.example').write_text('OK=1')
            (root / 'scripts/.env.example').write_text('OK=1')
            run('git', 'add', '-f', '.').check_returncode()
            run('bash', scan, '--index').check_returncode()
            for path in ('AGENTS.md', 'docs/note.md', '.env', 'app/.env.local', 'test/Fixtures/example',
                         '.claude/settings.local.json', 'notes/scratch.local.md', 'providers.seed.json',
                         'session-cache.sqlite', 'app/session-cache.sqlite-wal', 'app/session-cache.sqlite-shm',
                         'app/session-cache.sqlite-journal'):
                canary = 's' + 'k-' + 'q' * 32
                file = root / path
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_bytes(canary.encode() if 'Fixtures' in path else b'local\0only')
                run('git', 'add', '-f', path).check_returncode()
                file.write_text('clean')
                found = run('bash', scan, '--index')
                self.assertEqual(found.returncode, 1, f'{path}: {found.stderr}')
                self.assertNotIn(canary, found.stdout + found.stderr)
                self.assertIn(path, found.stdout + found.stderr)
                run('git', 'rm', '-qf', '--cached', path).check_returncode()


if __name__ == '__main__':
    unittest.main()
