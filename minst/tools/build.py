#!/usr/bin/env python3
"""Build the Minst CPU port from a checkout with the v4 data submodule."""

import argparse
import hashlib
import json
import os
import platform
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

PORT = Path(__file__).resolve().parents[1]
ROOT = PORT.parent
APPS = ("pbrt", "imgtool", "cyhair2pbrt", "nanovdb2pbrt", "plytool", "pspec", "rgb2spec_opt")
TESTS = ("pbrt_test", "imgtool_test")
TARGETS = ("linux-x86_64", "linux-aarch64", "windows-x86_64", "windows-aarch64", "macos-aarch64")
SAMPLES = {
    "pmj02.bin": ("pmj02tables.cpp", "pmj02bnSamples"),
    "bluenoise.bin": ("bluenoise.cpp", "BlueNoiseTextures"),
    "sobol.bin": ("sobolmatrices.cpp", "SobolMatrices32"),
    "vdc.bin": ("sobolmatrices.cpp", "VdCSobolMatrices"),
    "vdc_inv.bin": ("sobolmatrices.cpp", "VdCSobolMatricesInv"),
}


def native_target():
    system = {"Darwin": "macos", "Windows": "windows", "Linux": "linux"}.get(platform.system())
    machine = platform.machine().lower()
    arch = {"x86_64": "x86_64", "amd64": "x86_64", "arm64": "aarch64", "aarch64": "aarch64"}.get(machine)
    name = f"{system}-{arch}"
    if name not in TARGETS:
        raise SystemExit(f"Unsupported host {platform.system()} {platform.machine()}")
    return name


def tool(name, override=None):
    program = override or os.environ.get(name.upper()) or os.environ.get(name.upper() + "_BIN") or name
    location = shutil.which(program)
    if location is None:
        raise SystemExit(f"Missing executable {program}")
    return str(Path(location).resolve())


def run(command, cwd):
    subprocess.run(command, cwd=cwd, check=True)


def verify_file(path, digest):
    actual = hashlib.sha256(path.read_bytes()).hexdigest()
    if actual != digest:
        raise SystemExit(f"Unexpected bytes in {path.name}, expected {digest}, got {actual}")


def digests(directory):
    for line in (directory / "SHA256SUMS").read_text(encoding="utf-8").splitlines():
        if line.strip():
            digest, name = line.split()
            yield name, digest


def stage_tables(packer, assets, variants):
    assets.mkdir(parents=True, exist_ok=True)
    util = ROOT / "v4" / "src" / "pbrt" / "util"
    if not (util / "sobolmatrices.cpp").is_file():
        raise SystemExit("Run git submodule update --init v4 to obtain the integer sample tables.")
    for name, digest in digests(PORT / "tables"):
        if name in SAMPLES:
            filename, symbol = SAMPLES[name]
            source = util / filename
        else:
            if name.partition("_")[0] not in variants | {"common"}:
                continue
            source = PORT / "tables" / Path(name).with_suffix(".txt")
            symbol = "PackedBits"
        output = assets / name
        run([packer, source, symbol, output], assets)
        verify_file(output, digest)
    rgb = ROOT / "data" / "rgbspectrum"
    (assets / "rgbspectrum").mkdir(exist_ok=True)
    for name, digest in digests(rgb):
        verify_file(rgb / name, digest)
        shutil.copyfile(rgb / name, assets / "rgbspectrum" / name)


def entry_path(sources, variant, name):
    """Select the same staged module tree for builds and test instrumentation."""
    directory = ("test-" + variant) if name == "pbrt_test" else variant
    return sources / directory / (name + ".ms")


def stage_test_sources(sources, variant):
    """Compile module-local checks only into pbrt_test, in its own source tree."""
    tests = entry_path(sources, variant, "pbrt_test").parent
    shutil.copytree(sources / variant, tests)
    checks = PORT / "src" / "module_checks"
    for check in sorted(checks.rglob("*.ms")):
        module = tests / check.relative_to(checks)
        with module.open("r+b") as f:
            f.seek(0, os.SEEK_END)
            f.write(b"\n" + check.read_bytes())


def run_tests(program, directory):
    # The suites write image files and temporary scenes. Keep each run isolated.
    with tempfile.TemporaryDirectory(prefix="suite-", dir=directory) as tmp:
        cwd = Path(tmp)
        (cwd / "build" / "test_tmp").mkdir(parents=True)
        fixtures = cwd / "tests" / "data"
        shutil.copytree(ROOT / "ll" / "tests" / "data", fixtures)
        for name in ("dwaa-idct.exr", "dwaa-rgba.exr", "dwaa-tiled-layers.exr", "dwab-y.exr", "multipart.exr", "piz16.exr"):
            shutil.copyfile(ROOT / "cs" / "tests" / "Pbrt.Tests" / "Data" / name, fixtures / name)
        run([program], cwd)


class Build:
    def __init__(self, args):
        self.args = args
        self.host = native_target()
        self.target = args.target or self.host
        self.minst = tool("minst", args.minst)
        self.lml = tool("lml", args.lml)
        # Minst also launches lml for the table tests. Keep it on the same CLI.
        os.environ["LML_BIN"] = self.lml
        self.opt = shutil.which("opt")
        self.variant = "double" if args.double else "single"
        self.out = PORT / ("build-double" if args.double else "build")
        if args.target:
            self.out /= self.target
        self.work = self.out / "project"
        self.sources = self.work / "sources"
        self.work.mkdir(parents=True, exist_ok=True)

    def initialize(self):
        # Use the compiler's own entry points for the host and all cross targets.
        # The checkout contains no compiler output or native runtime sources.
        for staged in (self.sources, self.work / "runtime"):
            if staged.exists():
                shutil.rmtree(staged)
        with tempfile.TemporaryDirectory(dir=self.work) as tmp:
            project = Path(tmp) / "bootstrap"
            run([self.minst, "init", "bootstrap", project], self.work)
            shutil.copytree(project / "runtime", self.work / "runtime")
        for name in ("lml.json", "lml.lock"):
            shutil.copyfile(PORT / name, self.work / name)
        (self.work / "src").mkdir(exist_ok=True)
        run([self.lml, "install"], self.work)
        installed = json.loads((self.work / "lml.lock").read_text(encoding="utf-8"))
        if installed != json.loads((PORT / "lml.lock").read_text(encoding="utf-8")):
            raise SystemExit("lml install changed the resolved dependencies")

    def compile(self, source, name, host_tool=False):
        target = self.host if host_tool else self.target
        cpu = "generic" if host_tool else self.args.cpu
        if not cpu:
            cpu = "x86-64-v3" if target == "linux-x86_64" else "generic"
        if cpu == "generic" and target.endswith("-x86_64"):
            cpu = "x86-64"
        executable = name + (".exe" if target.startswith("windows-") else "")
        print(f"Building {name} for {target} ({cpu})", flush=True)
        ir = self.work / "src" / "app.ll"
        run([self.minst, "emit", source, "-o", ir], source.parent)
        if self.opt:
            run([self.opt, "-disable-output", "-passes=verify", ir], self.work)
        run([self.lml, "lint", "src/app.ll"], self.work)
        # lml verifies Zero-CRT when linking each executable.
        run([self.lml, "build", "--target", target, "--cpu", cpu,
             "--opt", self.args.opt, "-j", str(self.args.jobs), "-o", f"build/{executable}"], self.work)
        output = self.work / "build" / executable
        if host_tool:
            return output
        destination = self.out / executable
        staged = destination.with_name(destination.name + ".tmp")
        shutil.copy2(output, staged)
        staged.replace(destination)
        return destination

    def build(self):
        goals = set(self.args.goals or ["all"])
        tests = "all" in goals or "test" in goals
        everything = tests or bool(goals & {"check-zero-crt", "check"})
        names = [n for n in APPS + TESTS if everything or n in goals or ("apps" in goals and n in APPS)]
        if tests and self.target != self.host:
            raise SystemExit("Use check-zero-crt for cross builds. The unit suites need a native host.")
        if goals == {"tables"}:
            names = list(APPS + TESTS)
        if "check" in goals:
            run([self.minst, "fmt", "--check", "src", "tools/tables.ms"], PORT)
        self.initialize()
        # A project entry lets minst test use the port's locked dependencies
        # even on a host without a separate lml-std checkout.
        tables = self.work / "src" / "main.ms"
        shutil.copyfile(PORT / "tools" / "tables.ms", tables)
        if "check" in goals:
            run([self.minst, "test", "src/main.ms"], self.work)
        packer = self.compile(tables, "tables", host_tool=True)
        variants = {n: self.variant if n in ("pbrt", "pbrt_test") else "single" for n in names}
        stage_tables(packer, self.sources / "assets", set(variants.values()))
        for variant in sorted(set(variants.values())):
            shutil.copytree(PORT / "src" / variant, self.sources / variant)
            common = PORT / "src" / "common"
            if common.is_dir():
                shutil.copytree(common, self.sources / variant / "common")
        if "pbrt_test" in variants:
            stage_test_sources(self.sources, self.variant)
        if goals == {"tables"}:
            return
        for name, variant in variants.items():
            source = entry_path(self.sources, variant, name)
            if "check" in goals:
                run([self.minst, "lint", source], source.parent)
            if goals == {"check"}:
                continue
            executable = self.compile(source, name)
            if tests and name in TESTS:
                run_tests(executable, self.work)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("goals", nargs="*", metavar="GOAL",
                        help="all, apps, test, check, check-zero-crt, tables, or an executable name")
    parser.add_argument("--double", action="store_true", help="build the FP64 renderer and renderer tests")
    parser.add_argument("--minst")
    parser.add_argument("--lml")
    parser.add_argument("--target", choices=TARGETS)
    parser.add_argument("--cpu", default=os.environ.get("CPU"))
    parser.add_argument("--opt", choices=("O0", "O1", "O2", "O3", "Oz"), default="O3")
    parser.add_argument("-j", "--jobs", type=int, default=min(8, os.cpu_count() or 1))
    args = parser.parse_args()
    for goal in args.goals:
        if goal not in APPS + TESTS + ("all", "apps", "test", "check", "check-zero-crt", "tables"):
            parser.error(f"unknown goal {goal}")
    if args.jobs < 1:
        parser.error("jobs must be positive")
    if os.environ.get("LLVM_BIN"):
        llvm_bin = str(Path(os.environ["LLVM_BIN"]).resolve())
        os.environ["LLVM_BIN"] = llvm_bin
        os.environ["PATH"] = llvm_bin + os.pathsep + os.environ.get("PATH", "")
    Build(args).build()


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as exc:
        print(f"{exc.cmd[0]} failed (exit {exc.returncode})", file=sys.stderr)
        sys.exit(1)
