; Parameter P description
; 2 = noDataReceived
; 3 = noFilament
; 4 = tooLittleMovement
; 5 = tooMuchMovement
; 6 = SensorError
; 7 = Magnet to weak
; 8 = Magnet to strong

; Apply a pending daemon-detected flow-bias e-steps correction FIRST, before any other handling.
; Must be here (not after the pause): a resume reloads e-steps from the filament config and would
; wipe an M92 applied later, so it is applied on the first error — typically still in the backoff
; phase, which does not pause/resume — so it sticks and can resolve the bias before it escalates to
; a hard pause. M92 blocks (LockAllMovementSystemsAndWaitForStandstill): it stalls this trigger
; until the move queue drains, which is harmless because filament-error.g runs out of band — but it
; would freeze the safety loop and MUST NEVER run in daemon.g. Bounded ±5% (clamped at detection),
; applied once per print (mfm_esteps_baseline == 0 guard); print/finish.g restores the baseline.
; The M92 E moves every extruder's reported position to a stale value (CLAUDE.md, "M92 E and
; the extruder position"): spool/track.g's baselines and the two MFM references below, which
; measure filament against extruder 0's position, are shifted by the jump.
if global.mfm_esteps_suggested != 0 && global.mfm_esteps_baseline == 0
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
  if global.mfm_error_start_pos != null
    set global.mfm_error_start_pos = global.mfm_error_start_pos + move.extruders[0].position - var.e_from[0]
  set global.mfm_recovery_resume_pos = global.mfm_recovery_resume_pos + move.extruders[0].position - var.e_from[0]
  echo "MFM: applied flow-bias e-steps correction " ^ global.mfm_esteps_baseline ^ " -> " ^ global.mfm_esteps_suggested

; The net-feed watchdog in daemon.g raised this event (M957): the wheel moved less than
; mfm_feed_min_ratio of the commanded extrusion. That measurement does not depend on the
; MFM's segment check, so the MFM's suppression windows (swing, after a recovery) do not
; apply to it. Consumed here, so the next event is judged on its own.
var watchdog = param.P == 4 && global.mfm_feed_stall >= 0
if var.watchdog
  set global.mfm_feed_stall = -1

if exists(global.mfm_ignore_events) && global.mfm_ignore_events == true && !var.watchdog
  ; During suppression, still enforce distance limit for stuck spool detection —
  ; but only when an active running job could actually be hard-paused. Otherwise
  ; (calibration, manual loading, paused state) the bypass's side effects would
  ; leak: it clears mfm_ignore_events/mfm_suppress_until, which a calibration macro
  ; set on purpose, and falls through to the error count of a running job.
  if (param.P == 4 || param.P == 5) && global.mfm_error_start_pos != null && job.file.fileName != null && state.status != "paused"
    if abs(move.extruders[0].position - global.mfm_error_start_pos) >= 30
      ; Distance exceeded during suppression — cancel suppression, fall through to hard pause
      set global.mfm_ignore_events = false
      set global.mfm_suppress_until = 0
    else
      M99
  else
    M99

if param.P == 2 || param.P == 6
    if global.debug
      echo "MFM: sensor error P=" ^ param.P ^ " (sensor " ^ param.D ^ ") — continuing"
    M99

if param.P == 4
    if global.debug
      echo "MFM: P=4 too little movement (sensor " ^ param.D ^ ")"

if param.P == 5
    if exists(global.mfm_swing_count) && global.mfm_swing_count > 0
        if global.debug
          echo "MFM: P=5 suppressed — rebound from large swing (count=" ^ global.mfm_swing_count ^ ")"
        M99
    if global.debug
      echo "MFM: P=5 too much movement (sensor " ^ param.D ^ ")"

; --- Common error tolerance / pause / auto-recovery for P=4 and P=5 ---
; P=4 pauses at once. For P=5 the first 3 errors within 30 mm of extrusion are only
; counted - one segment the MFM misreads must not pause the print. The speed is never
; lowered: a reduced speed makes the MFM read lower still, the former M220 backoff made the
; errors worse (CLAUDE.md, MFM).
if param.P == 4 || param.P == 5
    ; a sequence ends 30 s after its last error - the next error starts a fresh count
    if state.upTime - global.mfm_error_time >= 30
      set global.mfm_error_count = 0
    set global.mfm_error_time = state.upTime
    set global.mfm_normal_since = 0

    ; Track extruder distance since first error in this sequence
    if global.mfm_error_start_pos == null
      set global.mfm_error_start_pos = move.extruders[0].position

    var error_dist = abs(move.extruders[0].position - global.mfm_error_start_pos)

    ; Within safety margin and tolerance left — count and continue. P=5 only: no P=4 has been
    ; a misread so far. In the QA journals of 10 jobs (2026-09-29 .. 10-02) none of the 2745
    ; segments in which the raw wheel angle showed the filament moving (>= 80 % of the
    ; commanded) read below 74 %, and in every segment below 60 % it had stalled (0-62 %).
    ; The tolerance only delayed the pause: at 0.1 mm layers a 5 mm segment takes 20-60 s,
    ; so the errors came more than 30 s apart, each one started a fresh count, and only the
    ; 30 mm guard paused, 2-4 min into the stall (job 20261002-154706: 4 layers at Z 18.2).
    if param.P == 5 && var.error_dist < 30 && global.mfm_error_count < 3
        set global.mfm_error_count = global.mfm_error_count + 1
        if global.debug
          echo "MFM: error " ^ global.mfm_error_count ^ " of 3 tolerated (dist=" ^ var.error_dist ^ "mm)"
        M99

    ; Hard pause — P=4, P=5 tolerance exhausted or 30mm safety distance exceeded
    if global.debug
      if var.watchdog
        echo "MFM: net-feed watchdog — hard pause"
      elif param.P == 4
        echo "MFM: too little movement — hard pause"
      elif var.error_dist >= 30
        echo "MFM: " ^ var.error_dist ^ "mm extruded during error sequence — hard pause"
      else
        echo "MFM: error tolerance exhausted — pause"
    set global.mfm_error_start_pos = null
    set global.mfm_normal_since = 0
    set global.mfm_error_count = 0

    ; Only proceed to M25 + auto-recovery when an active running job exists
    ; (state.status "processing" is also true for macros, so gate on job file)
    if job.file.fileName == null || state.status == "paused"
      if global.debug
        echo "MFM: hard-pause skipped (state=" ^ state.status ^ ", no active job)"
      M99

    ; Loop breaker: a stall within 50 mm of extrusion after an auto-resume means the pass
    ; verdict didn't hold (e.g. a downstream cause the purge-through can't fix). Counted in
    ; filament, not time: the 300 s it replaced were 1-8 layers depending on the flow, and
    ; at 0.1 mm layers the stall was not even detected within them. The first such relapse
    ; gets one more auto-recovery - in job 20261002-154706 the recovery after an immediate
    ; relapse held for 45 min - the second in a row stays paused for the operator. A stall
    ; after more than 50 mm is a new incident. Cleared here so the next hard pause after an
    ; operator resume gets a fresh auto-recovery attempt.
    if global.mfm_recovery_resume_time != 0
      if abs(move.extruders[0].position - global.mfm_recovery_resume_pos) < 50
        set global.mfm_recovery_relapses = global.mfm_recovery_relapses + 1
      else
        set global.mfm_recovery_relapses = 0
    if global.mfm_recovery_relapses >= 2
      set global.mfm_recovery_resume_time = 0
      set global.mfm_recovery_relapses = 0
      M25
      M400
      T-1 P0
      M291 P{"Filament Sensor " ^ param.D ^ ": the filament stalled again right after two auto-recoveries. Check the extruder, filament path and nozzle, then resume."} S1 T0
      M99

    ; The auto-recovery runs INSIDE pause.g (armed via mfm_recovery_requested), so the firmware
    ; state is still "pausing" while it moves and purges: M24 is ignored and DWC is locked on every
    ; channel until pause.g returns. Running it here, after the pause committed, let an operator
    ; resume interleave with the purge (2026-09-03). pause.g hands the verdict back in
    ; mfm_recovery_result (-1 = recovery never ran, e.g. M25 rejected).
    set global.mfm_recovery_result = -1
    set global.mfm_recovery_requested = true
    M25                                  ; pause.g: retract, park, standby, auto-recovery, then paused
    set global.mfm_recovery_requested = false   ; a rejected M25 must not arm the next ordinary pause
    M400

    if global.mfm_recovery_result != 0
        ; Recovery failed or never ran — tool already deselected by pause.g, stay paused for operator.
        ; The operator's resume starts over: no relapse is counted against an earlier auto-resume.
        set global.mfm_recovery_resume_time = 0
        set global.mfm_recovery_relapses = 0
        if param.P == 4
          M291 P{"Filament Sensor " ^ param.D ^ ": issue confirmed. Check filament and resume."} S1 T0
        else
          M291 P{"Filament Sensor " ^ param.D ^ ": Too much Filament movement - Possible Reasons: Spool skipped or Filament pushed into PTFE tube."} S1 T0
        M99

    ; False positive confirmed — auto-resume (resume.g re-selects the tool via T R1)
    set global.mfm_recovery_resume_time = state.upTime
    if global.debug
      echo "MFM: false positive — auto-resuming"
    M24
    M99

; Fallback for other error types (P=3, P=7, P=8)
if job.file.fileName == null || state.status == "paused"
  if global.debug
    echo "MFM: fallback pause skipped (state=" ^ state.status ^ ", no active job)"
  M99

echo "Filament error: " ^ param.P ^ " on sensor " ^ param.D ^ " - paused"
M291 P{"Filament Sensor " ^ param.D ^ ": " ^ param.S ^ " - Paused"} S1 T0
M25 ; pause
