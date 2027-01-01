#!/usr/bin/env python3
"""Run exactly one local test. Exit 77 for a skipped test, never for a missing one."""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / 'apps/ios'
XCODE = os.environ.get('DEVELOPER_DIR', '/Applications/Xcode.app/Contents/Developer')
CASE = re.compile(r"Test Case '-\[(?:\w+\.)?(\w+) (test\w+)\]' (passed|failed|skipped) \(")


def offline():
    # Do not forward the real-host opt-ins, including Xcode's forwarded variants.
    env = {k: v for k, v in os.environ.items() if not k.startswith(('PI_', 'TEST_RUNNER_PI_'))}
    for k in ('PI_SIM_UDID', 'PI_TEST_LOG', 'PI_TEST_RESULT'):
        if k in os.environ:
            env[k] = os.environ[k]
    env['DEVELOPER_DIR'] = XCODE
    return env


def outcome(statuses):
    if statuses == ['passed']:
        return 0
    if statuses in (['skipped'], ['pending']):
        print('SKIP: 1, passed: 0', file=sys.stderr)
        return 77
    sys.exit(f'Expected one matching result, got {statuses!r}')


def host(file, name, tmp):
    root = ROOT / 'apps/pi-adaptor'
    path = (root / file).resolve()
    if not path.is_relative_to(root / 'test') or not path.name.endswith('.test.ts') or not path.is_file():
        sys.exit('Expected test/<file>.test.ts relative to apps/pi-adaptor')
    if not name.strip():
        sys.exit('Missing test title')
    listing, report = tmp / 'cases.json', tmp / 'vitest.json'
    env = offline()
    subprocess.run(['pnpm', 'exec', 'vitest', 'list', str(path), f'--json={listing}'],
                   cwd=root, env=env, check=True)
    tests = json.loads(listing.read_text())
    matches = [test['name'] for test in tests if Path(test['file']).resolve() == path
               and (test['name'] == name or test['name'].endswith(' > ' + name))]
    if len(matches) != 1:
        sys.exit(f'Expected one Vitest case; found {len(matches)}. Use the full suite > title.')
    full = matches[0].replace(' > ', ' ')
    if sum(t['name'].replace(' > ', ' ').casefold() == full.casefold() for t in tests) != 1:
        sys.exit('Ambiguous Vitest full name')
    subprocess.run(['pnpm', 'test', str(path), '-t', '^' + re.escape(full) + '$',
                    '--reporter=default', '--reporter=json', f'--outputFile.json={report}'],
                   cwd=root, env=env, check=True)
    return host_outcome(json.loads(report.read_text())['testResults'], path, full)


def host_outcome(suites, path, full):
    selected = []
    for suite in suites:
        file = Path(suite['name']).resolve()
        for test in suite['assertionResults']:
            if file == path and test['fullName'] == full:
                selected.append(test['status'])
            elif test['status'] not in ('skipped', 'todo'):
                sys.exit('Unexpected Vitest selection')
    return outcome(selected)


def xctest(target, tmp):
    match = re.fullmatch(r'(?:(PI-IOS(?:UI)?Tests)/)?(\w+)/(test\w+)', target)
    if not match:
        sys.exit('Expected [PI-IOSTests/ or PI-IOSUITests/]Class/testMethod')
    bundle, suite, method = match.groups()
    env = offline()
    if bundle:
        env.setdefault('PI_TEST_RESULT', str(tmp / 'case.xcresult'))
        env.setdefault('PI_TEST_LOG', str(tmp / 'case.log'))
        cmd = ['bash', 'scripts/pi-test.sh', target]
    else:
        cmd = ['arch', '-arm64', 'swift', 'test', '--package-path', str(IOS / 'PIiOSKit'),
               '--disable-automatic-resolution', '--filter', rf'(?:^|\.){suite}/{method}$']
    proc = subprocess.run(cmd, cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          text=True, errors='replace')
    print(proc.stdout, end='')
    proc.check_returncode()
    results = CASE.findall(proc.stdout)
    if any((s, m) != (suite, method) for s, m, _ in results):
        sys.exit('Unexpected XCTest selection')
    return outcome([status for _, _, status in results])


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('target', help='state | Class/testMethod | PI-IOS[UI]Tests/Class/testMethod | test/file.test.ts')
    cli.add_argument('-t', help='literal Vitest title, required for Host')
    args = cli.parse_args()
    with tempfile.TemporaryDirectory(prefix='pi-one-') as tmp:
        work = Path(tmp)
        if args.t is not None:
            return host(args.target, args.t, work)
        if args.target != 'state':
            return xctest(args.target, work)
        binary = work / 'state'
        subprocess.run(['arch', '-arm64', 'swiftc', 'PI-IOS/Model/ProtectedFile.swift', 'PI-IOS/Model/StateFile.swift',
                        'tests/StateFileRegression.swift', '-o', binary], cwd=IOS, env=offline(), check=True)
        subprocess.run([binary], cwd=IOS, env=offline(), check=True)
        return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
