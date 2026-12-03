#!/usr/bin/env python3
"""Worst-case macro nesting depth of the CHX 350 config, without a machine.

RRF runs every macro in a new stack frame of the channel that called it and
refuses a frame beyond MaxStackDepth = 10 (Configuration.h; GCodeBuffer::
PushState).  In SBC mode it then aborts every file on that channel
(GCodes::Push -> AbortPrint), so a macro that nests too deep leaves the machine
half-way through whatever ran: an operating mode not switched, an axis not
homed, heaters on.  This happened on the lab machine on 2026-12-02 (a filament
load with Z not homed: load-procedure.g -> G28 Z -> homez.g -> align-motors.g ->
reload-operating-mode.g -> automatic.g -> M703 -> the profile's config.g again).

This tool builds the call graph from the sources and reports, for every entry
point, the deepest chain the code allows.  It counts the worst case: every
branch of every if/else, whatever the machine state, so a call that only runs
with Z not homed counts as if it always did.

A frame is pushed by (RRF 3.7 GCodes*.cpp, every DoFileMacro):
* M98 P"<file>"; P{...} only when the expression resolves (see below)
* M703 -> filaments/<loaded>/config.g, M701 -> load.g, M702 -> unload.g
  (M701/M702 P0 run no macro)
* G28 -> homeall.g (no axis or every axis) or home<axis>.g per axis
* G29 without S -> mesh.g, G32 -> bed.g
* T -> tfree*.g, tpre*.g, tpost*.g one after the other (T-1 only tfree; a P
  bitmap selects: 1 tfree, 2 tpre, 4 tpost; P0 none)
* M24 -> resume.g, M25/M226 -> pause.g, M600 -> filament-change.g or pause.g,
  M0/M1 -> stop.g or cancel.g, M501 -> config-override.g, M502 -> config.g,
  M401/M402 -> deployprobe.g/retractprobe.g, an M-code without a built-in
  meaning -> sys/M<n>.g
* a blocking M291 (S2 and up, or S{...}) and M120 push a frame without a file:
  they count one level at the line where they stand

M98.1 starts a macro on another channel and pushes nothing here: its target is
an entry point of its own.

A profile's files are folded into one node per file name: filaments/*/config.g
holds the calls of every shipped profile's config.g.  Two more layouts stand
for profiles that exist only on a machine: the one filament-profile/regenerate.g
writes today (read from its echo lines) and the pre-3.7 one, whose config.g,
load.g and unload.g still call the forwarding files.

P{...} expressions: a single string literal is resolved, "0:/filaments/" ^ x ^
"/<file>" means that file of any profile, and everything else must be listed in
EXPRESSION_TARGETS with the file pattern it can reach.  An unlisted expression
is a finding.

What the code guarantees is used, nothing else:
* a call inside "if var.x" (or "if var.x && ...") is skipped when x is false:
  "var x = exists(param.C) ? (param.C != 0) : true" is false when the file is
  called with C0, and so is "var y = var.x && ..." (e-steps and nle called from
  the filament load skip their own homing and prompts that way)
* EXCLUSIONS lists calls that cannot run in a given context, each with its
  proof (RRF refuses M701 without a tool, tpost0.g regenerates before M703, ...).
  An exclusion that no longer applies is a finding, so a stale one is noticed.
The "strict" column of the report leaves EXCLUSIONS out.

Recursion: a call to a file that is already running on the same stack is a
loop.  The walk enters such a file a second time and goes on below it; a file
entered a third time is a recursion nothing in the code stops (an error).  A
loop that the code stops at the second time is reported as a note.  On
2026-12-02 config.g ran a second time inside itself (automatic.g's M703), and
only on-config.g's load flag kept the load from starting again.

Entry points: every operator macro under macros/ (DWC sends M98, depth 1),
every file directly in sys/ (the firmware runs it: config.g, daemon.g,
triggers, events, start/stop/pause/resume/cancel, homing, tool change), the
slicer's calls from a job file, and DWC's own filament menu (M701, M702, M703
on every layout).
"""

from __future__ import annotations

import argparse
import re
import sys
from dataclasses import dataclass, field
from fnmatch import fnmatchcase as fnmatch
from pathlib import Path

MAX_STACK_DEPTH = 10          # RRF MaxStackDepth, src/Config/Configuration.h
DEFAULT_HEADROOM = 0          # frames kept free below MAX_STACK_DEPTH; Tim decides

# P{...} expressions the tool cannot resolve: (file, expression) -> the files the
# expression can name, as glob patterns relative to the tree.  A pattern that
# matches no file in the repository stands for a machine-owned file, which
# counts as one frame that calls nothing.
EXPRESSION_TARGETS: dict[tuple[str, str], tuple[str, ...]] = {
    # filament-profile/find-calibration-file.g "nozzle" -> nozzle-<key>.g
    ("sys/meltingplot/filament-profile/apply-nozzle-file.g", "var.nozzle"):
        ("filaments/*/nozzle-*.g",),
    # find-calibration-file.g config-auto-{esteps,nle,pa}
    ("sys/tpost0.g", "var.auto"):
        ("filaments/*/config-auto-*.g",),
}

@dataclass(frozen=True)
class Exclusion:
    """A call that cannot run in the given context, with the proof.

    caller/callee: glob patterns on node names.  The context narrows it:
    via - every token must be among the parameters of the call that started the
    caller (e.g. "C0"); parent - the node that called the caller; ancestor - any
    node above the caller.  An exclusion states what the code guarantees, never
    what is merely unlikely: a branch that only a failure reaches still counts.
    """
    caller: str
    callee: str
    reason: str
    via: tuple[str, ...] = ()
    parent: str | None = None
    ancestor: str | None = None


EXCLUSIONS: tuple[Exclusion, ...] = (
    Exclusion("sys/bed.g", "sys/home*.g", parent="sys/homez.g",
              reason="homez.g returns before bed.g unless X, Y and U are homed, and bed.g "
                     "homes only an axis that is not"),
    Exclusion("sys/meltingplot/filament/on-unload.g", "sys/t*.g", ancestor="*/unload.g",
              reason="M702 refuses without a selected tool (GCodes::UnloadFilament), so "
                     "on-unload.g selects T0 only when called from the console"),
    Exclusion("sys/meltingplot/filament/on-config.g", "sys/meltingplot/filament/load-procedure.g",
              ancestor="sys/meltingplot/filament/on-config.g",
              reason="on-config.g clears filament_load_pending[tool] before it calls "
                     "load-procedure.g, and only on-load.g (load.g, M701) and macro "
                     "load-filament set it, neither below on-config.g (one tool: with T1 a "
                     "flag of the other tool could still be pending)"),
    Exclusion("sys/meltingplot/filament/on-config.g", "sys/meltingplot/filament/load-procedure.g",
              ancestor="sys/meltingplot/ce-declaration/operating-mode/automatic.g",
              reason="automatic.g sets filament_config_only[state.thisInput] around its M703, "
                     "and on-config.g starts no load while its channel's entry is set; only "
                     "on-load.g (load.g, M701) and macro load-filament clear it, neither below "
                     "automatic.g"),
    Exclusion("sys/meltingplot/filament/on-config.g", "sys/meltingplot/filament/load-procedure.g",
              ancestor="sys/tpost0.g",
              reason="tpost0.g clears the tool's filament_load_pending before its M703, and "
                     "nothing below a tool change runs M701"),
    Exclusion("sys/tpost0.g", "<pre-3.7 layout>/config.g",
              reason="tpost0.g regenerates the loaded profile (filament-profile/regenerate.g) "
                     "right before its M703"),
    Exclusion("macros/meltingplot/maintenance/change-filament", "<pre-3.7 layout>/config.g",
              reason="change-filament regenerates the profile before its M701 and M703"),
    Exclusion("macros/meltingplot/maintenance/change-filament", "<pre-3.7 layout>/load.g",
              reason="change-filament regenerates the profile before its M701 (the name has "
                     "a temps.g, so load.g is written too)"),
    Exclusion("macros/meltingplot/calibration/nle", "sys/home*.g",
              ancestor="sys/meltingplot/filament/load-procedure.g",
              reason="load-procedure.g ends the load unless every axis homed after its own "
                     "homing, and nothing in the load path unhomes an axis (no M18/M84)"),
    Exclusion("sys/meltingplot/filament/unload-procedure.g", "sys/home*.g",
              ancestor="sys/meltingplot/filament/load-procedure.g",
              reason="load-procedure.g ends the load unless every axis homed after its own "
                     "homing, and nothing in the load path unhomes an axis (no M18/M84)"),
    Exclusion("sys/meltingplot/filament/on-load.g", "sys/t*.g", ancestor="*/load.g",
              reason="M701 refuses without a selected tool (GCodes::LoadFilament), so "
                     "on-load.g selects T0 only when called from the console"),
)

# Calls a job file makes (slicer start/end G-code, timelapse): depth 1 on the
# File channel, whose base frame is the job file itself.
JOB_FILE_CALLS = (
    "sys/meltingplot/print_start",
    "sys/meltingplot/print_end",
    "sys/meltingplot/print/prepare.g",
    "sys/meltingplot/print/finish.g",
    "sys/meltingplot/timelapse/take-photo.g",
)

# The profile layout before 3.7 (regenerate_filament_config.g at ad8ffb8^):
# profiles generated then keep it until tpost0.g regenerates them.
LEGACY_LAYOUT = {
    "config.g": ("filaments/*/config-override.g",
                 "sys/meltingplot/load_nozzle_config.g",
                 "sys/meltingplot/load_filament_sensorless_conditionally.g"),
    "load.g": ("sys/meltingplot/filament_load.g",),
    "unload.g": ("sys/meltingplot/filament_unload.g",),
}

# var <name> = exists(param.C) ? (param.C != 0) : true  ->  C0 makes <name> false
SWITCH_VAR = re.compile(r"^var\s+(\w+)\s*=\s*exists\(param\.([A-Z])\)\s*\?\s*"
                        r"\(param\.\2\s*!=\s*0\)\s*:\s*true$")
DERIVED_VAR = re.compile(r"^var\s+(\w+)\s*=\s*(.+)$")
SET_VAR = re.compile(r"^set\s+var\.(\w+)\s*=")
META_KEYWORDS = {"if", "elif", "else", "while", "var", "set", "global", "echo",
                 "abort", "break", "continue", "skip"}
LINE_NUMBER = re.compile(r"^N\d+\s*", re.IGNORECASE)
CHECKSUM = re.compile(r"\*\d+\s*$")
COMMAND = re.compile(r"^([GMT])(-?\d+(?:\.\d+)?)?", re.IGNORECASE)
PROFILE_EXPR = re.compile(r'^"0:/filaments/"\s*\^.*\^\s*"/([^"]+)"$')
REGEN_CALL = re.compile(r'M98 P""([^"]*)""')
REGEN_PROFILE_CALL = re.compile(r'M98 P""0:/filaments/"\s*\^\s*param\.S\s*\^\s*"/([^"]+)""')
REGEN_TARGET = re.compile(r'echo\s*>>?\{"0:/filaments/"\s*\^\s*param\.S\s*\^\s*"/([^"]+)"\}')

# M-codes with a built-in meaning that run no sys/M<n>.g (only those used here
# matter: an M-code is looked up as a macro only when sys/M<n>.g exists).
BUILTIN_MCODES_WITH_MACRO = {0, 1, 24, 25, 98, 226, 401, 402, 501, 502, 600, 701, 702, 703}


@dataclass(frozen=True)
class Edge:
    target: str          # node name (repo-relative path or virtual name)
    code: str            # the command that pushes the frame, for the report
    line: int            # line in the calling file, 0 for virtual nodes
    params: frozenset[str] = frozenset()   # parameter words of the call, e.g. {"C0"}
    guards: frozenset[str] = frozenset()   # var.<name> that an enclosing if requires true


@dataclass
class Node:
    name: str
    edges: list[Edge] = field(default_factory=list)
    exists: bool = True  # False: not in the repository (machine-owned or missing)
    # parameter word -> the vars that are false when the file is called with it, from
    # "var x = exists(param.C) ? (param.C != 0) : true" and "var y = var.x && ..."
    false_with: dict[str, frozenset[str]] = field(default_factory=dict)


@dataclass
class Finding:
    kind: str            # "depth", "refused", "cycle", "expression", "layout", "exclusion", "missing"
    text: str
    error: bool = True
    chain: tuple = ()    # the chain that shows it, printed when there are few findings


# --------------------------------------------------------------------------
# Parsing
# --------------------------------------------------------------------------

def code_part(line: str) -> str:
    """The code of a line: no line number, checksum or comment ("" escapes a quote)."""
    line = LINE_NUMBER.sub("", line.strip())
    out = []
    in_string = False
    i = 0
    while i < len(line):
        c = line[i]
        if c == '"':
            in_string = not in_string
        elif c == ';' and not in_string:
            break
        out.append(c)
        i += 1
    return CHECKSUM.sub("", "".join(out)).strip()


def parameters(text: str) -> dict[str, str]:
    """Parameters of a command: letter -> raw value (a string keeps its quotes)."""
    params: dict[str, str] = {}
    i = 0
    n = len(text)
    while i < n:
        c = text[i]
        if not c.isalpha():
            i += 1
            continue
        letter = c.upper()
        i += 1
        start = i
        if i < n and text[i] == '"':
            i += 1
            while i < n:
                if text[i] == '"':
                    if i + 1 < n and text[i + 1] == '"':
                        i += 2
                        continue
                    i += 1
                    break
                i += 1
        elif i < n and text[i] == '{':
            depth = 0
            in_string = False
            while i < n:
                ch = text[i]
                if ch == '"':
                    in_string = not in_string
                elif not in_string and ch == '{':
                    depth += 1
                elif not in_string and ch == '}':
                    depth -= 1
                    if depth == 0:
                        i += 1
                        break
                i += 1
        else:
            while i < n and not text[i].isspace():
                i += 1
        params.setdefault(letter, text[start:i])
    return params


def literal(value: str) -> str | None:
    """The string a quoted parameter or a {"..."} expression holds, else None."""
    value = value.strip()
    if value.startswith("{") and value.endswith("}"):
        value = value[1:-1].strip()
    if len(value) >= 2 and value[0] == '"' and value[-1] == '"' and '"' not in value[1:-1].replace('""', ''):
        return value[1:-1].replace('""', '"')
    return None


def int_value(value: str | None) -> int | None:
    if value is None:
        return None
    try:
        return int(float(value))
    except ValueError:
        return None


def required_vars(condition: str) -> frozenset[str]:
    """var.<name> that must be true for a condition: its top-level && terms that are a
    bare var.<name>.  A condition with a top-level || requires nothing."""
    terms: list[str] = []
    depth = 0
    in_string = False
    current = ""
    i = 0
    while i < len(condition):
        c = condition[i]
        if c == '"':
            in_string = not in_string
        elif not in_string and c in "([{":
            depth += 1
        elif not in_string and c in ")]}":
            depth -= 1
        elif not in_string and depth == 0 and condition.startswith("||", i):
            return frozenset()
        elif not in_string and depth == 0 and condition.startswith("&&", i):
            terms.append(current)
            current = ""
            i += 2
            continue
        current += c
        i += 1
    terms.append(current)
    found = set()
    for term in terms:
        m = re.fullmatch(r"\s*var\.(\w+)\s*", term)
        if m:
            found.add(m.group(1))
    return frozenset(found)


class Tree:
    """The repository (or a deployed copy) and its call graph."""

    def __init__(self, root: Path):
        self.root = root
        self.nodes: dict[str, Node] = {}
        self.findings: list[Finding] = []
        self.profile_files: dict[str, list[Path]] = {}   # file name -> files of every profile
        for path in sorted((root / "filaments").glob("*/*")):
            if path.is_file():
                self.profile_files.setdefault(path.name, []).append(path)

    # -- paths ---------------------------------------------------------------

    def rel(self, path: Path) -> str:
        return path.relative_to(self.root).as_posix()

    def resolve(self, path: str) -> str:
        """Node name of an RRF path: 0:/ or / is the root, anything else is under sys/."""
        if path.startswith("0:"):
            path = path[2:]
        if path.startswith("/"):
            name = path.lstrip("/")
        else:
            name = "sys/" + path
        parts = name.split("/")
        if len(parts) == 3 and parts[0] == "filaments":
            return "filaments/*/" + parts[2]
        return name

    def glob_nodes(self, pattern: str) -> list[str]:
        parts = pattern.split("/")
        if len(parts) == 3 and parts[0] == "filaments" and parts[1] == "*":
            names = sorted({p.name for files in self.profile_files.values() for p in files
                            if Path(p.name).match(parts[2])})
            return ["filaments/*/" + n for n in names] or [pattern]
        matches = sorted(self.rel(p) for p in self.root.glob(pattern) if p.is_file())
        return matches or [pattern]

    def sys_files(self, pattern: str) -> list[str]:
        return sorted(self.rel(p) for p in (self.root / "sys").glob(pattern) if p.is_file())

    # -- nodes ---------------------------------------------------------------

    def node(self, name: str) -> Node:
        if name in self.nodes:
            return self.nodes[name]
        node = Node(name)
        self.nodes[name] = node
        if name.startswith("<"):
            return node                          # virtual, edges added by its creator
        if name.startswith("filaments/*/"):
            files = self.profile_files.get(name.split("/", 2)[2], [])
            node.exists = bool(files)
            seen: set[tuple[str, str]] = set()
            for path in files:
                for edge in self.parse(path, name):
                    if (edge.target, edge.code) not in seen:
                        seen.add((edge.target, edge.code))
                        node.edges.append(edge)
            return node
        path = self.root / name
        node.exists = path.is_file()
        if node.exists:
            node.edges = self.parse(path, name)
            node.false_with = self.switches(path)
        return node

    # -- the codes that push a frame -----------------------------------------

    def parse(self, path: Path, name: str) -> list[Edge]:
        """The calls of a file, each with the var.<name> its enclosing ifs require."""
        edges: list[Edge] = []
        text = path.read_text(encoding="utf-8-sig", errors="replace")
        blocks: list[tuple[int, frozenset[str]]] = []      # (indent, guards of the block)
        for number, raw in enumerate(text.splitlines(), 1):
            code = code_part(raw)
            if not code:
                continue
            indent = len(raw) - len(raw.lstrip(" \t"))
            while blocks and blocks[-1][0] >= indent:
                blocks.pop()
            word = code.split(None, 1)[0]
            if word.lower() in META_KEYWORDS:
                keyword = word.lower()
                condition = code[len(word):].strip()
                if keyword in ("if", "elif"):
                    blocks.append((indent, required_vars(condition)))
                elif keyword in ("else", "while"):
                    blocks.append((indent, frozenset()))
                continue
            guards = frozenset().union(*(g for _, g in blocks)) if blocks else frozenset()
            edges.extend(Edge(e.target, e.code, e.line, e.params, guards)
                         for e in self.calls(code, name, number))
        return edges

    def switches(self, path: Path) -> dict[str, frozenset[str]]:
        """Parameter word -> vars it makes false (C0 -> {standalone, placeHead})."""
        lines = [code_part(raw) for raw in
                 path.read_text(encoding="utf-8-sig", errors="replace").splitlines()]
        reassigned = {m.group(1) for c in lines if (m := SET_VAR.match(c))}
        result: dict[str, set[str]] = {}
        for c in lines:
            m = SWITCH_VAR.match(c)
            if m and m.group(1) not in reassigned:
                result.setdefault(m.group(2) + "0", set()).add(m.group(1))
        for word, false in result.items():
            for c in lines:                       # var y = var.x && ... is false with x
                m = DERIVED_VAR.match(c)
                if m and m.group(1) not in reassigned and required_vars(m.group(2)) & false:
                    false.add(m.group(1))
        return {word: frozenset(v) for word, v in result.items()}

    def calls(self, code: str, name: str, line: int) -> list[Edge]:
        m = COMMAND.match(code)
        if not m:
            return []
        letter = m.group(1).upper()
        number = m.group(2)
        rest = code[m.end():]
        params = parameters(rest)
        label = code if len(code) <= 60 else code[:57] + "..."

        words = frozenset(k + v for k, v in params.items()
                          if v and not v.startswith(('"', '{')))

        def to(*targets: str) -> list[Edge]:
            return [Edge(t, label, line, words) for t in targets]

        if letter == "T":
            expression = rest.lstrip().startswith("{")   # T{var.tool}: a tool number
            if expression:
                params = parameters(rest.lstrip()[rest.lstrip().index("}") + 1:])
            if number is None and not expression and "R" not in params:
                return []                           # T alone reports the tool
            bits = int_value(params.get("P"))
            if bits is None:
                bits = 7
            deselect = number is not None and int(float(number)) < 0
            targets = []
            if bits & 1:
                targets += self.sys_files("tfree*.g")
            if bits & 2 and not deselect:
                targets += self.sys_files("tpre*.g")
            if bits & 4 and not deselect:
                targets += self.sys_files("tpost*.g")
            return to(*targets)

        if number is None:
            return []
        value = float(number)
        if letter == "G":
            if value == 28:
                axes = [a for a in "XYZUVWABC" if a in params]
                homing = self.sys_files("home*.g")
                every = {f"sys/home{a.lower()}.g" for a in "XYZU"} <= set(homing) and \
                    set(axes) >= {"X", "Y", "Z", "U"}
                if not axes or every:
                    return to("sys/homeall.g")
                return to(*[f"sys/home{a.lower()}.g" for a in axes])
            if value == 29 and "S" not in params:
                return to("sys/mesh.g")
            if value == 32:
                return to("sys/bed.g")
            return []

        # M-codes
        if number == "98":
            p = params.get("P")
            if p is None:
                return []
            return to(*self.macro_path(p, name, line))
        if number == "98.1":
            return []                                # another channel
        code_no = int(value) if value == int(value) else None
        if code_no == 291:
            s = params.get("S")
            mode = 1 if s is None else int_value(s)
            if mode is None or mode >= 2:            # S{...} counts as blocking
                return to("<blocking M291>")
            return []
        if code_no == 120:
            return to("<M120 push>")
        if code_no == 703:
            return to("filaments/*/config.g", "<regenerate.g layout>/config.g",
                      "<pre-3.7 layout>/config.g")
        if code_no in (701, 702):
            if int_value(params.get("P")) == 0:
                return []
            f = "load.g" if code_no == 701 else "unload.g"
            return to(f"filaments/*/{f}", f"<regenerate.g layout>/{f}", f"<pre-3.7 layout>/{f}")
        if code_no == 24:
            return to("sys/resume.g")
        if code_no in (25, 226):
            return to("sys/pause.g")
        if code_no == 600:
            return to("sys/filament-change.g", "sys/pause.g")
        if code_no in (0, 1):
            return to("sys/stop.g", "sys/cancel.g")
        if code_no == 501:
            return to("sys/config-override.g")
        if code_no == 502:
            return to("sys/config.g")
        if code_no == 401:
            return to("sys/deployprobe.g")
        if code_no == 402:
            return to("sys/retractprobe.g")
        if code_no is not None and code_no not in BUILTIN_MCODES_WITH_MACRO:
            custom = f"sys/M{code_no}.g"
            if (self.root / custom).is_file():
                return to(custom)
        return []

    def macro_path(self, p: str, name: str, line: int) -> list[str]:
        lit = literal(p)
        if lit is not None:
            return [self.resolve(lit)]
        expr = p.strip()[1:-1].strip() if p.strip().startswith("{") else p.strip()
        m = PROFILE_EXPR.match(expr)
        if m:
            return ["filaments/*/" + m.group(1)]
        key = (name, expr)
        if key in EXPRESSION_TARGETS:
            targets: list[str] = []
            for pattern in EXPRESSION_TARGETS[key]:
                targets += self.glob_nodes(pattern)
            return targets
        self.findings.append(Finding(
            "expression", f"{name}:{line}: M98 P{{{expr}}} - add it to EXPRESSION_TARGETS "
            "with the files it can name"))
        return []

    # -- layouts of profiles that exist only on a machine ---------------------

    def build_layouts(self) -> None:
        regen = self.root / "sys/meltingplot/filament-profile/regenerate.g"
        found: dict[str, list[str]] = {}
        if regen.is_file():
            for raw in regen.read_text(encoding="utf-8", errors="replace").splitlines():
                t = REGEN_TARGET.search(raw)
                if not t:
                    continue
                target = t.group(1)
                rest = raw[t.end():]
                pm = REGEN_PROFILE_CALL.search(rest)
                if pm:
                    found.setdefault(target, []).append("filaments/*/" + pm.group(1))
                    continue
                cm = REGEN_CALL.search(rest)
                if cm:
                    found.setdefault(target, []).append(self.resolve(cm.group(1)))
        for f in ("config.g", "load.g", "unload.g"):
            node = self.node(f"<regenerate.g layout>/{f}")
            if not found.get(f):
                self.findings.append(Finding(
                    "layout", f"sys/meltingplot/filament-profile/regenerate.g: no M98 written "
                    f"into {f} found - the parser of this tool has to follow the change"))
            node.edges = [Edge(t, "M98 (generated)", 0) for t in found.get(f, [])]
            legacy = self.node(f"<pre-3.7 layout>/{f}")
            legacy.edges = [Edge(t, "M98 (generated before 3.7)", 0) for t in LEGACY_LAYOUT[f]]
        self.node("<blocking M291>")
        self.node("<M120 push>")

    # -- entry points ----------------------------------------------------------

    def entries(self) -> list[tuple[str, str]]:
        """(node, how it is started) at depth 1."""
        result: list[tuple[str, str]] = []
        for path in sorted((self.root / "macros").rglob("*")):
            if path.is_file():
                result.append((self.rel(path), "DWC M98"))
        for path in sorted((self.root / "sys").glob("*.g")):
            result.append((self.rel(path), "firmware"))
        for name in JOB_FILE_CALLS:
            if (self.root / name).is_file():
                result.append((name, "job file"))
        for layout in ("filaments/*", "<regenerate.g layout>", "<pre-3.7 layout>"):
            result.append((f"{layout}/load.g", "DWC M701"))
            result.append((f"{layout}/unload.g", "DWC M702"))
            result.append((f"{layout}/config.g", "DWC M703"))
        return result


# --------------------------------------------------------------------------
# Depth
# --------------------------------------------------------------------------

Chain = tuple[tuple[str, str, int], ...]   # (node, code that pushed it, line in caller)


class Walker:
    def __init__(self, tree: Tree, exclusions: tuple[Exclusion, ...] = EXCLUSIONS,
                 limit: int = MAX_STACK_DEPTH):
        self.tree = tree
        self.exclusions = exclusions
        self.limit = limit
        # the first frame over the limit: (caller, callee, line) -> entry -> shortest chain
        self.refused: dict[tuple[str, str, int], dict[str, Chain]] = {}
        self.loop_calls: set[tuple[str, str, str, int]] = set()   # calls on a loop
        self.unbounded: dict[str, Chain] = {}                     # entered a third time
        self.missing: dict[str, str] = {}
        self.used: set[Exclusion] = set()

    def excluded(self, chain: Chain, params: list[frozenset[str]], edge: Edge) -> bool:
        caller = chain[-1][0]
        for ex in self.exclusions:
            if not (fnmatch(caller, ex.caller) and fnmatch(edge.target, ex.callee)):
                continue
            if ex.via and not set(ex.via) <= params[-1]:
                continue
            if ex.parent and not (len(chain) > 1 and fnmatch(chain[-2][0], ex.parent)):
                continue
            if ex.ancestor and not any(fnmatch(c[0], ex.ancestor) for c in chain[:-1]):
                continue
            self.used.add(ex)
            return True
        return False

    def deepest(self, entry: str) -> Chain:
        best: list[Chain] = [((entry, "", 0),)]
        self._walk(((entry, "", 0),), [frozenset()], False, best)
        return best[0]

    def _walk(self, chain: Chain, params: list[frozenset[str]], lap: bool,
              best: list[Chain]) -> None:
        if len(chain) > len(best[0]):
            best[0] = chain
        name = chain[-1][0]
        node = self.tree.node(name)
        if not node.exists and not name.startswith("<"):
            caller = chain[-2][0] if len(chain) > 1 else "(entry)"
            self.missing.setdefault(name, caller)
        on_chain = [c[0] for c in chain]
        false = frozenset().union(*(v for w, v in node.false_with.items() if w in params[-1])) \
            if node.false_with else frozenset()
        walked: set[tuple[str, frozenset[str]]] = set()
        for edge in node.edges:
            if edge.guards & false:
                continue                     # inside "if var.standalone" of a C0 call
            if (edge.target, edge.params) in walked:
                continue                     # the same call again: the same depth below it
            if self.excluded(chain, params, edge):
                continue
            walked.add((edge.target, edge.params))
            step = chain + ((edge.target, edge.code, edge.line),)
            if len(step) == self.limit + 1:
                self.refused.setdefault((name, edge.target, edge.line), {}).setdefault(
                    step[0][0], step)
            if edge.target in on_chain:
                # a running file is entered again: record the loop, follow it one lap
                last = len(on_chain) - 1 - on_chain[::-1].index(edge.target)
                for k in range(last, len(step) - 1):
                    self.loop_calls.add((step[k][0], step[k + 1][0], step[k + 1][1], step[k + 1][2]))
                if on_chain.count(edge.target) >= 2:
                    # a third time: nothing in the code bounds this recursion
                    if edge.target not in self.unbounded or len(step) < len(self.unbounded[edge.target]):
                        self.unbounded[edge.target] = step
                    continue
                self._walk(step, params + [edge.params], True, best)
            else:
                self._walk(step, params + [edge.params], lap, best)


def format_chain(chain: Chain, limit: int) -> str:
    lines = []
    for depth, (name, code, line) in enumerate(chain, 1):
        mark = "  <-- over the limit" if depth == limit + 1 else ""
        if depth == 1:
            lines.append(f"  {depth:>3}  {name}")
        else:
            caller = chain[depth - 2][0]
            where = f"{Path(caller).name}:{line}" if line else Path(caller).name
            lines.append(f"  {depth:>3}  {name:<62} {code}  ({where}){mark}")
    return "\n".join(lines)


Call = tuple[str, str, str, int]           # caller, callee, code, line


def loops(calls: set[Call]) -> list[tuple[list[str], list[Call]]]:
    """The loops the walk found, merged into strongly connected components:
    (files, the calls between them)."""
    graph: dict[str, set[str]] = {}
    for caller, callee, _, _ in calls:
        graph.setdefault(caller, set()).add(callee)
        graph.setdefault(callee, set())
    index: dict[str, int] = {}
    low: dict[str, int] = {}
    stack: list[str] = []
    on_stack: set[str] = set()
    components: list[list[str]] = []
    counter = [0]

    def strongconnect(v: str) -> None:        # Tarjan, iterative over the successors
        work = [(v, iter(sorted(graph[v])))]
        index[v] = low[v] = counter[0]
        counter[0] += 1
        stack.append(v)
        on_stack.add(v)
        while work:
            node, successors = work[-1]
            for w in successors:
                if w not in index:
                    index[w] = low[w] = counter[0]
                    counter[0] += 1
                    stack.append(w)
                    on_stack.add(w)
                    work.append((w, iter(sorted(graph[w]))))
                    break
                if w in on_stack:
                    low[node] = min(low[node], index[w])
            else:
                work.pop()
                if work:
                    low[work[-1][0]] = min(low[work[-1][0]], low[node])
                if low[node] == index[node]:
                    component = []
                    while True:
                        w = stack.pop()
                        on_stack.discard(w)
                        component.append(w)
                        if w == node:
                            break
                    components.append(sorted(component))

    for v in sorted(graph):
        if v not in index:
            strongconnect(v)
    result = []
    for component in components:
        members = set(component)
        inner = sorted({c for c in calls if c[0] in members and c[1] in members},
                       key=lambda c: (c[0], c[3], c[1]))
        if len(component) > 1 or inner:
            result.append((component, inner))
    return result


@dataclass
class Report:
    limit: int
    results: list[tuple[str, str, Chain, int]]   # entry, how, deepest chain, strict depth
    findings: list[Finding]
    refused: dict[tuple[str, str, int], dict[str, Chain]] = field(default_factory=dict)

    @property
    def failed(self) -> bool:
        return any(f.error for f in self.findings)


def analyse(root: Path, headroom: int = DEFAULT_HEADROOM, drop: tuple[str, ...] = (),
            exclusions: tuple[Exclusion, ...] = EXCLUSIONS) -> Report:
    """Analyse the tree.

    drop: "caller=callee" substrings whose calls are removed, to see what a change
    would gain before making it.
    """
    tree = Tree(root)
    tree.build_layouts()
    entries = tree.entries()
    strict = Walker(tree, ())
    strict_depth = {name: len(strict.deepest(name)) for name, _ in entries}
    if drop:
        extra = []
        for spec in drop:
            spec, _, ancestor = spec.partition("@")
            caller, _, callee = spec.partition("=")
            if ancestor:            # only below that file: an exclusion of the what-if
                extra.append(Exclusion(f"*{caller}*", f"*{callee}*", "what-if",
                                       ancestor=f"*{ancestor}*"))
                continue
            for node in tree.nodes.values():
                if caller in node.name:
                    node.edges = [e for e in node.edges if callee not in e.target]
        exclusions = exclusions + tuple(extra)
        strict = Walker(tree, tuple(extra))
        strict_depth = {name: len(strict.deepest(name)) for name, _ in entries}
    limit = MAX_STACK_DEPTH - headroom
    walker = Walker(tree, exclusions, limit)
    results = [(name, how, walker.deepest(name), strict_depth[name]) for name, how in entries]
    findings = list(tree.findings)
    for name, how, chain, _ in results:
        if len(chain) > limit:
            findings.append(Finding("depth", f"{name} ({how}): depth {len(chain)} > {limit}",
                                    chain=chain))
    for (caller, callee, line), by_entry in sorted(walker.refused.items(),
                                                  key=lambda kv: (-len(kv[1]), kv[0])):
        example = min(by_entry.values(), key=lambda c: c[0][0])
        findings.append(Finding("refused", f"{callee} <- {caller}:{line}  (from {len(by_entry)} "
                                "entry point(s): " + ", ".join(sorted(by_entry)) + ")",
                                chain=example))
    for files, calls in loops(walker.loop_calls):
        runaway = sorted(t for t in walker.unbounded if t in files)
        if runaway:
            head = (f"{len(files)} files call each other, and nothing in the code stops the "
                    f"recursion: {', '.join(runaway)} would run a third time on the stack. "
                    "Cut a call on the loop, or add the state that stops it to EXCLUSIONS with "
                    "its proof.")
        else:
            head = (f"{len(files)} files call each other: a file runs a second time inside "
                    "itself, and the code (with EXCLUSIONS) stops it there.")
        lines = [head, "  files: " + ", ".join(files), "  calls on the loop:"]
        for caller, callee, code, line in calls:
            lines.append(f"    {caller} -> {callee}  ({code}" + (f", line {line})" if line else ")"))
        example = min((walker.unbounded[t] for t in runaway), key=len) if runaway else ()
        findings.append(Finding("cycle", "\n".join(lines), error=bool(runaway), chain=example))
    for ex in exclusions:
        if ex not in walker.used and not drop:
            context = "".join(f", {k} {v}" for k, v in (("via", " ".join(ex.via)),
                                                          ("parent", ex.parent),
                                                          ("ancestor", ex.ancestor)) if v)
            findings.append(Finding("exclusion", f"{ex.caller} -> {ex.callee}{context}: never "
                                    "applied - the call it excludes is gone, remove it from "
                                    "EXCLUSIONS"))
    for name, caller in sorted(strict.missing.items()):
        findings.append(Finding("missing", f"{name} (called by {caller}) is not in the "
                                "repository: counted as a frame that calls nothing", error=False))
    return Report(limit, results, findings, walker.refused)


FULL_CHAINS = 12      # up to this many findings of a kind are printed with their chains


def render(report: Report, verbose: bool = False) -> str:
    out = []
    by_kind: dict[str, list[Finding]] = {}
    for f in report.findings:
        by_kind.setdefault(f.kind, []).append(f)
    titles = {"cycle": "Recursion",
              "depth": "Too deep (deepest chain of each entry point)",
              "refused": "Refused frames (the first call over the limit, with one chain each)",
              "expression": "Unresolved M98 P{...}", "layout": "Profile layout",
              "exclusion": "Stale exclusion", "missing": "Not in the repository"}
    for kind, title in titles.items():
        items = by_kind.get(kind, [])
        if not items or (kind == "missing" and not verbose):
            continue
        full = verbose or len(items) <= FULL_CHAINS
        out.append(f"== {title}: {len(items)}")
        for i, f in enumerate(items):
            if not full and kind == "refused" and i >= 20:
                out.append(f"... and {len(items) - 20} more")
                break
            out.append(("error: " if f.error else "note: ") + f.text)
            if f.chain and full:
                out.append(format_chain(f.chain, report.limit))
        if not full:
            if kind == "depth":
                worst = max(items, key=lambda f: len(f.chain))
                out.append(f"deepest of them, {worst.text.split(' (')[0]}:")
                out.append(format_chain(worst.chain, report.limit))
            out.append(f"({len(items)} findings: chains with -v, or one entry point with --entry)")
        out.append("")
    worst = sorted(report.results, key=lambda r: (-len(r[2]), -r[3], r[0]))
    out.append(f"Deepest entry points (limit {report.limit}, RRF MaxStackDepth "
               f"{MAX_STACK_DEPTH}; strict = without EXCLUSIONS):")
    for name, how, chain, strict in (worst if verbose else worst[:15]):
        out.append(f"  {len(chain):>3}  strict {strict:>3}  {name}  [{how}]")
    errors = sum(1 for f in report.findings if f.error)
    out.append(f"{len(report.results)} entry points, {errors} error(s)")
    return "\n".join(out)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("root", nargs="?", default=str(Path(__file__).resolve().parent.parent),
                        help="tree to check (default: this repository)")
    parser.add_argument("--headroom", type=int, default=DEFAULT_HEADROOM,
                        help=f"frames to keep free below {MAX_STACK_DEPTH} (default {DEFAULT_HEADROOM})")
    parser.add_argument("--drop", action="append", default=[], metavar="CALLER=CALLEE[@ANCESTOR]",
                        help="what-if: remove every call whose caller and callee contain these "
                             "substrings, with @ANCESTOR only below a file containing that "
                             "(repeatable), e.g. automatic.g=config.g")
    parser.add_argument("--entry", action="append", default=[],
                        help="print the deepest chain of the entry points containing this substring")
    parser.add_argument("-v", "--verbose", action="store_true", help="list every entry point and note")
    args = parser.parse_args(argv)
    root = Path(args.root)
    if not (root / "sys").is_dir() or not (root / "macros").is_dir():
        print(f"{root}: no sys/ and macros/", file=sys.stderr)
        return 2
    report = analyse(root, args.headroom, tuple(args.drop))
    print(render(report, args.verbose))
    for wanted in args.entry:
        for name, how, chain, _ in report.results:
            if wanted in name:
                print(f"\n{name} [{how}]: depth {len(chain)}")
                print(format_chain(chain, report.limit))
                for (caller, callee, line), by_entry in sorted(report.refused.items()):
                    if name in by_entry:
                        print(f"  refused: {callee} <- {caller}:{line}")
                        print(format_chain(by_entry[name], report.limit))
    return 1 if report.failed else 0


if __name__ == "__main__":
    sys.exit(main())
