; tpost0.g
; called after tool 0 has been selected
;

var current_tool = 0
var current_extruder = tools[var.current_tool].extruders[0]
var current_filament = move.extruders[var.current_extruder].filament

; keep filaments/<name>/config.g machine-owned: regenerate it (and auto-migrate any
; user content into config-override.g) before M703 executes it
if var.current_filament != ""
  M98 P"0:/sys/meltingplot/filament-profile/regenerate.g" S{var.current_filament}

; A load pending for this tool belongs to the M703 right after its M701 (DWC: T0 -> M701 ->
; M703; change-filament and load-filament the same), never to a tool change: a flag still set
; here is stale (an M701 without M703) and would start a whole filament load inside a job's
; T0, a resume or a calibration's tool change, 3-7 macro levels too deep (tools/macro_depth.py
; relies on this). Dropped with a warning; the load is repeated by hand.
if global.filament_load_pending[var.current_tool]
  M118 P0 S{"Warning: tool " ^ var.current_tool ^ " change drops a pending filament load (M701 without M703) - load the filament again"}
  set global.filament_load_pending[var.current_tool] = false

; run /filaments/<filament name>/config.g
M703

; calibration results are specific to the filament diameter and the nozzle
; (config-auto-<what>-<filament>-<nozzle>.g, key from filament-profile/calibration-key.g) - a PA, NLE or
; e-steps calibration only ever describes the pair it was run with. Older files (nozzle
; key only, or unsuffixed) are picked up by the fallback chain in filament-profile/find-calibration-file.g,
; which hands the resolved path back in global.result - read it straight away.
var auto = ""
if var.current_filament != ""
  M98 P"0:/sys/meltingplot/filament-profile/find-calibration-file.g" S{var.current_filament} F"config-auto-esteps" T{var.current_tool}
  set var.auto = global.result

; Every M92 E (the e-steps file and the fallback below) sets every extruder's reported
; position to a stale value, which spool/track.g would book as filament fed or pulled back
; (CLAUDE.md, "M92 E and the extruder position"). Positions noted before, baselines shifted
; by the jump after - written out, the load path has no macro level to spare.
M400
var e_from = vector(#move.extruders, 0.0)
while iterations < #move.extruders
  set var.e_from[iterations] = move.extruders[iterations].position

if var.auto != ""
  M98 P{var.auto}

var current_esteps = move.extruders[var.current_extruder].stepsPerMm
var validValue = {50 * move.extruders[var.current_extruder].microstepping.value}

if var.current_esteps < {var.validValue * 0.8} || var.current_esteps > {var.validValue * 1.2}
  echo "Warning: configured E-Steps of tool " ^ var.current_tool ^ " out of range, please check the configuration. Using Default."
  M92 E{var.validValue}

M400                ; forces the reported positions up to date (they refresh every 50 ms otherwise)
while iterations < min(#tools, 2)
  if tools[iterations] != null
    set global.spool_track_baseline[iterations] = global.spool_track_baseline[iterations] + move.extruders[tools[iterations].extruders[0]].position - var.e_from[tools[iterations].extruders[0]]

set var.auto = ""
if var.current_filament != ""
  M98 P"0:/sys/meltingplot/filament-profile/find-calibration-file.g" S{var.current_filament} F"config-auto-nle" T{var.current_tool}
  set var.auto = global.result
if var.auto != ""
  M98 P{var.auto}

set var.auto = ""
if var.current_filament != ""
  M98 P"0:/sys/meltingplot/filament-profile/find-calibration-file.g" S{var.current_filament} F"config-auto-pa" T{var.current_tool}
  set var.auto = global.result
if var.auto != ""
  M98 P{var.auto}

; Wait for set temperatures to be reached
if heat.heaters[tools[0].heaters[0]].current < heat.heaters[tools[0].heaters[0]].active
  M116 P0                 ; wait for T0 only if we need to heat up

