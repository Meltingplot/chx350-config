if global.debug
  echo "filament/load-procedure.g"

M98 P"0:/sys/meltingplot/ce-declaration/doors/ensure-checked-closed.g"

if state.currentTool == -1
  echo "No tool selected - abort!"
  M400 ; sbc specific
  M99

if move.axes[0].homed == false || move.axes[1].homed == false || move.axes[3].homed == false
  G28 X ; home x axis -> will also home y and u axis

if move.axes[2].homed == false
  G28 Z;

; The only homing of the load. A homing that failed ends the load here, before anything is
; fed: below this file the NLE calibration and unload-procedure.g home an axis that is not
; homed, and there that homing nests 4-7 macros deeper (homeall.g -> homez.g ->
; align-motors.g -> ...) than RRF's 10 frames allow - on 2026-12-02 the load from
; change-filament overflowed that way and was cut off half-way (tools/macro_depth.py relies
; on this check: nothing below it homes). Nothing in the load path unhomes an axis.
; Same exit as a load that fed nothing: heater off, no unload, the assignment dropped by
; daemon.g (filament_load_failed) - no abort in the filament path.
if !move.axes[0].homed || !move.axes[1].homed || !move.axes[2].homed || !move.axes[3].homed
  M118 P0 S"Error: filament load stopped - the axes did not home. Check the homing, then load again."
  M568 P{state.currentTool} A0
  set global.filament_unload_done = true
  set global.filament_load_failed = true
  M400 ; sbc specific
  M99

; the z-height must be hight enough to allow the cleaner to raise 50mm
if move.axes[2].homed == true && move.axes[2].machinePosition < (move.axes[2].max - 55)
  G90 G1 Z{move.axes[2].max-55} F6000; raise printbed to the bottom to prevent damage while feeding filament

; this position is better suited to feed filament because the extruder is closer to the middle
; of the bed and the filament can be fed in straighter which is better for the filament sensors
G1 X300 Y0 F60000 ; move to the middle of the bed

M400 ; wait for motion system to finish

; empty spool (maintenance/change-filament): the end of the old filament ran past the
; filament monitor and sits between it and the extruder gear, where it stops the new
; filament short of the gear. It is pushed through the gear first and leaves through the
; nozzle, hot enough for the old material (filament_rest_temp, its print temperature) and
; for the new one. 60 mm = the ~50 mm from the monitor to the gear (load-filament) plus a
; margin; once the end has left the gear the drive turns on air. 1 mm/s like the purge of
; filament/mfm-recovery.g, which every nozzle passes. MFM events are ignored meanwhile: the
; wheel stands while the extruder feeds. One-shot, cleared before anything moves.
; The rest from the gear to the nozzle stays in: the new filament pushes it out, so the
; feed stays at this temperature (feed_hot, see the end of the feed).
var load_temp = tools[0].active[0]   ; the new filament's temperature (filament/on-load.g), the e-steps calibration's
var feed_hot = false                 ; the feed runs hotter than load_temp
if global.filament_rest_temp[state.currentTool] > 0
  var rest_temp = max(global.filament_rest_temp[state.currentTool], var.load_temp)
  set global.filament_rest_temp[state.currentTool] = 0
  echo "Empty spool: pushing the rest of the old filament through at " ^ var.rest_temp ^ "C"
  M568 P{state.currentTool} S{var.rest_temp} A2
  M116 P{state.currentTool}
  M83                 ; relative extrusion
  M17 E0              ; activate tool board motor! bug in 3.6.1
  set global.mfm_ignore_events = true
  G1 E60 F60
  M400
  set global.mfm_ignore_events = false
  set var.feed_hot = var.rest_temp > var.load_temp

; when the previously unloaded material needed a high nozzle temperature, its residue
; cannot be pushed out at a low-temp filament's loading temperature. load at 280C (or the
; rest's temperature above, if higher) and only drop to the filament temperature for the
; e-steps calibration.
var hightemp_purge = false
if global.last_filament_temp >= 260 && var.load_temp < 280
  set var.hightemp_purge = true
  set var.feed_hot = true
  echo "Previous filament was unloaded at " ^ global.last_filament_temp ^ "C - loading at 280C to purge residue"
  M568 P0 S{max(280, tools[0].active[0])} A2 ; heats up while the operator feeds the filament

; confirm the installed nozzle before anything nozzle-specific happens: the e-steps
; calibration below writes config-auto-esteps-<key>.g and the NLE check reads
; config-auto-nle-<key>.g (<key> = filament-nozzle), so the diameter has to be right
; before those run. Asked here
; because the operator is at the machine for the feed prompt anyway, and the nozzle
; parameters then apply to the load itself. Cancelling keeps the configured value.
M98 P"0:/sys/meltingplot/hardware/confirm-nozzle-diameter.g"

; the spool goes on with the filament, so it is recorded here as well: size, spool body
; and what is left on it (A1 = new spool: the profile's usual size is preselected, the material's
; density is copied onto the tool for the consumption tracker, a missing material.g is
; offered). Cancelling keeps the configured values.
M98 P"0:/sys/meltingplot/spool/confirm.g" A1

var tool = 0
var extruder = tools[var.tool].extruders[0]
var filament = move.extruders[var.extruder].filament

; The feed starts when the filament monitor's wheel turns: the operator pushes the new
; filament in and the extruder takes it over, there is no button to press. The box only
; says what to do, closing it changes nothing. The wheel's angle is taken before the box
; shows, so filament pushed in during the purge-temperature wait below counts too. Without
; a feed within feed_wait seconds the load gives up without an unload: nothing was fed, and
; an unload's prompts would hold a hot nozzle for an operator who is not there.
var feed_wait = 300
var last_position = sensors.filamentMonitors[var.tool].position
;; Neues Filament in den PTFE-Schlauch einführen und nachschieben, bis der Extruder es greift.
;; Sobald der Filamentsensor es bemerkt, zieht der Extruder es selbst ein. Bestätigen ist nicht
;; nötig.
M291 R"Filament einführen" P"Neues Filament in den PTFE-Schlauch einführen und nachschieben. Der Extruder zieht es ein, sobald der Filamentsensor es bemerkt." S1 T3600
var feed_deadline = state.upTime + var.feed_wait

if var.hightemp_purge
  M116 P0 ; wait for the purge temperature before filament reaches the nozzle

M83                 ; relative extrusion
M17 E0              ; activate tool board motor! bug in 3.6.1

set global.mfm_ignore_events = true

M591 D{var.tool} S0 A0
M591 D{var.tool} S2 A1 ; enable MFM on all moves

var drive_filament = 0
var filament_loaded = false
; the failure is decided on this local; global.filament_load_failed is only the hand-off
; to daemon.g at the end - the daemon consumes and clears it within one cycle, so a global
; set in the loop read back as "not failed" below (e-steps ran after a failed load, the
; heater was never switched off)
var load_failed = false
var nothing_fed = false
var fed = 0                 ; wheel movement in counts while waiting for the feed
var feed_counts = 1024 / sensors.filamentMonitors[var.tool].configured.mmPerRev   ; 1 mm of filament

while true
  var position = sensors.filamentMonitors[var.tool].position

  ; the feed starts after 1 mm of wheel movement, not at the first count: the wait lasts
  ; minutes, and a count of jitter must not start the extruder on its own. Each sample's
  ; step is wrapped to -512..511 counts, a sample moves far less than half a turn.
  if var.drive_filament == 0 && !var.filament_loaded
    set var.fed = var.fed + abs(mod(var.position - var.last_position + 1536, 1024) - 512)
    if var.fed >= var.feed_counts
      echo "manual feed detected - " ^ var.fed ^ " counts"
      set var.drive_filament = 12
      ;; Der Extruder hat das Filament gegriffen und fördert es bis zur Düse.
      M291 R"Filament wird eingezogen" P"Der Extruder zieht das Filament ein." S1 T3600

  if var.drive_filament > 0
    G1 E10 F120

  M400 ; sync system
  G4 P250 ; SBC specific

  ; read after the move, so they cover the 10 mm just fed
  var avg_percantage = sensors.filamentMonitors[var.tool].avgPercentage
  if var.avg_percantage == null
    set var.avg_percantage = 0
  var last_percentage = sensors.filamentMonitors[var.tool].lastPercentage
  if var.last_percentage == null
    set var.last_percentage = 0

  ; stuck: judged in the pass after the drive took the filament, over the E30 and the E10
  ; that followed it - never in the pass that noticed the grip, whose last segment was fed
  ; before the drive had the filament (the first load of 2026-12-16 was called stuck in the
  ; same second the grip was seen, and its unload then held the nozzle at 280C for 2 h)
  if var.filament_loaded && (var.avg_percantage < 20 || var.last_percentage < 10)
    echo "Filament stuck! cancel loading"
    M98 P"0:/sys/meltingplot/filament/unload-procedure.g"
    set var.load_failed = true
    break

  if var.drive_filament > 0 && !var.filament_loaded && var.avg_percantage > 20
    set var.filament_loaded = true
    echo "Filament movement by drive detected"
    G1 E30 F120 ; extrude 15mm calc distance 10mm per drive e.g. 25mm, length from hobb wheel to nozzle 65mm -> 30mm
    set var.drive_filament = 2 ; this pass and one more: its E10 after the E30, then the check above

  if var.drive_filament == 0 && !var.filament_loaded && state.upTime >= var.feed_deadline
    echo "No filament fed within " ^ var.feed_wait ^ " s - loading cancelled"
    set var.nothing_fed = true
    set var.load_failed = true
    break

  if iterations > 3000 ; loop guard, far beyond feed_wait (an iteration takes 250 ms or more)
    echo "abort"
    M98 P"0:/sys/meltingplot/filament/unload-procedure.g"
    set var.load_failed = true
    break

  if var.drive_filament > 0
    set var.drive_filament = var.drive_filament - 1

    if var.drive_filament == 0 && var.filament_loaded == false
      echo "Filament loading failed"
      M98 P"0:/sys/meltingplot/filament/unload-procedure.g"
      set var.load_failed = true
      break

  if var.drive_filament == 0 && var.filament_loaded
    echo "Filament loaded!"
    break

  set var.last_position = var.position

; Loading done at a feed hotter than the filament's own temperature (the 280C purge, or an
; empty spool's rest): back to the filament temperature for the e-steps calibration, which
; waits only when heating up. The loop above stops with the new filament's tip about at the
; nozzle (E30 and one E10 after the drive took it, 65 mm from the gear), so the hotend still holds old
; material. Cooling at a standstill froze it in the nozzle, and the e-steps calibration pushed
; the new filament against it. So the extruder keeps feeding while the nozzle cools: setpoint
; down and part fan on with the nozzle still hot, then 1 mm steps at 1 mm/s until the nozzle
; is within 3C of the target and at least 40 mm went through - the ~15 mm left to the nozzle
; plus some to flush the melt zone. The fan stops there and M116 settles the last degrees
; without it. 150 mm caps it (a fan that does not cool); after that the nozzle cools standing.
; Still inside the MFM's ignore window: the wheel reading is no measurement here.
if var.feed_hot && !var.load_failed
  var heater = tools[var.tool].heaters[0]
  M568 P{var.tool} S{var.load_temp} A2
  M106 S255           ; part fan speeds up cooling; calibration/e-steps turns it off as well (M107)
  while iterations < 40 || heat.heaters[var.heater].current > var.load_temp + 3
    if iterations >= 150
      echo "Nozzle still at " ^ heat.heaters[var.heater].current ^ "C after 150 mm purge - cooling without feed"
      break
    G1 E1 F60
    M400
  M106 S0
  M116 P{var.tool}    ; settles to the target, waits while cooling as well (P: waitWhenCooling)

set global.mfm_ignore_events = false
M591 D{var.tool} S1 A0

if var.load_failed == false
  ; calibrate e-steps
  echo "calibrating e-steps"
  M98 P"0:/macros/meltingplot/calibration/e-steps" C0 ; C0: the nozzle was confirmed above
  var esteps_result = global.result   ; global.result is only valid right after the call

  var current_tool = 0
  var current_filament = move.extruders[var.current_tool].filament

  ; NLE calibration is specific to filament diameter and nozzle; older files still count
  ; as calibrated through the same fallback chain tpost0.g loads them with
  ; (filament-profile/find-calibration-file.g returns the resolved path in global.result, "" = none)
  M98 P"0:/sys/meltingplot/filament-profile/find-calibration-file.g" S{var.current_filament} F"config-auto-nle" T{var.current_tool}
  var nle = global.result
  if var.esteps_result == 0 && var.nle == ""
    echo "No non linear extrusion (NLE) calibration found!"
    if job.file.fileName == null
      echo "Creating NLE calibration."
      M98 P"0:/macros/meltingplot/calibration/nle" C0 ; C0: the nozzle was confirmed above
    else
      echo "Warning: unable to create NLE calibration while printjob is running! Manually run the calibration/nle macro."

G1 E-12.5 F180      ; retract filament
M400
G4 P0               ; wait for moves to finish

if var.load_failed
  M568 P{var.tool} A0 ; disable heater of tool
  if var.nothing_fed
    ; no unload ran, nothing was fed: mark the unload as handled, else daemon.g's watchdog
    ; takes the M702 P0 below for an unload.g without the standard line
    set global.filament_unload_done = true
  ; hand-off to daemon.g, which drops the filament assignment (M702 P0) - only now, after
  ; the last decision in this file that depends on the failure
  set global.filament_load_failed = true

M98 P"0:/sys/meltingplot/nozzle-cleaner/clean.g"

M291 P"Clean the printbed" S2

M400 ; sbc specific