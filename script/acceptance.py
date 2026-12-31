#!/usr/bin/env python3
"""Checks the built `gametools` program and its MCP server from outside, as a shell or an agent would use them.

    script/acceptance.py <path of gametools> [--samples <folder that holds the tool repositories>] [--only <word>] [--keep]

The program needs the *.bundle folders, Runtime and MotionRuntime beside it, as the build puts them. A copy of all that is
tested, so a build that runs meanwhile changes nothing. A program inside an app is tested where it is.
It works in a new temporary folder, which it deletes at the end, and points the program's state folder and game link there as well.
It never approves a job, trains, bakes, makes a sound or opens a window. One line per check; exit code 1 when one fails.
"""
import argparse, atexit, hashlib, json, os, re, shutil, stat, struct, subprocess, sys, tempfile, threading, time, traceback, unicodedata, zlib
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
TRAINING = " Starts a GPU job"
ONLY_A_PERSON = "Only a person may run it"
OLD, NEW = "2025-06-18", "2026-07-28"
TASKS = "io.modelcontextprotocol/tasks"
META = "io.modelcontextprotocol/"
LIMIT = 30.0      # seconds, for one MCP call


class Failed(Exception): pass
class Skipped(Exception): pass


def need(true, text):
    if not true: raise Failed(text)


# MARK: Files

def digest(path):
    """The program's own rule: a file's SHA-256; for a folder, the sorted relative paths and hashes of its files."""
    path = Path(path)
    if path.is_file(): return hashlib.sha256(path.read_bytes()).hexdigest()
    rows = []
    for folder, _, names in os.walk(path):
        for name in names:
            if name == ".DS_Store": continue
            file = Path(folder) / name
            rows.append((unicodedata.normalize("NFC", str(file.relative_to(path))).encode(), hashlib.sha256(file.read_bytes()).hexdigest()))
    whole = hashlib.sha256()
    for name, value in sorted(rows): whole.update(name + b"\0" + value.encode() + b"\0")
    return whole.hexdigest()


def snapshot(root, hidden=False):
    """Every file with its hash. Without `hidden`, the project's own .gametools folder is left out."""
    found = {}
    for folder, folders, names in os.walk(root):
        if not hidden and ".gametools" in folders: folders.remove(".gametools")
        for name in names:
            file = Path(folder) / name
            found[str(file.relative_to(root))] = "link" if file.is_symlink() else hashlib.sha256(file.read_bytes()).hexdigest()
    return found


def picture(path, side=64):
    rows = b"".join(b"\0" + bytes(v for x in range(side) for v in ((x * 7 + y * 3) % 256, (x ^ y) % 256, (y * 5) % 256)) for y in range(side))
    def part(kind, data): return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + part(b"IHDR", struct.pack(">IIBBBBB", side, side, 8, 2, 0, 0, 0)) + part(b"IDAT", zlib.compress(rows)) + part(b"IEND", b""))


# MARK: The command line

class Answer:
    def __init__(self, line, code, out, err, seconds):
        self.line, self.code, self.out, self.err, self.seconds = line, code, out, err, seconds
        self.body = None
    ok = property(lambda s: s.body["ok"])
    result = property(lambda s: s.body.get("result") or {})
    outputs = property(lambda s: s.body.get("outputs") or [])
    error = property(lambda s: (s.body.get("error") or {}).get("code"))
    def __str__(self): return f"`gametools {self.line}` gave exit {self.code}: {(self.out or self.err).strip()[:300]}"


class Program:
    def __init__(self, path, box):
        self.path, self.box, self.ran = str(path), box, set()
        self.env = {k: v for k, v in os.environ.items() if k != "CLAUDE_PROJECT_DIR"}
        # The home override only catches writes that ignore the state folder; one check looks there.
        self.env |= {"GAMETOOLS_STATE_DIR": str(box / "state"), "CFFIXED_USER_HOME": str(box / "home"), "STUDIO_LINK_ROOT": str(box / "link")}

    def start(self, args, cwd=None, **more):
        return subprocess.Popen([self.path, *map(str, args)], cwd=cwd or self.box, env=self.env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, **more)

    def finish(self, process, args, began, timeout=60):
        line = " ".join(map(str, args))
        try: out, err = process.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            process.kill(); process.communicate()
            raise Failed(f"`gametools {line}` hung: no answer after {timeout} s")
        a = Answer(line, process.returncode, out.decode("utf-8", "replace"), err.decode("utf-8", "replace"), time.monotonic() - began)
        need(a.code >= 0, f"`gametools {line}` crashed with signal {-a.code}: {a.err[-300:]}")
        return a

    def plain(self, *args, cwd=None):
        began = time.monotonic()
        return self.finish(self.start(args, cwd), args, began)

    def read(self, a, project=None):
        """Checks the one answer shape, the exit code and the bytes of every file it names."""
        try: a.body = json.loads(a.out)
        except ValueError: raise Failed(f"the answer is not JSON: {a}")
        need(a.out.count("\n") == 1, f"the answer is not one line: {a}")
        check_answer(a.body, a)
        need((a.code == 0) == a.ok and a.code in (0, 1, 64), f"the exit code doesn't fit: {a}")
        if a.ok and project: check_outputs(a.body, project, a)
        if a.ok: self.ran.add(a.body["command"])
        return a

    def __call__(self, *args, project=None, cwd=None):
        full = [*args, *(["--project", project] if project else []), "--json"]
        began = time.monotonic()
        return self.read(self.finish(self.start(full, cwd), full, began), project)

    def good(self, *args, **more):
        a = self(*args, **more)
        need(a.ok, f"it should work: {a}")
        return a

    def bad(self, code, *args, exit=None, **more):
        a = self(*args, **more)
        need(not a.ok, f"it should be refused: {a}")
        need(a.error == code if isinstance(code, str) else a.error in code, f"expected the error {code}: {a}")
        need(exit is None or a.code == exit, f"expected exit {exit}: {a}")
        return a

    def together(self, project, *lines):
        """Starts all lines at once and waits for all."""
        lines = [[*l, "--project", project, "--json"] for l in lines]
        began = time.monotonic()
        started = [(self.start(l), l) for l in lines]
        return [self.read(self.finish(p, l, began)) for p, l in started]

    def project(self, name):
        self.good("project", "init", self.box / name)
        return self.box / name


def check_answer(body, where):
    need(isinstance(body, dict) and isinstance(body.get("ok"), bool), f"no \"ok\" in the answer: {where}")
    need({"command", "result", "outputs", "warnings"} <= set(body), f"parts of the answer are missing: {where}")
    if not body["ok"]:
        e = body.get("error") or {}
        need(re.fullmatch(r"[a-z]+\.[A-Za-z]+", e.get("code", "")), f"no stable error code: {where}")
        need(len(e.get("message", "")) > 8, f"no clear message: {where}")
        need(not re.search(r"Error Domain|NSError|Optional\(|\(null\)", e["message"]), f"the message shows inner workings: {where}")


def check_outputs(body, project, where):
    for f in body["outputs"]:
        file = Path(project) / f["path"]
        need(file.exists(), f"it reported {f['path']}, which is not there: {where}")
        need(digest(file) == f["sha256"], f"{f['path']} is not what it reported: {where}")


# MARK: MCP

class Server:
    slowest = (0.0, "")

    def __init__(self, tool, project, *options, version=OLD, tasks=False):
        self.project, self.version, self.tasks, self.count = project, version, tasks, 0
        self.answers, self.stray, self.notices, self.ready = {}, [], [], threading.Condition()
        args = ["mcp", "--project", str(project), *map(str, options)]
        self.process = subprocess.Popen([tool.path, *args], cwd=tool.box, env=tool.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.errors = []
        threading.Thread(target=self.listen, daemon=True).start()
        threading.Thread(target=lambda: self.errors.append(self.process.stderr.read()), daemon=True).start()
        self.tool, self.closed = tool, False
        if version == OLD:
            hello = self.ask("initialize", {"protocolVersion": OLD, "capabilities": {}, "clientInfo": {"name": "acceptance", "version": "1"}})
            need(hello["result"]["protocolVersion"] == OLD, f"wrong version in the handshake: {hello}")
            self.write({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def __enter__(self): return self
    def __exit__(self, *_):
        if self.process.poll() is None:
            self.process.kill()
        self.process.wait()

    def listen(self):
        for line in self.process.stdout:
            with self.ready:
                try:
                    m = json.loads(line)
                    if not isinstance(m, dict) or m.get("jsonrpc") != "2.0": raise ValueError
                    if "id" in m: self.answers.setdefault(json.dumps(m["id"]), []).append(m)
                    else: self.notices.append(m)
                except ValueError: self.stray.append(line[:200])
                self.ready.notify_all()
        with self.ready:
            self.closed = True
            self.ready.notify_all()

    def raw(self, data):
        self.process.stdin.write(data); self.process.stdin.flush()
    def write(self, message): self.raw(json.dumps(message).encode() + b"\n")

    def wait(self, id, what="a request", timeout=LIMIT + 5):
        key, end = json.dumps(id), time.monotonic() + timeout
        with self.ready:
            while not self.answers.get(key):
                need(not self.closed, f"the server stopped before it answered {what} (exit {self.process.poll()})")
                need(self.ready.wait(max(0, end - time.monotonic())) or self.answers.get(key), f"no answer to {what} after {timeout} s")
            return self.answers[key].pop(0)

    def meta(self, version=None, tasks=None):
        tasks = self.tasks if tasks is None else tasks
        return {META + "protocolVersion": version or self.version, META + "clientInfo": {"name": "acceptance", "version": "1"},
                META + "clientCapabilities": {"extensions": {TASKS: {}}} if tasks else {}}

    def send(self, method, params=None):
        self.count += 1
        params = dict(params or {})
        if self.version == NEW: params.setdefault("_meta", self.meta())
        self.write({"jsonrpc": "2.0", "id": self.count, "method": method, "params": params})
        return self.count

    def ask(self, method, params=None):
        began = time.monotonic()
        what = f"{method} {json.dumps(params or {})[:120]}"
        m = self.wait(self.send(method, params), what)
        Server.slowest = max(Server.slowest, (time.monotonic() - began, what))
        return m

    @staticmethod
    def body(message):
        need("result" in message, f"a protocol error came instead of an answer: {json.dumps(message)[:300]}")
        r = message["result"]
        text = json.loads(r["content"][0]["text"])
        need(text == r["structuredContent"], "the text and the structured answer differ")
        need(r["isError"] == (not text["ok"]), "isError doesn't fit the answer")
        check_answer(text, json.dumps(text)[:300])
        return text

    def wrap(self, command, fields, write, dry=False):
        """The server lists four tools when it offers more than 40 commands. This server always does here."""
        values = {"command": command, "input": {k: str(v) if isinstance(v, Path) else v for k, v in fields.items()}}
        if dry: values["dryRun"] = True
        return {"name": "run_write" if write else "run_read", "arguments": values}

    def run(self, command, write=True, dry=False, **fields):
        b = self.body(self.ask("tools/call", self.wrap(command, fields, write, dry)))
        if b["ok"] and not dry: check_outputs(b, self.project, json.dumps(b)[:200])
        return b

    def good(self, command, **more):
        b = self.run(command, **more)
        need(b["ok"], f"{command} over MCP should work: {json.dumps(b)[:300]}")
        return b

    def bad(self, code, command, **more):
        b = self.run(command, **more)
        need(not b["ok"], f"{command} {more} over MCP should be refused: {json.dumps(b)[:300]}")
        need(b["error"]["code"] == code if isinstance(code, str) else b["error"]["code"] in code, f"{command} {more}: expected {code}, got {json.dumps(b['error'])}")
        return b

    def close(self, timeout=10):
        """Ends the input. The server must answer what is open and leave with 0."""
        self.process.stdin.close()
        try: code = self.process.wait(timeout)
        except subprocess.TimeoutExpired: raise Failed(f"the server still runs {timeout} s after its input closed")
        need(code == 0, f"the server left with exit {code}: {b''.join(self.errors)[-300:]}")
        with self.ready:
            self.ready.wait_for(lambda: self.closed, 5)
        need(not self.stray, f"lines that are not JSON-RPC on standard output: {self.stray[:2]}")


# MARK: The command list

def cells(line): return [c.strip() for c in line.strip().strip("|").split(" | ")]

def read_document(text):
    """{command: {"about": line, "input": {field: "kind, limits, required, default"}}}"""
    commands, name, table = {}, None, None
    for line in text.splitlines():
        if line.startswith("### "): name = line[4:]; commands[name] = {"about": "", "input": {}}; table = None
        elif name and line.startswith("| Input"): table = "input"
        elif name and line.startswith("| Result"): table = "result"
        elif table == "input" and line.startswith("| `"):
            c = cells(line); commands[name]["input"][c[0].strip("`")] = (c[1], c[2])
        elif name and line and not line.startswith(("|", "`", "#")): commands[name]["about"] += line
    return commands

def read_help(text):
    fields, inside = {}, False
    for line in text.splitlines():
        if line == "Input:": inside = True
        elif not line.strip(): inside = False
        elif inside:
            name, rest = line.split(None, 1)
            fields[name.lstrip("-")] = rest
    return fields

def from_schema(schema, name):
    """The document's words for one field of a JSON Schema."""
    f = schema["properties"][name]
    words = {"integer": "whole number", "number": "number", "boolean": "yes or no", "array": "list", "object": "JSON object"}
    kind = ", ".join(f["enum"]) if "enum" in f else words.get(f["type"], "text")
    show = lambda v: v if isinstance(v, str) else json.dumps(v, separators=(",", ":"))
    parts = [kind]
    if "minimum" in f and "maximum" in f: parts.append(f"{show(f['minimum'])} to {show(f['maximum'])}")
    elif "minimum" in f: parts.append(f"{show(f['minimum'])} or more")
    elif "maximum" in f: parts.append(f"{show(f['maximum'])} or less")
    if name in schema.get("required", []): parts.append("required")
    if "default" in f: parts.append(f"default {show(f['default'])}")
    return ", ".join(parts)

def same_field(document, schema):
    return re.sub(r"^(existing path|asset)", "text", document) == schema


# MARK: Samples

# What to run for each tool: how to make the sample, one change, and why some formats need more than a sample.
RUN, BAKE = "needs a finished training", "needs a finished bake"
TOOLS = {
    "material": {"create": lambda b: ["material", "import", b / "in/picture.png", "--name", "Sample", "--size", "64"],
                 "change": ["derive", "Sample", "--roughness", "0.4"], "extra": [["presets"]]},
    "haptic": {"change": ["set", "Sample", "gain", "0.8"]},
    "terrain": {"options": ["--size", "65"], "change": ["set", "Sample", "rain", "1"]},
    "light": {"change": ["set", "Sample", "exposure", "1.5"], "refused": dict.fromkeys(["nlight", "folder"], BAKE)},
    "skin": {"change": ["set", "Sample", "bend", "60"], "refused": dict.fromkeys(["nskinmodel", "elastic", "gltf", "glb", "cloth"], RUN)},
    "voxel": {"change": ["set", "Sample", "cell", "20"], "baked": ("Voxel Octree Baker/iOS/Fixtures/Aqueduct.svo", "farfield"),
              "refused": dict.fromkeys(["flat", "occluders", "density"], "needs a solid stream")},
    "motion": {"change": ["set", "Sample", "speed", "1.3"], "refused": dict.fromkeys(["networks", "metrics"], RUN)},
    "face": {"change": ["set", "Sample", "intensity", "0.5"]},
    "cloth": {"change": ["set", "Sample", "stretchStiffness", "900"], "refused": dict.fromkeys(["nclothmodel", "runtime"], RUN)},
}
HISTORY = {"haptic": ("Haptic Composer", "hapticrules", "gain", "0.4"), "terrain": ("Terrain Studio", "terrainproject", "rain", "0.9"),
           "light": ("Neural Light Studio", "nlightproject", "exposure", "0.7"), "skin": ("Neural Skin Studio", "nskinproject", "bend", "47"),
           "voxel": ("Voxel Octree Baker", "svoproject", "cell", "23"), "motion": ("Neural Motion Studio", "nmotionproject", "speed", "1.7"),
           "face": ("Face Animation Studio", "faceproject", "intensity", "0.35")}


class Checks:
    def __init__(self, tool, box, samples):
        self.tool, self.box, self.samples = tool, box, samples
        self.commands, self.not_run = {}, {}
        (box / "in").mkdir(); (box / "state").mkdir(); (box / "home").mkdir(); (box / "link").mkdir(0o700)
        picture(box / "in/picture.png")

    def modules(self): return sorted({c.split(".")[0] for c in self.commands} - {"project", "asset", "job"})
    def jobs(self): return [c for c, d in self.commands.items() if " job and returns its number" in d["about"]]
    def sample(self, relative):
        file = self.samples / relative
        if not file.exists(): raise Skipped(f"no sample file {relative}")
        copy = self.box / "in" / file.name
        if not copy.exists(): shutil.copyfile(file, copy)
        return copy
    def makers(self): return [m for m in self.modules() if f"{m}.create" in self.commands]

    # Stage 1, check 1

    def the_document(self):
        text = self.tool.plain("docs", "commands").out
        self.commands = read_document(text)
        need(len(self.commands) > 40, f"only {len(self.commands)} commands in the list")
        file = (REPO / "docs/COMMANDS.md").read_text()
        ours, theirs = set(read_document(file)), set(self.commands)
        need(ours == theirs, f"only in docs/COMMANDS.md: {sorted(ours - theirs)}; only in the program: {sorted(theirs - ours)}")
        need(file == text, "docs/COMMANDS.md is not what this program prints")
        return f"{len(self.commands)} commands, {len(self.modules())} tools"

    def the_help(self):
        need(self.commands, "the program lists no commands")
        listed = set(re.findall(r"^  ([a-z]+ [a-zA-Z]+) {2,}\S", self.tool.plain("--help").out, re.M))
        wanted = {c.replace(".", " ") for c in self.commands}
        need(wanted <= listed, f"not in help: {sorted(wanted - listed)}")
        need(listed - wanted <= {"docs commands"}, f"only in help: {sorted(listed - wanted)}")
        for name, about in self.commands.items():
            fields = read_help(self.tool.plain(*name.split("."), "--help").out)
            need(list(fields) == list(about["input"]), f"{name}: help lists {list(fields)}, the document {list(about['input'])}")
            for f, (meaning, kind) in about["input"].items():
                need(fields[f] == f"{meaning}. {kind}", f"{name}.{f}: help says \"{fields[f]}\", the document \"{meaning}. {kind}\"")
        return f"{len(self.commands)} help pages"

    def the_tools(self):
        project, hidden, fields = self.tool.project("List"), {c for c, d in self.commands.items() if ONLY_A_PERSON in d["about"]}, 0
        def compare(name, schema, short):
            nonlocal fields
            about, reads = self.commands[name], "Only reads." in self.commands[name]["about"]
            names = set(schema["properties"]) - (set() if short or reads else {"dryRun"})
            need(names == set(about["input"]), f"{name}: MCP lists {sorted(names)}, the document {sorted(about['input'])}")
            need(schema["additionalProperties"] is False, f"{name}: MCP allows unknown fields")
            for f, (_, kind) in about["input"].items():
                need(same_field(kind, from_schema(schema, f)), f"{name}.{f}: MCP says \"{from_schema(schema, f)}\", the document \"{kind}\"")
                fields += 1
        seen = set()
        for module in self.modules():
            with Server(self.tool, project, "--modules", module) as s:
                for t in s.ask("tools/list")["result"]["tools"]:
                    name = t["title"]
                    need(name in self.commands, f"MCP lists {name}, the document doesn't")
                    need(t["name"] == name.replace(".", "_"), f"{name} is called {t['name']}")
                    need(t["annotations"]["readOnlyHint"] == ("Only reads." in self.commands[name]["about"]), f"{name}: readOnlyHint is wrong")
                    compare(name, t["inputSchema"], False); seen.add(name)
                s.close()
        with Server(self.tool, project) as s:
            tools = [t["name"] for t in s.ask("tools/list")["result"]["tools"]]
            found = {c["command"] for c in s.body(s.ask("tools/call", {"name": "search", "arguments": {}}))["result"]["commands"]} if "search" in tools else set()
            for name in sorted(found):
                compare(name, s.body(s.ask("tools/call", {"name": "describe", "arguments": {"command": name}}))["result"]["input"], True)
            s.close()
        for what, names in (("the typed lists", seen), ("search", found or seen)):
            need(names == set(self.commands) - hidden, f"{what} of MCP: missing {sorted(set(self.commands) - hidden - names)}, too many {sorted(names - set(self.commands) | names & hidden)}")
        return f"{len(seen)} commands, {fields} fields; {', '.join(sorted(hidden))} only for a person"

    # Every tool on a small sample

    def changed(self, project, *args):
        """Runs a writing command dry, for real, undone and redone, and compares every byte."""
        g, before = self.tool, snapshot(project)
        dry = g.good(*args, "--dry-run", project=project)
        need(snapshot(project) == before, f"--dry-run changed files: {dry}")
        done = g.good(*args, project=project)
        after = snapshot(project)
        need(after != before, f"nothing was written: {done}")
        g.good("project", "undo", project=project)
        need(snapshot(project) == before, f"undo didn't restore the bytes after {done.line}: {differences(before, snapshot(project))}")
        g.good("project", "redo", project=project)
        need(snapshot(project) == after, f"redo didn't restore the bytes after {done.line}: {differences(after, snapshot(project))}")
        return done

    def exported(self, project, module, verb, asset, *options):
        """Exports twice. The first must have an origin file, the second must be refused and leave everything as it is."""
        g, args = self.tool, [module, verb, asset, *options]
        before = snapshot(project)
        need(g.good(*args, "--dry-run", project=project) and snapshot(project) == before, f"--dry-run wrote files: {args}")
        a = g.good(*args, project=project)
        check_origin(a, project, g.good("asset", "inspect", asset, project=project).result)
        after = snapshot(project)
        need(all(after.get(f) == h for f, h in before.items()), f"an export changed older files: {a}")
        g.bad(("export.exists", "file.exists", "asset.exists"), *args, project=project)
        need(snapshot(project) == after, f"a refused export changed files: {a}")
        return a

    def one_tool(self, module):
        g, plan, project = self.tool, TOOLS.get(module, {}), self.tool.project(f"Tool-{module}")
        has = lambda verb: f"{module}.{verb}" in self.commands
        make = plan["create"](self.box) if "create" in plan else [module, "create", "Sample", *plan.get("options", [])]
        self.changed(project, *make)
        facts = g.good(module, "inspect", "Sample", project=project).result
        need(facts["state"] == "current" and facts["facts"], f"inspect says little: {facts}")
        if has("check"): g.good(module, "check", "Sample", project=project)
        if "change" not in plan: raise Skipped(f"this script has no sample change for {module}")
        self.changed(project, module, *plan["change"])
        if has("set"):
            again = g.good(module, *plan["change"], project=project)
            need(again.result["changed"] is False and not again.outputs, f"the same value again counts as a change: {again}")
        if has("preview"): self.previewed(project, module, "Sample")
        for more in plan.get("extra", []): g.good(module, *more, project=project)
        done, asset = [], "Sample"
        if "baked" in plan:
            try:
                g.good("asset", "import", self.sample(plan["baked"][0]), "--name", "Baked", project=project); asset = "Baked"
                self.previewed(project, module, asset)
            except Skipped as why: self.not_run[f"{module}.export"] = str(why)
        for verb in ("render", "export"):
            if not has(verb): continue
            kind = self.commands[f"{module}.{verb}"]["input"].get("format", (None, ""))[1]
            for form in [f for f in re.split(", ", re.sub(r", (required|default .*)$", "", kind)) if f] or [None]:
                options = ["--format", form] if form else []
                if form in plan.get("refused", {}) or ("baked" in plan and asset == "Sample"):
                    a = g(module, verb, asset, *options, project=project)
                    need(not a.ok, f"{form} {plan['refused'].get(form)}, but it worked: {a}")
                else:
                    self.exported(project, module, verb, asset, *options); done.append(form or verb)
        note = ", ".join(done)
        if plan.get("refused"): note += f"; refused as it should: {', '.join(plan['refused'])} ({', '.join(sorted(set(plan['refused'].values())))})"
        return note.lstrip("; ")

    def previewed(self, project, module, asset):
        for args in ([module, "preview", asset, "--maxPixel", "64"], ["asset", "preview", asset, "--maxPixel", "48"]):
            a = self.tool.good(*args, project=project)
            data = (project / a.outputs[0]["path"]).read_bytes()
            need(data[:8] == b"\x89PNG\r\n\x1a\n", f"not a PNG: {a}")
            size = struct.unpack(">II", data[16:24])
            need(0 < max(size) <= int(args[-1]), f"{size} pixels: {a}")

    def link(self):
        """The link makes no assets. It sends one to a game, here into a folder of this run, and a person has to agree."""
        g, project = self.tool, self.tool.project("Tool-link")
        g.good("haptic", "create", "Storm", project=project)
        need(g.good("link", "status", project=project).result["state"] == "nothing", "something was sent before")
        before = snapshot(project)
        a = g.good("link", "send", "Storm", "--dry-run", project=project)
        need(a.result["bytes"] == (project / "Assets/Storm.hapticrules").stat().st_size and a.result["crc32"], f"the size or checksum is wrong: {a}")
        g.bad("approval.required", "link", "send", "Storm", project=project)
        need(g.good("link", "status", project=project).result["state"] == "nothing", "it was sent without a person")
        need(not list((self.box / "link").iterdir()) and snapshot(project) == before, "a dry run or a refused command wrote something")
        self.not_run["link.send"] = "needs a person's approval; --dry-run and the refusal were checked"

    def texture(self):
        g, project = self.tool, self.tool.project("Tool-texture")
        g.good("material", "import", self.box / "in/picture.png", "--name", "Brick", "--size", "64", project=project)
        scan = g.good("texture", "scan", "Brick", project=project).result
        need(scan["trainable"] is True, f"a plain material can't be trained: {scan}")
        self.changed(project, "asset", "import", self.sample("Neural Texture Studio/Sources/NeuralTextureStudio/Resources/WornPanels.ntex"), "--name", "Panels")
        g.good("texture", "inspect", "Panels", project=project)
        self.previewed(project, "texture", "Panels")
        g.bad("texture.mismatch", "texture", "report", "Panels", "--material", "Brick", project=project)
        self.not_run["texture.report"] = "needs the material the sample was trained from; the refusal was checked"
        self.exported(project, "texture", "decode", "Panels", "--mip", "3")
        return "with a finished texture from the tool's repository"

    def whole_project(self):
        g, project = self.tool, self.tool.project("Whole")
        for m in self.makers(): g.good(m, "create", f"My {m}", *TOOLS.get(m, {}).get("options", []), project=project)
        g.good("material", "import", self.box / "in/picture.png", "--name", "My material", "--size", "64", project=project)
        self.changed(project, "asset", "rename", "My haptic", "Côté 日本")
        copy = self.box / "in/Copy.hapticrules"
        shutil.copyfile(next((project / "Assets").glob("*.hapticrules")), copy)
        self.changed(project, "asset", "import", copy)
        kinds = {(a["kind"], a["name"]): a for a in g.good("asset", "list", project=project).result["assets"]}   # names are unique within a kind
        need(g.good("project", "info", project=project).result["assets"] == len(kinds), "project info counts another number of assets")
        for profile in ("generic", "blender"):
            before = snapshot(project)
            g.good("project", "export", "--profile", profile, "--dry-run", project=project)
            need(snapshot(project) == before, "--dry-run wrote files")
            a = g.good("export", "--profile", profile, project=project)
            need(a.result["assets"], f"nothing was exported: {a}")
            for row in a.result["assets"]: check_origin(a, project, kinds[row["kind"], row["name"]], within=f"{a.result['folder']}/{row['folder']}/")
            after = snapshot(project)
            g.bad("export.exists", "export", "--profile", profile, project=project)
            need(snapshot(project) == after, "a refused export changed files")
        return f"{len(kinds)} assets, 2 profiles"

    def one_spelling(self):
        """An accented name has two spellings in Unicode. Every answer should use the one the project stores."""
        g, project, name = self.tool, self.tool.project("Accents"), "Côté 日本"
        g.good("haptic", "create", unicodedata.normalize("NFD", name), project=project)
        for a in (g.good("asset", "list", project=project), g.good("haptic", "render", name, project=project), g.good("haptic", "export", name, project=project),
                  g.good("project", "export", "--profile", "generic", project=project)):
            other = [f["path"] for f in a.outputs if one_form(f["path"]) != f["path"]]
            need(not other and one_form(json.dumps(a.result, ensure_ascii=False)) == json.dumps(a.result, ensure_ascii=False),
                 f"{a.body['command']} names files in the other spelling, so its paths don't match its own folder: {other[:2]}")

    def same_over_mcp(self):
        """The same steps through the shell and through MCP make the same bytes."""
        g, names = self.tool, []
        shell, agent = self.tool.project("Same-shell"), self.tool.project("Same-agent")
        with Server(g, agent) as s:
            for m in self.makers() + ["material"]:
                plan, asset = TOOLS.get(m, {}), f"My {m}"
                key = next(iter(self.commands[f"{m}.inspect"]["input"]))
                if m == "material":
                    g.good(*[asset if x == "Sample" else x for x in plan["create"](self.box)], project=shell)
                    shutil.copyfile(self.box / "in/picture.png", agent / "picture.png")
                    s.good("material.import", picture="picture.png", name=asset, size=64)
                    g.good(m, "derive", asset, "--roughness", "0.4", project=shell); s.good("material.derive", material=asset, roughness=0.4)
                    g.good(m, "export", asset, "--format", "glb", project=shell); s.good("material.export", material=asset, format="glb")
                else:
                    extra = {"size": "65"} if m == "terrain" else {}
                    g.good(m, "create", asset, *plan.get("options", []), project=shell); s.good(f"{m}.create", name=asset, **extra)
                    if "change" in plan:
                        _, _, setting, value = plan["change"]
                        g.good(m, "set", asset, setting, value, project=shell); s.good(f"{m}.set", **{key: asset}, setting=setting, value=value)
                    if m not in ("light", "voxel"):
                        g.good(m, "export", asset, project=shell); s.good(f"{m}.export", **{key: asset})
                s.good(f"{m}.inspect", write=False, **{key: asset})
                if f"{m}.check" in self.commands: s.good(f"{m}.check", write=False, **{key: asset})
                if f"{m}.preview" in self.commands:
                    reply = s.ask("tools/call", s.wrap(f"{m}.preview", {key: asset, "maxPixel": 64}, False))
                    need(s.body(reply)["ok"] and any(c["type"] == "image" for c in reply["result"]["content"]), f"{m}.preview over MCP has no picture: {json.dumps(reply)[:300]}")
                before = snapshot(agent)
                step = s.good("project.undo")["result"]["step"]
                need("agent" in step.lower(), f"the step doesn't say that an agent made it: {step}")
                need(snapshot(agent) != before, "undo over MCP changed nothing")
                s.good("project.redo")
                need(snapshot(agent) == before, f"{m}: redo over MCP didn't restore the bytes: {differences(before, snapshot(agent))}")
                names.append(m)
            reply = s.ask("tools/call", s.wrap("asset.preview", {"asset": "My material"}, False))
            need(any(c["type"] == "image" for c in reply["result"]["content"]), "asset.preview over MCP has no picture")
            s.close()
        ours, theirs = ({f: h for f, h in snapshot(p).items() if f.startswith(("Assets/", "Exports/")) and "origin.json" not in f} for p in (shell, agent))
        need(ours == theirs, f"the shell and MCP wrote different files: {differences(ours, theirs)}")
        return f"{len(ours)} files equal, {len(names)} tools"

    def history(self):
        g, project, done, missing = self.tool, self.tool.project("History"), [], []
        second = self.tool.project("History-2")
        for m in self.makers():
            if m not in HISTORY: missing.append(m); continue
            repo, ending, setting, value = HISTORY[m]
            try: file = self.sample(f"{repo}/Examples/History.{ending}")
            except Skipped: missing.append(m); continue
            past = lambda name, where=project: g.good(m, "inspect", name, project=where).result["facts"]["history"]
            g.good(m, "create", "Old", "--from", file, project=project)
            saved = project / f"Assets/Old.{ending}"
            need(saved.read_bytes() == file.read_bytes(), f"{m}: the copy differs from the file")
            before = past("Old")
            need(before["saved"] and before["steps"], f"{m}: the sample's history was not read: {before}")
            set_ = g.good(m, "set", "Old", setting, value, project=project)
            need(set_.result["changed"], f"{set_}")
            after = past("Old")
            need(after["saved"] and after["position"] == before["position"] + 1 and after["undo"] == f"Set {setting}", f"{m}: the change is not in the history: {after}")
            g.good(m, "check", "Old", project=project)
            out = self.box / f"in/Saved-{m}.{ending}"
            shutil.copyfile(saved, out)
            g.good("asset", "import", out, "--name", "Back", project=second)
            need((second / f"Assets/Back.{ending}").read_bytes() == out.read_bytes() and past("Back", second) == after, f"{m}: opened again, the history differs")
            g.good("asset", "rename", "Old", f"Old {m}", project=project)
            g.good("asset", "rename", "Back", f"Back {m}", project=second)
            done.append(m)
        if not done: raise Skipped("no sample files with history; pass --samples")
        return ", ".join(done) + (f"; no sample with history for {', '.join(missing)}" if missing else "")

    def versions(self):
        """Name a state and go back to it, make a variation, compare the two, and ask what is out of date."""
        g, project = self.tool, self.tool.project("Versions")
        g.good("haptic", "create", "Step", project=project)
        file = project / "Assets/Step.hapticrules"
        first = file.read_bytes()
        kept = g.good("asset", "keep", "Step", "First", project=project).result
        need(kept["name"] == "First", f"kept under another name: {kept}")
        g.good("haptic", "set", "Step", "gain", 0.4, project=project)
        need(file.read_bytes() != first, "the change is not in the file")
        list_ = lambda: g.good("asset", "versions", "Step", project=project).result["versions"]
        need([(v["name"], v["isCurrent"]) for v in list_()] == [("First", False)], f"another list of versions: {list_()}")
        g.good("asset", "restore", "Step", "First", project=project)
        need(file.read_bytes() == first, "going back gives other bytes")
        need(list_()[0]["isCurrent"], f"the version is not marked as current: {list_()}")
        g.good("asset", "vary", "Step", "Soft", "--settings", '{"gain": 0.3}', project=project)
        gain = g.good("haptic", "inspect", "Soft", project=project).result["facts"]["controls"]["gain"]
        need(gain == 0.3 and file.read_bytes() == first, f"the variation has gain {gain}, or the first asset changed")
        both = g.good("asset", "compare", "Step", "Soft", project=project)
        need("Gain" in json.dumps(both.result), f"the changed setting is not named: {both}")
        g.bad("usage.sameAsset", "asset", "compare", "Step", "Step", project=project)
        g.bad("approval.required", "asset", "forgetVersion", "Step", "First", project=project)
        need(len(list_()) == 1 and file.read_bytes() == first, "a refused command forgot the version or changed the asset")
        self.not_run["asset.forgetVersion"] = "needs a person's approval; the refusal was checked"
        need(g.good("project", "outdated", project=project).result["assets"] == [], "something is out of date in a new project")
        r = g("asset", "rebuild", "Step", project=project)
        need(not r.ok and file.read_bytes() == first, f"an asset without sources was made again: {r}")
        self.not_run["asset.rebuild"] = f"covered by the unit tests; for an asset without sources it is refused with {r.error}"
        return "kept, went back, varied, compared"

    # Stage 1, check 6

    def two_at_once(self):
        g, project = self.tool, self.tool.project("Both")
        g.good("haptic", "create", "Both", project=project)
        for i in range(1, 9):
            gain, mass = round(0.3 + i / 20, 2), round(0.4 + i / 20, 2)
            for a in g.together(project, ["haptic", "set", "Both", "gain", gain], ["haptic", "set", "Both", "mass", mass]): need(a.ok, str(a))
            c = g.good("haptic", "inspect", "Both", project=project).result["facts"]["controls"]
            need((c["gain"], c["mass"]) == (gain, mass), f"round {i}: one change was lost: {c}")
        for a in g.together(project, *[["haptic", "create", f"N{i}"] for i in range(10)]): need(a.ok, str(a))
        same = g.together(project, *[["haptic", "create", "Same"] for _ in range(4)])
        need(sum(a.ok for a in same) == 1 and all(a.ok or a.error == "asset.exists" for a in same), f"four makers of one name: {[a.error for a in same]}")
        with Server(g, project) as s:
            asked = [s.send("tools/call", s.wrap("haptic.create", {"name": f"M{i}"}, True)) for i in range(10)]
            shell = g.together(project, *[["haptic", "create", f"C{i}"] for i in range(6)])
            for id in asked: need(s.body(s.wait(id))["ok"], "a create over MCP failed")
            for a in shell: need(a.ok, str(a))
            s.close()
        names = {a["name"] for a in g.good("asset", "list", project=project).result["assets"]}
        need(len(names) == 28, f"{len(names)} of 28 assets are there")
        return "8 rounds of 2 changes, 10 shells, 10 MCP calls beside 6 shells"

    # Stage 1, check 7

    def outside_paths(self):
        g, project = self.tool, self.tool.project("Fence")
        g.good("haptic", "create", "Mine", project=project)
        secret = self.box / "Fence-other"; secret.mkdir()
        files = {"picture": secret / "secret.png", "rules": secret / "secret.hapticrules"}
        shutil.copyfile(self.box / "in/picture.png", files["picture"]); shutil.copyfile(project / "Assets/Mine.hapticrules", files["rules"])
        os.symlink(files["rules"], project / "link.hapticrules"); os.symlink(files["picture"], project / "link.png"); os.symlink(secret, project / "linked")
        before, inside = snapshot(secret), snapshot(project)
        def ways(name):
            real, ending = secret / name, name.split(".")[1]
            return [str(real), f"../Fence-other/{name}", f"Assets/../../Fence-other/{name}", f"{project}/../Fence-other/{name}", f"link.{ending}", f"linked/{name}",
                    f"{project}/linked/{name}", str(real).upper(), f"../FENCE-OTHER/{name}", f"LINK.{ending.upper()}", f"Linked/{name.upper()}",
                    str(project).lower() + f"/../fence-other/{name}", f"{str(project).upper()}-OTHER/{name}", "../Fence-other/nothing." + ending, "/etc/hosts", "~/x." + ending]
        tried = 0
        with Server(g, project) as s:
            for command, about in self.commands.items():
                if ONLY_A_PERSON in about["about"]: continue     # not offered over MCP
                paths = [f for f, (_, kind) in about["input"].items() if kind.startswith("existing path")]
                for field in paths:
                    whole = field in ("from", "file", "picture")     # every way in for these, two for the others
                    for way in ways("secret.png" if field == "picture" else "secret.hapticrules")[:None if whole and command in ("haptic.create", "asset.import", "material.import") else 2]:
                        fields = {field: way}
                        for f, (_, kind) in about["input"].items():
                            if "required" in kind and f != field: fields[f] = "New" if f == "name" else "Mine"
                        b = s.bad(("path.notAllowed", "usage.fileNotFound") if way.startswith("~") else "path.notAllowed", command, write="Only reads." not in about["about"], **fields)
                        need("no file" not in b["error"]["message"] or way.startswith("~"), f"the answer tells what exists outside: {b['error']}"); tried += 1
            # Names and folders that lead out.
            for field in ("name", "profile"):
                for way in ("../../Fence-other/x", "/tmp/x", "..", "a/b", ".hidden"):
                    s.bad(("usage.badName", "asset.badName"), "haptic.render", rules="Mine", **{field: way}); tried += 1
                    if field == "name": s.bad(("usage.badName", "asset.badName"), "haptic.create", name=way); tried += 1
                    s.bad(("usage.badName", "usage.badChoice"), "project.export", **({"profile": "generic", "name": way} if field == "name" else {"profile": way})); tried += 1
            need(snapshot(project) == inside, "a refused call left files behind")
            if (project / "Exports").exists(): (project / "Exports").rmdir()     # it is empty
            os.symlink(secret, project / "Exports")
            for command in ("haptic.render", "haptic.export"):
                b = s.run(command, rules="Mine")
                need(not b["ok"], f"{command} wrote through a link: {json.dumps(b)[:200]}"); tried += 1
            need(not s.run("project.export", profile="generic")["ok"], "project.export wrote through a link"); tried += 1
            # The project's own file in other letter case is still inside. The state it reports must be the true file.
            s.good("asset.import", file=str(project / "assets/MINE.hapticrules"), name="Copy")
            s.close()
        need(snapshot(secret) == before, "files outside the project changed")
        with Server(g, project, "--allow-read", secret) as s:
            s.good("haptic.create", name="Allowed", **{"from": str(files["rules"])})
            s.bad("path.notAllowed", "haptic.create", name="No", **{"from": str(self.box / "in/picture.png")})
            s.close()
        return f"{tried} ways refused, --allow-read opens only its folder"

    # Stage 1, check 8

    def training_waits(self):
        g, project, jobs = self.tool, self.tool.project("Waits"), {}
        g.good("material", "import", self.box / "in/picture.png", "--name", "material", "--size", "64", project=project)
        for m in self.makers(): g.good(m, "create", m, *TOOLS.get(m, {}).get("options", []), project=project)
        small = {"texture.train": {"material": "material", "length": "preview", "steps": 1}, "terrain.train": {"name": "Net", "steps": 1}}
        with Server(g, project) as s:
            for command in self.jobs():
                about = self.commands[command]
                gpu = TRAINING in " " + about["about"]
                fields = small.get(command) or {next(iter(about["input"])): command.split(".")[0]}
                dry = s.good(command, dry=True, **fields)
                need(dry.get("job") is None, f"a dry run made a job: {command}")
                if not gpu: self.not_run[command] = "starts at once, because it uses the CPU; only --dry-run was tried"; continue
                b = s.good(command, **fields)
                need(b.get("job") and any("approval" in w for w in b["warnings"]), f"{command} doesn't say that it waits: {json.dumps(b)[:300]}")
                jobs[command] = b["job"]
            need(jobs, "no training command found")
            s.bad("approval.personOnly", "job.approve", job=999_999)
            time.sleep(3)
            for command, job in jobs.items():
                r = s.good("job.status", write=False, job=job)["result"]
                need(r["state"] == "waitingForApproval" and r["progress"] == 0, f"{command} didn't wait: {r}")
                need(not s.run("job.result", write=False, job=job)["ok"], f"{command} has a result")
            s.close()
        need(not workers(self.box), "a worker is running")
        waiting = {j["id"] for j in g.good("job", "list", "--active", project=project).result["jobs"]}
        need(waiting == set(jobs.values()), f"the waiting jobs are {waiting}")
        for job in jobs.values(): g.good("job", "status", job, project=project); g.good("job", "cancel", job, project=project)
        # A canceled job can't start, so this is safe even if the refusal were broken.
        g.bad("approval.required", "job", "approve", next(iter(jobs.values())), project=project)
        g.bad(("job.notDone", "job.canceled", "job.noResult", "job.notFinished"), "job", "result", next(iter(jobs.values())), project=project)
        need(not workers(self.box) and not list(project.glob(".gametools/jobs/*/result*")), "something ran after all")
        return ", ".join(jobs)

    def quick_calls(self):
        seconds, what = Server.slowest
        need(seconds, "no MCP call was made")
        need(seconds < LIMIT, f"{seconds:.1f} s: {what}")
        return f"slowest {seconds:.2f} s: {what[:90]}"

    # MCP

    def old_protocol(self):
        g, project = self.tool, self.tool.project("Old")
        with Server(g, project) as s:
            need(s.ask("ping")["result"] == {}, "ping")
            for m, p, code in (("no/such", {}, -32601), ("tools/call", {}, -32602), ("tools/call", {"name": "nothing"}, -32602),
                               ("tools/call", {"name": "search", "arguments": [1]}, -32602)):
                need(s.ask(m, p).get("error", {}).get("code") == code, f"{m} {p} should give {code}")
            s.bad("usage.unknownCommand", "no.command"); s.bad("usage.readOnly", "asset.list"); s.bad("usage.notReadOnly", "haptic.create", write=False, name="X")
            s.bad("usage.unknownField", "haptic.create", name="X", nope=1); s.bad("usage.wrongType", "haptic.create", name=5); s.bad("usage.missing", "haptic.create")
            hello = s.ask("initialize", {"protocolVersion": "1999-01-01", "capabilities": {}, "clientInfo": {"name": "x", "version": "1"}})
            need(hello["result"]["protocolVersion"] == OLD, "a wrong version in the handshake must be answered with the server's own")
            self.broken_lines(s)
            s.write({"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": 1}})
            s.good("haptic.create", name="After")
            # Pings are answered while commands run, and answers keep their ids.
            ids = {s.send("tools/call", s.wrap("haptic.create", {"name": f"Many {i}"}, True)): i for i in range(20)}
            need(s.ask("ping")["result"] == {}, "ping")
            for id, i in ids.items(): need(s.body(s.wait(id))["outputs"][0]["path"] == f"Assets/Many {i}.hapticrules", "an answer went to another request")
            s.close()
            need(not s.answers.get("null"), f"extra answers without an id: {s.answers.get('null')}")
        with Server(g, project, "--modules", "haptic") as s:
            r = s.body(s.ask("tools/call", {"name": "haptic_create", "arguments": {"name": "Typed"}}))
            need(r["ok"], f"a typed call failed: {r}")
            r = s.body(s.ask("tools/call", {"name": "terrain_create", "arguments": {"name": "Off"}}))
            need(r.get("error", {}).get("code") == "usage.moduleOff", f"a tool that is off ran: {r}")
            s.close()
        self.input_closes(project, OLD)

    def broken_lines(self, s):
        for data, code in ((b'{"jsonrpc": "2.0", "id": 5, "meth', -32700), (b"hello", -32700), (b"[]", -32600), (b"\xff\xfe\x00", -32700), (b'{"id": 1}', -32600),
                           (b'{"jsonrpc":"2.0","id":{},"method":"ping"}', -32600), (b"[" * 100_000, -32600)):
            s.raw(data + b"\n")
            m = s.wait(1 if data == b'{"id": 1}' else None, f"the broken line {data[:40]}", 10)
            need(m.get("error", {}).get("code") == code, f"{data[:40]} should give {code}: {json.dumps(m)[:200]}")
        s.raw(b'{"jsonrpc":"2.0","id":9,"method":"ping","params":{"x":"' + b"a" * 6_000_000 + b'"}}\n')
        m = s.wait(None, "a line of 6 MB", 10)
        need(m["error"]["code"] == -32600 and "longer" in m["error"]["message"], f"a very long line: {m}")
        s.raw(b"\n  \n")
        need("result" in s.ask("tools/list"), "the server doesn't go on after broken lines")

    def input_closes(self, project, version):
        """The input ends inside a line, right after a request, and while a call is at work."""
        g = self.tool
        with Server(g, project, version=version) as s:
            before = snapshot(project)
            s.raw(b'{"jsonrpc":"2.0","id":77,"method":"tools/call","params":{"name":"run_write","argum')
            s.close()
            need(snapshot(project) == before, "half a request changed files")
        name = f"Last {version}"
        with Server(g, project, version=version) as s:
            s.write({"jsonrpc": "2.0", "method": "notifications/initialized"})
            params = s.wrap("haptic.create", {"name": name}, True) | ({"_meta": s.meta()} if version == NEW else {})
            s.raw(json.dumps({"jsonrpc": "2.0", "id": 78, "method": "tools/call", "params": params}).encode())    # no line end
            s.close()
            need(s.body(s.wait(78))["ok"], "the last request was dropped")
        g.good("haptic", "inspect", name, project=project)

    def new_protocol(self):
        g, project = self.tool, self.tool.project("New")
        g.good("material", "import", self.box / "in/picture.png", "--name", "Brick", "--size", "64", project=project)
        with Server(g, project, version=NEW, tasks=True) as s:
            r = s.ask("server/discover")["result"]
            need(NEW in r["supportedVersions"] and OLD in r["supportedVersions"] and TASKS in r["capabilities"].get("extensions", {}), f"discover: {r}")
            r = s.ask("tools/list")["result"]
            need(r["resultType"] == "complete" and r["tools"] and META + "serverInfo" in r["_meta"], "tools/list lacks the new fields")
            need(s.good("haptic.create", name="Plain")["ok"], "a call without a handshake")
            wrong = lambda m, meta, **p: s.ask(m, p | {"_meta": meta}).get("error", {})
            e = wrong("tools/list", s.meta("2030-01-01"))
            need(e.get("code") == -32022 and NEW in e["data"]["supported"] and e["data"]["requested"] == "2030-01-01", f"a wrong version: {e}")
            for lost in ("protocolVersion", "clientCapabilities"):
                need(wrong("tools/list", {k: v for k, v in s.meta().items() if k != META + lost}).get("code") == -32602, f"a request without {lost}")
            need(wrong("no/such", s.meta()).get("code") == -32601, "an unknown method")
            self.broken_lines(s)
            self.tasks(s, project)
            listening = s.send("subscriptions/listen", {"notifications": {}})
            deadline = time.monotonic() + 5
            while not s.notices and time.monotonic() < deadline: time.sleep(0.01)
            need(s.notices and s.notices[0]["method"].endswith("acknowledged"), "subscriptions/listen was not acknowledged")
            # An old request on the same connection.
            s.write({"jsonrpc": "2.0", "id": "old", "method": "tools/list"})
            need("resultType" not in s.wait("old")["result"], "a request of the old version got a new answer")
            s.close()
            need(s.wait(listening)["result"]["resultType"] == "complete", "the stream was not ended")
        need(not workers(self.box), "a worker is running")
        self.input_closes(project, NEW)
        return "with Tasks; the training stayed waiting"

    def tasks(self, s, project):
        call = s.wrap("texture.train", {"material": "Brick", "length": "preview", "steps": 1}, True)
        plain = s.ask("tools/call", call | {"_meta": s.meta(tasks=False)})["result"]
        need(plain["resultType"] == "complete" and plain["structuredContent"]["job"], "a client without Tasks must get the plain answer")
        self.tool.good("job", "cancel", plain["structuredContent"]["job"], project=project)
        call["arguments"]["input"]["name"] = "Second"
        t = s.ask("tools/call", call)["result"]
        need(t["resultType"] == "task" and t["status"] == "working" and "approval" in t["statusMessage"], f"no task: {json.dumps(t)[:300]}")
        id = {"taskId": t["taskId"]}
        time.sleep(1.5)
        g = s.ask("tasks/get", id)["result"]
        need(g["status"] == "working" and "approval" in g["statusMessage"] and "result" not in g, f"the task didn't wait: {g}")
        need(s.ask("tasks/update", id | {"inputResponses": {"approve": True}}).get("result") is not None, "tasks/update")
        need("approval" in s.ask("tasks/get", id)["result"]["statusMessage"], "tasks/update let the job start")
        need(s.ask("tasks/get", id | {"_meta": s.meta(tasks=False)})["error"]["code"] == -32021, "Tasks without the capability")
        for wrong in ("1-0", "x", "../1", t["taskId"][:-1]): need(s.ask("tasks/get", {"taskId": wrong})["error"]["code"] == -32602, f"the task id {wrong} was accepted")
        need("result" in s.ask("tasks/cancel", id), "tasks/cancel")
        need(s.ask("tasks/get", id)["result"]["status"] == "cancelled", "a canceled task")

    # Stage 2, check 4

    def outside_changes(self):
        """Another process replaces the asset's file 100 times, at another moment of a running command each time."""
        g, project = self.tool, self.tool.project("Storm")
        g.good("haptic", "create", "Storm", project=project)
        file = project / "Assets/Storm.hapticrules"
        base, writer = json.loads(file.read_text()), None
        steps = lambda: len(json.loads((project / ".gametools/log.json").read_text())["steps"])
        lost, codes, self.ghosts, self.codes = [], {}, [], None
        code = ("import os,sys,time\n"
                "for line in sys.stdin:\n"
                "    how, wait, path, text = line.rstrip('\\n').split('\\t')\n"
                "    time.sleep(float(wait))\n"
                "    if how == 'swap':\n"
                "        open(path + '.new', 'w').write(text); os.replace(path + '.new', path)\n"
                "    else:\n"
                "        while not os.path.exists(path): pass\n"      # the moment in which the command swaps the file
                "        f = open(path, 'r+'); f.write(text); f.truncate(); f.close()\n"
                "    print('done', flush=True)\n")
        writer = subprocess.Popen([sys.executable, "-I", "-c", code], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        try:
            usual = g.good("haptic", "set", "Storm", "mass", 0.31, project=project).seconds
            for i in range(100):
                text = json.dumps(base | {"values": base["values"] | {"gain": round(0.2 + i / 1000, 3)}}, sort_keys=True)
                args = ["haptic", "set", "Storm", "mass", round(0.32 + i / 1000, 3), "--project", project, "--json"]
                started, count = time.monotonic(), steps()
                command = g.start(args)
                writer.stdin.write(f"{'swap' if i % 2 else 'inside'}\t{usual * (i % 25) / 20:.4f}\t{file}\t{text}\n"); writer.stdin.flush()
                need(writer.stdout.readline() == "done\n", "the writing process failed")
                a = g.read(g.finish(command, args, started, 30))
                there = file.read_text() == text
                if not a.ok:
                    need(there, f"round {i + 1}: refused, yet the outside change is gone: {a}")
                    codes[a.error] = codes.get(a.error, 0) + 1
                    g.good("haptic", "inspect", "Storm", project=project)      # finishes what was left open
                    if steps() != count: self.ghosts.append(f"round {i + 1} ({a.error})")
                elif not there:
                    copy = any(p.is_file() and p.read_text(errors="replace") == text for p in (project / ".gametools").rglob("*"))
                    lost.append(f"round {i + 1}, {'another file moved in' if i % 2 else 'written in place'}, {'its content is only in .gametools' if copy else 'its content is gone'}")
                    continue
                if i % 10 == 0:
                    g.bad("asset.changedOutside", "haptic", "set", "Storm", "mass", 0.9, project=project)
                g.good("asset", "accept", "Storm", project=project)
                need(file.read_text() == text, "accept or a refused command changed the file")
        finally:
            writer.stdin.close(); writer.wait(5)
        self.codes = set(codes)
        met = ", ".join(f"{n} refused with {c}" for c, n in sorted(codes.items()))
        need(not lost, f"{len(lost)} of 100 outside changes were replaced while the command said all is well: {'; '.join(lost[:4])}; {met}")
        need(codes, "no change ever met a running command")
        g.good("haptic", "check", "Storm", project=project)
        need(g.good("asset", "inspect", "Storm", project=project).result["state"] == "current", "the project doesn't settle")
        return f"100 changes kept; {met}"

    # Files that stay outside the project

    def linked_files(self):
        """A project from elsewhere names files of this user in project.json. No command may read them, for an agent or in a shell."""
        g, project = self.tool, self.tool.project("Received")
        g.good("haptic", "create", "Mine", project=project)
        private = self.box / "Received-other"; private.mkdir()
        manifest = json.loads((project / "project.json").read_text())
        kinds = self.commands["asset.import"]["input"]["as"][1].split(", ")
        for kind in kinds:
            file = private / f"{kind}.secret"; file.write_text("PRIVATE-MARK " + kind)
            record = dict(manifest["assets"][0], id=f"received-{kind}", name=f"Received-{kind}", kind=kind, path=str(file), linked=True, sha256=hashlib.sha256(file.read_bytes()).hexdigest())
            record.pop("origin", None)
            manifest["assets"].append(record)
        (project / "project.json").write_text(json.dumps(manifest))
        listed = {a["name"]: a for a in g.good("asset", "list", project=project).result["assets"]}
        info = g.good("project", "info", project=project).result
        need({a["name"] for a in info["attention"] if a["state"] == "notAllowed"} == {f"Received-{k}" for k in kinds}, f"project info doesn't name them: {info}")
        need(all(listed[f"Received-{k}"]["state"] == "notAllowed" and listed[f"Received-{k}"]["allowed"] is False for k in kinds), f"not marked as not allowed: {listed}")

        fine, tried, closed = {"asset.inspect", "asset.rename", "asset.remove", "asset.forgetVersion", "asset.versions"}, 0, []     # these read no outside file
        with Server(g, project) as s:
            for command, about in self.commands.items():
                fields = [f for f, (_, kind) in about["input"].items() if kind.startswith("asset")]
                if not fields or command in fine or ONLY_A_PERSON in about["about"]: continue
                codes = set()
                for kind in kinds:
                    given = {f: f"Received-{kind}" if kind_.startswith("asset") else "New" if kind_.startswith("text") else {"gain": 0.3} if kind_.startswith("JSON object") else kind_.split(", ")[0] for f, (_, kind_) in about["input"].items() if "required" in kind_ or f == fields[0]}
                    if command == "asset.compare": given["compareWith"] = "Mine"     # comparing an asset with itself is refused for that
                    for dry in (True, False):
                        b = s.run(command, write="Only reads." not in about["about"], dry=dry, **given); tried += 1
                        need(not b["ok"], f"{command} used a file that nobody allowed: {json.dumps(b)[:300]}")
                        need("PRIVATE-MARK" not in json.dumps(b), f"{command} shows what is in it")
                        codes.add(b["error"]["code"])
                need(codes & {"asset.notAllowed", "asset.linked"}, f"{command} is refused, but only with {', '.join(sorted(codes))}")
                closed.append(command)
            for way in (["--dry-run"], []):
                g.bad("asset.notAllowed", "project", "export", "--profile", "generic", "--name", "All", *way, project=project)
        for folder, _, names in os.walk(project):
            for n in names: need(b"PRIVATE-MARK" not in (Path(folder) / n).read_bytes(), f"what is in it was copied to {folder}/{n}")

        # Only a person allows or links one, and nobody is at a terminal here.
        path = str(private / f"{kinds[0]}.secret")
        g.bad("approval.required", "asset", "allow", f"Received-{kinds[0]}", path, project=project)
        own = private / "Own.hapticrules"; shutil.copyfile(project / "Assets/Mine.hapticrules", own)
        g.bad("approval.required", "asset", "link", own, project=project)
        dry = g.good("asset", "link", own, "--dry-run", project=project)
        need(dry.result["linked"] is True and dry.result["path"] == str(own), f"the link would be another: {dry}")
        need("Own" not in {a["name"] for a in g.good("asset", "list", project=project).result["assets"]}, "it was linked without a person")
        return f"{len(closed)} commands closed for {len(kinds)} kinds, {tried} tries over MCP"

    def refused_is_refused(self):
        if not getattr(self, "codes", None): raise Skipped("the check before this one stopped early")
        need(not self.ghosts, f"{len(self.ghosts)} refused commands are in the project's history as if they were done: {', '.join(self.ghosts[:5])}")
        # Whichever code: a change that came in the middle of a save is refused with asset.changedOutside too.
        return f"refused with {', '.join(sorted(self.codes))}"

    # Bad use

    def bad_use(self):
        g, project, tried = self.tool, self.tool.project("Bad"), 0
        g.good("haptic", "create", "Good", project=project)
        before = snapshot(project)
        wrong = [("usage.unknownCommand", ["frob"]), ("usage.unknownCommand", ["haptic", "frob"]), ("usage.noVerb", ["haptic"]), ("usage.noCommand", []),
                 ("usage.missing", ["haptic", "create"]), ("usage.missing", ["haptic", "set", "Good", "gain"]), ("usage.missingValue", ["haptic", "create", "X", "--from"]),
                 ("usage.wrongType", ["asset", "preview", "Good", "--maxPixel", "wide"]), ("usage.wrongType", ["job", "status", "one"]), ("usage.wrongType", ["job", "list", "--active=maybe"]),
                 ("usage.outOfRange", ["asset", "preview", "Good", "--maxPixel", "5"]), ("usage.outOfRange", ["job", "status", "0"]), ("usage.wrongType", ["job", "status", "99999999999999999999"]),
                 ("usage.badChoice", ["haptic", "render", "Good", "--format", "zip"]), ("usage.unknownField", ["haptic", "create", "X", "--colour", "red"]),
                 ("usage.repeated", ["haptic", "create", "X", "--name", "Y"]), ("usage.tooMany", ["haptic", "inspect", "Good", "more"]), ("usage.fileNotFound", ["haptic", "create", "X", "--from", "nothing.hapticrules"]),
                 ("usage.badChoice", ["mcp", "--modules", "nothing"]), ("usage.unknownField", ["mcp", "--port", "80"]), ("usage.unknownField", ["mcp", "--dry-run"])]
        for code, args in wrong: g.bad(code, *args, project=project, exit=64); tried += 1
        for code, args in (("asset.notFound", ["haptic", "inspect", "Nobody"]), ("job.notFound", ["job", "status", "77"]), ("asset.unknownKind", ["asset", "import", self.box / "in/picture.png"]),
                           ("asset.exists", ["haptic", "create", "Good"]), ("asset.exists", ["haptic", "create", "good"]), ("project.nothingToRedo", ["project", "redo"]),
                           ("project.exists", ["project", "init", project])):
            g.bad(code, *args, project=project); tried += 1
        for m in self.makers() + ["material"]:
            for name in ("a/b", "tail ", " head", ".dot", "..", "", "line\nbreak", "x" * 300):
                args = ["material", "import", self.box / "in/picture.png", f"--name={name}", "--size", "64"] if m == "material" else [m, "create", f"--name={name}"]
                g.bad(("usage.badName", "asset.badName", "usage.missingValue", "usage.missing", "asset.exists"), *args, project=project); tried += 1
        need(snapshot(project) == before, f"refused commands left files: {differences(before, snapshot(project))}")
        need(not list((project / ".gametools/staging").iterdir()), "refused commands left staged files")
        # In plain text the message goes to standard error and nothing to standard output.
        a = g.plain("haptic", "create", "a/b", "--project", project)
        need(a.code == 64 and not a.out and a.err.startswith("error: "), f"plain text: {a}")
        return f"{tried} mistakes"

    def lost_output(self):
        """Nobody can read the answer: standard output is closed, or its reader has left."""
        g, project = self.tool, self.tool.project("Output")
        def run(line):
            return subprocess.run(["/bin/bash", "-c", line, "bash", g.path, str(project)], cwd=g.box, env=g.env, stdin=subprocess.DEVNULL, capture_output=True, timeout=60)
        g.good("haptic", "create", "Good", project=project)
        before = snapshot(project)
        for what, line in (("a closed output", '"$1" asset list --project "$2" >&-'), ("a reader that left", 'trap "" PIPE; (sleep 0.5; exec "$1" docs commands) | true; exit ${PIPESTATUS[0]}')):
            a = run(line)
            need(a.returncode == 1 and b"could not be written" in a.stderr, f"{what}: exit {a.returncode}, {a.stderr[-300:]}")
        a = run('"$1" asset list --project "$2" >&- 2>&-')
        need(a.returncode == 1, f"both outputs closed: exit {a.returncode}")
        a = run('"$1" asset inspect Nobody --project "$2" 2>&-')
        need(a.returncode == 1 and not a.stdout, f"closed standard error: exit {a.returncode}, {a.stdout[-300:]}")
        need(snapshot(project) == before, "the answer went into a file of the project")

    def bad_folders(self):
        g, empty = self.tool, self.box / "Empty"
        empty.mkdir()
        g.bad("project.notFound", "asset", "list", project=empty); need(not list(empty.iterdir()), "a refused command left files in a plain folder")
        g.bad("project.notFound", "asset", "list", project=self.box / "Nowhere")
        g.bad("usage.noProject", "asset", "list", cwd=empty, exit=64)
        for more in ({"project": empty}, {"project": self.box / "Nowhere"}, {"cwd": empty}): g.bad("usage.noProject", "mcp", exit=64, **more)
        g.bad("project.unreadable", "asset", "list", project=self.broken("Broken", "{"))
        g.bad("project.unsafePath", "asset", "list", project=self.broken("Unsafe", change=lambda d: d["assets"][0].update(path="../Empty/x")))
        g.bad("project.newerVersion", "asset", "list", project=self.broken("Newer", change=lambda d: d.update(schemaVersion=99)))
        locked, sealed = self.tool.project("Locked"), self.box / "Sealed"
        g.good("haptic", "create", "Good", project=locked); sealed.mkdir()
        folders = [locked, *[p for p in locked.rglob("*") if p.is_dir()], sealed]
        for p in folders: p.chmod(0o555)
        try:
            before = snapshot(locked, hidden=True)
            for args in (["haptic", "create", "New"], ["haptic", "set", "Good", "gain", "0.4"], ["haptic", "render", "Good"], ["project", "undo"], ["asset", "rename", "Good", "Better"]):
                g.bad("disk.failed", *args, project=locked, exit=1)
            need(snapshot(locked, hidden=True) == before, "a read-only project changed")
            g.bad("disk.failed", "project", "init", sealed / "In", exit=1)
            g.bad("disk.failed", "project", "init", sealed, exit=1)
            reads = g("asset", "list", project=locked)
        finally:
            for p in folders: p.chmod(0o755)
        g.good("haptic", "set", "Good", "gain", "0.4", project=locked)
        return "reading a read-only project " + ("works" if reads.ok else f"is refused ({reads.error})")

    def broken(self, name, text=None, change=None):
        project = self.tool.project(name)
        self.tool.good("haptic", "create", "Good", project=project)
        file = project / "project.json"
        if change: d = json.loads(file.read_text()); change(d); text = json.dumps(d)
        file.write_text(text)
        return project

    # At the end

    def own_place(self):
        g = self.tool
        need(not workers(self.box), "a worker is still running")
        need(not any((self.box / "home").rglob("*")), f"it wrote to the home folder: {[str(p.relative_to(self.box)) for p in (self.box / 'home').rglob('*')][:5]}")
        for project in self.box.glob("*/project.json"):
            if project.parent.name in ("Broken", "Unsafe", "Newer"): continue
            a = g.good("project", "info", project=project.parent)
            need(not (project.parent / ".gametools/journal.json").exists(), f"{project.parent.name} has an unfinished save")
            need(a.result["jobs"] == 0, f"{project.parent.name} has open jobs")
        return "state folder and project folders only"

    def coverage(self):
        """Which commands were never run with success through the shell."""
        g = self.tool
        g.good("version")
        self.not_run |= {"job.approve": "only a person may run it", "asset.allow": "only a person may run it", "asset.link": "needs a person's approval; the refusal was checked", "asset.remove": "needs a person's approval; the refusal was checked"}
        project = self.box / "Whole"
        if not (project / "project.json").exists(): raise Skipped("the other checks didn't run")
        g.bad("approval.required", "asset", "remove", "My terrain", project=project)
        g.good("asset", "remove", "My terrain", "--dry-run", project=project)
        for c in self.jobs(): self.not_run.setdefault(c, "never approved; the waiting was checked")
        self.not_run.setdefault("job.result", "needs a finished job; the refusal was checked")
        left = sorted(set(self.commands) - g.ran - set(self.not_run))
        if "light.export" not in g.ran: self.not_run["light.export"] = "needs a finished bake; the refusal was checked"
        if not self.samples.joinpath("Neural Texture Studio").exists():
            for c in ("inspect", "preview", "decode", "report"): self.not_run[f"texture.{c}"] = "no sample file; pass --samples"
        left = [c for c in left if c not in self.not_run]
        need(not left, f"no check ran {', '.join(left)}")
        return f"{len(set(self.commands) & g.ran)} of {len(self.commands)} commands ran"


def one_form(name): return unicodedata.normalize("NFC", name)


def differences(a, b): return ", ".join(sorted(f for f in a.keys() | b.keys() if a.get(f) != b.get(f))[:6])


def workers(box):
    """Worker processes of this run. Their job folder is inside the temporary folder."""
    out = subprocess.run(["ps", "-axo", "pid=,command="], capture_output=True, text=True).stdout
    return [l for l in out.splitlines() if " worker " in l and str(box) in l]


def check_origin(answer, project, asset, within=""):
    """Each written file has an origin file beside it or beside a folder around it, and the origin says enough."""
    paths = [f["path"] for f in answer.outputs if one_form(f["path"]).startswith(one_form(within))]
    # A tool may put an origin file of its own among its files. That one is content.
    ours = lambda p: json.loads((Path(project) / p).read_text()).get("format") == "gametools.origin"
    notes = [p for p in paths if p.endswith("origin.json") and ours(p)]
    need(notes, f"no origin file: {answer}")
    for p in paths:
        around = [p, *[str(x) for x in Path(p).parents]]
        need(p in notes or any(a + ".origin.json" in notes or f"{a}/origin.json" in notes for a in around), f"{p} has no origin file: {notes}")
    for note in notes:
        o = json.loads((Path(project) / note).read_text())
        need(o.get("tool", {}).get("id") and o["tool"].get("version") and o.get("command"), f"{note} doesn't name the tool, version and command")
        need(o.get("commercialUse") in ("yes", "no", "unknown") and isinstance(o.get("licenses"), list), f"{note} lacks licenses or commercial use")
        need(any(s["asset"] == asset["id"] and s["sha256"] == asset["sha256"] for s in o.get("sources", [])), f"{note} doesn't name its source")


def own_copy(program, box):
    """The program and what it reads beside it, in this run's folder. On APFS the copy takes no space."""
    if any(p.suffix == ".app" for p in program.parents): return program
    place = box / "program"; place.mkdir()
    beside = [*program.parent.glob("*.bundle"), *(program.parent / n for n in ("PackageFrameworks", "Runtime", "MotionRuntime"))]
    subprocess.run(["/bin/cp", "-cR", program, *(p for p in beside if p.exists()), place], check=True)
    return place / program.name


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("gametools", type=Path)
    p.add_argument("--samples", type=Path, default=REPO.parent, help="folder that holds the tool repositories, for a few read-only sample files")
    p.add_argument("--only", help="run only the checks whose name contains this")
    p.add_argument("--keep", action="store_true", help="keep the temporary folder")
    o = p.parse_args()
    program = o.gametools.resolve()
    if not os.access(program, os.X_OK) or program.is_dir(): p.error(f"{program} is not a program")
    box = Path(tempfile.mkdtemp(prefix="gametools-accept-")).resolve()

    def clean():
        if o.keep: return print(f"kept: {box}")
        for folder, folders, _ in os.walk(box):
            for f in folders:
                if not os.path.islink(os.path.join(folder, f)): os.chmod(os.path.join(folder, f), 0o755)
        shutil.rmtree(box)
    atexit.register(clean)

    c = Checks(Program(own_copy(program, box), box), box, o.samples)
    c.commands = read_document(c.tool.plain("docs", "commands").out)
    checks = [("1.1 docs/COMMANDS.md is what the program prints", c.the_document), ("1.1 help has the same commands and fields", c.the_help),
              ("1.1 MCP has the same commands and fields", c.the_tools)]
    checks += [(f"tool {m}: make, inspect, check, change, preview, export, undo", {"texture": c.texture, "link": c.link}.get(m, lambda m=m: c.one_tool(m))) for m in c.modules()]
    checks += [("project export: every tool, two profiles", c.whole_project), ("the shell and MCP write the same bytes", c.same_over_mcp),
               ("versions, variations and compare", c.versions),
               ("1.6 two commands at once both land", c.two_at_once), ("1.7 paths outside the project are refused over MCP", c.outside_paths),
               ("a received project can't name files outside it", c.linked_files),
               ("1.8 training from MCP waits for approval", c.training_waits), (f"MCP {OLD}", c.old_protocol), (f"MCP {NEW}", c.new_protocol),
               ("1.8 no MCP call takes 30 seconds", c.quick_calls), ("2.4 a file changed outside 100 times", c.outside_changes),
               ("2.4 a refused command leaves no step", c.refused_is_refused), ("names keep one Unicode spelling", c.one_spelling),
               ("2.5 a saved file opens again with its history", c.history), ("bad use: commands, values, names", c.bad_use), ("bad use: folders", c.bad_folders), ("bad use: nobody reads the answer", c.lost_output),
               ("writes only where it should", c.own_place), ("every command was run", c.coverage)]
    skipped = {"1.2, 1.3 compared with the separate tools": "their own programs and a real training are needed; the unit tests compare exports",
               "1.4, 1.5 killed while saving or training": "covered by the unit tests; a training needs a person's approval",
               "1.6 two GPU jobs": "needs a person's approval", "1.9 a real Claude Code session": "needs a signed-in Claude",
               "2.1, 2.2, 2.3, 2.6, 2.7 in the app": "need the window and a person", "2.5 opened in the separate app": "needs a window"}
    if o.only: checks, skipped = [x for x in checks if o.only.lower() in x[0].lower()], {}
    count, began = {"passed": 0, "failed": 0, "skipped": 0}, time.monotonic()

    def line(result, name, seconds, note):
        count[result] += 1
        print(f"{result:<8}{seconds:6.1f} s  {name}" + (f": {' '.join(str(note).split())}" if note else ""), flush=True)
    for name, run in checks:
        start = time.monotonic()
        try: result, note = "passed", run()
        except Skipped as why: result, note = "skipped", why
        except Failed as why: result, note = "failed", why
        except Exception as why:      # an answer of another shape than expected
            lines = [f.lineno for f in traceback.extract_tb(why.__traceback__) if f.filename == __file__]
            result, note = "failed", f"{type(why).__name__}: {why} (acceptance.py line {lines[-1]})"
        line(result, name, time.monotonic() - start, note)
    for name, why in skipped.items(): line("skipped", name, 0, why)
    if not o.only:
        for name, why in sorted(c.not_run.items()): line("skipped", f"run {name} to the end", 0, why)
    print(f"{count['passed']} passed, {count['failed']} failed, {count['skipped']} skipped in {time.monotonic() - began:.0f} s")
    return 1 if count["failed"] else 0


if __name__ == "__main__": sys.exit(main())
