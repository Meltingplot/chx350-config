; resume.g
; called before a print from SD card is resumed
;

M98 P"0:/sys/meltingplot/ce-declaration/doors/ensure-checked-closed.g"

; Re-prime deficit of the melt zone (see below), read BEFORE T R1: the tool re-select runs
; tpost0.g, whose e-steps file sends M92 E, and every M92 E sets move.extruders[].position to
; a stale value - 0 at every resume of job 20261002-154706, a position four days old on
; 2026-12-16 (CLAUDE.md, "M92 E and the extruder position"). Read after it, the deficit
; would be measured against that value. A position more than 30 mm below the pause snapshot
; means the counter jumped during the pause (filament change, tool re-select): the deficit
; is unknown then, re-prime in full.
var deficit = 12.7
if global.pause_extruder != -1
  if move.extruders[global.pause_extruder].position >= global.pause_extruder_pos - 30
    set var.deficit = global.pause_extruder_peak - move.extruders[global.pause_extruder].position

T R1                    ; put last tool into active
; Fans that were on in the job (saved by pause.g) and are off now, whether the operator or the idle
; shut-off (fan/check-idle.g) switched them off: on again at the job's value. Above all the aux
; fan, which M106 R1 does not cover. A fan that is on keeps the value the operator set.
; Before M106 R1, so the tool's fan ends on the speed saved at the pause in any case.
while iterations < #global.fan_adjustable
  if global.fan_job_value[global.fan_adjustable[iterations]] > 0 && fans[global.fan_adjustable[iterations]].requestedValue == 0
    M106 P{global.fan_adjustable[iterations]} S{global.fan_job_value[global.fan_adjustable[iterations]]}
set global.fan_job_value = vector(#fans, 0.0)
M106 R1                 ; enable fan in its last state

if heat.heaters[tools[0].heaters[0]].current < heat.heaters[tools[0].heaters[0]].active
  M116 P0                 ; wait for T0 only if we need to heat up
G90                          ; absolute positioning
G1 R1 X0 Y0 U0 F60000        ; go above position of the last print move
G1 R1 X0 Y0 U0 Z2.5 F60000   ; go to 2.5mm above position of the last print move
G1 R1 X0 Y0 U0 Z0 F1000      ; go back to the last print move
M83                       ; relative extruder moves

if state.currentTool != -1
  ; Re-prime deficit of the melt zone after manual filament moves while paused (e.g.
  ; purging after fixing a filament error), measured BEFORE G11 so firmware-retract
  ; accounting cannot skew it, and before T R1 (top of this file). The deficit is the
  ; retraction below the peak that daemon.g tracked while paused (initialised to the
  ; primed mark, snapshot + 12.7), NOT the net delta since the snapshot: after +100 mm
  ; purge and -12.7 mm retract the net delta says "87.3 extruded", but the purge left the
  ; nozzle and the melt zone is exactly as empty as right after pause.g. The per-drive
  ; position counter accumulates every commanded move and is not reset by G92 - only by
  ; print start, and M92 E moves it. A drive mismatch with the snapshot falls back to the full re-prime.
  if tools[state.currentTool].extruders[0] != global.pause_extruder
    set var.deficit = 12.7
  G11                       ; unretract
  ; Feed exactly the deficit: the full 12.7mm on top of an already primed melt zone
  ; would grind immediately. Extra manual retraction is NOT re-fed (clamped to 0..12.7):
  ; a short seam gap is safer than regrinding.
  G1 E{min(12.7, max(0.0, var.deficit))} F2000

; Re-assert a pending MFM flow-bias e-steps correction. Resuming re-selects the tool (T R1 above),
; which reloads e-steps from the filament config and wipes any M92 applied in filament-error.g — so
; re-apply the corrected value here, after the reload, to make it win. Idempotent (suggested is the
; fixed, clamped target); capture the baseline (now the reloaded config value) if not yet recorded
; so print/finish.g can restore it. Standstill here, so the blocking M92 is fine. The M92 E
; moves every extruder's reported position to a stale value: spool/track.g's baselines are
; shifted by the jump, so it books none of it (CLAUDE.md, "M92 E and the extruder position").
if global.mfm_esteps_suggested != 0
  if global.mfm_esteps_baseline == 0
    set global.mfm_esteps_baseline = move.extruders[0].stepsPerMm
  M400
  var e_from = vector(#move.extruders, 0.0)
  while iterations < #move.extruders
    set var.e_from[iterations] = move.extruders[iterations].position
  M92 E{global.mfm_esteps_suggested}
  M400               ; forces the reported positions up to date (they refresh every 50 ms otherwise)
  while iterations < min(#tools, 2)
    if tools[iterations] != null
      set global.spool_track_baseline[iterations] = global.spool_track_baseline[iterations] + move.extruders[tools[iterations].extruders[0]].position - var.e_from[tools[iterations].extruders[0]]

M400 ; sbc specific

; Re-base the MFM post-recovery state to the actual restart of the print. filament/mfm-recovery.g arms
; mfm_ignore_events and the extruder reference while still paused, but its purge, retract and nozzle
; clean plus the reheat above take longer than the 30 s window: a timestamp taken back then is
; already expired when daemon.g first sees "processing" again, so it cleared the suppression on
; its very first iteration and the resume transient was never suppressed. Likewise the reference
; captured before the re-prime had G11 + 12.7 mm of the 30 mm guard already used up before the
; first print move. Both together turned an ordinary resume transient into an immediate hard pause
; via the loop breaker in filament-error.g (2026-09-03). Standstill here (M400), positions are final.
if global.mfm_ignore_events
  set global.mfm_suppress_until = state.upTime + 30
if global.mfm_error_start_pos != null
  set global.mfm_error_start_pos = move.extruders[0].position
; where the print restarts, for the loop breaker in filament-error.g (a stall within 50 mm
; of it after an auto-recovery is a relapse); after the M92 above, so it is in the frame
; the print runs in from here
set global.mfm_recovery_resume_pos = move.extruders[0].position
