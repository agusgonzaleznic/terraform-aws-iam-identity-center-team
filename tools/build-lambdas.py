#!/usr/bin/env python3
"""Builds one deployment zip per Lambda function into lambda/dist/.

    tools/build-lambdas.py            build every function
    tools/build-lambdas.py --lock     re-resolve dependency versions first
    tools/build-lambdas.py --check    rebuild elsewhere and compare with lambda/dist

Sources come from lambda/src/<function>/ (vendored from upstream, unmodified).
Third-party dependencies are pinned in tools/lambda-deps/:

    python-lock.json               every Python package used, with its version and
                                   the SHA-256 of the exact wheel
    <function>/package-lock.json   npm lock for each Node.js function with deps

Zips are byte-for-byte reproducible (sorted entries, fixed timestamps), so a
rebuild without source or lock changes leaves git clean.

--check is what CI runs. It compares the files inside each committed zip with a
fresh build, by name and SHA-256, so a zip that does not come from the sources
and the locks is caught even where a different zlib would compress differently.

Needs: python3 with pip, node with npm. Targets Lambda arm64, Python 3.13.
"""
import argparse
import hashlib
import json
import pathlib
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
SRC = ROOT / "lambda" / "src"
DIST = ROOT / "lambda" / "dist"
DEPS = ROOT / "tools" / "lambda-deps"
PYTHON_LOCK = DEPS / "python-lock.json"

PYTHON_VERSION = "3.13"
PLATFORM = "manylinux2014_aarch64"

# Import name -> PyPI distribution, for packages the Lambda Python runtime does not ship.
PYTHON_THIRD_PARTY = {
    "requests": "requests",
    "requests_aws_sign": "requests-aws-sign",
    "slack_sdk": "slack_sdk",
}
# Dependencies of the above that the Lambda Python runtime already has (boto3
# and what it needs). Left out of the lock and of the zips.
PYTHON_RUNTIME_PROVIDED = ("boto3", "botocore", "s3transfer", "jmespath", "python-dateutil", "six", "tzdata")
# node_modules content the functions never load at run time.
NODE_PRUNE_SUFFIXES = (".md", ".markdown", ".map", ".ts", ".tsbuildinfo", ".flow")


def run(cmd, cwd=None):
    subprocess.run(cmd, cwd=cwd, check=True, stdout=subprocess.DEVNULL)


def python_imports(index):
    found = set()
    for line in index.read_text().splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[0] in ("import", "from"):
            found.add(parts[1].split(".")[0].rstrip(","))
    return sorted(PYTHON_THIRD_PARTY[name] for name in found if name in PYTHON_THIRD_PARTY)


PIP_TARGET = [
    "--platform", PLATFORM, "--implementation", "cp", "--python-version", PYTHON_VERSION, "--only-binary=:all:",
]


def canonical(name):
    return name.lower().replace("_", "-").replace(".", "-")


def pip_install(target, top_level):
    """Installs the locked wheels of the given packages, refusing any whose hash differs."""
    lock = json.loads(PYTHON_LOCK.read_text())
    lines = sorted({line for dist in top_level for line in lock[dist]})
    with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False) as req:
        req.write("\n".join(lines) + "\n")
    try:
        run([
            sys.executable, "-m", "pip", "install", "--quiet", "--disable-pip-version-check",
            "--target", str(target), "--no-compile", "--no-deps", "--require-hashes", "-r", req.name, *PIP_TARGET,
        ])
    finally:
        pathlib.Path(req.name).unlink()


def lock_python():
    """Resolves each package with its dependencies and records version and wheel hash."""
    provided = {canonical(p) for p in PYTHON_RUNTIME_PROVIDED}
    lock = {}
    for dist in sorted(set(PYTHON_THIRD_PARTY.values())):
        with tempfile.TemporaryDirectory() as tmp:
            report = pathlib.Path(tmp) / "report.json"
            run([
                sys.executable, "-m", "pip", "install", "--quiet", "--disable-pip-version-check", "--dry-run",
                "--ignore-installed", "--target", tmp, "--report", str(report), dist, *PIP_TARGET,
            ])
            pins = []
            for item in json.loads(report.read_text())["install"]:
                name = item["metadata"]["name"]
                if canonical(name) in provided:
                    continue
                digest = item["download_info"]["archive_info"]["hashes"]["sha256"]
                pins.append(f"{name}=={item['metadata']['version']} --hash=sha256:{digest}")
        lock[dist] = sorted(pins, key=str.lower)
    PYTHON_LOCK.write_text(json.dumps(lock, indent=2) + "\n")


def lock_node(name):
    lock_dir = DEPS / name
    lock_dir.mkdir(parents=True, exist_ok=True)
    shutil.copy(SRC / name / "package.json", lock_dir / "package.json")
    run(["npm", "install", "--package-lock-only", "--ignore-scripts", "--no-audit", "--no-fund"], cwd=lock_dir)
    (lock_dir / "package.json").unlink()


def write_zip(staging, target):
    files = sorted(p for p in staging.rglob("*") if p.is_file())
    with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for path in files:
            info = zipfile.ZipInfo(path.relative_to(staging).as_posix(), date_time=(1980, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            zf.writestr(info, path.read_bytes())


def build(name, dist=DIST):
    src = SRC / name
    with tempfile.TemporaryDirectory() as tmp:
        staging = pathlib.Path(tmp)
        for f in src.iterdir():
            shutil.copy(f, staging / f.name)
        if (src / "index.py").exists():
            requirements = python_imports(src / "index.py")
            if requirements:
                pip_install(staging, requirements)
                junk = list(staging.rglob("__pycache__")) + list(staging.glob("bin"))
                for path in junk:
                    if path.is_dir():
                        shutil.rmtree(path)
                    else:
                        path.unlink(missing_ok=True)
                # RECORD and direct_url.json embed build-machine details.
                for meta in staging.glob("*.dist-info"):
                    for f in ("RECORD", "direct_url.json", "INSTALLER", "REQUESTED"):
                        (meta / f).unlink(missing_ok=True)
        elif json.loads((src / "package.json").read_text()).get("dependencies"):
            shutil.copy(DEPS / name / "package-lock.json", staging / "package-lock.json")
            run(["npm", "ci", "--omit=dev", "--ignore-scripts", "--no-audit", "--no-fund"], cwd=staging)
            (staging / "package-lock.json").unlink()
            (staging / "node_modules" / ".package-lock.json").unlink(missing_ok=True)
            for f in (staging / "node_modules").rglob("*"):
                if f.is_file() and f.name.endswith(NODE_PRUNE_SUFFIXES):
                    f.unlink()
        write_zip(staging, dist / f"{name}.zip")


def contents(zip_path):
    with zipfile.ZipFile(zip_path) as zf:
        return {info.filename: hashlib.sha256(zf.read(info)).hexdigest() for info in zf.infolist()}


def check(names):
    """Rebuilds every zip in a scratch folder and compares it, file by file, with lambda/dist."""
    problems = []
    committed = sorted(p.stem for p in DIST.glob("*.zip"))
    if committed != names:
        problems.append(f"lambda/dist holds {committed}, lambda/src holds {names}")
    with tempfile.TemporaryDirectory() as tmp:
        fresh = pathlib.Path(tmp)
        for name in names:
            if not (DIST / f"{name}.zip").exists():
                continue
            build(name, fresh)
            want, have = contents(fresh / f"{name}.zip"), contents(DIST / f"{name}.zip")
            for path in sorted(set(want) | set(have)):
                if want.get(path) != have.get(path):
                    state = "differs" if path in want and path in have else ("is missing" if path in want else "is extra")
                    problems.append(f"{name}.zip: {path} {state}")
    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        sys.exit(f"{len(problems)} difference(s): lambda/dist does not match lambda/src and the locks")
    print(f"{len(names)} zips match their sources and locks")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--lock", action="store_true", help="re-resolve dependency versions before building")
    parser.add_argument("--check", action="store_true", help="compare lambda/dist with a fresh build, change nothing")
    args = parser.parse_args()

    names = sorted(p.name for p in SRC.iterdir() if p.is_dir())
    node_with_deps = [
        n for n in names
        if (SRC / n / "package.json").exists() and json.loads((SRC / n / "package.json").read_text()).get("dependencies")
    ]
    if args.lock:
        lock_python()
        for name in node_with_deps:
            lock_node(name)

    if args.check:
        check(names)
        return

    shutil.rmtree(DIST, ignore_errors=True)
    DIST.mkdir(parents=True)
    for name in names:
        build(name)
        print(f"{name}: {(DIST / (name + '.zip')).stat().st_size} bytes")


if __name__ == "__main__":
    main()
