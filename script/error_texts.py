#!/usr/bin/env python3
"""Finds the English text of every error and warning in GTCore and the tool modules, and what is not translated yet.

The core and the tools write them in English, with names filled in. The app shows them in the person's language: it
looks for the form, "The file of %@ is missing.", in Sources/App/Resources/Errors.xcstrings. See ErrorText.swift.
A form without a Japanese text fails a test in AppTests.

error_texts.py            lists forms without a Japanese text, texts that lose or change a %@, and entries that nothing uses
error_texts.py --forms    lists every form as JSON, with the files that use it
error_texts.py --write    adds the missing forms with an empty text to fill in, and removes what is not used

What counts: the message and the next step of CommandError(…), the text passed to a function that returns a
CommandError, and the next steps by kind of asset(_:kinds:next:); and warnings: lists of sentences, the text that a
function called …warning returns, and what a run gives to its JobExtras.
In the Japanese text, %1$@ stands for the first name as it is, and {1} for a part that is translated too.
Every %@ of the English text must be in it once.
"""
import itertools, json, os, re, sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CATALOG = os.path.join(ROOT, "Sources/App/Resources/Errors.xcstrings")
FOLDERS = ["Sources/GTCore", "Sources/GTModules"]
# Their errors are read in a terminal or by an agent, never in the window.
NOT_IN_THE_WINDOW = {"CommandLineParser.swift", "CommandLineTool.swift", "HelpText.swift", "TerminalApproval.swift",
                     "MCPServer.swift", "MCPSession.swift", "MCPStateless.swift", "MCPTasks.swift"}
# Single words that fill a place in a sentence, such as "Could not %@ %@". They are translated only there.
WORDS = {"undo", "redo", "undoing", "redoing", "Undo", "Redo",
         "waiting for approval", "waitingForApproval", "queued", "running", "paused", "stopping", "done", "failed", "canceled"}
ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "0": "\0", '"': '"', "'": "'", "\\": "\\"}


def closing(text, i):
    """The index after the bracket that closes the one at i. Brackets in strings and comments don't count."""
    depth = 0
    while i < len(text):
        c = text[i]
        if text.startswith("//", i):
            i = text.find("\n", i) if "\n" in text[i:] else len(text)
            continue
        if c == '"' or (c == "#" and re.match(r'#+"', text[i:])):
            i = string(text, i)[1]
            continue
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    raise ValueError("unbalanced brackets")


def string(text, i):
    """The parts of the string literal at i, text or ("code", …), and the index after it."""
    hashes = 0
    while text[i] == "#":
        hashes, i = hashes + 1, i + 1
    long = text.startswith('"""', i)
    quote = '"""' if long else '"'
    end, escape = quote + "#" * hashes, "\\" + "#" * hashes
    i += len(quote)
    parts, now = [], ""
    while not text.startswith(end, i):
        if text.startswith(escape, i):
            i += len(escape)
            if text[i] == "(":
                after = closing(text, i)
                parts += [now, ("code", text[i + 1:after - 1])]
                now, i = "", after
            elif text[i] == "u":
                after = text.index("}", i)
                now, i = now + chr(int(text[i + 2:after], 16)), after + 1
            else:
                now, i = now + ESCAPES.get(text[i], ""), i + 1
        else:
            now, i = now + text[i], i + 1
    return parts + [now], i + len(end)


def split(text, signs):
    """Splits at signs outside brackets and strings. Returns the pieces and the signs between them."""
    pieces, found, start, i = [], [], 0, 0
    while i < len(text):
        c = text[i]
        if c in "([{":
            i = closing(text, i)
        elif c == '"' or re.match(r'#+"', text[i:i + 4]):
            i = string(text, i)[1]
        elif text.startswith("//", i):
            i = text.find("\n", i) if "\n" in text[i:] else len(text)
        else:
            sign = next((s for s in signs if text.startswith(s, i)), None)
            if sign:
                pieces.append(text[start:i])
                found.append(sign)
                i = start = i + len(sign)
            else:
                i += 1
    return pieces + [text[start:]], found


def expression(text, i):
    """The code from i to the end of the line on which all its brackets are closed."""
    start = i
    while i < len(text) and text[i] != "\n":
        if text[i] in "([{":
            i = closing(text, i)
        elif text[i] == '"':
            i = string(text, i)[1]
        elif text[i] in ")]}":
            break
        else:
            i += 1
    return text[start:i]


def forms(code, inside=False):
    """Every text that an expression can give, with %@ for what is only known later. None: no text in it.
    `inside`: a part of a longer text, where the result of a call is only known later."""
    code = code.strip()
    if code.startswith("(") and closing(code, 0) == len(code):
        return forms(code[1:-1], inside)
    pieces, signs = split(code, [" ?? ", " ? ", " : ", " + "])
    if " ?? " in signs:
        return [x for piece in split(code, [" ?? "])[0] for x in (forms(piece, inside) or [])] or None
    if " ? " in signs and " : " in signs:
        rest = split(code, [" ? "])[0]
        sides = split(" ? ".join(rest[1:]), [" : "])[0]
        found = [forms(sides[0], inside), forms(" : ".join(sides[1:]), inside)]
        return [x for f in found for x in (f or [])] or None
    if " + " in signs:
        found = [forms(piece, True) or ["%@"] for piece in split(code, [" + "])[0]]
        if all(f == ["%@"] for f in found):
            return None
        return ["".join(x) for x in itertools.product(*found)]
    if code.startswith('"') or re.match(r'#+"', code):
        parts, end = string(code, 0)
        if end == len(code):
            options = []
            for part in parts:
                if isinstance(part, str):
                    options.append([part])
                else:
                    inner = forms(part[1], True) if " ? " in part[1] and '"' in part[1] else None
                    options.append(inner or ["%@"])
            return ["".join(x) for x in itertools.product(*options)]
    if inside:
        return None
    # A closure or a call around a text, such as map { "Did you mean \($0)?" }.
    found, i = [], 0
    while i < len(code):
        if code[i] == '"' or re.match(r'#+"', code[i:i + 4]):
            end = string(code, i)[1]
            if code[max(0, i - 1)] in "{ " or code[i - 2:i] == "{ ":
                found += forms(code[i:end]) or []
            i = end
        else:
            i += 1
    return found or None


def readable(form):
    """False for names of fields and such, and for a form that is only names and signs."""
    return " " in form.strip() and len(re.findall(r"[A-Za-z]{2,}", form.replace("%@", " "))) > 0


def scan(text):
    found = set()
    makers = set(re.findall(r"func (\w+)\([^\n]*\) -> CommandError\b", text))
    pattern = r"(?<![\w.])(?:[A-Z]\w*\.|self\.|Self\.|\.)?(CommandError" + "".join("|" + m for m in sorted(makers)) + r")\("
    for call in re.finditer(pattern, text):
        line = text[text.rfind("\n", 0, call.start()) + 1:call.start()]
        if "//" in line or line.rstrip().endswith("func"):
            continue
        start = call.end() - 1
        arguments = split(text[start + 1:closing(text, start) - 1], [", ", ",\n"])[0]
        for index, argument in enumerate(arguments):
            label = re.match(r"\s*(\w+):\s", argument)
            if call[1] == "CommandError" and ((index == 0 and not label) or (label and label[1] in ("log", "wrapping"))):
                continue
            value = (argument[label.end():] if label else argument).strip()
            values = [value]
            if re.fullmatch(r"[a-z]\w*", value):   # a text that was put together before
                values = [expression(text, m.end()) for m in re.finditer(rf"\b(?:let|var) {value}(?:: \w+\??)? = ", text)]
            for form in itertools.chain.from_iterable(forms(v) or [] for v in values):
                if readable(form):
                    found.add(form.strip())
    for steps in re.finditer(r"\bkinds: [^\n]* next: \[", text):   # asset(_:kinds:or:next:) takes next steps by kind
        for item in split(text[steps.end():closing(text, steps.end() - 1) - 1], [", "])[0]:
            found.update(form.strip() for form in forms(item.partition(": ")[2]) or [] if readable(form))
    return found | warnings(text)


def warnings(text):
    """Lists of sentences, and what is added to one. Notes on licenses are looked up in Localizable.xcstrings."""
    found = set()
    for start in re.finditer(r'arnings\.append\(|(?<![\w\])])\["|arnings = [^\n]*\{ "', text):
        line = text[text.rfind("\n", 0, start.start()) + 1:start.start()]
        if "//" in line or "icense" in line:
            continue
        i = start.start() + max(start[0].rfind(bracket) for bracket in "([{") if start[0][0] == "a" else start.start()
        for item in split(text[i + 1:closing(text, i) - 1], [", ", ",\n"])[0]:
            for form in forms(item.strip(), True) or []:
                if form.strip().endswith((".", "%@")) and len(re.findall(r"[A-Za-z]{2,}", form.replace("%@", " "))) > 2:
                    found.add(form.strip())
    # What is missing after a job, and other notes on it. See JobExtras.swift.
    for call in re.finditer(r"\bextras\.(?:write|missing|note)\(", text):
        what = split(text[call.end():closing(text, call.end() - 1) - 1], [", ", ",\n"])[0][0].strip()
        found.update(form.strip() for form in forms(what) or [] if readable(form))
    # What a function returns that makes one warning, such as axisWarning(…) -> String?
    for start in re.finditer(r"func \w*[wW]arning\w*\([^)]*\)[^{\n]*-> String\??\s*\{", text):
        body = text[start.end():closing(text, start.end() - 1) - 1]
        for value in re.finditer(r"\breturn (?=\")|\A\s*", body):   # also a body that is one expression
            # The text may go on in the next lines, after a +.
            code = expression(body, value.end())
            while (more := re.match(r"\s*\+ ", body[value.end() + len(code):])):
                code += more[0] + expression(body, value.end() + len(code) + more.end())
            found.update(form.strip() for form in forms(code, True) or [] if readable(form))
    return found


def every():
    where, texts = {}, {}
    for folder in FOLDERS:
        for path, folders, names in os.walk(os.path.join(ROOT, folder)):
            for name in names:
                if name.endswith(".swift") and name not in NOT_IN_THE_WINDOW:
                    file = os.path.join(path, name)
                    with open(file, encoding="utf-8") as f:
                        texts[os.path.relpath(file, ROOT)] = f.read()
    for file, text in sorted(texts.items()):
        for form in scan(text) | set(re.findall(r'\bfailure\("(\w+)"', text)):
            where.setdefault(form, []).append(file)
    for word in WORDS:
        where.setdefault(word, ["script/error_texts.py"])
    return where


def wrong(form, japanese):
    """What is wrong with the names in a Japanese text, or None."""
    places = [int(a or b) for a, b in re.findall(r"%([1-9])\$@|\{([1-9])\}", japanese)]
    plain, count = japanese.count("%@"), form.count("%@")
    if re.search(r"%(?!([1-9]\$)?@)", japanese.replace("%%", "")) and not re.search(r"%(?!@)", form):
        return "it has another kind of placeholder than %@"
    if plain and any(a for a, _ in re.findall(r"%([1-9])\$@|\{([1-9])\}", japanese)):
        return "it mixes %@ and %1$@"
    if sorted(places + list(range(1, plain + 1))) != list(range(1, count + 1)):
        return f"it must have each of the {count} names once"
    return None


def main():
    where = every()
    if "--forms" in sys.argv:
        return print(json.dumps(where, ensure_ascii=False, indent=1, sort_keys=True))
    with open(CATALOG, encoding="utf-8") as f:
        catalog = json.load(f)
    strings = catalog["strings"]
    japanese = {k: v.get("localizations", {}).get("ja", {}).get("stringUnit", {}).get("value", "").strip() for k, v in strings.items()}
    missing, unused = sorted(k for k in where if not japanese.get(k)), sorted(set(strings) - set(where))
    # One line each, for the test.
    for form in missing:
        print(f"{where[form][0]}: no Japanese text for: {form}")
    faults = {form: wrong(form, text) for form, text in japanese.items() if text and form in where}
    for form, fault in sorted(faults.items()):
        if fault:
            print(f"{where[form][0]}: the Japanese text is wrong, {fault}: {form}")
    for form in unused:
        print(f"Errors.xcstrings: nothing uses this any more: {form}")
    if "--write" in sys.argv:
        for form in unused:
            del strings[form]
        for form in missing:
            strings[form] = {"extractionState": "manual", "localizations": {"ja": {"stringUnit": {"state": "new", "value": ""}}}}
        with open(CATALOG, "w", encoding="utf-8") as f:
            f.write(json.dumps(catalog, ensure_ascii=False, indent=2, sort_keys=True))
    sys.exit(1 if missing or unused or any(faults.values()) else 0)


if __name__ == "__main__":
    main()
