#!/usr/bin/env python3
"""Find flow macros that collide in the CHX 350 UI, without a machine.

A message box carries no file or line. The UI (DWC plugin CHX350,
src/plugins/CHX350/flows/) finds the step of an open box by its title and S
mode alone, over every indexed file, and shows that step's Markdown instead of
the box's P text (findStep, store.ts).  In the panel of a running flow it looks
the box up in the flow's step list, which it calculates from the flow's own
steps and those of every file the flow calls with a literal M98 path (stepsOf,
store.ts; currentIndex, FlowPanel.vue).  So these go wrong:

* the same documented title twice in one file: parse.ts drops the second ;;
  block, whatever the modes are
* the same documented title in two files with overlapping modes: a box can show
  the other file's step
* a plain M291 (no ;; block) with the title of a documented step and an
  overlapping mode: it shows that step's text instead of its own P text
* a computed title (R{...}) whose literal parts can spell the title of a
  documented step, with an overlapping mode: the same, at run time
* a ;; block that documents no step: above an M291 without a literal title, or
  above a code line that is no M291 (titleNotLiteral, docWithoutPrompt)
* two flows with the same front matter title: two tiles the operator cannot
  tell apart

Every M291 under macros/, sys/ and filaments/ raises a box that the UI looks up,
so all of them are checked; steps come only from the files the UI indexes.

Modes overlap when they are equal or when one is an expression (S{...}), which
is only known at run time.  Notes do not fail the check unless --strict is
given: findings the modes do tell apart (the Service page still warns about
them, because a UI build older than the mode match, DWC 996717f3, goes by the
title alone), two flows sharing an order on one page (the UI then sorts them by
title), a documented file that a flow calls at more than one place (its steps
stand in the step list once, at the first call, and the panel moves back there
at a later call), and a ;; block in a file the UI does not index.

Two plain M291 with the same title are fine: neither has a step to be mistaken
for.  A computed title is matched by its string literals, anything else in it
standing for any text; one without a literal (R{var.title}) cannot be checked,
and the summary counts those.

The parser follows parse.ts line by line, the file selection scan() and the
step list stepsOf() in store.ts.  When those change, change this too.
"""

from __future__ import annotations

import argparse
import re
import sys
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path

# Limits and file types of the UI's index (store.ts)
MAX_FILE_SIZE = 256 * 1024
MAX_DEPTH = 4
MAX_CALL_DEPTH = 10
SYSTEM_DIRECTORY = "0:/sys"
SKIPPED_EXTENSIONS = re.compile(
    r"\.(png|jpe?g|webp|gif|svg|bmp|ico|bin|uf2|zip|csv|json|html?|css|js|map|txt|md|log)$",
    re.IGNORECASE)
FLOW_PAGES = ("start", "job", "calibrate", "service")
DEFAULT_ORDER = 100.0

# Where the files are that can open a message box, indexed by the UI or not
BOX_SOURCES = ("macros", "sys", "filaments")
# A computed title with more alternatives than this (ternaries) is not checked
MAX_ALTERNATIVES = 64

FRONT_MATTER_FENCE = re.compile(r"^\s*;\s?---\s*$")
DOC_LINE = re.compile(r"^\s*;;")
LINE_NUMBER = re.compile(r"^N\d+\s*", re.IGNORECASE)
M291 = re.compile(r"^M291(?![\d.])", re.IGNORECASE)
M98 = re.compile(r"^M98(?![\d.])", re.IGNORECASE)
META_KEY = re.compile(r"^(title|page|order)\s*:\s*(.*)$")
STRING_LITERAL = re.compile(r'"((?:[^"]|"")*)"')


@dataclass
class Prompt:
    path: str
    line: int
    title: str | None   # None: computed, R{...}; "": no R, the box has no title
    mode: int | None    # None: computed, S{...}
    documented: bool    # a ;; block stands above it, in a file the UI indexes
    expression: str | None = None   # the R{...} of a computed title


@dataclass
class Call:
    line: int
    target: str     # literal P parameter of an M98


@dataclass
class Flow:
    path: str
    title: str
    pages: list[str]
    order: float


@dataclass
class Lost:
    """A ;; block the UI attaches to no step."""
    path: str
    line: int
    reason: str
    error: bool


@dataclass
class SourceFile:
    path: str
    flow: Flow | None
    prompts: list[Prompt]
    calls: list[Call]
    lost: list[Lost]
    indexed: bool

    @property
    def steps(self) -> list[Prompt]:
        """The prompts the UI keeps as steps: documented, a literal title, the first one of that title."""
        titles = set()
        steps = []
        for prompt in self.prompts:
            if prompt.documented and prompt.title and prompt.title.strip() and prompt.title not in titles:
                titles.add(prompt.title)
                steps.append(prompt)
        return steps


@dataclass
class Entry:
    """A line of a flow's step list."""
    path: str
    step: Prompt
    via: list[str]      # called flows the step sits in, outermost first


# --------------------------------------------------------------------------
# Parser, see parse.ts
# --------------------------------------------------------------------------

def split_comment(line: str) -> str:
    """The code part of a line: a ';' inside a string starts no comment."""
    in_string = False
    for i, c in enumerate(line):
        if c == '"':
            in_string = not in_string
        elif c == ";" and not in_string:
            return line[:i]
    return line


def normalise_code(code: str) -> str:
    """Strip indentation, a deployed line number and a checksum or CRC."""
    text = LINE_NUMBER.sub("", code.strip())
    in_string = False
    depth = 0
    for i, c in enumerate(text):
        if c == '"':
            in_string = not in_string
        elif not in_string:
            if c == "{":
                depth += 1
            elif c == "}":
                depth = max(0, depth - 1)
            elif c == "*" and depth == 0:
                text = text[:i]
                break
    return text.strip()


def parse_parameters(args: str) -> dict[str, tuple[str, str]]:
    """Parameters as letter -> (kind, value), kind: string, expression or bare."""
    result = {}
    i = 0
    n = len(args)
    while i < n:
        c = args[i]
        if not (c.isascii() and c.isalpha()):
            i += 1
            continue
        letter = c.upper()
        i += 1
        if i < n and args[i] == '"':
            value = []
            i += 1
            while i < n:
                if args[i] == '"':
                    if i + 1 < n and args[i + 1] == '"':
                        value.append('"')
                        i += 2
                        continue
                    i += 1
                    break
                value.append(args[i])
                i += 1
            result[letter] = ("string", "".join(value))
        elif i < n and args[i] == "{":
            start = i
            depth = 0
            in_string = False
            while i < n:
                ch = args[i]
                if ch == '"':
                    in_string = not in_string
                elif not in_string:
                    if ch == "{":
                        depth += 1
                    elif ch == "}":
                        depth -= 1
                        if depth == 0:
                            i += 1
                            break
                i += 1
            result[letter] = ("expression", args[start:i])
        else:
            start = i
            while i < n and args[i] in "-+0123456789.:":
                i += 1
            result[letter] = ("bare", args[start:i])
    return result


def yaml_scalar(text: str) -> str:
    """The value of a one-line YAML scalar, the only form the flows use."""
    text = text.strip()
    match = re.match(r'"((?:[^"\\]|\\.)*)"', text)
    if match:
        return re.sub(r"\\(.)", r"\1", match.group(1))
    match = re.match(r"'((?:[^']|'')*)'", text)
    if match:
        return match.group(1).replace("''", "'")
    return re.split(r"\s#", text, maxsplit=1)[0].strip()


def parse_front_matter(body: list[str], path: str) -> Flow | None:
    """Title, pages and order; None without a title, as in the UI.

    Reads flat 'key: value' lines, 'page: [a, b]' and a '- a' list below 'page:'.
    That is all a flow's front matter needs, and it keeps the tool stdlib only.
    """
    title = None
    pages = []
    order = DEFAULT_ORDER
    in_page_list = False
    for line in body:
        item = re.match(r"^\s*-\s+(.*)$", line)
        if in_page_list and item:
            pages.append(yaml_scalar(item.group(1)))
            continue
        in_page_list = False
        match = META_KEY.match(line)
        if not match:
            continue
        key, value = match.groups()
        value = value.strip()
        if key == "title":
            title = yaml_scalar(value).strip()
        elif key == "order":
            try:
                order = float(yaml_scalar(value))
            except ValueError:
                pass
        elif value.startswith("["):
            pages = [yaml_scalar(p) for p in value.strip("[] ").split(",") if p.strip()]
        elif value:
            pages = [yaml_scalar(value)]
        else:
            in_page_list = True
    if not title:
        return None
    pages = [p for p in FLOW_PAGES if p in pages]
    return Flow(path, title, pages, order)


def parse_file(text: str, path: str, indexed: bool = True) -> SourceFile:
    """Parse a macro; a file the UI does not index has no flow and no steps."""
    lines = [line[:-1] if line.endswith("\r") else line for line in text.split("\n")]
    index = 0
    while index < len(lines) and not lines[index].strip():
        index += 1

    # Front matter: '; ---' on the first line that is not blank, closed by the next '; ---'
    flow = None
    if index < len(lines) and FRONT_MATTER_FENCE.match(lines[index]):
        start = index
        body = []
        closed = False
        index += 1
        while index < len(lines):
            line = lines[index]
            if FRONT_MATTER_FENCE.match(line):
                closed = True
                index += 1
                break
            trimmed = line.lstrip()
            if trimmed and not trimmed.startswith(";"):
                break
            body.append(re.sub(r"^ ", "", re.sub(r"^;", "", trimmed)))
            index += 1
        if closed:
            flow = parse_front_matter(body, path) if indexed else None
        else:
            index = start + 1

    prompts = []
    calls = []
    lost = []

    def lose(line: int, reason: str) -> None:
        if indexed:
            lost.append(Lost(path, line, reason + ", so it documents no step (parse.ts)", True))
        else:
            lost.append(Lost(path, line, "the UI does not index this file, so the ;; block documents nothing", False))

    doc_line = None     # first line of the pending ;; block
    for number, line in enumerate(lines[index:], index + 1):
        if DOC_LINE.match(line):
            if doc_line is None:
                doc_line = number
            continue
        code = normalise_code(split_comment(line))
        if not code:
            # Blank line or plain comment: a pending block stays attached to the next code line
            continue
        documented = doc_line is not None
        match = M291.match(code)
        if match:
            params = parse_parameters(code[match.end():])
            kind, title = params.get("R", ("string", ""))     # no R: the box has no title
            kind_s, value_s = params.get("S", ("bare", "1"))    # no S: 1, as in RRF
            mode = int(value_s) if kind_s == "bare" and value_s.isdigit() else None
            literal = kind == "string"
            prompts.append(Prompt(path, number, title if literal else None, mode, documented and indexed,
                                  title if kind == "expression" else None))
            if documented and not (literal and title.strip()):
                lose(number, 'this M291 has a ;; block but no literal title R"..." the UI could match')
            elif documented and not indexed:
                lose(doc_line, "")
        else:
            match = M98.match(code)
            if match:
                kind, target = parse_parameters(code[match.end():]).get("P", ("", ""))
                if kind == "string":
                    calls.append(Call(number, target))
            if documented:
                lose(doc_line, "the ;; block stands above a code line that is no M291")
        doc_line = None
    if doc_line is not None:
        lose(doc_line, "the ;; block has no M291 below it")
    return SourceFile(path, flow, prompts, calls, lost, indexed)


# --------------------------------------------------------------------------
# Which files the UI reads, see scan() in store.ts
# --------------------------------------------------------------------------

def visit(directory: Path, depth: int):
    if not directory.is_dir():
        return
    for item in sorted(directory.iterdir()):
        if item.is_dir():
            if depth < MAX_DEPTH:
                yield from visit(item, depth + 1)
        elif not SKIPPED_EXTENSIONS.search(item.name) and item.stat().st_size <= MAX_FILE_SIZE:
            yield item


def indexed_files(root: Path):
    for directory in ("macros", "sys/meltingplot", "sys/overrides/flows"):
        yield from visit(root / directory, 0)
    # The system macros raise prompts too, but only the files directly in sys/ are indexed
    yield from visit(root / "sys", MAX_DEPTH)


def box_source_files(root: Path):
    """Every file that can open a message box: the index and whatever else RRF runs."""
    for directory in BOX_SOURCES:
        base = root / directory
        if base.is_dir():
            for item in sorted(base.rglob("*")):
                if item.is_file() and not SKIPPED_EXTENSIONS.search(item.name):
                    yield item


def read_tree(root: Path) -> dict[str, SourceFile]:
    files = {}
    for indexed, paths in ((True, indexed_files(root)), (False, box_source_files(root))):
        for path in paths:
            name = path.relative_to(root).as_posix()
            if name not in files:
                text = path.read_bytes().decode("utf-8", errors="replace")
                files[name] = parse_file(text, name, indexed)
    return files


# --------------------------------------------------------------------------
# A flow's step list, see stepsOf() and callTarget() in store.ts
# --------------------------------------------------------------------------

def combine(base: str, path: str) -> str:
    """Path.combine of DWC for two elements."""
    if path.startswith("/") or re.search(r"(\d)+:.*", path):
        return path[:-1] if path.endswith("/") else path
    return base + "/" + (path[:-1] if path.endswith("/") else path)


def call_target(files: dict[str, SourceFile], target: str) -> SourceFile | None:
    """The indexed file an M98 runs; a relative path starts in the system directory."""
    if target.startswith("/"):
        absolute = "0:" + target
    elif re.match(r"^\d+:", target):
        absolute = target
    else:
        absolute = combine(SYSTEM_DIRECTORY, target)
    if not absolute.startswith("0:/"):
        return None
    file = files.get(absolute[3:])
    return file if file is not None and file.indexed else None


def step_list(files: dict[str, SourceFile], path: str) -> tuple[list[Entry], set[str]]:
    """The steps of a flow and of the files it calls, in the UI's order, and the files it reached.

    A file is listed at its first call only, and calls are followed up to RRF's
    10 nested macros, as in the UI.
    """
    entries = []
    visited = set()

    def walk(file: SourceFile, via: list[str], depth: int) -> None:
        visited.add(file.path)
        items = sorted([(step.line, step, None) for step in file.steps]
                       + [(call.line, None, call) for call in file.calls], key=lambda item: item[0])
        for _, step, call in items:
            if step is not None:
                entries.append(Entry(file.path, step, via))
                continue
            target = call_target(files, call.target)
            if target is not None and target.path not in visited and depth < MAX_CALL_DEPTH:
                walk(target, via + [target.path] if target.flow else via, depth + 1)

    walk(files[path], [], 1)
    return entries, visited


# --------------------------------------------------------------------------
# What a computed title can read
# --------------------------------------------------------------------------

def top_level(text: str):
    """(index, character) of every character outside strings and brackets."""
    depth = 0
    in_string = False
    for i, c in enumerate(text):
        if c == '"':
            in_string = not in_string     # "" toggles twice
        elif in_string:
            continue
        elif c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
        elif depth == 0:
            yield i, c


def encloses(text: str) -> bool:
    """Whether the bracket at the start closes at the very end."""
    if not text.startswith("("):
        return False
    depth = 0
    in_string = False
    for i, c in enumerate(text):
        if c == '"':
            in_string = not in_string
        elif in_string:
            continue
        elif c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
            if depth == 0:
                return i == len(text) - 1
    return False


def expand(text: str) -> list[list[str | None]] | None:
    """The values an expression can render: per alternative, literal parts and None for any text.

    Follows string concatenation (^), brackets and the ternary operator; any
    other operand can render any text.  None when there are too many alternatives.
    """
    text = text.strip()
    while encloses(text):
        text = text[1:-1].strip()
    question = next((i for i, c in top_level(text) if c == "?"), None)
    if question is not None:
        rest = text[question + 1:]
        nested = 0
        colon = None
        for i, c in top_level(rest):
            if c == "?":
                nested += 1
            elif c == ":":
                if nested == 0:
                    colon = i
                    break
                nested -= 1
        if colon is None:
            return [[None]]
        first, second = expand(rest[:colon]), expand(rest[colon + 1:])
        if first is None or second is None or len(first) + len(second) > MAX_ALTERNATIVES:
            return None
        return first + second
    operands = []
    start = 0
    for i, c in top_level(text):
        if c == "^":
            operands.append(text[start:i])
            start = i + 1
    operands.append(text[start:])
    if len(operands) == 1:
        match = STRING_LITERAL.fullmatch(text)
        if match:
            return [[match.group(1).replace('""', '"')]]
        return [[None]]
    alternatives = [[]]
    for operand in operands:
        values = expand(operand)
        if values is None:
            return None
        alternatives = [a + b for a in alternatives for b in values]
        if len(alternatives) > MAX_ALTERNATIVES:
            return None
    return alternatives


def title_pattern(expression: str) -> re.Pattern | None:
    """A pattern of every title R{...} can read; None when it can read anything."""
    body = expression.strip()
    if body.startswith("{") and body.endswith("}"):
        body = body[1:-1]
    alternatives = expand(body)
    if alternatives is None or any(all(not part for part in alternative) for alternative in alternatives):
        return None
    return re.compile("|".join("".join(".*" if part is None else re.escape(part) for part in alternative)
                               for alternative in alternatives), re.DOTALL)


# --------------------------------------------------------------------------
# The checks
# --------------------------------------------------------------------------

def modes_overlap(a: Prompt, b: Prompt) -> bool:
    return a.mode is None or b.mode is None or a.mode == b.mode


def describe(prompt: Prompt) -> str:
    mode = "S{...}" if prompt.mode is None else f"S{prompt.mode}"
    if prompt.title is None:
        kind = "computed " + (prompt.expression or "")
    else:
        kind = "documented" if prompt.documented else "plain"
    return f"{mode}  {kind}"


def table(places: list[Prompt]) -> list[str]:
    width = max(len(f"{p.path}:{p.line}") for p in places)
    return [f"    {p.path}:{p.line}".ljust(width + 6) + describe(p) for p in places]


def check_title(places: list[Prompt]) -> tuple[list[str], bool]:
    """What is wrong with the prompts of one title, and whether that is an error."""
    steps = [p for p in places if p.documented]
    if not steps or len(places) == 1:
        return [], False

    paths = [p.path for p in steps]
    twice = len(set(paths)) < len(paths)
    other_file = shared_plain = False
    for step in steps:
        for other in places:
            if other is step or not modes_overlap(step, other):
                continue
            if not other.documented:
                shared_plain = True
            elif other.path != step.path:
                other_file = True

    reasons = []
    if twice:
        reasons.append("documented twice in one file, the UI drops the second block")
    if other_file:
        reasons.append("documented in several files, a box can show the other file's step")
    if shared_plain:
        reasons.append("a plain M291 shows the documented step's text instead of its own")
    if reasons:
        return reasons, True
    return ["only the S mode tells these apart"], False


def check_prompts(prompts: list[Prompt]) -> tuple[list[str], list[str]]:
    by_title = defaultdict(list)
    for prompt in prompts:
        # A blank title is no step (parse.ts), and a computed one is checked below
        if prompt.title is not None and prompt.title.strip():
            by_title[prompt.title].append(prompt)

    errors = []
    notes = []
    for title, places in by_title.items():
        reasons, is_error = check_title(places)
        if reasons:
            entry = "\n".join([f'title "{title}": ' + "; ".join(reasons)] + table(places))
            (errors if is_error else notes).append(entry)
    return errors, notes


def check_computed(prompts: list[Prompt]) -> tuple[list[str], list[str], int]:
    """Computed titles that can read the title of a documented step; and how many cannot be checked."""
    steps = [p for p in prompts if p.documented and p.title and p.title.strip()]
    errors = []
    notes = []
    unchecked = 0
    for prompt in prompts:
        if prompt.expression is None:
            continue
        pattern = title_pattern(prompt.expression)
        if pattern is None:
            unchecked += 1
            continue
        hits = [step for step in steps if pattern.fullmatch(step.title)]
        for overlapping in (True, False):
            same = [step for step in hits if modes_overlap(prompt, step) == overlapping]
            if same:
                reason = ("the box shows the documented step's text instead of its own" if overlapping
                          else "only the S mode tells these apart")
                titles = ", ".join(sorted({f'"{step.title}"' for step in same}))
                entry = "\n".join([f"computed title {prompt.expression} can read {titles}: {reason}"]
                                  + table([prompt] + same))
                (errors if overlapping else notes).append(entry)
    return errors, notes, unchecked


def check_lost(files: dict[str, SourceFile]) -> tuple[list[str], list[str]]:
    errors = []
    notes = []
    for file in files.values():
        for lost in file.lost:
            (errors if lost.error else notes).append(f"{lost.path}:{lost.line}: {lost.reason}")
    return errors, notes


def check_flows(flows: list[Flow]) -> tuple[list[str], list[str]]:
    by_title = defaultdict(list)
    by_slot = defaultdict(list)
    for flow in flows:
        by_title[flow.title].append(flow)
        for page in flow.pages:
            by_slot[(page, flow.order)].append(flow)

    errors = []
    for title, same in by_title.items():
        if len(same) > 1:
            errors.append("\n".join([f'flow title "{title}": two tiles the operator cannot tell apart']
                                    + [f"    {f.path}" for f in same]))
    notes = []
    for (page, order), same in by_slot.items():
        if len(same) > 1:
            notes.append("\n".join([f'page "{page}", order {order:g}: the UI sorts these by title']
                                   + [f"    {f.path} ({f.title})" for f in same]))
    return errors, notes


def check_step_lists(files: dict[str, SourceFile], flows: list[Flow]) -> tuple[list[str], int]:
    """Calls that make a box stand for two places of a flow's step list; and the length of all lists.

    The UI lists a file at its first call only.  When a flow calls it at a second
    place, its boxes come up again there and the panel moves back to the first.
    """
    repeated = defaultdict(list)
    count = 0
    for flow in flows:
        entries, reached = step_list(files, flow.path)
        count += len(entries)
        listed = {entry.path for entry in entries}
        sites = defaultdict(list)
        for caller in sorted(reached):
            for call in files[caller].calls:
                target = call_target(files, call.target)
                if target is not None and target.path in listed and target.path != flow.path:
                    sites[target.path].append(f"{caller}:{call.line}")
        for path, places in sites.items():
            if len(places) > 1:
                repeated[(path, tuple(places))].append(f'"{flow.title}"')
    notes = []
    for (path, places), titles in repeated.items():
        flows_text = ("flow " if len(titles) == 1 else "flows ") + ", ".join(titles)
        notes.append("\n".join(
            [f"{path} is called at {len(places)} places by {flows_text}: its steps stand in the "
             "step list once, at the first call, and the panel moves back there at a later call"]
            + [f"    {place}" for place in places]))
    return notes, count


def print_step_lists(files: dict[str, SourceFile], flows: list[Flow]) -> None:
    for flow in sorted(flows, key=lambda f: (f.order, f.title)):
        entries, _ = step_list(files, flow.path)
        pages = ", ".join(flow.pages) or "no tile"
        print(f'flow "{flow.title}" ({flow.path}; {pages}; order {flow.order:g}): {len(entries)} steps')
        for number, entry in enumerate(entries, 1):
            indent = "  " * len(entry.via)
            mode = "S{...}" if entry.step.mode is None else f"S{entry.step.mode}"
            print(f'  {number:3}  {mode:6} {indent}"{entry.step.title}"  {entry.path}:{entry.step.line}')


@dataclass
class Report:
    files: dict[str, SourceFile]
    flows: list[Flow]
    errors: list[str]
    notes: list[str]
    summary: str


def analyse(root: Path) -> Report:
    files = read_tree(root)
    flows = [file.flow for file in files.values() if file.flow is not None]
    prompts = [prompt for file in files.values() for prompt in file.prompts]

    errors = []
    notes = []
    for found_errors, found_notes in (check_prompts(prompts), check_lost(files), check_flows(flows)):
        errors += found_errors
        notes += found_notes
    computed_errors, computed_notes, unchecked = check_computed(prompts)
    list_notes, listed = check_step_lists(files, flows)
    errors += computed_errors
    notes += computed_notes + list_notes

    documented = sum(1 for p in prompts if p.documented)
    computed = sum(1 for p in prompts if p.title is None)
    outside = sum(1 for file in files.values() if not file.indexed for _ in file.prompts)
    summary = (f"{len(flows)} flows ({listed} steps in their step lists), {len(prompts)} M291 "
               f"({documented} documented, {outside} outside the index, {computed} with a computed title, "
               f"{unchecked} of them not checkable): {len(errors)} errors, {len(notes)} notes")
    return Report(files, flows, errors, notes, summary)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(
        description="Find M291 titles and flow tiles that collide in the CHX 350 UI.")
    ap.add_argument("root", nargs="?", type=Path, default=Path(__file__).resolve().parent.parent,
                    help="tree to check, holding macros/ and sys/ (default: this repository)")
    ap.add_argument("--strict", action="store_true", help="fail on notes as well")
    ap.add_argument("-v", "--verbose", action="store_true", help="print every flow's step list first")
    args = ap.parse_args(argv)

    if not (args.root / "macros").is_dir() or not (args.root / "sys").is_dir():
        print(f"error: {args.root} holds no macros/ and sys/", file=sys.stderr)
        return 2

    report = analyse(args.root)
    if args.verbose:
        print_step_lists(report.files, report.flows)
    for entry in report.errors:
        print("error: " + entry)
    for entry in report.notes:
        print("note: " + entry)
    print(report.summary)
    return 1 if report.errors or (args.strict and report.notes) else 0


if __name__ == "__main__":
    sys.exit(main())
