# tools/

## flow_collisions.py — flow macro collisions

Finds what makes the CHX 350 UI show the wrong text, without a machine. A
message box carries no file or line, so the UI finds its step by title and S
mode alone, over every indexed file (`findStep`), and in a running flow's panel
it looks the box up in the flow's step list, which it calculates from the flow's
own steps and those of every file the flow calls (`stepsOf`, `currentIndex`; see
"Flows in the CHX 350 UI" in CLAUDE.md).

```bash
python3 tools/flow_collisions.py            # check this repository, from any directory
python3 tools/flow_collisions.py -v         # print every flow's step list first
python3 tools/flow_collisions.py build      # check another tree, numbered or with CRCs too
python3 tools/flow_collisions.py --strict   # fail on notes as well
python3 tools/test_flow_collisions.py       # the tests, including the repository check
```

| Finding | Level |
|---|---|
| The same documented title twice in one file (the UI drops the second `;;` block, whatever the modes) | error |
| The same documented title in two files, modes overlap | error |
| A plain M291 with the title of a documented step, modes overlap | error |
| A computed title `R{…}` whose string literals can spell the title of a documented step, modes overlap | error |
| A `;;` block that documents no step: above a code line that is no M291, above an M291 without a literal `R"…"`, or at the end of the file (`docWithoutPrompt`, `titleNotLiteral` on the Service page) | error |
| Two flows with the same front matter `title` | error |
| One of the title findings above, but only the S mode tells them apart | note |
| A documented file that a flow calls at more than one place: its steps stand in the step list once, at the first call, and at a later call the panel moves back there (`self-test/check-door.g` in the monthly check, left and right door) | note |
| A `;;` block in a file the UI does not index | note |
| Two flows with the same `order` on one page (the UI sorts them by title) | note |

Modes overlap when they are equal or when one is an expression (`S{…}`); no `S`
counts as `S1`, as in RRF. Two plain M291 with the same title are fine: neither
has a step to be mistaken for. Exit code: 0 clean, 1 findings, 2 no `macros/` and
`sys/` in the given tree.

**Every M291 is a box.** Steps come only from the files the UI indexes, but the
UI looks up every box it sees, so the prompts of all files under `macros/`,
`sys/` and `filaments/` are checked against the steps, those outside the index
(`filaments/<name>/config-override.g`, `sys/overrides/machine-override`, …) as
plain prompts.

**Computed titles** are matched by their string literals: `R{"Material: " ^
param.S}` can read any title that starts with `Material: `, and a ternary gives
each branch (`R{var.a ? "A" : "B"}`). A title without a literal (`R{var.title}`)
can read anything and is only counted in the summary line. A false hit is fixed
by a more distinctive literal. Boxes from outside the repository (a job file,
the firmware, the image's `OTA Update`) cannot be seen.

`-v` prints the step list of every flow as the panel shows it: called flows
indented, each step with its mode and the file and line it comes from.

It reads what the UI reads: `macros/`, `sys/meltingplot/` and
`sys/overrides/flows/` down to the UI's depth, plus the files directly in `sys/`.
The parser follows `parse.ts`, the file selection `scan()` and the step list
`stepsOf()` and `callTarget()` in `store.ts` (DWC plugin CHX350,
`src/plugins/CHX350/flows/`), so a change there has to be made here too.
Compared with the real `parseFlowFile` and `stepsOf` (2026-12-05, DWC 500db62e):
all 150 indexed files, 185 prompts, 324 calls and the 17 step lists with 91
entries of the repository came out identical, and so did a seeded tree with
every case of the tests (relative and `/`-rooted paths, `N` and CRC fields,
indented and detached blocks, a flow called by a flow, the depth limit of 10).

### Pre-commit hook

`tools/git-hooks/pre-commit` runs the check before every commit that changes
`macros/`, `sys/`, `filaments/` or the tool, on the **staged** files: an
unstaged fix does not hide a finding, and an unstaged mistake does not block the
commit. A clean check prints the summary line only. Switch it on once per clone:

```bash
git config core.hooksPath tools/git-hooks     # on
git config --unset core.hooksPath             # off again
git commit --no-verify                        # skip it for one commit
```

## gcode_crc.py — RRF line CRCs

Adds and verifies RepRapFirmware line numbers, optionally with a line CRC:

```
N16 M569 P0 S0                          ; default: line number only
N16 M569 P0 S0 *37667                   ; with --crc
```

```bash
python3 tools/gcode_crc.py add                            # number macros/ and sys/ in place
python3 tools/gcode_crc.py add -o build -x sys/dsf-config.g    # deploy tree
python3 tools/gcode_crc.py add --crc -o build -x sys/dsf-config.g   # + CRC, standalone only
python3 tools/gcode_crc.py verify -x sys/dsf-config.g     # exit 1 on any mismatch
python3 tools/gcode_crc.py strip                          # remove N fields and CRCs again
python3 tools/gcode_crc.py selftest                       # check the CRC against known vectors
```

**`--crc` is opt-in because DSF does not support it.** Line numbers are
understood by both parsers (RRF's `StringParser` and DSF's
`DuetAPI/Commands/Code/Parser.cs`, which sets `CodeFlags.HasExplicitLineNumber`),
the `*` field only by RRF. So the default output is safe for standalone *and*
SBC machines, and `--crc` is added for SD-card machines only.

What each mode buys:

* **Line numbers only** — no corruption detection *on the machine*, but
  `verify` detects lost, inserted or reordered lines, because every `N` must
  equal its physical line number. On an SBC that check can run on the Pi after
  deployment; for a standalone machine it runs in the pipeline.
* **`--crc`** — RRF additionally validates every line as it reads it. Note how
  it fails: see the meta G-code section below.

`add` and `strip` are exact inverses in both modes: stripping a processed tree
reproduces the source byte for byte, including comment alignment and missing
trailing newlines. Default roots are `macros` and `sys`; `-x GLOB` excludes
files (with `-o` they are still copied through verbatim, so the deployed tree
stays complete), `-n` is a dry run, `--strict` fails when a line cannot be
numbered. `verify` always checks the line numbers and checks a CRC wherever a
line carries one; `verify --crc` additionally demands a CRC on every line.

### What the firmware actually does

Verified against RepRapFirmware `src/GCodes/GCodeBuffer/StringParser.cpp`,
`GCodeBuffer.cpp` and RRFLibraries `src/General/CRC16.cpp` — the G-code
dictionary alone is not accurate enough:

* CRC-16/CCITT ("XMODEM"): polynomial `0x1021`, initial value 0, no reflection,
  no final XOR. Exactly 5 decimal digits, zero padded — 1 to 3 digits select
  the legacy XOR checksum instead.
* The CRC covers every byte from the leading `N` up to but not including the
  `*`, **including the separator space in front of it** (`parsingGCode` feeds
  the space through `StoreAndAddToChecksum`). The dictionary prints
  `N100 G0 X100 F6000 *51369`, but 51369 is the CRC of the text *without* that
  space; with the separator the correct value is 54566. `selftest` prints both.
* Indentation stays **in front of** the `N`. `commandIndent` is only counted in
  the `parseNotStarted` state, i.e. before the line number; whitespace after
  the line number (`parsingWhitespace`) is fed to the CRC but does not count as
  indentation. Since meta command blocks are indentation-based, moving the `N`
  in front of the indentation would flatten every `if`/`while` block.
* `*` starts a CRC field **only** if the line carries an `N` and the parser is
  not inside `{ }`. A CRC therefore cannot be added without a line number.
* Line numbers need **not** be contiguous and not every line needs one.
  `StringParser::Init()` resets the per-line state, `LineFinished()` does
  `if (hadLineNumber) lineNumber = receivedLineNumber; else ++lineNumber;`, and
  there is no sequence check anywhere in `src/`. A missing CRC is only an error
  when `checksumRequired`/`crcRequired` is set, which happens exclusively via
  `GCodeBuffer::Enable()` (M575 comms properties on a serial channel), never
  for the file channel. `M110` is `//TODO break;` in 3.6 — not implemented.
  This tool still numbers every line: an unnumbered line cannot carry a CRC,
  and it breaks the "N equals physical line" invariant that `verify` uses to
  detect lost or inserted lines.

### Meta G-code

The `N` field and the CRC are consumed by the character-level state machine and
never reach `gb.buffer`, so keyword detection, expression parsing and the
argument length limit see exactly the same text as before. Three consequences:

* A bare `*` outside quotes and outside `{ }` cannot coexist with a line
  number — this applies in the default mode too, not just with `--crc` — it would be read as the CRC field. The multiplications in this repo
  were therefore wrapped: `set var.x = iterations * 2` became
  `set var.x = {iterations * 2}`, array indices on the left-hand side became
  `set var.a[{iterations * 2}] = …`. `{expr}` is a bracketed expression in
  `ExpressionParser` (only a comma inside makes it an array literal), so the
  value and the operator precedence are unchanged.
* Single quotes do **not** help. The parser has `parsingQuotedString` for `"`
  but no single-quote state at all, so the `*` in `M586 C'*'`
  (`sys/dsf-config.g`) would still start a CRC field — followed by zero digits,
  which the firmware scores as a bad checksum and drops the line. That file is
  parsed by DSF anyway and is excluded.
* A dropped line is worse for meta code than for plain G-code. On the file
  channel a bad CRC makes RRF discard the line silently (`Init(); return false`
  in `LineFinished`) — no error, no pause. If the discarded line is an `if` or
  `while`, its indented body still runs: `CheckMetaCommand` opens a plain block
  whenever the indentation increases. Verify in the pipeline; do not rely on
  the machine noticing.

### Before using this in the deploy pipeline — two caveats

1. **Never ship `--crc` output to an SBC machine.** On a Duet 3 with an SBC
   (this machine: see `sys/dsf-config.g` and the `M400 ; SBC specific wait`
   lines) the G-code in `/sys` and `/macros` is parsed by DuetControlServer,
   not by RRF, and DSF has no checksum or CRC support at all — `*` is an
   ordinary character there. `M569 P0 S0 *37667` yields the parameter value
   `0 *37667`, and `set var.now = a + b/1000 *50674` silently evaluates as a
   multiplication. Line numbers alone (the default) are fine on both.
2. **Never number files that are edited on the machine.** Any later edit
   invalidates that line's CRC and the firmware then drops the line, and it
   shifts every following line number out of step. This
   affects everything in `sys/overrides/` (the operator templates) and
   `sys/generated/` (what the machine writes itself, see CLAUDE.md), and the
   machine-generated `filaments/*/config.g`. Exclude them with
   `-x 'sys/overrides/*' -x 'sys/generated/*'`.

## macro_depth.py — macro nesting depth

RRF runs every macro in a new stack frame of the channel that called it and
refuses frame 11 (`MaxStackDepth = 10`, `Configuration.h`). In SBC mode it then
aborts every file on that channel, so the machine stops half-way through
whatever ran: an operating mode half switched, an axis not homed, heaters on
(lab machine, 2026-12-02: a filament load with Z not homed ran the profile's
`config.g` a second time through `homez.g` → `align-motors.g` →
`reload-operating-mode.g` → `automatic.g` → `M703`). This tool finds such
chains without a machine.

```bash
python3 tools/macro_depth.py                  # check this repository, exit 1 on findings
python3 tools/macro_depth.py -v               # every chain, every entry point
python3 tools/macro_depth.py --entry change-filament    # the chains of one entry point
python3 tools/macro_depth.py --headroom 1     # keep one frame free
python3 tools/macro_depth.py --drop automatic.g=config.g                  # what-if: without that call
python3 tools/macro_depth.py --drop "=home@load-procedure.g"              # ... only below a file
python3 tools/test_macro_depth.py             # the tests, including the repository check
```

It builds the call graph from the sources (not the deployed copies: `N` and
`*` fields are stripped anyway) and counts the worst case, every branch of
every `if`. A frame is pushed by `M98`, `M703`/`M701`/`M702` (the profile's
`config.g`/`load.g`/`unload.g`, on every layout: the shipped profiles, the one
`regenerate.g` writes, the pre-3.7 one with the forwarding files), `G28`
(homing files), `G29` without `S`, `G32`, `T` (`tfree`/`tpre`/`tpost`), `M24`,
`M25`, `M0`, `M501`, an `M<n>` with a `sys/M<n>.g`, and without a file by a
blocking `M291` (`S2` and up) and `M120`. `M98.1` runs on another channel.

| Finding | Level |
|---|---|
| An entry point whose deepest chain exceeds the limit, printed with depths | error |
| The first call over the limit (the frame RRF refuses), one chain each | error |
| A file entered a third time on one stack: nothing in the code stops the recursion | error |
| `M98 P{…}` it cannot resolve and `EXPRESSION_TARGETS` does not list | error |
| An entry of `EXCLUSIONS` that no longer applies | error |
| `regenerate.g` writes no `M98` the parser recognises | error |
| A file that runs a second time inside itself, stopped by the code | note |

**What it assumes about state.** Nothing, except what the code proves: a call
inside `if var.x` is skipped when `x` is false because the caller passed `C0`
(`var standalone = exists(param.C) ? (param.C != 0) : true`, and variables
built from it with `&&`), and `EXCLUSIONS` in the tool lists calls that cannot
run in a given context, each with its proof (`M701` refuses without a tool,
`tpost0.g` regenerates before its `M703`, `on-config.g` clears the load flag
before it starts the load, …). A branch that only a failure reaches (a homing
that did not home) still counts. The report's "strict" column leaves
`EXCLUSIONS` out.

**Entry points** at depth 1: every file under `macros/` (DWC's `M98`), every
file directly in `sys/` (the firmware), the slicer's calls from a job file
(`print_start`, `print_end`, `print/prepare.g`, `print/finish.g`,
`timelapse/take-photo.g`), and DWC's filament menu (`M701`, `M702`, `M703`).

**Not modelled:** a stack that holds frames before the entry point (a macro
started from inside another one in some other way), the DSF side, and files
that exist only on a machine beyond the profile layouts: such a file counts
as one frame that calls nothing (`-v` lists them).
