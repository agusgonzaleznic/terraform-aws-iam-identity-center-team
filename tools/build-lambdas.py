#!/usr/bin/env python3
"""Builds one deployment zip per Lambda function into lambda/dist/.

    tools/build-lambdas.py            build every function
    tools/build-lambdas.py --lock     re-resolve dependency versions first

Sources come from lambda/src/<function>/ (vendored from upstream, unmodified).
Third-party dependencies are pinned in tools/lambda-deps/:

    python-requirements.txt        exact versions for every Python package used
    <function>/package-lock.json   npm lock for each Node.js function with deps

Zips are byte-for-byte reproducible (sorted entries, fixed timestamps), so a
rebuild without source or lock changes leaves git clean.

Needs: python3 with pip, node with npm. Targets Lambda arm64, Python 3.13.
"""
import argparse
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
REQUIREMENTS = DEPS / "python-requirements.txt"

PYTHON_VERSION = "3.13"
PLATFORM = "manylinux2014_aarch64"

# Import name -> PyPI distribution, for packages the Lambda Python runtime does not ship.
PYTHON_THIRD_PARTY = {
    "requests": "requests",
    "requests_aws_sign": "requests-aws-sign",
    "slack_sdk": "slack_sdk",
}
# Installed as dependencies of the above, but already part of the Lambda Python
# runtime (boto3 and what it needs). Left out of the zips.
PYTHON_RUNTIME_PROVIDED = ("boto3", "botocore", "s3transfer", "jmespath", "dateutil", "python_dateutil", "six", "tzdata")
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


def pip_install(target, requirements, constrained):
    cmd = [
        sys.executable, "-m", "pip", "install", "--quiet", "--disable-pip-version-check",
        "--target", str(target), "--platform", PLATFORM, "--implementation", "cp",
        "--python-version", PYTHON_VERSION, "--only-binary=:all:", "--no-compile",
    ]
    if constrained:
        cmd += ["--constraint", str(REQUIREMENTS)]
    run(cmd + list(requirements))


def lock_python():
    wanted = sorted(set(PYTHON_THIRD_PARTY.values()))
    with tempfile.TemporaryDirectory() as tmp:
        pip_install(tmp, wanted, constrained=False)
        pins = []
        for meta in sorted(pathlib.Path(tmp).glob("*.dist-info/METADATA")):
            fields = dict(
                line.split(": ", 1) for line in meta.read_text().splitlines() if line.startswith(("Name: ", "Version: "))
            )
            pins.append(f"{fields['Name']}=={fields['Version']}")
    header = "# Pinned by tools/build-lambdas.py --lock. Do not edit by hand.\n"
    REQUIREMENTS.write_text(header + "\n".join(sorted(pins, key=str.lower)) + "\n")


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


def build(name):
    src = SRC / name
    with tempfile.TemporaryDirectory() as tmp:
        staging = pathlib.Path(tmp)
        for f in src.iterdir():
            shutil.copy(f, staging / f.name)
        if (src / "index.py").exists():
            requirements = python_imports(src / "index.py")
            if requirements:
                pip_install(staging, requirements, constrained=True)
                junk = list(staging.rglob("__pycache__")) + list(staging.glob("bin"))
                for provided in PYTHON_RUNTIME_PROVIDED:
                    junk += [staging / provided, *staging.glob(f"{provided}-*.dist-info")]
                    junk += [staging / f"{provided}.py"]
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
        write_zip(staging, DIST / f"{name}.zip")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--lock", action="store_true", help="re-resolve dependency versions before building")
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

    shutil.rmtree(DIST, ignore_errors=True)
    DIST.mkdir(parents=True)
    for name in names:
        build(name)
        print(f"{name}: {(DIST / (name + '.zip')).stat().st_size} bytes")


if __name__ == "__main__":
    main()
