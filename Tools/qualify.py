#!/usr/bin/env python3
"""Qualification of the KVSQLite adapter with Swift 6.4.2 on Linux, macOS or an iOS simulator."""
import argparse
import datetime
import hashlib
import json
import os
import pathlib
import platform
import re
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
CONSUMER = ROOT / "Examples/KVSQLiteConsumerWitness"
TESTS = 18


def locked(package):
    """The versions and revisions in a package's lock file."""
    entries = json.loads((package / "Package.resolved").read_text())["pins"]
    return {e["identity"]: (e["state"].get("version"), e["state"]["revision"]) for e in entries}


# The committed lock files name the versions under test.
PINS = locked(ROOT)
CONSUMER_PINS = locked(CONSUMER)
FLAGS = ["-Xswiftc", "-strict-concurrency=complete", "-Xswiftc", "-strict-memory-safety",
         "-Xswiftc", "-Werror", "-Xswiftc", "StrictMemorySafety"]


def require(condition, reason):
    if not condition:
        raise RuntimeError(reason)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--lane", choices=["linux", "macos", "ios"], required=True)
    parser.add_argument("--output-dir", type=pathlib.Path, required=True)
    args = parser.parse_args()
    out = args.output_dir.resolve()
    out.mkdir(parents=True, exist_ok=True)
    swift = ["swift"] if args.lane == "linux" else ["xcrun", "swift"]
    report = {"format": "swift-kv-sqlite-v1", "lane": args.lane, "status": "HOLD", "steps": [], "tests": {},
              "recordedAtUTC": datetime.datetime.now(datetime.timezone.utc).isoformat(),
              "host": platform.platform(), "architecture": platform.machine(),
              "notAdmitted": ["physical iOS device execution", "minimum OS runtime unless observed",
                              "power-loss durability", "release"]}

    def run(label, command, cwd=ROOT, timeout=1800):
        proc = subprocess.run([str(x) for x in command], cwd=cwd, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=timeout)
        (out / (label + ".log")).write_bytes(proc.stdout)
        report["steps"].append({"name": label, "exitCode": proc.returncode,
                                "logSHA256": hashlib.sha256(proc.stdout).hexdigest()})
        text = proc.stdout.decode("utf-8", errors="replace")
        if proc.returncode:
            print(text[-6000:], file=sys.stderr)
        require(proc.returncode == 0, f"{label} exited {proc.returncode}")
        print("PASS", label, flush=True)
        return text

    def structured(label, command, key, cwd=ROOT):
        # Xcode can print package-resolution lines before the JSON object.
        log = run(label, command, cwd=cwd)
        found = []
        for match in re.finditer(r"(?m)^\{", log):
            try:
                value, _ = json.JSONDecoder().raw_decode(log, match.start())
            except ValueError:
                continue
            if any(k in value for k in key):
                found.append(value)
        require(len(found) == 1, f"{label}: expected one JSON object")
        return found[0]

    def lockfiles():
        for path, pins in ((ROOT, PINS), (CONSUMER, CONSUMER_PINS)):
            require(locked(path) == pins, f"the build changed the lock file: {path}")
        require(set(PINS) == {"swift-kv", "swift-json", "swift-sqlite"} and
                all(version for version, _ in PINS.values()), "a dependency isn't a released version")
        require(set(CONSUMER_PINS) == set(PINS) | {"swift-kv-json"} and
                all(CONSUMER_PINS[name] == pin for name, pin in PINS.items()),
                "the example uses other versions than the package")

    def checkouts(label, parent, pins=PINS):
        actual = {p.name.lower(): p for p in parent.iterdir() if p.is_dir()}
        require(set(actual) == set(pins), f"unexpected checkouts: {sorted(actual)}")
        for name, (_, revision) in pins.items():
            head = run(f"{label}-{name}", ["git", "-c", "safe.directory=*", "-C", actual[name], "rev-parse", "HEAD"])
            require(head.strip() == revision, f"{name} isn't at its pin")

    def tracked_changes(label):
        return run(label, ["git", "-c", "safe.directory=*", "status", "--porcelain", "--untracked-files=no"]).strip()

    def documentation():
        binaries = pathlib.Path(shutil.which("swiftc")).parent
        target = json.loads(run("target", ["swiftc", "-print-target-info"]))["target"]["triple"]
        scratch = out / "build"
        modules = run("module-path", [*swift, "build", "--package-path", ROOT, "--scratch-path", scratch,
                                      "--show-bin-path"]).strip().splitlines()[-1]
        includes = ["-I", modules]
        # SwiftPM generates the module maps of Swift-SQLite's C targets.
        maps = sorted((scratch / "out/Intermediates.noindex").glob("GeneratedModuleMaps-*/CSQLiteSwift*.modulemap"))
        require(maps, "no module maps for the C targets")
        for module_map in maps:
            includes += ["-Xcc", f"-fmodule-map-file={module_map}"]
        symbols = out / "symbols"
        symbols.mkdir(exist_ok=True)
        run("symbols", [binaries / "swift-symbolgraph-extract", "-module-name", "KVSQLite", *includes,
                        "-target", target, "-minimum-access-level", "public", "-skip-synthesized-members",
                        "-emit-extension-block-symbols", "-output-dir", symbols])
        found = [s for f in symbols.glob("*.symbols.json") for s in json.loads(f.read_text())["symbols"]]
        # Extension blocks are containers, not declarations.
        found = [s for s in found if s["kind"]["identifier"] != "swift.extension"]
        missing = ["/".join(s["pathComponents"]) for s in found if "location" in s and not s.get("docComment")]
        require(found and not missing, f"undocumented symbols: {missing}")
        report["publicSymbols"] = len(found)
        run("docc", [binaries / "docc", "convert", ROOT / "Sources/KVSQLite/KVSQLite.docc",
                     "--additional-symbol-graph-dir", symbols, "--output-dir", out / "KVSQLite.doccarchive",
                     "--fallback-display-name", "KVSQLite", "--fallback-bundle-identifier",
                     "org.swift-kv.KVSQLite", "--warnings-as-errors"])

        # The example in the README and in DocC is the same code, and it runs.
        fence = re.compile(r"^\x60{3}swift\n(.*?)^\x60{3}$", re.M | re.S)
        texts = [ROOT / "README.md", ROOT / "Sources/KVSQLite/KVSQLite.docc/KVSQLite.md"]
        examples = [fence.findall(path.read_text()) for path in texts]
        require(len(examples[0]) == 1 and examples[0] == examples[1], "the two examples differ")
        package = out / "example"
        (package / "Sources/Example").mkdir(parents=True, exist_ok=True)
        manifest = (CONSUMER / "Package.swift").read_text().replace("KVSQLiteConsumerWitness", "Example")
        manifest = manifest.replace('path: "../.."', f"path: {json.dumps(str(ROOT))}")
        (package / "Package.swift").write_text(manifest)
        (package / "Sources/Example/main.swift").write_text(
            "import JSON\nimport KV\nimport KVSQLite\nimport SQLiteSwift\n"
            "let path = CommandLine.arguments[1]\n" + examples[0][0] +
            'precondition(value == .present(.string("dark")))\nprint("PASS example")\n')
        database = out / "example.sqlite"
        for leftover in out.glob("example.sqlite*"):
            leftover.unlink()
        log = run("example", [*swift, "run", "--package-path", package, "--scratch-path", out / "consumer-build",
                              "-c", "release", *FLAGS, "Example", database])
        require("PASS example" in log, "the example didn't finish")

    try:
        report["sourceCommit"] = run("commit", ["git", "-c", "safe.directory=*", "rev-parse", "HEAD"]).strip()
        require(not tracked_changes("git-status"), "a clean checkout is required")
        report["swift"] = run("compiler", [*swift, "--version"]).strip()
        require(re.search(r"Swift version 6\.4\.2(?:\s|$)", report["swift"]), "Swift 6.4.2 isn't selected")
        if args.lane != "linux":
            require(platform.system() == "Darwin", "a Mac is required")
            report["xcode"] = run("xcode", ["xcodebuild", "-version"]).strip()
            report["macOS"] = run("macos-version", ["sw_vers"]).strip()
        lockfiles()
        report["status"] = "FAIL"
        if args.lane == "ios":
            sdk = run("sim-sdk", ["xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"]).strip()
            devices = structured("simulators", ["xcrun", "simctl", "list", "devices", "available", "-j"],
                                 ["devices"])["devices"]
            choices = []
            for runtime, entries in devices.items():
                match = re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-(\d+(?:-\d+)+)", runtime)
                version = match.group(1).split("-") if match else []
                if version[:2] == sdk.split(".")[:2]:
                    choices += [(version, d) for d in entries if d["name"].startswith("iPhone")]
            require(choices, "no iPhone simulator matches the SDK")
            version, device = choices[0]
            report["simulator"] = {"runtime": ".".join(version), "name": device["name"]}
            listing = structured("schemes", ["xcodebuild", "-list", "-json"], ["workspace", "project"], cwd=ROOT)
            schemes = listing.get("workspace", listing.get("project", {})).get("schemes", [])
            scheme = next((s for s in ("Swift-KV-SQLite-Package", "KVSQLite", "Swift-KV-SQLite") if s in schemes), None)
            require(scheme, f"no package scheme: {schemes}")
            common = ["xcodebuild", "-scheme", scheme, "-clonedSourcePackagesDirPath", out / "clones",
                      # The manifest makes memory-safety warnings errors for the adapter's own code.
                      "CODE_SIGNING_ALLOWED=NO", "SWIFT_STRICT_CONCURRENCY=complete"]
            for mode in ("Debug", "Release"):
                label = "simulator-" + mode.lower()
                bundle = out / (label + ".xcresult")
                run(label, common + ["-configuration", mode, "-destination",
                    "platform=iOS Simulator,id=" + device["udid"], "-derivedDataPath", out / "simulator-build",
                    "-resultBundlePath", bundle, "ENABLE_TESTABILITY=YES", "test"], cwd=ROOT)
                summary = structured(label + "-summary", ["xcrun", "xcresulttool", "get", "test-results", "summary",
                                     "--format", "json", "--path", bundle], ["totalTestCount"])
                report["tests"][label] = {k: summary.get(k) for k in
                                          ("totalTestCount", "passedTests", "failedTests", "skippedTests")}
                require(summary.get("passedTests") == summary.get("totalTestCount") and
                        summary.get("totalTestCount", 0) >= TESTS and summary.get("failedTests") == 0,
                        f"unexpected test summary: {report['tests'][label]}")
            run("device-release", common + ["-configuration", "Release", "-destination", "generic/platform=iOS",
                "-derivedDataPath", out / "device-build", "IPHONEOS_DEPLOYMENT_TARGET=18.0", "build"], cwd=ROOT)
            checkouts("adapter", out / "clones/checkouts")
        else:
            for mode in ("debug", "release"):
                log = run("tests-" + mode, [*swift, "test", "--package-path", ROOT, "--scratch-path",
                                            out / "build", "-c", mode, *FLAGS])
                counts = [int(n) for n in re.findall(r"Test run with (\d+) tests[^\n]*passed", log)]
                require(counts == [TESTS], f"unexpected tests: {counts}")
                report["tests"][mode] = TESTS
            checkouts("adapter", out / "build/checkouts")
            log = run("consumer", [*swift, "run", "--package-path", CONSUMER, "--scratch-path",
                                   out / "consumer-build", "-c", "release", *FLAGS, "KVSQLiteConsumerWitness"])
            require("PASS KVSQLiteConsumerWitness:" in log, "the consumer didn't finish")
            checkouts("consumer", out / "consumer-build/checkouts", CONSUMER_PINS)
            report["consumer"] = "PASS"
            if args.lane == "linux":
                documentation()
        lockfiles()
        require(not tracked_changes("git-status-after"), "tracked files changed")
        report["status"] = "PASS"
    except Exception as exc:
        report["reason"] = f"{type(exc).__name__}: {exc}"
        print(report["status"], report["reason"], file=sys.stderr)
    finally:
        (out / "qualification.json").write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    return 0 if report["status"] == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
