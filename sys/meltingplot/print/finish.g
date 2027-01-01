if state.status == "simulating"
  M99

; switch_checked flags are bit-flip hardened (see globals): "checked" only by exact match with "1431655765" (0x55555555)
if state.currentTool != -1
  if ("" ^ global.door_left_switch_checked) == "1431655765" && ("" ^ global.door_right_switch_checked) == "1431655765"
    ; confirm before extruder motion (globals, "CONFIRMING"); skipping the retract is the
    ; restrictive outcome and costs nothing - the hotend is switched off two lines below
    if ("" ^ global.door_left_switch_checked) != "1431655765" || ("" ^ global.door_right_switch_checked) != "1431655765"
      M118 P0 S"Warning: door check not confirmed on re-read - retract skipped"
    else
      G10                                                     ; Retract the filament
  M568 P0 R0 S0 A0                                          ; disable hotend
  M140 S0 R0                                                ; set bed heater to 0°
  M140 P0 S-273                                             ; disable bed heater
  T-1                                                       ; deselect all tools

; do not run this after mode switch is initialized
if ("" ^ global.door_left_switch_checked) == "1431655765" && ("" ^ global.door_right_switch_checked) == "1431655765"
  ; confirm before the park move, see the retract above
  if ("" ^ global.door_left_switch_checked) != "1431655765" || ("" ^ global.door_right_switch_checked) != "1431655765"
    M118 P0 S"Warning: door check not confirmed on re-read - park move skipped"
  else
    G90                                                   ; absolute positioning
    if move.axes[2].homed
      G1 Z{move.axes[2].max-1} F60000                     ; lift z to clearance height
    G53 G1 X{move.axes[0].max} Y{move.axes[1].max} U{move.axes[3].max} F60000  ; rear right: away from camera and doors, as pause.g

;M84                                                      ; turn off motors
; Turn off every fan the slicer may have switched on. Only the optional ones need a
; guard - P0 exists on every machine, P2/P3 only if the hardware is fitted. The internal
; fans (P4+) and the part cooling #2 enable (P1) are thermostatic and stay under firmware
; control so the water loop keeps cooling down after the print.
; The exhaust's run-on starts here when a tool's material asks for one (trigger9.g; the
; longest of all tools): full speed for that long, extended when a door opens later, and
; it no longer ends when the doors close - the job value -1 says there is no job to give the
; fan back to. Set before the deadline, so a door run-on that trigger10.g ends in between
; lands on off. A running door run-on also runs on to its end when no material asks for one.
M106 P0 S0                                                ; turn off part cooling fan
if global.has_aux_fan
  M106 P2 S0                                              ; turn off auxiliary part cooling fan
if global.has_exhaust_fan
  set global.fan_exhaust_job_value = -1
  var run_on = 0
  while iterations < #global.fan_exhaust_run_on
    set var.run_on = max(var.run_on, global.fan_exhaust_run_on[iterations])
  if var.run_on > 0
    set global.fan_exhaust_until = max(global.fan_exhaust_until, state.upTime + var.run_on)
    M106 P3 S1                                            ; exhaust run-on after the job
  elif global.fan_exhaust_until == 0
    M106 P3 S0                                            ; turn off exhaust / chamber fan

; Book the extrusion since trigger8.g's last 60 s booking onto the spool, write it
; (spool<tool>.g) and report what is left - once per job: this file runs twice at a
; normal job end (end G-code, then stop.g), the second call books nothing new and stays
; quiet (spool/track.g J1). Meta and file writes only - position-neutral, but kept in
; front of the settle with everything else that is not part of the flag-clear tail.
M98 P"0:/sys/meltingplot/spool/track.g" J1

; Restore e-steps if filament-error.g applied a flow-bias correction this print — no silent
; cross-print leak; each print re-detects and re-applies the bounded correction from scratch.
; MUST run BEFORE the M400/G4 S1 settle below: M92 rewrites the extruder motor position from
; the move ring's endpoint, which no extrusion updates (CLAUDE.md, "M92 E and the extruder
; position"), so the reported move.extruders[].position jumps to a stale value - 0 in every
; M92 E the QA journals of 2026-09-30 and 10-02 recorded, a position four days old on
; 2026-12-16 - and the daemon's exact-compare motion tracker reads that as extruder
; movement. Placed after the settle, that "movement" lands inside
; the daemon's 0.25s motion window right as the switch_checked flags are cleared at the end
; of this file → unsafe-state M112 at print end (happened 2026-08-22). Before the settle,
; the G4 S1 lets the window expire while the flags are still true (automatic branch, harmless).
; spool/track.g's baselines are shifted by the jump, so the second call of this file (stop.g)
; and daemon.g book none of it. Meta and M400 only around it - position-neutral.
if global.mfm_esteps_baseline != 0
  M400
  var e_from = vector(#move.extruders, 0.0)
  while iterations < #move.extruders
    set var.e_from[iterations] = move.extruders[iterations].position
  M92 E{global.mfm_esteps_baseline}
  M400               ; forces the reported positions up to date (they refresh every 50 ms otherwise)
  while iterations < min(#tools, 2)
    if tools[iterations] != null
      set global.spool_track_baseline[iterations] = global.spool_track_baseline[iterations] + move.extruders[tools[iterations].extruders[0]].position - var.e_from[tools[iterations].extruders[0]]
set global.mfm_esteps_baseline = 0.0

M400
G4 S1                                                     ; wait for motion system to complete moves, otherwise we will get an default mode error

; Reset MFM false positive detection state
set global.mfm_suppress_until = 0
set global.mfm_swing_count = 0
set global.mfm_prev_percentage = null
set global.mfm_swing_window_start = 0
set global.mfm_error_count = 0
set global.mfm_ignore_events = false
set global.mfm_error_start_pos = null
set global.mfm_normal_since = 0
set global.mfm_recovery_resume_time = 0
set global.mfm_recovery_relapses = 0
set global.mfm_feed_stall = -1
set global.mfm_recovery_requested = false
set global.mfm_recovery_result = -1
; (the M92 e-steps baseline restore runs above, before the M400/G4 S1 settle — see comment there)
set global.mfm_esteps_suggested = 0
set global.mfm_esteps_detected = false
set global.mfm_esteps_drift_since = 0
set global.mfm_esteps_drift_avg = 0

set global.door_left_switch_checked = 0xAAAAAAAA          ; set to unsafe state (hardened false pattern)
set global.door_right_switch_checked = 0xAAAAAAAA         ; set to unsafe state
