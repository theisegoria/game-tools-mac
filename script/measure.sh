#!/bin/bash
# Measures the built Release app in one run and prints a table: its size, the start of `gametools`, two material imports and the largest
# exports that need no training. Build it first with script/build.sh GameToolsApp build Release.
# Usage: script/measure.sh [--runs <number, 3 if left out>] [--quick] [path of the app]
#   --quick takes tiny pictures and ground. It only shows that this script works; its times mean nothing.
# It waits until no build runs, works in a temporary folder with a state folder of its own, and deletes both. It opens no window.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in -h|--help) sed -n '2,6s/^# *//p' "$0"; exit 0;; esac
if [ "${GT_LOCKED:-}" != 1 ]; then GT_LOCKED=1 exec script/locked.sh "$0" "$@"; fi
exec python3 - "$@" <<'P'
import argparse, os, pathlib, shutil, signal, statistics, subprocess, sys, tempfile, time

ask = argparse.ArgumentParser(prog="script/measure.sh")
ask.add_argument("--runs", type=int, default=3)
ask.add_argument("--quick", action="store_true")
ask.add_argument("app", nargs="?", default="build/DerivedData/Build/Products/Release/Game Tools.app")
ask = ask.parse_args()
app = pathlib.Path(ask.app).resolve(); helper = app / "Contents/MacOS/gametools"
if not helper.is_file(): sys.exit(f"Missing {helper}. Run script/build.sh GameToolsApp build Release first.")
if ask.runs < 1: sys.exit("--runs needs 1 or more.")
small, large, ground, mesh = (64, 128, 65, 65) if ask.quick else (2048, 4096, 2049, 1025)
signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))   # so that the temporary folder goes as well


def size(path): return sum(f.lstat().st_size for f in ([path] if path.is_file() else path.rglob("*")) if f.is_file())
def mb(count): return f"{count / 1e6:,.1f} MB"
def seconds(value): return f"{value * 1000:.0f} ms" if value < 1 else f"{value:.1f} s"


def run(*words):
    """Runs gametools once. Gives its time and the most memory it had."""
    with tempfile.TemporaryFile() as out:
        start = time.perf_counter()
        process = subprocess.Popen([helper, *map(str, words)], stdin=subprocess.DEVNULL, stdout=out, stderr=out, env=environment)
        _, status, used = os.wait4(process.pid, 0)
        spent = time.perf_counter() - start
        process.returncode = os.waitstatus_to_exitcode(status)
        if process.returncode:
            out.seek(0); sys.exit(f"gametools {' '.join(map(str, words))}: exit {process.returncode}\n{out.read(2000).decode(errors='replace')}")
    return spent, used.ru_maxrss


def row(what, times, memory, written=None):
    rows.append((what, seconds(statistics.median(times)), f"{seconds(min(times))} to {seconds(max(times))}", mb(memory), mb(written) if written else ""))


def exported(what, *words):
    times, memory = [], 0
    for _ in range(ask.runs):
        spent, most = run(*words, "--project", project); times.append(spent); memory = max(memory, most)
        written = size(project / "Exports"); shutil.rmtree(project / "Exports")
    row(what, times, memory, written); return written, what


rows, load = [], os.getloadavg()[0]
tell = lambda *command: subprocess.run(command, capture_output=True, text=True).stdout.strip()
with tempfile.TemporaryDirectory(prefix="gt-measure-") as folder:
    folder = pathlib.Path(folder)
    environment = {**os.environ, "GAMETOOLS_STATE_DIR": str(folder / "state")}
    first, memory = run("--version")
    row("gametools --version, the first time", [first], memory)
    runs = [run("--version") for _ in range(20)]
    row("gametools --version, 20 times", [t for t, _ in runs], max(m for _, m in runs))

    project = None
    for side in (small, large):
        picture = folder / f"bricks-{side}.png"
        subprocess.run(["sips", "-z", str(side), str(side), "Examples/bricks.png", "--out", str(picture)], check=True, stdout=subprocess.DEVNULL)
        times, memory = [], 0
        for _ in range(ask.runs):
            if project: shutil.rmtree(project)
            project = folder / "Project"; run("project", "init", project)
            spent, most = run("material", "import", picture, "--name", "Bricks", "--size", side, "--preset", "red-brick", "--project", project)
            times.append(spent); memory = max(memory, most)
        row(f"material.import, {side} pixels", times, memory, size(project / "Assets"))

    run("terrain", "create", "Ground", "--size", ground, "--project", project)
    exports = [
        exported(f"material.export, {large} pixels, glb", "material", "export", "Bricks", "--format", "glb"),
        exported(f"terrain.export, {ground} samples, mesh {mesh}, glb", "terrain", "export", "Ground", "--mesh", mesh, "--glb"),
        exported("project.export, generic, both of these", "project", "export", "--profile", "generic"),
    ]

print(f"{tell('sysctl', '-n', 'machdep.cpu.brand_string')}, macOS {tell('sw_vers', '-productVersion')}, commit {tell('git', 'rev-parse', '--short', 'HEAD')}, "
      f"app from {time.strftime('%Y-%m-%d %H:%M', time.localtime(helper.stat().st_mtime))}, load {load:.1f} at the start\n")
print(f"{'App':48}{mb(size(app)):>12}\n{'Helper, inside the app':48}{mb(size(helper)):>12}\n")
print(f"{'':48}{'Median':>12}  {'Range':22}{'Most memory':>12}{'Written':>12}")
for what, middle, spread, memory, written in rows: print(f"{what:48}{middle:>12}  {spread:22}{memory:>12}{written:>12}")
print(f"\nThe largest export was {max(exports)[1]}: {mb(max(exports)[0])}.")
newest = max(f.stat().st_mtime for f in pathlib.Path("Sources").rglob("*.swift"))
if newest > helper.stat().st_mtime: print("Careful: a source file is newer than the app. Build it again.")
if load > 3: print("Careful: the Mac was busy, so these times are too long.")
if ask.quick: print("Quick run: these times mean nothing.")
P
