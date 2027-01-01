; pause.g
; called when a print from SD card is paused
;
if state.currentTool != -1
  set global.pause_extruder = tools[state.currentTool].extruders[0]   ; drive whose re-prime resume.g scales
  M83                                                                 ; relative extruder moves
  G10                                                                 ; retract move
  G1 E-12.5 F2000                                                     ; retract 12.5mm of filament
else
  set global.pause_extruder = -1                                      ; no tool -> resume.g keeps its full re-prime path off

if move.axes[2].homed
  var amount = 5
  if move.axes[2].machinePosition < 200
    set var.amount = 200
  G91 G1 Z{var.amount} F1200                                                     ; lift Z relative to current position

; the job's fan values for resume.g - M106 R1 there restores the tool's fan only, not the aux fan
while iterations < #global.fan_adjustable
  set global.fan_job_value[global.fan_adjustable[iterations]] = fans[global.fan_adjustable[iterations]].requestedValue
M106 S0                                                             ; disable fan
T-1 P0                                                              ; put current tool into standby without toolchange

; park position: rear right, the nozzle as far from the doors as it gets (Tim, 2027-01-01). The
; same corner in print/finish.g, maintenance/prepare-bed and maintenance/set-nozzle-diameter.
; U goes to its rear end position in the same move, clear of the Y carriage.
G90
G53 G1 X{(move.axes[0].max-5)} Y{(move.axes[1].max)} U{(move.axes[3].max)} F60000
M400 ; sbc specific

; snapshot for resume.g: manual filament movement while paused is measured against this;
; the peak starts at the primed mark (12.7 above the retracted position) and daemon.g raises
; it while paused, so a purge-then-retract is seen as retracted, not as net extrusion
if global.pause_extruder != -1
  set global.pause_extruder_pos = move.extruders[global.pause_extruder].position
  set global.pause_extruder_peak = global.pause_extruder_pos + 12.7

; MFM auto-recovery runs HERE, before the pause commits: while pause.g executes the firmware
; state is "pausing" - M24 is ignored, M25 rejected and DWC greys out resume/jog/extrude on
; every channel. Run after the pause commits it is unprotected (2026-09-03: an operator resume
; was accepted mid-recovery, resume.g pulled the head from X min onto the part and the 25 mm
; purge plus the nozzle clean ran there - blob, Y collision). Tool select/deselect is ours,
; the recovery hands its verdict back in global.result.
if global.mfm_recovery_requested
  set global.mfm_recovery_requested = false
  T R1 P0                                                           ; restore point 1 is already saved when pause.g runs
  set global.result = 0
  M98 P"0:/sys/meltingplot/filament/mfm-recovery.g"
  set global.mfm_recovery_result = global.result               ; global.result is only valid right after the call
  T-1 P0                                                            ; back to standby; resume.g re-selects via T R1
