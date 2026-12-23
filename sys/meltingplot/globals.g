; Global variables for MeltingPlot system
;
; Grouped by SAFETY RELEVANCE first, by topic second. The tier a variable sits in says
; what a wrong value costs, so that anyone editing a default here - or assigning one in
; global-override.g - sees immediately what is at stake:
;
;   TIER 1  safety critical. Feeds the CE door interlock, the operating-mode switch, the
;           heater limits, the stall watchdog or an M112 path. A wrong value can injure
;           the operator or wreck the machine. Every default here must fail SAFE - doors
;           open, state unsafe, machine hot - never the convenient value. Its flags are
;           bit-flip hardened (see there): no bools, two int patterns, type-safe reads.
;   TIER 2  process integrity. A wrong value ruins a print, mis-calibrates or pauses a
;           job; nothing becomes dangerous. Defaults are the neutral "nothing known yet".
;   TIER 3  cosmetic and diagnostic. LED bookkeeping, debug output, cycle timing, the
;           cross-macro error channel.
;
; Moving a variable between tiers is a change of its meaning - move the declaration with
; it, so the file keeps telling the truth about what is safety relevant.
;
; The order of declarations is not free:
;   - a declaration must precede every use of it (idle_heater_cutoff_done sizes itself
;     from idle_heater_timeout, so it has to follow it)
;   - a value persisted in a file is loaded directly after its declaration
;   - arrays indexed by tool/axis/heater are sized explicitly, because globals load
;     before tools, axes and heaters exist
;   - global-override.g is loaded last: it may only assign, so everything it may touch
;     has to be declared by then


; move the machine-owned files of a pre-3.7 configuration into sys/overrides/ and
; sys/generated/ before anything below reads them (idempotent, see the macro;
; dsf-config.g calls it too)
M98 P"0:/sys/meltingplot/migrate.g"

; ==============================================================================
; TIER 1 - SAFETY CRITICAL
; ==============================================================================

; --- bit-flip hardened states -------------------------------------------------
; No flag in this tier is a bool. A bool is a single bit away from its opposite, so one
; flipped RAM bit (no ECC on the Duet) turns "door open" into "door closed" without any
; trace. Every flag is stored as one of two int patterns of maximal Hamming distance:
;   0x55555555 = 0101 0101 ... 0101  <-> true     renders as "1431655765"
;   0xAAAAAAAA = 1010 1010 ... 1010  <-> false    renders as "2863311530"
; All 32 bits differ, so no single, double or triple bit flip can turn one valid pattern
; into the other - a corrupted value is never a valid state. Verified on the machine
; (2026-09-13): RRF parses 0xAAAAAAAA as uint32 (2863311530, not as a negative int32),
; a global holds it type-stable, and comparisons against the int32 0x55555555 work.
;
; WRITING: assign the hex literal.  set global.door_left_open = 0xAAAAAAAA
; There is deliberately no named constant for the patterns - a constant would itself be
; a single global that a bit flip breaks for every consumer at once.
;
; READING: always through the string coercion "" ^ and against the rendered decimal:
;   ("" ^ global.door_left_open) == "2863311530"            "door closed"   (permissive)
;   ("" ^ global.potential_unsafe_state) != "2863311530"    "unsafe"        (restrictive)
;   ("" ^ global.door_left_switch_checked) == "1431655765"  "edge seen"     (permissive)
; The coercion is what keeps the CHECK itself alive: a direct comparison such as
; global.x != 0xAAAAAAAA throws "expected numeric operand" the moment x is not a number
; (verified on the machine with set global.x = true), and an expression error aborts the
; file that evaluates it - in daemon.g that is the safety loop. "" ^ x turns any type
; into a string (RRF meta-command reference, "Literals"), so a bool, null, float or a
; flipped type tag is just one more string that matches neither pattern.
; The rule is about the PERMISSIVE branch: it is reachable only by exact equality with
; the permissive pattern; the restrictive branch is the inequality, so every corrupted
; value lands there. Which pattern is permissive is stated at each declaration:
;   permissive 0xAAAAAAAA (false): door_left_open, door_right_open,
;                                  potential_unsafe_state, machine_is_hot,
;                                  idle_heater_pause_hold[]
;   permissive 0x55555555 (true):  door_left_switch_checked, door_right_switch_checked,
;                                  sensorless_z_homing, closed_loop_homing,
;                                  idle_heater_cutoff_done[], z_motor_stalled[],
;                                  z_motor_stall_complete, machine_mode_safe
; Never a bare "if global.x", never "== true"/"== false", never a numeric comparison
; against a pattern. Strings in this tier (machine_mode, saved_*_heater_state*) are read
; the same way, ("" ^ global.machine_mode) != "automatic", for the same reason.
;
; CONFIRMING: the patterns protect the VALUE, they do not protect the DECISION. A branch
; body can also run because the flow that led to it was wrong - a mis-evaluated condition,
; an EMI blip on the sensor the condition read, or the flag changing right after it was
; read. So every branch entered because a Tier-1 flag (or a door sensor) read PERMISSIVE
; re-reads it as its first statement, with the inverse comparison, and takes the
; restrictive path when the two disagree:
;   if ("" ^ global.door_left_open) == "2863311530"            ; gate: closed
;     if ("" ^ global.door_left_open) != "2863311530"          ; confirm: still closed?
;       <restrictive>
; The confirm re-evaluates, it does not reuse the first result - so it catches a wrongly
; taken branch whatever the source. For a GLOBAL the second read is also a genuinely new
; value: nothing caches it, and a write from another channel between the two reads is
; seen. For an OM field such as sensors.gpIn[] the second read is a second lookup, but in
; SBC mode how much the underlying model refreshed in between is not documented - so a
; sensor confirm is reliable against corrupted flow and only opportunistic against EMI
; (trigger4.g is the deliberate EMI double-check on the trigger path).
; Two rules keep the redundancy from becoming a hole itself:
;   - it may only ever move the outcome toward the RESTRICTIVE side. Never confirm a
;     restrictive branch - a downgrade, a heater cutoff, a halt - into a permissive one,
;     or the second read becomes a way to skip the safe action. The one documented
;     exception is trigger4.g, which re-reads the door SENSORS (not a flag) before the
;     downgrade to reject EMI, and where the daemon still performs the downgrade anyway.
;   - a disagreement is reported (M118 P0) and resolved restrictively, NOT halted. It is
;     not provably corruption: an operator can open a door in the window between the two
;     reads, and that legitimate race must not fire M112. Only a value that is neither
;     pattern is provable corruption, and that is what the DETECTION below halts on.
; Guard-style consumers (if ("" ^ global.machine_mode) != "automatic" -> abort) have their
; permissive branch in the fall-through, so their confirm is the same guard written a
; second time, with its own message - that is what catches the guard being skipped.
;
; DETECTION: daemon.g halts (M112) when a flag that persists between iterations holds
; neither pattern - the door states, the switch_checked flags, and machine_mode holding
; neither of its two strings - because nothing but the daemon or the two operating-mode
; scripts ever writes them: such a value means RAM, or an operator, is not to be trusted.
; potential_unsafe_state and machine_is_hot are recomputed by every daemon iteration
; and need no persistence check. Numeric values cannot be pattern-encoded (they are
; compared with < and >); they are bounded by plausibility instead, see each of them.
; In DWC the flags show as 1431655765 (true) and 2863311530 (false).

; --- CE operating mode --------------------------------------------------------
; "default" is the restricted mode of the CE declaration (keepout zone, 60 mm/min,
; reduced motor currents, every heater capped at 50 °C); "automatic" releases full
; speeds, currents and temperatures. Only daemon.g switches it, and only through
; ce-declaration/operating-mode/{default,automatic}.g - never assign it elsewhere, so any
; value other than the two strings is corruption and daemon.g halts on it.
; The upgrade requires both doors closed AND both door switches verified.
; Read rule: whoever GATES a permissive action tests for "automatic" (either
; == "automatic", or != "automatic" -> abort); whoever PERFORMS the downgrade (trigger4.g,
; the daemon's elif) tests != "default", so a corrupted string still downgrades.
; machine_mode_safe mirrors it as a hardened pattern: 0x55555555 automatic (permissive),
; 0xAAAAAAAA default. It exists for trigger T3 (trigger3.g, the heater restore), whose
; expression may hold no string literal; the string stays for every other reader (macros,
; CHX 350 UI, QA plugin). The two operating-mode scripts write both: default.g the mirror
; first, automatic.g the mirror last, so T3 fires only once the switch is complete. daemon.g
; cross-checks the pair: a mismatch re-runs the mode script the doors call for, a value that
; is neither of its two halts. Declared at the end of this file - T3 reads it on every
; main-loop pass.
global machine_mode = "default"              ; boots restricted, the daemon upgrades

; --- door interlock -----------------------------------------------------------
; Both doors are assumed OPEN at boot: the daemon's first iteration reads the switches
; and clears the flags, so a broken or unread switch can never look like a closed door.
; *_switch_checked is the proof that a real open->close edge was seen for that door and
; is the gate for automatic mode. daemon.g mirrors it in a script-local var, because a
; global can be set by hand in DWC to fake automatic mode - a mismatch clears both.
; Clearing the checked flags while machine_mode is still "automatic" and
; potential_unsafe_state is set fires M112: see "the mode-downgrade window" in CLAUDE.md
; before appending anything to the tail of print/finish.g.
global door_left_open = 0x55555555           ; 0x55555555 open, 0xAAAAAAAA closed (permissive)
global door_right_open = 0x55555555
global door_left_switch_checked = 0xAAAAAAAA ; 0x55555555 edge seen (permissive), 0xAAAAAAAA not
global door_right_switch_checked = 0xAAAAAAAA
; (door_ignore_trigger was removed 2026-09: print/prepare.g set it but nothing ever read it -
; the door triggers run off the pins via M581. door_left/right_state_transition were removed
; 2026-09 as well: daemon.g set them on every door change, nothing ever read them)

; --- unsafe-state detection (daemon motion tracker) ---------------------------
; potential_unsafe_state is true while anything moved within the last 0.25 s. It is what
; makes a mode downgrade with motion in progress an emergency stop, so it is recomputed
; from scratch by every daemon iteration and must never be latched elsewhere. The daemon
; collects the verdict in a local and writes the global once, after the tracker loops:
; trigger4.g reads it concurrently, and a reset of the global at the top of the loop read
; "safe" during motion until the loop reached the moving axis.
; It flags any EXACT change of a reported position, physical motion or not: M92, G92,
; G10 L2/L20, T, M290, G29/M375 and M579 perturb these values by a rounding epsilon and
; therefore count as motion (CLAUDE.md, "the mode-downgrade window").
; Defaults to unsafe so a machine whose daemon has not run yet is never treated as safe.
global potential_unsafe_state = 0x55555555   ; 0x55555555 unsafe, 0xAAAAAAAA safe (permissive)
; tracker state, one entry per axis (X, Y, Z, U) / per extruder. Sized explicitly.
; Numeric, so not pattern-encoded. A flipped motion_*_pos element differs from the OM on
; the next iteration, reads as motion and is overwritten (restrictive, self-healing). A
; motion_*_time element flipped into the future reads as "inside the window"
; (restrictive); daemon.g reports and re-dates it. A flip into the past is not detectable
; and can only shorten the 0.25 s grace window of that one axis - residual risk.
global motion_axis_pos = vector(4,0)
global motion_axis_time = vector(4,0.0)
global motion_extruder_pos = vector(2,0)
global motion_extruder_time = vector(2,0.0)
; per-axis / per-extruder delta of the last observed move (0 = standstill). Written by
; the daemon only. The axis deltas are diagnostics; an extruder delta that is not 0 once
; its window has expired is the daemon's "extruder stopped" edge, which books the spool
; (read coerced, so it cannot throw) - a flip causes at most one extra booking.
global motion_axis_delta = vector(4,0)
global motion_extruder_delta = vector(2,0)

; --- hot surfaces and heater safety -------------------------------------------
; machine_is_hot drives the red warning LED whenever the machine is not in automatic
; mode. Defaults to hot so the warning is on until the daemon has actually measured
; bed, hotend and chamber below 50 °C.
global machine_is_hot = 0x55555555           ; 0x55555555 hot, 0xAAAAAAAA cold (permissive)

; idle heater cutoff - fire prevention for a machine left heated. Per-heater, indexed by
; heater number: heater 0 = bed by definition, heaters 1..#tools = tool heaters (heater h
; ↔ tool h-1), further heaters may follow. Sized explicitly because globals load before
; heaters exist.
; idle_heater_timeout: daemon.g caps the effective value at 7200 s, so a flipped high bit
; cannot disable the cutoff; raise the cap in daemon.g if a longer timeout is ever wanted.
; idle_since: upTime is monotonic, a value above state.upTime is impossible - daemon.g
; warns and treats it as timed out.
global idle_heater_timeout = {3600, 1800}                                   ; cutoff timeout (s): [0]=bed 60min, [1]=hotend 30min, effective max 7200
global idle_heater_pause_hold = {0x55555555, 0xAAAAAAAA}                    ; 0x55555555 keep on while paused with a job loaded (permissive; bed: preserve adhesion for resume), 0xAAAAAAAA cut off
global idle_heater_cutoff_done = vector(#global.idle_heater_timeout, 0xAAAAAAAA)  ; per-heater edge flag: 0x55555555 cutoff done (permissive: skip), 0xAAAAAAAA not; cleared on re-enable/activity
global idle_since = 0                                                        ; state.upTime of last detected activity (0 = boot)

; heater states saved by trigger4.g when a door opens and restored by trigger3.g when it
; closes again - the door interlock turns the heaters off, these remember what to bring
; back. "off" is the safe default: a restore that runs without a preceding save leaves
; everything off instead of switching an unattended heater on. trigger3.g restores only
; "active"/"standby" and warns about any other value (corrupted or an OM state such as
; "fault"), leaving that heater off. Sized 2 like the other tool-indexed arrays.
global saved_bed_heater_state = "off"                    ; bed heater state before door open
global saved_tool_heater_states = vector(2, "off")       ; per-tool heater state before door open

; --- stall and driver watchdog ------------------------------------------------
; Z homing runs the four Z motors into their stops; driver-stall.g flags the stalls, arms
; z_motor_stall_deadline at the first and sets z_motor_stall_complete when all four
; reported. When the deadline has passed, trigger5.g (expression trigger T5, config.g)
; disarms the watchdog if all four reported within z_motor_stall_time_max seconds and halts
; the machine with M112 otherwise - a Z motor that keeps driving against its stop breaks
; the bed's joints. A process function, not CE.
; z_motor_stall_deadline is numeric: armed, it must lie within [upTime, upTime + 30] - past
; means the time is up, further ahead means it changed without driver-stall.g writing it
; (trigger5.g halts). Only trigger5.g writes it back to 0: T5 reads it three times per pass,
; and a reset between two of those lookups fired T5 (config.g); a stall move waits for the
; disarm (z-axis/align-motors.g). z_motor_stall_time_max is accepted in 1..30 by
; driver-stall.g, anything else arms 5 s with a warning.
global z_motor_stalled = vector(4, 0xAAAAAAAA)       ; per Z motor: 0x55555555 stalled (permissive: counts towards "all reported"), 0xAAAAAAAA not
global z_motor_stall_complete = 0xAAAAAAAA           ; 0x55555555 all four Z motors reported (permissive: trigger5.g disarms), 0xAAAAAAAA not - cleared by trigger5.g
; z_motor_stall_deadline is declared at the end of this file (trigger T5 reads it on every
; main-loop pass, see "read by expression triggers")
global z_motor_stall_time_max = 5                    ; seconds all four Z motors have to report their stall

; Z of the bed at its lower stop (after z-axis/align-motors.g's 1 mm spring relief), in the
; frame where Z0 is the nozzle touching the bed: the CAD nominal travel. align-motors.g sets
; it after squaring the bed, so the contact lies near Z0 until homez.g's touch probe sets the
; datum - that probe reaches no deeper than Z-2.1 (M208 Z min - dive height + touch H). Not
; M208's Z max (945), which keeps the bed 5 mm off the stop once the datum is probed. A
; longer nozzle or a thicker plate shortens the travel and puts the contact above Z0, which
; the probe reaches from its start at Z12; only a machine whose travel exceeds this value by
; more than ~2 mm assigns its own in global-override.g.
global z_lower_stop = 950.3                          ; mm, CAD nominal

; stall/driver-error suppression flags. They switch the machine's reaction to a stall
; off, so they must always be cleared again on every exit path of the macro that set
; them - a flag left set silently disables the watchdog for the rest of the session.
; Suppression is the permissive state: only the exact true pattern suppresses.
global sensorless_z_homing = 0xAAAAAAAA  ; 0x55555555 expected Z stalls (z-axis/align-motors.g / z-axis/set-new-height.g), 0xAAAAAAAA a Z stall is an E-stop
global closed_loop_homing = 0xAAAAAAAA   ; 0x55555555 driver-error.g tolerates closed-loop errors (homex/homey/homeu), 0xAAAAAAAA pause
; (ignore_stall_events was removed 2026-09: nothing ever read it)


; ==============================================================================
; TIER 2 - PROCESS INTEGRITY
; ==============================================================================

; --- installed nozzle ---------------------------------------------------------
; The machine-state values in this and the following sections (nozzle, filament
; diameter, spool, build plate) describe what is physically installed. They share one persistence pattern: declared
; here with a "nothing known yet" default, then overwritten by a machine-local file in
; sys/generated/ that a confirm macro (hardware/confirm-*.g, spool/confirm.g) writes on
; change and this file runs on boot
; (fileexists-guarded). Those files are written on the machine, never shipped with the
; repo (.gitignore), and sys/generated/ is a directory neither the DWC config plugin
; nor the image ever writes to, so a config update keeps them. Nothing in there is
; meant to be edited by hand - the operator's own files live in sys/overrides/. Each
; holds only "set global.<name>... = <value>" lines.
; nozzle diameter - a property of the tool, not of the filament, so it is stored per
; tool and persisted (a nozzle change must survive a power cycle): tool 0 reads
; sys/generated/nozzle0.g, tool 1 nozzle1.g, both written by macro set-nozzle-diameter.
; The diameter also builds file names, paired with the filament diameter as the key
; "<filament>-<nozzle>" (filaments/<name>/nozzle-2.85-0.40.g, config-auto-pa-2.85-0.40.g)
; - always through filament-profile/calibration-key.g (writers) / filament-profile/find-calibration-file.g (readers, with
; the fallback to older nozzle-only and unsuffixed files).
; NEVER concatenate the raw value for that: RRF keeps the decimal places the value was
; written with, so 0.4 renders "0.4" but 0.4000 renders "0.4000" and anything computed
; renders "0.4000000" - each a different, silently wrong file name. Always derive the key
; as two decimal places of fixed width, via lib/format-number.g (which returns in global.result,
; so read it straight after the call):
;   M98 P"0:/sys/meltingplot/lib/format-number.g" F{global.nozzle_diameter[<tool>]} D2 W0
;   -> "0.40", "1.20"
; Sized explicitly because globals load before tools exist.
global nozzle_diameter = vector(2, 0.6)
if fileexists("0:/sys/generated/nozzle0.g")
  M98 P"0:/sys/generated/nozzle0.g"
if fileexists("0:/sys/generated/nozzle1.g")
  M98 P"0:/sys/generated/nozzle1.g"
; nozzle type - what the nozzle is made of and whether it is a high-flow (CHT) design.
; A key string, one of: "brass", "cht" (brass CHT), "hardened" (hardened steel, rated
; for abrasive filaments), "cht-hardened", "tungsten-carbide", "copper" (plated copper),
; "other", "unknown" (nothing recorded yet). The key is never used in a file name.
; Same persistence as the diameter: sys/generated/nozzle-type<tool>.g, written by
; hardware/confirm-nozzle-type.g (macro set-nozzle-diameter asks for both on a nozzle change).
global nozzle_type = vector(2, "unknown")
if fileexists("0:/sys/generated/nozzle-type0.g")
  M98 P"0:/sys/generated/nozzle-type0.g"
if fileexists("0:/sys/generated/nozzle-type1.g")
  M98 P"0:/sys/generated/nozzle-type1.g"

; --- filament diameter --------------------------------------------------------
; diameter of the filament each tool is built for (mm). A property of the tool like the
; nozzle: config.g applies it (M200 D / M404 N) and the consumption tracker turns
; extruded millimetres into grams with it. Machine-local: macro set-filament-diameter
; (hardware/confirm-filament-diameter.g) persists a change in sys/generated/filament-diameter<tool>.g
; and re-applies M200 at once, so a change survives a power cycle.
global filament_diameter = vector(2, 2.85)
if fileexists("0:/sys/generated/filament-diameter0.g")
  M98 P"0:/sys/generated/filament-diameter0.g"
if fileexists("0:/sys/generated/filament-diameter1.g")
  M98 P"0:/sys/generated/filament-diameter1.g"

; --- mounted spool ------------------------------------------------------------
; Spool catalog: the spool bodies the spool prompt (spool/confirm.g) offers, each a
; name and the weight of the empty spool in grams (tare). The tare belongs to the spool
; body, not to the material or the net weight - two 2.3 kg spools of different make
; weigh differently when empty - so it is one machine-wide list, not a per-profile
; value. A flat list of pairs - spool type i has its name at 2i and its tare at 2i+1 -
; because that is what fileread() returns. Declared here with the default list; a
; machine replaces it with its own list in sys/overrides/spool-catalog.csv (one CSV line,
; written by macro edit-spool-catalog or edited in DWC, never overwritten by a config
; update), which spool/read-catalog.g reads on use - deliberately NOT at boot, so an edit
; applies at once and a broken file can never break globals. At most 20 spool types
; (fileread returns at most 40 elements per call on RRF 3.6).
global spool_catalog = {"Pappe",500,"PC",350,"PE",450}
; The spool on each tool: nominal net filament weight in grams (int, 0 = unknown), what
; is left on it in grams (float), the empty-spool weight in grams (tare, int, 0 =
; unknown - taken from the spool catalog, lets the operator enter the scale reading),
; and the density (g/cm3) of the filament it carries - a copy of the profile's value,
; taken at load time, so the tracker never depends on which profile ran last. All four
; are written together to sys/generated/spool<tool>.g
; by spool/store.g (the spool stays on the machine across a power cycle). Asked at the
; feed prompt of every filament load (spool/confirm.g, cancelling keeps the values)
; and by macro set-spool-size.
; Consumption: spool/track.g books everything the extruder motor fed
; (move.extruders[].position - print moves, retractions and all macro and manual
; extrusion, M221 applied, untouched by G92, zeroed by RRF at every job start) onto
; spool_remaining: grams = mm * pi * (d/2)^2 * density / 1000, signed deltas. trigger8.g
; calls it every 60 s while printing, daemon.g at every extruder stop otherwise and writes
; spool<tool>.g while not printing at most once a minute; print/finish.g books, writes
; and reports at the job end. start.g re-bases the baseline on RRF's job-start zero and
; arms spool_report_pending, which the first print/finish.g flush of the job clears -
; print/finish.g runs twice at a normal job end (end G-code, stop.g), the remaining
; weight is reported once. A spool with density 0 is not tracked. spool_track_baseline
; is the last booked position per tool, spool_track_time the upTime of trigger8.g's last
; booking while printing (every 6th tick) - session state, not persisted.
global spool_net_weight = vector(2, 0)
global spool_remaining = vector(2, 0.0)
global spool_tare = vector(2, 0)
global spool_density = vector(2, 0.0)
if fileexists("0:/sys/generated/spool0.g")
  M98 P"0:/sys/generated/spool0.g"
if fileexists("0:/sys/generated/spool1.g")
  M98 P"0:/sys/generated/spool1.g"
global spool_track_baseline = vector(2, 0.0)
global spool_track_time = 0
global spool_report_pending = false      ; armed by start.g, cleared by the first print/finish.g flush of the job - reports what is left once

; --- build plate --------------------------------------------------------------
; surface of the installed build plate. A key string, one of: "pei" (smooth PEI),
; "pei-textured", "pertinax" (Hartpapier / phenolic paper), "g10" (Glasfaser / FR4
; fiberglass), "carbon" (carbon fibre plate), "glass", "other", "unknown". Machine-wide,
; set by macro set-bed-surface (hardware/confirm-bed-surface.g), persisted in
; sys/generated/bed-surface.g. Not used in a file name.
global bed_surface = "unknown"
if fileexists("0:/sys/generated/bed-surface.g")
  M98 P"0:/sys/generated/bed-surface.g"

; --- filament: material parameters --------------------------------------------
global filament_max_flow_rate = 20
; nozzle temperature (C) the last filament was unloaded at - written by filament/unload-procedure.g,
; used by filament/load-procedure.g to detect high-temp residue in the nozzle.
; persisted to a file because the residue survives a power cycle.
global last_filament_temp = 0
if fileexists("0:/sys/generated/last-filament-temp.g")
  M98 P"0:/sys/generated/last-filament-temp.g"
; per-profile temperatures, set by filaments/<name>/temps.g (executed by
; filament/on-load.g and on-unload.g when called with F"<name>", and by macro
; startup/preheat). temps.g is the canonical per-material temperature store:
; load.g/unload.g are machine-generated boilerplate and M98's R parameter is the pause
; flag (NOT passed to the macro), so temperatures can neither live in nor be passed
; into those files. The bed line is optional - the shipped profiles and every temps.g
; written before 2026-09 have none - and only startup/preheat reads it.
global filament_temp_active = 0              ; extrusion/load temperature
global filament_temp_standby = 0             ; standby temperature
global filament_temp_unload = 0              ; unload temperature (0 = same as active)
global filament_temp_bed = 0                 ; bed temperature to preheat to (0 = not set)
; bed temperature startup/preheat heats to when no loaded profile sets filament_temp_bed.
; A machine value, assignable in global-override.g. Low on purpose: the print start waits
; with M116 until the bed is at the job's setpoint, cooling down included, so a preheat
; above it costs time instead of saving it.
global preheat_bed_temp = 60
; exhaust run-on (s) after a door opens while this material is set up on a tool, 0 = none.
; Set by the line "set global.filament_exhaust_run_on = 600" in filaments/<name>/config-override.g
; - the name is written into profile files on the machine, it must never change. A transfer
; channel like the temperatures: filament/on-config.g takes it over into
; fan_exhaust_run_on[tool] and resets it, so a profile without the line never inherits the
; previous material's value. Nothing else may read it.
global filament_exhaust_run_on = 0
; per-profile material data, set by filaments/<name>/material.g (user-editable, written
; by filament-profile/create-material-file.g - offered at the filament-load prompt, by macros
; create-filament-profile and repair-filament-profile). Run by spool/confirm.g,
; which resets density and sizes first so a profile without material.g never inherits
; the previous material's values. 0 = unknown.
; A material may come on several spool sizes (net filament weight in grams). Empty
; (vector(0, ...)) = unknown; material.g writes {1000,2500,} - the trailing comma keeps a
; one-element list an array in RRF 3.5/3.6 syntax. The empty-spool weight is not a
; material value, it comes from the spool catalog (global.spool_catalog above).
; Both are a transfer channel, not state: material.g writes them, spool/confirm.g
; takes them into locals right after running it and stores the density per tool in
; spool_density[tool]. Shared by both tools - never read them anywhere else (IDEX: two
; different materials in T0 and T1, possibly in two motion systems at once).
global material_density = 0.0                ; g/cm3 - turns extruded mm into grams
global material_spool_weights = vector(0, 0) ; g net filament per usual spool size
; every loadable profile name, for the material choice of macro change-filament. RRF
; cannot list a directory, so filament-profile/read-index.g builds it on use from the
; profiles shipped with the config and sys/generated/filament-profiles.csv (the ones
; created or found loaded on the machine, filament-profile/store-index.g). Not read at boot.
global filament_profiles = vector(0, "")

; --- filament: load/unload state ----------------------------------------------
; hand-off from filament/load-procedure.g to daemon.g (drops the filament assignment),
; set once after the load's last decision. The daemon clears it within one cycle, so
; nothing may read it back to decide anything - the load decides on a local.
global filament_load_failed = false
; per-tool deferred physical load, armed by filament/on-load.g (from load.g), consumed by
; filament/on-config.g (from the machine-generated config.g).
; Sized explicitly because globals load before tools exist.
global filament_load_pending = vector(2, false)
; per input channel (state.thisInput, the index in inputs[]): true while the operating mode's
; automatic.g runs its M703, which applies the profile's config only - filament/on-config.g
; starts no pending load on that channel then. The load belongs to the M703 right after its
; M701; filament/on-load.g and macro load-filament clear their channel's entry when they arm
; it, so an entry left set by an aborted automatic.g never holds a load back.
global filament_config_only = vector(#inputs, false)
; per-tool print temperature of the old filament's rest after an empty spool, 0 = none: set
; by maintenance/change-filament right before its M703, consumed by filament/load-procedure.g,
; which pushes the rest through the extruder gear before the new filament is fed.
global filament_rest_temp = vector(2, 0)
; legacy shim: load.g files generated before 2026-07 still set this flag. Nothing
; consumes it anymore (the watchdog flags such profiles for repair), but it must
; exist so an old load.g does not hard-error with "unknown variable".
global deferred_filament_load_t0 = false
; filament-profile watchdog (daemon.g): a DWC-created profile missing the standard
; M98 lines fails silently - M701 registers the filament in the OM but nothing is
; ever physically loaded. Detection is behavioral (fileread cannot parse G-code).
global filament_load_dispatched = ""         ; filament whose physical load was dispatched by filament/on-config.g ("" = none)
global filament_unload_done = false          ; set by filament/unload-procedure.g; checked by daemon.g on the OM name -> "" transition
global filament_unload_skip = false          ; daemon-initiated M702: one-shot, skip the physical unload; self-cleared by filament/on-unload.g and unload-procedure.g
global filament_broken_profile = ""          ; profile name captured by the watchdog before the forced unload (for the repair macro)

; --- MFM: error tolerance -----------------------------------------------------
; filament-error.g pauses on the first P=4 (too little movement). It only counts the first
; 3 P=5 errors within 30 mm of extrusion and pauses on the next; an error 30 s or more
; after the previous one starts a fresh count. The speed is never lowered - a reduced
; speed makes the MFM read lower still (the M220 backoff it replaced made the errors
; worse, removed 2026-09).
global mfm_error_count = 0                ; tolerated P=5 errors of the current sequence (0..3)
global mfm_error_time = 0                 ; upTime of the last P=4/P=5 error
global mfm_ignore_events = false          ; filament-error.g ignores MFM events (swing suppression, calibration macros)

; --- MFM: false positive detection --------------------------------------------
global mfm_prev_percentage = null         ; previous lastPercentage reading
global mfm_swing_count = 0                ; large-swing count in current window
global mfm_swing_window_start = 0         ; window start time (upTime)
; mfm_suppress_until is declared at the end of this file (trigger T7 reads it on every
; main-loop pass)
global mfm_sample_time = 0.0              ; last MFM check timestamp (sub-second precision)

; --- MFM: persistent error tracking (survives swing suppressions) --------------
global mfm_error_start_pos = null         ; extruder position at first error in sequence (null = no active tracking)
global mfm_normal_since = 0               ; upTime when sustained normal readings began
global mfm_recovery_resume_time = 0       ; upTime of last auto-recovery pass + auto-resume (0 = none); loop breaker in filament-error.g
global mfm_recovery_resume_pos = 0.0      ; extruder position where the print last restarted (resume.g, after its M92); loop breaker
global mfm_recovery_relapses = 0          ; auto-recoveries in a row that did not hold (stall again within 50 mm); the 2nd stays paused
global mfm_recovery_requested = false     ; armed by filament-error.g right before its M25, consumed by pause.g (runs the recovery before the pause commits)
global mfm_recovery_result = -1           ; verdict of the recovery run by pause.g: -1 = did not run, 0 = false positive, 1+ = real issue

; --- MFM: systematic flow-bias (e-steps) --------------------------------------
; DETECT in filament/mfm-flow-bias.g (trigger8.g, every 60 s while printing, non-blocking);
; APPLY only at standstill in filament-error.g when the next MFM error pauses the print -
; M92 blocks, forbidden in daemon.g and in a trigger macro that must not hold the channel.
global mfm_esteps_detected = false        ; one-shot detection guard for this print, reset in print/finish.g
global mfm_esteps_drift_since = 0         ; upTime when the current settle window started (0 = inside deadband/no drift)
global mfm_esteps_drift_avg = 0           ; avgPercentage at the start of the settle window (flatness reference)
global mfm_esteps_suggested = 0           ; bounded (±5%) target steps/mm computed by the detector (0 = none pending)
global mfm_esteps_baseline = 0.0          ; e-steps captured before the correction was applied (0 = not applied; for print/finish.g restore)

; --- MFM: net-feed watchdog -----------------------------------------------------
; daemon.g compares the filament the wheel really moved (the raw angle
; sensors.filamentMonitors[0].position, unwrapped) with the extruder's commanded movement
; over every 3 mm, from the first layer on, and raises the P=4 filament error itself (M957)
; when the filament moved less than mfm_feed_min_ratio of it. It sees what the MFM's own
; check misses: feed lost in retract/unretract cycles (A0 checks printing moves only), the
; 10 mm recalibration after every resume, and P=4 events that never reach filament-error.g
; (CLAUDE.md, MFM).
global mfm_feed_min_ratio = 0.4           ; measured/commanded below this over 3 mm = stalled (0 = watchdog off); may be set in global-override.g
global mfm_feed_stall = -1                ; ratio of the window that raised the event, handed to filament-error.g (-1 = none pending)

; --- pause / resume re-prime bookkeeping --------------------------------------
; pause_extruder is the extruder drive of the tool active at pause (-1 = paused without
; tool), pause_extruder_pos its position counter (move.extruders[].position accumulates
; every commanded move and is not reset by G92 - but print start and every M92 E set it
; to 0, so the tool re-select in resume.g, whose M703 loads the e-steps file, zeroes it;
; resume.g reads it before that) at the end of pause.g, re-taken at the end of
; filament/mfm-recovery.g so the recovery's own test/purge extrusion doesn't count as
; manual.
; pause_extruder_peak is the melt-zone "full" mark: the position at which the nozzle is
; primed again (snapshot + 12.7), raised by daemon.g to the highest position reached
; while paused. Forward extrusion beyond the mark is purge that leaves the nozzle, so
; the net delta since the snapshot says nothing about the melt zone - only retraction
; after the peak does. resume.g re-primes exactly peak - position (clamped to 0..12.7).
global pause_extruder = -1
global pause_extruder_pos = 0.0
global pause_extruder_peak = 0.0

; --- timelapse ----------------------------------------------------------------
global timelapse_park_x = -1              ; machine X of the beam for the job's photos (-1 = not set yet); set by timelapse/take-photo.g, reset by start.g
global timelapse_park_z = -1              ; highest machine Z the job's photos were taken at (-1 = none yet); set by timelapse/take-photo.g, reset by start.g

; --- scanning Z probe ---------------------------------------------------------
global szp_touch_z_offset = -0.1        ; M558.3 H param — assumed nozzle Z (mm) at touch detection (less negative = closer to bed)
; the measured value (calibration/z-height), trimmed by the babystep macros z-probe/offset/*.
; Until 2026-11 only z-probe/touch-mode.g loaded it, so after a boot the global held -0.1 until
; the first homing, and closer-0.05 / farther-0.05 saved -0.05 / -0.15 over the calibration
if fileexists("0:/sys/generated/szp-touch-z-offset.g")
  M98 P"0:/sys/generated/szp-touch-z-offset.g"
global szp_warm_threshold = 40           ; temperature (°C) above which warm calibration is used for scanning Z-probe

; --- fans (sys/meltingplot/fan/) --------------------------------------------
; fan_adjustable, fan_stalled and fan_exhaust_until (declared last, a trigger reads it) are
; the interface to the CHX 350 UI (DWC plugin CHX350): it shows them and never writes them.
; Renaming one breaks the UI. Not bit-flip hardened - display, not interlock: no machine
; reaction reads them back, and the firmware takes an M106 for any fan on every channel
; anyway.
; fans the operator may set by hand in the UI (M106 P<n> S<0..1>): the part cooling fans of
; every tool (tools[].fans) and the aux fan, built at the end of config.g once the tools
; exist. Never fan 1 (it only enables fan 0), the exhaust (fan 3, slicer and run-on only) or
; the internal fans (4 and up).
global fan_adjustable = vector(1, 0)
; fan/check-idle.g (machine tick, trigger8.g) switches the fans of fan_adjustable off when
; their values have not changed for this long (s) while the machine is idle or paused - a
; forgotten fan. Assignable in global-override.g; capped at 7200 s like the idle heater timeout.
global fan_idle_timeout = 1800
; coolant loop watchdog (fan/check-coolant.g): the water loop's fans that stand still
; although they should run - start.g refuses a new job while the list is not empty, a
; running print goes on (the machine also cools passively). Single producer: only the machine
; tick (trigger8.g, every 10 s) writes both, everything else reads. fan_stall_state is indexed by
; fan number: 0 runs (or nothing seen), > 0 upTime of the first sample it stood (suspected),
; -1 stalled (listed in fan_stalled). Sized explicitly because globals load before fans exist.
global fan_stalled = vector(0, 0)
global fan_stall_state = vector(7, 0)
; fan/check-idle.g's state: the sum of the operator fans' values at the last idle tick (-1 =
; the machine was not idle then) and the upTime at which they go off
global fan_idle_sum = -1
global fan_idle_off_at = 0
; values the job had set on the operator's fans when it was paused, indexed by fan number:
; pause.g saves them, resume.g switches a fan on again that is off by then. 0 = was off. Sized
; to the fans at the end of config.g, start.g clears it for every job.
global fan_job_value = vector(1, 0.0)
; exhaust run-on (trigger9.g / trigger10.g, only with has_exhaust_fan): the run-on of the
; material set up on each tool (from filament_exhaust_run_on, taken over by
; filament/on-config.g; sized 2 like the other tool-indexed arrays), and the exhaust value
; the job had set before a door run-on took the fan over - trigger10.g gives it back.
; -1 = no job to give it back to: the run-on started at the job's end (print/finish.g) or at
; boot, or a door opened outside a job - it runs to its end, closing the doors does not end it.
global fan_exhaust_run_on = vector(2, 0)
global fan_exhaust_job_value = -1
; clean cycle after a boot (s): config.g runs the exhaust this long, so whatever a print
; left in the chamber is drawn off although no profile has said its run-on yet (that takes
; a tool selection). 0 = none. Assignable in global-override.g.
global fan_exhaust_boot_run_on = 600

; --- operating hours and self-test (sys/meltingplot/self-test/) ---------------
; Hours of operation: the seconds the machine was switched on before this boot. The total is
; always operating_time_base + state.upTime. The machine tick (trigger8.g) writes it to
; sys/generated/operating-time.g every 15 min, so a power cycle loses at most that. A second file
; on purpose: one short line, written far more often than the self-test's state.
global operating_time_base = 0
if fileexists("0:/sys/generated/operating-time.g")
  M98 P"0:/sys/generated/operating-time.g"
global operating_time_saved = 0                ; upTime of the last write
; Self-test, three tiers (CLAUDE.md, "Power-on self-test"): 0 quick, after every boot as well;
; 1 weekly, heaters and fans; 2 monthly, with the operator. Intervals in hours of operation, 0
; switches a tier off. Assignable in global-override.g.
global self_test_interval = {8, 40, 170}
; start.g refuses a job while the quick or the weekly tier has a failure. Assignable in
; global-override.g: false only reports.
global self_test_block_jobs = true
; hours of operation (in seconds) at the last pass of each tier, -1 = never: a tier that never ran
; is due. Tiers 1 and 2 and the emergency stop test come from sys/generated/self-test.g
; (self-test/store.g), the quick tier runs after every boot anyway.
; self_test_estop_state, the emergency stop test of the monthly check: 0 nothing pending; 1 armed,
; waiting for trigger2.g; 2 the operator found it dead, start.g refuses every job; 3 armed with
; such a defect from before, still refusing; 4 trigger2.g recorded that it fired, which
; self-test/check-estop.g counts as passed at the next boot, from config.g. Only that clears a defect.
global self_test_done = vector(3, -1)
global self_test_estop_state = 0
if fileexists("0:/sys/generated/self-test.g")
  M98 P"0:/sys/generated/self-test.g"
; What each tier found at its last run, as text, "" = nothing.
global self_test_failed = vector(3, "")
; What self-test/tick.g works out for the flow maintenance/self-test: which tier is due, and whether
; one can run now.
global self_test_due = vector(3, false)
global self_test_wanted = false
global self_test_can_start = false             ; DSF knows M98.1 S, tick.g may start the flow (self-test/check-dsf.g, from config.g)
global self_test_wake = 60                     ; upTime at which the tick looks again. 60 lets the boards report after a boot
global self_test_weekly_ready = false          ; answer of self-test/check-weekly-ready.g
global self_test_update_running = false        ; answer of self-test/check-update.g
global self_test_retry = vector(3, 0)          ; upTime before which a tier is not due again after a failure or an abort
; Shared with the image (rpi-image-gen), which reads and writes them through the control server. A
; reset clears both, so neither survives into the next boot.
; ota_pending_until: upTime until which the image has the machine for an update, 0 = none. Written by
; mp-dsf-firmware and mp-ota-gate, read by self-test/check-update.g and the flows' tiles.
; self_test_quick_outcome: the quick tier since the boot or the last update, read by mp-dsf-firmware
; for its closing message: 0 open, 1 passed, 2 findings, 3 cannot come now (self-test/tick.g).
global ota_pending_until = 0
global self_test_quick_outcome = 0
global self_test_found = ""                    ; findings of the run so far
global self_test_notified = false              ; the monthly check was announced since the boot


; ==============================================================================
; TIER 3 - COSMETIC AND DIAGNOSTIC
; ==============================================================================

; activate debug messages
global debug = false

; result variable for macros - cross-macro error propagation (0 = success) and the return
; channel of macros that produce a value (lib/format-number.g). Only valid IMMEDIATELY after the
; call that set it: no macro saves or restores it, so capture it into a local var on the
; very next line.
global result = 0

; led colors. led_color caches the code of the colour currently shown, so
; lib/set-led-color.g can skip a redundant update. led_colors translates that code into
; its name: led_colors[led_color] is the name lib/set-led-color.g takes in C"..." (it
; takes the code in I as well). 5 and 6 are the full and the dim phase of pulse_white.
; Nothing reads the table - it is the lookup for whoever sees led_color in DWC.
global led_color = 0
global led_colors = {"white", "blue", "green", "yellow", "red", "pulse_white", "pulse_white"}

; daemon bookkeeping
global daemon_cycle_time = 0            ; duration (s) of the last daemon iteration; self-test/check-quick.g sets -1 to see whether the daemon still overwrites it
global daemon_reload = false            ; set to true to make daemon.g leave its loop and be reopened


; ==============================================================================
; MACHINE VARIANT CONFIGURATION - declaration of physical presence
; ==============================================================================
; Optional hardware is selected by a boolean: present or not. It is never reconfigured -
; pin assignment is identical on every machine (CE documentation) and stays in config.g.
; The defaults below describe a machine WITHOUT the optional part; a machine that has it
; sets the flag in global-override.g. Declaration and default always stay here so that
; every variable exists on every machine and consumers never need exists() guards.
; Not a tier of its own: these describe the machine rather than its state. Mind that
; has_exhaust_fan does carry a safety dimension - left false on a machine that has the
; fan, fume extraction never runs.
global has_aux_fan = false              ; auxiliary part cooling fan on out2, slicer P2
global has_exhaust_fan = false          ; exhaust / chamber fan on out1, slicer P3

; --- read by expression triggers - declared last on purpose ------------------
; RRF keeps the globals in a linked list, puts every new one at the head and searches it
; linearly, taking a heap lock per entry (ObjectModel/Variable.cpp). A trigger expression
; looks its globals up on every main-loop pass, so the global declared last is found
; first: 0.05 ms at the head against 0.34 ms at the tail of 88 globals (measured
; 2026-09-24, CLAUDE.md "Expression triggers"). The global a trigger guard reads on every
; pass comes last. They belong to the groups named in their comments.
global fan_exhaust_until = 0              ; fans: upTime until which the exhaust runs on (0 = no run-on, only trigger10.g writes 0) - T10 guard, only with has_exhaust_fan
global tick_time = 0                      ; machine tick: upTime of trigger8.g's last run (every 10 s) - T8 guard
global mfm_suppress_until = 0             ; MFM: upTime until which to suppress (0 = not active) - T7 guard, ends it while printing
global machine_mode_safe = 0xAAAAAAAA     ; CE operating mode: hardened mirror of machine_mode, 0x55555555 automatic (permissive), 0xAAAAAAAA default - T3 guard
global z_motor_stall_deadline = 0         ; Z stall watchdog: state.upTime deadline (0 = disarmed, only trigger5.g disarms) - T5 guard

; Per-machine overrides. Values only - anything that needs G-code (drive directions,
; sensor wiring, ...) belongs in machine-override instead. The file lives in
; sys/overrides/, which no config update overwrites, so the local edits survive. It may
; only assign (set global.<name> = ...), so a typo fails loudly at boot instead of
; silently doing nothing. The fileexists guard keeps a machine bootable that lost it.
if fileexists("0:/sys/overrides/global-override.g")
  M98 P"0:/sys/overrides/global-override.g"
