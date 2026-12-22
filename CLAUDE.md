# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

MeltingPlot CHX350 3D printer configuration repository. Contains machine configuration, calibration macros, filament profiles, and safety/automation scripts for a professional multi-axis 3D printer running Duet 3 firmware (RepRapFirmware 3.6.4, DuetSoftwareFramework 3.6.4 on the SBC). Release notes: the GitHub wikis of RepRapFirmware (Changelog-RRF-3.x) and DuetSoftwareFramework (Changelog-DSF-3.x); a DSF release pairs with the RRF release of the same version, and the `duetsoftwareframework` package requires it.

**Language:** Duet G-code (not traditional programming — machine control scripts executed by firmware).

**No build/test/lint system.** Scripts are loaded directly by the Duet firmware at startup (`sys/config.g`) or invoked via the Duet web interface / G-code console. Validation is done manually on hardware.

## Architecture

### Boot Sequence

`sys/config.g` is the entry point — executed by firmware on startup. It:
1. Loads global variables (`sys/meltingplot/globals`, which ends by loading `global-override.g` if present)
2. Configures hardware (motors, heaters, fans, sensors, probes)
3. Loads CE compliance settings and machine-specific overrides
4. Restores saved parameters from non-volatile memory (`M501`)

### Machine Variants

Not every CHX350 has the same optional hardware, and the difference is expressed **as a boolean, not as G-code**: a feature is present or absent, it is never reconfigured — pin assignment is identical on every machine (CE documentation) and stays in `config.g`. Every switch is *declared with its default in `sys/meltingplot/globals`* — the default always describes the machine *without* the optional part, so the variable exists on every machine and consumers never need an `exists()` guard. A machine that deviates assigns the value in `sys/meltingplot/global-override.g`, which is loaded at the end of `globals` (guarded by `fileexists`). It ships fully commented out and is on the **protected list of the DWC config plugin**, so a config update never overwrites the local edits. That file may only **assign** (`set global.<name> = …`) — declaring there would fail on the second boot — and holds values only; anything requiring actual G-code (drive directions, filament monitor, heater models) belongs in `sys/meltingplot/machine-override`. Current switches: `has_aux_fan` (fan 2 on out2), `has_exhaust_fan` (fan 3 on out1).

Fan numbering follows the slicer convention so a slicer can never address an internal fan: **P0** = part cooling (tool-mapped via `M563 F0`), **P1** = part cooling #2 (an enable line — the fan has no PWM channel of its own and is driven by fan 0's PWM, so its mosfet must stay switched on, hence `H2 T10`), **P2** = auxiliary part cooling (OrcaSlicer `M106 P2`), **P3** = exhaust / chamber fan (OrcaSlicer air filtration), **P4+** = machine internals (radiators, water pump).

### Print Flow

`start.g` → `print_start` (door checks → homing → bed leveling → nozzle clean → prime) → print → `stop.g` → `print_end` (cleanup, safety reset)

### Homing only after the start

RRF and DSF accept codes on every other channel while `config.g` runs: `RunStartupFile` spins all channels until the file ends (`RepRap.cpp`, RRF 3.6.4), and DSF holds nothing back (`SetExecutingConfig` only counts the running start-up files, DSF 3.6.4). A G28 from DWC, PanelDue or USB would home on drives, closed loop, endstops and a door interlock that are not configured yet, possibly before `sys/meltingplot/globals` declared anything, and `daemon.g` only starts after `config.g`. Every homing file (`homeall.g`, `homex.g`, `homey.g`, `homeu.g`, `homez.g`) therefore refuses as its first statement while `state.status` reads `"starting"` (the status while the firmware processes `config.g`, `RepRap::GetStatusIndex`). It refuses with `abort`, not `M99`: `global.result` may not exist yet to report the refusal, and `abort` also ends the caller (`bed.g`, `homez.g`, a macro or job that sent the G28), which must not move on an axis that was not homed. During the start there is no running print for it to kill, so the abort ban of the filament path (which homes in `load_filament_sensorless`) is not touched. A new homing file gets the same guard.

### Key Directories

- **`sys/`** — System config, firmware hooks (`start.g`, `stop.g`, `pause.g`, `resume.g`, `homeall.g`, etc.), and the `meltingplot/` subsystem
- **`sys/meltingplot/`** — Core logic: global state, safety checks, print start/end, filament loading, LED control, nozzle cleaning, z-probe modes, CE compliance
- **`filaments/`** — 29 material profiles, each with `config.g` (parameters), `load.g`, and `unload.g`
- **`macros/meltingplot/`** — User-callable calibration and maintenance macros

### State Management

Global state is centralized in `sys/meltingplot/globals`. Key variables:
- `global.result` — error propagation between macros (0 = success)
- `global.potential_unsafe_state` — blocks operations when unsafe
- `global.machine_mode` — operating mode ("default" or "automatic")
- `global.door_left_open` / `global.door_right_open` — door interlock state
- `global.debug` — enables debug echo messages

### Background Monitoring

`sys/daemon.g` runs continuously, monitoring door states, stall events, temperatures, and LED status.

### Hardware Topology

- **Kinematics:** CoreIDXY (K5) with dual Z-axis (X, Y, Z, U axes)
- **CAN bus boards:** Expansion 1HCL at addresses 50 (X1), 51 (X2), 52 (Y), 53 (U); toolboard at 20; accelerometer at 60
- **Sensors:** Scanning Z-probe (LDC1612 inductive), filament monitor (MFM), PT1000 hotend, thermistor bed
- **Build volume:** 880 x 422 x 950 mm

## Duet G-code Reference

Official docs: https://docs.duet3d.com/en/User_manual/Reference/Gcodes and https://docs.duet3d.com/User_manual/Reference/Gcode_meta_commands — always consult these rather than guessing about RRF G-code behavior.

### Meta Code Programming
RRF extends standard G-code with meta commands that provide programming capabilities. Supported constructs: `var`/`global`/`set` for variable declaration and assignment, `if`/`elif`/`else` for conditionals, `while` for loops (with `break` and `continue`), `echo` for output (including file redirection with `>`, `>>`, `>>>`), and `abort` to terminate all nested macros and the current print. Block structure is **indentation-based** — the body of `if`, `elif`, `else`, and `while` must be indented from the keyword, and the block ends at the first non-indented line. Available types are bool, int, float, string, DateTime, object, and array. Expressions support arithmetic, comparison, boolean (`&`/`|`/`!`), string concatenation (`^`), length (`#`), and ternary (`? :`). Built-in functions include `abs`, `ceil`, `cos`, `exists`, `fileexists`, `fileread`, `find`, `floor`, `max`, `min`, `mod`, `random`, `round`, `sin`, `sqrt`, `vector`, among others. Note: `*` (multiply) only works inside `{ }` expressions since `*` normally introduces a checksum in G-code. Meta-keyword arguments (everything after `if`/`while`/`set`/`echo`/…) are limited to **255 characters** — RRF aborts with "Keyword argument too long (> 255)". Split long conditions, e.g. hoist a common path prefix into a `var` first; keep long command lines (M118/M291 messages) well under 255 too.

### Input Channels
RRF processes G-code from multiple independent input channels: USB, HTTP (DWC), PanelDue/UART, Telnet, SD card (file), second UART, MQTT Client, and second USB. Each channel maintains **its own independent state** for: feed rate, arc plane (G17/G18/G19), units (G20/G21), absolute/relative positioning (G90/G91), feed rate mode (G93/G94), extruder abs/rel (M82/M83), and volumetric extrusion (M200). At the end of `config.g`, these states are copied to all channels. When a macro runs, the channel state is saved and restored on return — but changes made during job files persist for the session.

The channel distinction matters for:
- **Command queueing:** Deferred queueing of certain non-movement commands (M106, M104, M568, etc.) only applies to the File channel (job files), not commands sent interactively via HTTP/USB.
- **`echo` output:** `echo` only sends output back to the input channel it was called from. To send messages to a specific target (DWC, USB, PanelDue, MQTT), use `M118` with the P parameter (P0=generic/all, P1=USB, P2=PanelDue, P3=HTTP, P4=Telnet, P5=second UART, P6=MQTT, P7=second USB).
- **Channel blocking:** A blocking command (e.g., M109, M190) on one channel blocks only that channel. To cancel, M108 must be sent from a different, unblocked channel.
- **Triggers:** Trigger macros (sys/trigger#.g) execute without waiting for queued moves to complete — use `M400` at the start of trigger macros if synchronization is needed.
- **Never select a tool (`T`) from a trigger macro or `daemon.g`.** A blocking `M291` releases the movement lock (`UnlockMovement`, RRF `GCodes7.cpp`), so a trigger runs while another channel waits in a prompt inside `tpre0.g`/`tpost0.g`, and RRF keeps the target of a tool change per motion system (`ms.newToolNumber`), not per channel — a `T` there re-targets the pending change. This happened: `trigger3.g`'s heater restore (`T T0 P0` … `T T-1 P0`) made the DWC filament load after a boot end with no tool selected, and `M701` failed with "No tool selected". Restore a heater with `M568 P<tool>`, which needs no selection.

### Command Queueing and Execution Order
RRF maintains a **move queue** (look-ahead buffer) for G0/G1/G2/G3 movement commands, and a **deferred command queue** for certain non-movement commands. Together these operate as a single logical queue. Commands from job files and macros are queued — meaning they are acknowledged immediately when placed in the queue, not when executed. This has important implications:

- **Always queued:** G0, G1, G2, G3 moves (except homing/probing moves which are special).
- **Queued when from a file** (and parameters contain no `{ }` expressions): M3, M4, M5 (non-laser), M42, M104, M106, M107, M117, M140, M141, M144, M280, M300, M568, and G10 (without L, with at least one P/R/S/axis parameter).
- **Wait for movement to stop:** Configuration commands (M93, M906, M201, M569, etc.), probing commands, G4, M400, and T commands. These drain the queue before executing.
- **Never queued:** Meta commands (`echo`, `if`, `set`, etc.) execute immediately and do not interact with the queue.
- **Forcing synchronization:** `M400` waits for all queued moves to complete (clears the queue). Use it when subsequent commands depend on motion being finished — e.g. before reading positions, checking sensors, or evaluating conditions that depend on physical state.
- **Bypassing the queue:** If a normally-queued command contains a parameter with an Object Model expression in `{ }`, it is **not** queued because the expression value may change and cannot be evaluated in queue context.

### File Inclusion (M98)
`M98 P"filename"` runs a macro. Relative paths default to `/sys`. Absolute paths use `0:/` (SD card root). Parameters are passed as additional G-code letters: `M98 P"macro.g" S100 Y"string"`. Inside the macro, access via `param.S`, `param.Y` (single uppercase letter). P and R are reserved — M98 consumes R itself as its pause-allowed flag, so an R argument silently never reaches `param.R`. Use `exists(param.S)` to check if provided. A command invoking a macro must be the last command on its line.

**Nesting limit:** RRF runs every macro in a new frame of the calling channel and refuses frame 11 (`MaxStackDepth = 10`, the same in 3.6); in SBC mode it then aborts every file on that channel, so the machine stops half-way. Frames come from `M98`, `M70x`, `G28`, `G29`, `G32`, `T`, `M24`/`M25`/`M0` and a blocking `M291`. That is why homing does not reload the operating mode (`align_z_axis.g` gives back only the Z stall reaction it changed), why `ensure_safety` has `check_doors_closed` written out, and why `load_filament_sensorless` ends the load when its homing leaves an axis unhomed. `tools/macro_depth.py` on the 3.7 branch checks a tree given as its argument, but its proofs (`EXCLUSIONS`) name the 3.7 files.

### Preconditions of the user macros
Every macro under `macros/` that moves, extrudes or heats refuses to start outside automatic mode and while a job file is processed (`job.file.fileName != null`); `load-filament`, `unload-filament`, `set-nozzle-diameter` and `calibrate_e_steps` (which the filament load of a paused print runs) allow the `"paused"` state. A job therefore never calls such a macro: `print_start` calls `sys/meltingplot/align_z_axis.g`, not the macro of that name. A macro that moves after minutes of waiting checks the mode again with `ce-declaration/operating-mode/wait-automatic.g`: `ensure_safety` alone returns while `daemon.g` is still running `automatic.g`.

### M99: Early Return from Macro
`M99` returns from the current macro early. Not required at end of file — macros naturally return at EOF.

### Variables
- **Global:** `global <name> = <expr>` to declare, `set global.<name> = <expr>` to assign. Persists across macros.
- **Local:** `var <name> = <expr>` to declare, `set var.<name> = <expr>` to assign. Scoped to the current block.
- **Parameters:** `param.<letter>` — single uppercase letter, from M98 call.

### Named Constants
- `result` — firmware built-in: 0=success, 1=warning, 2+=error, -1=M291 cancelled/timed out. Set after each G/M/T command. Meta commands do not change `result`.
- `iterations` — completed loop iterations (0-based) for innermost `while` loop.
- `input` — most recent M291 message box input (modes 4-7).
- `line` — current line number in executing file.

### Error Handling
Two distinct mechanisms are used in this codebase:

**Firmware `result`** — check after G/M commands:
```gcode
G32
if result != 0
  echo "Error: bed leveling failed"
  abort
```

**Project `global.result`** — cross-macro error propagation:
```gcode
set global.result = 0
M98 P"0:/sys/meltingplot/check_doors_closed"
if global.result != 0
  echo "Error: doors not closed"
  M99
```

### Loop Safety
`while` loops should include an `iterations` guard to prevent infinite loops (no way to break out except machine reset):
```gcode
while condition
  if iterations > 200
    echo "Error: timeout"
    break
```

### Expressions
Use `{ }` for expressions inside G-code commands: `G1 X{move.axes[0].max - 10}`. The `^` operator concatenates strings. The `#` operator gives array/string length.

### daemon.g
`sys/daemon.g` is executed repeatedly by the firmware as a background loop. It should contain a `while true` loop to avoid reopening the file every 10 seconds.

**NEVER use blocking / movement-synchronising commands in `daemon.g`.** The daemon is the machine's safety loop (door interlock, unsafe-state halt, temperature/idle/stall monitoring). Any command that waits for motion to finish freezes the *entire* loop until the print's motion stops — so during a print the daemon is dead for minutes, all safety checks included. Worse, on unblocking it runs one iteration with stale motion-tracking state (`last_machine_position`, `last_axis_motion_time`, `var.now` frozen at the block time), which reads as a huge position jump → `potential_unsafe_state = true` → if `print_end` has meanwhile flipped the door switches, the mode logic fires `M112` (emergency stop). This actually happened: an `M92` issued from the daemon froze it for 44 s until print end, then emergency-stopped the machine and dropped all CAN boards. Forbidden here: anything that calls `LockAllMovementSystemsAndWaitForStandstill` — `M92` (steps/mm), `M201`/`M203`/`M204`/`M205`, `M569`/`M906`/`M913`, `G4` dwell, `M400`, probing/homing (`G28`/`G30`/`G32`), `T` tool changes, `M109`/`M190`/`M116` waits. Allowed: object-model reads, `set`/`if`/`while`/`echo`, and non-blocking deferred commands the daemon already uses (`M220`, `M221`, `M104`/`M140`/`M568`, `M106`, `M117`/`M118`, `M291` with non-blocking `S0`/`S1`). Anything that must run at standstill (e.g. applying an e-steps correction) has to be deferred to a context that may block — a pause/trigger macro or the operator — never the daemon.

### The mode-downgrade window — no position-perturbing commands after the settle
The daemon's motion tracker flags `potential_unsafe_state` on **any exact change** of a reported position (`move.axes[].machinePosition`, `move.extruders[].position` compared with `!=`) — physical motion is not required. Commands that rewrite steps/mm, positions, offsets or transforms perturb these values by at least a float/rounding epsilon: `M92` (an `M92 E` sets the reported extruder position to 0: `AdjustEndpoint` → `Move::ChangeSingleEndpointAfterHoming` writes the movement state's endpoint into the motor position; every `M92 E` in the QA journals of 2026-09-30 and 10-02 on the 3.7 branch did that, also at an unchanged value - so every `T` whose `M703` loads an e-steps file zeroes it too; RRF 3.6.4 has the same code path), `G92`, `G10 L2`/`L20`, `T` tool changes (inverse-transform switch), `M290`, `G29`/`M375`, `M579`. Mid-print this is harmless — doors closed, `switch_checked` true, the automatic branch ignores unsafe state. **Fatal is the combination with the mode downgrade:** clearing `door_*_switch_checked` while `machine_mode` is still `"automatic"` and unsafe state is set fires `M112`. Rule for every sequence that ends by clearing the checked flags (`print_end` is the canonical one, reached from the job end-gcode, `stop.g` and `cancel.g`): all position-perturbing commands run **before** the `M400` + `G4 S1` settle, so the daemon's 0.25 s motion window expires while the flags are still true; between the settle and the flag clear only meta commands (`set`/`if`/`echo`) and position-neutral M-codes (`M106`, `M118`, `M568`, `M140`) are allowed. Never append code to the tail of `print_end` without checking this — the settle is the boundary, not the end of file. This actually happened 2026-08-22: the `M92 E{baseline}` restore, placed after the settle, emergency-stopped the machine at print end after 22 h; the fix was moving it before the settle, not changing the command.

### Setting Tool Temperatures
Prefer `M568 P<tool> S<active> R<standby>` over the legacy `G10 P... S... R...` form — G10 is overloaded (tool offsets L2/L20, retraction), M568 is the dedicated RRF 3.3+ command and also controls the heater mode (`A0`=off, `A1`=standby, `A2`=active; without `A` only the setpoints change). Whenever an active heater is required, pass `A2` explicitly: selecting a tool (`T0`) activates its heaters only as a side effect, and neither G10 nor an A-less M568 changes the heater mode — never rely on the tool-selection side effect to have the heater active.

### Comment Style
Scripts start with a brief description comment. Inline comments explain hardware-specific M/G-code parameters. From RRF 3.6.0, comment indentation is no longer significant.

### Filament Loading and DWC Interaction
The RRF filament system predates meta G-code, creating timing constraints. Key issue: `move.extruders[n].filament` in the Object Model is NOT updated until `load.g` completes, so `load.g` cannot query its own filament name.

**DWC filament load sequence:** `T0` (tpre0→tpost0→M703, but no filament name yet) → `M701 S"name"` (load.g runs, OM updates after) → `M703` (config.g runs, OM is now correct). Only the final `M703` → `config.g` has the correct filament identity.

**Deferred loading pattern:** a profile's `load.g` is a single call to the shared wrapper `sys/meltingplot/filament_load.g` (`M98 P"0:/sys/meltingplot/filament_load.g" F"<name>"`), which reads temperatures from `temps.g`, sets them and arms `global.deferred_filament_load[state.currentTool]`, then exits without physically loading. The centralized `sys/meltingplot/load_filament_sensorless_conditionally.g` (run from the machine-generated `config.g` — the only post-M701 hook) consumes the flag and calls `load_filament_sensorless`; it records the dispatched filament in `global.filament_physical_load_name` BEFORE clearing the flag (watchdog race ordering — keep it that way). The flag belongs to the `M703` right after its `M701`, on the channel that sent the `M701`: `automatic.g` marks its own channel in `global.filament_config_only` (index `state.thisInput`) around its `M703`, and no load starts on a marked channel, so the daemon's mode switch never takes over a DWC load. `tpost0.g` drops a flag still set before its own `M703`, with a warning. `unload.g` is likewise one call to `sys/meltingplot/filament_unload.g`. A failed physical load is handed to `daemon.g` in `global.filament_loading_error`, set once at the end of `load_filament_sensorless`, after its last decision: the daemon drops the assignment (`M702 P0`) and clears the flag within one cycle, so the load decides on the local `var.load_failed` and never reads the global back (it did, and the daemon's clear made a failed load run the e-steps calibration and leave the heater on).

**`abort` is forbidden in the filament load/unload path.** `abort` terminates all nested macros *and the current print file* — so a broken filament profile, a missing `temps.g` or a stray console `M701`/`M702` would kill a running job over a configuration error. `filament_load.g`, `filament_unload.g` and everything they call warn and return instead: `M118 P0 S"Error: …"` (P0 reaches every channel; `echo` only answers the calling one) followed by `M99`. Returning early is the safe outcome, not a silent one — the load path bails out before arming `deferred_filament_load`, and the unload path before the physical unload, which is exactly the signature the broken-profile watchdog in `daemon.g` detects, reports and cleans up.

**Machine-owned profile files:** `filaments/<name>/config.g`, `load.g` and `unload.g` are auto-generated boilerplate — never hand-edit them. `tpost0.g` regenerates all three via `sys/meltingplot/regenerate_filament_config.g` on every tool change with an assigned filament; a missing `config-override.g` is created by renaming the existing `config.g` (M471), which auto-migrates foreign/DWC-created profiles. The helper must only run in blocking-capable contexts (tpost0, macros), never in `daemon.g`. Per-material data lives in two user-editable files: `config-override.g` (M572/M207/M143/M309/…) and `temps.g` (sets `global.filament_temp_active`/`_standby`/`_unload`; `_unload = 0` means "unload at active temp"). `temps.g` exists because the temperatures can neither live in the machine-generated `load.g`/`unload.g` (RRF cannot read values back out of G-code files, so regeneration would lose them) nor be passed as an `R` parameter (M98 consumes R as its pause flag — the pre-`temps.g` `S<active> R<standby>` form silently always used standby 160). `load.g`/`unload.g` are only regenerated once `temps.g` exists; for foreign profiles it is created by the `repair-filament-profile` macro (prompted temps). A brand-new profile is created by `macros/meltingplot/maintenance/create-filament-profile` (prompts name, temperatures and the print parameters, writes every file, then calls the regenerator).

**Nozzle diameter and nozzle-specific profile data:** a profile describes a *material*, not a material/nozzle combination — there is one `PLA` profile, not `PLA 0.4mm` and `PLA 0.8mm`. The installed nozzle is a property of the **tool**: `global.nozzle_diameter[tool]` is declared in `globals` and persisted per tool in `sys/meltingplot/nozzle<tool>.g`, written by the shared `sys/meltingplot/store_nozzle_diameter.g` (`D<diameter> T<tool>`, hands the two-decimal key back in `global.result`) and loaded by `globals` (fileexists-guarded) — a nozzle change must survive a power cycle. Two callers ask for the value: the `macros/meltingplot/maintenance/set-nozzle-diameter` macro, and `sys/meltingplot/confirm_nozzle_diameter.g`, which `load_filament_sensorless` runs at the feed prompt — after a filament change was triggered but **before** `calibrate_e_steps` — as a dropdown with the configured diameter preselected, so the nozzle-specific calibration files are never written under a stale key. Cancelling it keeps the configured value (`J2`, never `J1` — the confirmation must not abort a load), and a changed diameter is re-applied with `load_nozzle_config.g`, **not** `M703`: that macro runs from inside the profile's own `config.g`, so `M703` would re-enter the executing file. Like `last-filament-temp.g` these files are machine-local state: they are written on the machine, never shipped with the repo, and a config update must not overwrite them.

**Never concatenate the raw diameter into a file name.** RRF keeps the decimal places the value was written with: `0.4` renders `"0.4"`, `0.4000` renders `"0.4000"`, and any computed value renders `"0.4000000"` — three different, silently wrong file names for the same nozzle. The key is always derived as a fixed-width two-decimal string by `sys/meltingplot/sformat.g`: `M98 P"0:/sys/meltingplot/sformat.g" F{global.nozzle_diameter[<tool>]} D2 W0` → `"0.40"`, `"1.20"`. `sformat.g` returns through `global.result` (RRF macros cannot return a value). **`global.result` is only valid immediately after the call that set it** — no macro saves or restores it, and none may assume it survives an intervening call. A macro that needs an error code captures it into a local `var` on the very next line (see `load_filament_sensorless` around the `calibrate_e_steps` call); a macro that produces one sets it explicitly. Everything that depends on the nozzle lives in `filaments/<name>/nozzle-<key>.g` (max volumetric flow rate, M572, M207, M309); the machine-generated `config.g` runs `config-override.g` first and then `sys/meltingplot/load_nozzle_config.g S"<name>"`, which picks `nozzle-<key>.g` of the current tool if it exists, so nozzle values override material values. That selection deliberately sits in a static macro rather than being emitted into `config.g`: keep the generated `config.g` to plain `M98` calls. Meta code (`var`/`if`) written by `echo` needs quotes inside quotes, exists only on the machine and is reviewable nowhere, so a quoting mistake in it is invisible in the repo and breaks all 30 profiles at once — while the same logic in a static macro is ordinary, diffable source. A missing `nozzle-<key>.g` is not an error — the material-wide values from `config-override.g` then stand, which is what keeps profiles predating the split working. It is nevertheless *offered* rather than merely tolerated: `sys/meltingplot/create_nozzle_config.g` asks whether to add the values for the installed nozzle (enter them, write defaults, or not now) and writes the file, handing back `0` in `global.result` when it wrote one so the caller can apply it with `load_nozzle_config.g`. That offer is called only from the interactive paths — `confirm_nozzle_diameter.g` (at the filament-load prompt, where the operator has just selected the profile and the new values still reach the load and the e-steps/NLE calibrations that follow), `set-nozzle-diameter` after a nozzle change, and `create-filament-profile`, which shares the same prompts instead of duplicating them. It must never move into `load_nozzle_config.g` itself: that one runs from the generated `config.g` on every `M703`, hence also from `print_start`, `pause.g`, `resume.g`, `trigger3.g` and the MFM auto-recovery, where a blocking `M291` would stall the print — and the load path already sits at macro nesting depth 7 of the 10 RRF allows. Because M572/M207/M309/flow rate are *global machine state* (whatever the previously loaded filament set stays active), the nozzle file always writes all of them explicitly instead of only the deviating ones.

**Broken-profile watchdog (`daemon.g`):** a DWC-created profile missing the standard lines fails silently (M701 registers the filament, nothing physically loads). Since `fileread()` cannot parse G-code files, detection is behavioral: within 60 s of an OM filament-name change either `global.filament_physical_load_name` must match (load dispatched) or the profile is broken — the daemon then distinguishes load.g vs config.g failure via the stuck deferred flag, warns (M291 S1 + M118, naming the missing line and the `repair-filament-profile` macro), captures the name in `global.filament_broken_profile`, and force-unloads: `global.filament_forced_unload = true` + `M702 P0`. The forced flag makes `filament_unload.g`/`unload_filament` return immediately (first-statement guard, which self-clears the one-shot flag so it can never get stuck set), so the daemon's M702 only clears the assignment and cannot block. The name→"" transition without `filament_physical_unload_done` flags a broken `unload.g`. `macros/meltingplot/maintenance/repair-filament-profile` is the canonical fix: it writes `temps.g` (prompted temps, or kept if present) and then regenerates config.g/load.g/unload.g via `regenerate_filament_config.g`.

### MFM (Rotating Magnet Filament Monitor) — Firmware Semantics
Verified against RRF source (`RotatingMagnetFilamentMonitor.cpp`, `Duet3DFilamentMonitor.cpp`). Config here: `M591 P3 D0 R60:180 E5 L25.3` (tolerance 60–180 %, 5 mm check segment, 25.3 mm/rev sensitivity).

**Ratio / pause trigger is per-segment, NOT cumulative.** Each ~`E`-mm segment computes `lastMovementRatio = (measuredRevs / commandedMm) * mmPerRev`, i.e. `real filament / commanded filament`. `commandedMm` is derived from **e-steps** (`steps / e-steps`). Pause: `lastMovementRatio < R-min` → P=4 (tooLittleMovement), `> R-max` → P=5 (tooMuchMovement). So a wrong e-steps value is a **constant** ratio offset (`e_steps_configured / e_steps_real`), it does **not** mathematically integrate.

**Why long prints false-pause anyway (e-steps error class):** a constant bias parks the baseline closer to the `R`-min/max wall, so normal per-segment measurement noise (slip, backlash, retracts) crosses the threshold eventually — probability of ≥1 false trip → 1 as segment count grows. Statistically inevitable over time, not integration. The transient handlers (swing/oscillation suppression, auto-recovery) do NOT address this systematic class — recovery either falsely "confirms" (reading still biased >50 % → resume → re-trips → loop) or falsely "fails" (biased <50 % → stays paused though filament is fine).

**Remote (CAN/toolboard) computation — verified against `Duet3Expansion/.../RotatingMagnetFilamentMonitor.cpp` (3.6.3-rc.1):** our MFM is on the toolboard (CAN addr 20), so `Check`/`CheckFilament` run **on the toolboard**. The toolboard maintains and **integrates over the whole print** `totalExtrusionCommanded` and `totalMovementMeasured` (accumulated every comparison in the `comparing` state, never reset mid-print). From those it derives `MeasuredSensitivity = totalExtrusionCommanded/totalMovementMeasured` (= `calibrated.mmPerRev`) and `avgPercentage = totalMovementMeasured*mmPerRev/totalExtrusionCommanded*100`, and ships a subset back via `FilamentMonitorDataNew2`→`UpdateLiveData`. **This is where a systematic e-steps/sensitivity error integrates** — every comparison biases in the same direction, so `avgPercentage`/`calibrated.mmPerRev` converge tightly on the bias factor as the print grows.

**Pause trigger is still per-segment, not the integral.** P=4/P=5 fire on `lastMovementRatio = (amountMeasured/amountCommanded) * mmPerRev` per ~`E`-mm segment using the **configured** `L` (NOT `MeasuredSensitivity`). So `calibrated.mmPerRev` is an *output* of the integrating totals, not fed back into the decision. The "inevitable pause on long prints" is the per-segment value on a bias-shifted baseline + measurement noise eventually crossing `R-min`/`R-max` — same root cause as the integral, visible in two places.

**Which OM fields exist remotely:** the whole **`calibrated.*` subtree is gated on `IsLocal()`** (RRF main-board OM table) → **NOT exposed in the main-board OM for remote monitors** (the toolboard still *computes* it internally, it's just not surfaced as `sensors.filamentMonitors[0].calibrated`). Remote-safe OM fields (gated only on `hasLiveData`, populated from the CAN message): `avgPercentage`, `lastPercentage`, `minPercentage`, `maxPercentage`, `position`, `totalExtrusion`. `configured.*` (your `L`/`R`/`E`) lives on the main board, always available.

**Detection signal (remote-safe):** use `avgPercentage` — it equals `mmPerRev/MeasuredSensitivity*100`, i.e. **`avgPercentage` IS the integrated bias factor in percent**, and it's the CAN-transported view of the same integral that backs the (locally-only) `calibrated.mmPerRev`. Systematic bias = `avgPercentage` settling stably away from 100 % once `totalExtrusion` is large enough for the whole-print mean to converge, with a **narrow** `maxPercentage − minPercentage` spread. A real jam looks opposite: sudden drop, high variance, worsening, recovery test fails. Caveat: `min`/`maxPercentage` are **all-time running extremes, never reset mid-print** (post-jam the min stays low forever) — they corroborate early-print stability but are not a live variance measure.

**Fundamental ambiguity:** the MFM **cannot** distinguish a wrong e-steps from a wrong `L` (sensitivity) — both are the same measurement (commanded-mm vs measured-revs×L mismatch), and both look like genuine constant under-/over-extrusion. Therefore **never silently auto-compensate** (e.g. pulling `L` to `calibrated.mmPerRev`): that masks a real e-steps fault and prints dimensionally wrong parts while the MFM reports 100 %. Detect → **warn the operator** to recalibrate; only re-center adaptively (to save an in-progress print) alongside a persistent warning.

**`avgPercentage` is a whole-print integral, restarts only on pause/stop.** The toolboard's `totalExtrusionCommanded`/`totalMovementMeasured` are only ever `+=` in `CheckFilament`; they restart when the monitor goes `idle` via `Clear()`→`Reset()` (= not printing, i.e. pause/stop), never mid-print, and `M92` does not touch the monitor. So after an e-steps correction `avgPercentage` does **not** return to 100 % within the same print (historical biased extrusion stays in the mean) — do not use it as a success criterion. The per-segment `lastPercentage` (the actual P=4/P=5 trigger) normalises right after the correction; that's what matters.

**Only an e-steps change fixes the bias; `M221` does not.** The MFM derives `commandedMm` from e-steps (`steps / e-steps`), so the extrude-factor `M221` scales the issued steps → both physical feed *and* the MFM's `commandedMm` move together → ratio `measured/commanded` is unchanged. `M221` cures the under/over-extrusion but **not** the inevitable MFM error. Only changing e-steps (`M92`) shifts the ratio toward 100 %. But `M92` blocks (standstill lock), so it **cannot** run in `daemon.g` (see the daemon.g rule) — applying a correction must happen in a context allowed to block (operator recalibration, or a pause/trigger macro), never the background loop.

**Implemented flow-bias detector — split: DETECT in `daemon.g`, APPLY in `filament-error.g`.** Detection (daemon, non-blocking) is a **time-sustained, settled drift — not a fixed distance** (a distance trigger reliably lands in an awkward section, e.g. many short moves the MFM reads poorly; the whole-print integral is instead intrinsically robust to momentary sections). Sampling every 60 s: inside the ±3 % deadband the window clears; outside it a settle window opens, and any move >3 % from the window reference restarts it (filters a *progressing* fault — a developing clog should pause, not be compensated). Only when avg stays outside the deadband **and** flat for the full 600 s window does the daemon compute the bounded target `clamp(stepsPerMm*100/avgPercentage, ±5 %)` into `global.mfm_esteps_suggested`, set `mfm_esteps_done`, and emit a non-blocking `M118` warning. **Application is deferred to `filament-error.g`** (a trigger/macro context that may block). The `M92` runs at the **very top, before all other checks**, on the *first* MFM error while a suggestion is pending and unapplied (`mfm_esteps_baseline == 0` guard). It must be here — **not** after the pause — because a resume reloads e-steps from the filament config and would wipe a later `M92`; applying on the first error (typically still one of the tolerated errors, which do not pause/resume) makes the correction stick and can resolve the bias before it escalates to a hard pause. `M92` blocks (`LockAllMovementSystemsAndWaitForStandstill`) → it stalls this trigger until the move queue drains, which is harmless because `filament-error.g` runs **out of band** (it is not the safety loop — that is exactly why the same `M92` is fatal in `daemon.g`). **`resume.g` re-asserts it**: resuming re-selects the tool, which reloads e-steps from the filament config and wipes the correction, so `resume.g` re-applies `M92 E{suggested}` after the reload (idempotent — `suggested` is the fixed clamped target). `print_end` restores `M92 E{baseline}` (no cross-print leak; each print re-detects) — **before** the `M400`/`G4 S1` settle, never after: M92's endpoint rescale perturbs the reported extruder position by a rounding epsilon the daemon reads as motion, which combined with the flag clear at the end of `print_end` fires the unsafe-state M112 (see "The mode-downgrade window", happened 2026-08-22). The earlier revision that applied `M92` *from the daemon* caused an emergency stop — never reintroduce that.

**The auto-recovery runs inside `pause.g`, never after the pause has committed.** RRF's only guard against a resume is the pause state: `M24` is ignored while "pausing"/"resuming" and accepted the moment the state is "paused", on every channel, and DWC greys out resume/jog/extrude only while "pausing". "Paused" is therefore an operator-open state — anything automatic that moves or extrudes during a pause must run *before* the pause commits, i.e. from within `pause.g`. `filament-error.g` arms `global.mfm_recovery_requested` right before its `M25`; `pause.g` consumes it after park + snapshot, runs `T R1 P0` → `mfm_auto_recovery` → `T-1 P0` and hands the verdict back in `global.mfm_recovery_last_result` (-1 = never ran). The earlier layout (recovery started by `filament-error.g` after `M25` returned) let an operator `M24` on HTTP interleave with the recovery on Autopause on 2026-09-03: `resume.g` pulled the head from X min onto the part while the recovery's 25 mm purge and nozzle clean ran there — blob, then a Y-driver position-tolerance collision. Commands on different channels are individually correct and simply interleave in the shared move queue; per-channel modes (`G90`/`M83`) are not the issue.

**Reduced speed depresses the MFM reading, so the MFM path never lowers the speed.** At a lower print speed the rotary sensor reads *lower*, not higher: stiction and quantisation at the wheel, and a larger relative ooze/PA share at low speed. The former `M220` backoff on P=4/P=5 (60/40/20 %) therefore made the errors worse. Its reading-gated restore deadlocked, and the time-based restore in `daemon.g` that broke the deadlock existed only because of it. Both were removed on the 3.7 branch on 2026-09-24 and backported.

`filament-error.g` pauses the print hard on the first P=4, and the auto-recovery decides. It tolerates the first 3 P=5 errors within 30 mm of extrusion by counting them in `mfm_error_count`; an error 30 s or more after the previous one starts a fresh count, checked when the error arrives. The P=4 tolerance went on 2026-10-03 (3.7, backported): in the QA journals of 10 jobs (2026-09-29 .. 10-02) the raw wheel angle showed the filament moving (≥ 80 % of the commanded) in 2745 MFM segments and none of them read below 74 %, while every segment below 60 % was a real stall (0-62 % moved). The tolerance never caught a misread, it only delayed the pause: at 0.1 mm layers a 5 mm segment takes 20-60 s, so the errors came more than 30 s apart, each started a fresh count, and only the 30 mm guard paused, 2-4 min into the stall (job 20261002-154706, first stall at Z 17.9-18.6). The "false positive" verdicts that once argued for the tolerance came from the auto-recovery, which is no proof: in that job all five recoveries reported a false positive (purge 98-103 %), and each followed a real stall. The purge into air shows that the filament path is free at that moment, not that printing will feed.

The flow-bias detector samples only at full speed: `move.speedFactor < 1` clears its drift window.

The heater-PWM fast-fail was removed as well. It checked `avgPwm < 0.15` and skipped the recovery when the value was low. On 2026-09-21 it confirmed two false positives. `avgPwm` is a 5 s average from the toolboard (`HeatPwmAverageTime`), and it drops whenever the heater gets less power, not only when no filament flows.

### Auto-Generated Files in Filament Directories
Calibration macros generate config files in filament directories, and `config.g`, `load.g` and `unload.g` are machine-generated by `regenerate_filament_config.g`. None of these should be hand-edited — per-material customizations belong in `config-override.g` (parameters), `nozzle-<key>.g` (nozzle-specific parameters) and `temps.g` (temperatures).

A calibration result only ever describes the nozzle it was measured with, so `calibrate_e_steps`, `calibrate_nle` and `calibrate_pa` write `config-auto-esteps-<key>.g`, `config-auto-nle-<key>.g` and `config-auto-pa-<key>.g` (`<key>` = the two-decimal nozzle key, e.g. `0.40`). `tpost0.g` loads the file matching the installed nozzle and falls back to the unsuffixed name of profiles predating the split; `load_filament_sensorless` applies the same fallback when deciding whether an NLE calibration exists.
