#!/usr/bin/env python3
"""Run the historical regression properties against local fixtures and print a replay command."""

import argparse
import fcntl
import json
import os
import random
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
from collections import Counter
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SWIFT_CASE = re.compile(r"Test Case '-\[([\w.]+) (test\w+)\]' (passed|failed|skipped) \(")


def run(command, log, env, cwd=ROOT):
    with log.open("a") as output:
        result = subprocess.run(command, cwd=cwd, env=env, stdout=output, stderr=subprocess.STDOUT)
    if result.returncode:
        lines = log.read_text(errors="replace").splitlines()
        failures = [line for line in lines if re.search(r"error:| failed |AssertionError|PI_STRESS_SEED=", line)]
        raise RuntimeError("\n".join((failures or lines)[-12:]) + f"\n{log}")


def require_all(expected, passed, label):
    inventory = Counter(expected)
    executions = Counter(passed)
    duplicates = sorted(test for test, count in inventory.items() if count != 1)
    if not inventory or inventory != executions or duplicates:
        raise RuntimeError(f"{label}: missing {sorted((inventory-executions).elements())}, "
                           f"unexpected {sorted((executions-inventory).elements())}, "
                           f"duplicated discovery entries {duplicates}")
    print(f"{label}: {sum(executions.values())} passed", flush=True)


def swift_passes(log):
    cases = SWIFT_CASE.findall(log.read_text(errors="replace"))
    unsuccessful = [f"{suite}/{method} {status}" for suite, method, status in cases if status != "passed"]
    if unsuccessful:
        raise RuntimeError(f"Swift tests did not all pass: {unsuccessful}; see {log}")
    return [f"{suite}/{method}" for suite, method, _ in cases]


def host(out, env):
    directory = ROOT / "apps/pi-adaptor"
    files = sorted(path.name for path in (directory / "test").glob("historical-*.test.ts"))
    if not files:
        raise RuntimeError("No historical Host test files found")
    base = ["pnpm", "exec", "vitest"]
    listing, report = out / "host-list.json", out / "host.json"
    run([*base, "list", *files, f"--json={listing}"], out / "host.log", env, directory)
    try:
        run([*base, "run", *files, "--reporter=json", f"--outputFile={report}"], out / "host.log", env, directory)
    except RuntimeError:
        if report.exists():
            for suite in json.loads(report.read_text())["testResults"]:
                for test in suite["assertionResults"]:
                    if test["status"] == "failed":
                        for message in test.get("failureMessages", []):
                            print(message, file=sys.stderr)
        raise
    expected = [(str(Path(test["file"]).resolve()), test["name"]) for test in json.loads(listing.read_text())]
    results = json.loads(report.read_text())
    passed = []
    for suite in results["testResults"]:
        file = str(Path(suite["name"]).resolve())
        for test in suite["assertionResults"]:
            name = " > ".join([*test["ancestorTitles"], test["title"]])
            if test["status"] != "passed":
                raise RuntimeError(f"Host test {file}/{name} reported {test['status']}")
            passed.append((file, name))
    require_all(expected, passed, "Host")


def kit(out, env):
    base = ["arch", "-arm64", "swift", "test", "--package-path", "apps/ios/PIiOSKit", "--disable-automatic-resolution"]
    log = out / "kit.log"
    run([*base, "--filter", "Historical"], log, env)
    listing = out / "kit-list.txt"
    run([*base, "list", "--skip-build"], listing, env)
    expected = [line for line in listing.read_text().splitlines()
                if re.fullmatch(r"PIiOS(?:Core|Net)Tests\.\w+/test\w+", line) and "Historical" in line]
    require_all(expected, swift_passes(log), "SwiftPM")


def simulator(out, env, udid):
    if not udid:
        query = subprocess.check_output(["arch", "-arm64", "xcrun", "simctl", "list", "devices", "available", "-j"], env=env)
        devices = [device for runtime, group in json.loads(query)["devices"].items()
                   if ".iOS-" in runtime for device in group if device.get("isAvailable", True)]
        if not devices:
            raise RuntimeError("No available iOS simulator. Install an iOS runtime or select a device with --simulator.")
        booted = [device for device in devices if device["state"] == "Booted"]
        udid = (booted or devices)[0]["udid"]
    print(f"Simulator: {udid}", flush=True)
    xcode = ["arch", "-arm64", "xcodebuild", "-project", "apps/ios/PI-IOS.xcodeproj", "-scheme", "PI-IOS",
             "-destination", f"platform=iOS Simulator,id={udid}", "-derivedDataPath", "apps/ios/build/DerivedData",
             "-clonedSourcePackagesDirPath", "apps/ios/build/DerivedData/SourcePackages",
             "-onlyUsePackageVersionsFromResolvedFile", "-parallel-testing-enabled", "NO"]
    log = out / "simulator.log"
    with open("/tmp/pi-ios-build.lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        run([*xcode, "build-for-testing"], log, env)
        listing = out / "simulator-list.json"
        run([*xcode, "-enumerate-tests", "-test-enumeration-style", "flat", "-test-enumeration-format", "json",
             "-test-enumeration-output-path", str(listing), "test-without-building"], log, env)
        discovered = json.loads(listing.read_text())
        if discovered.get("errors"):
            raise RuntimeError(f"Xcode discovery errors: {discovered['errors']}")
        selected = [test["identifier"].removesuffix("()") for group in discovered["values"] for test in group["enabledTests"]
                    if "/Historical" in test["identifier"]]
        if {test.split("/", 1)[0] for test in selected} != {"PI-IOSTests", "PI-IOSUITests"}:
            raise RuntimeError("Xcode must discover both historical App and UI properties")
        run([*xcode, *("-only-testing:" + name for name in selected), "-resultBundlePath", str(out / "simulator.xcresult"),
             "test-without-building"], log, env)
    expected = [name.replace("-", "_", 1).replace("/", ".", 1) for name in selected]
    require_all(expected, swift_passes(log), "Simulator")


def tooling(seed, cases, out):
    sys.dont_write_bytecode = True
    from runpy import run_path
    imports = run_path(str(ROOT / "scripts/check-ios-architecture.py"))["imports"]
    source = out / "ImportFixture.swift"
    for index in range(cases):
        generator = random.Random((seed << 32) | index)
        module = generator.choice(["PIiOSNet", "UIKit", "SwiftUI", "Foundation"])
        modifier = generator.choice(["", "@testable ", "public ", "@_implementationOnly "])
        noise = ["/* outer /* import UIKit */ import PIiOSNet */", '// import SwiftUI',
                 'let text = #"import UIKit"#', 'let block = """\nimport SwiftUI\n"""']
        generator.shuffle(noise)
        lines = list(noise)
        lines.insert(generator.randrange(len(lines) + 1), modifier + "import " + module)
        source.write_text("\n".join(lines) + "\n")
        actual = imports([source])
        if actual != {module}:
            raise RuntimeError(f"Import classification: seed={seed} trial={index} expected={module} actual={actual} {source}")
    print(f"Architecture scanner: {cases} cases passed", flush=True)

    fixture = out / "scanner-fixture"
    (fixture / "scripts").mkdir(parents=True)
    script = fixture / "scripts/check-secrets.sh"
    shutil.copyfile(ROOT / "scripts/check-secrets.sh", script)
    source = fixture / "sample.txt"
    for index in range(cases):
        generator = random.Random((seed << 32) | index)
        kind = generator.randrange(3)
        marker = ("s" + "k-", "pp" + "t2.", "pd" + "t2.")[kind]
        canary = marker + f"{generator.getrandbits(128):032x}"
        (fixture / ".git").write_text("gitdir: /Users/" + f"tester{index}/worktrees/local\n")
        line_number = generator.randint(1, 5)
        padding = "ordinary fixture line\n" * (line_number - 1)
        for marked in (False, True):
            source.write_text(padding + (canary if marked else "ordinary configuration") + "\n")
            result = subprocess.run(["bash", str(script)], cwd=fixture, capture_output=True, text=True)
            output = result.stdout + result.stderr
            identity = seed, index, marked
            if result.returncode != int(marked) or canary in output:
                raise RuntimeError(f"Credential scanner returned the wrong status or disclosed its fixture: {identity}")
            if marked and f"sample.txt:{line_number} (" not in output:
                raise RuntimeError(f"Credential scanner did not identify the expected source line: {identity}")
    print(f"Credential scanner: {cases} clean/marked fixture pairs passed", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=int, help="0..4294967295 (default: a fresh seed)")
    parser.add_argument("--cases", type=int, default=64, help="trials per Host, Core, Net and App rule")
    parser.add_argument("--ui-cases", type=int, default=2, help="steps per simulator UI rule")
    parser.add_argument("--install-cases", type=int, default=2, help="local installer trials per rule")
    parser.add_argument("--suite", choices=["all", "host", "kit", "simulator", "tooling"], default="all")
    parser.add_argument("--simulator", default=os.getenv("PI_SIM_UDID"), help="iOS simulator UDID (default: prefer a booted device)")
    args = parser.parse_args()
    seed = secrets.randbits(32) if args.seed is None else args.seed
    if not 0 <= seed <= 0xffffffff or any(not 1 <= n <= 10_000 for n in (args.cases, args.ui_cases, args.install_cases)):
        parser.error("seed must be in 0..4294967295 and case counts in 1..10000")
    out = Path(tempfile.mkdtemp(prefix="pi-history-stress-"))
    print(f"Results: {out}", flush=True)
    device_option = f" --simulator {args.simulator}" if args.simulator else ""
    print(f"Replay: python3 scripts/test-historical-regressions.py --seed {seed} --cases {args.cases} "
          f"--ui-cases {args.ui_cases} --install-cases {args.install_cases} --suite {args.suite}{device_option}", flush=True)
    settings = {"PI_STRESS_SEED": str(seed), "PI_STRESS_CASES": str(args.cases), "PI_STRESS_UI_CASES": str(args.ui_cases),
                "PI_STRESS_INSTALL_CASES": str(args.install_cases)}
    env = {**os.environ, "DEVELOPER_DIR": "/Applications/Xcode.app/Contents/Developer", **settings,
           **{"TEST_RUNNER_" + key: value for key, value in settings.items()}}
    if args.suite in ("all", "tooling"): tooling(seed, args.cases, out)
    if args.suite in ("all", "host"): host(out, env)
    if args.suite in ("all", "kit"): kit(out, env)
    if args.suite in ("all", "simulator"): simulator(out, env, args.simulator)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError) as error:
        sys.exit(str(error))
